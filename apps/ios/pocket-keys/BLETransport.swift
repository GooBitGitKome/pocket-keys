import CoreBluetooth
import Foundation

/// BLE peripheral for protocol 2 with device pairing (docs/protocol-v2.md 「端末ペアリング」).
/// Nothing is marked connected and no input is sent before an encrypted `hello` arrives in a Noise KK
/// session with the registered PC. There is no plaintext fallback.
@MainActor final class BLETransport: NSObject, Transport, CBPeripheralManagerDelegate {
    static let serviceUUID = CBUUID(string: "B8300001-8AEE-4B2C-9DA7-50E441934D31")
    static let txUUID = CBUUID(string: "B8300002-8AEE-4B2C-9DA7-50E441934D31")
    static let rxUUID = CBUUID(string: "B8300003-8AEE-4B2C-9DA7-50E441934D31")
    static let statusUUID = CBUUID(string: "B8300004-8AEE-4B2C-9DA7-50E441934D31")
    static let maxWriteBytes = 512
    /// Longest wait in each unauthenticated stage other than PIN entry, which lasts until the PIN expires.
    static let stageLimit: TimeInterval = 15
    /// Longest wait for the final frames of a closed link to be queued before the central is released.
    static let closeFlushLimit: TimeInterval = 5
    /// After the user cancels a PIN prompt, `pair_start` is answered with `busy` for this long.
    static let cancelCooldown: TimeInterval = 5
    var onConnectionChange: ((ConnectionState) -> Void)?
    var onAck: ((AckMessage) -> Void)?
    var onStatus: ((String?) -> Void)?
    var onPeerVersion: ((PeerVersionInfo?) -> Void)?
    var onStudyState: ((StudyStateMessage) -> Void)?
    var onClipboardText: ((ClipboardTextMessage) -> Void)?
    let pairing: PairingController

    private enum Link {
        case idle
        case awaitingPIN(pcMessage: Data, expiresAt: Date)
        case awaitingConfirm(PhonePairing, expiresAt: Date)
        case registering(NoiseHandshake, transaction: Data, expiresAt: Date)
        case awaitingCommit(SecureSession, peer: Data, transaction: Data, proof: Data)
        /// Noise KK with the registered PC; `ready` becomes true on the encrypted hello.
        case session(SecureSession)
        /// Finished or failed; the central is released once the last queued frames are sent.
        case closed

        var secureSession: SecureSession? {
            switch self {
            case let .awaitingCommit(session, _, _, _), let .session(session): return session
            default: return nil
            }
        }
    }

    private enum Rejection: Error {
        case unsupported, unauthorized, invalid
        var code: CBATTError.Code {
            switch self {
            case .unsupported: return .requestNotSupported
            case .unauthorized: return .insufficientAuthorization
            case .invalid: return .unlikelyError
            }
        }
    }

    private var manager: CBPeripheralManager?
    private var tx: CBMutableCharacteristic?
    private var central: CBCentral?
    private var running = false
    private var ready = false
    private var hasConnected = false
    /// Every stage change re-arms (or cancels) the release timer.
    private var link: Link = .idle { didSet { scheduleRelease() } }
    private let scheduler = TaskScheduler()
    private var releaseTimer: Cancellation?
    private var pairStartRefusedUntil = Date.distantPast
    /// Frames in send order. Sealed records consume Noise nonces, so queued frames are never dropped
    /// while the connection lasts; only the completion callback can be cancelled.
    private var outbox: [Data] = []
    private var nextFrame = 0
    private var completionFrame: Int?
    private var completion: ((Result<Void, SendFailure>) -> Void)?
    private var handlingWrite = false
    private var sendCounter: UInt16 = 0
    private var inboundFrames = SecureFrameAssembler()
    private var receiverCapabilities: Set<String> = []

    override init() {
        pairing = PairingController()
        super.init()
        pairing.onSubmitPIN = { [weak self] pin in self?.submitPIN(pin) }
        pairing.onCancelPIN = { [weak self] in self?.cancelPIN() }
        pairing.onRemoveRegistration = { [weak self] in self?.removeRegistration() }
    }

