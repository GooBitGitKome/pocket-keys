# PC Receiverインストーラー設計

状態：開発・検証中。[要件と受け入れ条件](../requirements/pc-receiver-distribution.md) を参照。

## 成果物

| 対象 | 作成方法 | 現状 |
|---|---|---|
| Windows x64 | TauriのNSISで `.exe`、WiXで `.msi` を生成し、WebView2オフラインインストーラーを同梱 | 署名と実機検証は未完了 |
| macOS arm64 | Tauriで `.app` を作成し、`pkgbuild --component` で `/Applications` 向け `.pkg` を生成 | 署名なし検証用スクリプトを用意。署名、公証、実機検証は未完了 |

[インストーラー生成CI](../../.github/workflows/installer-build.yml) は `main` の `apps/pc-receiver/` 以下またはこのワークフローが更新されるとWindows版を自動生成する。手動実行では `windows`・`macos`・`both` を選択できる。

GitHubの **Actions → Build unsigned installer candidates → 成功した実行 → Artifacts** から `unsigned-windows-x64-installer-バージョン-コミットSHA` を7日以内にダウンロードする。展開先のPowerShellで `Get-FileHash *.exe,*.msi -Algorithm SHA256` の結果を `SHA256SUMS.txt` と照合し、通常は `.exe`、MSIが必要なら `.msi` のどちらか一方を使用する。照合は破損確認用で署名の代わりにはならない。

未署名の検証用成果物であり、公開やリリースは行わない。利用者向けのプレリリースは責任者が署名・動作検証と内容を確認してから公開する。ローカルコマンドは [ビルドガイド](../build.md) を参照。

## 正式配布への追加作業

MacではアプリをDeveloper ID Applicationで署名し、インストーラーをDeveloper ID Installerで署名してAppleに公証を申請し、チケットを添付して検証する。Windowsでは実行ファイルとインストーラーを信頼された証明書で署名し、署名・警告を確認する。証明書の取得と秘密情報の管理、署名方式、公開チャネルは未確定。署名されていてもWindowsのSmartScreenが警告する可能性がある。

## 互換性と安全性

アプリ識別子や保存場所、通信方式を変更しない設計。Macのパッケージは `/Applications` へ配置するため、インストール先への権限が必要な場合がある。既存アプリが稼働中の更新、旧インストール、設定保存、削除時の挙動は未検証。初期バージョンや署名の変更がOSの権限認識に与える影響も確認する。BLEは現在アプリ独自の認証を定義しておらず、公開前の信頼モデルの検討が必要。

## 未決事項

最低対応OS、Windows ARM・Intel Macの対象追加、Windows署名方式と費用、証明書管理、公証資格、配布先、iPhoneアプリの配布方法、サポート・脆弱性報告窓口、更新とアンインストール時のデータ扱い。
