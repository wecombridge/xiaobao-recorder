import Foundation
import CoreBluetooth
import Darwin

// User-authorized handshake plus THREE metadata queries. No recording/OTA/account login.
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
let approvedPackets = [Data([0x18, 0x01, 0x01, 0x01]), Data([0x0D]) + sdkDefault + Data([0x00]), Data([0x0F]), Data([0x11]), Data([0x12])]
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
func parseMetadata(_ packet: Data, expected: UInt8) -> (String, String)? {
    guard packet.first == expected, packet.count > 1, packet.count <= 41,
          let raw = String(data: packet.dropFirst(), encoding: .ascii) else { return nil }
    if expected == 0x0F {
        let sn = raw.hasPrefix("X") ? String(raw.dropFirst()) : raw
        guard sn.count >= 6, sn.count <= 40,
              sn.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else { return nil }
        return ("sn", sn)
    }
    guard expected == 0x11 || expected == 0x12,
          raw.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45,46,95].contains($0) }) else { return nil }
    return (expected == 0x11 ? "firmware" : "resource", raw)
}
func saveMetadata(_ values: [String: String]) throws {
    guard values.count == 3, values["sn"] != nil, values["firmware"] != nil, values["resource"] != nil else { throw NSError(domain: "Metadata", code: 1) }
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("research/private")
    let fm = FileManager.default
    if !fm.fileExists(atPath: dir.path) { try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
    let attrs = try fm.attributesOfItem(atPath: dir.path)
    guard attrs[.type] as? FileAttributeType == .typeDirectory,
          (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else { throw NSError(domain: "Metadata", code: 2) }
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    let file = dir.appendingPathComponent("device-metadata-20261201.json")
    let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
    guard fd >= 0 else { throw NSError(domain: "Metadata", code: 3) }
    defer { close(fd) }
    let data = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
    try data.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
            let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
            guard n > 0 else { throw NSError(domain: "Metadata", code: 4) }
            offset += n
        }
    }
    guard fsync(fd) == 0 else { throw NSError(domain: "Metadata", code: 5) }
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
    assert(approvedPackets.count == 5)
    assert(parseMetadata(Data([15]) + Data("XB01A1A123456789".utf8), expected: 15)?.1 == "B01A1A123456789")
    assert(parseMetadata(Data([17]) + Data("0.03.27".utf8), expected: 17)?.0 == "firmware")
    assert(parseMetadata(Data([18]) + Data("0.02.01".utf8), expected: 18)?.0 == "resource")
    assert(parseMetadata(Data([15,0]), expected: 15) == nil)
    assert(parseMetadata(Data([17,255]), expected: 17) == nil)
    assert(parseMetadata(Data([17,65]), expected: 18) == nil)
    assert(parseMetadata(Data([18]), expected: 18) == nil)
    assert(parseMetadata(Data([15]) + Data("BAD-SERIAL".utf8), expected: 15) == nil)
    log("VERSION POLICY TESTS PASSED")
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
    var bindingAccepted = false
    var writeInFlight = false
    var nextScheduled = false
    var pendingQuery: UInt8?
    var metadata = [String: String]()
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { self.finish(3, "Overall timeout") }
    }
    func finish(_ code: Int32, _ message: String) {
        guard !finishing else { return }
        finishing = true; result = code
        central.stopScan()
        log("RESULT \(message); writesIssued=\(writesIssued)/5")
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
        if writesIssued >= 2 {
            guard bindingAccepted && pendingQuery == nil else { finish(16, "Metadata query before binding or while pending refused"); return }
            pendingQuery = approvedPackets[writesIssued].first
        }
        let packet = approvedPackets[writesIssued]
        writesIssued += 1
        writeInFlight = true
        if writesIssued == 1 { log("WRITE FF01 init=18 01 01 01") }
        else if writesIssued == 2 { log("WRITE FF01 binding=0D [SDK_DEFAULT_16_BYTES] 00") }
        else {
            log(String(format: "WRITE FF01 metadata query=%02X", packet.first!))
            let expected = packet.first!
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                if self.pendingQuery == expected { self.finish(17, "Metadata reply timeout; no retry") }
            }
        }
        p.writeValue(packet, for: c, type: .withResponse)
    }
    func advanceMetadata(_ p: CBPeripheral) {
        guard !finishing, bindingAccepted, pendingQuery == nil, !writeInFlight, !nextScheduled else { return }
        if writesIssued == approvedPackets.count {
            do {
                try saveMetadata(metadata)
                log("METADATA_SAVED research/private/device-metadata-20261201.json mode=0600; SN not logged")
                finish(0, "SN and both versions received; no settings or OTA writes")
            } catch { finish(18, "Private metadata save failed; details suppressed") }
            return
        }
        nextScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            self.nextScheduled = false
            self.sendNext(p)
        }
    }
    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard !finishing, c === command else { return }
        guard error == nil else { finish(11, "Command ATT write failed"); return }
        writeInFlight = false
        log("ATT_WRITE_OK index=\(writesIssued); ATT acknowledgment is not a metadata response")
        if writesIssued == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.sendNext(p) }
        } else if writesIssued == 2 {
            log("Await device binding reply before metadata queries")
            if bindingAccepted { advanceMetadata(p) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                if !self.bindingAccepted { self.finish(12, "No binding confirmation within 15 seconds") }
            }
        } else { advanceMetadata(p) }
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard !finishing, c.service?.uuid == CBUUID(string: "FF00"), c.uuid == CBUUID(string: "FF02") else { return }
        guard error == nil, let data = c.value else { finish(13, "Command notification error"); return }
        if let status = bindingStatus(data, sent: writesIssued == 2) {
            log(String(format: "DEVICE_BIND_REPLY 0C %02X", status))
            switch status {
            case 1: bindingAccepted = true; advanceMetadata(p)
            case 2: finish(14, "BINDING_REFUSED; no alternate code or retry")
            default: finish(15, "BINDING_FAILED_OR_UNKNOWN; no retry")
            }
        } else if let expected = pendingQuery, data.first == expected {
            guard let (field, value) = parseMetadata(data, expected: expected) else {
                finish(19, "Malformed metadata response; payload suppressed"); return
            }
            metadata[field] = value
            pendingQuery = nil
            if field == "sn" { log("METADATA SN received; value suppressed") }
            else { log("METADATA \(field)=\(value)") }
            advanceMetadata(p)
        } else {
            let opcode = data.first.map { String(format: "%02X", $0) } ?? "none"
            log("COMMAND_NOTIFICATION opcode=\(opcode) length=\(data.count); payload not logged")
        }
    }
}
let pairer = Pairer()
RunLoop.main.run()
