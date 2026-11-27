# Proposal

## Why

利用者報告では、iPhoneのショートカットからmacOSへ送るキー操作、特にBSが一時的に無反応になり、その後まとめて実行される。原因は未確定で、現行のiPhone送信待ち、BLE通知、Receiverの同期入力、ACK書込のどこで滞留するかを示す計測がないため、安全に最適化箇所を選べない。

## What Changes

- 合成キー入力で遅延・連続操作を再現し、iPhoneのキュー待ち、BLE送出、Receiverの受信・OS入力・ACK、フォーカス状態を本文・キーラベルなしの時刻と結果で切り分ける。
- 計測結果に基づき、macOS経路のボトルネックを最小限の変更で改善する。優先候補は各キー後のUI状態配信、メインスレッドへの入力委譲待ち、BLE通知/ACKの直列処理、iPhoneの送信キュー表示・待ち時間。
- 既存の入力順序、1操作1ACK、同ID再送時の重複防止、PC入力先保護を維持し、遅延時もショートカットが勝手に消えたり二重実行されたりしないよう回帰検証する。
- macOS実機で連続BSと他のキーを比較し、原因、変更前後の計測、未確認事項を記録する。Windowsは共通処理の回帰対象とし、実機検証結果を混同しない。

## Capabilities

### New Capabilities

- `remote-key-input`: iPhoneからPCへのショートカット入力の順序、結果通知、遅延時の可観測性と安全な実行を規定する。

### Modified Capabilities

なし（既存のOpenSpec capabilityはない）。

## Impact

iOSの`ContentView`/`KeyboardModel`/`SessionManager`/`BLETransport`、Rust ReceiverのBLE受信ループ・`Processor`・macOS入力アダプター・状態配信、およびSwift/Rustテストが調査・変更候補。Protocol 2のwire形式、保存データ、アプリ識別子は変更しない。現段階で単一原因や改善効果は断定しない。
