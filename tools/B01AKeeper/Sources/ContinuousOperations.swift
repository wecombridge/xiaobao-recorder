import Foundation
import AppKit
import CoreBluetooth
import KeeperCore
import IOKit.pwr_mgt

extension KeeperModel {
    private var continuousNow:Double {ProcessInfo.processInfo.systemUptime}
    private func ownsContinuous(_ session:ContinuousSession)->Bool {
        continuousSession === session && !session.finalized && (audioToken==session.token || session.cancelled)
    }

    /// Folder selection never subscribes, connects, or starts a microphone.
    func chooseContinuousFolder() {
        guard continuousSession==nil,!continuousActive,!continuousSaving else{return}
        let panel=NSOpenPanel();panel.title="选择持续录音本地保存文件夹"
        panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.canCreateDirectories=true
        panel.allowsMultipleSelection=false
        guard panel.runModal() == .OK,let url=panel.url,url.isFileURL else{return}
        let token=UUID();ContinuousSession.folderSelectionToken=token
        DispatchQueue.global(qos:.utility).async{[weak self] in
            let values=try? url.resourceValues(forKeys:[.isDirectoryKey,.volumeIsLocalKey])
            let local=values?.isDirectory==true && values?.volumeIsLocal==true
            DispatchQueue.main.async{[weak self] in
                guard let s=self,ContinuousSession.folderSelectionToken==token,s.continuousSession==nil else{return}
                guard local else{s.continuousLaunchError="请选择本机磁盘的文件夹。";s.panelMessage="仅支持本机本地磁盘文件夹；未改变保存位置，也没有开录。";return}
                s.continuousFolder=url;s.continuousLastDirectory=nil
                s.continuousFolderText=RecordingFolders.dayURL(root:url,date:Date(),calendar:.current).path
                s.continuousLaunchError=""
            }
        }
    }

