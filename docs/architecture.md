# Architecture

## System overview

```mermaid
flowchart LR
    Person --> iOSUI[SwiftUI Sender]
    iOSUI --> Model[KeyboardModel / SessionManager]
    Model --> BLEiOS[CoreBluetooth Peripheral]
    BLEiOS <-->|Protocol 2 BLE GATT| BLEPC[Rust Receiver BLE Central]
    BLEPC --> Core[Framing / Message validation / Processor]
    Core --> Input[macOS or Windows input adapter]
    Input --> Target[Focused PC application]
    Input <--> Clipboard[System clipboard]
    Menu[Tauri + React menu] --> BLEPC
    Model --> Stores[iOS drafts / presets / history]
```

The iPhone is the BLE Peripheral and the PC is the Central. The product uses local BLE and has no cloud backend. The iOS UI controls explicit sending; a success ACK means the Receiver input action completed, not that the target app saved the text.

## iOS components

`apps/ios/` contains the SwiftUI application, CoreBluetooth transport, and Core stores. `KeyboardModel` owns editor/send state; `SessionManager` handles ACK timeout and retry. `BLETransport` provides the Peripheral service. `ShortcutStore`, `PhraseTemplateStore`, and `SentTextHistoryStore` own local data; draft and history files use iOS file protection. `ConfigurationBackup` validates preset/template/preference export and import. `PocketAppearance` and color assets provide light/dark semantic styling.

`SessionManager` sends ordinary messages serially. If a shortcut finally times out, it fails queued shortcuts before starting another; the current message ID remains unchanged across retries. Its operation log records queue wait, BLE callback time, ACK wait, and queue depth without input content. The Receiver keeps the latest 12 duration samples for processing, macOS main-thread dispatch, input, status update, and ACK write; its menu displays them after the next status refresh.

Experiment Mode entry is hidden. Models, protected records, and export code remain in iOS Core for historical data, but the Rust PC Receiver does not support the PC study workflow. Root `Package.swift` builds iOS Core for tests and does not build the Xcode app.

## PC components

| Area | Responsibility |
|---|---|
| `apps/pc-receiver/src/` | V2 chunk assembly, message validation, bounded duplicate-result cache, ACK generation |
| `apps/pc-receiver/src-tauri/src/main.rs` | App lifecycle, tray, reconnect loop |
| `apps/pc-receiver/src-tauri/src/discovery.rs`, `session.rs` | BLE scan and candidate ranking; connection, Noise KK authentication, encrypted message handling |
| `apps/pc-receiver/src-tauri/src/pairing_flow.rs` | PIN pairing (CPace + Noise XXpsk0), provisional registration and recovery |
| `apps/pc-receiver/src-tauri/src/state.rs`, `commands.rs`, `settings.rs`, `permissions.rs`, `power.rs` | Shared state and snapshots, UI commands, auto-reconnect setting, macOS permissions, power and sleep notifications |
| `apps/pc-receiver/src-tauri/src/input.rs` and platform helpers | OS key/pointer input, temporary clipboard paste, focus and permission checks |
| `apps/pc-receiver/ui/` | Connection and control menu, status, permission guidance |
| `apps/pc-receiver/tests/` | Rust core protocol/fixture regression tests |

The desktop app targets macOS and Windows. The application identifier remains `jp.pocketkeys.receiver.rust`; its app configuration is separate from the old Python Receiver's data. Closing the menu leaves the Receiver running; explicit Quit stops it. The Rust app does not advertise PC study or clipboard-readback capabilities.

## Main processing flow

```mermaid
sequenceDiagram
    participant UI as iPhone UI
    participant S as iOS Session / BLE
    participant R as Rust BLE / Processor
    participant A as OS input adapter
    participant App as Focused PC app
    UI->>S: text or shortcut + ID
    S->>R: chunked V2 message
    R->>R: assemble, validate, deduplicate
    R->>A: perform input
    A->>App: paste or key event
    R-->>S: application ACK
    S->>UI: clear text only on success
```

Text uses a temporary clipboard replacement with conditional restoration. Pointer messages are accepted only after capability negotiation. The result cache is process-local, bounded to 10 minutes/10,000 entries; it cannot guarantee exactly-once behavior across restarts.

## Compatibility, persistence, and verification

- Protocol 2 UUIDs, frames, message fields, and limits are defined in [protocol-v2.md](protocol-v2.md). `tests/fixtures/protocol.json` is shared by Rust and Swift tests. Wire changes require both implementations and fixture consumers to be reviewed.
- iOS presets, templates, drafts, history, and historical study records remain in their existing locations. The source cleanup does not delete old Python PC logs or study SQLite files and does not migrate them into Rust.
- Receiver diagnostics must contain metadata only. Message bodies, clipboard content, and shortcut labels must not enter operation logs.
- Rust core tests, desktop compilation/tests, UI build, Swift core tests, and unsigned generic-iOS compilation are CI checks. Physical BLE, OS input, IME, accessibility, and long-term power behavior require separate device validation.
