//! C ABI over `pocket_keys_receiver_core::secure` for the iPhone (CPace/Noise responder) role.
//! Handle-based: every `*_new`/`*_generate`/`*_restore`/out-handle has a matching `*_free`; functions
//! documented as consuming free their input handle themselves. Returned buffers are owned by the
//! caller and must be released with `pk_buffer_free`/`pk_buffer_list_free`, which zeroize them.
//! The declarations are mirrored in `include/pocket_keys_secure.h`.
#![allow(clippy::missing_safety_doc)]

use pocket_keys_receiver_core::pairing::{
    Pin, TransactionId, PUBLIC_KEY_BYTES, RECOVERY_PROOF_BYTES, TRANSACTION_ID_BYTES,
};
use pocket_keys_receiver_core::secure::{
    chunk_record, ChunkAssembler, Handshake, PhonePake, SecureError, Session, StaticKeys,
    CPACE_TAG_BYTES,
};
use std::{ptr, slice};
use zeroize::{Zeroize, Zeroizing};

pub const PK_OK: i32 = 0;
pub const PK_ERR_ARGUMENT: i32 = 1;
pub const PK_ERR_RANDOM: i32 = 2;
pub const PK_ERR_PAKE: i32 = 3;
pub const PK_ERR_KEY_CONFIRMATION: i32 = 4;
pub const PK_ERR_NOISE: i32 = 5;
pub const PK_ERR_INVALID_KEY: i32 = 6;
pub const PK_ERR_RECORD: i32 = 7;
pub const PK_ERR_CLOSED: i32 = 8;

fn code(error: SecureError) -> i32 {
    match error {
        SecureError::Random => PK_ERR_RANDOM,
        SecureError::Pake => PK_ERR_PAKE,
        SecureError::KeyConfirmation => PK_ERR_KEY_CONFIRMATION,
        SecureError::Noise => PK_ERR_NOISE,
        SecureError::InvalidKey => PK_ERR_INVALID_KEY,
        SecureError::Record => PK_ERR_RECORD,
        SecureError::Closed => PK_ERR_CLOSED,
    }
}

pub struct PkStaticKeys(StaticKeys);
pub struct PkPhonePake(PhonePake);
pub struct PkHandshake(Handshake);
pub struct PkSession(Session);
pub struct PkChunkAssembler(ChunkAssembler);

/// Byte buffer allocated by this library. `ptr` is null exactly when `len` is 0.
#[repr(C)]
pub struct PkBuffer {
    pub ptr: *mut u8,
    pub len: usize,
}

impl PkBuffer {
    const EMPTY: Self = Self {
        ptr: ptr::null_mut(),
        len: 0,
    };

    /// Never reallocates in place: `into_boxed_slice` would shrink spare capacity with `realloc`,
    /// which may leave plaintext in freed memory. Such a buffer is copied into an exact allocation
    /// and the original (including its spare capacity) is wiped before it is dropped.
    fn new(mut bytes: Vec<u8>) -> Self {
        let boxed: Box<[u8]> = if bytes.len() == bytes.capacity() {
            bytes.into_boxed_slice()
        } else {
            let exact = Box::from(bytes.as_slice());
            bytes.zeroize();
            exact
        };
        if boxed.is_empty() {
            return Self::EMPTY;
        }
        let len = boxed.len();
        Self {
            ptr: Box::into_raw(boxed).cast::<u8>(),
            len,
        }
    }
}

#[repr(C)]
pub struct PkBufferList {
    pub items: *mut PkBuffer,
    pub count: usize,
}

impl PkBufferList {
    const EMPTY: Self = Self {
        items: ptr::null_mut(),
        count: 0,
    };

    fn new(buffers: Vec<Vec<u8>>) -> Self {
        if buffers.is_empty() {
            return Self::EMPTY;
        }
        let boxed = buffers
            .into_iter()
            .map(PkBuffer::new)
            .collect::<Vec<_>>()
            .into_boxed_slice();
        let count = boxed.len();
        Self {
            items: Box::into_raw(boxed).cast::<PkBuffer>(),
            count,
        }
    }
}

/// Borrowed input bytes; null is accepted only for an empty input.
unsafe fn input<'a>(data: *const u8, len: usize) -> Option<&'a [u8]> {
    if len == 0 {
        Some(&[])
    } else if data.is_null() {
        None
    } else {
        Some(slice::from_raw_parts(data, len))
    }
}

unsafe fn put<T>(out: *mut *mut T, value: T) {
    *out = Box::into_raw(Box::new(value));
}

unsafe fn free<T>(handle: *mut T) {
    if !handle.is_null() {
        drop(Box::from_raw(handle));
    }
}

