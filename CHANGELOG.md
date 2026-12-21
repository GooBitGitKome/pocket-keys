# Changelog

This file records changes to the source line. Entries under **Unreleased** are not evidence of a published release. The v0.1.0 prototype baseline is not evidence of a published distribution. Earlier specification notes were removed from the current documentation tree; repository history retains their prior contents.

## [Unreleased]

- Fix trackpad and shortcut input on macOS growing slower the longer it is used. The Receiver created and discarded its input connection for every event, and enigo then waited about 20 ms per posted event on the main thread, so movement, clicks and shortcuts were processed more slowly than the iPhone sent them. The Receiver now keeps one input connection, buffers BLE notifications so bursts are not dropped and end the session, and refreshes its window only when the status changes. The iPhone no longer logs or re-renders for every pointer movement. Latency on hardware remains to be measured; Windows untested.

- Fix the Receiver's unresponsive iPhone removal button on WebViews without native confirmation prompts. The Receiver now shows confirmation, cancellation and storage errors in the app.

- **Breaking:** Require registering one iPhone with a 6-digit PIN (valid 5 minutes, 5 attempts) shown by the Receiver before any connection. Registration uses CPace and Noise; afterwards every message, including ACKs, is encrypted and authenticated, and unregistered or legacy iPhones cannot send input. Keys are kept in the macOS Keychain or Windows Credential Manager. The previous "pin connected device" option is removed and existing pins are not converted. Physical keyboards and other PC input are unaffected. Draft construction, not independently reviewed; Windows untested.
- **Breaking:** Harden pairing after an AI security review: a device that relays the PIN exchange can no longer register its own key (Noise XXpsk0 instead of XXpsk3), recovery after a lost final confirmation requires a proof bound to the PIN exchange, the iPhone stops holding unauthenticated connections and resumes advertising, the Receiver tries each nearby PocketKeys device instead of failing when several advertise, and Windows keeps keys on the local machine instead of roaming them. Registrations made with earlier builds are discarded; pair again on both devices.
- Experiment with immediate pointer movement and scroll sending, coalescing pending deltas while transport is busy; physical latency, throughput, and battery impact remain to be measured.
- Add an opt-in macOS BLE diagnostic that subscribes to a user-selected iPhone's notifications without sending input, to investigate OS pairing behavior. It does not authenticate the peer.

### Fixed

- Keep the iPhone text editor at the available height as text grows, scrolling long text inside the editor instead of expanding the page.

- Merge unacknowledged pointer movement and scrolling already waiting in the Receiver, skip empty scroll axes, and prevent macOS App Nap and timer coalescing while an iPhone session is active. Click and drag ordering and the BLE protocol are unchanged. Physical latency and the effect on slowdown over time remain to be measured.

## [0.2.0] - 2026-12-03

Current source metadata declares app version `0.2.0`, specification `2.7`, protocol `2`, and iOS build `8`. The v0.1.0 tag identifies the prototype baseline; publication is a separate decision.

### Breaking changes

- Promote the Rust/Tauri Receiver to the supported macOS/Windows PC application and move its source to `apps/pc-receiver/`. Remove the Python CLI/Tkinter Receiver, Linux/X11 PC support, Python packaging and CI paths, and PC study/evaluation functionality. Existing installed Python logs and study SQLite files and iPhone records are neither deleted nor migrated; the Rust Receiver cannot resume PC study sessions. No release or distribution is implied by this source change.

### Added

- Prepare unsigned Windows x64 and Apple Silicon Mac installer candidates, including Windows WebView2 offline installer configuration, a macOS package script, and a manually triggered build workflow. Signing, notarization, installation and accessibility validation, and publication remain pending.

- Add a reusable development guidelines manual covering versioning, the development lifecycle, human/AI responsibilities, and project records.

- Show pending iPhone shortcut count and bounded, content-free sender/Receiver timing for diagnosing delayed macOS key input. After a shortcut's final timeout, cancel queued shortcuts to avoid a later burst; the timed-out key may already have reached the PC.

