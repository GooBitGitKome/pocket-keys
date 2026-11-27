# Rust Receiver 統合問題とCWE候補の再評価（2026-10-30）

## 範囲と読み方

対象は開発ブランチ `docs/rust-receiver-design` のRust/Tauri Receiverと、今回変更したiPhone画面。前回の[統合試験の問題記録](incident-2026-10-29-receiver-integration.md)を引き継ぐ。`FACT`はソース、ビルド結果、または明示した利用者報告で確認したこと、`INFERENCE`は原因・影響の推定、`PROPOSAL`は未実装の対策、`UNKNOWN`は未検証事項を示す。CWE番号は弱点の分類候補であり、CVE、悪用可能性、被害発生を認定するものではない。入力本文、クリップボード内容、BLE端末IDなどの実データは本報告に含めない。

## 段階別の変更記録

|段階|コミット|内容|検証範囲|
|---|---|---|---|
|iPhone画面|`b3a575f`|テンプレート挿入後のカーソル位置、送信成功通知の重ね表示、Experiment Mode入口と画面上の誘導を非表示。既存の研究記録と送信処理は保持|以前のターンでiPhone実機へビルド・導入した記録がある。今回のコミット後のiOSビルドは未実施|
|デスクトップ表示|`65cc741`|600×650論理pxの固定ウィンドウ、macOSの前面表示、Dock/メニューバーアイコン|macOS `.app` ビルド成功。表示倍率・VoiceOver・Windows画面は未確認|
|macOS権限案内|`382640c`|Accessibility/Bluetoothの許可状態、明示的なAccessibility確認、システム設定への導線。Windowsの案内画面は表示しない|macOS `.app` ビルド成功。許可の初回付与・拒否・再付与の実機経路は未確認|
|macOS探索|`96eaf21`|OSのサービスフィルターを外し、広告イベントと今回のスキャンで得た候補のプロパティから対象Service UUIDを照合。Windows探索経路は維持|Rust単体試験とmacOS `.app` ビルド成功。利用者は変更後に接続成立を報告。送受信と連続再接続は未確認|
|利用者向け文書|`799d7af`|Unreleased、仕様、使用方法、試験計画に上記変更と検証範囲を反映|差分の空白・競合マーカー確認|

## 問題の経過

|事象|確認済みの事実|対処と残る判断|
|---|---|---|
|Windows VM共有フォルダーからのnpm実行失敗|FACT: `npm.cmd`がUNC作業ディレクトリを使えず、`C:\Windows`で`package.json`を探した|VMのローカルディスクでビルドする手順を整備。製品のセキュリティ弱点を示す事実ではない|
|Windowsでキーは動き、本文のみ失敗|FACT: 利用者報告で`CLIPBOARD_READ_FAILED`、診断版で退避不能形式が判明。`UnicodeText`のみの状態で本文入力成功の報告|Windowsのclipboard退避を拡張し、複製不能形式は交換前に拒否。VMware共有機能が原因か、追加形式の正体、現行版のWindows回帰はUNKNOWN|
|macOSでBLE接続後に入力不可|FACT: 前回の調査では再ビルド後の未署名アプリに対するAccessibility許可の不一致が観測された|許可の再設定で入力処理に到達。今回、権限不足を画面で案内。署名・配布時の権限移行はUNKNOWN|
|macOSで本文送信時にクラッシュ|FACT: 提供されたcrash reportはTokioワーカー上の`enigo::key`からHIToolboxのキュー制約違反を示した|OS入力をAppKitメインスレッドへ移した後、利用者は送受信成功を報告。このクラッシュは修正済みと扱うが全入力経路の回帰は未完了|
|macOSでタイムアウト後に広告が見つからない|FACT: `connect_timeout`/`link_down_after_timeout`の後、5秒の`scan_no_match`が反復。利用者はiPhoneにエラーなし、MacのBluetooth許可済みと報告|INFERENCE: RustがOS側のサービスフィルターを使い、Pythonは広告受信後にUUIDを照合する差が一因だった可能性がある。Macだけ無フィルター探索とプロパティ照合へ変更後、利用者は接続成立を報告。単独原因・長期安定性はUNKNOWN|
|macOS Rust版で接続タイムアウトが反復（追記）|FACT（利用者報告）: `scan_other_devices_seen`/`scan_no_match`後、次の試行で`advertisement_seen`、`scan_selected`、`connect_timeout`、`link_down_after_timeout`を確認。Rust版を終了してから同じiPhoneへPython版は接続成功。Python版を終了しiPhoneを前面にしたRust版単独の再試行もタイムアウト|INFERENCE: Mac側Rust/`btleplug`の接続または再試行経路に問題がある可能性が高い。再試行前の`clear_peripherals()`はCoreBluetoothの非同期接続取消を発行するため、次の接続と重なる可能性がある。今回のコード変更では毎回の消去を外し、候補を今回の広告イベントまたは新規発見端末に限定。実機改善、最初のタイムアウトの単独原因、本文入力はUNKNOWN|

