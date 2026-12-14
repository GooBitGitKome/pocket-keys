//! Pairing and authenticated Noise sessions over the PocketKeys GATT service.
//! Wire format: docs/protocol-v2.md 「送受信の形式」. Every failure is terminal for the link.
use std::time::{Duration, Instant};

use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD as B64};
use btleplug::{
    api::{Characteristic, Peripheral as _, ValueNotification, WriteType},
    platform::Peripheral,
};
use futures::{Stream, StreamExt};
use pocket_keys_receiver_core::{
    framing,
    pairing::{Pin, PublicKey, TransactionId},
    secure::{self, Handshake, PcPake, SecureError, Session, StaticKeys},
};
use serde_json::{Value, json};
use uuid::Uuid;

pub const MAX_WRITE: usize = 512;
pub const WRONG_PIN: &str = "PINが一致しません";
pub const PEER_ABORTED: &str = "iPhoneで中止されました";
pub const TIMED_OUT: &str = "iPhoneからの応答がありません";
pub const PROTOCOL_ERROR: &str = "iPhoneからの応答が正しくありません";
pub const LINK_CLOSED: &str = "接続が切れました";
const WRITE_FAILED: &str = "iPhoneへ送信できません";
const CRYPTO_FAILED: &str = "暗号化通信を確立できません";

pub struct Link<'a, S> {
    device: &'a Peripheral,
    rx: &'a Characteristic,
    tx: Uuid,
    pub notifications: S,
    plain: framing::ChunkAssembler,
    encrypted: secure::ChunkAssembler,
    send_counter: u16,
    started: Instant,
}

impl<'a, S: Stream<Item = ValueNotification> + Unpin> Link<'a, S> {
    pub fn new(device: &'a Peripheral, rx: &'a Characteristic, tx: Uuid, notifications: S) -> Self {
        Self {
            device,
            rx,
            tx,
            notifications,
            plain: framing::ChunkAssembler::new(),
            encrypted: secure::ChunkAssembler::default(),
            send_counter: 0,
            started: Instant::now(),
        }
    }

    async fn write(&mut self, bytes: &[u8]) -> Result<(), &'static str> {
        if bytes.len() > MAX_WRITE {
            return Err(WRITE_FAILED);
        }
        self.device
            .write(self.rx, bytes, WriteType::WithResponse)
            .await
            .map_err(|_| WRITE_FAILED)
    }

    /// Pre-authentication JSON written to RX.
    pub async fn send_json(&mut self, kind: &str, fields: Value) -> Result<(), &'static str> {
        let mut message = json!({"type": kind, "pairing_version": secure::PAIRING_VERSION});
        if let (Some(target), Value::Object(extra)) = (message.as_object_mut(), fields) {
            target.extend(extra);
        }
        self.write(&serde_json::to_vec(&message).map_err(|_| WRITE_FAILED)?)
            .await
    }

    pub async fn abort(&mut self, reason: &str) {
        let _ = self
            .send_json("pair_abort", json!({"reason": reason}))
            .await;
    }

    async fn next_frame(
        &mut self,
        deadline: tokio::time::Instant,
    ) -> Result<Vec<u8>, &'static str> {
        loop {
            match tokio::time::timeout_at(deadline, self.notifications.next()).await {
                Err(_) => return Err(TIMED_OUT),
                Ok(None) => return Err(LINK_CLOSED),
                Ok(Some(item)) if item.uuid == self.tx => return Ok(item.value),
                Ok(Some(_)) => {}
            }
        }
    }

    /// Next pre-authentication JSON from TX (V2 chunks) of the expected type.
    pub async fn expect_json(
        &mut self,
        kind: &str,
        deadline: tokio::time::Instant,
    ) -> Result<Value, &'static str> {
        loop {
            let frame = self.next_frame(deadline).await?;
            let now_ms = self.started.elapsed().as_millis() as u64;
            let Some((_, bytes)) = self.plain.add(&frame, now_ms).map_err(|_| PROTOCOL_ERROR)?
            else {
                continue;
            };
            let value: Value = serde_json::from_slice(&bytes).map_err(|_| PROTOCOL_ERROR)?;
            if value["pairing_version"].as_u64() != Some(secure::PAIRING_VERSION as u64) {
                return Err(PROTOCOL_ERROR);
            }
            return match value["type"].as_str() {
                Some(t) if t == kind => Ok(value),
                Some("pair_abort") => Err(PEER_ABORTED),
                _ => Err(PROTOCOL_ERROR),
            };
        }
    }

    /// Encrypts one JSON message and writes it as ordered E2 frames.
    pub async fn send_sealed(
        &mut self,
        session: &mut Session,
        message: &Value,
    ) -> Result<(), &'static str> {
        let bytes = zeroize::Zeroizing::new(serde_json::to_vec(message).map_err(|_| WRITE_FAILED)?);
        for record in session.seal(&bytes).map_err(|_| CRYPTO_FAILED)? {
            let frames = secure::chunk_record(self.send_counter, &record, MAX_WRITE)
                .map_err(|_| CRYPTO_FAILED)?;
            self.send_counter = self.send_counter.wrapping_add(1);
            for frame in frames {
                self.write(&frame).await?;
            }
        }
        Ok(())
    }

    /// Feeds one TX notification into the encrypted path; returns a decrypted message when complete.
    pub fn open_frame(
        &mut self,
        session: &mut Session,
        frame: &[u8],
    ) -> Result<Option<Vec<u8>>, &'static str> {
        let Some(record) = self.encrypted.add(frame).map_err(|_| PROTOCOL_ERROR)? else {
            return Ok(None);
        };
        session.open(&record).map_err(|_| PROTOCOL_ERROR)
    }

    pub async fn is_connected(&mut self) -> bool {
        self.device.is_connected().await.unwrap_or(false)
    }

    pub fn is_tx(&self, item: &ValueNotification) -> bool {
        item.uuid == self.tx
    }

    /// Next decrypted JSON message of the expected type.
    pub async fn expect_sealed(
        &mut self,
        session: &mut Session,
        kind: &str,
        deadline: tokio::time::Instant,
    ) -> Result<Value, &'static str> {
        loop {
            let frame = self.next_frame(deadline).await?;
            let Some(bytes) = self.open_frame(session, &frame)? else {
                continue;
            };
            let value: Value = serde_json::from_slice(&bytes).map_err(|_| PROTOCOL_ERROR)?;
            return match value["type"].as_str() {
                Some(t) if t == kind => Ok(value),
                Some("pair_abort") => Err(PEER_ABORTED),
                _ => Err(PROTOCOL_ERROR),
            };
        }
    }
}

