> 現在の実装はBLEを使うVirtualKeyboard v2です。以下のMobileKey/Wi-Fi設計は旧構想です。変更時は `VirtualKeyboard_Specification_v2.md`、`docs/protocol-v2.md`、`docs/implementation-v2.md` を基準にしてください。

# Claude Agent Asset - MobileKey Project

iPhoneをPC（Windows/Mac）のキーボード代替として使用するためのマルチエージェント開発用基本設計書。

---

## プロジェクト概要

iPhoneのタッチパネルおよびフリック入力を利用し、Wi-Fi（UDP/TCP通信）経由でPCのリモートキーボードとして機能させるシステム。
最優先事項は**「タイピングに違和感のない低遅延（30ms以下）の実現」**とする。

### 技術スタック

- **iOSアプリ（クライアント）**: SwiftUI (ネイティブによる軽量・高速なUI描画)
- **PC側（サーバー）**: Python 3.11+ (`pynput` / `socket` / `infisical`等)
- **通信プロトコル**: UDP（キーイベント送信用の低遅延通信） + TCP（接続管理・ハンドシェイク用）

---

## システムアーキテクチャ

[ iPhone (SwiftUI) ] ──(UDP: キーイベント)──> [ PC Server (Python) ]
──(TCP: 接続管理)─────> │
▼
[ PC OS (pynput) ]
(キー入力のシミュレート)

---

## モジュール構造と開発タスク一覧（CTO・Engineer向け）

### 1. Client Network Module (iOS / SwiftUI)

- **ファイル配置先**: `ios/MobileKey/Network/`
- **役割**:
    - PCサーバーのIPアドレス・ポート番号を指定してTCPハンドシェイクを確立。
    - キーがタップされた瞬間、即座に軽量なバイナリまたはJSONデータにカプセル化し、UDPでPCへ送出。
- **主要クラス案**: `NetworkManager.swift` (ObservableObject)

### 2. Client UI & Input Module (iOS / SwiftUI)

- **ファイル配置先**: `ios/MobileKey/Views/`
- **役割**:
    - SwiftUIの `Button` や `Gesture` を使用したキーボードレイアウトの構築。
    - 単発タップ、長押し（修飾キー用）、コンボ入力（例: Ctrl+C）のステート管理。
- **主要ビュー案**: `KeyboardMainView.swift`, `ModifierKeyButton.swift`

### 3. Server Network Module (PC / Python)

- **ファイル配置先**: `server/network/`
- **役割**:
    - 指定ポートでUDPソケットを常時非同期リスニング（`asyncio` または `threading`）。
    - 受信したパケットを高速にデコードし、OS制御モジュールへ引き渡す。
- **主要スクリプト案**: `udp_server.py`, `tcp_listener.py`

### 4. Server OS Injection Module (PC / Python)

- **ファイル配置先**: `server/core/`
- **役割**:
    - `pynput.keyboard.Controller` を使用し、受信したキーコードをPC OSのネイティブ入力に変換。
    - Windows/Macの両対応（`pynput` が吸収。ただし英数・かなトグルの挙動のみOS毎にマッピング）。
- **主要スクリプト案**: `keyboard_injector.py`

---

## 開発ワークフロー（エージェント実行手順）

1. **/ceo 起動**: 本設計書をもとに、ユーザーと追加要件（テンキーの有無、コンボキーの仕様など）の最終合意を行う。
2. **/cto へ引き継ぎ**: 設計書をモジュール単位（上記1〜4）に分解し、実装仕様書を作成して `docs/modules/` に配置。
3. **/engineer 実装**: `server/` および `ios/` のコードベースを順次作成。
4. **/debugger レビュー**:
    - UDPパケットのロスト対策、複数キー同時押しの排他制御などを重点的にレビュー。
    - 特にSwiftUIのボタン連打時のメモリリークや、Python側のソケットブロックを検証。
5. **統合テスト**: 実機iPhoneとPCを接続し、疎通・遅延テストを指揮。

---

## 接続プロトコル（データ構造案）

低遅延化のため、UDPで送信するデータ構造は極力シンプルにする。

```json
{
    "type": "key_down", // key_down, key_up
    "key": "a", // もしくは "ctrl", "shift", "enter"
    "modifiers": ["ctrl"] // 同時押しされている修飾キーのリスト
}
```
