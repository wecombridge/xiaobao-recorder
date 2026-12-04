import Foundation
import KeeperCore

extension KeeperModel {
    var defaultRecordingRoot:URL {
        let documents=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents",isDirectory:true)
        return RecordingFolders.defaultRoot(documents:documents)
    }
    var userRecordingPresentation:RecordingPresentation {
        if let session=continuousSession {
            let phase:RecordingPresentation.Phase
            if session.cancelled {phase=session.scope.startSubmittedAt==nil ? .failedToStart : .interrupted}
            else if session.stopRequested {phase = .saving}
            else if session.scope.startSubmittedAt==nil || !session.startAccepted {phase = .preparing}
            else if recordingBytes==0 {phase = .waitingForAudio}
            else {phase = .recording}
            return RecordingPresentation(phase:phase,
                remoteStopUnconfirmed:session.cancelled && session.enterEnqueued && !session.stopConfirmed,
                sessionFailed:session.failureMessage != nil || session.pipelineFailure,
                missingAudioFrames:continuousMissingFrames)
        }
        guard !continuousEvidence.isEmpty else{
            return RecordingPresentation(phase:isRecording ? .preparing : .idle)
        }
        let entered=continuousEvidence["record_mode_enter_requested"] as? Bool == true
        let started=continuousEvidence["device_start_submitted"] as? Bool == true
        let stopped=continuousEvidence["microphone_stop_confirmed"] as? Bool == true
        let complete=continuousEvidence["archive_complete"] as? Bool == true
        return RecordingPresentation(phase:complete ? .saved : (started ? .incomplete : .failedToStart),
            remoteStopUnconfirmed:entered && !stopped,
            modeExitUnconfirmed:entered && stopped && continuousEvidence["record_mode_exit_confirmed"] as? Bool != true,
            deviceEnded:continuousEvidence["device_ended_without_stop"] as? Bool == true,
            sessionFailed:continuousEvidence["session_failed"] as? Bool == true,
            missingAudioFrames:(continuousEvidence["audio_missing_frames"] as? Int64) ?? 0)
    }
    func canStartUserRecording(workspaceBusy: Bool) -> Bool {
        canControl && !hasPendingRestore && !workspaceBusy
    }

    var recordingConsentMessage: String {
        "请先取得现场人员同意。录音默认在本机保存，结束后合并；云转写需另行确认。可随时停止。期间保持Mac自动唤醒；手动睡眠或断线会结束，不自动恢复。"
            + (canExportRecording ? "\n\n未另存的短录音将被清除，请先另存。" : "")
    }

    var continuousUserStatus:String {userRecordingPresentation.status}
    var continuousUserWarning:String {
        if !continuousLaunchError.isEmpty {return continuousLaunchError}
        let warning=userRecordingPresentation.warning
        if !warning.isEmpty {return warning}
        if let session=continuousSession,session.failureMessage != nil {
            return "录音遇到问题，正在安全停止。已收到的内容会尽量保留，可在帮助菜单导出支持信息。"
        }
        if continuousSession?.sleepProtectionFailed==true {
            return "无法阻止自动睡眠，请保持Mac唤醒；睡眠会中断录音。"
        }
        return ""
    }
}
