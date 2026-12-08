# Design

## Context

The Receiver currently scans and connects automatically, subscribes to TX and sends an unauthenticated hello. The iPhone accepts that hello as ready. Identifier pins are not cryptographic credentials. The experimental branch requires encrypted GATT access, but a pairing prompt was not observed; the connection's security properties remain unverified.

## Goals / Non-Goals

**Goals:** Authenticate a single peer on both sides, explicitly confirm initial registration, preserve automatic reconnection only after registration, and protect the session's data and operations on iOS, macOS and Windows.

**Non-Goals:** Multiple registered peers, cloud accounts, silent legacy fallback, or claiming that an OS pairing prompt alone proves peer identity.

## Decisions

- Unregistered devices wait for explicit registration; selection and confirmation happen on both screens. Derive a short comparison value from the actual authenticated handshake transcript, with bounded attempts and expiration. Reject mismatches and cancellation.
- Store peer credentials only after both approvals and authenticated key confirmation. Specify crash-safe and asymmetric completion recovery during protocol selection; never promote an incomplete registration to trusted.
- Each reconnect authenticates the stored peer using fresh handshake state. Protect subsequent messages against modification, injection, replay and downgrade, with unique nonces and authenticated session context. No application input or ready state precedes authentication. Include ACKs, capabilities and pointer traffic in the protected session.
- Evaluate reviewed, interoperable protocols and implementations rather than inventing cryptography. Rust snow and a shared Rust core for iOS via FFI are candidates only; Swift Noise identifies itself as proof of concept and is not approved. Establish transcript-bound confirmation and threat model through security review before implementation.
- Use Keychain on Apple platforms and evaluate user-scoped Windows DPAPI for private credentials; do not use machine-wide DPAPI. Exclude credentials from configuration backup, logs and diagnostics. Storage failure is fail-closed.
- Retain existing BLE transport where viable. Validate encryption, MTU fragmentation, lost/out-of-order traffic, timeout and reconnection on physical Windows and macOS. No assumption that an OS pairing dialog appears.
- Break legacy unauthenticated compatibility: update both sides, require registration, never convert existing identifier pins into trusted credentials. Preserve unrelated data. Establish protocol versioning and downgrade protection before implementation.
- Revocation immediately disables the local session; unilateral revocation produces an authentication failure at the other peer and explicit recovery, never automatic re-pairing.

## Risks / Trade-offs

- A comparison code requires accessible presentation and correct user comparison; choose its length, attempt limits and expiry based on a documented attack model and review.
- FFI and platform key storage add build and operational complexity; Windows and iOS compatibility are not established.
- Disconnects or crashes during approval and storage can leave asymmetric state. Recovery must be tested without insecure fallback.
- BLE encryption requirements may affect compatibility and OS prompting differently; validate rather than assume.
- A compromised endpoint or malicious software running as the same user is outside what peer pairing alone can prevent.
