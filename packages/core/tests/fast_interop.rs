#![cfg(feature = "http")]

use bytes::Bytes;
use futures_util::future::try_join_all;
use localsend::crypto::hash::sha256_hex;
use localsend::http::client::{ClientError, LsHttpClient, LsHttpClientV2};
use localsend::http::dto::{PrepareUploadRequestDto, PrepareUploadResponseDto, RegisterDto};
use localsend::http::dto_v2::{PrepareUploadRequestDtoV2, PrepareUploadResponseDtoV2};
use localsend::http::server::common::save::FileUploadTarget;
use localsend::http::server::v2::{PrepareUploadDecisionV2, ServerEventV2};
use localsend::http::server::web::WebConfig;
use localsend::http::server::{start_with_port, ServerConfigV2};
use localsend::http::state::ClientInfo;
use localsend::model::discovery::ProtocolType;
use localsend::model::transfer::{FileContent, FileDto};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::{mpsc, oneshot};
use tokio::time::timeout;
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

const HOST: &str = "127.0.0.1";
const DEADLINE: Duration = Duration::from_secs(90);
type Files = HashMap<String, Bytes>;
type Save = (String, PathBuf, oneshot::Receiver<Result<(), String>>);

struct Transfer {
    client: LsHttpClient,
    port: u16,
    dir: PathBuf,
    saves: mpsc::UnboundedReceiver<Save>,
    _stop: oneshot::Sender<()>,
}

impl Drop for Transfer {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

impl Transfer {
    async fn start() -> Self {
        let dir = std::env::temp_dir().join(format!("localsend-fast-{}", Uuid::new_v4()));
        std::fs::create_dir(&dir).unwrap();
        let target = dir.clone();
        let (save_tx, saves) = mpsc::unbounded_channel();
        let (event_tx, mut events) = mpsc::channel::<ServerEventV2>(16);
        tokio::spawn(async move {
            while let Some(event) = events.recv().await {
                match event {
                    ServerEventV2::PrepareUpload {
                        files, decision_tx, ..
                    } => {
                        let _ = decision_tx.send(PrepareUploadDecisionV2::Accept(
                            files.keys().cloned().collect(),
                        ));
                    }
                    ServerEventV2::FileUpload {
                        file_id, target_tx, ..
                    } => {
                        let (result_tx, result_rx) = oneshot::channel();
                        // Keep each attempt separate, including retries of the same file.
                        let path = target.join(Uuid::new_v4().to_string());
                        let _ = save_tx.send((file_id, path.clone(), result_rx));
                        let _ = target_tx.send(FileUploadTarget::Path {
                            path,
                            result_tx,
                            progress_tx: None,
                        });
                    }
                    _ => {}
                }
            }
        });

        let (stop, stop_rx) = oneshot::channel();
        let handle = start_with_port(
            0,
            None,
            ClientInfo {
                alias: "Receiver".into(),
                version: "2.2".into(),
                device_model: None,
                device_type: None,
                token: "server-fingerprint".into(),
            },
            None,
            Some(ServerConfigV2 {
                pin: None,
                verify_checksums: true,
                event_tx,
            }),
            WebConfig::default(),
            stop_rx,
        )
        .await
        .unwrap();
        Self {
            client: LsHttpClient::V2(LsHttpClientV2::try_new_without_cert().unwrap()),
            port: handle.port(),
            dir,
            saves,
            _stop: stop,
        }
    }

    async fn prepare(&self, files: &Files) -> PrepareUploadResponseDto {
        timeout(
            DEADLINE,
            self.client.prepare_upload(
                ProtocolType::Http,
                HOST,
                self.port,
                None,
                request(files),
                None,
                CancellationToken::new(),
            ),
        )
        .await
        .unwrap()
        .unwrap()
        .response
        .unwrap()
    }

    async fn upload(
        &self,
        session: &PrepareUploadResponseDto,
        id: &str,
        bytes: Bytes,
    ) -> Result<(), ClientError> {
        let expected = bytes.len() as u64;
        let (tx, rx) = mpsc::channel(2);
        tokio::spawn(async move {
            let mut source = bytes;
            // Simulate non-seekable input with boundaries independent of the stripe size.
            while !source.is_empty() {
                let chunk = source.split_to(source.len().min(71_101));
                if tx.send(chunk).await.is_err() {
                    break;
                }
            }
        });
        let progress = Arc::new(AtomicU64::new(0));
        let sent = progress.clone();
        timeout(
            DEADLINE,
            self.client.upload(
                ProtocolType::Http,
                HOST,
                self.port,
                None,
                &session.session_id,
                id,
                &session.files[id],
                FileContent::Stream(rx),
                move |count| {
                    assert!(sent.swap(count, Ordering::Relaxed) <= count);
                    assert!(count <= expected);
                },
                CancellationToken::new(),
            ),
        )
        .await
        .expect("upload timed out")?;
        assert_eq!(progress.load(Ordering::Relaxed), expected);
        Ok(())
    }

