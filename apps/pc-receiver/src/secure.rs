//! CPace + Noise pairing, Noise KK sessions and encrypted record framing (docs/protocol-v2.md draft).
//! Draft construction; not independently reviewed. No BLE or storage side effects.
use crate::pairing::{
    Pin, PublicKey, RecoveryProof, TransactionId, PUBLIC_KEY_BYTES, RECOVERY_PROOF_BYTES,
    TRANSACTION_ID_BYTES,
};
use crate::MAX_MESSAGE_BYTES;
use pake_cpace::{CPace, ChannelIdentifier, SessionAD, UnverifiedNegotiation};
use zeroize::{Zeroize, Zeroizing};

pub const PAIRING_VERSION: u8 = 1;
/// psk0: the PSK is mixed before the first message, so each side proves PIN knowledge in the
/// first message it sends and static keys are never revealed to a party without the PSK.
const REGISTER_PATTERN: &str = "Noise_XXpsk0_25519_ChaChaPoly_BLAKE2s";
const SESSION_PATTERN: &str = "Noise_KK_25519_ChaChaPoly_BLAKE2s";
/// Prologues bind the protocol version and handshake purpose into every transcript.
const REGISTER_PROLOGUE: &[u8] = b"pocketkeys pairing_version=1 register";
const SESSION_PROLOGUE: &[u8] = b"pocketkeys pairing_version=1 session";
const RECOVERY_LABEL: &[u8] = b"pocketkeys recover v1";
const CPACE_CONTEXT: &[&[u8]] = &[b"pocketkeys-pairing-v1"];
const PSK_LABEL: &[u8] = b"pocketkeys noise psk v1";
pub const CPACE_TAG_BYTES: usize = 64;
const NOISE_MAX_MESSAGE: usize = 65_535;
const NOISE_TAG_BYTES: usize = 16;
pub const RECORD_HEADER_BYTES: usize = 8;
pub const MAX_RECORD_PAYLOAD: usize = NOISE_MAX_MESSAGE - NOISE_TAG_BYTES - RECORD_HEADER_BYTES;
pub const MAX_RECORDS_PER_MESSAGE: usize = MAX_MESSAGE_BYTES.div_ceil(MAX_RECORD_PAYLOAD);
pub const CHUNK_HEADER_BYTES: usize = 8;
const CHUNK_MAGIC: &[u8; 2] = b"E2";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SecureError {
    Random,
    Pake,
    KeyConfirmation,
    Noise,
    InvalidKey,
    Record,
    Closed,
}

impl From<snow::Error> for SecureError {
    fn from(_: snow::Error) -> Self {
        SecureError::Noise
    }
}

fn channel() -> ChannelIdentifier<'static> {
    ChannelIdentifier {
        id_a: b"pc",
        id_b: b"ios",
        extra_context: CPACE_CONTEXT,
    }
}

/// Noise PSK derived only from a CPace key that passed key confirmation.
pub struct Psk(Zeroizing<[u8; 32]>);

impl Psk {
    fn from_confirmed(mut key: [u8; 64]) -> Self {
        let mac = Zeroizing::new(hmac_sha512::HMAC::mac(PSK_LABEL, &key));
        key.zeroize();
        let mut psk = Zeroizing::new([0u8; 32]);
        psk.copy_from_slice(&mac[..32]);
        Psk(psk)
    }
}

/// PC side of CPace (initiator). `message` is sent in `pair_start`.
pub struct PcPake {
    cpace: CPace,
    pub transaction: TransactionId,
    pub message: Vec<u8>,
}

impl PcPake {
    pub fn start(pin: &Pin) -> Result<Self, SecureError> {
        let mut transaction = [0u8; TRANSACTION_ID_BYTES];
        getrandom::getrandom(&mut transaction).map_err(|_| SecureError::Random)?;
        let cpace = CPace::new(
            &transaction,
            pin.as_str().as_bytes(),
            &channel(),
            &SessionAD {
                session_id: transaction,
            },
        )
        .map_err(|_| SecureError::Random)?;
        let message = cpace.message().to_vec();
        Ok(Self {
            cpace,
            transaction,
            message,
        })
    }

    /// Verifies the iPhone's tag; returns the PC tag for `pair_confirm` and the Noise PSK.
    pub fn finish(
        self,
        phone_message: Vec<u8>,
        phone_tag: &[u8],
    ) -> Result<([u8; CPACE_TAG_BYTES], Psk), SecureError> {
        let (negotiation, _) = self
            .cpace
            .initiator_process_message::<SessionAD>(phone_message)
            .map_err(|_| SecureError::Pake)?;
        let tag = negotiation.tag();
        let key = negotiation
            .verify_tag(phone_tag)
            .map_err(|_| SecureError::KeyConfirmation)?;
        Ok((tag, Psk::from_confirmed(key)))
    }
}

