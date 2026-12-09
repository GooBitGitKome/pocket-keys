// CoreBluetooth Central probe. Optional notification subscription; no GATT writes or PC input.
import CoreBluetooth
import Darwin
import Foundation

final class Probe: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let service = CBUUID(string: "B8300001-8AEE-4B2C-9DA7-50E441934D31")
    private let required = Set([
        CBUUID(string: "B8300002-8AEE-4B2C-9DA7-50E441934D31"),
        CBUUID(string: "B8300003-8AEE-4B2C-9DA7-50E441934D31"),
        CBUUID(string: "B8300004-8AEE-4B2C-9DA7-50E441934D31"),
    ])
    private var manager: CBCentralManager!
    private var selected: CBPeripheral?
    private var candidates: [UUID: CBPeripheral] = [:]
    private var timer: DispatchSourceTimer?
    private let callbackQueue: DispatchQueue
    private let scanOnly: Bool
    private let peerID: UUID?
    private let subscribe: Bool
    private var succeeded = false
    private let started = ProcessInfo.processInfo.systemUptime

    init(backgroundQueue: Bool, scanOnly: Bool, peerID: UUID?, subscribe: Bool) {
        callbackQueue = backgroundQueue ? DispatchQueue(label: "pocketkeys.probe.corebluetooth") : .main
        self.scanOnly = scanOnly
        self.peerID = peerID
        self.subscribe = subscribe
        super.init()
        manager = CBCentralManager(delegate: self, queue: callbackQueue)
        timeout(10) { [weak self] in
            self?.phase("adapter_timeout")
            self?.finish(1)
        }
    }

    private func phase(_ name: String, _ detail: String = "") {
        let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        print("\(name): \(ms) ms\(detail.isEmpty ? "" : " " + detail)")
        fflush(stdout)
    }

    private func timeout(_ seconds: TimeInterval, _ action: @escaping () -> Void) {
        timer?.cancel()
        let next = DispatchSource.makeTimerSource(queue: callbackQueue)
        next.schedule(deadline: .now() + seconds)
        next.setEventHandler(handler: action)
        timer = next
        next.resume()
    }

    private func finish(_ code: Int32) {
        timer?.cancel()
        manager.stopScan()
        exit(code)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        phase("adapter_state", "raw=\(central.state.rawValue)")
        guard central.state == .poweredOn else {
            if central.state != .unknown && central.state != .resetting { finish(1) }
            return
        }
        phase("scan_start")
        central.scanForPeripherals(withServices: nil)
        timeout(10) { [weak self] in self?.finishScan() }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertised = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        guard advertised.contains(service) else { return }
        guard candidates[peripheral.identifier] == nil else { return }
        candidates[peripheral.identifier] = peripheral
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let cachedName = peripheral.name
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)
            .map { String($0.boolValue) } ?? "unknown"
        phase("candidate", "id=\(peripheral.identifier.uuidString) advertised_name=\(String(reflecting: advertisedName)) cached_name=\(String(reflecting: cachedName)) connectable=\(connectable) rssi=\(RSSI)")
    }

    private func finishScan() {
        timer?.cancel()
        manager.stopScan()
        phase("scan_finished", "candidates=\(candidates.count)")
        if scanOnly {
            if candidates.isEmpty { phase("scan_no_match") }
            finish(candidates.isEmpty ? 1 : 0)
            return
        }
        let matches = candidates.values.filter { peerID == nil || $0.identifier == peerID }
        guard let peripheral = matches.first, matches.count == 1 else {
            phase(candidates.isEmpty ? "scan_no_match" : matches.isEmpty ? "peer_not_found" : "scan_ambiguous")
            finish(1)
            return
        }
        selected = peripheral
        phase("scan_selected")
        phase("connect_start")
        manager.connect(peripheral)
        timeout(30) { [weak self] in
            guard let self else { return }
            self.phase("connect_timeout", "peripheral_state=\(peripheral.state.rawValue)")
            self.manager.cancelPeripheralConnection(peripheral)
            self.timeout(5) { [weak self] in
                self?.phase("cancel_callback_timeout")
                self?.finish(1)
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        timer?.cancel()
        phase("connect_ready")
        peripheral.delegate = self
        peripheral.discoverServices([service])
        timeout(10) { [weak self] in
            self?.phase("services_timeout")
            central.cancelPeripheralConnection(peripheral)
            self?.timeout(5) { [weak self] in self?.finish(1) }
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        timer?.cancel()
        let nsError = error as NSError?
        phase("connect_failed", "domain=\(nsError?.domain ?? "none") code=\(nsError?.code ?? 0)")
        finish(1)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error = error as NSError? {
            phase("services_error", "domain=\(error.domain) code=\(error.code)")
            manager.cancelPeripheralConnection(peripheral)
            return
        }
        guard let found = peripheral.services?.first(where: { $0.uuid == service }) else {
            phase("required_gatt_missing")
            manager.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.discoverCharacteristics(Array(required), for: found)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        timer?.cancel()
        if let error = error as NSError? {
            phase("characteristics_error", "domain=\(error.domain) code=\(error.code)")
        } else if required.isSubset(of: Set(service.characteristics?.map(\.uuid) ?? [])) {
            phase("services_ready")
            if subscribe, let tx = service.characteristics?.first(where: { $0.uuid == CBUUID(string: "B8300002-8AEE-4B2C-9DA7-50E441934D31") }) {
                phase("subscribe_start")
                peripheral.setNotifyValue(true, for: tx)
                timeout(60) { [weak self] in
                    self?.phase("subscribe_timeout")
                    self?.disconnect(peripheral)
                }
                return
            }
            succeeded = true
        } else {
            phase("required_gatt_missing")
        }
        disconnect(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        timer?.cancel()
        if let error = error as NSError? {
            phase("subscribe_error", "domain=\(error.domain) code=\(error.code)")
        } else if characteristic.isNotifying {
            phase("subscribe_ready")
            succeeded = true
        } else {
            phase("subscribe_not_enabled")
        }
        disconnect(peripheral)
    }

    private func disconnect(_ peripheral: CBPeripheral) {
        manager.cancelPeripheralConnection(peripheral)
        timeout(5) { [weak self] in
            self?.phase("cancel_callback_timeout")
            self?.finish(1)
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        timer?.cancel()
        let nsError = error as NSError?
        let detail = nsError.map { "domain=\($0.domain) code=\($0.code)" } ?? ""
        phase("disconnect_ready", detail)
        finish(succeeded ? 0 : 1)
    }
}

var arguments = Array(CommandLine.arguments.dropFirst())
var peerID: UUID?
if let index = arguments.firstIndex(of: "--peer") {
    guard arguments.count > index + 1, let parsed = UUID(uuidString: arguments[index + 1]) else {
        fputs("--peer requires a UUID\n", stderr)
        exit(2)
    }
    peerID = parsed
    arguments.removeSubrange(index...index + 1)
}
guard arguments.allSatisfy({ $0 == "--background-queue" || $0 == "--scan-only" || $0 == "--subscribe" })
        && Set(arguments).count == arguments.count
        && (!arguments.contains("--subscribe") || (peerID != nil && !arguments.contains("--scan-only"))) else {
    fputs("usage: swift native_macos_probe.swift [--background-queue] [--scan-only] [--peer UUID] [--subscribe with --peer]\n", stderr)
    exit(2)
}
let probe = Probe(backgroundQueue: arguments.contains("--background-queue"),
                  scanOnly: arguments.contains("--scan-only"), peerID: peerID,
                  subscribe: arguments.contains("--subscribe"))
let keepAlive = Port()
RunLoop.main.add(keepAlive, forMode: .default)
withExtendedLifetime((probe, keepAlive)) { RunLoop.main.run() }
