# User Guide

## Start and send

Start the PocketKeys Receiver application on a supported Mac or Windows PC. On iPhone, open PocketKeys and keep it in the foreground; wait for the connected status. Focus the intended PC text field before sending. The Receiver sends input to the currently focused application and does not select a destination window for you.

Type or dictate with the iOS keyboard, review the text, and tap **PCへ送信**. The Receiver temporarily uses the PC clipboard for text paste and restores prior content when supported and unchanged by another app. The iPhone clears the editor only after a success ACK. On failure or timeout it keeps the text; inspect the PC field before retrying because a partial action may have occurred.

A protected draft is restored on iPhone launch without automatic sending. Successful sends can appear in on-device history unless that setting is disabled. Phrase templates append text to the editor without sending it.

## Navigation and shortcuts

The iPhone pages include trackpad, templates, text entry, and shortcut presets. Tap the bottom page indicator to open the page list. The lower/restore controls beside it move page content within reach and also support VoiceOver adjustment. Text-size accessibility settings adapt shortcut, template, and modifier layouts.

Shortcut buttons send commands to the focused PC app. The standard pages are 基本操作, 文書・Office, and 移動. Ctrl, Alt, and Shift toggles apply to cursor commands and configured key combinations until toggled off, a page change, or disconnect. The primary modifier maps to Command on macOS and Ctrl on Windows. Office shortcuts depend on the target application's own bindings.

While shortcut commands await the Receiver's result, the shortcut page shows the pending count. If a shortcut reaches its final timeout, later queued shortcuts are cancelled and a failure notice appears. A timed-out command may already have reached the PC: check the focused application before tapping it again. The Receiver's **補助操作** panel shows up to 12 recent input timing samples for troubleshooting; these are durations, not key contents.

The trackpad page is available only when the connected Receiver advertises `trackpad`. One finger moves the pointer; a tap clicks; two fingers scroll or right-click. Visible click and scroll buttons offer alternatives. The iPhone Copy shortcut cannot retrieve PC clipboard text because the current Receiver does not advertise `clipboard_transfer`.

## PC Receiver controls

The desktop menu shows connection state and provides pause, reconnect, device pinning, optional login startup, and quit controls. Closing the menu hides it while the Receiver continues running; choose the explicit quit action to stop it. On macOS, the access setup panel distinguishes Bluetooth from Accessibility permission and can open System Settings. Windows does not show that macOS-specific panel.

The Rust Receiver provides no Python-style CLI or Tkinter GUI. Linux/X11 is not supported. The iPhone Experiment Mode entry is hidden, and the Receiver does not support PC study/evaluation operations. Existing iPhone records and old PC study data remain stored but cannot be resumed through the Rust Receiver.

## Privacy and troubleshooting

Operation diagnostics use metadata and do not include text bodies or clipboard content. On-device sent-text history intentionally stores successful text; delete it in iPhone settings when no longer needed. Do not share diagnostic output containing device identifiers without reviewing it.

- **No connection:** check Bluetooth permissions, Receiver running state, and iPhone foreground state.
- **Text remains after Send:** no confirmed success arrived. Check the PC target and Receiver status before retrying.
- **Wrong PC application receives input:** refocus the intended field before sending again.
- **Keys do nothing:** check macOS Accessibility permission or Windows privilege compatibility.
- **Office shortcut has no effect:** the focused application may not implement that key combination.

See [installation](installation.md) for local build and permission setup.
