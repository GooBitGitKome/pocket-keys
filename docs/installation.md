# Installation Guide

PocketKeys requires the iOS sender on an iPhone or iPad and the Rust PC Receiver on a Mac or Windows PC with Bluetooth LE. This checkout has no verified signed or published download. Build local artifacts using the [Build Guide](build.md), then install them as described below. No cloud account or API key is needed.

## Install the PC Receiver

A Windows x64 installer and Apple Silicon Mac package are being prepared, but neither has been validated or published for users. See the [distribution requirements](requirements/pc-receiver-distribution.md) for remaining checks. The steps below describe local development builds only.

1. Build on the target operating system and find the output under `apps/pc-receiver/src-tauri/target/release/bundle/`. The available bundle or installer format depends on the host build.
2. On macOS, install the generated app bundle in Applications and launch **PocketKeys Receiver**. On Windows, use the installer artifact generated on Windows and launch **PocketKeys Receiver**.
3. Enable Bluetooth on the PC. On macOS, grant the current Receiver app Bluetooth and Accessibility access when prompted or through its access setup panel. Accessibility is needed to send input to the focused application.
4. Keep the Receiver running while using the iPhone sender. Closing its menu hides the window; use its explicit Quit action to stop it.

Local builds are not documented as signed, notarized, or published. On macOS, rebuilding an unsigned app can change its code identity and require Accessibility permission to be granted again. On Windows, input into a target application may require the Receiver to run at the same privilege level as that application.

## Install the iOS sender

1. On a Mac with Xcode, open `apps/ios/pocket-keys.xcodeproj`.
2. Select the `pocket-keys` scheme, configure a development signing team, and choose a physical iPhone or iPad running iOS 15 or later.
3. Build and Run from Xcode. Allow Bluetooth access and keep the sender in the foreground for connection and sending.
4. Start the PC Receiver, wait for its connection state, focus the intended PC application, and send a short test message.

The iOS Simulator is not a substitute for a physical BLE connection test. Root `Package.swift` is for Core tests and does not install the app.

## If connection or input fails

- **No connection:** confirm Bluetooth is enabled and permitted on both devices, the iOS app is foregrounded, and the Receiver is running. If several devices advertise the service, use the Receiver's device selection and pinning controls.
- **macOS connects but cannot type:** inspect the Receiver's Bluetooth and Accessibility states. After installing a new local build, renew Accessibility permission if the old grant no longer applies.
- **Windows connects but cannot type:** compare Receiver and target application privilege levels. The Receiver reports content-free error categories; some clipboard formats are rejected before paste if they cannot be preserved safely.
- **Send remains pending or fails:** inspect the target PC field before retrying because the previous input may have partially completed.

See [Usage](usage.md) for normal operation and [Build Guide](build.md) for compilation failures. Linux/X11, the old Python CLI/Tkinter Receiver, and PC study/evaluation are not current product paths. This repository cleanup does not remove installed old Python data or iPhone records, and the Rust Receiver does not import the old PC study database.
