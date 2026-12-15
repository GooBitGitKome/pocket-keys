//! PC role from the shared core against the iPhone role driven only through the C ABI.
use pocket_keys_receiver_core::{
    pairing::Pin,
    secure::{chunk_record, ChunkAssembler, Handshake, PcPake, Session, StaticKeys},
    MAX_MESSAGE_BYTES,
};
use pocket_keys_secure_ffi::*;
use std::ptr;

struct Phone {
    keys: *mut PkStaticKeys,
}

impl Drop for Phone {
    fn drop(&mut self) {
        unsafe { pk_static_keys_free(self.keys) }
    }
}

impl Phone {
    fn new() -> Self {
        let mut keys = ptr::null_mut();
        assert_eq!(unsafe { pk_static_keys_generate(&mut keys) }, PK_OK);
        Self { keys }
    }

    fn public(&self) -> [u8; 32] {
        let mut out = [0u8; 32];
        assert_eq!(
            unsafe { pk_static_keys_public_key(self.keys, out.as_mut_ptr()) },
            PK_OK
        );
        out
    }
}

fn take(buffer: PkBuffer) -> Vec<u8> {
    let bytes = if buffer.ptr.is_null() {
        Vec::new()
    } else {
        unsafe { std::slice::from_raw_parts(buffer.ptr, buffer.len) }.to_vec()
    };
    unsafe { pk_buffer_free(buffer) };
    bytes
}

fn take_list(list: PkBufferList) -> Vec<Vec<u8>> {
    let items = if list.items.is_null() {
        Vec::new()
    } else {
        unsafe { std::slice::from_raw_parts(list.items, list.count) }
            .iter()
            .map(|b| unsafe { std::slice::from_raw_parts(b.ptr, b.len) }.to_vec())
            .collect()
    };
    unsafe { pk_buffer_list_free(list) };
    items
}

fn hs_read(hs: *mut PkHandshake, message: &[u8]) -> i32 {
    unsafe { pk_handshake_read(hs, message.as_ptr(), message.len()) }
}

fn hs_write(hs: *mut PkHandshake) -> Vec<u8> {
    let mut out = PkBuffer {
        ptr: ptr::null_mut(),
        len: 0,
    };
    assert_eq!(unsafe { pk_handshake_write(hs, &mut out) }, PK_OK);
    take(out)
}

fn hs_proof(hs: *const PkHandshake, transaction: &[u8]) -> Result<[u8; 32], i32> {
    let mut out = [0u8; 32];
    match unsafe {
        pk_handshake_recovery_proof(hs, transaction.as_ptr(), transaction.len(), out.as_mut_ptr())
    } {
        PK_OK => Ok(out),
        status => Err(status),
    }
}

fn hs_finish(hs: *mut PkHandshake) -> ([u8; 32], *mut PkSession) {
    let mut peer = [0u8; 32];
    let mut session = ptr::null_mut();
    assert_eq!(
        unsafe { pk_handshake_finish(hs, peer.as_mut_ptr(), &mut session) },
        PK_OK
    );
    (peer, session)
}

/// iPhone side of `pair_start` → `pair_cpace`; returns (state, message, tag) or the status code.
fn respond(pin: &str, pc_message: &[u8]) -> Result<(*mut PkPhonePake, Vec<u8>, [u8; 64]), i32> {
    let mut state = ptr::null_mut();
    let mut message = PkBuffer {
        ptr: ptr::null_mut(),
        len: 0,
    };
    let mut tag = [0u8; 64];
    let status = unsafe {
        pk_phone_pake_respond(
            pin.as_ptr(),
            pin.len(),
            pc_message.as_ptr(),
            pc_message.len(),
            &mut state,
            &mut message,
            tag.as_mut_ptr(),
        )
    };
    if status != PK_OK {
        return Err(status);
    }
    Ok((state, take(message), tag))
}