- Add isolated Python/Bleak, Rust/btleplug, and native macOS CoreBluetooth connection probes that compare scan, connect, service discovery, timeout, and cleanup phases without GATT writes or PC input. The native probe now lists all matching advertisements during its scan and requires an explicit peer UUID when multiple devices match.

- Add macOS Rust Receiver scan diagnostics for matching service data found in current-scan peripheral properties and for scans that see only other devices. No device identifiers or input text are recorded.

- Show a macOS-only access setup panel in the Rust Receiver when Accessibility or Bluetooth authorization is missing. It reports each permission separately, offers an explicit Accessibility system prompt and links to System Settings, and keeps the panel visible after BLE connects if PC input is still unauthorized. Windows behavior and BLE protocol are unchanged.

- Start an isolated Tauri 2/React/Rust PC Receiver prototype for macOS and Windows with protocol 2 framing and ACK handling, bounded duplicate results, BLE reconnect loop, clipboard and key adapters, large status menu, optional login startup, and device identifier pinning. Existing Python and iOS applications remain the current operational path; physical BLE and input validation are pending.

- Add product-readiness features: trusted BLE peer pinning and revocation on iOS and PC, iOS start-page and trackpad-page visibility preferences, validated JSON configuration backup/restore (`ConfigurationBackup`) excluding sent history/drafts, PC GUI clipboard restore delay selector, evaluation panel visibility toggle, window minimize control, and OS input permission checks.
- Add GitHub Actions CI workflow (`.github/workflows/ci.yml`), automated cross-target version consistency tests (`tests/test_version_consistency.py`), iOS `PrivacyInfo.xcprivacy`, Windows PyInstaller packaging (`packaging/windows/PocketKeysReceiver.spec`, `scripts/build_windows_exe.ps1`), and optional macOS Developer ID signing/notarization support (`CODESIGN_IDENTITY`, `NOTARYTOOL_PROFILE`, `packaging/macos/entitlements.plist`).
- Add independent one-attempt evaluation (`ja-short-v2`): one practice phrase per method, offline conventional PC measurement after initial reconciliation, transactional PC progress/results, ordered independent starts, and result lookup/import without an iOS start. Preserve failed/aborted attempts and missing scores after lost response state.
- Add an explicit iOS email composer with summary and integrated four-CSV ZIP, editable recipients, ZIP sharing fallback, and distinct cancel/draft/failure/outbox-queued status. Keep completed results available for re-export and re-sending.

- Preserve historical reason-labeled Session 1/2 repeat attempts in schema-2 records, including initial metrics/ratings and primary comparisons. New repeat preparation is disabled. Previously prepared but unstarted repeats can return to saved initial results without deleting history.

- Add capability-gated BLE synchronization for Japanese evaluation: iPhone-controlled session identity, catalog-content checks, automatic PC task setup, revision/lease-gated progress and input, scoped deduplicated text delivery, automatic result persistence/receipt and reconnect/restart checks. Preserve protocol 2 and existing records with optional synchronization fields.

- Add an original Japanese four-genre/eight-phrase study with two unscored practice prompts per method in the retained legacy `ja-short-v1` condition, balanced task order, PC trial start/stop and final edit scoring, observer corrections, explicit aggregate JSON/CSV export and validated iPhone import. Add `trial_summary.csv` to the reviewed ZIP; preserve legacy study records and protocol v2. Prompts require pilot validation; Legacy PC unsaved metrics are lost on close/crash; new `ja-short-v2` uses a durable ledger.

- Automatically save and restore protected local drafts without automatic sending; exclude experiment input.
- Add large two-column shortcut buttons, optional clear gesture, fixed template positions, and a future-history storage toggle; preserve existing defaults and saved presets.

