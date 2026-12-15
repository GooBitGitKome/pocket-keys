use pocket_keys_receiver_core::{
    pairing::{
        Pin, PinRejected, PinWindow, Registration, RegistrationError, MAX_PIN_ATTEMPTS,
        PIN_LIFETIME,
    },
    secure::{
        chunk_record, ChunkAssembler, Handshake, PcPake, PhonePake, Psk, SecureError, Session,
        StaticKeys, MAX_RECORDS_PER_MESSAGE,
    },
    MAX_MESSAGE_BYTES,
};
use std::time::{Duration, Instant, SystemTime};

fn pin(text: &str) -> Pin {
    Pin::parse(text).unwrap()
}

/// Runs CPace with the given PINs and returns both confirmed PSKs.
fn cpace(pc_pin: &str, phone_pin: &str) -> Result<([u8; 16], Psk, Psk), SecureError> {
    let pc = PcPake::start(&pin(pc_pin))?;
    let transaction = pc.transaction;
    let (phone, phone_msg, phone_tag) = PhonePake::respond(&pin(phone_pin), pc.message.clone())?;
    assert_eq!(phone.transaction, transaction);
    let (pc_tag, pc_psk) = pc.finish(phone_msg, &phone_tag)?;
    let phone_psk = phone.confirm(&pc_tag)?;
    Ok((transaction, pc_psk, phone_psk))
}

/// Runs CPace with the PC and iPhone PINs, then XXpsk0 registration.
fn register(
    pc_pin: &str,
    phone_pin: &str,
) -> Result<(StaticKeys, StaticKeys, Session, Session), SecureError> {
    let pc_keys = StaticKeys::generate()?;
    let phone_keys = StaticKeys::generate()?;
    let (transaction, pc_psk, phone_psk) = cpace(pc_pin, phone_pin)?;
    let mut i = Handshake::pc_register(&pc_keys, &pc_psk)?;
    let mut r = Handshake::phone_register(&phone_keys, &phone_psk)?;
    r.read(&i.write()?)?;
    i.read(&r.write()?)?;
    r.read(&i.write()?)?;
    assert!(i.is_finished() && r.is_finished());
    assert_eq!(
        i.recovery_proof(&transaction)?,
        r.recovery_proof(&transaction)?
    );
    let (pc_sees, pc_session) = i.finish()?;
    let (phone_sees, phone_session) = r.finish()?;
    assert_eq!(pc_sees, phone_keys.public);
    assert_eq!(phone_sees, pc_keys.public);
    Ok((pc_keys, phone_keys, pc_session, phone_session))
}

fn connect(
    pc: &StaticKeys,
    phone: &StaticKeys,
    phone_trusts: &[u8; 32],
) -> Result<(Session, Session), SecureError> {
    let mut i = Handshake::pc_connect(pc, &phone.public)?;
    let mut r = Handshake::phone_accept(phone, phone_trusts)?;
    r.read(&i.write()?)?;
    i.read(&r.write()?)?;
    Ok((i.finish()?.1, r.finish()?.1))
}

#[test]
fn pin_is_six_digits_and_parse_is_strict() {
    for _ in 0..200 {
        let p = Pin::generate().unwrap();
        assert_eq!(p.as_str().len(), 6);
        assert!(p.as_str().bytes().all(|b| b.is_ascii_digit()));
    }
    assert_eq!(pin("000123").as_str(), "000123");
    for bad in ["12345", "1234567", "12a456", "１２３４５６", " 23456"] {
        assert!(Pin::parse(bad).is_none(), "{bad}");
    }
}

#[test]
fn pin_window_expires_after_five_minutes_and_five_failures() {
    let start = Instant::now();
    let mut window = PinWindow::new(start);
    assert_eq!(
        window.check(start + PIN_LIFETIME - Duration::from_millis(1)),
        Ok(())
    );
    assert_eq!(
        window.check(start + PIN_LIFETIME),
        Err(PinRejected::Expired)
    );
    for _ in 1..MAX_PIN_ATTEMPTS {
        window.record_failure();
    }
    assert_eq!(window.remaining_attempts(), 1);
    assert_eq!(window.check(start), Ok(()));
    window.record_failure();
    assert_eq!(window.check(start), Err(PinRejected::TooManyAttempts));
}

