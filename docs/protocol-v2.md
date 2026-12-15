# PocketKeys Protocol 2 通信仕様

> 現行のiOS送信アプリとRust PC Receiverの通常入力に用いる通信資料。[現行仕様](specification.md) / [文書案内](README.md)。旧PC研究用メッセージは現行Receiverで非対応。

iOS送信アプリとPC Receiverはprotocol 2を使用する。旧版のFFE0/FFE1・生UTF-8方式とは互換性がない。上位層はJSONメッセージを扱い、BLE固有の分割はTransport内部に閉じ込める。

## 接続

iPhoneはPeripheral、PCはCentral。初期実装は接続先PCを1台に限定する。

| 用途 | UUID末尾ではなく完全な128-bit UUID | プロパティ |
|---|---|---|
| Service | `b8300001-8aee-4b2c-9da7-50e441934d31` | primary |
| TX: iPhone → PC | `b8300002-8aee-4b2c-9da7-50e441934d31` | notify |
| RX: PC → iPhone | `b8300003-8aee-4b2c-9da7-50e441934d31` | write with response |
| Status: PC → iPhone | `b8300004-8aee-4b2c-9da7-50e441934d31` | write with response |

PCはサービスUUIDで探索し、TXを購読してからRXにhelloを書く。iPhoneはprotocol version 2を確認した時点で「PC接続中」とする。端末名だけでは接続しない。ACKはStatusへの書き込みで返す。BLE書き込み応答そのものと、OS入力処理後のアプリケーションACKは別物である。

helloは従来互換の `version` を残してReceiver情報を追加する。次は現行の宣言値を使った例である。

```json
{"type":"hello","version":2,"protocol_version":2,"specification_version":"2.7","application_version":"0.1.0","platform":"macOS","capabilities":["sender_info","trackpad"]}
```

v2.2以降のSenderはhello受理後、Sender情報をTXから通知する。小さいATT payloadにも対応するため、通常メッセージと同じV2チャンクへ分割する。Receiverは復元後にtypeを判定し、OS入力処理へ渡さない。

```json
{"id":"550e8400-e29b-41d4-a716-446655440000","type":"senderInfo","payload":{"protocol_version":2,"specification_version":"2.7","application_version":"0.1.0","build_number":"7","platform":"iOS"}}
```

バージョン情報に本文、端末固有ID、ユーザー情報を含めない。application / specification versionの差だけでは接続を拒否せず、互換性は整数のprotocol versionで判定する。Sender情報が取得できないv2 / v2.1との接続は相手版を不明として継続する。

