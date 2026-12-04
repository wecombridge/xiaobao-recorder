import AppKit
import CoreBluetooth
import Foundation
import KeeperCore

/// Explicit, bounded observation only. Constructing it does not touch Bluetooth.
@MainActor final class ReadOnlyBluetoothProbe:NSObject,@preconcurrency CBCentralManagerDelegate {
    private let request:ReadOnlyBluetoothProbeRequest
    private let targetID:String?
    private var central:CBCentralManager?
    private var timer:DispatchSourceTimer?
    private var ownWindowObserver:NSObjectProtocol?
    private var began=false,ended=false,retrieved=false
    private var stateCallbackReceived=false,scanningStarted=false
    private var startedAt:Double=0
    private var targetSeen=false,targetAlreadyConnected=false
    private var targetServiceAdvertisementSeen=false,targetNamePrefixMatches=false
    private let services=KeeperEngine.services.map{CBUUID(string:$0)}
    private var now:Double {ProcessInfo.processInfo.systemUptime}

    init(request:ReadOnlyBluetoothProbeRequest){
        self.request=request
        targetID=Bundle.main.url(forResource:"DeviceProfile",withExtension:"json").flatMap{try? KeeperDeviceConfiguration.loadPrivateFile($0).targetID}
        super.init()
    }
    func start() {
        guard !began,!ended else{return}
        guard targetID != nil else{finish("device_configuration_missing");return}
        began=true;startedAt=now
        NSApp.setActivationPolicy(.accessory)
        hideOwnWindows()
        if CBManager.authorization == .notDetermined {NSApp.activate(ignoringOtherApps:true)}
        ownWindowObserver=NotificationCenter.default.addObserver(forName:NSWindow.didBecomeKeyNotification,object:nil,queue:.main){[weak self] _ in
            MainActor.assumeIsolated {
                guard let s=self,!s.ended else{return}
                s.hideOwnWindows()
            }
        }
        let timer=DispatchSource.makeTimerSource(queue:.main)
        timer.schedule(deadline:.now()+Double(request.seconds),leeway:.milliseconds(10))
        timer.setEventHandler{[weak self] in self?.finish("deadline")}
        self.timer=timer;timer.resume()
        switch CBManager.authorization {
        case .denied:finish("authorization_denied");return
        case .restricted:finish("authorization_restricted");return
        default:break
        }
        central=CBCentralManager(delegate:self,queue:.main,options:[CBCentralManagerOptionShowPowerAlertKey:false])
    }
    private func hideOwnWindows() {
        for window in NSApp.windows where window.isVisible {window.orderOut(nil)}
    }
    private func expired()->Bool {
        if now-startedAt>=Double(request.seconds) {finish("deadline");return true}
        return false
    }
    func centralManagerDidUpdateState(_ central:CBCentralManager) {
        guard began,!ended,central===self.central else{return}
        stateCallbackReceived=true
        guard !expired() else{return}
        switch CBManager.authorization {
        case .denied:finish("authorization_denied");return
        case .restricted:finish("authorization_restricted");return
        default:break
        }
        switch central.state {
        case .poweredOn:
            if !retrieved {
                retrieved=true
                targetAlreadyConnected=central.retrieveConnectedPeripherals(withServices:services).contains{$0.identifier.uuidString==targetID}
            }
            if !central.isScanning {
                scanningStarted=true
                central.scanForPeripherals(withServices:nil,options:[CBCentralManagerScanOptionAllowDuplicatesKey:false])
            }
        case .poweredOff:finish("powered_off")
        case .unauthorized:finish("authorization_denied")
        case .unsupported:finish("unsupported")
        case .unknown,.resetting:break
        @unknown default:finish("unsupported_state")
        }
    }
    func centralManager(_ central:CBCentralManager,didDiscover peripheral:CBPeripheral,advertisementData:[String:Any],rssi RSSI:NSNumber) {
        guard began,!ended,central===self.central else{return}
        guard !expired() else{return}
        let name=(advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        if name.hasPrefix("小豹AI翻译棒录音版") {targetNamePrefixMatches=true}
        guard peripheral.identifier.uuidString==targetID else{return}
        // Keep the pinned-identity result separate from a matching name prefix.
        targetSeen=true
        let advertised=(advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [])
            + (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
        if advertised.contains(where:{services.contains($0)}) {targetServiceAdvertisementSeen=true}
    }
    private func finish(_ reason:String) {
        guard !ended else{return}
        ended=true;timer?.cancel();timer=nil
        if let observer=ownWindowObserver {NotificationCenter.default.removeObserver(observer);ownWindowObserver=nil}
        if central?.isScanning==true {central?.stopScan()}
        let report:[String:Any]=[
            "type":"read_only_bluetooth_diagnostic","microphone_commands":false,
            "state_callback_received":stateCallbackReceived,"scanning_started":scanningStarted,"application_active_at_finish":NSApp.isActive,
            "authorization":CBManager.authorization.rawValue,
            "central_state":central?.state.rawValue ?? CBManagerState.unknown.rawValue,
            "target_seen":targetSeen,"target_already_connected":targetAlreadyConnected,
            "target_service_advertisement_seen":targetServiceAdvertisementSeen,
            "target_name_prefix_matches":targetNamePrefixMatches,
            "reason":reason,"elapsed_seconds":max(0,now-startedAt)]
        do {
            let data=try JSONSerialization.data(withJSONObject:report,options:[.sortedKeys])
            print(String(data:data,encoding:.utf8)!)
        }catch{print("{\"type\":\"read_only_bluetooth_diagnostic\",\"microphone_commands\":false,\"reason\":\"serialization_failed\"}")}
        fflush(stdout)
        NSApp.terminate(nil)
    }
}