    /// Normal action, invoked only after the recording consent dialog.
    /// Diagnostics are never a prerequisite; transport/length checks still run internally.
    func startUserRecording() {
        continuousSegmentSeconds=600
        startContinuousRecording(validationOnly:false,fixedSession:true)
    }
    /// View calls this ONLY after explicit consent, including local file creation.
    func startContinuousRecording(validationOnly:Bool,dailyFolders:Bool=true,fixedSession:Bool=false) {
        if let block=RecordingStartPolicy.blockReason(connected:isConnected,idle:canControl,
            pendingRestore:hasPendingRestore,audioAvailable:audioNotifier?.properties.contains(.notify)==true) {
            switch block {
            case .disconnected:continuousLaunchError="请先连接翻译棒。"
            case .busy:continuousLaunchError="请等待当前任务完成。"
            case .pendingRestore:continuousLaunchError="请先在设置提示中恢复原设置。"
            case .audioUnavailable:continuousLaunchError="设备音频通道不可用，请重新连接。"
            case .folderRequired:continuousLaunchError="保存位置不可用，请检查文稿权限或更改位置。"
            }
            panelMessage=continuousLaunchError;return
        }
        guard let peripheral=target,audioNotifier != nil else{return}
        let folder=continuousFolder ?? defaultRecordingRoot
        continuousFolder=folder
        continuousFolderText=dailyFolders ? RecordingFolders.dayURL(root:folder,date:Date(),calendar:.current).path : folder.path
        continuousLaunchError=""
        guard [60,300,600].contains(continuousSegmentSeconds) else{
            panelMessage="请选择1、5或10分钟分段。";return
        }
        let session=ContinuousSession(validationOnly:validationOnly,lifecycle:lifecycle,
                                      peripheralIdentity:ObjectIdentifier(peripheral),now:continuousNow)
        session.dailyFolders=dailyFolders;session.fixedSession=fixedSession
        continuousSession=session
        recordingFailure.beginNewSession()
        recordingPacketDiagnostics.reset();recordingACKSubmissionID=0
        continuousActive=true;continuousSaving=true;continuousElapsedText="00:00"
        continuousSavedSeconds=0;continuousSegmentCount=0;continuousMissingFrames=0;continuousLiveText="等待可归属的实时传输证据"
        isRecording=true;canExportRecording=false;recordingBytes=0
        audioToken=session.token;audioAccepting=true;audioStopping=false;audioStopConfirmed=false
        audioSawSession=false;audioExpectedBytes=nil;audioReceiver=nil;audioACKs=[];lastPartialACK=nil
        audioRawPackets=[];audioCompressed=nil;audioStartAfterSubscription=false
        recordingState="正在准备本地分段保存；尚未请求设备开录"
        send(.panelBegin)
        guard engine.phase == .panelBusy else{
            session.pipelineInitializing=false;session.pipelineCreationFailed=true;session.exitResolved=true
            session.failureMessage="连接忙，未请求设备开录";continuousFinishIfReady(session);return
        }
        continuousStartMaintenance(session)
        let seconds=continuousSegmentSeconds
        // Every filesystem init/start and decoder launch is off main.
        DispatchQueue.global(qos:.userInitiated).async{[weak self,weak session] in
            guard let session=session else{return}
            var pipeline:ContinuousRecordingPipeline?
            do {
                if dailyFolders || fixedSession {try RecordingFolders.prepareRoot(root:folder)}
                let values=try folder.resourceValues(forKeys:[.isDirectoryKey,.volumeIsLocalKey])
                guard values.isDirectory==true,values.volumeIsLocal==true else{throw ContinuousArchive.Error.unsafePath}
                pipeline=try ContinuousRecordingPipeline(parent:folder,segmentSeconds:seconds,dailyFolders:dailyFolders,archiveCalendar:session.recordingCalendar,layout:fixedSession ? .fixedSession:nil,
                    onFailure:{[weak self,weak session] _ in
                        DispatchQueue.main.async{[weak self,weak session] in
                            guard let s=self,let session=session,s.ownsContinuous(session) else{return}
                            session.pipelineFailure=true
                            s.abortContinuous("本地写入或解码出现错误，正在优先请求设备停录；已写片段保留。",code:.codecOrWrite)
                        }
                    },onProgress:{[weak self,weak session] progress in
                        DispatchQueue.main.async{[weak self,weak session] in
                            guard let s=self,let session=session,s.ownsContinuous(session) else{return}
                            s.continuousSavedSeconds=Double(progress.pcmBytes)/32000
                            s.continuousSegmentCount=progress.closedSegments
                            s.continuousMissingFrames=progress.missingFrames
                            if session.dailyFolders && !session.fixedSession,let start=session.captureStartDate {
                                s.continuousFolderText=RecordingFolders.dayURL(root:folder,captureStartDate:start,pcmBytes:progress.pcmBytes+progress.missingFrames*640,calendar:session.recordingCalendar).path
                            }
                        }
                    },onComplete:{[weak self,weak session] completion in
                        DispatchQueue.main.async{[weak self,weak session] in
                            guard let s=self,let session=session,s.ownsContinuous(session) else{return}
                            s.continuousPipelineCompleted(completion,session:session)
                        }
                    })
                try pipeline!.start()
                let ready=pipeline!
                DispatchQueue.main.async{[weak self,weak session] in
                    guard let s=self,let session=session,s.ownsContinuous(session) else{
                        ready.finish(expectedCompressedBytes:nil,transportComplete:false);return
                    }
                    session.pipeline=ready;session.pipelineInitializing=false
                    if session.fixedSession{s.continuousFolderText=ready.directory.path}
                    if session.pipelineCompletion != nil {s.continuousFinishIfReady(session);return}
                    if session.cancelled || session.stopRequested {
                        s.continuousFinishPipeline(session,complete:false)
                        s.continuousFinishIfReady(session);return
                    }
                    guard s.isConnected,s.lifecycle==session.lifecycle,
                          let p=s.target,ObjectIdentifier(p)==session.peripheralIdentity,
                          let c=s.audioNotifier else{s.cancelContinuousLocally(message:"本地准备期间连接已变化，未开录");return}
                    s.continuousSaving=false
                    s.recordingState="本地保存已就绪，正在启用设备音频通知"
                    s.audioStartAfterSubscription=true
                    if c.isNotifying {s.audioStartAfterSubscription=false;s.continuousPrepareAfterSubscription()}
                    else{p.setNotifyValue(true,for:c)}
                }
            }catch{
                let attempted=pipeline
                let decoderUnavailable=error is SirenStreamDecoder.Failure
                DispatchQueue.main.async{[weak self,weak session] in
                    guard let s=self,let session=session,s.ownsContinuous(session) else{
                        attempted?.finish(expectedCompressedBytes:nil,transportComplete:false);return
                    }
                    session.pipeline=attempted;session.pipelineInitializing=false
                    session.pipelineCreationFailed=attempted==nil;session.exitResolved=true
                    session.failureMessage="本地保存/解码准备失败；尚未请求设备开录。"
                    s.continuousLaunchError=decoderUnavailable ? "本机解码器不可用，尚未开始录音。详情见诊断。" : "无法写入录音目录。请允许文稿访问，或点‘更改’选择可写位置；尚未开始录音。"
                    if attempted != nil{s.continuousFinishPipeline(session,complete:false)}
                    s.continuousFinishIfReady(session)
                }
            }
        }
    }

