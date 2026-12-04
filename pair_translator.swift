import Foundation
import CoreBluetooth
import Darwin

// User-authorized ONE handshake. Not OS bonding, recording, OTA, or account login.
// The public SDK default below is not a user account credential.
// Research probes require an explicit private pin; self-tests use a synthetic fixture.
let policySelfTest = CommandLine.arguments.contains("--self-test")
let configuredTargetID: UUID? = ProcessInfo.processInfo.environment["B01A_DEVICE_UUID"].flatMap { raw in
    guard raw.utf8.count == 36, let id=UUID(uuidString:raw),id.uuidString != "00000000-0000-0000-0000-000000000000" else{return nil}
    return id
}
let targetID = policySelfTest ? UUID(uuidString:"11111111-2222-4333-8444-555555555555")! : (configuredTargetID ?? UUID(uuidString:"00000000-0000-0000-0000-000000000000")!)
let requiredServices: Set<String> = ["FF00", "FF10", "FEF5"]
func decodeHex(_ text: String) -> Data? {
    guard text.count == 32, text.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
    let chars = Array(text)
    var bytes = [UInt8]()
    for i in stride(from: 0, to: chars.count, by: 2) {
        guard let byte = UInt8(String(chars[i...i+1]), radix: 16) else { return nil }
        bytes.append(byte)
    }
    return Data(bytes)
}
let sdkDefault = decodeHex("5686f5ea0aca4d76aa68108afd9696e9")!
// MyApp SDK: FROM_SYSTEM(true, true); binding(recordMode=false).
// Intentionally omit speed configuration and all recording/data/OTA operations.
let approvedPackets = [Data([0x18, 0x01, 0x01, 0x01]), Data([0x0D]) + sdkDefault + Data([0x00])]
func approved(_ id: UUID, _ services: Set<String>) -> Bool {
    id == targetID && requiredServices.isSubset(of: services)
}
func mayWrite(_ service: String, _ characteristic: String, _ packet: Data, _ index: Int) -> Bool {
    service == "FF00" && characteristic == "FF01" && approvedPackets.indices.contains(index) && packet == approvedPackets[index]
}
func bindingStatus(_ packet: Data, sent: Bool) -> UInt8? {
    guard sent, packet.count == 2, packet.first == 0x0C else { return nil }
    return packet[packet.startIndex + 1]
}
func log(_ text: String) { print(text); fflush(stdout) }

if CommandLine.arguments.contains("--self-test") {
    assert(approved(targetID, requiredServices))
    assert(!approved(UUID(), requiredServices))
    for service in requiredServices { assert(!approved(targetID, requiredServices.subtracting([service]))) }
    assert(sdkDefault.count == 16 && approvedPackets[1].count == 18)
    assert(approvedPackets[1].last == 0 && approvedPackets[0] == Data([24, 1, 1, 1]))
    for (i, packet) in approvedPackets.enumerated() {
        assert(mayWrite("FF00", "FF01", packet, i))
        assert(!mayWrite("FEF5", "FF01", packet, i))
        assert(!mayWrite("FF00", "FF11", packet, i))
        assert(!mayWrite("FF00", "FF01", packet, i + 1))
    }
    assert(!mayWrite("FF00", "FF01", Data([0x14, 1]), 0))
    assert(!mayWrite("FF00", "FF01", approvedPackets[0], -1))
    assert(!mayWrite("FF00", "FF01", approvedPackets[0], 2))
    assert(decodeHex("bad") == nil && decodeHex(String(repeating: "g", count: 32)) == nil)
    assert(bindingStatus(Data([12, 1]), sent: true) == 1)
    assert(bindingStatus(Data([12, 2]), sent: true) == 2)
    assert(bindingStatus(Data([12, 1]), sent: false) == nil)
    assert(bindingStatus(Data([12]), sent: true) == nil)
    assert(bindingStatus(Data([12, 1, 0]), sent: true) == nil)
    assert(bindingStatus(Data([20, 1]), sent: true) == nil)
    log("PAIR POLICY TESTS PASSED")
    exit(0)
}
guard CommandLine.arguments.contains("--execute-once") else {
    log("No Bluetooth action. Use --self-test, or explicitly --execute-once after user authorization.")
    exit(0)
}

guard configuredTargetID != nil else {
    log("DEVICE_CONFIGURATION_REQUIRED: provide the explicitly approved B01A_DEVICE_UUID; no Bluetooth action.")
    exit(2)
}

