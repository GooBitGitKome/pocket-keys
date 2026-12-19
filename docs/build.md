# Build Guide

Build the Rust/Tauri PC Receiver and SwiftUI iOS sender from a full checkout. These commands produce local artifacts; they do not sign, notarize, publish, or verify a release. Run them from the repository root. For device setup, see [Installation](installation.md).

## Prerequisites

| Target | Build host and tools |
|---|---|
| macOS Receiver | macOS, stable Rust, Node.js/npm, and Tauri 2 platform build tools |
| Windows Receiver | Windows, stable Rust MSVC toolchain, Node.js/npm, MSVC C++ build tools, and WebView2 prerequisites |
| iOS sender | macOS, Xcode with an iOS SDK, and stable Rust with the `aarch64-apple-ios` target (plus `aarch64-apple-ios-sim`/`x86_64-apple-ios` for Simulator builds); a signing team and physical iOS 15+ device for installation |

CI uses Node.js 22 and stable Rust. Python and a Python virtual environment are not required.

## Build the PC Receiver

Run on the target operating system:

```sh
npm ci --prefix apps/pc-receiver
npm run check:versions --prefix apps/pc-receiver
cargo test --manifest-path apps/pc-receiver/Cargo.toml --locked
cargo check --manifest-path apps/pc-receiver/src-tauri/Cargo.toml --locked
cargo test --manifest-path apps/pc-receiver/src-tauri/Cargo.toml --locked
npm run build --prefix apps/pc-receiver
npm run tauri --prefix apps/pc-receiver -- build
```

The final command invokes the frontend build again and creates bundle output under `apps/pc-receiver/src-tauri/target/release/bundle/`. Inspect that directory for the format produced on your host. `apps/pc-receiver/dist/` contains only the web UI, not the installable Receiver. Build on macOS for a macOS artifact and on Windows for a Windows artifact; this repository defines no cross-compilation process.

In Windows PowerShell, if `npm` resolves to `npm.ps1` and script execution is disabled, use `npm.cmd` for each npm command instead. For example, run `npm.cmd ci --prefix apps/pc-receiver`, `npm.cmd run check:versions --prefix apps/pc-receiver`, and `npm.cmd run tauri --prefix apps/pc-receiver -- build`. This does not require changing PowerShell's execution policy.

For a live development run, use `npm run tauri --prefix apps/pc-receiver -- dev`. It can connect over BLE and inject real input; use synthetic text and a dedicated test target. Cargo tests and the UI build do not verify physical BLE, OS input, or clipboard behavior.

## Build unsigned installer candidates

These are for internal verification only. They are not signed, notarized, or approved for distribution; clean-machine and physical-device acceptance checks remain outstanding. Install the appropriate Rust target and platform build prerequisites on the build host before running them.

On Windows x64:

```powershell
npm ci --prefix apps/pc-receiver
npm run check:versions --prefix apps/pc-receiver
npm run tauri --prefix apps/pc-receiver -- build --target x86_64-pc-windows-msvc --bundles nsis,msi
```

Under `apps/pc-receiver/src-tauri/target/x86_64-pc-windows-msvc/release/bundle/`, look for `nsis/*-setup.exe` and `msi/*.msi`. The Windows bundler is configured to include the WebView2 offline installer; the build itself may require network access to obtain packaging dependencies. Offline installation is a pending acceptance test.

The [installer workflow](../.github/workflows/installer-build.yml) builds Windows x64 automatically on pushes to `main` affecting `apps/pc-receiver/**` or the workflow itself. To rebuild on demand, select **Run workflow → windows**. Download the unsigned artifact within seven days and compare both installers against `SHA256SUMS.txt` before testing.

On macOS for Apple Silicon:

```sh
npm ci --prefix apps/pc-receiver
npm run check:versions --prefix apps/pc-receiver
npm run tauri --prefix apps/pc-receiver -- build --target aarch64-apple-darwin --bundles app
apps/pc-receiver/scripts/package-macos.sh
```

The script checks the app executable for arm64 and generates an unsigned `.pkg` under `apps/pc-receiver/src-tauri/target/aarch64-apple-darwin/release/bundle/pkg/`. It does not install or sign the app. For manual CI builds, select **Run workflow → macos** or **both**.

Signing, notarization, release readiness, and acceptance checks are tracked in the [distribution design](design/pc-receiver-distribution.md) and [requirements](requirements/pc-receiver-distribution.md).

## Build the iOS sender

Run Core tests from the repository root:

```sh
swift test
```

For an unsigned compilation check:

```sh
xcodebuild -project apps/ios/pocket-keys.xcodeproj \
  -scheme pocket-keys -sdk iphoneos \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

The app links the shared Rust pairing and encryption core through `apps/ios/secure-core-ffi/`. Its Xcode build phase runs `build-ios.sh`, which builds the static library for the active platform with `cargo --locked`. Install the target first, for example `rustup target add aarch64-apple-ios`. The script looks for `cargo` on `PATH`, `~/.cargo/bin` and `/opt/homebrew/bin`; set `CARGO` (and `RUSTC` if needed) to use another toolchain. Test the FFI on the host with `cargo test --manifest-path apps/ios/secure-core-ffi/Cargo.toml --locked`.

Root `Package.swift` tests only Core; it does not build the app. The Xcode command checks compilation and does not install it. For a development device build, open `apps/ios/pocket-keys.xcodeproj` in Xcode, select the `pocket-keys` scheme, configure signing, choose a physical device, then Build and Run. No Simulator creation or runtime installation is part of this guide.

## Troubleshooting and review

- If the Receiver UI build fails, check Node/npm and reinstall dependencies with `npm ci`. If the desktop crate fails, check Rust and the platform Tauri prerequisites.
- If the version check fails, compare all declarations in [Versioning](versioning.md); do not change one field in isolation.
- If Xcode reports local CoreSimulatorService or runtime errors during compilation, record the environment failure. Do not install a Simulator runtime as routine troubleshooting.
- Run `git diff --check` before review. CI commands are in [`.github/workflows/ci.yml`](../.github/workflows/ci.yml). Physical device checks and approval belong to the [release process](release-process.md).
