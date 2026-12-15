//! Pairing credentials in the OS credential store; never written to the settings directory or logs.
//! macOS: a generic password in the user's Keychain (via `keyring`). Windows: a generic credential in
//! the user's Credential Manager, written with `CredWriteW` and `CRED_PERSIST_LOCAL_MACHINE` so it
//! stays on this computer instead of roaming with the user profile.
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use pocket_keys_receiver_core::{
    pairing::{PUBLIC_KEY_BYTES, RECOVERY_PROOF_BYTES, Registration, TRANSACTION_ID_BYTES},
    secure::StaticKeys,
};
use zeroize::Zeroizing;

const SERVICE: &str = "jp.pocketkeys.receiver.pairing";
const ACCOUNT: &str = "credentials-v1";
/// Registrations from the XXpsk0 pairing, with their recovery proof.
const VERSION: u8 = 2;
/// XXpsk3-era blob: only the identity key is kept; its registration must be paired again.
const LEGACY_VERSION: u8 = 1;
const PRIVATE_BYTES: usize = 32;
const LEGACY_BLOB_BYTES: usize =
    1 + PRIVATE_BYTES + 1 + PUBLIC_KEY_BYTES + TRANSACTION_ID_BYTES + 8;
const BLOB_BYTES: usize = LEGACY_BLOB_BYTES + RECOVERY_PROOF_BYTES;

pub struct Credentials {
    pub keys: StaticKeys,
    pub registration: Registration,
}

/// Loads stored credentials, creating and saving a new identity on first use. An older blob is
/// re-saved in the current format.
pub fn load() -> Result<Credentials, &'static str> {
    let Some(blob) = store::read()? else {
        let credentials = Credentials {
            keys: StaticKeys::generate().map_err(|_| "鍵を作成できません")?,
            registration: Registration::None,
        };
        save(&credentials)?;
        return Ok(credentials);
    };
    let credentials = decode(&blob).ok_or("保存された鍵が壊れています")?;
    if blob[0] != VERSION {
        save(&credentials)?;
    }
    Ok(credentials)
}

pub fn save(credentials: &Credentials) -> Result<(), &'static str> {
    store::write(&encode(credentials))
}

/// Version, private key, registration kind, peer, transaction, recovery proof, expiry (big-endian
/// seconds since the Unix epoch). Fields a registration does not use are zero.
fn encode(credentials: &Credentials) -> Zeroizing<Vec<u8>> {
    let mut blob = Zeroizing::new(Vec::with_capacity(BLOB_BYTES));
    blob.push(VERSION);
    blob.extend_from_slice(credentials.keys.private_bytes());
    match &credentials.registration {
        Registration::None => blob.push(0),
        Registration::Provisional {
            peer,
            transaction,
            proof,
            expires_at,
        } => {
            blob.push(1);
            blob.extend_from_slice(peer);
            blob.extend_from_slice(transaction);
            blob.extend_from_slice(proof);
            let expires = expires_at
                .duration_since(UNIX_EPOCH)
                .map_or(0, |d| d.as_secs());
            blob.extend_from_slice(&expires.to_be_bytes());
        }
        Registration::Registered { peer } => {
            blob.push(2);
            blob.extend_from_slice(peer);
        }
    }
    blob.resize(BLOB_BYTES, 0);
    blob
}

fn decode(blob: &[u8]) -> Option<Credentials> {
    let registration = match (*blob.first()?, blob.len()) {
        (LEGACY_VERSION, LEGACY_BLOB_BYTES) => Registration::None,
        (VERSION, BLOB_BYTES) => {
            let (kind, record) = blob[1 + PRIVATE_BYTES..].split_first()?;
            let (peer, record) = record.split_first_chunk::<PUBLIC_KEY_BYTES>()?;
            let (transaction, record) = record.split_first_chunk::<TRANSACTION_ID_BYTES>()?;
            let (proof, record) = record.split_first_chunk::<RECOVERY_PROOF_BYTES>()?;
            let expires = u64::from_be_bytes(*record.first_chunk::<8>()?);
            match kind {
                0 => Registration::None,
                1 => Registration::Provisional {
                    peer: *peer,
                    transaction: *transaction,
                    proof: *proof,
                    expires_at: UNIX_EPOCH.checked_add(Duration::from_secs(expires))?,
                },
                2 => Registration::Registered { peer: *peer },
                _ => return None,
            }
        }
        _ => return None,
    };
    let private = Zeroizing::new(blob[1..1 + PRIVATE_BYTES].to_vec());
    Some(Credentials {
        keys: StaticKeys::from_private(private).ok()?,
        registration,
    })
}

/// Current wall-clock time for provisional expiry.
pub fn now() -> SystemTime {
    SystemTime::now()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn credentials(private: &[u8], registration: Registration) -> Credentials {
        Credentials {
            keys: StaticKeys::from_private(Zeroizing::new(private.to_vec())).unwrap(),
            registration,
        }
    }

    #[test]
    fn blob_round_trips_every_registration_state_and_rejects_corruption() {
        let keys = StaticKeys::generate().unwrap();
        let private = keys.private_bytes().to_vec();
        let provisional = Registration::Provisional {
            peer: [3; 32],
            transaction: [4; 16],
            proof: [6; 32],
            expires_at: UNIX_EPOCH + Duration::from_secs(1_900_000_000),
        };
        let states = [
            Registration::None,
            provisional.clone(),
            Registration::Registered { peer: [5; 32] },
        ];
        for registration in states {
            let blob = encode(&credentials(&private, registration.clone()));
            assert_eq!(blob.len(), BLOB_BYTES);
            assert_eq!(blob[0], VERSION);
            let decoded = decode(&blob).unwrap();
            assert_eq!(decoded.registration, registration);
            assert_eq!(decoded.keys.public, keys.public);
        }
        let blob = encode(&credentials(&private, provisional));
        assert!(decode(&blob[..blob.len() - 1]).is_none());
        assert!(decode(&blob[..LEGACY_BLOB_BYTES]).is_none());
        let corrupt = |index: usize, value: u8| {
            let mut copy = blob.clone();
            copy[index] = value;
            decode(&copy).is_none()
        };
        assert!(corrupt(0, 9));
        assert!(corrupt(0, LEGACY_VERSION));
        assert!(corrupt(1 + PRIVATE_BYTES, 3));
        // An expiry SystemTime cannot represent is rejected rather than panicking.
        let mut expiry = blob.clone();
        expiry[BLOB_BYTES - 8..].fill(0xff);
        assert!(decode(&expiry).is_none());
    }

    #[test]
    fn version_1_blob_keeps_the_identity_and_drops_the_registration() {
        let keys = StaticKeys::generate().unwrap();
        let mut legacy = vec![LEGACY_VERSION];
        legacy.extend_from_slice(keys.private_bytes());
        legacy.push(2);
        legacy.extend_from_slice(&[5; PUBLIC_KEY_BYTES]);
        legacy.extend_from_slice(&[0; TRANSACTION_ID_BYTES + 8]);
        assert_eq!(legacy.len(), LEGACY_BLOB_BYTES);

        let migrated = decode(&legacy).unwrap();
        assert_eq!(migrated.registration, Registration::None);
        assert_eq!(migrated.keys.public, keys.public);
        let resaved = encode(&migrated);
        assert_eq!(resaved[0], VERSION);
        let reloaded = decode(&resaved).unwrap();
        assert_eq!(reloaded.registration, Registration::None);
        assert_eq!(reloaded.keys.public, keys.public);

        legacy.push(0);
        assert!(decode(&legacy).is_none());
    }
}
