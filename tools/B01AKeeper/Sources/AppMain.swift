import AppKit
import Darwin
import SwiftUI
import KeeperCore

/// Owns the one shared model without starting Bluetooth at launch.
@MainActor
final class KeeperAppDelegate: NSObject, NSApplicationDelegate {
    let model = KeeperModel()
    let workspace = SessionWorkspaceModel()
    var probe: HardwareProbeRunner?
    var audioProbe:AudioProbeRunner?
    var readOnlyProbe:ReadOnlyBluetoothProbe?
    var terminationPending=false
    private var menuBar: RecorderMenuBarController?
    var showKeeperWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        workspace.recordingStateProvider={ [weak model] in
            guard let model else{return false}
            return model.continuousSession != nil || model.continuousActive || model.continuousSaving || model.isRecording
        }
        let internalModes=["--smoke-test","--authorized-audio-test","--hardware-test","--readonly-bluetooth-probe"]
        if !internalModes.contains(where:CommandLine.arguments.contains) {
            model.recordingDidArchive={ [weak workspace] directory,root in
                MainActor.assumeIsolated{workspace?.recordingFinished(directory:directory,root:root)}
            }
        }

        do {
            if let request=try ReadOnlyBluetoothProbeRequest.parse(Array(CommandLine.arguments.dropFirst())) {
                readOnlyProbe=ReadOnlyBluetoothProbe(request:request);readOnlyProbe?.start();return
            }
        }catch{print("READ_ONLY_BLUETOOTH_PROBE_INVALID_REQUEST");fflush(stdout);exit(2)}
        if CommandLine.arguments.contains("--connect-readonly") {
            guard Array(CommandLine.arguments.dropFirst())==["--connect-readonly"] else{
                print("READ_ONLY_CONNECT_INVALID_REQUEST");fflush(stdout);exit(2)
            }
            model.start();return
        }
        do {
            if let request=try AudioProbeRequest.parse(Array(CommandLine.arguments.dropFirst())) {
                audioProbe=AudioProbeRunner(model:model,request:request);audioProbe?.start();return
            }
        }catch{print("AUDIO_PROBE_INVALID_REQUEST");fflush(stdout);exit(2)}
        if CommandLine.arguments.contains("--hardware-test") {
            probe=HardwareProbeRunner(model:model);probe?.start();return
        }
        guard CommandLine.arguments.contains("--smoke-test") else {
            menuBar = RecorderMenuBarController(model: model, workspace: workspace) { [weak self] in
                self?.showKeeperWindow?()
            }
            return
        }
        // Own-process, offline UI only: never start Bluetooth or an audio session.
        ProductUISmoke.run(model:model,workspace:workspace)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        if let probe=audioProbe,probe.deferTerminationIfNeeded() {return .terminateLater}
        if model.continuousSession != nil || model.continuousActive || model.continuousSaving {
            if !terminationPending {
                terminationPending=true
                model.continuousOnFinished={ [weak self,weak sender] in
                    guard let s=self,s.terminationPending else{return}
                    guard let sender else{return}
                    Task { @MainActor in await s.finishContinuousTermination(sender) }
                }
                model.stop()
                scheduleContinuousTerminationReminder(sender)
            }
            return .terminateLater
        }
        if model.isRecording || model.stopInProgress {
            if !terminationPending {
                terminationPending=true;model.stop()
                DispatchQueue.main.asyncAfter(deadline:.now()+1.8){[self] in
                    model.forceStop();sender.reply(toApplicationShouldTerminate:true)
                }
            }
            return .terminateLater
        }
        if workspace.isBusy {
            let alert=NSAlert();alert.messageText="录音整理或AI处理尚未完成"
            alert.informativeText="退出会保留已保存的分段和任务进度，但本次合并可能未完成。已提交的云端任务可能继续，不代表取消云端处理。"
            alert.addButton(withTitle:"继续等待");alert.addButton(withTitle:"退出并保留已保存内容")
            if alert.runModal() == .alertFirstButtonReturn{return .terminateCancel}
            workspace.cancelWaiting()
        }
        return .terminateNow
    }
    private func finishContinuousTermination(_ sender:NSApplication)async {
        let merged=await workspace.waitForLocalMerge()
        guard terminationPending else{return}
        terminationPending=false;model.continuousOnFinished=nil
        if !merged {
            let alert=NSAlert();alert.messageText="完整音频尚未合并"
            alert.informativeText="录音分段已保留。你可以留在应用中重试，或只保留已保存内容后退出。"
            alert.addButton(withTitle:"留在应用");alert.addButton(withTitle:"保留分段并退出")
            sender.reply(toApplicationShouldTerminate:alert.runModal() == .alertSecondButtonReturn)
        }else{sender.reply(toApplicationShouldTerminate:true)}
    }
    private func scheduleContinuousTerminationReminder(_ sender:NSApplication) {
        DispatchQueue.main.asyncAfter(deadline:.now()+15){[weak self,weak sender] in
            guard let s=self,let sender=sender,s.terminationPending else{return}
            if s.model.continuousSession==nil && !s.model.continuousActive && !s.model.continuousSaving {
                Task { @MainActor in await s.finishContinuousTermination(sender) };return
            }
            let alert=NSAlert();alert.messageText="录音还在收尾或保存"
            alert.informativeText="建议继续等待，避免截断当前片段。强制退出只保留已经落盘的数据，不保证当前段完整；设备停录若未确认，请检查设备指示。"
            alert.addButton(withTitle:"继续等待");alert.addButton(withTitle:"保留已落盘数据并退出")
            if alert.runModal() == .alertSecondButtonReturn {
                s.model.continuousOnFinished=nil;s.terminationPending=false
                s.model.forceStop();sender.reply(toApplicationShouldTerminate:true)
            }else{s.scheduleContinuousTerminationReminder(sender)}
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        model.forceStop()
    }
}

@main
@MainActor
struct KeeperEntryPoint {
    static func main() {
        if CommandLine.arguments.contains("--offline-configuration-check") {
            guard Array(CommandLine.arguments.dropFirst())==["--offline-configuration-check"] else{exit(2)}
            exit(OfflineConfigurationCheck.run())
        }
        do {
            if let request=try CloudConfigurationImportRequest.parse(Array(CommandLine.arguments.dropFirst())) {
                exit(CloudConfigurationImport.run(request))
            }
        }catch{print("AI_CONFIGURATION_IMPORT_REJECTED invalidInvocation=true");exit(2)}
        if CommandLine.arguments.contains("--readonly-bluetooth-probe") {
            // Bypass SwiftUI scene creation entirely for the passive diagnostic.
            let application=NSApplication.shared
            let delegate=KeeperAppDelegate()
            application.delegate=delegate
            application.setActivationPolicy(.accessory)
            withExtendedLifetime(delegate) {application.run()}
        }else{B01AKeeperApp.main()}
    }
}

@MainActor
struct B01AKeeperApp: App {
    @NSApplicationDelegateAdaptor(KeeperAppDelegate.self) private var appDelegate

    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("小豹录音", id: "keeper") {
            KeeperView(model: appDelegate.model,workspace:appDelegate.workspace)
                .onAppear {
                    let open = openWindow
                    appDelegate.showKeeperWindow = { open(id: "keeper") }
                }
        }
        .defaultSize(width: 980, height: 780)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .help) {
                Button("导出支持信息…") { appDelegate.model.exportDiagnostics() }
            }
        }
    }
}
