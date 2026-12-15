# Tasks

## 1. Security and interoperability investigation

- [ ] 1.1 Define the PIN/PAKE threat model, PIN entropy, expiration, attempt limits, bilateral key confirmation and asymmetric registration recovery; obtain security review before selecting a protocol.
- [x] 1.2 Evaluate reviewed interoperable PAKE and transport implementations, including Snow composition and Rust shared-core feasibility on iOS and Windows, licensing and dependency review; record selection and protocol version/downgrade rules.
- [ ] 1.3 Verify physical iPhone–Mac and iPhone–Windows BLE encryption, OS pairing behavior, characteristic access, MTU, fragmentation and disconnect behavior without assuming a system prompt.
- [ ] 1.4 Validate Keychain and user-scoped Windows DPAPI credential lifecycle, access failures, reinstall and user-account behavior.

## 2. Registration and authenticated transport

- [x] 2.1 Implement explicit single-peer registration, candidate selection, accessible PC PIN display and iPhone PIN entry, cancellation and expiration on iOS and desktop.
- [x] 2.2 Implement reviewed authenticated handshake, durable peer credentials and crash-safe recovery; prevent incomplete registration from becoming trusted.
- [x] 2.3 Authenticate every reconnect and protect all session messages against modification, injection, replay and downgrade before allowing input or connected status.
- [x] 2.4 Implement bilateral and unilateral revocation, immediate session shutdown and explicit recovery; reject legacy peers without insecure fallback.
- [x] 2.5 Preserve unrelated drafts, history and settings during upgrade; do not convert existing peer pins into authenticated credentials or export secrets in backups and logs.

## 3. Verification and documentation

- [ ] 3.1 Add deterministic cross-platform protocol and integration tests for success, incorrect PIN, rejection, expiry, rate limits and restarts, interruption at each registration stage, storage failures, replay, tampering, downgrade and unauthorized input.
- [ ] 3.2 Verify real iPhone–Mac and iPhone–Windows first registration, reconnect, restart, one-sided revocation and recovery; verify input, pointer, accessibility and keyboard workflows.
- [ ] 3.3 Update specification, protocol, user guides and Unreleased changelog with migration, security boundaries and platform limitations; obtain security review of the final implementation.