/// iPhone side of CPace (responder); kept in Rust so both roles share one tested implementation.
pub struct PhonePake {
    negotiation: UnverifiedNegotiation,
    pub transaction: TransactionId,
}

impl PhonePake {
    /// Returns the state plus the message and tag for `pair_cpace`.
    pub fn respond(
        pin: &Pin,
        pc_message: Vec<u8>,
    ) -> Result<(Self, Vec<u8>, [u8; CPACE_TAG_BYTES]), SecureError> {
        let (processed, ad) = CPace::responder_process_message::<SessionAD>(pc_message)
            .map_err(|_| SecureError::Pake)?;
        let transaction = ad.session_id;
        let cpace = CPace::new(
            &transaction,
            pin.as_str().as_bytes(),
            &channel(),
            &SessionAD {
                session_id: transaction,
            },
        )
        .map_err(|_| SecureError::Random)?;
        let message = cpace.message().to_vec();
        let negotiation = processed.finish(cpace).map_err(|_| SecureError::Pake)?;
        let tag = negotiation.tag();
        Ok((
            Self {
                negotiation,
                transaction,
            },
            message,
            tag,
        ))
    }

    pub fn confirm(self, pc_tag: &[u8]) -> Result<Psk, SecureError> {
        let key = self
            .negotiation
            .verify_tag(pc_tag)
            .map_err(|_| SecureError::KeyConfirmation)?;
        Ok(Psk::from_confirmed(key))
    }
}

/// Long-term X25519 identity. The private key is zeroized on drop.
pub struct StaticKeys {
    private: Zeroizing<Vec<u8>>,
    pub public: PublicKey,
}

impl StaticKeys {
    pub fn generate() -> Result<Self, SecureError> {
        let pair = snow::Builder::new(REGISTER_PATTERN.parse()?).generate_keypair()?;
        Self::from_private(Zeroizing::new(pair.private))
    }

    /// Restores stored keys; rejects malformed lengths before handing them to Snow.
    pub fn from_private(private: Zeroizing<Vec<u8>>) -> Result<Self, SecureError> {
        if private.len() != PUBLIC_KEY_BYTES {
            return Err(SecureError::InvalidKey);
        }
        use snow::resolvers::CryptoResolver as _;
        let mut kp = snow::resolvers::DefaultResolver
            .resolve_dh(&snow::params::DHChoice::Curve25519)
            .ok_or(SecureError::InvalidKey)?;
        kp.set(&private);
        let public = kp.pubkey().try_into().map_err(|_| SecureError::InvalidKey);
        // Snow's key pair does not zeroize; overwrite the private copy before it is dropped.
        kp.set(&[0u8; PUBLIC_KEY_BYTES]);
        Ok(Self {
            private,
            public: public?,
        })
    }

    pub fn private_bytes(&self) -> &[u8] {
        &self.private
    }
}

/// Noise handshake for registration (XXpsk0) or connection (KK). The PC is always the initiator.
/// Any failure closes it: every later call returns `Closed`.
pub struct Handshake(Option<snow::HandshakeState>);

impl Handshake {
    pub fn pc_register(keys: &StaticKeys, psk: &Psk) -> Result<Self, SecureError> {
        Ok(Self(Some(
            snow::Builder::new(REGISTER_PATTERN.parse()?)
                .prologue(REGISTER_PROLOGUE)?
                .local_private_key(&keys.private)?
                .psk(0, &psk.0)?
                .build_initiator()?,
        )))
    }

    pub fn phone_register(keys: &StaticKeys, psk: &Psk) -> Result<Self, SecureError> {
        Ok(Self(Some(
            snow::Builder::new(REGISTER_PATTERN.parse()?)
                .prologue(REGISTER_PROLOGUE)?
                .local_private_key(&keys.private)?
                .psk(0, &psk.0)?
                .build_responder()?,
        )))
    }

    pub fn pc_connect(keys: &StaticKeys, peer: &PublicKey) -> Result<Self, SecureError> {
        Ok(Self(Some(
            snow::Builder::new(SESSION_PATTERN.parse()?)
                .prologue(SESSION_PROLOGUE)?
                .local_private_key(&keys.private)?
                .remote_public_key(peer)?
                .build_initiator()?,
        )))
    }

    pub fn phone_accept(keys: &StaticKeys, peer: &PublicKey) -> Result<Self, SecureError> {
        Ok(Self(Some(
            snow::Builder::new(SESSION_PATTERN.parse()?)
                .prologue(SESSION_PROLOGUE)?
                .local_private_key(&keys.private)?
                .remote_public_key(peer)?
                .build_responder()?,
        )))
    }

    fn state(&mut self) -> Result<&mut snow::HandshakeState, SecureError> {
        self.0.as_mut().ok_or(SecureError::Closed)
    }

