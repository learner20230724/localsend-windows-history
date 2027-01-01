//! One sequential read for all lanes, including non-seekable Android document
//! providers. File read boundaries and HTTP frame boundaries are independent
//! of the fixed-size stripes shared with the receiver.
use super::ClientError;
use crate::http::fast::STRIPE_BYTES;
use crate::model::transfer::FileContent;
use bytes::Bytes;
use futures_util::{future::try_join_all, StreamExt};
use std::future::Future;
use tokio::sync::mpsc;
use tokio_stream::wrappers::ReceiverStream;
use tokio_util::sync::CancellationToken;

pub(super) async fn upload<F>(
    content: FileContent,
    lanes: usize,
    progress: impl Fn(u64) + Send,
    cancel: CancellationToken,
    mut send: impl FnMut(usize, reqwest::Body) -> F,
) -> Result<(), ClientError>
where
    F: Future<Output = Result<(), ClientError>>,
{
    // One slot per lane provides backpressure from the slowest connection.
    // No spawned request survives cancellation or a failed sibling.
    let mut writers = Vec::with_capacity(lanes);
    let uploads = try_join_all((0..lanes).map(|lane| {
        let (tx, rx) = mpsc::channel::<Bytes>(1);
        writers.push(tx);
        let stream = ReceiverStream::new(rx).map(Ok::<_, std::io::Error>);
        send(lane, reqwest::Body::wrap_stream(stream))
    }));
    let mut input = content.into_stream();
    let distribute = async move {
        let mut sent = 0u64;
        let mut lane = 0;
        let mut remaining = STRIPE_BYTES;
        while let Some(chunk) = input.next().await {
            let mut chunk = chunk?;
            while !chunk.is_empty() {
                let len = remaining.min(chunk.len());
                writers[lane].send(chunk.split_to(len)).await.map_err(|_| {
                    ClientError::Io(std::io::Error::new(
                        std::io::ErrorKind::BrokenPipe,
                        "upload lane closed before end of input",
                    ))
                })?;
                sent += len as u64;
                progress(sent);
                remaining -= len;
                if remaining == 0 {
                    lane = (lane + 1) % lanes;
                    remaining = STRIPE_BYTES;
                }
            }
        }
        // Closing all lanes is necessary for the receiver to verify the file.
        drop(writers);
        Ok::<_, ClientError>(())
    };
    tokio::select! {
        biased;
        _ = cancel.cancelled() => Err(ClientError::Cancelled),
        result = async { tokio::try_join!(uploads, distribute) } => result.map(|_| ()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use http_body_util::BodyExt;
    use std::sync::{Arc, Mutex};
    use std::time::Duration;

    #[tokio::test]
    async fn stripes_are_independent_of_input_chunks_and_progress_is_cumulative() {
        let lanes = 4;
        for size in [0, 17, STRIPE_BYTES * 4, STRIPE_BYTES * 9 + 13] {
            let source = (0..size).map(|n| (n % 251) as u8).collect::<Vec<_>>();
            let (tx, rx) = mpsc::channel(32);
            for chunk in source.chunks(STRIPE_BYTES / 2 + 7) {
                tx.send(Bytes::copy_from_slice(chunk)).await.unwrap();
            }
            drop(tx);
            let received = Arc::new(Mutex::new(vec![Bytes::new(); lanes]));
            let progress = Mutex::new(0);
            upload(
                FileContent::Stream(rx),
                lanes,
                |sent| {
                    let mut previous = progress.lock().unwrap();
                    assert!(sent > *previous);
                    *previous = sent;
                },
                CancellationToken::new(),
                |lane, body| {
                    let received = received.clone();
                    async move {
                        let payload = body.collect().await.unwrap().to_bytes();
                        received.lock().unwrap()[lane] = payload;
                        Ok(())
                    }
                },
            )
            .await
            .unwrap();
            assert_eq!(*progress.lock().unwrap(), size as u64);
            for (lane, bytes) in received.lock().unwrap().iter().enumerate() {
                let expected = source
                    .chunks(STRIPE_BYTES)
                    .skip(lane)
                    .step_by(lanes)
                    .flatten()
                    .copied()
                    .collect::<Vec<u8>>();
                assert!(bytes.as_ref() == expected);
            }
        }
    }

    #[tokio::test]
    async fn cancelling_a_backpressured_transfer_closes_the_source() {
        let (tx, rx) = mpsc::channel(1);
        tx.send(Bytes::from(vec![0; STRIPE_BYTES * 3]))
            .await
            .unwrap();
        let cancel = CancellationToken::new();
        let task = upload(
            FileContent::Stream(rx),
            2,
            |_| {},
            cancel.clone(),
            |_, body| async move {
                std::future::pending::<()>().await;
                drop(body);
                Ok(())
            },
        );
        tokio::pin!(task);
        assert!(futures_util::poll!(&mut task).is_pending());
        cancel.cancel();
        let result = tokio::time::timeout(Duration::from_secs(1), task)
            .await
            .unwrap();
        assert!(matches!(result, Err(ClientError::Cancelled)));
        assert!(tx.is_closed());
    }

    #[tokio::test]
    async fn failed_lane_stops_siblings_without_waiting_for_eof() {
        let (tx, rx) = mpsc::channel(1);
        let result = tokio::time::timeout(
            Duration::from_secs(1),
            upload(
                FileContent::Stream(rx),
                8,
                |_| {},
                CancellationToken::new(),
                |lane, body| async move {
                    if lane == 7 {
                        return Err(ClientError::Io(std::io::ErrorKind::ConnectionReset.into()));
                    }
                    body.collect().await.unwrap();
                    Ok(())
                },
            ),
        )
        .await
        .unwrap();
        assert!(
            matches!(result, Err(ClientError::Io(e)) if e.kind() == std::io::ErrorKind::ConnectionReset)
        );
        assert!(tx.is_closed());
    }

    #[tokio::test]
    async fn read_errors_abort_the_transfer_instead_of_finishing_early() {
        let input = FileContent::Path(std::path::PathBuf::new());
        let result = upload(
            input,
            4,
            |_| {},
            CancellationToken::new(),
            |_, _| std::future::pending(),
        )
        .await;
        assert!(matches!(result, Err(ClientError::Io(_))));
    }
}
