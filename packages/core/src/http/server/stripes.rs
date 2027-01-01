//! One session file, one save target, one result. Each request contributes
//! every Nth block. An Android document descriptor need not be seekable.
use super::{invalid_token_error, AppError, FileStatusV2, SaveResult, SessionFileV2};
use crate::http::fast::{lanes, STRIPE_BYTES};
use bytes::{Buf, Bytes, BytesMut};
use futures_util::{stream, Stream, StreamExt, TryStreamExt};
use http_body_util::BodyExt;
use hyper::{body::Incoming, Request, StatusCode};
use std::{io, time::Duration};
use tokio::sync::{mpsc, oneshot, watch};
use tokio::task::JoinSet;
use tokio::time::timeout;
use tokio_util::sync::{CancellationToken, DropGuard};

const IDLE: Duration = Duration::from_secs(30);
const HEADER: &str = "x-localsend-stripe";
type BodyStream = stream::BoxStream<'static, io::Result<Bytes>>;

/// Stored only while this particular attempt is receiving stripes. Removing
/// the session (including user cancellation) also stops the ordered reader.
pub(crate) struct StripeAssembly {
    inputs: Vec<Option<oneshot::Sender<BodyStream>>>,
    outcome: watch::Receiver<Option<SaveResult>>,
    _cancel: DropGuard,
}

pub(super) enum Admission {
    Leader {
        data: BodyStream,
        completion: Option<watch::Sender<Option<SaveResult>>>,
    },
    Joined(watch::Receiver<Option<SaveResult>>),
}

/// Called under the session mutex after IP, file and token validation. No
/// network operations or waits are performed while holding that lock.
pub(super) fn admit(
    file: &mut SessionFileV2,
    session_id: &str,
    req: Request<Incoming>,
) -> Result<Admission, AppError> {
    let pending = file.status == FileStatusV2::Pending;
    let (parts, body) = req.into_parts();
    let data = body.into_data_stream().map_err(io::Error::other).boxed();
    let Some(header) = parts.headers.get(HEADER) else {
        if !pending {
            return Err(invalid_token_error());
        }
        return Ok(Admission::Leader {
            data,
            completion: None,
        });
    };

    let count = lanes(session_id);
    let index = header
        .to_str()
        .ok()
        .filter(|s| s.bytes().all(|b| b.is_ascii_digit()))
        .and_then(|s| s.parse::<usize>().ok());
    let Some(index) = index.filter(|&i| count > 1 && i < count) else {
        return Err(AppError::BadRequest("Invalid stripe index".into()));
    };
    if parts.headers.get_all(HEADER).iter().nth(1).is_some()
        || lane_size(file.dto.size, count, count - 1) == 0
    {
        return Err(AppError::BadRequest("Invalid stripe layout".into()));
    }
    if pending {
        let mut inputs = Vec::with_capacity(count);
        let mut readers = Vec::with_capacity(count);
        for _ in 0..count {
            let (send, receive) = oneshot::channel();
            inputs.push(Some(send));
            readers.push(receive);
        }
        let (completion, outcome) = watch::channel(None);
        let cancel = CancellationToken::new();
        let mut assembly = StripeAssembly {
            inputs,
            outcome,
            _cancel: cancel.clone().drop_guard(),
        };
        assembly.attach(index, data)?;
        file.stripes = Some(assembly);
        Ok(Admission::Leader {
            data: ordered_stream(readers, file.dto.size, cancel),
            completion: Some(completion),
        })
    } else {
        let assembly = file.stripes.as_mut().ok_or_else(invalid_token_error)?;
        assembly.attach(index, data)?;
        Ok(Admission::Joined(assembly.outcome.clone()))
    }
}

impl StripeAssembly {
    fn attach(&mut self, index: usize, body: BodyStream) -> Result<(), AppError> {
        let sender = self.inputs[index]
            .take()
            .ok_or(AppError::Status(StatusCode::CONFLICT))?;
        sender.send(body).map_err(|_| invalid_token_error())
    }
}

/// Bytes assigned to a lane, including its share of the incomplete last round.
fn lane_size(size: u64, count: usize, index: usize) -> u64 {
    let block = STRIPE_BYTES as u64;
    let round = count as u64 * block;
    size / round * block
        + (size % round)
            .saturating_sub(index as u64 * block)
            .min(block)
}

/// Retain at most one queued block and one partial block per connection.
/// Hold the last block until EOF to reject oversize as well as short bodies
/// before the destination can report a successful write.
async fn read_lane(
    mut data: impl Stream<Item = io::Result<Bytes>> + Unpin,
    mut remaining: u64,
    tx: mpsc::Sender<Bytes>,
) -> io::Result<()> {
    let mut buffered = BytesMut::with_capacity(STRIPE_BYTES);
    while let Some(frame) = data.next().await {
        let mut bytes = frame?;
        while !bytes.is_empty() {
            if remaining == 0 {
                return Err(io::ErrorKind::InvalidData.into());
            }
            let n = bytes.len().min(STRIPE_BYTES - buffered.len());
            remaining = remaining
                .checked_sub(n as u64)
                .ok_or(io::ErrorKind::InvalidData)?;
            buffered.extend_from_slice(&bytes[..n]);
            bytes.advance(n);
            if buffered.len() == STRIPE_BYTES && remaining != 0 {
                tx.send(buffered.split().freeze())
                    .await
                    .map_err(|_| io::ErrorKind::BrokenPipe)?;
                buffered.reserve(STRIPE_BYTES);
            }
        }
    }
    if remaining != 0 {
        return Err(io::ErrorKind::UnexpectedEof.into());
    }
    if !buffered.is_empty() {
        tx.send(buffered.freeze())
            .await
            .map_err(|_| io::ErrorKind::BrokenPipe)?;
    }
    Ok(())
}