    pub fn write(&mut self) -> Result<Vec<u8>, SecureError> {
        let mut out = vec![0u8; NOISE_MAX_MESSAGE];
        match self.state()?.write_message(&[], &mut out) {
            Ok(len) => {
                out.truncate(len);
                Ok(out)
            }
            Err(_) => {
                self.0 = None;
                Err(SecureError::Noise)
            }
        }
    }

    /// Handshake payloads are always empty; any payload is rejected.
    pub fn read(&mut self, message: &[u8]) -> Result<(), SecureError> {
        let mut out = Zeroizing::new(vec![0u8; NOISE_MAX_MESSAGE]);
        match self.state()?.read_message(message, &mut out) {
            Ok(0) => Ok(()),
            _ => {
                self.0 = None;
                Err(SecureError::Noise)
            }
        }
    }

    pub fn is_finished(&self) -> bool {
        self.0
            .as_ref()
            .is_some_and(snow::HandshakeState::is_handshake_finished)
    }

    /// Recovery proof bound to this registration transcript. The handshake hash depends on the PSK,
    /// so only the two parties that completed XXpsk0 can compute it. Call before `finish`.
    pub fn recovery_proof(
        &self,
        transaction: &TransactionId,
    ) -> Result<RecoveryProof, SecureError> {
        let state = self.0.as_ref().ok_or(SecureError::Closed)?;
        if !state.is_handshake_finished() {
            return Err(SecureError::Noise);
        }
        let mut input = Vec::with_capacity(RECOVERY_LABEL.len() + TRANSACTION_ID_BYTES);
        input.extend_from_slice(RECOVERY_LABEL);
        input.extend_from_slice(transaction);
        let mac = Zeroizing::new(hmac_sha512::HMAC::mac(&input, state.get_handshake_hash()));
        let mut proof = [0u8; RECOVERY_PROOF_BYTES];
        proof.copy_from_slice(&mac[..RECOVERY_PROOF_BYTES]);
        Ok(proof)
    }

    /// Returns the authenticated peer static key and the transport session.
    pub fn finish(mut self) -> Result<(PublicKey, Session), SecureError> {
        let state = self.0.take().ok_or(SecureError::Closed)?;
        let peer: PublicKey = state
            .get_remote_static()
            .ok_or(SecureError::Noise)?
            .try_into()
            .map_err(|_| SecureError::InvalidKey)?;
        let transport = state.into_transport_mode()?;
        Ok((
            peer,
            Session {
                transport: Some(transport),
                send_seq: 0,
                recv_seq: 0,
                partial: Vec::new(),
                expected_segments: 0,
            },
        ))
    }
}

/// Encrypted transport. Any failure closes it permanently; the caller must disconnect and re-handshake.
pub struct Session {
    transport: Option<snow::TransportState>,
    send_seq: u32,
    recv_seq: u32,
    partial: Vec<u8>,
    expected_segments: u16,
}

impl Session {
    /// Encrypts one application message into ordered Noise records.
    pub fn seal(&mut self, message: &[u8]) -> Result<Vec<Vec<u8>>, SecureError> {
        if message.is_empty() || message.len() > MAX_MESSAGE_BYTES {
            return Err(SecureError::Record);
        }
        let transport = self.transport.as_mut().ok_or(SecureError::Closed)?;
        let total = message.len().div_ceil(MAX_RECORD_PAYLOAD) as u16;
        let seq = self.send_seq;
        let mut records = Vec::with_capacity(total as usize);
        let mut plain =
            Zeroizing::new(Vec::with_capacity(RECORD_HEADER_BYTES + MAX_RECORD_PAYLOAD));
        for (index, part) in message.chunks(MAX_RECORD_PAYLOAD).enumerate() {
            plain.clear();
            plain.extend_from_slice(&seq.to_be_bytes());
            plain.extend_from_slice(&(index as u16).to_be_bytes());
            plain.extend_from_slice(&total.to_be_bytes());
            plain.extend_from_slice(part);
            let mut out = vec![0u8; plain.len() + NOISE_TAG_BYTES];
            match transport.write_message(&plain, &mut out) {
                Ok(len) => out.truncate(len),
                Err(_) => {
                    self.close();
                    return Err(SecureError::Noise);
                }
            }
            records.push(out);
        }
        self.send_seq = seq.wrapping_add(1);
        Ok(records)
    }

    /// Decrypts the next record; returns a complete message once all its records arrived in order.
    pub fn open(&mut self, record: &[u8]) -> Result<Option<Vec<u8>>, SecureError> {
        let result = self.open_inner(record);
        if result.is_err() {
            self.close();
        }
        result
    }

