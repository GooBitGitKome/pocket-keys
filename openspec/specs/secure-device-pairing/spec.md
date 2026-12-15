# secure-device-pairing Specification

## Purpose

Establish an explicitly approved, authenticated relationship between one iPhone and one PC and protect subsequent input sessions.

## Requirements

### Requirement: Explicit single-peer registration

Each device SHALL allow at most one registered peer. An unregistered Receiver SHALL NOT automatically connect for ordinary use; registration SHALL require explicit initiation and candidate selection, a fresh random 6-digit PIN displayed on the PC and entered on the iPhone, and authenticated key confirmation on both devices using a password-authenticated key exchange. The PIN SHALL NOT be transmitted in plaintext or retained after registration.

#### Scenario: Successful registration
- **WHEN** the user enters the PC's PIN on the iPhone and both peers complete authenticated key confirmation before registration expires
- **THEN** both devices register the verified peer only after authenticated confirmation and enable an authenticated session

#### Scenario: Registration rejected or interrupted
- **WHEN** the PIN is incorrect, either user cancels, registration expires, or communication is interrupted before completion
- **THEN** ordinary input remains disabled and incomplete registration is not treated as trusted

#### Scenario: PIN guessing attempts
- **WHEN** 5 attempts with the PIN fail or are aborted, or 5 minutes pass since the PIN was displayed
- **THEN** the PIN is invalidated and a new explicit registration is required; the limit applies across disconnects and restarts

#### Scenario: PIN issued
- **WHEN** the PC starts a registration
- **THEN** it displays a uniformly random 6-digit decimal PIN from a cryptographically secure generator, valid for 5 minutes and at most 5 attempts

#### Scenario: Another device is registered
- **WHEN** a user wishes to register another peer
- **THEN** the existing registration must be removed before the new registration completes

### Requirement: Authenticated session and protected operations

Registered peers SHALL authenticate each connection before indicating an operational connection or accepting input. Session messages SHALL be protected against modification, injection, replay and downgrade. Failed authentication SHALL fail closed.

#### Scenario: Registered peer reconnects
- **WHEN** a registered peer is discovered and successfully authenticated using fresh session state
- **THEN** the devices may reconnect automatically and enable input

#### Scenario: Unauthenticated or legacy peer connects
- **WHEN** a peer cannot complete the required authentication or supports only the legacy protocol
- **THEN** the connection is not operational and text, shortcut and pointer input are not executed

#### Scenario: Modified or replayed message
- **WHEN** a session message fails integrity or replay validation
- **THEN** it is rejected without executing the requested operation

### Requirement: Revocation and recovery

Either device SHALL allow its user to revoke its registration and disable its current authenticated session. A stale registration at the other device SHALL NOT permit input or trigger automatic registration.

#### Scenario: One-sided revocation
- **WHEN** one device revokes its peer and the other attempts to reconnect
- **THEN** authentication fails and the user is guided to explicitly remove the stale registration and register again

### Requirement: Credential protection and migration

Private credentials SHALL be protected by platform secure storage, excluded from configuration backups and logs, and unavailable for use when storage fails. Existing identifier pins SHALL NOT be treated as authenticated credentials; existing drafts, history and unrelated settings SHALL be preserved.

#### Scenario: Existing installation upgrades
- **WHEN** an installation without authenticated credentials is upgraded
- **THEN** it requires explicit registration before input and preserves unrelated stored data

#### Scenario: Credential access fails
- **WHEN** the application cannot safely access or persist the registration credentials
- **THEN** it reports the failure and does not enable an unauthenticated session
