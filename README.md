# PocketKeys

PocketKeys uses an iPhone as an accessible input surface for a nearby Mac or Windows PC. The iOS app combines the standard keyboard and dictation with large configurable shortcut buttons; the Rust/Tauri PC Receiver sends confirmed text and key actions to the focused application over local BLE.

The project is intended for people who benefit from a touch input surface, larger controls, and speech input. See the [current specification](docs/specification.md) for source-verified behavior.

## Features

- iPhone text entry with Japanese and English system keyboards and dictation, explicit review and send, protected drafts/history, phrase templates, and configurable shortcut pages.
- Protocol-2 BLE transfer with ACKs, bounded retries, duplicate protection, reconnect handling, and capability-gated trackpad input.
- Rust Receiver desktop menu for macOS and Windows, with connection status, permission guidance, optional login startup, and device pinning.
- Metadata-only operation diagnostics; message bodies and clipboard text are excluded from operation logs.

The iPhone's Experiment Mode entry is hidden. Historical iPhone records remain on device, but the Rust Receiver does not support PC study/evaluation operations or import the old Python PC study database. The Python CLI/Tkinter Receiver and Linux/X11 support have been retired from this source tree. Existing installed data is not deleted or migrated.

## Requirements and status

- iPhone or iPad on iOS 15 or later and a physical BLE device for end-to-end use; build with Xcode.
- Mac or Windows PC with Bluetooth LE. On macOS, grant Bluetooth and Accessibility permissions to the current Receiver app; on Windows, the Receiver may need the same privilege level as the target application.
- Node.js and Rust for local PC source builds. See [installation](docs/installation.md) for platform prerequisites.

Windows x64 and Apple Silicon Mac installers are in preparation; signing, clean-machine installation, and accessibility verification remain pending. See the [distribution requirements](docs/requirements/pc-receiver-distribution.md).

The source declares app version 0.2.0, specification 2.7, and BLE protocol 2. The v0.1.0 baseline marks the starting point of the version sequence; the prototype remains in progress; no published distribution is verified. The user confirmed iPhone–Mac sending and receiving after a macOS thread fix; broader macOS input regression, native Windows behavior, and long-term BLE/power behavior remain unverified. See [versioning](docs/versioning.md) and the [documentation guide](docs/README.md).

## Quick start from source

From the repository root on macOS or Windows, install the PC UI dependencies and build the local desktop application:

```sh
npm ci --prefix apps/pc-receiver
npm run tauri --prefix apps/pc-receiver -- build
```

This creates a local Tauri app/installer artifact; no signed or published distribution is established. For development, `npm run tauri --prefix apps/pc-receiver -- dev` starts the live Receiver and can inject input. Keep the iPhone app in the foreground, allow Bluetooth, and connect after launching the PC app. Focus the intended PC application before sending. See [installation](docs/installation.md) and [usage](docs/usage.md).

On iPhone, open `apps/ios/pocket-keys.xcodeproj` in Xcode, choose the `pocket-keys` scheme, a signing team, and a physical iOS 15+ device, then build and run.

## Repository layout / ディレクトリー構成

The maintained apps live under `apps/`. This tree shows the main source and documentation locations; generated build directories are omitted. / 開発対象のアプリは `apps/` にあります。以下は主なソースと文書の配置で、生成されるビルド用ディレクトリは省いています。

```text
.
├── apps/
│   ├── ios/                       iOS sender / iOS送信アプリ
│   │   ├── pocket-keys.xcodeproj/ Xcode project / Xcodeプロジェクト
│   │   └── pocket-keys/Core/      Shared Swift logic / Swift共通ロジック
│   └── pc-receiver/               Mac/Windows Receiver / PC受信アプリ
│       ├── src/                   Rust protocol core / Rustプロトコル処理
│       ├── src-tauri/             BLE and OS integration / BLE・OS連携
│       ├── ui/                    React menu / Reactメニュー
│       └── tests/                 Rust integration tests / Rust結合テスト
├── tests/
│   ├── swift/                     iOS Core tests / iOS Coreテスト
│   └── fixtures/                  Shared test data / 共通テストデータ
├── tools/ble-connection-probes/   Standalone BLE diagnostics / BLE診断ツール
├── docs/                          Current guides and history / 現行ガイドと履歴
├── openspec/                      Change proposals and specs / 変更提案と仕様
├── .github/workflows/             CI definitions / CI設定
└── Package.swift                  Swift Core test package / Swift Coreテスト設定
```

For where to make changes and which checks to run, see the [development guide](docs/development.md). The [documentation guide](docs/README.md) separates current instructions from dated engineering investigations. / 変更箇所と確認方法は[開発ガイド](docs/development.md)を参照してください。[文書案内](docs/README.md)では現行手順と過去の調査記録を区別しています。

### Key files / 主要ファイル

Use these entry points to locate implementation and configuration. The directories above contain additional platform helpers, assets, and tests. / 実装や設定を探すときの入口です。上記ディレクトリには、ほかにもOS別の補助コード、画像、テストがあります。

