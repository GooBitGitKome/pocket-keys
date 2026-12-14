import CoreBluetooth
import Foundation

@MainActor final class BLETransport: NSObject, Transport, CBPeripheralManagerDelegate {
    static let serviceUUID = CBUUID(string: "B8300001-8AEE-4B2C-9DA7-50E441934D31")
    static let txUUID = CBUUID(string: "B8300002-8AEE-4B2C-9DA7-50E441934D31")
    static let rxUUID = CBUUID(string: "B8300003-8AEE-4B2C-9DA7-50E441934D31")
    static let statusUUID = CBUUID(string: "B8300004-8AEE-4B2C-9DA7-50E441934D31")
    var onConnectionChange: ((ConnectionState) -> Void)?
    var onAck: ((AckMessage) -> Void)?
    var onStatus: ((String?) -> Void)?
    var onPeerVersion: ((PeerVersionInfo?) -> Void)?
    var onStudyState: ((StudyStateMessage) -> Void)?
    var onClipboardText: ((ClipboardTextMessage) -> Void)?
    private var manager: CBPeripheralManager?
    private var tx: CBMutableCharacteristic?
    private var central: CBCentral?
    var connectedPeerID: UUID? { central?.identifier }
    var trustedPeerID: UUID?
    private var running = false
    private var ready = false
    /// Set only after device pairing authenticates the PC; until then hello is rejected.
    private var peerAuthenticated = false
    private var hasConnected = false
    private var frames: [Data] = []
    private var nextFrame = 0
    private var controlFrames: [Data] = []
    private var nextControlFrame = 0
    private var completion: ((Result<Void, SendFailure>) -> Void)?
    private let incomingAssembler = IncomingFrameAssembler()
    private var receiverCapabilities: Set<String> = []

