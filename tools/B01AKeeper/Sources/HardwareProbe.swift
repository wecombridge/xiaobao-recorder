import AppKit
import Foundation
import KeeperCore

/// Explicit CLI integration test mode only. Never records audio or touches OTA.
@MainActor
final class HardwareProbeRunner {
    let model:KeeperModel
    let settings:Bool
    let advanced:Bool
    var commands:[PanelCommand?]
    var index=0
    var settingsAttempted=false
    var postProbesQueued=false
    var finished=false
    let reportURL:URL?

    init(model:KeeperModel) {
        self.model=model
        let args=CommandLine.arguments
        settings=args.contains("--settings-test");advanced=args.contains("--advanced-test")
        if let i=args.firstIndex(of:"--report"),i+1<args.count,args[i+1].hasPrefix("/") {
            reportURL=URL(fileURLWithPath:args[i+1]).standardizedFileURL
        }else{reportURL=nil}
        commands=[.readFirmware,.readResource,.readSN,nil,.readName,.readVolume,.readSleep,.readLamp,.readCharging]

    }
    func start() {
        guard reportURL != nil else{print("HARDWARE_PROBE_FAILED missingAbsoluteReportPath");fflush(stdout);exit(2)}
        NSApp.activate()
        print("HARDWARE_PROBE_STARTED noRecording=true");fflush(stdout)
        model.panelMessage="明确授权的实机检查：不录音、不升级；设置测试将尝试恢复原值。"
        model.hardwareReadyAction={ [weak self] in self?.advance() }
        model.start()
        DispatchQueue.main.asyncAfter(deadline:.now()+180){[weak self] in self?.finish(reason:"deadline")}
    }
    func advance() {
        guard !finished else{return}
        guard model.engine.phase == .ready,model.activeJob==nil,model.jobs.isEmpty else {
            model.hardwareReadyAction={ [weak self] in self?.advance() };return
        }
        if index<commands.count {
            let command=commands[index];index+=1
            if case let .setPacketSize(size)=command,size>model.packetLimit {
                model.mark("packet","部分受限","跳过超过当前链路上限的档位")
                advance();return
            }
            print("HARDWARE_PROBE_STEP \(index) \(command?.label ?? "读取电量")");fflush(stdout)
            model.enqueue(command){[weak self] result in
                if case .failure(let error)=result {print("HARDWARE_PROBE_STEP_FAILED \(error.rawValue)");fflush(stdout)}
                DispatchQueue.main.async{[weak self] in self?.advance()}
            }
            return
        }
        if settings,!settingsAttempted {
            settingsAttempted=true
            if model.hasPendingRestore {
                model.mark("restore","未完成","存在上次未恢复设置，本次不覆盖原始恢复记录")
                finish(reason:"pending_restore");return
            }
            model.runSelfTest{[weak self] in
                DispatchQueue.main.async{[weak self] in self?.queuePostProbes()}
            }
        }else{queuePostProbes()}
    }
    func queuePostProbes() {
        guard !finished else{return}
        if model.hasPendingRestore {finish(reason:"pending_restore");return}
        if !postProbesQueued {
            postProbesQueued=true
            if advanced {commands += [.languageMD5,.deviceInfoPage(0)]}
            if settings {commands += [20,40,80,20].map{PanelCommand.setPacketSize($0)}}
            advance()
        }else{finish(reason:"completed")}
    }
    func finish(reason:String) {
        guard !finished else{return};finished=true
        model.hardwareReadyAction=nil
        guard let url=reportURL,let data=model.diagnosticData(),var object=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] else{
            model.stop();print("HARDWARE_PROBE_FAILED reportUnavailable");fflush(stdout);NSApp.terminate(nil);return
        }
        object["probe_finished_reason"]=reason;object["commands_attempted"]=index
        object["connection_phase"]=model.engine.phase.rawValue
        object["connection_status"]=model.statusText
        object["connection_detail"]=model.detailText
        object["bluetooth_state"]=model.central?.state.rawValue ?? -1
        object["target_selected"]=model.target != nil
        object["settings_test_requested"]=settings;object["advanced_test_requested"]=advanced
        object["recording_test"]=false
        do {
            let out=try JSONSerialization.data(withJSONObject:object,options:[.prettyPrinted,.sortedKeys])
            try out.write(to:url,options:.withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
            print("HARDWARE_PROBE_FINISHED reason=\(reason) attempted=\(index) noRecording=true")
        }catch{print("HARDWARE_PROBE_FAILED reportWrite")}
        fflush(stdout)
        if CommandLine.arguments.contains("--keep-open") {
            print("HARDWARE_PROBE_KEEPING_PANEL_OPEN noAutomaticRecording=true");fflush(stdout)
            return
        }
        model.stop()
        DispatchQueue.main.asyncAfter(deadline:.now()+0.8){NSApp.terminate(nil)}
    }
}
