# Design

## Context

See `proposal.md` for the macOS symptom. FACT: iOS `SessionManager` sends one queued message at a time and waits for ACK; rapid shortcut taps can accumulate behind one stalled action. A final timeout currently calls `finish`, which then starts the next queued action. FACT: the Rust BLE notification loop calls `Processor::receive` synchronously; macOS input is dispatched to the AppKit main thread and waited on; the loop updates/emits UI status before writing the ACK. FACT: iOS shortcut logging writes a JSONL event synchronously on the main actor. None of these observations alone proves the reported cause. The existing tests cover retry and deduplication but not end-to-end burst latency.

## Goals / Non-Goals

**Goals:** Find the delay stage with reproducible synthetic macOS input, optimize the measured bottleneck, and prevent timed-out queued shortcuts from later appearing as a burst while retaining ordering and duplicate protection.

**Non-Goals:** Change Protocol 2 frames or ACK format; implement key-repeat or OS-specific BS semantics; change clipboard text paste, iPhone local editing, Windows input behavior, saved data, or application identity.

## Decisions

1. **Instrument before restructuring.** Add bounded, content-free monotonic durations for iPhone enqueue→send start→transport completion→ACK/failure and PC notification→frame completion→main-thread dispatch→input completion→ACK write. Correlate synthetic operations by message UUID, without comparing unsynchronized absolute device clocks. Keep detailed timing opt-in for development and avoid blocking input if diagnostics fail. Alternative: optimize the first suspicious function without evidence; that risks masking the actual queue or BLE delay.
2. **Preserve the serial input/ACK contract.** Keep one ordered ordinary-input processor and ACK after OS input. Do not move enigo calls off the macOS main thread. For a shortcut's final timeout, fail queued shortcuts with explicit results instead of starting them after the stall; the current in-flight action remains uncertain and must not be silently reissued with a new ID. On BLE disconnect, retain the existing queued-failure behavior. Alternative: execute many keys concurrently; that can reorder BS and other keys or invalidate duplicate results.
3. **Optimize only the measured stage.** If iPhone main-actor file logging dominates, move event persistence off the key-tap path while retaining metadata-only records. If PC status emission before ACK dominates, defer/coalesce nonessential connected-state UI emissions until after ACK without delaying error visibility. If macOS main-thread dispatch or per-action enigo initialization dominates, reduce repeated work on that thread while preserving foreground/permission checks and key release on failure. If BLE notification/ACK I/O dominates, address that path without changing wire framing or blindly increasing timeouts. Record evidence before selecting a branch.
4. **Expose pending and failure state.** Show a concise shortcut pending/busy state and a final failure on iPhone. Do not print the key label or text in logs. A delayed action that has not received ACK must remain distinguishable from one completed successfully. Avoid presenting a failed timeout as proof that no PC key event occurred.

## Risks / Trade-offs

- A timed-out in-flight key may have reached the PC even if its ACK did not; clearing later queued shortcuts avoids a later burst but does not prove the current key was not executed. Explain this in the failure state and test with ACK loss.
- Deferring UI updates could hide permission/input errors; always preserve the error result and deliver status after the ACK path.
- Instrumentation or filesystem logging could add the latency being measured; use bounded in-memory timing and compare instrumented with uninstrumented runs.
- macOS timing on one machine does not establish Windows or all BLE adapters; run shared unit tests on both CI platforms and label physical results by host.

## Migration Plan

No persistence or wire migration. Implement diagnostics and failure handling behind the existing message types, run focused tests, then compare baseline and changed builds on the same Mac, iPhone, focused synthetic editor, and tap sequence. If timing worsens or key ordering changes, revert the optimization while retaining the diagnostic findings. Do not install or boot an iOS Simulator for this work without separate approval.
