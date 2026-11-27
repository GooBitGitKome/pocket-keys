# Design

## Context

See [proposal.md](proposal.md) for the motivation and [pc-receiver/spec.md](specs/pc-receiver/spec.md) for the behavior contract. The source tree has a Python product under `src/pc/` with root Python package metadata, PyInstaller packaging, Python CI, and Python-centered current docs. The separate Rust product has a core crate, Tauri crate, React UI, tests, and version declarations in both Cargo manifests, `package.json`, and `tauri.conf.json`, currently at `0.1.0`. Swift tests and Rust tests both use files under `tests/fixtures/`; removing `tests/` wholesale would break them. Rust is currently macOS/Windows only and does not implement the PC study workflow.

## Goals / Non-Goals

**Goals:**

- Give the PC product one obvious source and build entry point while keeping the Rust core, Tauri shell, and UI boundaries clear.
- Replace Python-dependent validation with Rust/Swift checks and keep shared synthetic protocol fixtures accessible.
- Make current support and version declarations internally consistent without changing protocol 2 or installed data locations.

**Non-Goals:**

- Port Linux/X11, the Python CLI/Tkinter GUI, or PC study/evaluation features to Rust.
- Change iOS code, persisted user records, the Rust bundle identifier, signing, distribution, or release state.
- Rewrite historical `docs/v1/`, `docs/v2/`, and dated migration/incident records as if they described the new current state.

## Decisions

### 1. Use a product-oriented PC app directory

Rename `apps/pc-receiver-rust/` to `apps/pc-receiver/`. Keep the existing internal `src/` core crate, `src-tauri/` desktop crate, `ui/`, and Rust `tests/` layout. Update the Rust probe's path dependency and all current links and commands, and remove the prototype qualifier from the app's displayed product name. This gives the supported PC app a product-oriented path and name while avoiding a second architectural rewrite. Alternative: keep the Rust-suffixed directory and display name; that leaves the only supported PC app labeled as a migration artifact. The Tauri identifier `jp.pocketkeys.receiver.rust` remains stable to avoid changing the app's data and permission identity during source cleanup.

### 2. Remove Python product paths by dependency, not by extension alone

Delete `src/pc/`, Python unit and GUI smoke tests, `main.py`, Python package manifests/lockfile, Python requirements, PyInstaller specs/requirements, and Python packaging scripts. Remove `tools/ble-connection-probes/python_probe.py` and revise that tool's current guide; keep the native macOS and Rust probes. Review each remaining Python file by import and role before deletion, since repository tooling unrelated to the Receiver may still need Python. Preserve `tests/swift/` and the shared synthetic `tests/fixtures/`; update Rust fixture paths after the move. Alternative: move the old Receiver under `legacy/`; that retains the product and its dependencies contrary to the selected removal scope.

### 3. Make Rust and iOS versions independently checkable

Use the Tauri product version as the PC application version authority and align the Cargo manifests, UI package/lockfile, and Tauri config to the existing iOS marketing version `2.7.0` during promotion, without implying a published release. Keep specification version `2.7` and protocol version `2` distinct; add a Rust-side or repository-level check of those declarations, Swift version info, and current docs. Remove the Python-based version-consistency test. Alternative: leave Rust at `0.1.0`; that conflicts with the repository's documented shared application-version policy and makes the official Receiver appear to be a different product release. Do not increment the iOS build number solely for this repository restructuring because iOS code and bundle are unchanged.

### 4. Replace the validation and documentation entry points

Change CI to run Rust core tests, Tauri checks/tests, frontend build, Swift core tests, and unsigned generic-device iOS compilation where each runner supports them. Include Windows compilation/test coverage for the Rust desktop app; report hardware-dependent BLE/input checks separately. Rewrite current README, installation, usage, architecture, development, versioning, release, contribution, security, and specification sections that claim Python is current. Update `CHANGELOG.md` under Unreleased with the breaking support change. Keep historical documents readable and mark old migration/rollback instructions as historical where the current doc index links to them. Alternative: leave Python CI/docs in place; this would make the supported path misleading and keep broken gates after deletion.

### 5. Preserve installed data while withdrawing unsupported functionality

Source deletion is not an uninstall or migration. Do not add a cleanup routine for Python logs/settings or PC study SQLite; do not touch iOS records. Document that Rust cannot resume PC study work and that old installed Python apps, if present, are outside current support. Keep protocol-2 ordinary input and Rust app data identity unchanged. Alternative: migrate or delete old data; that would require a separate format and privacy design and is unnecessary for repository cleanup.

### 6. Remove obsolete local Python build environments

The user requested cleanup of remaining local Python environments after the source migration. Remove the four Python virtual environments, Python bytecode caches, and root PyInstaller `dist/` and `build/` outputs after verifying their contents and that current build instructions no longer reference them. Preserve the active Rust, Node, and Swift build caches, the source-only Python color-review utility, and installed app/user data. A subsequent user decision places the iOS Xcode project at `apps/ios/` alongside the supported PC app; update all active build, test, version-check, and guide references to the new path. Historical verification commands remain as records of past runs.

## Risks / Trade-offs

- [Linux and PC study support ends] -> State the change prominently in current docs and release notes; retain historical records and stored data.
- [Rust has incomplete native validation, especially Windows and broader macOS regression] -> Add CI gates and report the remaining physical-device checks precisely before claiming verified equivalence or publishing.
- [Deleting Python tests may remove the only coverage of some behavior] -> Map test intent to Rust tests and shared fixtures before deletion; preserve relevant protocol expectations and add focused Rust cases where gaps exist.
- [Directory rename can break relative paths and scripts] -> Search every active reference, update Rust path dependencies and fixture includes, then build and test from the documented entry points.
- [Version alignment may be mistaken for a release] -> Keep changelog/documentation explicitly Unreleased and do not tag or publish.

## Migration Plan

1. Record the before-state inventory and identify Python-only versus shared files and active references.
2. Move the Rust app path; update its workspace references, fixtures, current tooling, and version declarations. Establish passing Rust/Swift build and test commands.
3. Remove Python product code, tests, probes, package and packaging paths after shared fixtures and replacement checks are confirmed.
4. Update current docs, CI, security/version policy, and Unreleased changelog; keep historical sources as archival evidence.
5. Validate OpenSpec, inspect the full diff for stale Python product references and data-removal code, run the relevant automated checks, and report unrun hardware/platform tests.

Rollback of the source change is through repository version control; it does not touch installed data. Do not automatically switch a user's running or login-started Receiver. Any change to an installed application's startup or operating-system permissions requires a separate, explicit operation.