struct Merge {
    workers: JoinSet<()>,
    blocks: Vec<mpsc::Receiver<Bytes>>,
    next: usize,
    remaining: u64,
    cancel: CancellationToken,
}

fn ordered_stream(
    readers: Vec<oneshot::Receiver<BodyStream>>,
    size: u64,
    cancel: CancellationToken,
) -> BodyStream {
    let count = readers.len();
    let mut merge = Merge {
        workers: JoinSet::new(),
        blocks: Vec::with_capacity(count),
        remaining: size,
        next: 0,
        cancel,
    };
    for (index, receiver) in readers.into_iter().enumerate() {
        let (tx, rx) = mpsc::channel(1);
        merge.blocks.push(rx);
        merge.workers.spawn(async move {
            let Ok(Ok(body)) = timeout(IDLE, receiver).await else {
                return;
            };
            if let Err(err) = read_lane(body, lane_size(size, count, index), tx).await {
                tracing::warn!("Stripe {index} ended early: {err}");
            }
        });
    }
    // Dropping the merge aborts all missing or stalled lanes via its JoinSet.
    stream::try_unfold(merge, |mut merge| async move {
        if merge.remaining == 0 {
            return Ok(None);
        }
        let data = tokio::select! {
            biased;
            _ = merge.cancel.cancelled() => return Err(io::ErrorKind::Interrupted.into()),
            next = timeout(IDLE, merge.blocks[merge.next].recv()) => {
                next.map_err(|_| io::ErrorKind::TimedOut)?.ok_or(io::ErrorKind::UnexpectedEof)?
            }
        };
        merge.remaining -= data.len() as u64;
        merge.next = (merge.next + 1) % merge.blocks.len();
        Ok(Some((data, merge)))
    })
    .boxed()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn size_distributes_partial_rounds_and_large_files() {
        let block = STRIPE_BYTES as u64;
        for count in [2, 3, 4, 8] {
            let round = count as u64 * block;
            for size in [
                1,
                block - 1,
                block,
                round - 1,
                round,
                round + 1,
                1 << 34,
                u64::MAX,
            ] {
                assert_eq!(
                    (0..count).map(|i| lane_size(size, count, i)).sum::<u64>(),
                    size
                );
            }
        }
        assert_eq!(lane_size(9 * block + 17, 4, 0), 3 * block);
        assert_eq!(lane_size(9 * block + 17, 4, 1), 2 * block + 17);
        assert_eq!(lane_size(9 * block + 17, 4, 2), 2 * block);
    }

    #[tokio::test]
    async fn joins_out_of_order_lanes_across_arbitrary_frame_boundaries() {
        const COUNT: usize = 4;
        let (writers, readers): (Vec<_>, Vec<_>) =
            (0..COUNT).map(|_| oneshot::channel::<BodyStream>()).unzip();
        let size = 13 * STRIPE_BYTES + 17;
        let merged = ordered_stream(readers, size as u64, CancellationToken::new());
        for (index, writer) in writers.into_iter().enumerate().rev() {
            let mut bytes = Vec::new();
            for block in (index..14).step_by(COUNT) {
                bytes.extend(vec![
                    block as u8;
                    STRIPE_BYTES.min(size - block * STRIPE_BYTES)
                ]);
            }
            let chunks: Vec<_> = bytes
                .chunks(STRIPE_BYTES / 3 + 19)
                .map(|s| Ok(Bytes::copy_from_slice(s)))
                .collect();
            assert!(writer.send(stream::iter(chunks).boxed()).is_ok());
            tokio::task::yield_now().await;
        }
        let output = timeout(Duration::from_secs(3), merged.try_collect::<Vec<_>>())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(output.len(), 14);
        for (i, block) in output.iter().enumerate() {
            assert_eq!(block.len(), STRIPE_BYTES.min(size - i * STRIPE_BYTES));
            assert!(block.iter().all(|&b| b == i as u8));
        }
    }

    #[tokio::test]
    async fn rejects_wrong_lengths_before_releasing_the_last_block() {
        for (size, error) in [
            (STRIPE_BYTES - 1, io::ErrorKind::UnexpectedEof),
            (STRIPE_BYTES + 1, io::ErrorKind::InvalidData),
        ] {
            let (tx, mut rx) = mpsc::channel(1);
            let input = stream::iter([Ok(Bytes::from(vec![0; size]))]);
            assert_eq!(
                read_lane(input, STRIPE_BYTES as u64, tx)
                    .await
                    .unwrap_err()
                    .kind(),
                error
            );
            assert_eq!(rx.recv().await, None);
        }
    }

    #[tokio::test]
    async fn cancellation_interrupts_a_missing_lane() {
        let cancel = CancellationToken::new();
        let (_tx, rx) = oneshot::channel();
        let mut stream = ordered_stream(vec![rx], 1, cancel.clone());
        cancel.cancel();
        let result = timeout(Duration::from_secs(1), stream.next())
            .await
            .unwrap();
        assert_eq!(
            result.unwrap().unwrap_err().kind(),
            io::ErrorKind::Interrupted
        );
    }
}
