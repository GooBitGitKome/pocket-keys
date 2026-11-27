# PocketKeys Receiver

This is the supported PC Receiver source for macOS and Windows. It uses a Rust protocol core, a Tauri 2 desktop shell, and a React/TypeScript menu. It accepts the iPhone's protocol-2 ordinary text, shortcut, and capability-gated pointer messages over BLE and injects input into the focused PC application.

The Receiver has connection/reconnect state, pause, explicit Quit, device pinning, optional login startup, and content-free diagnostics. Closing the menu hides it while the Receiver remains running. On macOS, its access panel distinguishes Bluetooth and Accessibility permissions. The Tauri identifier `jp.pocketkeys.receiver.rust` stays stable to preserve the app's local configuration and permission identity.

The Python CLI/Tkinter Receiver, Linux/X11 support, and PC study/evaluation functions are retired. Rust does not advertise study or PC clipboard-readback capabilities. Existing installed Python study/log data and iPhone records are not deleted or imported.

## Development checks

From the repository root, run:

```sh
cargo test --manifest-path apps/pc-receiver/Cargo.toml --locked
cargo check --manifest-path apps/pc-receiver/src-tauri/Cargo.toml --locked
cargo test --manifest-path apps/pc-receiver/src-tauri/Cargo.toml --locked
npm ci --prefix apps/pc-receiver
npm run check:versions --prefix apps/pc-receiver
npm run build --prefix apps/pc-receiver
```

These compile/test the app without running a BLE session or injecting input. To start a development Receiver, use `npm run tauri --prefix apps/pc-receiver -- dev`. It can connect and inject real input, so use a dedicated test target and synthetic text. To create a local app/installer artifact, use `npm run tauri --prefix apps/pc-receiver -- build`. Neither command establishes a signed or published release.

The core integration tests use shared synthetic fixtures from `tests/fixtures/`, so build from a full repository checkout. The frontend build requires Node.js/npm; the desktop crate requires a Rust toolchain and platform Tauri prerequisites. On Windows, use the MSVC toolchain, C++ build tools, and WebView2. This repository's CI checks macOS and Windows compilation, but native Windows and full physical input regression remain unverified.

## Connection and input notes

On macOS, the Receiver reuses a CoreBluetooth adapter across retry attempts, checks matching service advertisements, and waits two seconds after the first match before connecting. Multiple matches stop the attempt. Connection timeout retry uses a shorter wait during the first ten disconnected minutes; no-match backoff remains power aware. The effect on long-term reliability and power is not established.

The Receiver temporarily replaces supported clipboard content to paste text, then restores the previous content when safe. Windows refuses clipboard formats it cannot copy safely before replacing the clipboard. A success ACK means the input operation completed, not that the destination application saved text. If a send is uncertain, inspect the target before retrying.

The macOS menu floats while open and has a fixed 600×650 logical-pixel size, as does the Windows menu. Missing macOS Accessibility or Bluetooth authorization is shown separately; the menu remains visible after BLE connection if Accessibility is unavailable. An unsigned macOS rebuild can require renewed Accessibility permission because its code identity changed.

See the root [build guide](../../docs/build.md), [installation](../../docs/installation.md), [usage](../../docs/usage.md), and [current specification](../../docs/specification.md). Dated investigations are listed in the [documentation guide](../../docs/README.md).