/// Zeroizes and releases a buffer returned by this library.
#[no_mangle]
pub unsafe extern "C" fn pk_buffer_free(buffer: PkBuffer) {
    if buffer.ptr.is_null() {
        return;
    }
    let mut owned = Box::from_raw(ptr::slice_from_raw_parts_mut(buffer.ptr, buffer.len));
    owned.zeroize();
}

#[no_mangle]
pub unsafe extern "C" fn pk_buffer_list_free(list: PkBufferList) {
    if list.items.is_null() {
        return;
    }
    let owned = Box::from_raw(ptr::slice_from_raw_parts_mut(list.items, list.count));
    for buffer in owned.into_vec() {
        pk_buffer_free(buffer);
    }
}

/// Creates a new long-term X25519 identity.
#[no_mangle]
pub unsafe extern "C" fn pk_static_keys_generate(out: *mut *mut PkStaticKeys) -> i32 {
    if out.is_null() {
        return PK_ERR_ARGUMENT;
    }
    match StaticKeys::generate() {
        Ok(keys) => {
            put(out, PkStaticKeys(keys));
            PK_OK
        }
        Err(e) => code(e),
    }
}

/// Restores an identity from its 32-byte private key (as stored in the Keychain).
#[no_mangle]
pub unsafe extern "C" fn pk_static_keys_restore(
    private_key: *const u8,
    private_key_len: usize,
    out: *mut *mut PkStaticKeys,
) -> i32 {
    let Some(private) = input(private_key, private_key_len) else {
        return PK_ERR_ARGUMENT;
    };
    if out.is_null() {
        return PK_ERR_ARGUMENT;
    }
    match StaticKeys::from_private(Zeroizing::new(private.to_vec())) {
        Ok(keys) => {
            put(out, PkStaticKeys(keys));
            PK_OK
        }
        Err(e) => code(e),
    }
}

/// Writes the 32-byte public key to `out`.
#[no_mangle]
pub unsafe extern "C" fn pk_static_keys_public_key(keys: *const PkStaticKeys, out: *mut u8) -> i32 {
    if keys.is_null() || out.is_null() {
        return PK_ERR_ARGUMENT;
    }
    ptr::copy_nonoverlapping((*keys).0.public.as_ptr(), out, PUBLIC_KEY_BYTES);
    PK_OK
}

/// Writes the 32-byte private key to `out` for persistence. The caller must wipe its copy.
#[no_mangle]
pub unsafe extern "C" fn pk_static_keys_private_key(
    keys: *const PkStaticKeys,
    out: *mut u8,
) -> i32 {
    if keys.is_null() || out.is_null() {
        return PK_ERR_ARGUMENT;
    }
    let private = (*keys).0.private_bytes();
    ptr::copy_nonoverlapping(private.as_ptr(), out, private.len());
    PK_OK
}

#[no_mangle]
pub unsafe extern "C" fn pk_static_keys_free(keys: *mut PkStaticKeys) {
    free(keys);
}

/// Answers `pair_start` with the user's PIN: returns the CPace state, the `pair_cpace` message and its
/// 64-byte key-confirmation tag. One call per PIN entry; the PIN must be exactly 6 ASCII digits.
#[no_mangle]
pub unsafe extern "C" fn pk_phone_pake_respond(
    pin: *const u8,
    pin_len: usize,
    pc_message: *const u8,
    pc_message_len: usize,
    out_state: *mut *mut PkPhonePake,
    out_message: *mut PkBuffer,
    out_tag: *mut u8,
) -> i32 {
    let (Some(pin), Some(pc_message)) = (input(pin, pin_len), input(pc_message, pc_message_len))
    else {
        return PK_ERR_ARGUMENT;
    };
    if out_state.is_null() || out_message.is_null() || out_tag.is_null() {
        return PK_ERR_ARGUMENT;
    }
    let Some(pin) = std::str::from_utf8(pin).ok().and_then(Pin::parse) else {
        return PK_ERR_ARGUMENT;
    };
    match PhonePake::respond(&pin, pc_message.to_vec()) {
        Ok((state, message, mut tag)) => {
            ptr::copy_nonoverlapping(tag.as_ptr(), out_tag, CPACE_TAG_BYTES);
            tag.zeroize();
            *out_message = PkBuffer::new(message);
            put(out_state, PkPhonePake(state));
            PK_OK
        }
        Err(e) => code(e),
    }
}

/// Writes the 16-byte transaction ID (the `pair_start` session ID) to `out`.
#[no_mangle]
pub unsafe extern "C" fn pk_phone_pake_transaction(state: *const PkPhonePake, out: *mut u8) -> i32 {
    if state.is_null() || out.is_null() {
        return PK_ERR_ARGUMENT;
    }
    ptr::copy_nonoverlapping((*state).0.transaction.as_ptr(), out, TRANSACTION_ID_BYTES);
    PK_OK
}