    func continuousPrepareAfterSubscription() {
        guard let session=continuousSession,ownsContinuous(session),!session.cancelled,
              !session.stopRequested,session.preparing,session.pipeline != nil else{return}
        session.preparing=false
        let size=packetLimit>=40 ? 40 : 20
        continuousPrepareStep([.readSN,.readLamp,.setPacketSize(size),.record(.enter),.record(.start)],session:session)
    }
    private func continuousPrepareStep(_ commands:[PanelCommand],session:ContinuousSession) {
        guard ownsContinuous(session),!session.cancelled,!session.stopRequested else{return}
        guard let first=commands.first else{return}
        if first == .record(.enter){session.enterEnqueued=true}
        enqueue(first){[weak self,weak session] result in
            guard let s=self,let session=session,s.ownsContinuous(session),!session.cancelled,!session.stopRequested else{return}
            guard case .success=result else{s.abortContinuous("设备未确认持续录音准备；没有静默改绑record03。");return}
            let now=s.continuousNow
            if first == .readLamp {session.lastKeepaliveAt=now}
            if first == .record(.enter),!session.scope.enterConfirmed(now:now) {
                s.abortContinuous("录音进入状态无法归属到本次请求");return
            }
            if first == .record(.start) {
                guard session.scope.startConfirmed(now:now) else{s.abortContinuous("录音开始回执无法归属到本次请求");return}
                session.startAccepted=true
                s.recordingState=session.validationOnly ? "实时传输验证中 · 从start提交起最多30秒" : "持续录音中 · 本地分段保存"
                s.continuousFlushPrefix(session)
            }
            s.continuousPrepareStep(Array(commands.dropFirst()),session:session)
        }
    }