/// Phone encrypts and E2-frames one message; the PC reassembles and decrypts it.
fn phone_to_pc(
    phone: *mut PkSession,
    counter: &mut u16,
    pc: &mut Session,
    pc_frames: &mut ChunkAssembler,
    message: &[u8],
    max_frame: usize,
) -> Vec<u8> {
    let mut records = PkBufferList {
        items: ptr::null_mut(),
        count: 0,
    };
    assert_eq!(
        unsafe { pk_session_seal(phone, message.as_ptr(), message.len(), &mut records) },
        PK_OK
    );
    let mut opened = None;
    for record in take_list(records) {
        let mut frames = PkBufferList {
            items: ptr::null_mut(),
            count: 0,
        };
        assert_eq!(
            unsafe {
                pk_chunk_record(
                    *counter,
                    record.as_ptr(),
                    record.len(),
                    max_frame,
                    &mut frames,
                )
            },
            PK_OK
        );
        *counter = counter.wrapping_add(1);
        let mut assembled = None;
        for frame in take_list(frames) {
            assert!(frame.len() <= max_frame);
            assembled = pc_frames.add(&frame).unwrap();
        }
        opened = pc.open(&assembled.unwrap()).unwrap();
    }
    opened.unwrap()
}

/// PC encrypts and E2-frames one message; the phone reassembles and decrypts it through the FFI.
fn pc_to_phone(
    pc: &mut Session,
    counter: &mut u16,
    phone: *mut PkSession,
    assembler: *mut PkChunkAssembler,
    message: &[u8],
) -> Result<Vec<u8>, i32> {
    let mut opened = Vec::new();
    for record in pc.seal(message).unwrap() {
        let mut assembled = Vec::new();
        for frame in chunk_record(*counter, &record, 512).unwrap() {
            let mut out = PkBuffer {
                ptr: ptr::null_mut(),
                len: 0,
            };
            let status =
                unsafe { pk_chunk_assembler_add(assembler, frame.as_ptr(), frame.len(), &mut out) };
            if status != PK_OK {
                return Err(status);
            }
            assembled = take(out);
        }
        *counter = counter.wrapping_add(1);
        let mut out = PkBuffer {
            ptr: ptr::null_mut(),
            len: 0,
        };
        let status =
            unsafe { pk_session_open(phone, assembled.as_ptr(), assembled.len(), &mut out) };
        if status != PK_OK {
            return Err(status);
        }
        opened = take(out);
    }
    Ok(opened)
}

/// Full CPace + XXpsk0 registration; returns PC keys, PC session and phone session.
fn register(
    phone: &Phone,
    pc_pin: &str,
    phone_pin: &str,
) -> Result<(StaticKeys, Session, *mut PkSession), String> {
    let pc_keys = StaticKeys::generate().unwrap();
    let pc = PcPake::start(&Pin::parse(pc_pin).unwrap()).unwrap();
    let transaction = pc.transaction;
    let (state, message, tag) = respond(phone_pin, &pc.message).unwrap();
    let mut phone_transaction = [0u8; 16];
    assert_eq!(
        unsafe { pk_phone_pake_transaction(state, phone_transaction.as_mut_ptr()) },
        PK_OK
    );
    assert_eq!(phone_transaction, transaction);
    let (pc_tag, psk) = match pc.finish(message, &tag) {
        Ok(v) => v,
        Err(e) => {
            unsafe { pk_phone_pake_free(state) };
            return Err(format!("{e:?}"));
        }
    };
    let mut phone_hs = ptr::null_mut();
    assert_eq!(
        unsafe {
            pk_phone_pake_confirm(
                state,
                pc_tag.as_ptr(),
                pc_tag.len(),
                phone.keys,
                &mut phone_hs,
            )
        },
        PK_OK
    );
    let mut pc_hs = Handshake::pc_register(&pc_keys, &psk).unwrap();
    assert_eq!(hs_read(phone_hs, &pc_hs.write().unwrap()), PK_OK);
    pc_hs.read(&hs_write(phone_hs)).unwrap();
    assert_eq!(hs_read(phone_hs, &pc_hs.write().unwrap()), PK_OK);
    assert!(unsafe { pk_handshake_is_finished(phone_hs) });
    let pc_proof = pc_hs.recovery_proof(&transaction).unwrap();
    assert_eq!(hs_proof(phone_hs, &transaction), Ok(pc_proof));
    assert_eq!(hs_proof(phone_hs, &transaction[..15]), Err(PK_ERR_ARGUMENT));
    let (pc_sees, pc_session) = pc_hs.finish().unwrap();
    let (phone_sees, phone_session) = hs_finish(phone_hs);
    assert_eq!(pc_sees, phone.public());
    assert_eq!(phone_sees, pc_keys.public);
    Ok((pc_keys, pc_session, phone_session))
}

