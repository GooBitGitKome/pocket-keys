# PC Receiver統合試験の問題記録（2026-10-29）

対象は開発中のRust/Tauri PC Receiver。既存Python ReceiverとiOSアプリのソース・通信形式はこの対応で変更していない。以下の「確認」は明示した環境と実施範囲に限る。入力本文、クリップボード内容、個人データは記録しない。

## 経過と根拠

|事象|区分|根拠・原因|対応|検証状況|
|---|---|---|---|---|
|Windows VMの共有フォルダー上で`npm.cmd ci`とTauriビルドが失敗|FACT|`npm.cmd`がUNC作業ディレクトリを使えず`C:\Windows`へ移った利用者の出力。`cargo check`は同じUNCパスで完了|VM内ローカルディスクへソースを展開して実行する手順をREADMEへ追加|ローカルディスクでのNSIS完成は未報告|
|Windows VMでBLE接続後、十字キーは動き本文送信が失敗|FACT（利用者報告とVM画面確認）|最新ソースでNSISを生成したVM画面を確認。本文送信時のPC表示は`CLIPBOARD_READ_FAILED`。診断版では「退避できないクリップボード形式が含まれています」と表示。利用者が`GetFormats($false)`で`UnicodeText`のみと確認した状態では、iPhoneからメモ帳への本文入力に成功。共通BLE・キー入力経路も動作|`windows_clipboard.rs`で不可視owner windowを追加済み。Releaseコンソールを非表示化。clipboard退避の失敗段階だけをPCメニューへ表示する診断を追加。Rust版へ登録形式も含むHGLOBAL形式の退避・復元を追加し、複製不能形式は拒否|診断版のWindows VMでUnicodeTextのみの本文入力成功を利用者が報告。複数形式対応の新コードはWindowsで未ビルド・未検証。VMware共有機能が追加形式の原因かどうかはUNKNOWN|
|macOSで接続が不安定|FACT|iPhone前面時に接続した実績がある。一部試行は検出失敗またはタイムアウト|タイムアウト後にBLE link cleanupが成功した場合、再接続ループを継続。BLE接続とサービス確認のタイムアウトを区別して表示|その後、利用者が安定接続を報告。競合ReceiverやiPhoneのPC固定状態が原因だったかはUNKNOWN|
|macOSでBLE接続済みだが文字・十字キーが拒否|FACT|macOS `tccd`に、未署名Rust版を再ビルドした後のAccessibility許可とコード識別情報の不一致が記録。設定のスイッチ表示だけでは現バイナリの許可を証明できない|現`.app`をアクセシビリティ設定へ追加し直し、Receiverを再起動|その後、本文送信時に入力処理まで到達した。署名方式は未決|
|macOSで本文送信時にReceiverがクラッシュ|FACT|利用者提示のcrash report。`tokio-rt-worker`で`enigo::key`→HIToolbox `TSMGetInputSourceProperty`→`dispatch_assert_queue`が発生。`SIGILL`はこのキュー制約違反による終了|macOSの`DesktopInput::execute`をTauriの`run_on_main_thread`経由へ変更し、OS入力前にメインスレッドであることを確認|macOS x86_64 `.app`ビルド、通信コア6件・デスクトップ側1件の単体試験が成功。利用者が修正後の送受信成功を報告|
|macOS Rust版で接続タイムアウト、Python版は同じMacとiPhoneで接続|FACT（利用者報告）/INFERENCE（原因候補）|Rustは毎回新しいbtleplugアダプターを作り、広告候補を見つけても3/5秒のスキャン終了まで待っていた。これらが直接の原因かは未確定|Mac限定でアダプターを再利用し、各スキャン前に古いPeripheral候補を破棄して今回のService広告イベントから候補を選ぶ。未固定では800msの複数候補確認を行う。段階別経過時間を最大12件メモリー内で表示|利用者の新診断では最初の試行が15秒でタイムアウトしリンク未接続、次の試行は接続開始から約0.5秒でリンク成立、約0.9秒後にサービス確認完了。自動再試行による接続は確認されたが、初回失敗の原因、変更後の文字送信、Windows回帰は未確認|
|macOSで接続まで約3分待つ場合がある|FACT（利用者報告）/INFERENCE（待機時間の説明）|利用者は両端末を起動したまま約3分後に接続したと報告。旧Rust Receiverは失敗後に自動再試行し、バッテリー駆動時は失敗4回目以降に120秒、外部電源時は30秒の待機を置く。今回の失敗回数・電源状態・成功直前の段階は未取得|macOSの広告検出後の待機を2秒に延ばし、最初の10分間のBLEリンクタイムアウト後の再試行待機を最大15秒に変更。補助操作の段階表示で各試行の失敗箇所を確認する|自動再接続で最終的に接続できることは利用者が報告。今回の変更による短縮、遅延の主因、電力影響はUNKNOWN|

## 実装差分と互換性

- macOS専用のメインスレッド経路は`apps/pc-receiver-rust/src-tauri/src/input.rs`の`#[cfg(target_os = "macos")]`に限定。Windowsは従来どおり`execute_direct`を呼ぶ。WindowsのOS入力方式やBLE wire contractはこのクラッシュ修正で変更していない。
- Windows clipboard ownerとコンソール非表示の変更は別途ソースへ反映済み。共有フォルダーの既存ZIPは本記録時点のソースより古く、少なくとも今回のMacクラッシュ修正は含まない。Windows上の最新ソースでの再ビルドも未確認。古いインストーラーへソース修正は自動反映されない。
- iOSのUI、送信処理、UUID、ACK処理、署名・保存データに変更なし。Python版の入力実装・設定も変更なし。

## 残る確認

1. macOS: 合成本文、十字キー、改行・絵文字、ACK後の本文保持/消去、clipboard復元、再接続後送信を専用入力先で確認。今回の成功報告は通常送受信の成立であり、全回帰ケースの合格ではない。
2. Windows VM: 失敗時のclipboard追加形式をWindows APIと同じ方法で特定し、VMware共有機能との関連を切り分ける。UnicodeTextのみの合成本文入力以外に、十字キー、clipboard復元、コンソール非表示を診断版で確認する。ネイティブWindowsは別に検証する。
3. macOS配布: 再ビルドでAccessibility許可が無効になる未署名バイナリの扱いを解決し、署名と権限移行手順を決める。
4. 旧Python版への切り戻しはRust版を「アプリを終了」で完全停止してから行い、同時接続・二重入力を避ける。

## 試験・変更状態

- 修正後のmacOS `cargo check`、`cargo test`（通信コア6件、デスクトップ側1件）、`npm run tauri build -- --bundles app`、`cargo fmt --check`、`git diff --check`は成功。
- Windowsの初回修正版NSISビルドはVM画面で確認。段階別診断のWindows VM実行で非対応形式が失敗段階と判明し、`UnicodeText`のみの状態では利用者が本文入力成功を報告。追加形式の識別、iOS Simulator、電力評価は未実施。
- 本記録は原因と検証範囲の保存であり、Rust版を日常利用版として採用した判定ではない。