#[test]
fn correct_pin_registers_both_static_keys_and_encrypts() {
    let (_, _, mut pc, mut phone) = register("482915", "482915").unwrap();
    let records = phone.seal(br#"{"type":"text"}"#).unwrap();
    assert_eq!(records.len(), 1);
    assert_eq!(
        pc.open(&records[0]).unwrap().unwrap(),
        br#"{"type":"text"}"#
    );
}

#[test]
fn wrong_pin_fails_key_confirmation_on_pc() {
    assert_eq!(
        register("482915", "482916").err(),
        Some(SecureError::KeyConfirmation)
    );
}

#[test]
fn forged_pc_tag_is_rejected_by_phone() {
    let pc = PcPake::start(&pin("111111")).unwrap();
    let (phone, _, _) = PhonePake::respond(&pin("111111"), pc.message.clone()).unwrap();
    assert_eq!(
        phone.confirm(&[0u8; 64]).err(),
        Some(SecureError::KeyConfirmation)
    );
}

#[test]
fn relay_without_psk_cannot_register_a_key_on_either_side() {
    // A relay forwards CPace untouched, so PC and iPhone share a PSK the relay never learns.
    let (transaction, pc_psk, _) = cpace("314159", "314159").unwrap();
    let (_, attacker_psk, _) = cpace("000000", "000000").unwrap();
    let pc_keys = StaticKeys::generate().unwrap();
    let attacker_keys = StaticKeys::generate().unwrap();

    // Attacker as iPhone: the PC's first message already needs the PSK, and the PC never
    // accepts a second message (with the attacker's static key) built without it.
    let mut pc = Handshake::pc_register(&pc_keys, &pc_psk).unwrap();
    let mut attacker = Handshake::phone_register(&attacker_keys, &attacker_psk).unwrap();
    let first = pc.write().unwrap();
    assert!(attacker.read(&first).is_err());
    let mut forger_pc =
        Handshake::pc_register(&StaticKeys::generate().unwrap(), &attacker_psk).unwrap();
    let mut forger = Handshake::phone_register(&attacker_keys, &attacker_psk).unwrap();
    forger.read(&forger_pc.write().unwrap()).unwrap();
    assert!(pc.read(&forger.write().unwrap()).is_err());
    assert!(!pc.is_finished());
    assert_eq!(
        pc.recovery_proof(&transaction).err(),
        Some(SecureError::Closed)
    );
    assert_eq!(pc.finish().err(), Some(SecureError::Closed));
}

#[test]
fn handshake_failure_closes_it() {
    let (_, pc_psk, phone_psk) = cpace("271828", "271828").unwrap();
    let mut pc = Handshake::pc_register(&StaticKeys::generate().unwrap(), &pc_psk).unwrap();
    let mut phone =
        Handshake::phone_register(&StaticKeys::generate().unwrap(), &phone_psk).unwrap();
    let mut first = pc.write().unwrap();
    let good = first.clone();
    first[40] ^= 1;
    assert!(phone.read(&first).is_err());
    assert_eq!(phone.read(&good).err(), Some(SecureError::Closed));
    assert_eq!(phone.write().err(), Some(SecureError::Closed));
}

#[test]
fn recovery_proof_differs_per_registration() {
    let run = |tx_pin: &str| {
        let (transaction, pc_psk, phone_psk) = cpace(tx_pin, tx_pin).unwrap();
        let mut i = Handshake::pc_register(&StaticKeys::generate().unwrap(), &pc_psk).unwrap();
        let mut r =
            Handshake::phone_register(&StaticKeys::generate().unwrap(), &phone_psk).unwrap();
        r.read(&i.write().unwrap()).unwrap();
        i.read(&r.write().unwrap()).unwrap();
        r.read(&i.write().unwrap()).unwrap();
        (
            i.recovery_proof(&transaction).unwrap(),
            i.recovery_proof(&[0u8; 16]).unwrap(),
        )
    };
    let (a, a_other_tx) = run("123123");
    let (b, _) = run("123123");
    assert_ne!(a, b);
    assert_ne!(a, a_other_tx);
}

#[test]
fn kk_connects_only_with_registered_keys() {
    let (pc, phone, _, _) = register("246810", "246810").unwrap();
    let (mut a, mut b) = connect(&pc, &phone, &pc.public).unwrap();
    let r = a.seal(b"{}").unwrap();
    assert_eq!(b.open(&r[0]).unwrap().unwrap(), b"{}");
    let impostor = StaticKeys::generate().unwrap();
    assert!(connect(&impostor, &phone, &pc.public).is_err());
}

#[test]
fn static_keys_round_trip_and_reject_bad_length() {
    let keys = StaticKeys::generate().unwrap();
    let restored =
        StaticKeys::from_private(zeroize::Zeroizing::new(keys.private_bytes().to_vec())).unwrap();
    assert_eq!(restored.public, keys.public);
    assert_eq!(
        StaticKeys::from_private(zeroize::Zeroizing::new(vec![1u8; 31])).err(),
        Some(SecureError::InvalidKey)
    );
}

#[test]
fn max_message_splits_into_records_and_reassembles() {
    let (_, _, mut pc, mut phone) = register("135790", "135790").unwrap();
    let message = vec![b'a'; MAX_MESSAGE_BYTES];
    let records = phone.seal(&message).unwrap();
    assert_eq!(records.len(), MAX_RECORDS_PER_MESSAGE);
    assert!(records.iter().all(|r| r.len() <= 65_535));
    let mut out = None;
    for r in &records {
        out = pc.open(r).unwrap();
    }
    assert_eq!(out.unwrap(), message);
    assert!(phone.seal(&vec![b'a'; MAX_MESSAGE_BYTES + 1]).is_err());
}

#[test]
fn tamper_reorder_and_replay_close_the_session() {
    let (_, _, mut pc, mut phone) = register("975310", "975310").unwrap();
    let first = phone.seal(b"1").unwrap().remove(0);
    let second = phone.seal(b"2").unwrap().remove(0);
    assert!(pc.open(&second).is_err());
    assert!(pc.is_closed());
    assert_eq!(pc.open(&first).err(), Some(SecureError::Closed));

    let (_, _, mut pc, mut phone) = register("975310", "975310").unwrap();
    let mut record = phone.seal(b"1").unwrap().remove(0);
    record[0] ^= 1;
    assert!(pc.open(&record).is_err());

    let (_, _, mut pc, mut phone) = register("975310", "975310").unwrap();
    let record = phone.seal(b"1").unwrap().remove(0);
    pc.open(&record).unwrap();
    assert!(pc.open(&record).is_err());
}

#[test]
fn chunks_reassemble_in_order_and_reject_gaps() {
    let record = (0..300u16).map(|v| v as u8).collect::<Vec<_>>();
    let mut assembler = ChunkAssembler::default();
    for counter in 0..2u16 {
        let frames = chunk_record(counter, &record, 20).unwrap();
        assert!(frames.iter().all(|f| f.len() <= 20));
        let mut out = None;
        for f in &frames {
            out = assembler.add(f).unwrap();
        }
        assert_eq!(out.unwrap(), record);
    }
    let frames = chunk_record(2, &record, 20).unwrap();
    let mut assembler2 = ChunkAssembler::default();
    assert!(
        assembler2.add(&frames[0]).is_err(),
        "counter must start at 0"
    );
    assert!(assembler.add(&frames[1]).is_err(), "missing first chunk");
    assert!(ChunkAssembler::default().add(b"V2\0\0\0\0\0\0x").is_err());
}

#[test]
fn registration_commits_only_matching_unexpired_transaction() {
    let now = SystemTime::UNIX_EPOCH + Duration::from_secs(1_000_000);
    let peer = [7u8; 32];
    let tx = [1u8; 16];
    let proof = [9u8; 32];
    let mut reg = Registration::None;
    reg.begin(peer, tx, proof, Duration::from_secs(60), now)
        .unwrap();
    assert_eq!(reg.connectable_peer(now), Some(&peer));
    assert!(!reg.is_registered());
    assert_eq!(
        reg.commit(&[2u8; 16], now),
        Err(RegistrationError::TransactionMismatch)
    );
    reg.commit(&tx, now).unwrap();
    assert!(reg.is_registered());
    assert_eq!(
        reg.begin([8u8; 32], tx, proof, Duration::from_secs(60), now),
        Err(RegistrationError::AlreadyRegistered)
    );
    reg.remove();
    assert_eq!(reg, Registration::None);

    reg.begin(peer, tx, proof, Duration::from_secs(60), now)
        .unwrap();
    assert_eq!(
        reg.recover(&tx, &[8u8; 32], now),
        Err(RegistrationError::ProofMismatch)
    );
    assert!(!reg.is_registered());
    reg.recover(&tx, &proof, now).unwrap();
    assert!(reg.is_registered());
    reg.remove();

    reg.begin(peer, tx, proof, Duration::from_secs(60), now)
        .unwrap();
    let later = now + Duration::from_secs(60);
    assert_eq!(reg.connectable_peer(later), None);
    assert_eq!(reg.commit(&tx, later), Err(RegistrationError::Expired));
    assert_eq!(reg, Registration::None);
}
