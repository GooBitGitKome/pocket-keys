# Proposal

## Why

The repository still presents and builds the Python Receiver as the current PC product while also carrying a separate Rust/Tauri Receiver. The user has chosen the Rust application as the official PC Receiver and wants the Python implementation removed so the source tree, build paths, and documentation describe one supported PC application.

## What Changes

- **BREAKING**: Make the Rust/Tauri application the supported PC Receiver for macOS and Windows; retire the Python CLI and Tkinter GUI entry points and their packaging paths.
- **BREAKING**: End current PC Receiver support for Linux/X11 and PC-side study/evaluation workflows because those capabilities exist only in the Python implementation. Keep the iPhone application and its existing on-device records; do not claim that Rust can resume old PC study sessions.
- Remove Python Receiver source, Python-only tests and smoke scripts, PyInstaller packaging, Python package metadata, and Python-only dependencies after replacing any shared validation and build role they serve.
- Organize the Rust app as the primary PC application, including its build, tests, fixtures, version authority, and CI; retain useful protocol comparison tools only if they remain runnable without Python Receiver imports.
- Update current user/developer documentation, versioning policy, security references, and the Unreleased changelog to match the new supported product. Preserve historical documents as dated records.
- Keep BLE protocol 2, iOS storage, existing PC user data, and Rust app identity/data directory unchanged unless a separately reviewed compatibility need is found. Repository cleanup does not delete installed applications or user data.

## Capabilities

### New Capabilities

- `pc-receiver`: Supported Rust Receiver behavior, platform scope, compatibility, and handling of retired Python-only workflows.

### Modified Capabilities

None; the project has no existing OpenSpec capability specs.

## Impact

- Primary app: `apps/pc-receiver-rust/`, its core and Tauri crates, React UI, configuration, tests, and assets.
- Retired paths: `src/pc/`, Python-only `tests/`, root Python packaging metadata and lockfile, `main.py`, `packaging/`, `scripts/build_*`, and Python-dependent probes after dependency review.
- Validation/docs: `.github/workflows/ci.yml`, shared protocol fixtures, Swift version checks, `README.md`, `docs/specification.md`, `docs/architecture.md`, installation/usage/development/versioning/release/security guidance, `CONTRIBUTING.md`, and `CHANGELOG.md`.
- Compatibility: macOS/Windows ordinary protocol-2 input remains the intended path; Linux/X11 and PC study functions cease to be supported. Existing iOS and PC records remain on disk but are not migrated into Rust by this change. Physical BLE/input and native Windows verification gaps must be reported, not inferred away.
