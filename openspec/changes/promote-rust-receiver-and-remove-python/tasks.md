# Tasks

## 1. Establish the Rust application as the PC source

- [x] 1.1 Inventory active imports, build paths, shared fixtures, and references to `src/pc/` and `apps/pc-receiver-rust/`; verify the inventory against `rg` and `rg --files` output before moving or deleting files.
- [x] 1.2 Move `apps/pc-receiver-rust/` to `apps/pc-receiver/`, update the Rust probe path dependency, fixture includes, app-local instructions, active links, and displayed product name; verify both Cargo manifests resolve, the Tauri config names PocketKeys Receiver, and the Rust core tests and frontend build run from the new path.
- [x] 1.3 Add or retain Rust tests for protocol-2 text, command, key-combination, pointer gating, ACK failure, duplicate handling, and unsupported study operations before dropping Python tests; verify the focused Rust test suites pass against the shared synthetic fixtures.

## 2. Align metadata and automated validation

- [x] 2.1 Set a single documented PC application-version authority in the Rust/Tauri project and align both Cargo manifests, `package.json`, `package-lock.json`, and Tauri config to the iOS `2.7.0` source declaration while preserving protocol `2` and specification `2.7`; verify a new non-Python consistency check catches a deliberate mismatch and passes on the intended values.
- [x] 2.2 Replace Python CI with macOS and Windows Rust core/desktop checks, frontend build, and the existing Swift Core/unsigned iOS jobs; verify the workflow commands locally where possible and inspect the CI matrix for unsupported OS/dependency combinations.
- [x] 2.3 Update `docs/versioning.md`, `docs/development.md`, and app-local development commands to name the Rust authority and checks; verify every documented command points at an existing manifest or project path.

## 3. Retire Python-only product files

- [x] 3.1 Remove `src/pc/`, `main.py`, Python-only unit and GUI smoke tests, Python packaging scripts/specs/requirements, root and nested Python package metadata, and `uv.lock` after confirming no retained test/tool imports them; verify `rg` finds no active import or build dependency on the removed Receiver.
- [x] 3.2 Remove the Python BLE connection probe while keeping the Rust and native macOS probes runnable; update their active README and verify the Rust probe manifest resolves and its check/test command completes where the host permits.
- [x] 3.3 Preserve `tests/swift/` and every fixture still used by Swift or Rust, revise fixture locations only when necessary, and verify `swift test` and Rust fixture tests find their data.

## 4. Update the current product record

- [x] 4.1 Rewrite current `README.md`, `docs/installation.md`, and `docs/usage.md` for macOS/Windows Rust setup and operation, explicitly stating the ended Linux/X11, Python CLI/GUI, and PC study paths; verify links and launch commands against the new tree.
- [x] 4.2 Update `docs/specification.md`, `docs/architecture.md`, `docs/roadmap.md`, `docs/release-process.md`, `CONTRIBUTING.md`, `SECURITY.md`, and the current documentation index where applicable; verify they distinguish Rust facts from unverified native behavior and retain historical documents as history.
- [x] 4.3 Add the support-breaking promotion and removals to `CHANGELOG.md` under Unreleased, including the no-data-deletion/no-study-migration behavior; verify the entry does not claim a release, distribution, or physical test result.

## 5. Integration review

- [x] 5.1 Run `openspec validate promote-rust-receiver-and-remove-python --strict`, Rust core and desktop tests/checks, frontend build, `swift test`, and the unsigned generic-iOS build where available; record exact commands, results, and platform checks that could not run.
- [x] 5.2 Review the full diff, `git diff --check`, active-reference searches, version declarations, protocol fixture consumers, app identity, and data paths; verify no installed user data is targeted by cleanup and report remaining compatibility or validation gaps.
- [x] 5.3 Remove obsolete local Python virtual environments, bytecode caches, and root PyInstaller outputs after confirming their contents and lack of active references; preserve Rust/Node/Swift caches and verify no Python environment or old packaging directory remains.
- [x] 5.4 Document the repository map, change locations, and generated-directory boundaries for new contributors; remove the obsolete root Python version pin while retaining the archived standard-library color utility. Verify documented paths and links against the current tree.
- [x] 5.5 Move the iOS Xcode project and source to `apps/ios/` as explicitly requested; update Swift Package, asset test, CI, version check, and current guides; verify the project and package resolve without changing app code or user data.
- [x] 5.6 Remove the unused generic Claude starter in `templates/` after checking its tracked contents and references; update the repository map and changelog.

## Verification record (2026-10-30, macOS)

- `openspec validate promote-rust-receiver-and-remove-python --strict`: passed.
- `cargo test --manifest-path apps/pc-receiver/Cargo.toml --locked --offline`: passed, 9 integration tests.
- `cargo check --manifest-path apps/pc-receiver/src-tauri/Cargo.toml --locked --offline`: passed.
- `cargo test --manifest-path apps/pc-receiver/src-tauri/Cargo.toml --locked --offline`: passed, 2 tests.
- `cargo check --manifest-path tools/ble-connection-probes/rust/Cargo.toml --locked --offline`: passed.
- `npm run check:versions --prefix apps/pc-receiver` and `npm run build --prefix apps/pc-receiver`: passed.
- `swift test`: passed, 72 tests, including two asset tests transferred from Python.
- `xcodebuild -project src/ios/pocket-keys/pocket-keys.xcodeproj -scheme pocket-keys -sdk iphoneos -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO -derivedDataPath /private/tmp/pocketkeys-rust-promotion-ios-build build`: failed in Asset Catalog compilation. Xcode reported `No available simulator runtimes for platform iphonesimulator` and CoreSimulatorService connection errors even for the generic iOS destination. No Simulator runtime was installed or changed.
- Native Windows CI, physical BLE/input, long-term stability, and power checks were not run on this macOS host.
- `git diff --check` passed. Active source and current guides have no import/build reference to the removed Python Receiver or old Rust directory. Rust and Swift retain the shared protocol fixture. The Tauri app identifier remains `jp.pocketkeys.receiver.rust`, and no new code targets installed Python logs, SQLite study files, or iOS records for removal/migration. The moved app remains untracked in Git until a reviewer stages the change; its generated build directories remain ignored.
- Follow-up cleanup: removed `.venv/`, `.venv-gui/`, `.venv-package/`, `src/pc/.venv/`, Python bytecode caches, and root `dist/`/`build/` containing old PyInstaller outputs. `find` confirmed no Python virtual-environment/cache or old `packaging/` directory remains. Rust/Node/Swift caches are retained. After cleanup, Rust core tests (9), the version check, Swift tests (72), and `git diff --check` passed.
- Contributor layout follow-up: `docs/development.md` now maps maintained source, fixtures, historical content, and generated directories to their owners and checks; root README and docs index point to it. Removed the unused root `.python-version` pin. No application code or installed user data changed in this follow-up.
- iOS layout follow-up: moved all 60 tracked iOS files to `apps/ios/` with no content changes or missing files. `swift test` passed 72 tests; `npm run check:versions --prefix apps/pc-receiver`, `plutil -lint apps/ios/pocket-keys.xcodeproj/project.pbxproj`, `openspec validate promote-rust-receiver-and-remove-python --strict`, and `git diff --check` passed. `xcodebuild -project apps/ios/pocket-keys.xcodeproj -list` found the target and scheme, while emitting local CoreSimulatorService and DerivedData permission warnings. No Simulator runtime was installed or changed, and the unsigned iOS compilation was not rerun after this path-only move.