    /// Called immediately BEFORE the actual 14 01 write, not after its business ACK.
    /// Root must not submit the packet when this returns false.
    @discardableResult func continuousStartSubmitted()->Bool {
        guard let session=continuousSession,ownsContinuous(session),!session.stopRequested,!session.cancelled,
              let pipeline=session.pipeline else{return false}
        var submitted=session.scope
        guard submitted.startSubmitted(now:continuousNow) else{return false}
        let startDate=Date()
        do {try pipeline.setCaptureStartDate(startDate)}
        catch {abortContinuous("无法确认按日保存时间，未发送设备开录指令。");return false}
        session.captureStartDate=startDate
        session.scope=submitted
        if session.dailyFolders && !session.fixedSession {
            continuousFolderText=RecordingFolders.dayURL(root:continuousFolder ?? defaultRecordingRoot,date:startDate,calendar:session.recordingCalendar).path
        }
        if session.sleepAssertion==0 {
            var assertion:IOPMAssertionID=0
            let result=IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),"小豹持续录音（用户明确开始）" as CFString,&assertion)
            if result==kIOReturnSuccess {session.sleepAssertion=assertion}
            else{session.sleepProtectionFailed=true;panelMessage="防自动睡眠断言未能启用，请保持Mac唤醒；手动睡眠仍会中断录音。"}
        }
        session.lastProgressAt=continuousNow
        return true
    }

    func receiveContinuousControl(_ packet:[UInt8]) {
        guard let session=continuousSession,ownsContinuous(session),!session.cancelled else{return}
        let now=continuousNow
        if packet==[0x24,1] {
            guard !session.stopRequested else{return}
            if session.sleepWarning.receive(now:now){traceControl("sleep_warning",opcode:0x24,urgent:true)}
            continuousServiceSleepWarning(session);return
        }
        if packet==[9,1] {
            switch session.scope.sessionStarted(now:now) {
            case .accepted:
                guard let size=packetSize,[20,40,80].contains(size) else{abortContinuous("设备音频档位尚未确认");return}
                audioReceiver=AudioReceiver(packetSize:size,maxBytes:Int(UInt32.max),streaming:true,duplicateRecovery:.nackConfirmedRetransmission)
                audioReceiver?.begin();audioSawSession=true
            case .duplicateBeforeData:break
            case .ambiguous:abortContinuous("已有数据后出现重复音频会话，归属有歧义；未重置或拼接录音。",code:.duplicateSession)
            case .ignored:break
            }
            return
        }
        if packet.first==0x0B {
            guard packet.count==5 else{abortContinuous("设备结束长度格式不可靠");return}
            // A length before OUR enter/start submission is not this recording.
            guard session.scope.startSubmittedAt != nil else{return}
            let count=(0..<4).reduce(0){$0 | (Int(packet[$1+1])<<(8*$1))}
            if session.receiverFinished {
                if session.scope.expectedBytes != count {abortContinuous("结束后收到冲突总长，不能确认会话归属。")}
                return
            }
            let firstLength=session.scope.expectedBytes==nil
            guard session.scope.lengthReceived(count,now:now) else{abortContinuous("设备结束长度冲突或超出本次接收范围");return}
            audioExpectedBytes=count
            if firstLength {session.lastProgressAt=now}
            if !session.stopRequested {
                session.deviceEndedWithoutStop=true
                session.incompleteReason=session.startAccepted && audioSawSession ? .deviceEndedWithoutStop:.startUnconfirmed
                requestContinuousStop()
            }
            continuousTryDrain(session)
        }
    }

    /// Called exclusively for FF12 by the shared CBPeripheral delegate.
    func receiveContinuousAudio(_ packet:[UInt8]) {
        guard let session=continuousSession,ownsContinuous(session),!session.cancelled,
              audioAccepting,!session.receiverFinished,audioSawSession,audioReceiver != nil else{return}
        recordingPacketDiagnostics.append(audioReceiver!.packetDiagnostic(for:packet,uptimeMillis:Int(continuousNow*1000),lastACKID:recordingACKSubmissionID))
        if session.receiverRecovery.expired(now:continuousNow),(audioReceiver?.pendingConflictCount ?? 0)>0 {
            abortContinuous("冲突重传超过5秒期限；不接纳迟到结果，保留前缀并停录。",code:.receiverRecoveryTimeout);return
        }
        let priorConflicts=audioReceiver!.pendingConflictCount
        let result=audioReceiver!.ingest(packet)
        if result.failure != nil {
            captureRecordingFailure(.receiverValidation,packetLength:packet.count,sequence:packet.first.map{Int($0)},receiverFailure:result.failure)
            abortContinuous("持续音频序号或包长校验失败；仅保留已验证前缀。");return
        }
        let now=continuousNow
        let pendingConflicts=audioReceiver!.pendingConflictCount
        guard session.receiverRecovery.observe(pending:pendingConflicts,now:now) else{
            abortContinuous("重传恢复时钟或状态不可靠；保留前缀并停录。",code:.receiverRecoveryTimeout);return
        }
        if priorConflicts==0,pendingConflicts>0 {traceControl("receiver_recovery_started",opcode:8)}
        if priorConflicts>0,pendingConflicts==0 {traceControl("receiver_recovered",opcode:8)}
        if result.acceptedBytes>0 {
            guard session.scope.packet(netBytes:result.acceptedBytes,now:now) else{abortContinuous("持续音频超出已确认会话/长度边界",code:.scopeValidation);return}
            session.lastProgressAt=now;recordingBytes=audioReceiver!.totalBytes
        }
        continuousAcceptVerified(result.verifiedBytes,session:session)
        if !result.verifiedBytes.isEmpty{session.lastProgressAt=now}
        guard ownsContinuous(session),!session.cancelled else{return}
        let frames=Int(ceil(360.0/Double((packetSize ?? 20)-1)))
        let masks=(0..<3).map{byte in (0..<8).reduce(UInt8(0)){v,bit in byte*8+bit<frames ? v | (1<<(7-bit)) : v}}
        for ack in result.acknowledgements {
            if Array(ack.suffix(3))==masks {queueAudioACK(ack);lastPartialACK=nil}
            else{
                lastPartialACK=ack
                if audioReceiver?.recoveryACKNeeded == true {
                    session.lastPartialAt=now;queueAudioACK(ack)
                }
            }
        }
        continuousUpdateEvidence(session)
        if session.stopRequested || session.scope.expectedBytes != nil {continuousTryDrain(session)}
    }
    private func continuousAcceptVerified(_ bytes:[UInt8],session:ContinuousSession) {
        guard !bytes.isEmpty,ownsContinuous(session),!session.pipelineFinishRequested else{return}
        guard bytes.count%40==0 else{abortContinuous("连续压缩帧未按40字节对齐");return}
        if session.scope.mayPersist {
            do {try session.pipeline?.appendVerified(bytes)}
            catch{session.pipelineFailure=true;abortContinuous("分段保存发生背压或写入错误，正在停录；前缀保留。",code:.archiveAdmission);return}
        }else{
            guard bytes.count<=1080-session.provisionalPrefix.count else{abortContinuous("开始未确认时验证前缀超过1080字节，已停止而非保存未归属音频。");return}
            session.provisionalPrefix += bytes
        }
    }
    private func continuousFlushPrefix(_ session:ContinuousSession) {
        guard ownsContinuous(session),session.scope.mayPersist,!session.provisionalPrefix.isEmpty else{return}
        let prefix=session.provisionalPrefix;session.provisionalPrefix=[]
        continuousAcceptVerified(prefix,session:session)
    }

    func requestContinuousStop() {
        guard let session=continuousSession,ownsContinuous(session),!session.stopRequested else{return}
        session.stopRequested=true;audioStopping=true;session.stopDeadline=continuousNow+3
        _=session.scope.stopSubmitted(now:continuousNow)
        recordingState="正在请求设备停录；继续有界收尾，不丢弃尾包"
        continuousSaving=true
        if !session.enterEnqueued {
            session.stopDeadline=nil;session.exitResolved=true;audioAccepting=false
            continuousFinishPipeline(session,complete:false);continuousFinishIfReady(session);return
        }
        continuousCancelNonterminalJobs()
        enqueue(.record(.stop),front:true){[weak self,weak session] result in
            guard let s=self,let session=session,s.ownsContinuous(session),!session.cancelled else{return}
            guard case .success=result else{
                s.continuousDisconnectUnconfirmed(session,"未取得设备停录确认；请检查设备指示或按设备按钮停录。");return
            }
            // Stop is a separate fact: a failed attribution scope must not hide a
            // matching ATT + typed device stop acknowledgement.
            _=session.scope.stopConfirmed(now:s.continuousNow)
            session.stopConfirmed=true;session.stopDeadline=nil;session.stoppedAt=s.continuousNow
            session.lastProgressAt=s.continuousNow;s.audioStopConfirmed=true
            s.recordingState="设备停录已确认；正在等待结束总长和尾包"
            if session.failureMessage != nil || session.pipelineFailure || session.scope.startSubmittedAt==nil {
                s.audioAccepting=false;s.continuousFinishPipeline(session,complete:false);s.continuousBeginExit(session)
            }else{s.continuousTryDrain(session)}
        }
    }
    /// Keep the outstanding ATT owner until its real delegate callback arrives.
    private func continuousCancelNonterminalJobs() {
        operationTimer?.cancel();operationTimer=nil;operationToken=UUID()
        let pending=([activeJob].compactMap{$0})+jobs
        activeJob=nil;jobs.removeAll()
        for op in pending { _=op.transaction?.cancel();op.completion(.failure(.cancelled)) }
    }
    private func continuousTryDrain(_ session:ContinuousSession) {
        guard ownsContinuous(session),!session.cancelled,session.stopConfirmed,
              !session.receiverFinished,!session.pipelineFinishRequested,
              let expected=session.scope.expectedBytes,audioReceiver != nil,session.scope.mayPersist else{return}
        guard let tail=try? audioReceiver!.finish(expectedBytes:expected) else{return}
        guard tail.count%40==0 else{abortContinuous("尾部不满足40字节帧对齐；未把残缺尾部写成完整音频。");return}
        continuousFlushPrefix(session)
        guard ownsContinuous(session),!session.pipelineFailure else{return}
        continuousAcceptVerified(tail,session:session)
        guard ownsContinuous(session),!session.pipelineFailure else{return}
        session.receiverFinished=true;session.transportComplete=true;audioAccepting=false
        session.scope.finish(now:continuousNow)
        continuousFinishPipeline(session,complete:true)
        continuousBeginExit(session)
    }
    private func continuousFinishPipeline(_ session:ContinuousSession,complete:Bool) {
        guard !session.pipelineFinishRequested,let pipeline=session.pipeline else{return}
        session.pipelineFinishRequested=true;session.provisionalPrefix=[]
        pipeline.finish(expectedCompressedBytes:complete ? session.scope.expectedBytes : nil,transportComplete:complete && !session.deviceEndedWithoutStop,incompleteReason:session.incompleteReason)
    }
    private func continuousBeginExit(_ session:ContinuousSession) {
        guard ownsContinuous(session),!session.cancelled,!session.exitStarted,session.stopConfirmed else{return}
        session.exitStarted=true;session.exitDeadline=continuousNow+3
        recordingState="尾包处理结束；正在退出设备录音模式并封口本地文件"
        enqueue(.record(.exit),front:true){[weak self,weak session] result in
            guard let s=self,let session=session,s.ownsContinuous(session) else{return}
            session.exitResolved=true;session.exitDeadline=nil
            if case .success=result{session.exitSucceeded=true}
            else if s.engine.phase == .panelBusy{s.send(.panelFailed)}
            s.continuousFinishIfReady(session)
        }
    }
    private func continuousDisconnectUnconfirmed(_ session:ContinuousSession,_ message:String) {
        guard ownsContinuous(session) else{return}
        session.failureMessage=session.failureMessage ?? message
        session.stopDeadline=nil;session.exitDeadline=nil;session.exitResolved=true
        audioAccepting=false
        continuousFinishPipeline(session,complete:false)
        if engine.phase == .panelBusy {send(.panelFailed)}
        else{cancelContinuousLocally(message:message)}
        continuousFinishIfReady(session)
    }

    /// Connection loss/forced exit never silently starts another recording.
    func cancelContinuousLocally(message:String) {
        guard let session=continuousSession,!session.finalized else{return}
        if session.incompleteReason == .transportUnconfirmed{session.incompleteReason = .interrupted}
        session.cancelled=true;session.failureMessage=session.failureMessage ?? message
        session.scope.cancel();session.exitResolved=true;session.exitDeadline=nil;session.stopDeadline=nil
        session.stoppedAt=session.stoppedAt ?? continuousNow;session.releaseSleepAssertion()
        audioAccepting=false;audioStartAfterSubscription=false;audioToken=nil
        audioReceiver=nil;audioACKs=[];lastPartialACK=nil
        continuousSaving=true;continuousActive=false;isRecording=false
        recordingState=message+"；本地已验证前缀保留，不自动续录。"
        // Keep identity until FIFO archive EOF completes, but do not require the old token.
        if let pipeline=session.pipeline,!session.pipelineFinishRequested {
            session.pipelineFinishRequested=true;session.provisionalPrefix=[]
            pipeline.finish(expectedCompressedBytes:nil,transportComplete:false,incompleteReason:session.incompleteReason)
        }
        continuousFinishIfReady(session)
    }
    func abortContinuous(_ message:String,code:RecordingFailureCode = .unclassified) {
        guard let session=continuousSession,ownsContinuous(session),!session.cancelled else{return}
        captureRecordingFailure(code)
        session.failureMessage=session.failureMessage ?? message
        session.transportComplete=false
        panelMessage=message;audioAccepting=false
        if session.pipelineFinishRequested,session.pipelineCompletion==nil,session.receiverFinished {
            session.transportComplete=false;session.pipeline?.cancel()
        }
        if session.pipelineFailure {session.provisionalPrefix=[]}
        if session.stopRequested,session.stopConfirmed {
            continuousFinishPipeline(session,complete:false);continuousBeginExit(session)
        }else{requestContinuousStop()}
    }

    private func continuousPipelineCompleted(_ completion:ContinuousRecordingPipeline.Completion,session:ContinuousSession) {
        // Do not require an audio token here: connection-loss finalization cleared it.
        guard continuousSession === session,!session.finalized else{return}
        session.pipelineCompletion=completion;session.pipelineFinishRequested=true
        continuousSavedSeconds=Double(completion.progress.pcmBytes)/32000
        continuousSegmentCount=completion.progress.closedSegments
        continuousMissingFrames=completion.progress.missingFrames
        if !completion.complete,completion.reason != "audio_gaps",session.failureMessage==nil {session.failureMessage="本地归档未通过完整结束校验（\(completion.reason)）；可用前缀仍保留。"}
        if !session.cancelled,!session.stopRequested {
            session.pipelineFailure=true
            if !session.enterEnqueued {session.exitResolved=true;audioAccepting=false}
            else{requestContinuousStop()}
        }
        continuousFinishIfReady(session)
    }
    private func continuousFinishIfReady(_ session:ContinuousSession) {
        guard continuousSession === session,!session.finalized,!session.pipelineInitializing,
              (session.pipelineCompletion != nil || session.pipelineCreationFailed),session.exitResolved else{return}
        session.finalized=true;session.timer?.cancel();session.timer=nil;session.releaseSleepAssertion()
        if let p=target,let c=audioNotifier,c.isNotifying {p.setNotifyValue(false,for:c)}
        let localComplete=session.pipelineCompletion?.complete==true
        let sameConnection=lifecycle==session.lifecycle && target.map{ObjectIdentifier($0)==session.peripheralIdentity}==true && isConnected
        let live=session.scope.liveEvidence == .sustainedBeforeEnd
        if session.validationOnly,localComplete,session.transportComplete,session.stopConfirmed,
           session.exitSucceeded,!session.cancelled,session.failureMessage==nil,sameConnection,live {
            liveTransportVerified=true;continuousSourceConfirmed=false
            continuousLiveText="工程验证：已观察到停录前持续上行；音频内容来源仍需另行验证。"
        }else if session.validationOnly {
            liveTransportVerified=false;continuousSourceConfirmed=false
            continuousLiveText="本轮未证明持续实时输入（\(session.scope.liveEvidence.rawValue)）；结果仅供工程排查。"
        }
        let hasGaps=(session.pipelineCompletion?.progress.missingFrames ?? 0)>0
        let localText=localComplete ? "本地归档完整" : (hasGaps ? "有效音频及原始数据已保存，音频缺口已标记" : "仅保留不完整/已验证前缀")
        let micText = !session.enterEnqueued ? "未请求设备开录" : (session.stopConfirmed ? "设备停录已确认" : "设备停录未确认，请检查设备指示")
        let exitText = !session.enterEnqueued ? "未进入录音模式" : (session.exitSucceeded ? "录音模式已退出" : "退出录音模式未确认")
        recordingState="\(localText)；\(micText)；\(exitText)"
        if session.deviceEndedWithoutStop {recordingState += "；设备自行结束，未自动续录"}
        if let message=session.failureMessage {panelMessage=message+"；"+recordingState}
        else{panelMessage=recordingState}
        mark("record",localComplete ? "本地已封口" : "未完整",recordingState)
        continuousLastDirectory=session.pipelineCompletion?.progress.latestPCMURL?.deletingLastPathComponent() ?? session.pipelineCompletion?.directory ?? session.pipeline?.directory
        func relative(_ value:Double?)->Any {
            guard let value=value,let start=session.scope.startSubmittedAt else{return NSNull()}
            return value-start
        }
        continuousEvidence=["validation_only":session.validationOnly,"same_connection":sameConnection,
            "record_mode_enter_requested":session.enterEnqueued,"device_start_submitted":session.scope.startSubmittedAt != nil,
            "session_failed":session.failureMessage != nil || session.pipelineFailure,
            "archive_complete":localComplete,"transport_complete":session.transportComplete,
            "microphone_stop_confirmed":session.stopConfirmed,"record_mode_exit_confirmed":session.exitSucceeded,
            "live_evidence":session.scope.liveEvidence.rawValue,"pre_end_windows":session.scope.liveWindowCount,
            "pre_end_net_bytes":session.scope.preEndBytes,"received_net_bytes":session.scope.receivedBytes,
            "expected_net_bytes":session.scope.expectedBytes.map{$0 as Any} ?? NSNull(),
            "first_packet_seconds":relative(session.scope.firstPacketAt),"first_length_seconds":relative(session.scope.firstLengthAt),
            "stop_submitted_seconds":relative(session.scope.stopSubmittedAt),
            "audio_missing_frames":session.pipelineCompletion?.progress.missingFrames ?? 0,
            "pcm_saved_bytes":session.pipelineCompletion?.progress.pcmBytes ?? 0,
            "closed_segments":session.pipelineCompletion?.progress.closedSegments ?? 0,
            "device_ended_without_stop":session.deviceEndedWithoutStop,
            "recovered_conflicts":audioReceiver?.recoveredConflictCount ?? 0]
        audioToken=nil;audioAccepting=false;audioStopping=false;audioReceiver=nil
        audioACKs=[];lastPartialACK=nil;audioStartAfterSubscription=false;audioSawSession=false
        audioStopConfirmed=session.stopConfirmed;isRecording=false;canExportRecording=false
        continuousActive=false;continuousSaving=false;continuousSession=nil
        let done=continuousOnFinished;continuousOnFinished=nil
        if session.disconnectWhenDone {forceStop()}
        else{pumpPanel()}
        if localComplete && session.transportComplete && session.stopConfirmed && session.exitSucceeded,
           !session.validationOnly,!session.cancelled,session.failureMessage==nil,let directory=continuousLastDirectory {
            recordingDidArchive?(directory,continuousFolder ?? defaultRecordingRoot)
        }
        done?()
    }

    private func continuousStartMaintenance(_ session:ContinuousSession) {
        let timer=DispatchSource.makeTimerSource(queue:.main)
        timer.schedule(deadline:.now()+0.25,repeating:0.25,leeway:.milliseconds(50))
        timer.setEventHandler{[weak self,weak session] in
            guard let s=self,let session=session,s.continuousSession === session,!session.finalized else{return}
            s.continuousMaintenance(session)
        }
        session.timer=timer;timer.resume()
    }
    private func continuousMaintenance(_ session:ContinuousSession) {
        let now=continuousNow
        if let start=session.scope.startSubmittedAt {
            let seconds=max(0,Int((session.stoppedAt ?? now)-start))
            continuousElapsedText=seconds>=3600 ? String(format:"%02d:%02d:%02d",seconds/3600,(seconds/60)%60,seconds%60) : String(format:"%02d:%02d",seconds/60,seconds%60)
        }
        if session.cancelled {continuousFinishIfReady(session);return}
        if let deadline=session.stopDeadline,now>=deadline {
            continuousDisconnectUnconfirmed(session,"停录请求3秒内未获确认；已断开，不能保证设备内部已停录。");return
        }
        if let deadline=session.exitDeadline,now>=deadline {
            session.exitResolved=true;session.exitDeadline=nil
            continuousDisconnectUnconfirmed(session,"退出录音模式未确认；本地完整性与停录确认分别保留。");return
        }
        if !session.pipelineFinishRequested,session.receiverRecovery.expired(now:now),
           (audioReceiver?.pendingConflictCount ?? 0)>0 {
            abortContinuous("冲突包在5秒内未取得两轮明确负确认后的相同重传；已停录并保留前缀。",code:.receiverRecoveryTimeout);return
        }
        if session.scope.startSubmittedAt==nil,now-session.preparedAt>=15,!session.stopRequested {
            abortContinuous("本地准备或录音进入阶段超时；未静默重试开录。");return
        }
        if let start=session.scope.startSubmittedAt,!session.stopRequested {
            if !session.startAccepted,now-start>=5 {abortContinuous("开始指令业务确认超时，已优先请求停录。");return}
            if session.validationOnly,now-start>=30 {requestContinuousStop();return}
            if !session.validationOnly,now-session.lastProgressAt>=15 {abortContinuous("实时音频15秒无进展，已停录并保留前缀，不自动续录。",code:.receiveStall);return}
        }
        if session.stopConfirmed,!session.receiverFinished,!session.pipelineFinishRequested,now-session.lastProgressAt>=15 {
            if session.incompleteReason == .transportUnconfirmed{session.incompleteReason = .tailUnconfirmed}
            session.failureMessage=session.failureMessage ?? "停录已确认，但15秒未取得完整尾包/结束总长；归档标为不完整。"
            audioAccepting=false;continuousFinishPipeline(session,complete:false);continuousBeginExit(session)
        }
        if !session.pipelineFinishRequested,audioAccepting,let ack=lastPartialACK,
           PartialACKTiming.isDue(now:now,lastNewDataAt:session.lastProgressAt,lastPartialAt:session.lastPartialAt) {
            session.lastPartialAt=now;queueAudioACK(ack)
        }
        if !session.stopRequested {
            if session.sleepWarning.noteDeadlineMiss(now:now){traceControl("sleep_warning_late",opcode:0x16,urgent:true)}
            continuousServiceSleepWarning(session)
        }
        guard session.startAccepted,!session.stopRequested,!session.pipelineFailure,
              !session.maintenanceInFlight,activeJob==nil,jobs.isEmpty else{return}
        if now-session.lastKeepaliveAt>=60 {
            session.maintenanceInFlight=true
            enqueue(.readLamp){[weak self,weak session] result in
                guard let s=self,let session=session,s.ownsContinuous(session),!session.cancelled else{return}
                session.maintenanceInFlight=false
                if case .success=result {
                    s.heartbeatCount+=1;s.lastHeartbeatText=DateFormatter.localizedString(from:Date(),dateStyle:.none,timeStyle:.medium)
                    s.mark("heartbeat","已验证","SDK续期查询0x16已获ATT与业务回复；未修改呼吸灯或休眠设置")
                }else if !session.stopRequested {s.abortContinuous("录音保活未获确认，已请求停录并保留前缀。")}
            }
        }else if batteryCharacteristic != nil,session.lastBatteryAt.map({now-$0>=30}) ?? true {
            session.lastBatteryAt=now;session.maintenanceInFlight=true
            enqueue(nil){[weak self,weak session] result in
                guard let s=self,let session=session,s.ownsContinuous(session),!session.cancelled else{return}
                session.maintenanceInFlight=false
                if case .failure=result,!session.stopRequested {s.abortContinuous("电量读取失败，录音连接状态需检查；已请求停录。")}
            }
        }
    }
    /// A warning is independent of periodic maintenance, with no ten-second
    /// throttle. Never preempt a real ATT barrier or an already-started transaction.
    private func continuousServiceSleepWarning(_ session:ContinuousSession) {
        guard ownsContinuous(session),!session.cancelled,!session.stopRequested,
              !session.exitStarted,session.sleepWarning.markQueued() else{return}
        enqueue(.readLamp,front:true,priority:.sleepWarning){[weak self,weak session] result in
            guard let s=self,let session=session,s.ownsContinuous(session),!session.cancelled else{return}
            session.sleepWarning.complete()
            if case .success=result {
                s.heartbeatCount+=1;s.lastHeartbeatText=DateFormatter.localizedString(from:Date(),dateStyle:.none,timeStyle:.medium)
                s.mark("heartbeat","已验证","休眠警告后0x16续期已确认；未修改设备配置")
            }else if !session.stopRequested {
                s.panelMessage="设备休眠续期未获确认；已记录控制时序，请检查设备连接。"
            }
        }
    }

    private func continuousUpdateEvidence(_ session:ContinuousSession) {
        switch session.scope.liveEvidence {
        case .noData:continuousLiveText="尚无可归属FF12音频"
        case .insufficientEvidence:continuousLiveText="已收归属数据，尚未证明持续实时传输"
        case .sustainedBeforeEnd:continuousLiveText="停录/结束长度前跨至少3个时间窗收到数据；仍待完整结束和来源确认"
        case .onlyAfterEnd:continuousLiveText="仅停录/结束后收到数据，可能离线回传；不启用长录"
        }
    }
    func revealContinuousOutput() {
        if let session=continuousSession,session.dailyFolders && !session.fixedSession,let start=session.captureStartDate,let pipeline=session.pipeline {
            let root=continuousFolder ?? defaultRecordingRoot
            let progress=pipeline.progress
            let day=RecordingFolders.dayURL(root:root,captureStartDate:start,pcmBytes:progress.pcmBytes+progress.missingFrames*640,calendar:session.recordingCalendar)
            let current=day.appendingPathComponent(pipeline.directory.lastPathComponent,isDirectory:true)
            if FileManager.default.fileExists(atPath:current.path) {NSWorkspace.shared.open(current)}
            else if FileManager.default.fileExists(atPath:day.path) {NSWorkspace.shared.open(day)}
            else{NSWorkspace.shared.open(root)}
            return
        }
        if let directory=continuousSession?.pipeline?.progress.latestPCMURL?.deletingLastPathComponent() ?? continuousSession?.pipeline?.directory ?? continuousLastDirectory {
            NSWorkspace.shared.open(directory)
        }else{
            let root=continuousFolder ?? defaultRecordingRoot
            let day=RecordingFolders.dayURL(root:root,date:Date(),calendar:.current)
            if FileManager.default.fileExists(atPath:day.path) {NSWorkspace.shared.open(day)}
            else if FileManager.default.fileExists(atPath:root.path) {NSWorkspace.shared.open(root)}
            else{NSWorkspace.shared.open(root.deletingLastPathComponent())}
        }
    }
}