/// Consumes `state` (always freed). Verifies the PC's `pair_confirm` tag and, on success, returns the
/// XXpsk0 registration handshake (responder) for `keys`. The PSK never leaves the library.
#[no_mangle]
pub unsafe extern "C" fn pk_phone_pake_confirm(
    state: *mut PkPhonePake,
    pc_tag: *const u8,
    pc_tag_len: usize,
    keys: *const PkStaticKeys,
    out_handshake: *mut *mut PkHandshake,
) -> i32 {
    if state.is_null() {
        return PK_ERR_ARGUMENT;
    }
    let state = Box::from_raw(state).0;
    let Some(tag) = input(pc_tag, pc_tag_len) else {
        return PK_ERR_ARGUMENT;
    };
    if keys.is_null() || out_handshake.is_null() {
        return PK_ERR_ARGUMENT;
    }
    match state
        .confirm(tag)
        .and_then(|psk| Handshake::phone_register(&(*keys).0, &psk))
    {
        Ok(handshake) => {
            put(out_handshake, PkHandshake(handshake));
            PK_OK
        }
        Err(e) => code(e),
    }
}

#[no_mangle]
pub unsafe extern "C" fn pk_phone_pake_free(state: *mut PkPhonePake) {
    free(state);
}

/// Noise KK responder for `session_start`, accepting only the registered PC public key (32 bytes).
#[no_mangle]
pub unsafe extern "C" fn pk_handshake_session_accept(
    keys: *const PkStaticKeys,
    peer_public_key: *const u8,
    peer_public_key_len: usize,
    out: *mut *mut PkHandshake,
) -> i32 {
    let Some(peer) = input(peer_public_key, peer_public_key_len) else {
        return PK_ERR_ARGUMENT;
    };
    if keys.is_null() || out.is_null() {
        return PK_ERR_ARGUMENT;
    }
    let Ok(peer) = <&[u8; PUBLIC_KEY_BYTES]>::try_from(peer) else {
        return PK_ERR_INVALID_KEY;
    };
    match Handshake::phone_accept(&(*keys).0, peer) {
        Ok(handshake) => {
            put(out, PkHandshake(handshake));
            PK_OK
        }
        Err(e) => code(e),
    }
}

/// Processes the next handshake message from the PC. Any failure closes the handshake: later calls
/// return `PK_ERR_CLOSED`.
#[no_mangle]
pub unsafe extern "C" fn pk_handshake_read(
    handshake: *mut PkHandshake,
    message: *const u8,
    message_len: usize,
) -> i32 {
    let Some(message) = input(message, message_len) else {
        return PK_ERR_ARGUMENT;
    };
    if handshake.is_null() {
        return PK_ERR_ARGUMENT;
    }
    match (*handshake).0.read(message) {
        Ok(()) => PK_OK,
        Err(e) => code(e),
    }
}

/// Produces the next handshake message for the PC.
#[no_mangle]
pub unsafe extern "C" fn pk_handshake_write(
    handshake: *mut PkHandshake,
    out: *mut PkBuffer,
) -> i32 {
    if handshake.is_null() || out.is_null() {
        return PK_ERR_ARGUMENT;
    }
    match (*handshake).0.write() {
        Ok(message) => {
            *out = PkBuffer::new(message);
            PK_OK
        }
        Err(e) => code(e),
    }
}

#[no_mangle]
pub unsafe extern "C" fn pk_handshake_is_finished(handshake: *const PkHandshake) -> bool {
    !handshake.is_null() && (*handshake).0.is_finished()
}

/// Writes the 32-byte recovery proof of a finished registration handshake for its 16-byte
/// `transaction`. Call after the last message and before `pk_handshake_finish`; both sides compute
/// the same value only if they completed XXpsk0 with the same PSK.
#[no_mangle]
pub unsafe extern "C" fn pk_handshake_recovery_proof(
    handshake: *const PkHandshake,
    transaction: *const u8,
    transaction_len: usize,
    out: *mut u8,
) -> i32 {
    let Some(transaction) = input(transaction, transaction_len) else {
        return PK_ERR_ARGUMENT;
    };
    if handshake.is_null() || out.is_null() {
        return PK_ERR_ARGUMENT;
    }
    let Ok(transaction) = <&TransactionId>::try_from(transaction) else {
        return PK_ERR_ARGUMENT;
    };
    match (*handshake).0.recovery_proof(transaction) {
        Ok(mut proof) => {
            ptr::copy_nonoverlapping(proof.as_ptr(), out, RECOVERY_PROOF_BYTES);
            proof.zeroize();
            PK_OK
        }
        Err(e) => code(e),
    }
}