    func start() {
        guard !running else { return }; running = true
        onStatus?(nil)
        onConnectionChange?(.connecting)
        if let manager {
            if manager.state == .poweredOn { setup(manager) }
        } else { manager = CBPeripheralManager(delegate: self, queue: .main) }
    }
    func stop() {
        running = false; ready = false; central = nil
        receiverCapabilities.removeAll(); incomingAssembler.clear()
        onPeerVersion?(nil)
        cancelPending(); clearControl(); manager?.stopAdvertising(); manager?.removeAllServices()
        onConnectionChange?(.disconnected)
    }
    func cancelPending() { frames.removeAll(); nextFrame = 0; completion = nil }
    func send(_ message: OutgoingMessage, completion: @escaping (Result<Void, SendFailure>) -> Void) {
        guard ready, let central else { completion(.failure(.disconnected)); return }
        cancelPending()
        do { frames = try ChunkCodec.frames(for: message, maximumSize: central.maximumUpdateValueLength) }
        catch { completion(.failure(error as? SendFailure ?? .transport)); return }
        self.completion = completion; drain()
    }
    private func drain() {
        guard ready, let central, let manager, let tx else { return }
        while nextControlFrame < controlFrames.count {
            guard manager.updateValue(controlFrames[nextControlFrame], for: tx,
                                      onSubscribedCentrals: [central]) else { return }
            nextControlFrame += 1
        }
        clearControl()
        while nextFrame < frames.count {
            guard manager.updateValue(frames[nextFrame], for: tx, onSubscribedCentrals: [central]) else { return }
            nextFrame += 1
        }
        let finished = completion; cancelPending(); finished?(.success(()))
    }
    private func sendSenderInfo() {
        guard let central else { return }
        let message = SenderInfoMessage()
        do {
            controlFrames = try ChunkCodec.frames(for: message, id: message.id,
                                                  maximumSize: central.maximumUpdateValueLength)
            nextControlFrame = 0
            drain()
        } catch { /* Version discovery is optional; normal input remains available. */ }
    }
    private func clearControl() { controlFrames.removeAll(); nextControlFrame = 0 }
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
            central = nil; ready = false; cancelPending(); clearControl()
            receiverCapabilities.removeAll(); incomingAssembler.clear()
            onPeerVersion?(nil)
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
        onStatus?(error == nil ? nil : "Bluetoothの接続待機を開始できませんでした")
        onConnectionChange?(error == nil && hasConnected ? .reconnecting : .disconnected)
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        guard running, characteristic.uuid == Self.txUUID, self.central == nil else { return }
        if let trustedPeerID, central.identifier != trustedPeerID {
            onStatus?("固定されたPC以外からの接続を拒否しました")
            return
        }
        self.central = central; peripheral.stopAdvertising()
        onConnectionChange?(hasConnected ? .reconnecting : .connecting)
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard self.central?.identifier == central.identifier else { return }
        self.central = nil; ready = false; cancelPending(); clearControl()
        receiverCapabilities.removeAll(); incomingAssembler.clear()
        onPeerVersion?(nil)
        onConnectionChange?(hasConnected ? .reconnecting : .disconnected); advertise()
    }
    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) { drain() }
    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        var actions: [() -> Void] = []
        for request in requests {
            if let trustedPeerID, request.central.identifier != trustedPeerID {
                peripheral.respond(to: first, withResult: .insufficientAuthorization); return
            }
            guard running, request.central.identifier == central?.identifier else {
                peripheral.respond(to: first, withResult: .insufficientAuthorization); return
            }
            guard request.offset == 0, let data = request.value, data.count <= 512 else {
                peripheral.respond(to: first, withResult: .invalidAttributeValueLength); return
            }
            if request.characteristic.uuid == Self.rxUUID {
                if let hello = try? JSONSerialization.jsonObject(with: data) as? [String: Any], hello["type"] as? String == "hello" {
                    guard hello["version"] as? Int == VersionInfo.protocolVersion else {
                        onStatus?("通信バージョンが対応していません")
                        peripheral.respond(to: first, withResult: .requestNotSupported); return
                    }
                    guard peerAuthenticated else {
                        onStatus?("PCとのペアリングが完成するまで接続できません")
                        peripheral.respond(to: first, withResult: .insufficientAuthorization); return
                    }
                    actions.append { [weak self] in
                        guard let self, !self.ready else { return }
                        self.ready = true; self.hasConnected = true
                        let capabilities = hello["capabilities"] as? [String] ?? []
                        self.receiverCapabilities = Set(capabilities)
                        self.onPeerVersion?(PeerVersionInfo(
                            protocolVersion: hello["protocol_version"] as? Int ?? 2,
                            specificationVersion: hello["specification_version"] as? String,
                            applicationVersion: hello["application_version"] as? String,
                            buildNumber: hello["build_number"] as? String,
                            platform: hello["platform"] as? String,
                            capabilities: capabilities
                        ))
                        self.sendSenderInfo()
                        self.onConnectionChange?(.connected)
                    }
                } else if ready, !receiverCapabilities.isDisjoint(with: ["clipboard_transfer", "study_sync_v1"]) {
                    let assembled: (Data, Data)?
                    do { assembled = try incomingAssembler.add(data) }
                    catch {
                        peripheral.respond(to: first, withResult: .requestNotSupported); return
                    }
                    if let (token, payload) = assembled {
                        if receiverCapabilities.contains("study_sync_v1"),
                           let message = try? JSONDecoder().decode(StudyStateMessage.self, from: payload),
                           message.isValid, Self.uuidToken(message.id) == token {
                            actions.append { [weak self] in self?.onStudyState?(message) }
                        } else if receiverCapabilities.contains("clipboard_transfer"),
                                  let message = try? JSONDecoder().decode(ClipboardTextMessage.self, from: payload),
                                  message.isValid, Self.uuidToken(message.id) == token {
                            actions.append { [weak self] in self?.onClipboardText?(message) }
                        } else {
                            peripheral.respond(to: first, withResult: .requestNotSupported); return
                        }
                    }
                } else { peripheral.respond(to: first, withResult: .requestNotSupported); return }
            } else if request.characteristic.uuid == Self.statusUUID, ready,
                      let ack = try? JSONDecoder().decode(AckMessage.self, from: data), ack.isValid {
                actions.append { [weak self] in self?.onAck?(ack) }
            } else { peripheral.respond(to: first, withResult: .requestNotSupported); return }
        }
        peripheral.respond(to: first, withResult: .success)
        actions.forEach { $0() }
    }

    private static func uuidToken(_ id: UUID) -> Data {
        var value = id.uuid
        return withUnsafeBytes(of: &value) { Data($0.prefix(8)) }
    }
}
