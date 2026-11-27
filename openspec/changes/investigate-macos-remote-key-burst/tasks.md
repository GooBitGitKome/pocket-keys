# Tasks

## 1. Reproduce and locate the delay

- [ ] 1.1 Define a synthetic macOS test sequence of 20 rapid BS taps and a mixed BS/arrow sequence in a dedicated editor; record iPhone/PC versions, BLE state, focus, observed order, and approximate stall window without user text or device IDs. Verify a baseline report states whether the burst was reproduced and distinguishes observation from inference.
- [x] 1.2 Add bounded, content-free per-stage timing for iPhone shortcut enqueue, queue start, BLE completion, ACK/failure, and queue depth; verify fake-transport tests cover normal, delayed, retry, and disconnect paths and that no key label or text enters diagnostics.
- [x] 1.3 Add bounded timing for PC frame completion, macOS main-thread dispatch, input completion, status emission, and ACK write; verify synthetic processor/desktop tests and a code review show diagnostics cannot block input or expose content. Update the engineering investigation note with stage definitions.

## 2. Prevent delayed shortcut replay

- [x] 2.1 On a shortcut's final timeout, fail queued shortcuts before starting another one; preserve the uncertain current message ID and existing normal ordering. Verify Swift fake-scheduler tests show no queued BS is sent after final timeout, while normal rapid taps and ACK-loss retry remain ordered and at most once.
- [x] 2.2 Expose pending and final failure state on the iPhone shortcut UI without suggesting a timed-out key definitely did not reach the PC. Verify view/model tests or targeted UI inspection cover pending, success, timeout, and disconnect; update `docs/usage.md` and `docs/specification.md` for observable behavior.

## 3. Optimize the measured bottleneck

- [ ] 3.1 Compare stage timings from baseline runs and select only the stage that accounts for the stall: iPhone synchronous logging/queue, PC pre-ACK status emission, macOS main-thread input setup, or BLE notification/ACK I/O. Record the evidence and selected change in `docs/engineering/`; if no stage is isolated, record UNKNOWN and do not perform speculative hot-path restructuring.
- [ ] 3.2 Implement the smallest measured optimization while keeping macOS enigo on the AppKit main thread, serial execution, foreground/permission checks, ACK-after-input, and key release on errors. Verify focused Swift/Rust regression tests and before/after stage measurements on the same synthetic sequence; update architecture/development notes only for changed internals.

## 4. Integration review

- [x] 4.1 Run Swift tests, Rust core/desktop tests and checks, UI build, version check, OpenSpec strict validation, and `git diff --check`; report exact commands, results, and any unavailable iOS build or native Windows check.
- [ ] 4.2 Repeat the synthetic BS and mixed-key sequence on the same macOS/iPhone pair, compare baseline and changed timings, confirm ordered once-only effects and no delayed queued burst after failure, and document remaining BLE/OS uncertainty. Do not install or boot Simulator runtimes without separate approval.