#[test]
fn registration_then_encrypted_traffic_both_directions() {
    let phone = Phone::new();
    let (_, mut pc, phone_session) = register(&phone, "482915", "482915").unwrap();
    let assembler = pk_chunk_assembler_new();
    let (mut up, mut down) = (0u16, 0u16);
    let mut pc_frames = ChunkAssembler::default();
    let commit = br#"{"type":"pair_commit","pairing_version":1}"#;
    assert_eq!(
        pc_to_phone(&mut pc, &mut down, phone_session, assembler, commit).unwrap(),
        commit
    );
    let reply = br#"{"type":"pair_committed","pairing_version":1}"#;
    assert_eq!(
        phone_to_pc(phone_session, &mut up, &mut pc, &mut pc_frames, reply, 20),
        reply
    );
    unsafe {
        pk_chunk_assembler_free(assembler);
        pk_session_free(phone_session);
    }
}

#[test]
fn wrong_pin_fails_and_forged_pc_tag_is_rejected() {
    let phone = Phone::new();
    let Err(error) = register(&phone, "482915", "482916") else {
        panic!("wrong PIN registered");
    };
    assert!(error.contains("KeyConfirmation"));

    let pc = PcPake::start(&Pin::parse("111111").unwrap()).unwrap();
    let (state, _, _) = respond("111111", &pc.message).unwrap();
    let forged = [0u8; 64];
    let mut hs = ptr::null_mut();
    assert_eq!(
        unsafe { pk_phone_pake_confirm(state, forged.as_ptr(), forged.len(), phone.keys, &mut hs) },
        PK_ERR_KEY_CONFIRMATION
    );
    assert!(hs.is_null());
}

#[test]
fn responder_with_another_psk_rejects_message_one_and_closes() {
    let phone = Phone::new();
    let pin = Pin::parse("314159").unwrap();
    // The phone confirms CPace with PC A, so its registration handshake holds A's PSK.
    let pc_a = PcPake::start(&pin).unwrap();
    let (state, message, tag) = respond("314159", &pc_a.message).unwrap();
    let (pc_tag, _) = pc_a.finish(message, &tag).unwrap();
    let mut phone_hs = ptr::null_mut();
    assert_eq!(
        unsafe {
            pk_phone_pake_confirm(
                state,
                pc_tag.as_ptr(),
                pc_tag.len(),
                phone.keys,
                &mut phone_hs,
            )
        },
        PK_OK
    );

    // PC B finished its own CPace run (same PIN, different key) and starts XXpsk0 with that PSK.
    let pc_b = PcPake::start(&pin).unwrap();
    let transaction = pc_b.transaction;
    let (other, message, tag) = respond("314159", &pc_b.message).unwrap();
    unsafe { pk_phone_pake_free(other) };
    let (_, psk_b) = pc_b.finish(message, &tag).unwrap();
    let mut pc_hs = Handshake::pc_register(&StaticKeys::generate().unwrap(), &psk_b).unwrap();

    assert_eq!(hs_read(phone_hs, &pc_hs.write().unwrap()), PK_ERR_NOISE);
    let mut out = PkBuffer {
        ptr: ptr::null_mut(),
        len: 0,
    };
    assert_eq!(unsafe { pk_handshake_write(phone_hs, &mut out) }, PK_ERR_CLOSED);
    assert!(out.ptr.is_null());
    assert_eq!(hs_proof(phone_hs, &transaction), Err(PK_ERR_CLOSED));
    unsafe { pk_handshake_free(phone_hs) };
}

#[test]
fn malformed_pin_and_inputs_are_rejected() {
    let pc = PcPake::start(&Pin::parse("123456").unwrap()).unwrap();
    for bad in ["12345", "1234567", "12a456", "１２３４５６"] {
        assert_eq!(
            respond(bad, &pc.message).err(),
            Some(PK_ERR_ARGUMENT),
            "{bad}"
        );
    }
    assert_eq!(respond("123456", &[1, 2, 3]).err(), Some(PK_ERR_PAKE));
    let mut keys = ptr::null_mut();
    assert_eq!(
        unsafe { pk_static_keys_restore(ptr::null(), 32, &mut keys) },
        PK_ERR_ARGUMENT
    );
    let short = [1u8; 31];
    assert_eq!(
        unsafe { pk_static_keys_restore(short.as_ptr(), short.len(), &mut keys) },
        PK_ERR_INVALID_KEY
    );
    assert!(keys.is_null());
}