- Add an opt-in Experiment Mode with pseudonymous participant IDs, parity-based method/task assignment, resumable session workflow, questionnaires, local results, and reviewed CSV/ZIP sharing.
- Add a separate opt-in PC research log keyed by BLE message ID; it records timing and outcomes without message text.
- Add a PC experiment task window that shares the iOS task catalog, keeps responses transient, and requires a live iPhone-PC connection before either task condition can start.
- Apply the provided iPhone icon to the Xcode AppIcon asset and organize the original SVG files under `icons/`.
- Add Ctrl, Alt, and Shift latch toggles to shortcut pages for applying modifiers to cursor commands and configured key combinations.
- Move modifier toggles to the bottom of shortcut pages and group 基本操作 cursor arrows in the bottom row.
- Reduce shortcut button height as needed so the full grid and modifier toggles fit in the shortcut page.
- Open a full-screen page list from the page indicator, mark the current page, and allow direct navigation to any page.
- Add previous/next page controls beside the iPhone PC send button and a bottom reachability handle for shifting page content downward.
- Add an optional first-page trackpad with cursor speed adjustment, tap/click, two-finger scroll, and accessible click/scroll controls.
- Capability-gated, explicit Copy shortcut flow to retrieve PC clipboard text. It does not poll the clipboard.
- Office-oriented shortcut commands and a standard 16-slot 移動 preset with common commands.
- Adaptive shortcut button sizing across shortcut pages.
- Documentation for current behavior, installation, architecture, contribution, AI-assisted development, and release/versioning.

### Changed

- Keep the iOS keyboard visible when sending text from the focused editor, without forcing it open when it was already closed.

- Remove the redundant text-entry hint about swiping to templates.

- Reduce the text-entry heading and connection-status text sizes, align the top controls to the right, and size them to 44-point touch targets.

- Add one-finger drag and editing actions after dropping on compatible Receivers, presented in a separate sheet with large buttons.
- Support a left double-click from a one-finger double tap on compatible Receivers.
- Show a Receiver update prompt and download link on the iPhone trackpad screen when connected to an incompatible Receiver.
- Reduce trackpad movement and scroll latency with compatible Receivers by skipping per-operation acknowledgments and retries. Clicks retain acknowledgment and ordering, and older Receivers keep the acknowledged path.
- Enlarge the text editor, remove the disconnected send hint, and move text and trackpad navigation to the outer ends of the bottom page controls.

- Add on-page shortcut position controls and design the normal four-column layout to fit the screen; retain scrolling for larger text and two-column layouts when required. Physical layout verification remains pending.

- Route trackpad access through a header control and provide one-finger scroll mode; surface tapping exits scroll mode without clicking. Preserve small pointer movement fractions. Halve shortcut cell heights and add a shared saved vertical position; forward empty-editor delete and return as PC key actions. Physical device accessibility and pointer performance verification remain pending.

- Organize documentation entry points and document the Issue-to-acceptance development lifecycle, human/AI roles, and locations for requirements, design, and ADRs. Update Issue and PR templates to support acceptance verification before closing an Issue.

- Reset the experimental application version from 2.7.0 to 0.1.0 as the initial development baseline, with the prototype still in progress. Continue with 0.x.y until the formal 1.0.0 release; specification and BLE protocol versions remain unchanged. Existing installations and update mechanisms may treat this lower version as older.

- Clarify Windows PowerShell build commands: invoke `npm.cmd` when script execution policy blocks `npm.ps1`, without changing the policy.

- Give each current guide a purpose and reading order in the root README, add a key-file map, and link contributor rules and dated investigations separately.

- Organize current guides, protocol reference, and dated engineering investigations by reading order; extract maintenance-relevant migration findings, then remove obsolete Python study, rollback, packaging, and versioned design documents from the current tree.

- Separate source-build prerequisites, commands, and artifact locations into a build guide; focus the installation guide on local device setup and permissions.

- Remove the unused generic Claude agent starter template from `templates/`; current PocketKeys contributor guidance remains in `AGENTS.md`, `CONTRIBUTING.md`, and the development guide.

