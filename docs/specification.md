# Current Software Specification

**Status:** source verified as of 2026-10-30. The source declares app version 0.2.0, software specification version 2.7, protocol version 2, and the separate Experiment Mode version 2.4. Experiment Mode 2.4 is an unreleased feature label, not an application or protocol version. The v0.1.0 baseline marks the starting point of the version sequence; the prototype remains in progress; no published release is verified. Historical change proposals are indexed in [docs/README.md](README.md); this document describes current code and takes precedence for the behavior of this checkout.

## Purpose and users

pocket-keys lets a person use an iPhone as an input device for a focused application on a nearby PC. It is intended to help people who benefit from a touch interface, large shortcut controls, system keyboard features, or speech input. This audience and purpose are stated in the project overview and historical v2 requirements; formal user research is not present.

## Supported environment

| Component | Current support |
|---|---|
| iOS Sender | iOS 15 or later; SwiftUI and CoreBluetooth; physical BLE device for end-to-end use |
| PC Receiver | Rust/Tauri desktop application on macOS and Windows with a BLE adapter |
| Linux PC Receiver | Not supported after the Python implementation was removed |

The Python CLI/Tkinter GUI and PyInstaller product paths are retired. No published or signed distribution is verified. Exact supported macOS/Windows releases, BLE adapters, and minimum Xcode version remain TBD. The product has no hosted backend or service account; ordinary input uses local Bluetooth LE.

## User visible behavior

### iPhone pages and input

- The iPhone uses semantic light/dark color pairs with a blue primary action, readable secondary text and explicit disabled colors. Selected SHIFT/modifier keys show a checkmark and border as well as color; page markers also differ in shape. Connection status combines an icon and text; disabled sending displays a reason except for the redundant disconnected hint. The editor uses the same foreground and focus colors as the SwiftUI controls. Accessibility text sizes automatically use two-column shortcuts, one-column templates and stacked modifier controls without changing saved layout preferences. BLE protocol, stored formats and experiment state transitions are unchanged.

