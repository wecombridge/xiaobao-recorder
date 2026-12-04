import Foundation
import CoreBluetooth

// Pinned candidate approved by the user. No device control, binding or subscriptions.
// Research probes require an explicit private pin; self-tests use a synthetic fixture.
let policySelfTest = CommandLine.arguments.contains("--self-test")
let configuredTargetID: UUID? = ProcessInfo.processInfo.environment["B01A_DEVICE_UUID"].flatMap { raw in
    guard raw.utf8.count == 36, let id=UUID(uuidString:raw),id.uuidString != "00000000-0000-0000-0000-000000000000" else{return nil}
    return id
}
let targetID = policySelfTest ? UUID(uuidString:"11111111-2222-4333-8444-555555555555")! : (configuredTargetID ?? UUID(uuidString:"00000000-0000-0000-0000-000000000000")!)
let requiredServices: Set<String> = ["FF00", "FF10", "FEF5"]
let infoCharacteristics: Set<String> = ["2A24", "2A25", "2A26", "2A27", "2A28", "2A29"]

func isApprovedCandidate(_ id: UUID, _ services: Set<String>) -> Bool {
    id == targetID && requiredServices.isSubset(of: services)
}
func mayRead(_ service: String, _ characteristic: String, _ readable: Bool) -> Bool {
    readable && service == "180A" && infoCharacteristics.contains(characteristic)
}
func log(_ message: String) {
    print(message)
    fflush(stdout)
}

if CommandLine.arguments.contains("--self-test") {
    assert(isApprovedCandidate(targetID, requiredServices))
    assert(isApprovedCandidate(targetID, requiredServices.union(["180A"])))
    assert(!isApprovedCandidate(UUID(), requiredServices))
    for missing in requiredServices {
        assert(!isApprovedCandidate(targetID, requiredServices.subtracting([missing])))
    }
    for c in infoCharacteristics {
        assert(mayRead("180A", c, true))
        assert(!mayRead("180A", c, false))
        assert(!mayRead("FF00", c, true))
    }
    assert(!mayRead("180A", "2A23", true))
    assert(!mayRead("FF00", "FF02", true))
    log("POLICY TESTS PASSED")
    exit(0)
}

guard CommandLine.arguments.contains("--execute-once") else {
    log("No Bluetooth action. Use --self-test, or --execute-once with a private target after authorization.")
    exit(0)
}
guard configuredTargetID != nil else {
    log("DEVICE_CONFIGURATION_REQUIRED: provide the explicitly approved B01A_DEVICE_UUID; no Bluetooth action.")
    exit(2)
}

final class Inspector: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var central: CBCentralManager!
    var target: CBPeripheral?
    var scanning = false
    var finishing = false
    var result: Int32 = 0
    var pendingDiscoveries = 0
    var pendingReads = 0

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            if self.finishing { exit(self.result) }
            self.finish(3, "Overall timeout; disconnecting")
        }
    }

    func finish(_ code: Int32, _ message: String) {
        guard !finishing else { return }
        finishing = true
        result = code
        central.stopScan()
        log(message)
        if let p = target, p.state != .disconnected {
            central.cancelPeripheralConnection(p)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(code) }
        } else {
            exit(code)
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        log("Bluetooth state: \(central.state.rawValue), authorization: \(CBManager.authorization.rawValue)")
        if central.state == .poweredOn && !scanning && target == nil && !finishing {
            scanning = true
            log("Scanning for pinned UUID with FF00 + FF10 + FEF5; no other device will be connected")
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            DispatchQueue.main.asyncAfter(deadline: .now() + 25) {
                if self.target == nil { self.finish(4, "Approved candidate not found with required advertised services") }
            }
        } else if [.unauthorized, .unsupported, .poweredOff].contains(central.state) {
            finish(2, "Bluetooth unavailable")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard !finishing, target == nil, peripheral.identifier == targetID else { return }
        let services = Set((advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map { $0.uuidString })
        guard isApprovedCandidate(peripheral.identifier, services) else { return }
        target = peripheral
        peripheral.delegate = self
        central.stopScan()
        log("APPROVED CANDIDATE \(peripheral.identifier) name=\(String(reflecting: peripheral.name)) RSSI=\(RSSI) services=\(services.sorted())")
        if let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String {
            log("Advertisement name=\(String(reflecting: name)) UTF8=\(name.utf8.map { String(format: "%02X", $0) }.joined())")
        }
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard !finishing else { central.cancelPeripheralConnection(peripheral); return }
        log("CONNECTED name=\(String(reflecting: peripheral.name)); discovering services only")
        peripheral.discoverServices(nil)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        finish(5, "Connection failed: \(String(describing: error))")
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        log("DISCONNECTED error=\(String(describing: error))")
        if finishing { exit(result) }
        finish(6, "Device disconnected before enumeration completed")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard !finishing else { return }
        if let error = error { finish(7, "Service discovery failed: \(error)"); return }
        let services = peripheral.services ?? []
        let ids = Set(services.map { $0.uuid.uuidString })
        log("GATT SERVICES \(ids.sorted())")
        guard requiredServices.isSubset(of: ids) else {
            finish(8, "GATT services mismatch; no characteristics will be read")
            return
        }
        pendingDiscoveries = services.count
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
        checkDone()
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard !finishing else { return }
        pendingDiscoveries -= 1
        if let error = error { finish(9, "Characteristic discovery failed \(service.uuid): \(error)"); return }
        for c in service.characteristics ?? [] {
            log("CHAR service=\(service.uuid) uuid=\(c.uuid) properties=0x\(String(c.properties.rawValue, radix: 16))")
            if mayRead(service.uuid.uuidString, c.uuid.uuidString, c.properties.contains(.read)) {
                pendingReads += 1
                log("READ STANDARD DEVICE INFO \(c.uuid)")
                peripheral.readValue(for: c)
            }
        }
        checkDone()
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard !finishing else { return }
        guard let service = characteristic.service,
              mayRead(service.uuid.uuidString, characteristic.uuid.uuidString, characteristic.properties.contains(.read)) else { return }
        pendingReads -= 1
        if let error = error {
            log("READ FAILED \(characteristic.uuid): \(error)")
            result = 10
        } else {
            let data = characteristic.value ?? Data()
            let hex = data.map { String(format: "%02X", $0) }.joined(separator: " ")
            log("INFO \(characteristic.uuid) UTF8=\(String(reflecting: String(data: data, encoding: .utf8))) HEX=\(hex)")
        }
        checkDone()
    }
    func checkDone() {
        if pendingDiscoveries == 0 && pendingReads == 0 {
            finish(result, "Enumeration complete. No custom characteristic reads, writes, notification subscriptions or pairing requests were issued by this script.")
        }
    }
}

let inspector = Inspector()
RunLoop.main.run()
