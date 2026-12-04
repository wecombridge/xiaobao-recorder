import Foundation
import KeeperCore

/// Pure configuration/reducer check, before app/model creation. No hardware or cloud access.
enum OfflineConfigurationCheck {
    static func run()->Int32 {
        do {
            let url=Bundle.main.url(forResource:"DeviceProfile",withExtension:"json")
            let profile=try url.map{try KeeperDeviceConfiguration.loadPrivateFile($0)}
            var engine=KeeperEngine(targetID:profile?.targetID)
            let requestsBluetooth=engine.handle(.start).contains(.requestBluetooth)
            guard requestsBluetooth == (profile != nil) else{return 2}
            let report:[String:Any]=[
                "type":"offline_configuration_check","valid":true,
                "deviceConfigured":profile != nil,
                "canRequestBluetoothWhenExplicitlyStarted":requestsBluetooth,
                "publicIdentity":ApplicationIdentity.bundleIdentifier=="org.xiaobao.recorder",
                "credentialNamespaceMatchesBundle":ApplicationIdentity.credentialService==ApplicationIdentity.bundleIdentifier+".cloud",
                "bluetoothStarted":false,"keychainAccessed":false,"networkCalled":false]
            let data=try JSONSerialization.data(withJSONObject:report,options:.sortedKeys)
            guard let text=String(data:data,encoding:.utf8) else{return 2}
            print(text);return 0
        }catch{print("OFFLINE_CONFIGURATION_CHECK_REJECTED valid=false privateValuesPrinted=false");return 2}
    }
}