- The page order is phrase templates, text entry, then shortcut presets. Buttons at the outer ends of the bottom page-control row open text entry and the trackpad; the trackpad remains accessible even when the legacy trackpad visibility setting is off. The trackpad has a button to return to text entry. The text entry page is selected at launch by default. Its send control has previous/next page buttons on either side. The reachability controls beside the page indicator can shift page content down by up to about one third of the available screen height; page changes restore the standard position.
- The bottom page indicator shows the current page name and position. Tapping it opens a full-screen list of all pages with the current page marked; selecting a row jumps to that page. VoiceOver can also adjust the indicator to move between adjacent pages. Matching 48-point-wide lower/restore controls sit on both sides of the indicator in one fixed bottom row, replacing the separate reachability row. Either control supports tap, vertical drag and VoiceOver adjustment; both remain reachable when content is lowered. Their symbols and action labels change to restore when lowered. At accessibility text sizes, compact icons retain full accessibility labels; with more than eight pages, decorative markers become narrower so the row fits.
- The trackpad screen enables pointer controls when the connected Receiver advertises both `trackpad` and `trackpad_unacked_v1`. An incompatible Receiver is shown an update message and a link to the download page. One-finger movement moves the PC pointer and a tap clicks; two-finger movement scrolls and a two-finger tap right-clicks. A visible scroll-mode control makes one-finger movement scroll; a surface tap exits that mode without clicking, and leaving the trackpad resets the mode. Visible click and scroll buttons provide direct alternatives. Pointer speed is adjustable and stored on the iPhone.
- Text is entered or dictated with the standard iOS keyboard. The user reviews text and explicitly taps **PCへ送信**; selecting a template does not send it. If the keyboard is already open, sending keeps it visible while awaiting acknowledgment and after completion; sending while it is closed does not open it.
- The text editor fills the available vertical area above the fixed bottom controls. Its height does not grow with the text; long text scrolls inside the editor. The page can still scroll when its controls need more space.
- A successful send displays its confirmation in a temporary overlay without reducing editor space. Failure notices remain visible in the page layout.
- A saved draft is restored into the editor on launch. Its restoration notice appears briefly over the page without reducing the editor's layout space; sending still requires an explicit tap.
- The text editor has SHIFT selection and left/right cursor controls. Dragging downward from the editor's first position can clear nonempty text; an undo action is shown.
- Header undo/redo applies to the iPhone editor. The bottom text icon opens the text page and focuses the editor.
- When the text editor is empty and no IME text is marked, its keyboard delete and return send Backspace and Enter to the connected PC using the acknowledged shortcut queue. Nonempty or marked text retains normal editing; restrictions and failures follow shortcut sending.
- Shortcut pages use a four column, 16 slot layout. Shortcut cell height is based on half the former height, with room for labels. A page-level adjustment mode provides up, down, reset and done controls; its shared position is saved across pages, and modifier controls stay in place. Normal four-column pages are designed to fit without unnecessary scrolling; larger accessibility text and two-column layouts retain scrolling when needed. The standard pages are 基本操作, 文書・Office, and 移動. Custom presets can be edited and added. The separate reachability controls beside the page indicator shift page content down; page changes restore that shift.
- Shortcut pages display the number of operations awaiting an ACK. After a shortcut's final timeout, subsequent queued shortcuts fail without being sent; the timed-out operation itself has an uncertain PC outcome. Normal acknowledged shortcuts retain their send order. The iPhone and Receiver retain bounded, content-free stage timing for investigation.
- The 基本操作 preset places cursor arrows in its bottom row, below the other shortcuts. Ctrl, Alt, and Shift latch toggles appear below the shortcut grid; changing pages or disconnecting clears them.
- Basic modifier commands use Command on macOS and Ctrl on Windows. Redo and a small set of application specific mappings have OS specific bindings in the receiver.
- Shortcut pages show Ctrl, Alt, and Shift latch toggles. Enabled modifiers are included in cursor commands and configured key combinations until toggled off; page changes and receiver disconnects clear them. The toggles are UI state and do not keep a PC key physically held between messages.

### Templates, history, and settings

- Ten Japanese phrase templates are supplied when no saved template file exists. The store supports up to 100; titles are limited to 24 characters and text to 10,000 characters.
- Selecting a template moves it to the most recently used position and appends it to the editor, separated by a newline when the editor already contains text. The cursor moves to the end of the inserted text.
- Successful text sends are saved in a local history capped at 100 entries. History can be restored to the editor and deleted. The source writes these files with iOS complete file protection.
- Shortcut presets contain 16 slots; the store supports up to 20 presets. The first three built in presets are refreshed only when their saved contents match the previous defaults. Other edits and user added pages are retained.
- Template and history JSON files are stored in the app's Application Support `VirtualKeyboard` directory. Corrupt files are quarantined where implemented; detailed recovery behavior is defined in the respective stores.

### Experiment Mode 2.4 (historical)

The iPhone entry and study prompts are hidden in the current build. Existing protected iOS records and supporting code remain on device. The Rust PC Receiver does not advertise `study_sync_v1` or `study_independent_v1`, rejects PC study operations, and does not import or resume the former Python PC study database. Repository cleanup does not delete or rewrite existing records.

### PC receiver and input