接続成功はBLE/GATT経路の一時点の事実であり、本文とキーの再検証、Windowsへの影響、電力、安全性の合格を意味しない。`scan_no_match`は対象Serviceが観測されなかったことを表し、iPhoneが広告を一切送っていなかった証拠ではない。

## CWE候補と根拠

優先度はこの製品の入力・プライバシーへの影響を基準にしたレビュー順であり、CVSSではない。MITREのCWE定義を参照したが、コード上で確認できない攻撃成立は断定しない。

|ID・優先度|分類と根拠|現状の抑制・限界|推奨する次の確認・対処|
|---|---|---|---|
|R1 高：[CWE-306](https://cwe.mitre.org/data/definitions/306) 認証なしの重要機能|FACT: [Mac探索](../../apps/pc-receiver/src-tauri/src/main.rs)はService UUIDと任意の端末固定IDで候補を選び、[iOS GATT](../../apps/ios/pocket-keys/BLETransport.swift)のTX購読・RX書込は暗号学的なアプリ認証を要求しない。受信後は[入力処理](../../apps/pc-receiver/src-tauri/src/input.rs)がPC操作を発行する。端末固定は識別子一致で本人証明ではない|候補が複数なら接続しない、端末固定が可能、メッセージ型・キーは許可リストで検証する。近接第三者による実悪用は未確認|PROPOSAL: 脅威モデルとOSペアリングの実態を確認。認証を強めるならiOS通信変更が必要なため別設計・承認ゲートを設ける|
|R2 中：[CWE-367](https://cwe.mitre.org/data/definitions/367) 入力先の確認と使用の時間差|FACT: [入力実行](../../apps/pc-receiver/src-tauri/src/input.rs)は自分のウィンドウと他アプリの前面状態を確認した後、Enigoで貼り付け・キー操作を発行する。確認から発行までに前面アプリが変わり得る|自分のメニューへの入力は拒否。入力先を特定・固定するOS原子的な保証はない。誤入力の発生は未確認|PROPOSAL: 入力直前の再確認、フォーカス変化時の拒否、専用入力先での切替試験。再確認だけで完全な原子性を保証しない|
|R3 中：[CWE-367](https://cwe.mitre.org/data/definitions/367) / [CWE-362](https://cwe.mitre.org/data/definitions/362) clipboard競合|FACT: [macOS退避・復元](../../apps/pc-receiver/src-tauri/src/mac_clipboard.m)は`changeCount`を確認してから`clearContents`する。別プロセスがその間にコピーできる。Windowsは各操作中`OpenClipboard`を保持し、復元前にsequenceを確認するが、貼り付け待機中は共有資源である|変更stampにより他アプリの新規コピーを古い内容で上書きしないようにする。ただし全競合の排除や貼り付け先での反映保証はない|PROPOSAL: 競合注入試験で「新しいコピーを消さない」「二重貼り付けしない」を確認。復元・ACKの意味を仕様に再掲|
|R4 中：[CWE-922](https://cwe.mitre.org/data/definitions/922) 候補、共有clipboard上の本文|FACT: [本文入力](../../apps/pc-receiver/src-tauri/src/input.rs)は送信テキストをOS共通clipboardへ一時的に置き、約150ms後に復元を試みる。これは他のローカルアプリが読める資源である|本文をログに書かず、前の形式を退避し、stampが変われば復元しない。クリップボード利用は現行入力方式との互換要件。実際の第三者閲覧は未確認|PROPOSAL: 利用者に一時的なclipboard利用を明示し、復元失敗と競合を試験。別入力方式は互換性評価と承認後に検討|
|R5 中：[CWE-703](https://cwe.mitre.org/data/definitions/703) 後処理エラーの扱い|FACT: [入力処理](../../apps/pc-receiver/src-tauri/src/input.rs)はclipboard復元結果を捨てる。[Mac探索](../../apps/pc-receiver/src-tauri/src/main.rs)も`stop_scan()`の結果を捨てる。後者の失敗時、次回試行のOSスキャン状態は保証できない|貼り付け発行後の復元失敗では再入力しないため二重入力を避ける。失敗をACK成功条件へどう反映するかは別途判断が必要|PROPOSAL: 本文を出さない状態診断を追加し、stop失敗時の再初期化と復元失敗時の利用者通知を設計する。入力の安易な再試行はしない|
|R6 低：[CWE-400](https://cwe.mitre.org/data/definitions/400) 無フィルター探索時の資源圧迫候補|FACT: Macだけ無フィルターで近傍端末を受け、最大5秒（バッテリー時3秒）後に候補プロパティを調べる。多数の広告で処理・候補保持が増える可能性がある|スキャン時間、候補照合2秒、再試行待機は制限済み。CPU/メモリー負荷や攻撃可能性は未測定|PROPOSAL: 混雑環境と長時間待機でCPU・メモリー・電力を計測し、必要なら候補数/イベントの上限を設ける|
|R7 低：[CWE-20](https://cwe.mitre.org/data/definitions/20) Windows形式の意味検証不足候補|FACT: [Windows退避処理](../../apps/pc-receiver/src-tauri/src/windows_clipboard.rs)は登録形式も含むHGLOBALデータを上限付きで複製する。形式固有の内部構造までは検証しない。Microsoftは形式ごとにデータと所有権の扱いが異なると記載する（[Clipboard Operations](https://learn.microsoft.com/en-us/windows/win32/dataxchg/clipboard-operations)）|最大32形式・各16MiB・合計64MiB、private形式と複製不能handleは拒否する。既知の不正データ受理や悪用は未確認|PROPOSAL: 形式別の所有権・遅延描画・複製可能性を整理し、VM/ネイティブWindowsで合成形式を使って復元試験。未検証形式は安全側に拒否する|

### CWEを付けない事象

- UNCパスでのnpm失敗は開発環境の制約。入力や認証の弱点と結びつける証拠はない。
- HIToolboxクラッシュはメインキュー制約の違反が根拠で、修正後の送受信成功が報告された。現時点で追加のCWE番号を無理に割り当てない。
- 対応できないWindows clipboard形式を交換前に拒否する動作は、利用者には失敗と見えるが、現行コードの保護策である。未知の形式を無条件に復元する案は採らない。
- アクセシビリティ/BluetoothのOS許可は、BLE相手端末の本人認証ではない。許可済み表示だけをR1の対策完了としない。
- 重複結果キャッシュは[Processor](../../apps/pc-receiver/src/processor.rs)内で10分/10,000件に制限され、再起動後の厳密な一度だけ入力は保証しない。現時点で独立したCWEを断定せず、再送とACK消失の回帰試験に含める。

## 実施した確認と未実施

- FACT: `cargo test --manifest-path apps/pc-receiver-rust/Cargo.toml --locked` は通信コア6件PASS。`cargo test --manifest-path apps/pc-receiver-rust/src-tauri/Cargo.toml --locked` は1件PASS。`npm run build` は型チェックとViteビルドPASS。前の作業段階でMac `.app` bundleビルドが成功した。今回の文書化後は `git diff --check` を行う。
- FACT（利用者報告）: 無フィルター探索を含むMac版で接続成立。接続が何回連続したか、本文・十字キーが今回の版で動いたかはUNKNOWN。
- FACT: 毎回の候補消去を外したMac版について、`cargo check --locked --offline`、Rustデスクトップ単体試験1件、macOS `.app` のローカルビルドが成功。新ビルドの実機BLE接続と本文送信は未実施。
- UNKNOWN: Windowsネイティブ・現行Windows VMビルド、iOS Simulator、権限拒否/再許可、混雑BLE環境、clipboard競合、悪意ある端末、電力、スリープ復帰、切り戻し実演は今回未実施。
- この報告書はリスクと検証範囲の記録であり、追加のBLE認証方式、iOS通信変更、日常環境への切り替えを承認するものではない。