CoreBluetoothの書き込み要求への応答はコールバックにつき1回とする。[Appleの仕様](https://developer.apple.com/documentation/corebluetooth/cbperipheralmanagerdelegate/peripheralmanager(_:didreceivewrite:))に従い、要求群を検証した後に応答する。PCのhello/ACKは512 bytes以下のJSONをwrite-with-responseで送る。

## メッセージ

```json
{"id":"550e8400-e29b-41d4-a716-446655440000","type":"text","payload":{"text":"こんにちは"}}
{"id":"550e8400-e29b-41d4-a716-446655440000","type":"command","payload":{"command":"copy"}}
{"id":"550e8400-e29b-41d4-a716-446655440000","type":"keyCombination","payload":{"modifiers":["ctrl","shift"],"key":"k"}}
{"id":"550e8400-e29b-41d4-a716-446655440000","type":"pointer","payload":{"action":"move","x":12,"y":-8}}
{"id":"550e8400-e29b-41d4-a716-446655440000","type":"pointer","payload":{"action":"scroll","x":0,"y":120}}
{"id":"550e8400-e29b-41d4-a716-446655440000","type":"pointer","payload":{"action":"click","button":"right"}}
```

各操作には別のUUIDを発行する。上記IDは形式の説明用。現行の抽象コマンド一覧・通常キー一覧は `apps/pc-receiver/src/message.rs` とSwiftの `CommandModels.swift` に定義する。通常キーは半角の印字可能文字1文字、指定の特殊キー、f1〜f12。修飾キーはcommand/ctrl/option/alt/shift。文字列の大文字小文字を区別する。

`pointer`は`trackpad` capabilityを双方が通知した場合だけ使用する。actionは`move`、`scroll`、`click`。move/scrollの`x`と`y`は符号付き整数で各−2,000〜2,000、clickのbuttonは`left`、`right`、`middle`のいずれか。未対応ReceiverはiPhone側でトラックパッドページを無効にし、Receiver側もSenderInfo capabilityのないポインター操作を拒否する。この追加は既存メッセージとframingを変更しないためprotocol version 2を維持する。

JSON全体は最大262,144 bytes。UTF-8として厳密に検証し、無効なデータを黙って除去しない。テキスト内のNUL・不正なサロゲートは拒否する。ユーザーの入力本文を例外メッセージやログへ流さない。

## TXチャンク

小さいMTUでも利用できるよう、JSONをUTF-8バイト列にしてバイナリヘッダ付きチャンクへ分割する。

| Offset | 長さ | 内容 |
|---|---|---|
| 0 | 2 | ASCII `V2` |
| 2 | 8 | chunk message_id: メッセージUUIDの先頭8 bytes |
| 10 | 2 | chunk_index（0始まり、big endian） |
| 12 | 2 | total_chunks（big endian） |
| 14 | 可変 | JSONのUTF-8バイト列の断片 |

フレーム全体をCentralの `maximumUpdateValueLength` 以下にする。20 bytesのATTペイロードなら本文は6 bytes。文字境界はチャンク間にまたがってよい。全断片を結合してからUTF-8をデコードする。完全なUUIDはJSON内に保持し、復元後にヘッダの短縮IDとの一致を検証する。重複実行判定には短縮IDではなく完全なUUIDを使用する。

通知バッファが満杯になったら送出位置を保持し、CoreBluetoothのready通知で再開する。復元側は順不同・同一断片の重複を受け付ける。不整合な断片、容量超過は破棄する。未完成の復元は最終受信から60秒で期限切れ、同時保持は4件まで。接続が切り替わったら未完成データを破棄する。

`tests/fixtures/protocol.json` をSwift/Rustの共通テストデータとし、20/185 bytesの分割結果をバイト単位で照合する。

## ACKと再送

```json
{"id":"550e8400-e29b-41d4-a716-446655440000","type":"ack","status":"success"}
{"id":"550e8400-e29b-41d4-a716-446655440000","type":"ack","status":"error","error":"INPUT_FAILED"}
```

- 1件ずつ送信する。最終チャンクをBLEに渡してからACK待ち2秒。最大2回、同じIDで再送する。
- BLEバッファが進まない場合の期限は60秒。切断時は15秒間、接続中の操作の復旧を待つ。再接続時の再送も最大2回の枠に含む。
- 切断時に未送信のキューは失敗扱いにする。古いショートカットを後から実行しない。
- PCはOS入力の完了後に結果を保存し、ACKを返す。注入失敗も保存するため、同じIDの再送で部分入力を繰り返さない。
- 結果はReceiverプロセス内で10分・最大10,000件保持する。BLE切断後も保持。IDが同じでも本文が違う場合は `ID_CONFLICT`。
- OS入力実行中の切断では処理workerを止めず、結果保存まで進める。ACK消失後の再送は保存済みACKだけを返す。
- iPhoneはACK成功時だけ送信した文章を消す。失敗時は文章を保持する。結果不明後、同じ文章を再試行するときも同じIDを使う。

ACKはOS入力APIの処理完了を示し、入力先アプリが文章を保存したことまでは保証しない。入力の途中でOSエラーが起きると、一部だけ入力された可能性がある。再送前にはPCの状態を確認する。プロセス再起動・キャッシュ期限切れ後の重複防止は保証範囲外。

## 接続復旧と拡張

PCは切断・探索失敗後に再探索する。iPhoneは購読解除後に再広告し、Bluetooth復帰時にサービスを再登録する。UIからCoreBluetoothを呼び出さない。PCの再試行間隔は接続状態と電源状態で変わるため、現行動作は[仕様](specification.md)と実装を参照する。

現在はiPhoneのアプリを前面で利用する。バックグラウンド常時動作と複数PC切替は対象外。

## 端末ペアリング（実装済み・独立レビュー前）

> 以下は [ペアリング要件](requirements/device-pairing.md) と OpenSpec `secure-device-pairing` に基づき実装した仕様。AIによるレビューの指摘は反映済みだが、独立したセキュリティレビューは未実施。

構成：PINを用いたCPace（Ristretto255/SHA-512、鍵確認つき）で共有鍵を得て、その鍵から作ったPSKで `Noise_XXpsk0_25519_ChaChaPoly_BLAKE2s` を行い、双方の長期静的公開鍵をPINに結び付けて登録する。PINはBLEへ送らない。

PSKは1通目の前に混ぜる（psk0）。このため、PSKを知らない相手は相手側の最初のメッセージを読めず、自分のメッセージも受理されない。CPaceを中継するだけの攻撃者は、自分の静的鍵を登録させることも、双方の静的公開鍵を読むこともできない。PSKが2通目より後に混ざる形（XXpsk3）では、PCが2通目の静的鍵をPSKの確認前に受け取るため採用しない。Noiseのprologueは登録が `pocketkeys pairing_version=1 register`、登録後の接続が `pocketkeys pairing_version=1 session`。

既存GATTを使う。PC→iPhoneはRXへの512 bytes以下のJSON書き込み、iPhone→PCはTXのV2チャンク通知。バイナリ値はパディングなしbase64url。全メッセージに `"pairing_version":1` を含める。

| # | 方向 | type | 内容 |
|---|---|---|---|
| 1 | PC→iPhone | `pair_start` | CPaceメッセージ（session ID 16 bytes＋点32 bytes）。PCはPIN（10進6桁）を画面表示し、有効期限5分を開始する |
| 2 | iPhone→PC | `pair_cpace` | ユーザーがPINを入力した後、iPhoneのCPaceメッセージと鍵確認タグ |
| 3 | PC→iPhone | `pair_confirm` | PCがiPhoneのタグを検証した後、PCの鍵確認タグ |
| 4–6 | PC↔iPhone | `pair_noise` | XXpsk0の3メッセージ（PC開始）。PSK = HMAC-SHA512(`pocketkeys noise psk v1`, CPace鍵)の先頭32 bytes |
| 7 | PC→iPhone | `pair_commit` | Noise暗号化済み。PCが仮登録した相手静的鍵の確認 |
| 8 | iPhone→PC | `pair_committed` | Noise暗号化済み。iPhoneが保存完了を通知。PCはこれを受けて本登録 |
| — | 双方 | `pair_abort` | 取消・期限切れ・失敗。理由コードのみ、PINや鍵材料を含めない |

CPaceの識別子は `id_a="pc"`、`id_b="ios"`、追加文脈 `pocketkeys-pairing-v1`。鍵確認前のCPace鍵（実装上の `isk`）は使用しない。

試行と期限：#2を受けた後のタグ不一致、#2以降でXXpsk0完了前の中断・切断・取消を1回の失敗として数える。XXpsk0の完了でPINは証明済みのため、その後の失敗は数えない。失敗5回またはPIN表示から5分でPINを無効にし、新しいペアリング開始を要求する。Receiver再起動で未使用PINは無効になる。偽のPCに対しても、iPhoneは1回のPIN入力につき1回の推測しか与えない。

### 登録後の接続（草案）

1. PCがTXを購読し、RXへ `{"type":"session_start","pairing_version":1,"noise":…}` を書く。中身は `Noise_KK_25519_ChaChaPoly_BLAKE2s` の1通目（PC開始）。平文helloは送らない。
2. iPhoneは登録済みPC静的鍵でKKを処理し、2通目をTXで返す。登録鍵と一致しない相手はここで失敗し、iPhoneは接続中にしない。
3. 以後のhello・capabilities・senderInfo・通常メッセージ・ACK・逆方向メッセージはすべてNoise transportで暗号化する。復号に成功するまで、どちらも入力・ACK・状態変更に進まない。

暗号化レコード：平文 = ヘッダ（`record_seq` u32、`seg_index` u16、`seg_total` u16、big endian）＋JSON断片。1レコードの平文は最大65,519 bytes（Noise上限65,535から認証タグ16を引く）からヘッダ8 bytesを除いた65,511 bytes。262,144 bytesのJSONは5レコードに分け、受信側は全断片を検証してから結合する。上限は下げない。

BLE上の分割：暗号文レコードをiPhone→PCはTX通知、PC→iPhoneはRX書き込み（1フレーム512 bytes以下）で送る。Statusは登録後の接続では使わない。外側の分割ヘッダは `E2`（2 bytes）＋記録カウンタ（u16、Noiseレコード1つごとに1増える。`record_seq` とは別の値）＋`chunk_index`（u16）＋`total_chunks`（u16）。記録カウンタは順序の目印で、順序の保証はNoiseのnonceが担う。平文のV2チャンク（`V2`）は登録後の接続では受け付けない。

順序とリプレイ：Noise transportのnonceは暗黙の連番で、GATTの通知・応答付き書き込みは1接続内で順序が保たれる前提に依存する。PCは前の書き込み応答を待ってから次のフレームを書く。復号失敗（改ざん・欠落・順序違い・再送された暗号文）はその接続を即座に終了し、次の接続で新しいKKハンドシェイクを行う。接続ごとに新しい一時鍵を使うため、過去の接続の暗号文は再利用できない。アプリケーションの再送は同じメッセージUUIDを新しいレコードとして暗号化し直し、重複判定は従来どおり復号後のUUIDで行う。

2026-12-14の一時試作（Mac上のプロセス内、BLEなし）で確認した事項：KKハンドシェイク成立、平文最大65,519 bytesでの暗号化・復号、65,520 bytesの拒否、順序違いの暗号文の拒否、別のPC鍵を登録したiPhone側でのハンドシェイク失敗。

### 送受信の形式（実装の基準）

認証前のPC→iPhoneはRXへのJSON書き込み（512 bytes以下）。iPhoneは先頭が `{` ならJSON、`E2` なら暗号化フレームとして扱う。認証前のiPhone→PCはTXのV2チャンクで、JSONに `id`（UUID）を含める。バイナリ値はパディングなしbase64url。全JSONに `"pairing_version":1`。

| 方向 | JSON |
|---|---|
| PC→iPhone | `{"type":"pair_start","pairing_version":1,"cpace":…}`（48 bytes） |
| iPhone→PC | `{"id":…,"type":"pair_cpace","pairing_version":1,"cpace":…,"tag":…}`（48＋64 bytes） |
| PC→iPhone | `{"type":"pair_confirm","pairing_version":1,"tag":…}` |
| PC→iPhone | `{"type":"pair_noise","pairing_version":1,"noise":…}`（XXpsk0 1・3通目） |
| iPhone→PC | `{"id":…,"type":"pair_noise","pairing_version":1,"noise":…}`（2通目） |
| PC→iPhone | `{"type":"session_start","pairing_version":1,"noise":…}`（KK 1通目） |
| iPhone→PC | `{"id":…,"type":"session_accept","pairing_version":1,"noise":…}`（KK 2通目） |
| 双方 | `pair_abort`（`reason`: `cancelled`／`expired`／`failed`／`busy`） |

暗号化後のJSON（`E2` フレーム内のNoiseレコード）：PC→iPhoneは `pair_commit`・`pair_recover`（`transaction`）、`hello`（従来と同じ内容）、`ack`、`unpair`。iPhone→PCは `pair_committed`（`transaction`）、`pair_recovered`（`transaction`、`proof`）、`senderInfo`、通常メッセージ、`unpair`。暗号化後のペアリング用JSON（`pair_commit`・`pair_committed`・`pair_recover`・`pair_recovered`・`unpair`）にも `"pairing_version":1` を含める。PCは暗号化された `hello` を送るまで入力を処理せず、iPhoneは暗号化された `hello` を受けて初めて接続済みにする。

`E2` の記録カウンタは方向ごとに0から始め、接続ごとにリセットする。

### 登録の確定と復旧（草案）

登録状態は双方とも `なし` → `仮登録` → `登録済み` の順に永続化し、各段階の保存完了後に次のメッセージを送る。仮登録には相手の静的公開鍵、取引ID（`pair_start` のsession ID）、復旧証明、期限（PIN表示から5分）を保存する。iPhoneは登録済みになっても取引IDと復旧証明を保持する。

復旧証明 = HMAC-SHA512(鍵 = XXpsk0のハンドシェイクハッシュ, `pocketkeys recover v1` ‖ 取引ID)の先頭32 bytes。ハンドシェイクハッシュはPSKに依存するため、このハンドシェイクを完了した2者だけが計算できる。取引IDは平文の `pair_start` に載る公開値なので、それだけでは復旧を認めない。

1. XXpsk0完了後（PSKの証明後）、双方が仮登録を保存する。
2. PCは `pair_commit` を送る。iPhoneは受信後に登録済みを保存してから `pair_committed` を返す。
3. PCは `pair_committed` を受けて登録済みを保存する。PCが先に登録済みになる順序は存在しない。
4. 確定後、PCは接続を切り、通常の登録後接続（KK）で接続し直す。

| 中断した時点 | 状態 | 扱い |
|---|---|---|
| 1の前・途中 | 双方なし | 仮登録は作られない。PINの失敗1回として数える |
| 2の前 | 双方または片側が仮登録 | 期限で破棄。再ペアリングが必要 |
| `pair_committed` 消失 | iPhone登録済み、PC仮登録 | PCはペアリング要求を終了し、すぐに仮登録鍵でKK接続する。暗号化した `pair_recover`（取引ID）に対し、iPhoneは同じ取引IDの登録があれば `pair_recovered`（取引ID、復旧証明）を返す。PCは保存した復旧証明と定数時間で比較し、一致すれば登録済みにする。期限切れならPCは破棄し、iPhoneはKK失敗として扱う |

復旧には、仮登録鍵の秘密鍵（KK）と、PSKに依存する復旧証明の両方を要する。新しいPIN入力は要しない。期限外、取引ID不一致、復旧証明の不一致では復旧せず、自動で再ペアリングや平文接続へ戻らない。

旧形式の保存データ：XXpsk3時代の登録は引き継がない。PCは識別鍵を残して登録を `なし` に戻し、iPhoneは旧形式の登録を削除する。どちらも再ペアリングが必要。

### 接続の保持と候補の選択

- iPhoneは購読した相手（central）を1つだけ扱い、その間は広告を止める。周辺機器側から接続は切れないため、認証済みの接続（暗号化された `hello`）にならない相手は手放して広告を再開する。PIN入力待ちはPINの期限まで、その他の認証前の段階はそれぞれ約15秒まで。接続を終了した（`.closed`）ときもすぐ手放す。手放した相手からの書き込みは拒否する。
- PIN入力中は別の相手からの `pair_start` を受け付けない。利用者がPIN入力を取り消した直後の数秒は、新しい `pair_start` に `busy` を返す。
- PCは同じサービスを広告する候補が複数あっても失敗にせず、前回認証した端末、信号の強い順にKKを試す。KKに失敗した候補は自分の端末ではないとして次へ進む。
- 登録済みのiPhoneは認証前の `pair_start` に `busy` を返すため、近くの第三者にはそのiPhoneが登録済みかどうかが分かる。登録状態はiPhoneのPIN入力画面の有無にも表れるため、受け入れた残余リスクとする。

### 登録解除（草案）

- どちらかで利用者が登録を削除すると、接続中なら暗号化した `unpair` を送ってから自分の登録を削除する。受信側も登録を削除する。応答を待たずに削除してよい。
- 削除と同時に現在の接続を切り、送信待ちの操作は失敗扱いにする。保持中のドラッグはPC側でローカルに解放する。
- 相手が切断中に削除した場合、相手は次の接続でKKに失敗する。KKの失敗は攻撃者でも起こせるため、登録の削除を促さない中立的な文言（「接続相手のPCを確認できませんでした。登録したPCから接続し直してください」）を表示し、自動で削除・再登録しない（攻撃者による強制解除を避けるため）。
- PCは登録削除の要求を接続処理より優先し、受信した各メッセージを処理する前に登録がまだその相手のものかを確かめる。
- 1台だけ登録可能なため、別の端末を登録するには先に既存の登録を削除する。

鍵の保存：PCはmacOSのログインキーチェーン、WindowsはCredential Managerに `CRED_PERSIST_LOCAL_MACHINE`（ローミングで他のPCへ複製しない）で保存する。iPhoneはKeychainに `AfterFirstUnlockThisDeviceOnly` で保存し、iCloudへ同期しない。

メモリ上の秘密情報：自前のバッファ（PSK導出、暗号化セッションの受信途中データ、FFIの受け渡しバッファ）は解放前に消去する。Snow（上流issue #203）とCPaceライブラリは内部の秘密鍵・PSK・一時鍵を消去しないため、メモリダンプやスワップから読まれる可能性は残余リスクとする。

未決定：長時間接続での鍵更新（接続ごとの再ハンドシェイクで足りるか）、PIN発行回数の上限（PCの利用者操作でのみ発行される）。