final class Pairer: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var central: CBCentralManager!
    var target: CBPeripheral?
    var command: CBCharacteristic?
    var scanning = false
    var subscribed = false
    var finishing = false
    var writesIssued = 0
    var result: Int32 = 0
    var signalSources = [DispatchSourceSignal]()

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { self.finish(20, "Interrupted; cancel connection") }
            source.resume(); signalSources.append(source)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 65) { self.finish(3, "Overall timeout") }
    }
    func finish(_ code: Int32, _ message: String) {
        guard !finishing else { return }
        finishing = true; result = code
        central.stopScan()
        log("RESULT \(message); writesIssued=\(writesIssued)/2")
        if let p = target, p.state != .disconnected {
            log("Cancel connection; no further GATT commands")
            central.cancelPeripheralConnection(p)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                log("CLEANUP disconnect callback not confirmed")
                exit(21)
            }
        } else { log("CLEANUP already disconnected"); exit(code) }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        log("Bluetooth state=\(central.state.rawValue), authorization=\(CBManager.authorization.rawValue)")
        guard !finishing else { return }
        if central.state == .poweredOn && !scanning && target == nil {
            scanning = true
            log("Scanning pinned device only; one connection attempt, no retry")
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            DispatchQueue.main.asyncAfter(deadline: .now() + 25) {
                if self.target == nil { self.finish(4, "Pinned candidate not advertised with required services") }
            }
        } else if [.poweredOff, .unauthorized, .unsupported].contains(central.state) { finish(2, "Bluetooth unavailable") }
    }
    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard !finishing, target == nil, p.identifier == targetID else { return }
        let services = Set((advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map { $0.uuidString })
        guard approved(p.identifier, services) else { return }
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        guard name.hasPrefix("小豹AI翻译棒录音版"), name.utf8.last == 4 else { return }
        target = p; p.delegate = self; central.stopScan()
        log("APPROVED pinned target; RSSI=\(RSSI); required services matched")
        central.connect(p, options: nil)
    }
    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        guard !finishing else { central.cancelPeripheralConnection(p); return }
        log("CONNECTED; discover services, no private reads")
        p.discoverServices(nil)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        finish(5, "Connect failed")
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        log("DISCONNECTED errorPresent=\(error != nil)")
        if finishing { exit(result) }
        finish(6, "Unexpected disconnect")
    }
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard !finishing else { return }
        guard error == nil, let services = p.services,
              approved(p.identifier, Set(services.map { $0.uuid.uuidString })),
              let commandService = services.first(where: { $0.uuid == CBUUID(string: "FF00") }) else {
            finish(7, "GATT identity mismatch or discovery failure"); return
        }
        p.discoverCharacteristics([CBUUID(string: "FF01"), CBUUID(string: "FF02")], for: commandService)
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard !finishing, service.uuid == CBUUID(string: "FF00") else { return }
        guard error == nil, let chars = service.characteristics,
              let writer = chars.first(where: { $0.uuid == CBUUID(string: "FF01") && $0.properties.contains(.write) }),
              let notify = chars.first(where: { $0.uuid == CBUUID(string: "FF02") && $0.properties.contains(.notify) }) else {
            finish(8, "Command characteristics/properties mismatch"); return
        }
        command = writer
        log("SUBSCRIBE FF02 command notifications only")
        p.setNotifyValue(true, for: notify)
    }
    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard !finishing, c.service?.uuid == CBUUID(string: "FF00"), c.uuid == CBUUID(string: "FF02") else { return }
        guard error == nil, c.isNotifying else { finish(9, "Command subscription failed"); return }
        guard !subscribed else { return }
        subscribed = true; sendNext(p)
    }
    func sendNext(_ p: CBPeripheral) {
        guard !finishing else { return }
        guard subscribed, p === target, let c = command, writesIssued < approvedPackets.count,
              let service = c.service,
              mayWrite(service.uuid.uuidString, c.uuid.uuidString, approvedPackets[writesIssued], writesIssued) else {
            finish(10, "Write policy refused"); return
        }
        let packet = approvedPackets[writesIssued]
        writesIssued += 1
        log(writesIssued == 1 ? "WRITE FF01 init=18 01 01 01" : "WRITE FF01 binding=0D [SDK_DEFAULT_16_BYTES] 00; normal/non-recording mode")
        p.writeValue(packet, for: c, type: .withResponse)
    }
    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard !finishing, c === command else { return }
        guard error == nil else { finish(11, "Command ATT write failed"); return }
        log("ATT_WRITE_OK index=\(writesIssued); ATT acknowledgment is not binding success")
        if writesIssued == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.sendNext(p) }
        } else if writesIssued == 2 {
            log("Await device binding reply 0C status; no more writes")
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { self.finish(12, "No binding confirmation within 15 seconds") }
        }
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard !finishing, c.service?.uuid == CBUUID(string: "FF00"), c.uuid == CBUUID(string: "FF02") else { return }
        guard error == nil, let data = c.value else { finish(13, "Command notification error"); return }
        if let status = bindingStatus(data, sent: writesIssued == 2) {
            log(String(format: "DEVICE_BIND_REPLY 0C %02X", status))
            switch status {
            case 1: finish(0, "BINDING_ACCEPTED by device; recording/OTA not tested")
            case 2: finish(14, "BINDING_REFUSED; no alternate code or retry")
            default: finish(15, "BINDING_FAILED_OR_UNKNOWN; no retry")
            }
        } else {
            let opcode = data.first.map { String(format: "%02X", $0) } ?? "none"
            log("COMMAND_NOTIFICATION opcode=\(opcode) length=\(data.count); payload not logged")
        }
    }
}
let pairer = Pairer()
RunLoop.main.run()
