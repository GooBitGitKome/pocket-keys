//! Pairing PIN policy and persistent registration state. No BLE or storage side effects.
use std::time::{Duration, Instant, SystemTime};

pub const PIN_DIGITS: usize = 6;
pub const PIN_LIFETIME: Duration = Duration::from_secs(5 * 60);
pub const MAX_PIN_ATTEMPTS: u8 = 5;
pub const TRANSACTION_ID_BYTES: usize = 16;
pub const PUBLIC_KEY_BYTES: usize = 32;
pub const RECOVERY_PROOF_BYTES: usize = 32;

/// One-time 6-digit decimal PIN. Not `Debug`/`Clone` so it cannot leak into logs by accident.
pub struct Pin([u8; PIN_DIGITS]);

impl Pin {
    /// Uniformly random PIN from the OS CSPRNG.
    pub fn generate() -> Result<Self, getrandom::Error> {
        // Largest multiple of 1,000,000 that fits in u32; rejection sampling keeps every PIN equally likely.
        const LIMIT: u32 = 4_294_000_000;
        loop {
            let mut raw = [0u8; 4];
            getrandom::getrandom(&mut raw)?;
            let value = u32::from_be_bytes(raw);
            if value < LIMIT {
                return Ok(Self::from_value(value % 1_000_000));
            }
        }
    }

    /// Parses user-entered digits; rejects anything but exactly 6 ASCII digits.
    pub fn parse(text: &str) -> Option<Self> {
        let bytes: [u8; PIN_DIGITS] = text.as_bytes().try_into().ok()?;
        bytes.iter().all(u8::is_ascii_digit).then_some(Self(bytes))
    }

    fn from_value(mut value: u32) -> Self {
        let mut digits = [b'0'; PIN_DIGITS];
        for digit in digits.iter_mut().rev() {
            *digit = b'0' + (value % 10) as u8;
            value /= 10;
        }
        Self(digits)
    }

    /// ASCII digits, used as the CPace password and for display.
    pub fn as_str(&self) -> &str {
        std::str::from_utf8(&self.0).expect("ASCII digits")
    }
}

impl Drop for Pin {
    fn drop(&mut self) {
        zeroize::Zeroize::zeroize(&mut self.0);
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PinRejected {
    Expired,
    TooManyAttempts,
}

/// Expiry and failed-attempt budget of one displayed PIN. Lives only in memory: a restart invalidates the PIN.
#[derive(Debug)]
pub struct PinWindow {
    issued: Instant,
    failures: u8,
}

impl PinWindow {
    pub fn new(issued: Instant) -> Self {
        Self {
            issued,
            failures: 0,
        }
    }

    pub fn check(&self, now: Instant) -> Result<(), PinRejected> {
        if self.failures >= MAX_PIN_ATTEMPTS {
            Err(PinRejected::TooManyAttempts)
        } else if now.saturating_duration_since(self.issued) >= PIN_LIFETIME {
            Err(PinRejected::Expired)
        } else {
            Ok(())
        }
    }

    /// Counts a mismatched tag, abort, disconnect or cancellation after the iPhone answered.
    pub fn record_failure(&mut self) {
        self.failures = self.failures.saturating_add(1);
    }

    pub fn remaining_attempts(&self) -> u8 {
        MAX_PIN_ATTEMPTS.saturating_sub(self.failures)
    }

    pub fn remaining_time(&self, now: Instant) -> Duration {
        PIN_LIFETIME.saturating_sub(now.saturating_duration_since(self.issued))
    }
}

pub type PublicKey = [u8; PUBLIC_KEY_BYTES];
pub type TransactionId = [u8; TRANSACTION_ID_BYTES];
/// Value only the two parties of one registration handshake can compute (`Handshake::recovery_proof`).
pub type RecoveryProof = [u8; RECOVERY_PROOF_BYTES];

/// Constant-time comparison for recovery proofs.
pub fn proofs_match(a: &RecoveryProof, b: &RecoveryProof) -> bool {
    let diff = a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y));
    std::hint::black_box(diff) == 0
}

/// Persisted single-peer registration. Provisional expiry uses wall-clock time so it survives restarts.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Registration {
    None,
    Provisional {
        peer: PublicKey,
        transaction: TransactionId,
        proof: RecoveryProof,
        expires_at: SystemTime,
    },
    Registered {
        peer: PublicKey,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RegistrationError {
    AlreadyRegistered,
    NotProvisional,
    TransactionMismatch,
    ProofMismatch,
    Expired,
}

impl Registration {
    /// Records the peer of a completed XXpsk0 handshake, which proved PSK (and so PIN) knowledge.
    /// Only one peer: an existing registration must be removed first.
    pub fn begin(
        &mut self,
        peer: PublicKey,
        transaction: TransactionId,
        proof: RecoveryProof,
        pin_remaining: Duration,
        now: SystemTime,
    ) -> Result<(), RegistrationError> {
        if let Registration::Registered { .. } = self {
            return Err(RegistrationError::AlreadyRegistered);
        }
        *self = Registration::Provisional {
            peer,
            transaction,
            proof,
            expires_at: now + pin_remaining,
        };
        Ok(())
    }

    /// Promotes the provisional peer after an encrypted `pair_committed` in the registration session.
    pub fn commit(
        &mut self,
        transaction: &TransactionId,
        now: SystemTime,
    ) -> Result<(), RegistrationError> {
        self.promote(transaction, None, now)
    }

    /// Promotes the provisional peer after a KK-authenticated `pair_recovered` carrying the proof.
    pub fn recover(
        &mut self,
        transaction: &TransactionId,
        proof: &RecoveryProof,
        now: SystemTime,
    ) -> Result<(), RegistrationError> {
        self.promote(transaction, Some(proof), now)
    }

    fn promote(
        &mut self,
        transaction: &TransactionId,
        proof: Option<&RecoveryProof>,
        now: SystemTime,
    ) -> Result<(), RegistrationError> {
        let Registration::Provisional {
            peer,
            transaction: expected,
            proof: stored,
            expires_at,
        } = *self
        else {
            return Err(RegistrationError::NotProvisional);
        };
        if now >= expires_at {
            *self = Registration::None;
            return Err(RegistrationError::Expired);
        }
        if transaction != &expected {
            return Err(RegistrationError::TransactionMismatch);
        }
        if proof.is_some_and(|proof| !proofs_match(proof, &stored)) {
            return Err(RegistrationError::ProofMismatch);
        }
        *self = Registration::Registered { peer };
        Ok(())
    }

    /// Drops an expired provisional registration; returns whether it did.
    pub fn expire(&mut self, now: SystemTime) -> bool {
        if matches!(self, Registration::Provisional { expires_at, .. } if now >= *expires_at) {
            *self = Registration::None;
            return true;
        }
        false
    }

    pub fn remove(&mut self) {
        *self = Registration::None;
    }

    /// Key allowed for a KK connection: the registered peer, or the provisional peer for recovery.
    pub fn connectable_peer(&self, now: SystemTime) -> Option<&PublicKey> {
        match self {
            Registration::Registered { peer } => Some(peer),
            Registration::Provisional {
                peer, expires_at, ..
            } if now < *expires_at => Some(peer),
            _ => None,
        }
    }

    pub fn is_registered(&self) -> bool {
        matches!(self, Registration::Registered { .. })
    }
}
