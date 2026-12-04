import Foundation
import KeeperCore

extension KeeperModel {
    /// Only explicit normal connection starts this timer; no Bluetooth at app launch.
    func ensureDeviceStatusRefresh() {
        guard engine.isConnected,deviceStatusTimer==nil,
              !CommandLine.arguments.contains("--hardware-test"),
              !CommandLine.arguments.contains("--authorized-audio-test") else{return}
        let token=deviceStatusToken
        let timer=DispatchSource.makeTimerSource(queue:.main)
        timer.schedule(deadline:.now(),repeating:1,leeway:.milliseconds(100))
        timer.setEventHandler{[weak self] in
            guard let s=self,s.deviceStatusToken==token else{return}
            s.refreshDeviceStatusIfIdle()
        }
        deviceStatusTimer=timer;timer.resume()
    }
    func stopDeviceStatusRefresh() {
        deviceStatusTimer?.cancel();deviceStatusTimer=nil
        deviceStatusToken=UUID();deviceStatusRefresh.reset();deviceStatusInFlight=false
    }
    func refreshDeviceStatusIfIdle() {
        let allowed=canControl && !sleeping && !stopInProgress && !deviceStatusInFlight
            && continuousSession==nil && activeJob==nil && jobs.isEmpty && writeOwner==nil
            && hardwareReadyAction==nil && testCompletion==nil
        guard let action=deviceStatusRefresh.next(now:ProcessInfo.processInfo.systemUptime,
            canPoll:allowed,batteryAvailable:batteryCharacteristic != nil) else{return}
        deviceStatusInFlight=true
        let token=deviceStatusToken
        let done:()->Void={ [weak self] in
            guard let s=self,s.deviceStatusToken==token else{return}
            s.deviceStatusInFlight=false
        }
        switch action {
        case .battery:
            enqueue(nil){_ in done()}
        case .initialStatus:
            enqueueAutomaticStatus([.readFirmware,.readResource,.readSN,.readName,.readVolume,.readSleep,.readLamp,.readCharging],token:token,completion:done)
        case .dynamicStatus:
            // Periodic battery panel leases can defer the engine heartbeat timer.
            // Count the serialized readLamp below as the conservative read-only
            // renewal; SN remains an information read, not evidence of keepalive.
            enqueueAutomaticStatus([.readSN,.readCharging,.readName,.readVolume,.readSleep,.readLamp],token:token,completion:done)
        }
    }
    private func enqueueAutomaticStatus(_ commands:[PanelCommand],token:UUID,completion:@escaping()->Void) {
        let reads=commands.filter{!$0.isMutation && quarantine.allows($0)}
        guard !reads.isEmpty else{completion();return}
        var remaining=reads.count,successes=0
        let kind=commands.contains(.readFirmware) ? "initial" : "dynamic"
        for command in reads {
            enqueue(command){[weak self] result in
                guard let s=self,s.deviceStatusToken==token else{return}
                if case .success=result {successes+=1}
                if command == .readLamp,case .success=result {
                    s.heartbeatCount+=1
                    s.lastHeartbeatText=DateFormatter.localizedString(from:Date(),dateStyle:.none,timeStyle:.medium)
                }
                remaining-=1
                if remaining==0 {
                    if CommandLine.arguments.contains("--connect-readonly") {
                        print("AUTO_STATUS_BATCH kind=\(kind) success=\(successes) total=\(reads.count)");fflush(stdout)
                    }
                    completion()
                }
            }
        }
    }
    func didRefreshBattery(_ percent:Int) {
        batteryText="\(percent)%"
        batteryUpdatedText="更新于 "+DateFormatter.localizedString(from:Date(),dateStyle:.none,timeStyle:.medium)
        if CommandLine.arguments.contains("--connect-readonly") {
            print("AUTO_STATUS_BATTERY value=\(percent) time=\(Date().timeIntervalSince1970)");fflush(stdout)
        }
    }
}