- The supported PC application is the Rust/Tauri Receiver at `apps/pc-receiver/`. Its menu shows connection state and controls for pause, reconnect, iPhone registration (PIN pairing and removal), optional login startup, and explicit quit. Closing the menu keeps the Receiver running.
- Text is inserted through temporary PC clipboard paste. The Receiver snapshots supported clipboard content, writes the new text, issues the OS paste shortcut, then conditionally restores the snapshot. The Paste shortcut sends a key chord directly. Windows refuses clipboard formats it cannot safely copy before replacement; native multi-format verification remains pending.
- The macOS connection loop reuses its CoreBluetooth adapter across retries, scans without an OS service filter, checks current-scan service advertisements/properties of newly found peripherals, and waits two seconds after a match before connecting. When several devices advertise the service, it tries up to three in order (the last authenticated device first, then by signal strength) and uses only the one that completes Noise KK with the registered key. Following a BLE link timeout during the first ten disconnected minutes, retry wait is capped at 15 seconds; no-match backoff remains power aware. The effect on physical reliability and power is not established.
- The menu is 600×650 logical pixels on macOS/Windows. On macOS it floats while open. Its access panel distinguishes missing Bluetooth and Accessibility authorization, offers an Accessibility prompt and System Settings links, and keeps the menu visible after BLE connection if input permission is absent.
- The Receiver does not advertise `clipboard_transfer`, so PC clipboard retrieval by the iPhone Copy shortcut is unavailable. It advertises `trackpad` for supported pointer operations. The Python CLI, Tkinter GUI, dry-run flags, Linux/X11 adapters, and PC study controls are no longer supplied.

## Wire protocol and compatibility

- iPhone is the BLE Peripheral; PC is the Central. The GATT service and TX/RX/status characteristic UUIDs and message definitions are documented in [protocol-v2.md](protocol-v2.md).
- Device pairing is required before any input. The Receiver shows a 6-digit PIN (valid 5 minutes, 5 attempts) that the user enters on the iPhone; CPace and Noise XXpsk0 register one iPhone and one PC, and later connections use Noise KK. After authentication every message, including ACKs, is encrypted in E2 frames; plaintext V2 messages and unregistered peers are rejected. The iPhone releases unauthenticated connections after a time limit and resumes advertising. Details, recovery and residual risks are in [protocol-v2.md](protocol-v2.md). Verified on Mac + iPhone hardware (registration, input, reconnect after restart, wrong PIN rejected); Windows is untested and no independent security review has been done.
- Protocol version is integer `2`. Historical study messages remain defined but are unsupported by the Rust Receiver. Current ordinary messages include `text`, `command`, `keyCombination`, and capability-gated pointer operations. The `clipboardRequest` / `clipboardText` exchange remains defined by protocol v2 but the receiver does not advertise `clipboard_transfer`; PC clipboard retrieval is deferred. Sender/receiver version information is exchanged separately.
- Messages are JSON UTF-8 framed with the binary `V2` chunk header. Maximum reassembled message size is 262,144 bytes. The receiver bounds incomplete assemblies and expires them.
- Receivers advertising `trackpad_drag_v1` accept acknowledged drag start and end actions. The Receiver releases held input on disconnect. After an acknowledged explicit drop, the iPhone presents copy, cut, paste, and right-click choices in a separate sheet with large, vertically stacked buttons; closing it sends no action.
- Pointer movement and scroll deltas are experimentally sent immediately when possible and coalesced while a prior pointer operation is in flight; actual end-to-end latency and power impact require device measurement.
- When both peers advertise `trackpad_unacked_v1`, pointer movement and scrolling skip application acknowledgments and retries. Pending relative deltas are bounded and discarded on disconnect. Clicks retain acknowledgments and are processed after earlier received movement. The Receiver may merge adjacent same-kind deltas that are already waiting, within the ±2,000 per-axis bound, and executes them before any other operation. Peers without the capability use the existing acknowledged path.
- Pointer movement and scrolling carry signed integer deltas bounded to ±2,000 per message; click messages accept left, right, middle, or doubleLeft buttons. The iPhone sends doubleLeft for a normal-mode double tap when the Receiver advertises `trackpad_double_click_v1`. Pointer input requires the receiver to advertise `trackpad`; the trackpad screen remains accessible and explains when input is unavailable.
- The sender waits up to 2 seconds for an application ACK and retries with the same message ID up to two times. The receiver caches execution results for duplicate IDs for 10 minutes or up to 10,000 entries. Those limits are process local; restart or expiry removes the guarantee.
- The iPhone clears sent text only after a success ACK. An ACK means the receiver's input operation completed; it does not prove the target application saved the text. Partial OS input may occur on failure.
- A protocol version mismatch is rejected. Application/specification version differences alone do not determine compatibility. Older protocol v2 peers can continue ordinary text and key operations; optional capabilities require both peers to advertise support.