- Move the iOS application source and Xcode project to `apps/ios/` so both maintained applications are under `apps/`; update Swift tests, CI, version checks, and current documentation paths. App behavior and stored iPhone data are unchanged.

- Document the supported source layout in the README and change locations in the development guide; remove the obsolete root Python version pin.

- Scan without an OS service filter in the macOS Rust Receiver, then validate the advertised service UUID from current-scan events and peripheral properties. Keep the Windows scan path and BLE protocol unchanged.

- Place matching content lower/restore buttons on both sides of the iPhone page indicator in a single fixed bottom row, freeing the former separate reachability row. Preserve vertical dragging, VoiceOver adjustment and page-change reset; keep restore controls reachable while content is lowered.

- Apply the recommended semantic light/dark palette to the iPhone app, including shared button and text-field styles, readable disabled controls, selected-key checkmarks, editor focus/foreground colors, connection icons and send-unavailable guidance. Adapt shortcut/template columns and modifier layout for accessibility text sizes. Preserve send/ACK handling, BLE, saved formats and evaluation behavior; PC appearance is unchanged.

- Show the restored-draft message briefly without reserving screen space, enlarge and clarify the iPhone text editor, and slightly reduce send and left/right control sizes.

- Retain BLE protocol 2 while negotiating `study_independent_v1`; use research record schema 3 and PC result schema 2 for the new workflow. Keep schemas 1/2, old task settings and archived repeat history readable; stop advertising repeat support. Preserve normal input compatibility.

- Brand the PC receiver, macOS app bundle, and iOS display name as PocketKeys while retaining identifiers, BLE advertisement name, and data paths. Give the desktop GUI an explicit light business palette and a stopped-only normal/connection-check selector; clarify that dry run never inserts PC input.

- Refresh the PC desktop receiver with grouped connection status and statistics, state-specific guidance, retry and connection-guide controls, a dry-run notice, and optional event following with horizontal scrolling. Preserve BLE behavior and saved formats.

- Rename the iOS Xcode project, target, product, and app display name to `pocket-keys`; update source/build paths while retaining the existing bundle identifier and persistence keys.

- Consolidate current and historical documentation entry points, clarify version source files, and distinguish unreleased source changes from historical specifications and Git releases.
- Defer PC clipboard retrieval for the iPhone Copy shortcut by no longer advertising `clipboard_transfer`; text transfer continues to use temporary clipboard paste.
- Negotiate trackpad support through the existing capability exchange; older receivers keep the feature unavailable while protocol v2 text and shortcut operations remain unchanged.
- Add bounded pointer message validation and relative mouse input for macOS, Windows, and Linux/X11 Receivers.
- Check the Windows BLE worker thread apartment with Bleak before scanning, to fail early if a dependency initialized it as STA.
- Refresh only untouched built-in shortcut defaults; retain customized presets and user-added pages.
- Keep application, specification, protocol, and iOS build versions distinct and documented.
- Track the iOS sender as regular files in the parent repository and preserve its existing history with a subtree import.

### Fixed

- Experiment with requiring BLE encryption for iPhone notifications and writes to trigger standard OS pairing. Physical pairing, reconnect, and existing Receiver compatibility remain unverified.

- Wait two seconds after a matching macOS BLE advertisement before the Rust Receiver connects, including for pinned peers. After a macOS BLE link timeout, cap retry wait at 15 seconds during the first ten disconnected minutes; preserve power-aware backoff for scans without a match and Windows. Physical reliability and power impact remain unverified.

- Avoid clearing CoreBluetooth peripheral handles before every macOS Rust Receiver scan. Repeated clearing requested asynchronous connection cancellation that could overlap a later connect attempt. Candidate matching now requires an advertisement observed during the current scan, or properties of a newly discovered handle. Windows, iPhone, and protocol behavior are unchanged; physical reconnect improvement is pending verification.