    fn open_inner(&mut self, record: &[u8]) -> Result<Option<Vec<u8>>, SecureError> {
        let transport = self.transport.as_mut().ok_or(SecureError::Closed)?;
        if record.len() > NOISE_MAX_MESSAGE || record.len() < NOISE_TAG_BYTES + RECORD_HEADER_BYTES
        {
            return Err(SecureError::Record);
        }
        let mut plain = Zeroizing::new(vec![0u8; record.len()]);
        let len = transport.read_message(record, &mut plain)?;
        let (header, body) = plain[..len].split_at(RECORD_HEADER_BYTES);
        let seq = u32::from_be_bytes(header[0..4].try_into().expect("4 bytes"));
        let index = u16::from_be_bytes(header[4..6].try_into().expect("2 bytes"));
        let total = u16::from_be_bytes(header[6..8].try_into().expect("2 bytes"));
        let first = self.partial.is_empty() && self.expected_segments == 0;
        if seq != self.recv_seq
            || total == 0
            || total as usize > MAX_RECORDS_PER_MESSAGE
            || body.is_empty()
            || (first && index != 0)
            || (!first
                && (total != self.expected_segments || index as usize != self.received_segments()))
        {
            return Err(SecureError::Record);
        }
        if index + 1 < total && body.len() != MAX_RECORD_PAYLOAD {
            return Err(SecureError::Record);
        }
        if first {
            // Reserve the whole message once so growth never leaves plaintext in freed buffers.
            let expected = (total as usize * MAX_RECORD_PAYLOAD).min(MAX_MESSAGE_BYTES);
            self.partial.reserve_exact(expected);
        }
        self.partial.extend_from_slice(body);
        if self.partial.len() > MAX_MESSAGE_BYTES {
            return Err(SecureError::Record);
        }
        self.expected_segments = total;
        if index + 1 == total {
            self.recv_seq = seq.wrapping_add(1);
            self.expected_segments = 0;
            return Ok(Some(std::mem::take(&mut self.partial)));
        }
        Ok(None)
    }

    fn received_segments(&self) -> usize {
        self.partial.len() / MAX_RECORD_PAYLOAD
    }

    pub fn is_closed(&self) -> bool {
        self.transport.is_none()
    }

    pub fn close(&mut self) {
        self.transport = None;
        self.partial.zeroize();
        self.partial.clear();
        self.expected_segments = 0;
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        self.close();
    }
}

/// Splits one Noise record into BLE frames: `E2`, record counter (u16), chunk index (u16), total (u16).
pub fn chunk_record(
    counter: u16,
    record: &[u8],
    max_frame: usize,
) -> Result<Vec<Vec<u8>>, SecureError> {
    if max_frame <= CHUNK_HEADER_BYTES || record.is_empty() {
        return Err(SecureError::Record);
    }
    let body = max_frame - CHUNK_HEADER_BYTES;
    let total = record.len().div_ceil(body);
    let total = u16::try_from(total).map_err(|_| SecureError::Record)?;
    Ok(record
        .chunks(body)
        .enumerate()
        .map(|(index, part)| {
            let mut frame = Vec::with_capacity(CHUNK_HEADER_BYTES + part.len());
            frame.extend_from_slice(CHUNK_MAGIC);
            frame.extend_from_slice(&counter.to_be_bytes());
            frame.extend_from_slice(&(index as u16).to_be_bytes());
            frame.extend_from_slice(&total.to_be_bytes());
            frame.extend_from_slice(part);
            frame
        })
        .collect())
}

/// Reassembles in-order E2 frames of consecutive records. Any gap or mismatch is an error.
#[derive(Default)]
pub struct ChunkAssembler {
    counter: u16,
    next_index: u16,
    total: u16,
    buffer: Vec<u8>,
}

impl ChunkAssembler {
    pub fn add(&mut self, frame: &[u8]) -> Result<Option<Vec<u8>>, SecureError> {
        if frame.len() <= CHUNK_HEADER_BYTES || &frame[..2] != CHUNK_MAGIC {
            return Err(SecureError::Record);
        }
        let counter = u16::from_be_bytes([frame[2], frame[3]]);
        let index = u16::from_be_bytes([frame[4], frame[5]]);
        let total = u16::from_be_bytes([frame[6], frame[7]]);
        let starting = self.next_index == 0;
        if counter != self.counter
            || index != self.next_index
            || total == 0
            || (!starting && total != self.total)
            || self.buffer.len() + frame.len() - CHUNK_HEADER_BYTES > NOISE_MAX_MESSAGE
        {
            return Err(SecureError::Record);
        }
        self.total = total;
        self.buffer.extend_from_slice(&frame[CHUNK_HEADER_BYTES..]);
        self.next_index += 1;
        if self.next_index == total {
            self.next_index = 0;
            self.counter = self.counter.wrapping_add(1);
            return Ok(Some(std::mem::take(&mut self.buffer)));
        }
        Ok(None)
    }
}
