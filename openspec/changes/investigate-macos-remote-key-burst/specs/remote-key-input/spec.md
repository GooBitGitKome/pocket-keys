# Spec Delta

## Purpose

iPhoneからmacOSまたはWindowsのPCへ送るショートカットキーを、利用者が入力結果を判断できる順序と状態で扱い、遅延・再送・切断時にも意図しない重複入力や後追いの一括実行を防ぐ。

## ADDED Requirements

### Requirement: Accepted remote key actions remain ordered and at most once within a Receiver process
The system SHALL process accepted shortcut actions in send order, return an application ACK only after each PC input attempt completes, and reuse the stored result for a retry carrying the same message ID while that result remains cached.

#### Scenario: Rapid backspaces with normal ACKs
- **WHEN** the iPhone sends several BS shortcuts rapidly while connected and each action completes
- **THEN** the PC attempts the same number of backspaces in order and each message receives one success result without a duplicate key action on retry

#### Scenario: ACK is lost after input
- **WHEN** a BS action completes on the PC but its ACK is lost and the iPhone retries the same ID
- **THEN** the PC returns the cached result without pressing BS again

### Requirement: Stalled shortcut backlog has an explicit outcome
The system SHALL make a shortcut's pending or failed state observable on the iPhone and SHALL NOT later execute queued shortcuts after a preceding shortcut has reached its final timeout or the connection is lost. A failed shortcut may be retried only by a new explicit user action.

#### Scenario: Input or ACK stalls
- **WHEN** a shortcut reaches its final send timeout while later shortcuts are queued
- **THEN** the iPhone reports the failure and fails the queued shortcuts instead of sending them as a delayed burst

#### Scenario: Connection is lost with queued shortcuts
- **WHEN** the BLE connection is lost before queued shortcuts are sent
- **THEN** the queued shortcuts fail visibly and are not replayed automatically after reconnection

### Requirement: Input latency diagnostics protect user content
The system SHALL allow a developer to distinguish iPhone queue wait, BLE send/ACK wait, PC receive, macOS input dispatch, and ACK write time using bounded metadata that excludes message text, shortcut labels, clipboard contents, and device identifiers.

#### Scenario: Slow BS operation is investigated
- **WHEN** a synthetic BS sequence is measured on macOS
- **THEN** the recorded stage durations and result category identify where delay accumulated without recording user input content

#### Scenario: Diagnostic recording fails
- **WHEN** timing metadata cannot be recorded
- **THEN** the input action and its ACK behavior remain available