    async fn check_files(&mut self, mut expected: Files) {
        timeout(DEADLINE, async {
            while !expected.is_empty() {
                let (id, path, result) = self.saves.recv().await.unwrap();
                result.await.unwrap().unwrap();
                let original = expected.remove(&id).expect("unknown or duplicate file");
                let received = tokio::fs::read(path).await.unwrap();
                assert_eq!(received.len(), original.len(), "size mismatch for {id}");
                assert!(
                    received.as_slice() == original.as_ref(),
                    "content mismatch for {id}"
                );
            }
            assert!(self.saves.is_empty(), "extra save targets");
        })
        .await
        .expect("missing file result");
    }
}

fn request(files: &Files) -> PrepareUploadRequestDto {
    PrepareUploadRequestDto {
        info: RegisterDto {
            alias: "Sender".into(),
            version: "2.2".into(),
            device_model: None,
            device_type: None,
            token: "sender-fingerprint".into(),
            port: 53317,
            protocol: ProtocolType::Http,
            has_web_interface: false,
        },
        files: files
            .iter()
            .map(|(id, bytes)| {
                (
                    id.clone(),
                    FileDto {
                        id: id.clone(),
                        file_name: format!("{id}.bin"),
                        size: bytes.len() as u64,
                        file_type: "application/octet-stream".into(),
                        sha256: Some(sha256_hex(bytes)),
                        preview: None,
                        metadata: None,
                    },
                )
            })
            .collect(),
    }
}

#[tokio::test]
async fn striped_upload_retries_after_checksum_failure_with_same_token() {
    let mut t = Transfer::start().await;
    let mut data: Vec<u8> = (0..33 * 1024 * 1024 + 137)
        .map(|i: usize| ((i * 17 + i / 65_521) % 251) as u8)
        .collect();
    let files = Files::from([("large".into(), Bytes::copy_from_slice(&data))]);
    let session = t.prepare(&files).await;
    Uuid::parse_str(session.session_id.strip_prefix("lsf1-4-4-").unwrap()).unwrap();

    // Corrupt only the last, incomplete stripe. The sender and the sole save
    // target must both observe failure before the original token is reused.
    *data.last_mut().unwrap() ^= 1;
    let error = t.upload(&session, "large", data.into()).await.unwrap_err();
    assert!(
        matches!(error, ClientError::StatusCode(ref status) if status.status == 422),
        "{error:?}"
    );
    let (id, _, result) = t.saves.try_recv().unwrap();
    assert_eq!(id, "large");
    assert!(timeout(DEADLINE, result).await.unwrap().unwrap().is_err());
    assert!(t.saves.is_empty());

    t.upload(&session, "large", files["large"].clone())
        .await
        .unwrap();
    t.check_files(files).await;
}

#[tokio::test]
async fn small_file_uses_plain_v2() {
    let mut t = Transfer::start().await;
    let files = Files::from([("small".into(), Bytes::from_static(b"small\0payload"))]);
    let session = t.prepare(&files).await;
    Uuid::parse_str(&session.session_id).unwrap();
    t.upload(&session, "small", files["small"].clone())
        .await
        .unwrap();
    t.check_files(files).await;
}

#[tokio::test]
async fn batch_negotiates_128_without_multiplying_lanes() {
    let mut t = Transfer::start().await;
    let files: Files = (0..128u8)
        .map(|n| {
            (
                format!("file-{n}"),
                Bytes::from(vec![n; 8192 + usize::from(n)]),
            )
        })
        .collect();
    let session = t.prepare(&files).await;
    Uuid::parse_str(session.session_id.strip_prefix("lsf1-128-1-").unwrap()).unwrap();
    try_join_all(
        files
            .iter()
            .map(|(id, bytes)| t.upload(&session, id, bytes.clone())),
    )
    .await
    .unwrap();
    t.check_files(files).await;
}

#[tokio::test]
async fn unadvertised_batch_returns_plain_uuid_and_accepts_normal_uploads() {
    let mut t = Transfer::start().await;
    let files = Files::from([
        ("first".into(), Bytes::from_static(b"first")),
        ("second".into(), Bytes::from_static(b"second")),
    ]);
    // A stock client sends the same JSON but no capability header.
    let session: PrepareUploadResponseDto = reqwest::Client::builder()
        .no_proxy()
        .timeout(DEADLINE)
        .build()
        .unwrap()
        .post(format!(
            "http://{HOST}:{}/api/localsend/v2/prepare-upload",
            t.port
        ))
        .json(&PrepareUploadRequestDtoV2::from(request(&files)))
        .send()
        .await
        .unwrap()
        .error_for_status()
        .unwrap()
        .json::<PrepareUploadResponseDtoV2>()
        .await
        .unwrap()
        .into();
    Uuid::parse_str(&session.session_id).unwrap();
    for (id, bytes) in &files {
        t.upload(&session, id, bytes.clone()).await.unwrap();
    }
    t.check_files(files).await;
}
