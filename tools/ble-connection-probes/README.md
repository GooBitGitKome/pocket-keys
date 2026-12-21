# BLE connection probes (macOS)

The Rust/btleplug and native macOS/CoreBluetooth probes inspect scan, connection, service discovery, and cleanup without hello/GATT writes, ACKs, or PC input. The native probe can optionally subscribe to notifications as described below; by default neither probe subscribes. Run one probe at a time after quitting the Receiver, with the iPhone app open. Do not send text during a probe. A passing probe does not establish that the full Receiver works.

Both probes can print local BLE identifiers and advertised names in the terminal; review output before sharing it. They do not print message content or write a log file. If multiple devices match, use `--peer <identifier>` to choose deliberately.

## Rust / btleplug

From the repository root:

```sh
cargo check --manifest-path tools/ble-connection-probes/rust/Cargo.toml --locked --offline
cargo run --manifest-path tools/ble-connection-probes/rust/Cargo.toml --locked --offline -- --attempts 2
```

The check compiles without using Bluetooth. The run scans for five seconds, allows fifteen seconds to connect, and waits two seconds between attempts by default. The Rust probe uses btleplug 0.13.5, matching the Receiver; it waits through its configured scan window rather than reproducing every production candidate-selection branch.

## Native macOS / CoreBluetooth

```sh
swiftc -typecheck tools/ble-connection-probes/native_macos_probe.swift
swift tools/ble-connection-probes/native_macos_probe.swift --scan-only
```

Typechecking does not access Bluetooth. The scan-only run lists matching advertisements without connecting. The native probe can also connect and inspect services; use `--peer UUID` when multiple candidates appear. It reports error domains/codes and phase timing but does not send input. A background callback queue can be tested with `--background-queue`.

### Notification and OS pairing experiment

This is a terminal diagnostic, not the Receiver's candidate-selection UI. First run `--scan-only` above, then explicitly choose the intended candidate UUID from its local output:

```sh
swift tools/ble-connection-probes/native_macos_probe.swift --peer YOUR-CANDIDATE-UUID --subscribe
```

The probe requires `--peer` for this experiment, subscribes to the iPhone TX characteristic, reports `subscribe_ready`, `subscribe_error`, or `subscribe_timeout`, then disconnects. It sends no hello, text, keyboard or pointer operation. The OS may display a pairing prompt; a prompt is not guaranteed. Subscription success does not establish the peer's identity, the authentication method, or encryption status. It does not delete existing pairing information. Identifiers and advertised names are personal metadata; do not share raw output without review.

Keep the regular Receiver stopped while running the probe. Existing iPhone installations must have the experimental encryption-required characteristic settings for this test; otherwise subscription success does not test that requirement.

## Interpreting results

- `scan_selected` absent: matching advertisement was not observed.
- `connect_timeout` before `connect_ready`: the BLE link did not complete in time.
- `connect_ready` followed by `services_error`: the link formed but service discovery failed.
- `required_gatt_missing`: the expected service or characteristic was absent.
- `disconnect_error` or `link_up_after_cleanup`: cleanup did not confirm disconnection.

The probes omit the Receiver's hello, protocol, and OS-input stages; the native probe tests notification subscription only when explicitly requested. Compare results on the same Mac and iPhone, with the same power and foreground state, and keep the Receiver stopped between runs. The production connection code is in [`discovery.rs`](../../apps/pc-receiver/src-tauri/src/discovery.rs) and [`session.rs`](../../apps/pc-receiver/src-tauri/src/session.rs). The Python probe and Receiver source are retired; dated investigations are indexed in the [documentation guide](../../docs/README.md).