## Inputs, outputs, and errors

Inputs are iOS keyboard/dictation text, shortcut commands, and capability-gated pointer operations. Preset/template edits remain local to iPhone. Outputs are text pasted into the currently focused PC application, key events, acknowledgements, status/version information, and local metadata logs.

BLE disconnects, invalid messages, unsupported capabilities, clipboard failures, and input failures produce a failed or absent result as appropriate. The iPhone retains text on a failed or indeterminate send. Error text is sanitized to stable error codes or exception class names; the receiver does not intentionally log message bodies or clipboard contents.

## Local data and privacy

- Rust Receiver settings, including pause, use its dedicated app configuration location. Pairing keys and the registration are stored in the OS credential store (macOS Keychain; Windows Credential Manager with local-machine persistence), and on the iPhone in the Keychain (this device only, not synced). The former device pinning setting is removed. The app identity remains `jp.pocketkeys.receiver.rust`; this source cleanup does not move its data or operating-system permissions.
- Receiver diagnostics are metadata only and must exclude message bodies, clipboard text, and sensitive user data. The temporary clipboard path has platform format and external-change limits.
- iOS diagnostics contain operation metadata. Separate protected iOS sent-text history intentionally stores successfully sent text for reuse.
- Previous Python Receiver logs and PC study SQLite data remain at their existing locations. The Rust Receiver does not import or erase them.

## Configuration and limitations

- PC settings are controlled through the Rust desktop menu; the retired Python CLI flags are unavailable. No required environment secrets are defined.
- Physical BLE behavior, VoiceOver, speech input, end-to-end IME behavior, native Windows input, and broad macOS regression still require manual validation. A local build is not a signed or published release.
- Linux/X11 is no longer supported. The Rust Receiver has no PC study/evaluation or PC clipboard retrieval capability.
- Earlier v1/v2 and Python migration documents were retired from the current docs tree; consult repository history only when investigating past behavior.

## Input protection and operation preferences

Ordinary unsent text is automatically saved locally as `VirtualKeyboard/draft.json` with iOS complete file protection. It is restored on launch and never sent automatically. Check the PC before resending a restored draft: an earlier send may have completed before the app closed. Clearing the editor or a confirmed successful send removes the saved draft. Experiment text is excluded from draft persistence; entering a study task clears the ordinary editor as before. Draft write failures are shown without logging text.

Settings offers large two-column shortcut buttons (scroll to reach all 16 slots), trackpad start-page availability (`showTrackpadPage`), launch start-page selection (`defaultStartPage`), disabling the downward clear gesture, fixed template positions, disabling future sent-text history storage, PC pairing status and registration removal (Keychain-backed; the former `trustedCentralID` identifier pin is deleted and never migrated), and JSON configuration backup/restore (`ConfigurationBackup`) for presets, templates, and display preferences (excluding sent-text history, drafts, and study records). The existing trackpad setting controls whether it can be chosen as a start page, not whether its bottom-row button is visible. Backups lacking the new position restore the default position. Existing history is retained until explicitly deleted. Four-column layout, MRU template order, clear gesture, trackpad start-page availability, text-entry start page, and history storage remain defaults. No protocol or existing preset/template file format changes are required.

## Historical measurement records

The iOS app still contains Experiment Mode models, protected records, and export code, but its entry is hidden. The former Python PC measurement workflow, timing UI, SQLite ledger, and research logging are not provided by the Rust Receiver. Existing files remain untouched and no automatic migration is attempted. Historical measurement methods and CSV formats are documented in the archived study materials.
