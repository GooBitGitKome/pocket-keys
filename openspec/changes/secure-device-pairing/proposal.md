# Proposal

## Why

Automatic BLE connection and identifier pinning do not establish an authenticated peer. The experimental encryption requirement did not produce a pairing prompt in the user's device test and does not establish the required peer authentication.

## What Changes

- Require explicit initial registration: the PC displays a fresh random PIN for entry on the iPhone, with a PAKE-based exchange and confirmation on both devices; allow one registered peer per device.
- Authenticate every reconnection and protect subsequent messages; reject input and connected status before authentication.
- Support explicit revocation and recovery when only one side retains registration.
- Investigate iOS, macOS and Windows interoperability, secure key storage, accessibility and physical BLE behavior before selecting cryptographic implementation.
- **BREAKING:** Existing unauthenticated peers cannot connect; update both applications and register again. No insecure fallback.

## Capabilities

### New Capabilities

- `secure-device-pairing`: Registration, authenticated sessions, revocation, and recovery for a single iPhone and PC.

### Modified Capabilities

None in the existing OpenSpec inventory.

## Impact

Changes span iOS BLE/UI and protected key storage, Rust Receiver BLE/session, desktop UI, Windows and macOS secure storage, protocol documentation and cross-platform tests. Existing drafts, history and settings must remain intact; existing identifier pins are not authenticated registrations and must not be migrated as such. Physical Windows and macOS verification and security review are required.
