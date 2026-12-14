//! Pairing credentials in the OS credential store: macOS Keychain, Windows Credential Manager
//! (user-scoped, DPAPI-protected). Never written to the settings directory or logs.
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use pocket_keys_receiver_core::{
    pairing::{PUBLIC_KEY_BYTES, Registration, TRANSACTION_ID_BYTES},
    secure::StaticKeys,
};
use zeroize::Zeroizing;

const SERVICE: &str = "jp.pocketkeys.receiver.pairing";
const ACCOUNT: &str = "credentials-v1";
const VERSION: u8 = 1;
const PRIVATE_BYTES: usize = 32;
const BLOB_BYTES: usize = 1 + PRIVATE_BYTES + 1 + PUBLIC_KEY_BYTES + TRANSACTION_ID_BYTES + 8;

pub struct Credentials {
    pub keys: StaticKeys,
    pub registration: Registration,
}

fn entry() -> Result<keyring::Entry, &'static str> {
    keyring::Entry::new(SERVICE, ACCOUNT).map_err(|_| "鍵の保存場所を利用できません")
}

/// Loads stored credentials, creating and saving a new identity on first use.
pub fn load() -> Result<Credentials, &'static str> {
    match entry()?.get_secret() {
        Ok(blob) => decode(&Zeroizing::new(blob)).ok_or("保存された鍵が壊れています"),
        Err(keyring::Error::NoEntry) => {
            let credentials = Credentials {
                keys: StaticKeys::generate().map_err(|_| "鍵を作成できません")?,
                registration: Registration::None,
            };
            save(&credentials)?;
            Ok(credentials)
        }
        Err(_) => Err("保存された鍵を読み込めません"),
    }
}

pub fn save(credentials: &Credentials) -> Result<(), &'static str> {
    entry()?
        .set_secret(&encode(credentials))
        .map_err(|_| "鍵を保存できません")
}

fn encode(credentials: &Credentials) -> Zeroizing<Vec<u8>> {
    let mut blob = Zeroizing::new(Vec::with_capacity(BLOB_BYTES));
    blob.push(VERSION);
    blob.extend_from_slice(credentials.keys.private_bytes());
    let (kind, peer, transaction, expires) = match &credentials.registration {
        Registration::None => (0, [0; PUBLIC_KEY_BYTES], [0; TRANSACTION_ID_BYTES], 0),
        Registration::Provisional {
            peer,
            transaction,
            expires_at,
        } => (
            1,
            *peer,
            *transaction,
            expires_at
                .duration_since(UNIX_EPOCH)
                .map_or(0, |d| d.as_secs()),
        ),
        Registration::Registered { peer } => (2, *peer, [0; TRANSACTION_ID_BYTES], 0),
    };
    blob.push(kind);
    blob.extend_from_slice(&peer);
    blob.extend_from_slice(&transaction);
    blob.extend_from_slice(&expires.to_be_bytes());
    blob
}

fn decode(blob: &[u8]) -> Option<Credentials> {
    if blob.len() != BLOB_BYTES || blob[0] != VERSION {
        return None;
    }
    let private = Zeroizing::new(blob[1..1 + PRIVATE_BYTES].to_vec());
    let rest = &blob[1 + PRIVATE_BYTES..];
    let peer: [u8; PUBLIC_KEY_BYTES] = rest[1..1 + PUBLIC_KEY_BYTES].try_into().ok()?;
    let transaction: [u8; TRANSACTION_ID_BYTES] = rest
        [1 + PUBLIC_KEY_BYTES..1 + PUBLIC_KEY_BYTES + TRANSACTION_ID_BYTES]
        .try_into()
        .ok()?;
    let expires = u64::from_be_bytes(rest[rest.len() - 8..].try_into().ok()?);
    let registration = match rest[0] {
        0 => Registration::None,
        1 => Registration::Provisional {
            peer,
            transaction,
            expires_at: UNIX_EPOCH + Duration::from_secs(expires),
        },
        2 => Registration::Registered { peer },
        _ => return None,
    };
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

    #[test]
    fn blob_round_trips_every_registration_state_and_rejects_corruption() {
        let keys = StaticKeys::generate().unwrap();
        let private = keys.private_bytes().to_vec();
        let states = [
            Registration::None,
            Registration::Provisional {
                peer: [3; 32],
                transaction: [4; 16],
                expires_at: UNIX_EPOCH + Duration::from_secs(1_900_000_000),
            },
            Registration::Registered { peer: [5; 32] },
        ];
        for registration in states {
            let credentials = Credentials {
                keys: StaticKeys::from_private(Zeroizing::new(private.clone())).unwrap(),
                registration: registration.clone(),
            };
            let blob = encode(&credentials);
            let decoded = decode(&blob).unwrap();
            assert_eq!(decoded.registration, registration);
            assert_eq!(decoded.keys.public, keys.public);
        }
        let mut blob = encode(&Credentials {
            keys,
            registration: Registration::None,
        });
        assert!(decode(&blob[..blob.len() - 1]).is_none());
        blob[0] = 9;
        assert!(decode(&blob).is_none());
    }
}
