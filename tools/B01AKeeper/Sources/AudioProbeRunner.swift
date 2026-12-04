import AppKit
import Foundation
import Darwin
import KeeperCore

/// Constructed/retained by AppDelegate only after exact, complete CLI consent.
/// No default initializer, launch hook, settings self-test, or automatic retry.
@MainActor final class AudioProbeRunner {
    private let model:KeeperModel
    private let request:AudioProbeRequest
    private var timer:DispatchSourceTimer?
    private var output:AudioProbeOutput?
    private var began=false,recordAttempted=false,finished=false,writing=false,timedOut=false
    private var deadlineFired=false,stopIssued=false,waitingNotice=false
    private var terminationRequested=false
    /// Keep the one recording completion hook until both archive and report are closed.
    func deferTerminationIfNeeded()->Bool {
        guard !finished else{return false}
        if !terminationRequested {
            terminationRequested=true;reportReason="cancelled_by_user"
            model.hardwareReadyAction=nil
            if !writing {stopAndFinish()}
        }
        return true
    }
    private func finishApplication() {
        if terminationRequested {NSApp.reply(toApplicationShouldTerminate:true)}
        else{NSApp.terminate(nil)}
    }
    private var launchedAt:Double=0,startSubmittedAt:Double?,stopRequestedAt:Double?
    private var firstBattery:String?,lastBattery:String?
    private var sessionIdentity:ObjectIdentifier?
    private var reportReason="not_started"
    private var now:Double {ProcessInfo.processInfo.systemUptime}

