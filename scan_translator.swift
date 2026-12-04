import Foundation
import CoreBluetooth

final class Scanner: NSObject, CBCentralManagerDelegate {
    var central: CBCentralManager!
    var seen = Set<UUID>()
    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        print("Bluetooth state: \(central.state.rawValue), authorization: \(CBManager.authorization.rawValue)")
        fflush(stdout)
        if central.state == .poweredOn {
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                central.stopScan()
                print("Scan complete. Unique devices: \(self.seen.count)")
                exit(0)
            }
        } else if central.state == .unauthorized || central.state == .unsupported || central.state == .poweredOff {
            exit(2)
        }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard seen.insert(peripheral.identifier).inserted else { return }
        print("DEVICE \(peripheral.identifier) name=\(peripheral.name ?? "<unnamed>") RSSI=\(RSSI) advertisement=\(advertisementData)")
        fflush(stdout)
    }
}
let scanner = Scanner()
DispatchQueue.main.asyncAfter(deadline: .now() + 25) {
    print("Timed out waiting for Bluetooth readiness")
    exit(3)
}
RunLoop.main.run()
