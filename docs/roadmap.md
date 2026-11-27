# Roadmap Status

This file separates source-verified work from ideas. No dated future feature schedule is present in the repository. Windows x64 and Apple Silicon Mac installer delivery and a prerelease are approved goals; implementation and validation are in progress.

## Current source

- The iOS sender has text entry, templates, protected drafts/history, shortcut presets, and capability-gated trackpad controls.
- The supported PC Receiver is the Rust/Tauri app for macOS and Windows. It has protocol-2 framing, ACK/duplicate handling, BLE reconnect logic, OS input adapters, and a desktop menu.
- CI checks Rust core/desktop code and UI builds on macOS/Windows, plus Swift Core and unsigned generic-iOS compilation.
- The Python CLI/Tkinter Receiver and Linux/X11 PC support have been removed. PC study/evaluation is not implemented in Rust. Historical iOS records remain on device.

## Installer delivery in progress

- Prepare offline-capable Windows x64 and Apple Silicon macOS installer candidates. Public signing, notarization, device and accessibility validation, and distribution are pending. See the [requirements](requirements/pc-receiver-distribution.md) and [design](design/pc-receiver-distribution.md).

## Validation gaps

- Full physical iPhone–Mac input regression, native Windows input, supported OS/adapter ranges, accessibility/IME checks, and long-term BLE power behavior are not established by the current automated checks.
- Signing, notarization, Windows code signing, official distribution, license, and private vulnerability reporting policy are unresolved.

## Ideas, not commitments

- Re-enable PC clipboard retrieval for the iPhone Copy shortcut after cross-platform validation.
- Consider Linux and PC research functionality only through separately scoped future changes.
- Review application-layer BLE trust and physical security behavior.

See the [current specification](specification.md), [development guide](development.md), and [versioning policy](versioning.md) for the active source line. Dated investigations are listed in the [documentation guide](README.md).