    init(model:KeeperModel,request:AudioProbeRequest){self.model=model;self.request=request}
    func start() {
        guard !began else{return};began=true;launchedAt=now
        guard let bundle=Bundle.main.bundleIdentifier,
              !NSRunningApplication.runningApplications(withBundleIdentifier:bundle).contains(where:{$0.processIdentifier != ProcessInfo.processInfo.processIdentifier}),
              !model.isRunning,!model.isRecording,model.continuousSession==nil else{
            reject("other_instance_or_busy");return
        }
        print("AUDIO_PROBE_PREFLIGHT authorizedWindow=true sourceIdentityConfirmed=false");fflush(stdout)
        let request=self.request
        DispatchQueue.global(qos:.utility).async{[weak self] in
            do {
                let output=try AudioProbeOutput.prepare(request)
                DispatchQueue.main.async{[weak self] in
                    guard let s=self,!s.finished else{return}
                    s.output=output;s.connectOnce()
                }
            }catch{DispatchQueue.main.async{[weak self] in self?.reject("unsafe_output")}}
        }
        let timer=DispatchSource.makeTimerSource(queue:.main)
        timer.schedule(deadline:.now()+0.25,repeating:0.25,leeway:.milliseconds(25))
        timer.setEventHandler{[weak self] in self?.tick()};self.timer=timer;timer.resume()
    }
    private func connectOnce() {
        guard !finished,!timedOut,!terminationRequested else{finishWhenSafe();return}
        reportReason="connecting"
        model.hardwareReadyAction={ [weak self] in
            guard let s=self else{return}
            s.model.hardwareReadyAction=nil // One ready only; never inherited by reconnect.
            guard !s.finished,!s.timedOut,!s.terminationRequested,!s.recordAttempted else{return}
            guard s.model.engine.phase == .ready,s.model.activeJob==nil,s.model.jobs.isEmpty else{
                s.reportReason="ready_not_idle";s.stopAndFinish();return
            }
            s.recordAttempted=true;s.reportReason="recording_requested"
            s.observeBattery()
            s.model.continuousFolder=URL(fileURLWithPath:s.request.folderPath,isDirectory:true)
            s.model.continuousFolderText=s.request.folderPath
            s.model.continuousSegmentSeconds=s.request.segmentSeconds
            s.model.continuousEvidence=[:]
            s.model.continuousOnFinished={ [weak s] in s?.recordingFinished() }
            s.model.startContinuousRecording(validationOnly:false,dailyFolders:false)
            if let session=s.model.continuousSession {s.sessionIdentity=ObjectIdentifier(session)}
            else{s.reportReason="recording_not_started";s.stopAndFinish()}
        }
        print("AUDIO_PROBE_CONNECTING noSettingsMutation=true");fflush(stdout)
        model.start()
    }
    private func observeBattery() {
        let text=model.batteryText
        guard text.hasSuffix("%"),let value=Int(text.dropLast()),(0...100).contains(value) else{return}
        if firstBattery==nil || firstBattery=="未知" {firstBattery=text}
        lastBattery=text
    }
    private func tick() {
        guard !finished,!writing else{return}
        observeBattery()
        if let session=model.continuousSession {
            guard sessionIdentity==ObjectIdentifier(session) else{
                reportReason="unexpected_session";stopAndFinish();return
            }
            if startSubmittedAt==nil {startSubmittedAt=session.scope.startSubmittedAt}
            if let start=startSubmittedAt,!stopIssued,!terminationRequested,now-start>=Double(request.seconds) {
                deadlineFired=true;stopIssued=true;stopRequestedAt=now
                reportReason="duration_stop_requested"
                print("AUDIO_PROBE_STOP_REQUESTED requestedWindowElapsed=true");fflush(stdout)
                model.requestContinuousStop()
            }
        }
        if !timedOut,now-launchedAt>=Double(request.seconds+90) {
            timedOut=true;reportReason="overall_deadline";model.hardwareReadyAction=nil
            print("AUDIO_PROBE_DEADLINE safeFinalizationRequired=true");fflush(stdout)
            stopAndFinish()
        }
        if timedOut,now-launchedAt>=Double(request.seconds+120),!waitingNotice {
            waitingNotice=true
            print("AUDIO_PROBE_WAITING_FOR_SAFE_ARCHIVE noForcedExit=true");fflush(stdout)
        }
        if timedOut {finishWhenSafe()}
    }
    private func recordingFinished() {
        guard !finished else{return}
        model.hardwareReadyAction=nil;observeBattery()
        if !timedOut,!terminationRequested {reportReason=deadlineFired ? "recording_finalized" : "device_or_pipeline_ended_early"}
        model.stop();finishWhenSafe()
    }
    private func stopAndFinish() {
        model.hardwareReadyAction=nil
        if stopRequestedAt==nil {stopRequestedAt=now}
        model.stop();finishWhenSafe()
    }
    private func finishWhenSafe() {
        guard !finished,!writing,output != nil,model.continuousSession==nil,
              !model.continuousActive,!model.continuousSaving else{return}
        writing=true;model.hardwareReadyAction=nil;model.continuousOnFinished=nil
        let allowed:Set<String>=["validation_only","session_failed","same_connection","record_mode_enter_requested","device_start_submitted","archive_complete","transport_complete","microphone_stop_confirmed","record_mode_exit_confirmed","live_evidence","pre_end_windows","pre_end_net_bytes","received_net_bytes","expected_net_bytes","first_packet_seconds","first_length_seconds","stop_submitted_seconds","audio_missing_frames","pcm_saved_bytes","closed_segments","device_ended_without_stop","recovered_conflicts"]
        let evidence=model.continuousEvidence.filter{allowed.contains($0.key)}
        let pcm=(evidence["pcm_saved_bytes"] as? NSNumber)?.int64Value ?? 0
        let received=(evidence["received_net_bytes"] as? NSNumber)?.int64Value ?? 0
        let expected=(evidence["expected_net_bytes"] as? NSNumber)?.int64Value ?? -1
        let seconds=Double(pcm)/32000
        let facts=["archive_complete","transport_complete","microphone_stop_confirmed","record_mode_exit_confirmed"].allSatisfy{evidence[$0] as? Bool == true}
        let actualLengthValid=pcm>0 && pcm%2==0 && received>0 && received==expected && received<=Int64.max/16 && pcm==received*16
        let durationValid=deadlineFired && startSubmittedAt != nil && seconds>=Double(request.seconds)-2 && seconds<=Double(request.seconds)+5
        let liveObserved=evidence["live_evidence"] as? String == "sustainedBeforeEnd"
        let checks=facts && actualLengthValid && durationValid && !timedOut && !terminationRequested && liveObserved
            && evidence["same_connection"] as? Bool == true && evidence["device_start_submitted"] as? Bool == true
            && evidence["device_ended_without_stop"] as? Bool != true
            && evidence["session_failed"] as? Bool != true
        var report:[String:Any]=["schema":1,"probe":"explicit_authorized_native_audio","reason":reportReason,
            "requested_seconds":request.seconds,"requested_segment_seconds":request.segmentSeconds,
            "source_identity_confirmed":false,"authorized_request_is_not_evidence":true,
            "record_attempted":recordAttempted,"duration_stop_deadline_fired":deadlineFired,"overall_deadline_fired":timedOut,
            "actual_evidence":evidence,"actual_pcm_seconds":seconds,"actual_length_checks_passed":actualLengthValid,
            "duration_criteria_met":durationValid,"sustained_pre_stop_transport_observed":liveObserved,
            "hardware_capture_checks_passed":checks,
            "speech_or_microphone_source_verified":false,"battery_first_observed":firstBattery ?? "unknown",
            "battery_last_observed":lastBattery ?? "unknown","elapsed_wall_seconds":now-launchedAt]
        report["actual_start_submitted_seconds_after_launch"]=startSubmittedAt.map{$0-launchedAt} ?? NSNull() as Any
        report["agent_stop_requested_seconds_after_start"]=startSubmittedAt.flatMap{start in stopRequestedAt.map{$0-start}} ?? NSNull() as Any
        report["recording_directory_name"]=model.continuousLastDirectory?.lastPathComponent ?? NSNull() as Any
        report["control_timeline"]=model.controlDiagnostics.map{$0.exportObject}
        report["first_recording_failure"]=model.recordingFailure.first.map{$0.exportObject as Any} ?? NSNull()
        report["packet_boundary_window"]=model.recordingPacketDiagnostics.exportObjects
        report["packet_boundary_mapping_is_inferred"]=true
        report["packet_boundary_contains_audio_or_hashes"]=false
        let output=self.output!
        do {
            let data=try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys])
            DispatchQueue.global(qos:.utility).async{[weak self] in
                let success=(try? output.commit(data)) != nil
                let fallback=success ? nil:AudioProbeReportFallback.line(for:data)
                DispatchQueue.main.async{[weak self] in
                    guard let s=self else{return}
                    s.finished=true;s.timer?.cancel();s.timer=nil
                    print(success ? "AUDIO_PROBE_REPORT_COMPLETE sourceIdentityConfirmed=false" : "AUDIO_PROBE_FAILED report_write")
                    if let fallback=fallback{print(fallback)}
                    fflush(stdout)
                    s.finishApplication()
                }
            }
        }catch{reject("report_serialization")}
    }
    private func reject(_ code:String) {
        guard !finished else{return};finished=true;timer?.cancel();timer=nil
        model.hardwareReadyAction=nil
        print("AUDIO_PROBE_FAILED \(code)");fflush(stdout)
        // Preflight rejection has not connected or recorded. Later callers are already sealed.
        finishApplication()
    }
    deinit {timer?.cancel()}
}