fn decode_field(value: &Value, name: &str) -> Result<Vec<u8>, &'static str> {
    B64.decode(value[name].as_str().ok_or(PROTOCOL_ERROR)?)
        .map_err(|_| PROTOCOL_ERROR)
}

pub fn encode_transaction(transaction: &TransactionId) -> String {
    B64.encode(transaction)
}

pub fn transaction_matches(value: &Value, transaction: &TransactionId) -> bool {
    decode_field(value, "transaction").is_ok_and(|bytes| bytes == transaction)
}

/// Result of one CPace + XXpsk3 run. `answered` is true once the iPhone sent its CPace reply,
/// after which any failure counts against the PIN.
pub struct PairingRun {
    pub answered: bool,
    pub result: Result<(PublicKey, TransactionId, Session), &'static str>,
}

/// Runs CPace (PC initiator) then XXpsk3. `deadline` is the PIN expiry.
pub async fn pair<S: Stream<Item = ValueNotification> + Unpin>(
    link: &mut Link<'_, S>,
    pin: &Pin,
    keys: &StaticKeys,
    deadline: tokio::time::Instant,
) -> PairingRun {
    let mut answered = false;
    let result = async {
        let pake = PcPake::start(pin).map_err(|_| CRYPTO_FAILED)?;
        let transaction = pake.transaction;
        link.send_json("pair_start", json!({"cpace": B64.encode(&pake.message)}))
            .await?;
        let reply = link.expect_json("pair_cpace", deadline).await?;
        answered = true;
        let phone_message = decode_field(&reply, "cpace")?;
        let phone_tag = decode_field(&reply, "tag")?;
        let (tag, psk) = match pake.finish(phone_message, &phone_tag) {
            Ok(value) => value,
            Err(SecureError::KeyConfirmation) => {
                link.abort("failed").await;
                return Err(WRONG_PIN);
            }
            Err(_) => return Err(PROTOCOL_ERROR),
        };
        link.send_json("pair_confirm", json!({"tag": B64.encode(tag)}))
            .await?;
        let short = tokio::time::Instant::now() + Duration::from_secs(15);
        let mut handshake = Handshake::pc_register(keys, &psk).map_err(|_| CRYPTO_FAILED)?;
        let first = handshake.write().map_err(|_| CRYPTO_FAILED)?;
        link.send_json("pair_noise", json!({"noise": B64.encode(first)}))
            .await?;
        let second = link.expect_json("pair_noise", short).await?;
        handshake
            .read(&decode_field(&second, "noise")?)
            .map_err(|_| CRYPTO_FAILED)?;
        let third = handshake.write().map_err(|_| CRYPTO_FAILED)?;
        link.send_json("pair_noise", json!({"noise": B64.encode(third)}))
            .await?;
        let (peer, session) = handshake.finish().map_err(|_| CRYPTO_FAILED)?;
        Ok((peer, transaction, session))
    }
    .await;
    PairingRun { answered, result }
}

/// Noise KK with the registered (or provisional) iPhone key.
pub async fn connect<S: Stream<Item = ValueNotification> + Unpin>(
    link: &mut Link<'_, S>,
    keys: &StaticKeys,
    peer: &PublicKey,
) -> Result<Session, &'static str> {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
    let mut handshake = Handshake::pc_connect(keys, peer).map_err(|_| CRYPTO_FAILED)?;
    let first = handshake.write().map_err(|_| CRYPTO_FAILED)?;
    link.send_json("session_start", json!({"noise": B64.encode(first)}))
        .await?;
    let reply = link.expect_json("session_accept", deadline).await?;
    handshake
        .read(&decode_field(&reply, "noise")?)
        .map_err(|_| CRYPTO_FAILED)?;
    let (authenticated, session) = handshake.finish().map_err(|_| CRYPTO_FAILED)?;
    if &authenticated != peer {
        return Err(CRYPTO_FAILED);
    }
    Ok(session)
}