    func start() {
        guard !running else { return }; running = true
        onStatus?(nil)
        onConnectionChange?(.connecting)
        if let manager {
            if manager.state == .poweredOn { setup(manager) }
        } else { manager = CBPeripheralManager(delegate: self, queue: .main) }
    }
    func stop() {
        running = false; central = nil; resetConnection()
        manager?.stopAdvertising(); manager?.removeAllServices()
        onConnectionChange?(.disconnected)
    }
    func cancelPending() { completion = nil; completionFrame = nil }
    func send(_ message: OutgoingMessage, completion: @escaping (Result<Void, SendFailure>) -> Void) {
        guard ready, case let .session(session) = link else { completion(.failure(.disconnected)); return }
        cancelPending()
        let json: Data
        do { json = try ChunkCodec.encode(message) }
        catch { completion(.failure(error as? SendFailure ?? .transport)); return }
        guard enqueueSecure(json, session) else { completion(.failure(.transport)); return }
        self.completion = completion; completionFrame = outbox.count; drain()
    }

    // MARK: Outgoing frames

    private func drain() {
        guard !handlingWrite, let central, let manager, let tx else { return }
        var finished: ((Result<Void, SendFailure>) -> Void)?
        while nextFrame < outbox.count {
            guard manager.updateValue(outbox[nextFrame], for: tx, onSubscribedCentrals: [central]) else { break }
            nextFrame += 1
            if let end = completionFrame, nextFrame >= end {
                completionFrame = nil; finished = completion; completion = nil
            }
        }
        if nextFrame == outbox.count { outbox.removeAll(); nextFrame = 0 }
        finished?(.success(()))
        if case .closed = link, outbox.isEmpty { release() }
    }

    /// Pre-session pairing messages travel as plaintext V2 chunks.
    private func enqueuePlain(_ message: PairingOutbound) {
        guard let central else { return }
        let id = UUID()
        if let frames = try? ChunkCodec.frames(json: message.json(id: id), id: id,
                                                maximumSize: central.maximumUpdateValueLength) {
            outbox += frames
        }
    }

    /// Seals one JSON message and queues its `E2` frames. A failure leaves the stream unusable.
    @discardableResult private func enqueueSecure(_ json: Data, _ session: SecureSession) -> Bool {
        guard let central else { return false }
        do {
            for record in try session.seal(json) {
                outbox += try SecureFraming.frames(counter: sendCounter, record: record,
                                                   maximumSize: central.maximumUpdateValueLength)
                sendCounter &+= 1
            }
            return true
        } catch {
            close("通信を暗号化できませんでした。PCとの接続をやり直してください")
            return false
        }
    }

    private func sendSenderInfo(_ session: SecureSession) {
        // Version discovery is optional; an encoding failure leaves normal input available.
        guard let json = try? ChunkCodec.encode(SenderInfoMessage()) else { return }
        enqueueSecure(json, session)
    }

    // MARK: Connection state

    private func resetConnection() {
        let wasPrompting = pairing.pinRequest != nil
        ready = false; link = .idle
        outbox.removeAll(); nextFrame = 0; cancelPending()
        sendCounter = 0; inboundFrames = SecureFrameAssembler()
        receiverCapabilities.removeAll()
        onPeerVersion?(nil)
        if wasPrompting { pairing.dismissPIN() }
    }

    /// Ends the secure link for this connection; the PC must reconnect with a new handshake. Frames
    /// already queued (e.g. `pair_committed`) are still sent, then the central is released.
    private func close(_ status: String?) {
        let wasReady = ready
        ready = false; link = .closed; cancelPending()
        receiverCapabilities.removeAll()
        pairing.dismissPIN()
        onStatus?(status)
        if wasReady {
            onPeerVersion?(nil)
            onConnectionChange?(.reconnecting)
        }
        drain()
    }

    /// Stops serving the current central and advertises again. A peripheral cannot disconnect a
    /// central; later writes from it fail the identifier check. The visible status is kept.
    private func release() {
        central = nil; resetConnection()
        onConnectionChange?(hasConnected ? .reconnecting : .disconnected); advertise()
    }

