# macOS Remote Key Burst Investigation

**Status:** baseline preparation, 2026-10-31. No physical reproduction or stage timing has been collected for this change. The user reports that iPhone-triggered PC keys, particularly BS, sometimes appear unresponsive on macOS and later execute together. This report distinguishes that observation from code-based hypotheses.

## Source-verified processing path

| Stage | Verified behavior | Investigation value |
|---|---|---|
| iPhone shortcut | `ContentView.shortcutCell` calls `KeyboardModel.press`; `SessionManager` queues ordinary messages and sends one at a time | Rapid taps can wait behind an unresolved ACK. Queue length, wait duration, and each tap's outcome are not currently displayed. |
| iPhone diagnostics | `KeyboardModel.press` and `SessionManager.log` call the main-actor `EventLogger`, which writes JSONL synchronously | File I/O is a possible delay source; its impact has not been measured. |
| BLE send | `BLETransport` emits V2 frames and completes its callback after the frames are handed to CoreBluetooth | Callback completion is not proof of PC input completion. |
| PC receive | The Tauri notification loop calls `Processor::receive` synchronously | A slow input attempt can prevent this loop from reading subsequent notifications. |
| macOS input | `DesktopInput.execute` schedules `execute_direct` on the AppKit main thread and waits for its result; foreground and Accessibility checks precede the key event | Main-thread dispatch/setup or an OS input call could stall; no duration is recorded yet. |
| PC ACK | The loop updates/emits menu status after processing and then writes the application ACK with response | Status emission or ACK I/O could extend the sender's wait. |

**Inference, not confirmed cause:** serial ACK gating can explain a visible pause followed by queued keys. The specific slow stage and whether the keyboard focus changes during the pause remain unknown. The current Swift tests verify queue order, retry, and disconnect; they do not reproduce this physical macOS symptom.

## Instrumentation added after approval

The iPhone operation log now records `queue_wait_ms` (enqueue to queue start), `queue_depth` (current plus queued messages at enqueue), `ble_send_ms` (send attempt to BLE transport callback), and `ack_wait_ms` (successful BLE callback to final ACK or failure). The existing rotating JSONL file remains bounded. Retry samples represent the latest attempt; `send_latency_ms` still covers the full operation. No text or shortcut label is logged.

The Receiver retains 12 samples in memory. `frame_assembly_ms` covers first to final BLE chunk on the PC; `processing_ms` covers the final frame notification through processing/input; `dispatch_ms` covers macOS main-thread scheduling; `input_ms` covers direct OS input and checks; `status_ms` covers status update/emission; `ack_write_ms` covers the BLE write with response. Dispatch/input values are absent if no input was executed, such as a duplicate ACK. The message UUID permits correlation with iPhone metadata; samples do not identify the key or contain payloads. A sample appears in the menu after the next status update or reopening the menu. These separate clocks measure durations only; no cross-device clock comparison is implied.

## Synthetic baseline procedure

1. Record source/app version, macOS/iOS versions, Receiver connection and permission states, and whether the target editor stays focused. Do not record a device identifier or user text.
2. Open a dedicated local editor containing exactly 40 synthetic `X` characters. Place the caret at the end. Tap the iPhone BS shortcut 20 times at a steady, comfortable pace. Record whether each tap is acknowledged, the final character count, any pause, and whether actions arrive together. Repeat three times after resetting the same synthetic text.
3. In a separate run, use a synthetic line `ABCDE`, place the caret at the end, and alternate BS and left-arrow shortcuts five times. Record the final text/caret position and any out-of-order or delayed effects. Do not infer input order solely from the final text if focus changes.
4. Repeat one sequence with deliberate loss or delay of an ACK in fake-transport tests; do not simulate a physical BLE failure by changing OS permissions or interrupting real user work.
5. Once stage timing exists, record iPhone queue wait, BLE completion and ACK wait, PC frame completion, main-thread dispatch/input, menu status emission, and ACK write durations for each synthetic run. Use monotonic durations and message UUIDs; do not compare absolute clocks across devices.

For each physical run, record: iOS version, macOS version, iPhone/Receiver build versions, focused editor, BLE connection state, 20-tap result count, mixed-key order, approximate stall window, and stage-duration outliers matched by message UUID. Mark a field **UNKNOWN** when it cannot be observed. Use only the synthetic text above; do not attach an event log containing user input or device identifiers.

## Result ledger

| Check | Current result |
|---|---|
| Physical macOS/iPhone baseline | **UNKNOWN — not run in this workspace** |
| Source path inspection | **FACT — completed as above** |
| Pre-change automated baseline | **FACT — `swift test` passed 72 tests; Rust core `cargo test --locked --offline` passed 9 integration tests; version check passed. These do not measure physical key latency.** |
| Post-change automated checks | **FACT — Swift 77 tests, Rust core 10 tests, Rust desktop 3 tests, desktop check, UI build, version check, OpenSpec strict validation, formatting, and whitespace check passed. Generic iOS Xcode build could not complete because this host has no available Simulator runtime for asset catalog compilation; no runtime was installed. Native Windows build was unavailable on this macOS host. These checks do not measure physical key latency.** |
| Bottleneck and corrective optimization | **UNKNOWN — requires measured stage durations** |

**UNKNOWN — bottleneck selection and before/after latency:** the physical baseline has not been run. Keep macOS input on the AppKit main thread and defer hot-path optimization until the stage samples isolate a cause. This source change does not alter the wire format, stored user data, or an installed app.