- Fix the Rust Receiver menu at 600×650 logical pixels on macOS and Windows, and use the macOS floating window level. On iPhone, move the editor cursor to the end of an inserted template, show successful send notices as temporary overlays, and hide the Experiment Mode entry and prompts while preserving stored study records.
- Remove the opaque square padding from the macOS Rust Receiver app icon. Use a transparent, monochrome menu bar template icon with a light rounded outline and four compact keys; keep the Windows tray icon and installer icon unchanged.

- Reuse the CoreBluetooth adapter across macOS Rust Receiver reconnect attempts, clear stale candidate handles before each scan, and begin connecting after a matching service advertisement plus a short ambiguity window. Show a bounded, content-free list of connection phase timings under auxiliary controls, including BLE link state after a connection timeout. The Windows scan and connection path, Python Receiver, iPhone app, and BLE protocol are unchanged. The user observed one timed-out macOS attempt followed by a successful retry; the intermittent timeout's cause and post-change input regression remain unverified.

- Split the Windows Rust Receiver's clipboard snapshot failure into content-free stage labels in the PC menu, while keeping the existing `CLIPBOARD_READ_FAILED` ACK. Preserve bounded global-memory clipboard formats, including registered formats from other applications, across temporary text paste; continue refusing formats that cannot be copied safely. Windows VM verification of multi-format preservation is pending.

- Run macOS input and clipboard operations on the AppKit main thread. A physical iPhone text send exposed an enigo/HIToolbox queue assertion that crashed the prior Rust Receiver from a Tokio worker; the rebuilt fix passes compilation and unit tests, and the user confirmed subsequent iPhone–Mac sending and receiving. Broader input regression testing remains pending.

- Distinguish BLE link timeout from GATT service discovery timeout in the Rust Receiver menu while keeping one shared connection deadline. On macOS, the unsigned rebuilt app failed input because its code identity no longer matched the existing Accessibility permission; input verification after renewing that permission is pending.

- Continue the Rust Receiver's reconnect loop after a connection timeout when link cleanup succeeds, instead of always reporting incomplete cleanup and stopping. Retain the last connection error in the PC menu during subsequent scans.

- Hide the Rust Receiver console in Windows release builds, and show the last input failure category in the PC menu without displaying message text. This helps distinguish clipboard snapshot, clipboard write, paste, and focus failures after a rejected iPhone send; Windows VM verification is pending.

- Give the Rust Windows clipboard adapter a real, invisible owner window before replacing clipboard data. Windows rejects `SetClipboardData` after `OpenClipboard(NULL)` and `EmptyClipboard`; the fix is pending a Windows VM rebuild and input check.

- Replace conflicting iPhone static sample instructions with PC-screen guidance for conventional input; only synchronized prompts are shown for PocketKeys input. Retain legacy records with explicit legacy-workflow guidance.

- Expose input performance evaluation from the normal PC GUI with participant/session setup matching iOS assignments; show per-trial and block time, speed, edit counts and CER on PC and after iOS import. Append per-trial speed to both CSVs while preserving JSON, BLE and saved records. Include the task catalog in the macOS app. Correct optional PC research-log initialization to use the selected context and prevent mismatched GUI assignments.

- Correct experiment task/method confounding with four-group assignment for new records; preserve and identify legacy assignments.
- Freeze and persist experiment input timing before correction/outcome entry; retain stopped durations through restart.
- Export unobserved conventional counts as missing, append explicit design/missing-reason fields, and show descriptive speed/time changes.
- Reset the PC experiment response undo history when clearing it, and avoid duplicate task completion events.

- Prevent interactive scrolling from dismissing the iOS keyboard and avoid replacing marked text or selection during Japanese IME composition.
- Refresh receiver version checks, Swift transport test doubles, shortcut default assertions, and CLI descriptions for specification 2.5.

### Removed

- Remove the non-runtime presentation and color-review artifacts from `deliverables/`. The application and its test fixtures are unchanged by this removal.

## Previous history

- v2.4, v2.3, v2.2, v2, and earlier source notes are available in repository history, not the current documentation tree.
- Release dates and tags for those source versions were not found; preserve the historical document's distinction between specification dates and public releases.