#[test]
fn restored_keys_reconnect_with_kk_and_impostor_pc_fails() {
    let phone = Phone::new();
    let (pc_keys, _, registration) = register(&phone, "246810", "246810").unwrap();
    unsafe { pk_session_free(registration) };

    // Simulate a Keychain round trip of the phone's private key.
    let mut private = [0u8; 32];
    assert_eq!(
        unsafe { pk_static_keys_private_key(phone.keys, private.as_mut_ptr()) },
        PK_OK
    );
    let mut restored = ptr::null_mut();
    assert_eq!(
        unsafe { pk_static_keys_restore(private.as_ptr(), 32, &mut restored) },
        PK_OK
    );
    let restored = Phone { keys: restored };
    assert_eq!(restored.public(), phone.public());

    let accept = |pc: &StaticKeys| -> (Handshake, *mut PkHandshake) {
        let mut hs = ptr::null_mut();
        assert_eq!(
            unsafe {
                pk_handshake_session_accept(restored.keys, pc_keys.public.as_ptr(), 32, &mut hs)
            },
            PK_OK
        );
        (Handshake::pc_connect(pc, &restored.public()).unwrap(), hs)
    };

    let (mut pc_hs, phone_hs) = accept(&pc_keys);
    assert_eq!(hs_read(phone_hs, &pc_hs.write().unwrap()), PK_OK);
    pc_hs.read(&hs_write(phone_hs)).unwrap();
    let (peer, phone_session) = hs_finish(phone_hs);
    assert_eq!(peer, pc_keys.public);
    let (_, mut pc) = pc_hs.finish().unwrap();
    let assembler = pk_chunk_assembler_new();
    let (mut up, mut down) = (0u16, 0u16);
    let mut pc_frames = ChunkAssembler::default();
    let hello = br#"{"type":"hello","version":2}"#;
    assert_eq!(
        pc_to_phone(&mut pc, &mut down, phone_session, assembler, hello).unwrap(),
        hello
    );
    let big = vec![b'a'; MAX_MESSAGE_BYTES];
    assert_eq!(
        phone_to_pc(phone_session, &mut up, &mut pc, &mut pc_frames, &big, 185),
        big
    );
    unsafe {
        pk_chunk_assembler_free(assembler);
        pk_session_free(phone_session);
    }

    let impostor = StaticKeys::generate().unwrap();
    let (mut pc_hs, phone_hs) = accept(&impostor);
    assert_eq!(hs_read(phone_hs, &pc_hs.write().unwrap()), PK_ERR_NOISE);
    unsafe { pk_handshake_free(phone_hs) };

    let mut hs = ptr::null_mut();
    assert_eq!(
        unsafe { pk_handshake_session_accept(restored.keys, pc_keys.public.as_ptr(), 31, &mut hs) },
        PK_ERR_INVALID_KEY
    );
}

#[test]
fn replayed_or_tampered_records_close_the_phone_session() {
    let phone = Phone::new();
    let (_, mut pc, phone_session) = register(&phone, "975310", "975310").unwrap();
    let record = pc.seal(b"{}").unwrap().remove(0);
    let open = |bytes: &[u8]| {
        let mut out = PkBuffer {
            ptr: ptr::null_mut(),
            len: 0,
        };
        let status =
            unsafe { pk_session_open(phone_session, bytes.as_ptr(), bytes.len(), &mut out) };
        (status, take(out))
    };
    assert_eq!(open(&record), (PK_OK, b"{}".to_vec()));
    assert_eq!(open(&record).0, PK_ERR_NOISE);
    assert!(unsafe { pk_session_is_closed(phone_session) });
    let next = pc.seal(b"{}").unwrap().remove(0);
    assert_eq!(open(&next).0, PK_ERR_CLOSED);
    unsafe { pk_session_free(phone_session) };

    let assembler = pk_chunk_assembler_new();
    let frames = chunk_record(1, &[1, 2, 3], 20).unwrap();
    let mut out = PkBuffer {
        ptr: ptr::null_mut(),
        len: 0,
    };
    assert_eq!(
        unsafe { pk_chunk_assembler_add(assembler, frames[0].as_ptr(), frames[0].len(), &mut out) },
        PK_ERR_RECORD,
        "counter must start at 0"
    );
    unsafe { pk_chunk_assembler_free(assembler) };
}