| iOS file | Purpose / 役割 |
|---|---|
| [PocketKeysApp.swift](apps/ios/pocket-keys/PocketKeysApp.swift) | SwiftUI app entry point / iOSアプリの起点 |
| [ContentView.swift](apps/ios/pocket-keys/ContentView.swift) | Main sender interface and its state / 送信画面の構成と状態 |
| [InputPageView.swift](apps/ios/pocket-keys/InputPageView.swift), [ShortcutPageView.swift](apps/ios/pocket-keys/ShortcutPageView.swift), [TemplatePageView.swift](apps/ios/pocket-keys/TemplatePageView.swift), [TrackpadPageView.swift](apps/ios/pocket-keys/TrackpadPageView.swift) | Text, shortcut, template, and trackpad pages / 入力・ショートカット・定型文・トラックパッドの各ページ |
| [PageNavigation.swift](apps/ios/pocket-keys/PageNavigation.swift), [SendControls.swift](apps/ios/pocket-keys/SendControls.swift) | Page switching and send button / ページ移動と送信操作 |
| [BLETransport.swift](apps/ios/pocket-keys/BLETransport.swift) | CoreBluetooth Peripheral and GATT transport / iPhone側BLE通信 |
| [KeyboardModel.swift](apps/ios/pocket-keys/Core/KeyboardModel.swift) | Editor, send, and shortcut state / 入力・送信・ショートカットの状態 |
| [SessionManager.swift](apps/ios/pocket-keys/Core/SessionManager.swift) | Message queue, ACK, retry, and connection state / 送信順序・ACK・再送・接続状態 |
| [ChunkCodec.swift](apps/ios/pocket-keys/Core/ChunkCodec.swift) | Protocol 2 message framing / 通信メッセージの分割 |
| [VersionInfo.swift](apps/ios/pocket-keys/Core/VersionInfo.swift) | iOS protocol and specification declarations / 通信・仕様版の宣言 |
| [project.pbxproj](apps/ios/pocket-keys.xcodeproj/project.pbxproj) | Xcode app target and build settings / Xcodeのターゲット・ビルド設定 |

| PC Receiver file | Purpose / 役割 |
|---|---|
| [framing.rs](apps/pc-receiver/src/framing.rs) | Assemble incoming V2 chunks / 受信チャンクの復元 |
| [message.rs](apps/pc-receiver/src/message.rs) | Validate messages and construct ACKs / メッセージ検証とACK生成 |
| [processor.rs](apps/pc-receiver/src/processor.rs) | Dispatch input and cache duplicate results / 入力処理と重複結果の管理 |
| [main.rs](apps/pc-receiver/src-tauri/src/main.rs) | Desktop lifecycle and reconnect loop / アプリ常駐・再接続ループ |
| [discovery.rs](apps/pc-receiver/src-tauri/src/discovery.rs), [session.rs](apps/pc-receiver/src-tauri/src/session.rs) | BLE discovery and authenticated encrypted session / BLE探索・認証済みの暗号化セッション |
| [pairing_flow.rs](apps/pc-receiver/src-tauri/src/pairing_flow.rs) | PIN registration flow / PINによるiPhone登録 |
| [commands.rs](apps/pc-receiver/src-tauri/src/commands.rs) | UI commands / 画面からの操作 |
| [input.rs](apps/pc-receiver/src-tauri/src/input.rs) | OS input adapter / OSへのキー・ポインター入力 |
| [main.tsx](apps/pc-receiver/ui/main.tsx) | React Receiver menu / PC受信画面 |
| [tauri.conf.json](apps/pc-receiver/src-tauri/tauri.conf.json) | App identity, window, and bundle settings / アプリ識別子・画面・配布設定 |
| [package.json](apps/pc-receiver/package.json) | UI dependencies and npm commands / UI依存関係とnpmコマンド |

| Shared file | Purpose / 役割 |
|---|---|
| [Package.swift](Package.swift) | Swift Core package and test target / Swift Coreとテストの定義 |
| [protocol.json](tests/fixtures/protocol.json) | Synthetic protocol cases shared by Swift and Rust / Swift・Rust共通の合成通信データ |
| [protocol.rs](apps/pc-receiver/tests/protocol.rs) | Receiver protocol integration tests / PC受信側の通信結合テスト |
| [ci.yml](.github/workflows/ci.yml) | Automated Rust, UI, Swift, and iOS checks / 自動ビルド・テスト |

## Documentation / 文書案内

目的に応じて次の入口から参照してください。現行仕様と検討中の提案は区別しています。

| 目的 | 参照先 |
|---|---|
| ビルド・端末への導入・使い方 | [Build](docs/build.md) / [Installation](docs/installation.md) / [User Guide](docs/usage.md) |
| 現在の動作と構成を知る | [Specification](docs/specification.md) / [Architecture](docs/architecture.md) / [BLE Protocol](docs/protocol-v2.md) |
| 開発に参加する | [開発ライフサイクル](docs/development-lifecycle.md) / [Development Guide](docs/development.md) / [Contributing](CONTRIBUTING.md) |
| 要件・設計・判断を記録する | [Requirements](docs/requirements/README.md) / [Design](docs/design/README.md) / [ADR](docs/adr/README.md) / [OpenSpec](openspec/) |
| 状況とリリース方針を確認する | [Roadmap](docs/roadmap.md) / [Versioning](docs/versioning.md) / [Release Process](docs/release-process.md) / [Changelog](CHANGELOG.md) |
| 安全性・AI利用・過去の調査を確認する | [Security](SECURITY.md) / [AI Usage](AI_USAGE.md) / [Agent Instructions](AGENTS.md) / [Engineering](docs/engineering/README.md) |

[文書ガイド](docs/README.md)には文書の位置づけと更新方法をまとめています。

## Development

Rust core and desktop checks, UI build, Swift core tests, and an unsigned generic-iOS build are defined in [CI](.github/workflows/ci.yml). The local commands and hardware limits are in the [development guide](docs/development.md).

## License

TBD. No license file is present. Do not assume a license grant.