/// Consumes `handshake` (always freed). Writes the authenticated PC static key (32 bytes) and returns
/// the transport session.
#[no_mangle]
pub unsafe extern "C" fn pk_handshake_finish(
    handshake: *mut PkHandshake,
    out_peer_public_key: *mut u8,
    out_session: *mut *mut PkSession,
) -> i32 {
    if handshake.is_null() {
        return PK_ERR_ARGUMENT;
    }
    let handshake = Box::from_raw(handshake).0;
    if out_peer_public_key.is_null() || out_session.is_null() {
        return PK_ERR_ARGUMENT;
    }
    match handshake.finish() {
        Ok((peer, session)) => {
            ptr::copy_nonoverlapping(peer.as_ptr(), out_peer_public_key, PUBLIC_KEY_BYTES);
            put(out_session, PkSession(session));
            PK_OK
        }
        Err(e) => code(e),
    }
}

#[no_mangle]
pub unsafe extern "C" fn pk_handshake_free(handshake: *mut PkHandshake) {
    free(handshake);
}

/// Encrypts one JSON message into ordered Noise records. Any error closes the session.
#[no_mangle]
pub unsafe extern "C" fn pk_session_seal(
    session: *mut PkSession,
    message: *const u8,
    message_len: usize,
    out_records: *mut PkBufferList,
) -> i32 {
    let Some(message) = input(message, message_len) else {
        return PK_ERR_ARGUMENT;
    };
    if session.is_null() || out_records.is_null() {
        return PK_ERR_ARGUMENT;
    }
    match (*session).0.seal(message) {
        Ok(records) => {
            *out_records = PkBufferList::new(records);
            PK_OK
        }
        Err(e) => code(e),
    }
}

/// Decrypts the next record. `out_message` stays empty until the last record of a message arrives.
/// Any error closes the session permanently.
#[no_mangle]
pub unsafe extern "C" fn pk_session_open(
    session: *mut PkSession,
    record: *const u8,
    record_len: usize,
    out_message: *mut PkBuffer,
) -> i32 {
    let Some(record) = input(record, record_len) else {
        return PK_ERR_ARGUMENT;
    };
    if session.is_null() || out_message.is_null() {
        return PK_ERR_ARGUMENT;
    }
    *out_message = PkBuffer::EMPTY;
    match (*session).0.open(record) {
        Ok(message) => {
            if let Some(message) = message {
                *out_message = PkBuffer::new(message);
            }
            PK_OK
        }
        Err(e) => code(e),
    }
}

#[no_mangle]
pub unsafe extern "C" fn pk_session_is_closed(session: *const PkSession) -> bool {
    session.is_null() || (*session).0.is_closed()
}

#[no_mangle]
pub unsafe extern "C" fn pk_session_free(session: *mut PkSession) {
    free(session);
}

/// Splits one record into `E2` frames of at most `max_frame` bytes using the per-record `counter`.
#[no_mangle]
pub unsafe extern "C" fn pk_chunk_record(
    counter: u16,
    record: *const u8,
    record_len: usize,
    max_frame: usize,
    out_frames: *mut PkBufferList,
) -> i32 {
    let Some(record) = input(record, record_len) else {
        return PK_ERR_ARGUMENT;
    };
    if out_frames.is_null() {
        return PK_ERR_ARGUMENT;
    }
    match chunk_record(counter, record, max_frame) {
        Ok(frames) => {
            *out_frames = PkBufferList::new(frames);
            PK_OK
        }
        Err(e) => code(e),
    }
}

#[no_mangle]
pub extern "C" fn pk_chunk_assembler_new() -> *mut PkChunkAssembler {
    Box::into_raw(Box::new(PkChunkAssembler(ChunkAssembler::default())))
}

/// Adds one in-order `E2` frame; `out_record` stays empty until a record is complete.
#[no_mangle]
pub unsafe extern "C" fn pk_chunk_assembler_add(
    assembler: *mut PkChunkAssembler,
    frame: *const u8,
    frame_len: usize,
    out_record: *mut PkBuffer,
) -> i32 {
    let Some(frame) = input(frame, frame_len) else {
        return PK_ERR_ARGUMENT;
    };
    if assembler.is_null() || out_record.is_null() {
        return PK_ERR_ARGUMENT;
    }
    *out_record = PkBuffer::EMPTY;
    match (*assembler).0.add(frame) {
        Ok(record) => {
            if let Some(record) = record {
                *out_record = PkBuffer::new(record);
            }
            PK_OK
        }
        Err(e) => code(e),
    }
}

#[no_mangle]
pub unsafe extern "C" fn pk_chunk_assembler_free(assembler: *mut PkChunkAssembler) {
    free(assembler);
}