    /// Bounds how long a central may hold this iPhone without an authenticated session.
    private func scheduleRelease() {
        releaseTimer?.cancel(); releaseTimer = nil
        guard central != nil, !ready else { return }
        let limit: TimeInterval
        switch link {
        case let .awaitingPIN(_, expiresAt): limit = max(0, expiresAt.timeIntervalSinceNow)
        case .closed: limit = Self.closeFlushLimit
        default: limit = Self.stageLimit
        }
        releaseTimer = scheduler.schedule(after: limit) { [weak self] in self?.stageExpired() }
    }

    private func stageExpired() {
        switch link {
        case .awaitingPIN:
            enqueuePlain(.pairAbort(.expired)); close(Self.abortMessage(.expired))
        case .awaitingConfirm, .registering:
            enqueuePlain(.pairAbort(.failed)); close("PCから応答がないため、ペアリングを中断しました")
        case let .awaitingCommit(session, _, _, _):
            enqueueSecure(PairingOutbound.pairAbort(.failed).json(), session)
            close("PCから応答がないため、ペアリングを中断しました")
        case .idle, .session, .closed:
            release()
        }
    }

    private func setup(_ manager: CBPeripheralManager) {
        manager.removeAllServices()
        let tx = CBMutableCharacteristic(type: Self.txUUID, properties: [.notify, .notifyEncryptionRequired], value: nil, permissions: [])
        let rx = CBMutableCharacteristic(type: Self.rxUUID, properties: [.write], value: nil, permissions: [.writeable, .writeEncryptionRequired])
        let status = CBMutableCharacteristic(type: Self.statusUUID, properties: [.write], value: nil, permissions: [.writeable, .writeEncryptionRequired])
        self.tx = tx
        let service = CBMutableService(type: Self.serviceUUID, primary: true)
        service.characteristics = [tx, rx, status]; manager.add(service)
    }
    private func advertise() {
        guard running, manager?.state == .poweredOn else { return }
        manager?.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [Self.serviceUUID],
                                   CBAdvertisementDataLocalNameKey: "VirtualKeyboard"])
    }
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard running else { return }
        if peripheral.state == .poweredOn { onStatus?(nil); setup(peripheral) }
        else {
            central = nil; resetConnection()
            switch peripheral.state {
            case .poweredOff: onStatus?("Bluetoothがオフです")
            case .unauthorized: onStatus?("設定でBluetoothの利用を許可してください")
            case .unsupported: onStatus?("Bluetoothを利用できません")
            default: onStatus?("Bluetoothを準備しています…")
            }
            onConnectionChange?(hasConnected ? .reconnecting : .disconnected)
        }
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard running else { return }
        if error == nil { advertise() }
        else { onStatus?("Bluetoothを開始できませんでした"); onConnectionChange?(.disconnected) }
    }
    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard running, !ready else { return }
        // Keep the last pairing or authentication result visible while waiting for the PC.
        if error != nil { onStatus?("Bluetoothの接続待機を開始できませんでした") }
        onConnectionChange?(error == nil && hasConnected ? .reconnecting : .disconnected)
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        guard running, characteristic.uuid == Self.txUUID, self.central == nil else { return }
        // Set the central first so the reset arms the release timer for it.
        self.central = central; resetConnection(); peripheral.stopAdvertising()
        onConnectionChange?(hasConnected ? .reconnecting : .connecting)
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard self.central?.identifier == central.identifier else { return }
        switch link {
        case .awaitingPIN, .awaitingConfirm, .registering, .awaitingCommit:
            onStatus?("PCとの接続が切れたため、ペアリングを中断しました")
        case .session: onStatus?(nil)
        case .idle, .closed: break
        }
        release()
    }
    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) { drain() }

    // MARK: Incoming writes

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        handlingWrite = true
        var result: CBATTError.Code = .success
        for request in requests {
            // Only the one held central is served, so no other central can start pairing while a
            // PIN prompt is open; released centrals are refused here too.
            guard running, request.central.identifier == central?.identifier else {
                result = .insufficientAuthorization; break
            }
            guard request.offset == 0, let data = request.value, !data.isEmpty, data.count <= Self.maxWriteBytes else {
                result = .invalidAttributeValueLength; break
            }
            // Status carried plaintext ACKs before pairing; registered sessions use encrypted RX only.
            guard request.characteristic.uuid == Self.rxUUID else { result = .requestNotSupported; break }
            do { try receive(data) } catch let rejection as Rejection { result = rejection.code; break }
            catch { result = .unlikelyError; break }
        }
        peripheral.respond(to: first, withResult: result)
        handlingWrite = false
        drain()
    }

    private func receive(_ data: Data) throws {
        if data.first == UInt8(ascii: "{") { try receivePlain(data) }
        else if data.starts(with: [UInt8(ascii: "E"), UInt8(ascii: "2")]) { try receiveFrame(data) }
        else { throw Rejection.unsupported }
    }

    private func receivePlain(_ data: Data) throws {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Rejection.unsupported
        }
        if object["type"] as? String == "hello" {
            onStatus?("このPCのReceiverは安全な接続に対応していません。Receiverを更新してください")
            throw Rejection.unauthorized
        }
        guard let message = PairingInbound(object) else { throw Rejection.unsupported }
        switch (message, link) {
        case let (.pairStart(cpace), .idle), let (.pairStart(cpace), .awaitingPIN), let (.pairStart(cpace), .awaitingConfirm):
            beginPairing(cpace)
        case let (.pairConfirm(tag), .awaitingConfirm(pake, expiresAt)):
            confirmPairing(pake, tag: tag, expiresAt: expiresAt)
        case let (.pairNoise(noise), .registering(handshake, transaction, expiresAt)):
            continueRegistration(handshake, noise: noise, transaction: transaction, expiresAt: expiresAt)
        case let (.sessionStart(noise), .idle):
            try acceptSession(noise)
        case let (.pairAbort(reason), .awaitingPIN), let (.pairAbort(reason), .awaitingConfirm),
             let (.pairAbort(reason), .registering):
            link = .idle; pairing.dismissPIN(); onStatus?(Self.abortMessage(reason))
        case (.pairAbort, .idle), (.pairAbort, .closed):
            break
        default:
            throw Rejection.unsupported
        }
    }

    private func beginPairing(_ cpace: Data) {
        // A cancelled prompt is not reopened right away, whoever asks.
        guard Date() >= pairStartRefusedUntil else { enqueuePlain(.pairAbort(.busy)); return }
        guard let registration = pairing.load() else {
            enqueuePlain(.pairAbort(.failed)); link = .idle; pairing.dismissPIN()
            onStatus?("登録情報を読み込めません。iPhoneのロックを解除してから再試行してください"); return
        }
        guard !registration.isRegistered else {
            enqueuePlain(.pairAbort(.busy)); link = .idle; pairing.dismissPIN()
            onStatus?("このiPhoneは既にPCと登録済みです。登録し直す場合は設定で登録を削除してください"); return
        }
        let expiresAt = Date().addingTimeInterval(Pairing.pinLifetime)
        link = .awaitingPIN(pcMessage: cpace, expiresAt: expiresAt)
        pairing.requestPIN(expiresAt: expiresAt)
        onStatus?("PCに表示された6桁のPINを入力してください")
    }

    private func submitPIN(_ pin: String) {
        guard case let .awaitingPIN(cpace, expiresAt) = link else { pairing.dismissPIN(); return }
        guard Pairing.isValidPIN(pin) else { return }
        defer { pairing.dismissPIN(); drain() }
        if Date() >= expiresAt {
            enqueuePlain(.pairAbort(.expired)); link = .idle
            onStatus?(Self.abortMessage(.expired))
        } else if let pake = try? PhonePairing(pin: pin, pcMessage: cpace) {
            enqueuePlain(.pairCPace(cpace: pake.message, tag: pake.tag))
            link = .awaitingConfirm(pake, expiresAt: expiresAt)
            onStatus?("PCで確認しています…")
        } else {
            enqueuePlain(.pairAbort(.failed)); link = .idle
            onStatus?(Self.abortMessage(.failed))
        }
    }

    private func cancelPIN() {
        defer { pairing.dismissPIN() }
        guard case .awaitingPIN = link else { return }
        pairStartRefusedUntil = Date().addingTimeInterval(Self.cancelCooldown)
        enqueuePlain(.pairAbort(.cancelled)); link = .idle
        onStatus?("ペアリングを取り消しました")
        drain()
    }

    private func confirmPairing(_ pake: PhonePairing, tag: Data, expiresAt: Date) {
        do {
            let handshake = try pake.confirm(pcTag: tag, keys: pairing.identity())
            link = .registering(handshake, transaction: pake.transaction, expiresAt: expiresAt)
        } catch {
            enqueuePlain(.pairAbort(.failed)); link = .idle
            onStatus?(error is SecureCoreError
                      ? "PCを確認できませんでした。ペアリングを中止しました"
                      : "キーチェーンに保存できません。iPhoneのロックを解除してから再試行してください")
        }
    }

    private func continueRegistration(_ handshake: NoiseHandshake, noise: Data, transaction: Data, expiresAt: Date) {
        do {
            try handshake.read(noise)
            guard handshake.isFinished else { enqueuePlain(.pairNoise(try handshake.write())); return }
            let proof = try handshake.recoveryProof(transaction: transaction)
            let (peer, session) = try handshake.finish()
            try pairing.save(.provisional(peer: peer, transaction: transaction, proof: proof, expiresAt: expiresAt))
            link = .awaitingCommit(session, peer: peer, transaction: transaction, proof: proof)
        } catch {
            enqueuePlain(.pairAbort(.failed)); link = .idle
            onStatus?(Self.abortMessage(.failed))
        }
    }

    private func acceptSession(_ noise: Data) throws {
        guard let registration = pairing.load() else {
            close("登録情報を読み込めません。iPhoneのロックを解除してください"); throw Rejection.unauthorized
        }
        guard let peer = registration.sessionPeer else {
            close(registration == .none ? "このPCは登録されていません。PCでペアリングを開始してください"
                                        : "登録が完了していません。PCで再ペアリングしてください")
            throw Rejection.unauthorized
        }
        guard let keys = try? pairing.existingIdentity() else {
            close("登録情報を読み込めません。登録を削除して再ペアリングしてください"); throw Rejection.unauthorized
        }
        do {
            let handshake = try NoiseHandshake.sessionAccept(keys: keys, peerPublicKey: peer)
            try handshake.read(noise)
            let reply = try handshake.write()
            let (_, session) = try handshake.finish()
            enqueuePlain(.sessionAccept(noise: reply))
            link = .session(session)
        } catch {
            // Anyone can make KK fail, so never suggest removing the registration here.
            close("接続相手のPCを確認できませんでした。登録したPCから接続し直してください"); throw Rejection.unauthorized
        }
    }

    private func receiveFrame(_ frame: Data) throws {
        guard let session = link.secureSession else { throw Rejection.unauthorized }
        let message: Data
        do {
            guard let record = try inboundFrames.add(frame), let opened = try session.open(record) else { return }
            message = opened
        } catch {
            close("通信の検証に失敗しました。PCとの接続をやり直してください"); throw Rejection.invalid
        }
        guard let object = try? JSONSerialization.jsonObject(with: message) as? [String: Any],
              let type = object["type"] as? String else { throw Rejection.unsupported }
        if PairingInbound.types.contains(type) { receiveSecurePairing(PairingInbound(object), session) }
        else { try receiveSessionMessage(type, object: object, json: message, session) }
    }

    private func receiveSecurePairing(_ message: PairingInbound?, _ session: SecureSession) {
        switch (message, link) {
        case let (.pairCommit(transaction)?, .awaitingCommit(_, peer, expected, proof)) where transaction == expected:
            do { try pairing.save(.registered(peer: peer, transaction: transaction, proof: proof)) } catch {
                enqueueSecure(PairingOutbound.pairAbort(.failed).json(), session)
                close("登録を保存できませんでした。iPhoneのロックを解除してから再ペアリングしてください"); return
            }
            enqueueSecure(PairingOutbound.pairCommitted(transaction: transaction).json(), session)
            close("PCを登録しました。PCが接続し直すまでお待ちください")
        case let (.pairRecover(transaction)?, .session):
            guard case let .registered(_, mine, proof) = pairing.registration, mine == transaction else {
                enqueueSecure(PairingOutbound.pairAbort(.failed).json(), session)
                close("PCで登録を確認できません。iPhoneの登録を削除して再ペアリングしてください"); return
            }
            enqueueSecure(PairingOutbound.pairRecovered(transaction: transaction, proof: proof).json(), session)
        case (.unpair?, .session):
            try? pairing.save(.none)
            close("PCで登録が解除されました。使用するにはもう一度ペアリングしてください")
        case let (.pairAbort(reason)?, .awaitingCommit(_, _, transaction, _)):
            if case let .provisional(_, stored, _, _) = pairing.registration, stored == transaction {
                try? pairing.save(.none)
            }
            close(Self.abortMessage(reason))
        case (.pairAbort?, .session):
            close("PCが接続を中止しました")
        default:
            // Missing or mismatched transaction, or a message out of place: abort this connection.
            enqueueSecure(PairingOutbound.pairAbort(.failed).json(), session)
            close(Self.abortMessage(.failed))
        }
    }

    private func receiveSessionMessage(_ type: String, object: [String: Any], json: Data,
                                       _ session: SecureSession) throws {
        guard case .session = link else { throw Rejection.unsupported }
        if type == "hello" {
            guard !ready else { return }
            guard object["version"] as? Int == VersionInfo.protocolVersion else {
                close("通信バージョンが対応していません"); throw Rejection.unsupported
            }
            ready = true; hasConnected = true; scheduleRelease()
            let capabilities = object["capabilities"] as? [String] ?? []
            receiverCapabilities = Set(capabilities)
            onPeerVersion?(PeerVersionInfo(
                protocolVersion: object["protocol_version"] as? Int ?? 2,
                specificationVersion: object["specification_version"] as? String,
                applicationVersion: object["application_version"] as? String,
                buildNumber: object["build_number"] as? String,
                platform: object["platform"] as? String,
                capabilities: capabilities
            ))
            sendSenderInfo(session)
            onStatus?(nil)
            onConnectionChange?(.connected)
            return
        }
        guard ready else { throw Rejection.unsupported }
        let decoder = JSONDecoder()
        if type == "ack", let ack = try? decoder.decode(AckMessage.self, from: json), ack.isValid {
            onAck?(ack)
        } else if receiverCapabilities.contains("study_sync_v1"),
                  let message = try? decoder.decode(StudyStateMessage.self, from: json), message.isValid {
            onStudyState?(message)
        } else if receiverCapabilities.contains("clipboard_transfer"),
                  let message = try? decoder.decode(ClipboardTextMessage.self, from: json), message.isValid {
            onClipboardText?(message)
        } else { throw Rejection.unsupported }
    }

    private func removeRegistration() {
        if case let .session(session) = link {
            enqueueSecure(PairingOutbound.unpair.json(), session)
        }
        let removed = (try? pairing.save(.none)) != nil
        let status = removed ? "登録を削除しました。使用するにはPCとペアリングしてください"
                             : "登録を削除できませんでした。iPhoneのロックを解除してから再試行してください"
        switch link {
        case .session, .awaitingCommit: close(status)
        default: onStatus?(status)
        }
        drain()
    }

    private static func abortMessage(_ reason: PairingAbortReason?) -> String {
        switch reason {
        case .cancelled: return "ペアリングが取り消されました"
        case .expired: return "PINの有効期限が切れました。PCで新しいPINを表示してください"
        case .busy: return "PCが別のペアリングを処理中です。しばらくしてから再試行してください"
        case .failed, nil: return "ペアリングに失敗しました。PCで新しいPINを表示して再試行してください"
        }
    }
}
