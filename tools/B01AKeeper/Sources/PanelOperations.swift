import Foundation
import AppKit
import CoreBluetooth
import KeeperCore
import UniformTypeIdentifiers

extension KeeperModel {
    func featureID(_ command:PanelCommand?) -> String {
        guard let command=command else{return "battery"}
        switch command {
        case .readSN:return "sn"
        case .readFirmware:return "firmware"
        case .readResource:return "resource"
        case .readVolume,.setVolume:return "volume"
        case .readSleep,.setSleep:return "sleep"
        case .readName,.setName:return "name"
        case .readLamp,.setLamp:return "lamp"
        case .readCharging:return "charging"
        case .setPacketSize:return "packet"
        case .deviceInfoPage:return "info"
        case .languageMD5:return "md5"
        case .record:return "record"
        case .stopIncomingData:return "stopData"
        }
    }
    @discardableResult
    func enqueue(_ command:PanelCommand?,front:Bool=false,priority:PanelWritePriority = .normal,completion:@escaping(Result<PanelReply,PanelFailure>)->Void={_ in}) -> Bool {
        guard priority.allows(command) else{completion(.failure(.invalidInput));return false}
        guard engine.isConnected,jobs.count<24 else{completion(.failure(.cancelled));return false}
        if stopInProgress {
            guard command == .record(.stop) || command == .record(.exit) else{completion(.failure(.cancelled));return false}
        }
        if let command=command {
            guard quarantine.allows(command) else{completion(.failure(.quarantined));return false}
            guard let packet=try? command.packet(),let p=target,packet.count<=p.maximumWriteValueLength(for:.withResponse) else{
                panelMessage="参数超限或当前链路不能发送此命令";completion(.failure(.invalidInput));return false
            }
            if case let .setPacketSize(size)=command,size>packetLimit {completion(.failure(.invalidInput));return false}
            if case let .setName(name)=command {approveAlias(name)}
        }
        traceControl("queued",opcode:command?.expectedOpcode,urgent:priority == .sleepWarning,recordAction:command?.diagnosticRecordAction)
        let op=PanelJob(command,priority:priority,completion:completion)
        let rank=WritePriority.panelRank(command:command,priority:priority)
        if let active=activeJob {
            let activeRank=WritePriority.panelRank(command:active.command,priority:active.priority)
            if WritePriority.shouldDeferActive(started:active.started,activeRank:activeRank,incomingRank:rank) {
                // Move the same object: preserve its transaction and completion. This
                // never releases writeOwner (an audio ATT may still be in flight).
                jobs.insert(active,at:0);activeJob=nil
            }else if priority == .sleepWarning,active.started {
                traceControl("blocked",opcode:command?.expectedOpcode,urgent:true)
            }
        }
        let index=WritePriority.insertionIndex(ranks:jobs.map{WritePriority.panelRank(command:$0.command,priority:$0.priority)},incoming:rank,front:front)
        jobs.insert(op,at:index)
        isBusy=true;pumpPanel();return true
    }
    func pumpPanel() {
        guard activeJob==nil,engine.isConnected else{return}
        if jobs.isEmpty {
            if !isRecording,engine.phase == .panelBusy {send(.panelEnd)}
            isBusy=false;busyText="";return
        }
        if engine.phase == .ready {send(.panelBegin)}
        guard engine.phase == .panelBusy else{return}
        let op=jobs.removeFirst();activeJob=op;isBusy=true;busyText=op.label
        if let command=op.command,!quarantine.allows(command) {finishJob(op,.failure(.quarantined));return}
        pumpWrites()
    }
    func pumpWrites() {
        guard writeOwner==nil,engine.phase == .panelBusy,let p=target,p.state == .connected,let c=writer else{return}
        if WritePriority.allowsAudioACK(recording:isRecording,stopping:audioStopping,panelNeedsWrite:activeJob?.started==false),
           let token=audioToken,!audioACKs.isEmpty {
            var packet=audioACKs.removeFirst()
            guard packet.count==5,packet.first==8 else{abortAudio("音频确认格式错误");return}
            let tracksRecovery=continuousSession.map{$0.token==token && $0.lifecycle==lifecycle && $0.peripheralIdentity==ObjectIdentifier(p)} ?? false
            if tracksRecovery {packet=audioReceiver?.acknowledgementForSubmission(packet) ?? packet}
            writeOwner = .audio(token);lastACKSent=ProcessInfo.processInfo.systemUptime
            // Only the real ATT submission establishes a fresh negative-ACK epoch.
            // Queued bitmaps are refreshed so a newly quarantined slot is never ACKed.
            if tracksRecovery {
                if recordingACKSubmissionID<Int.max{recordingACKSubmissionID+=1}
                if let diagnostic=audioReceiver?.acknowledgementDiagnostic(packet,id:recordingACKSubmissionID,uptimeMillis:Int(lastACKSent*1000)){recordingPacketDiagnostics.append(diagnostic)}
                audioReceiver?.acknowledgementSubmitted(packet)
            }
            p.writeValue(Data(packet),for:c,type:.withResponse);return
        }
        guard let op=activeJob,!op.started else{return}
        if op.command==nil {
            guard let battery=batteryCharacteristic,battery.properties.contains(.read) else{finishJob(op,.failure(.invalidInput));return}
            op.started=true;writeOwner = .battery(op.id);armOperationTimeout(op)
            traceControl("submit",opcode:op.command?.expectedOpcode,urgent:op.priority == .sleepWarning,recordAction:op.command?.diagnosticRecordAction)
            p.readValue(for:battery);return
        }
        guard let command=op.command,let packet=try? command.packet() else{return}
        guard quarantine.allows(command) else{finishJob(op,.failure(.quarantined));return}
        guard packet.count<=p.maximumWriteValueLength(for:.withResponse),c.uuid==CBUUID(string:"FF01"),c.service?.uuid==CBUUID(string:"FF00"),c.properties.contains(.write) else{
            finishJob(op,.failure(.invalidInput));return
        }
        if command == .record(.start),continuousSession != nil {
            guard continuousStartSubmitted() else{
                if activeJob===op{finishJob(op,.failure(.cancelled))}
                return
            }
            guard activeJob===op,writeOwner==nil,!audioStopping else{return}
        }
        op.started=true;writeOwner = .panel(op.id);armOperationTimeout(op)
        if command == .record(.start),continuousSession==nil {startAudioDeadlineIfNeeded()}
        traceControl("submit",opcode:op.command?.expectedOpcode,urgent:op.priority == .sleepWarning,recordAction:op.command?.diagnosticRecordAction)
        p.writeValue(Data(packet),for:c,type:.withResponse)
    }
    func armOperationTimeout(_ op:PanelJob) {
        operationTimer?.cancel();let token=UUID();operationToken=token
        let work=DispatchWorkItem{[weak self,weak op] in
            guard let s=self,let op=op,s.operationToken==token,s.activeJob===op else{return}
            if op.transaction != nil {s.consume(op.transaction!.timeout(),for:op)}else{s.finishJob(op,.failure(.timeout))}
        }
        operationTimer=work;DispatchQueue.main.asyncAfter(deadline:.now()+6,execute:work)
    }
    func consume(_ outcome:TransactionOutcome,for op:PanelJob) {
        guard activeJob===op else{return}
        switch outcome {
        case .success(let reply):finishJob(op,.success(reply))
        case .failure(let error):finishJob(op,.failure(error))
        case .ignored,.waiting:break
        }
    }
    func finishJob(_ op:PanelJob,_ result:Result<PanelReply,PanelFailure>) {
        guard activeJob===op else{return}
        operationTimer?.cancel();operationTimer=nil;operationToken=UUID();activeJob=nil
        let success:Bool
        if case .success=result{success=true}else{success=false}
        traceControl("complete",opcode:op.command?.expectedOpcode,urgent:op.priority == .sleepWarning,success:success,recordAction:op.command?.diagnosticRecordAction)
        switch result {
        case .success(let reply):
            applyReply(reply)
            mark(featureID(op.command),"已应答",op.command?.isMutation==true ? "收到设备回报；设置仍需读回核对" : "实际设备已回复")
            record("\(op.label)：收到有效回复")
        case .failure(let error):
            mark(featureID(op.command),error == .invalidInput ? "受限" : "未通过",error.message)
            panelMessage="\(op.label)：\(error.message)";record(panelMessage)
        }
        if case let .failure(error)=result,error == .timeout || error == .transport {
            if let session=continuousSession,op.command != .record(.stop),op.command != .record(.exit) {
                // Never reuse this ambiguous session for normal commands. Allow only
                // a bounded terminal stop attempt behind the retained ATT barrier.
                session.disconnectWhenDone=true
                abortContinuous("录音控制或保活失去确认，正在尝试设备停录；之后将断开")
            }else{
                let isolated:Bool
                if error == .timeout,pendingRestore==nil,!isRecording,let command=op.command {
                    isolated=quarantine.isolate(command,attConfirmed:op.transaction?.attConfirmed==true)
                }else{isolated=false}
                if isolated {
                    mark(featureID(op.command),"已隔离","ATT已确认但业务未回复；本会话不再使用相同回复编号，保留连接")
                    panelMessage="\(op.label)未获可靠回复，已隔离该类指令；其它查询与保活继续。"
                }else{send(.panelFailed)}
            }
        }
        op.completion(result)
        pumpPanel();pumpWrites()
    }
    func cancelPanelOperations() {
        operationTimer?.cancel();operationTimer=nil;operationToken=UUID()
        let pending=([activeJob].compactMap{$0})+jobs
        activeJob=nil;jobs.removeAll();writeOwner=nil;isBusy=false;busyText=""
        let wasTesting=selfTestRunning
        selfTestRunning=false;workflowToken=UUID()
        cancelAudioLocally(message:"连接或运行状态变化，已停止音频接收")
        for op in pending {DispatchQueue.main.async{op.completion(.failure(.cancelled))}}
        if wasTesting {
            selfTestOutcome.cancel(hasPendingRestore:hasPendingRestore)
            panelMessage=hasPendingRestore ? "测试被中断，原设置恢复尚未确认，请重新连接后点恢复。" : "测试已取消"
        }
        if wasTesting,let done=testCompletion {testCompletion=nil;DispatchQueue.main.async(execute:done)}
    }
    func applyReply(_ reply:PanelReply) {
        switch reply {
        case .sn(let raw):
            let value=raw.hasPrefix("X") ? String(raw.dropFirst()) : raw
            cachedSN=value;serialText=value.count>8 ? "\(value.prefix(4))••••\(value.suffix(4))" : "已读取（遮罩）"
        case .firmware(let v):firmwareText=v
        case .resource(let v):resourceText=v
        case .volume(let n):volumeValue=n
        case .sleepSeconds(let n):sleepSeconds=n
        case .name(let n):deviceNameText=n;approveAlias(n)
        case .lamp(let on):lampOn=on
        case .charging(let n):chargingText=["未充电","正在充电","已充满"][n]
        case .packetSize(let size):packetSize=size
        case .languageMD5(let value):languageMD5Text=value
        case .battery(let n):didRefreshBattery(n)
        case .recordingState,.acknowledged,.stoppedData,.deviceInfoChunk:break
        }
    }
    func approveAlias(_ name:String) {
        guard (try? PanelCommand.setName(name).packet()) != nil else{return}
        engine.approveName(name)
        var names=UserDefaults.standard.stringArray(forKey:"B01AKeeper.approvedNames") ?? []
        names.removeAll{$0==name};names.append(name)
        UserDefaults.standard.set(Array(names.suffix(10)),forKey:"B01AKeeper.approvedNames")
    }
    func copySerial() {
        guard let sn=cachedSN else{panelMessage="请先刷新设备信息";return}
        NSPasteboard.general.clearContents();NSPasteboard.general.setString(sn,forType:.string)
        panelMessage="序列号已按你的操作复制到剪贴板；不会写入事件日志。"
    }
    func sequence(_ steps:[(PanelCommand,PanelReply?)],token:UUID,readbackStatus:String="已验证",completion:@escaping(Bool)->Void) {
        guard token==workflowToken,isConnected else{completion(false);return}
        guard let first=steps.first else{completion(true);return}
        enqueue(first.0){[weak self] result in
            guard let s=self,token==s.workflowToken else{completion(false);return}
            guard case let .success(reply)=result,first.1==nil || first.1==reply else{completion(false);return}
            if first.1 != nil,!first.0.isMutation {s.mark(s.featureID(first.0),readbackStatus,"独立读回与本轮预期值一致")}
            s.sequence(Array(steps.dropFirst()),token:token,readbackStatus:readbackStatus,completion:completion)
        }
    }
    func refreshAll() { refreshAll(completion:{}) }
    func refreshAll(completion:@escaping()->Void) {
        guard canControl else{panelMessage="请等待连接或当前操作完成";completion();return}
        let commands:[PanelCommand]=[.readFirmware,.readResource,.readSN,.readName,.readVolume,.readSleep,.readLamp,.readCharging].filter{quarantine.allows($0)}
        var remaining=commands.count+1
        let done:()->Void={remaining-=1;if remaining==0{completion()}}
        for command in commands {enqueue(command){_ in done()}}
        enqueue(nil){_ in done()}
    }
    func setting(_ command:PanelCommand,read:PanelCommand,expected:PanelReply) {
        guard canControl else{return}
        guard quarantine.allowsVerifiedMutation(command,readback:read) else{panelMessage="此类指令本会话未获可靠回复，不能先修改再盲目读回；请重连后单独诊断。";return}
        let token=UUID();workflowToken=token
        sequence([(command,nil),(read,expected)],token:token){[weak self] ok in
            guard let s=self else{return}
            s.panelMessage=ok ? "设置已读回确认" : "未确认设置结果，请刷新检查；没有把ATT成功当业务成功。"
            s.mark(s.featureID(command),ok ? "已验证" : "未通过",s.panelMessage)
        }
    }
    func applyVolume(_ n:Int) {setting(.setVolume(n),read:.readVolume,expected:.volume(n))}
    func applySleep(_ n:Int) {setting(.setSleep(n),read:.readSleep,expected:.sleepSeconds(n))}
    func applyLamp(_ on:Bool) {setting(.setLamp(on),read:.readLamp,expected:.lamp(on))}
    func rename(_ value:String) {setting(.setName(value),read:.readName,expected:.name(value))}
    func setPacketSize(_ size:Int) {
        guard canControl,size<=packetLimit else{panelMessage="该档位超过当前链路能力";return}
        enqueue(.setPacketSize(size)){[weak self] r in
            if case .success(.packetSize(size))=r {self?.mark("packet","已验证","设备明确回报当前档位；原始档位若未知，不声称已恢复")}
        }
    }
    func readLanguageMD5() {guard canControl else{return};enqueue(.languageMD5)}
    func readDeviceInfo() {
        guard canControl else{return}
        deviceInfoText="正在查询（最多32页、4096字节）"
        let token=UUID();workflowToken=token
        readInfoPage(0,parts:[],count:0,token:token)
    }
    func readInfoPage(_ page:Int,parts:[UInt8],count:Int,token:UUID) {
        guard token==workflowToken,count<32,parts.count<=4096 else{panelMessage="设备信息已达到安全边界";return}
        enqueue(.deviceInfoPage(page)){[weak self] result in
            guard let s=self,token==s.workflowToken,case let .success(.deviceInfoChunk(complete,advance,bytes))=result else{return}
            let all=parts+bytes
            guard all.count<=4096 else{s.panelMessage="设备信息超出4096字节，已中止";return}
            if complete {
                let text=String(bytes:all,encoding:.utf8) ?? "收到非UTF8设备信息；不显示二进制内容"
                s.deviceInfoText=text;s.mark("info","已验证","有界分页完成；不在日志或导出中包含原文")
            } else if advance>0,page+advance<=255 {s.readInfoPage(page+advance,parts:all,count:count+1,token:token)}
        }
    }
    func stopData() {guard canControl else{return};enqueue(.stopIncomingData)}
    func saveRestore(_ snapshot:SettingsSnapshot?) {
        pendingRestore=snapshot;hasPendingRestore=snapshot != nil
        if let s=snapshot,let data=try? JSONEncoder().encode(s) {UserDefaults.standard.set(data,forKey:"B01AKeeper.pendingRestore.v1")}
        else {UserDefaults.standard.removeObject(forKey:"B01AKeeper.pendingRestore.v1")}
    }
    func runSelfTest() {runSelfTest(completion:{})}
    func runSelfTest(completion:@escaping()->Void) {
        guard canControl,!hasPendingRestore else{panelMessage="请先连接、完成当前操作或恢复上次设置";completion();return}
        selfTestRunning=true;testCompletion=completion;selfTestOutcome.begin();selfTestFields=[]
        let token=UUID();workflowToken=token
        let reads:[PanelCommand]=[.readVolume,.readSleep,.readLamp,.readName].filter{quarantine.allows($0)}
        guard !reads.isEmpty else{finishSelfTest(false);return}
        var freshVolume:Int?,freshSleep:Int?,freshLamp:Bool?,freshName:String?
        var remaining=reads.count
        for command in reads {
            enqueue(command){[weak self] result in
                guard let s=self,token==s.workflowToken else{return}
                if case let .success(reply)=result {
                    switch reply {
                    case .volume(let v):freshVolume=v
                    case .sleepSeconds(let v):freshSleep=v
                    case .lamp(let v):freshLamp=v
                    case .name(let v):freshName=v
                    default:break
                    }
                }
                remaining-=1
                if remaining==0 {
                    let original=SettingsSnapshot(volume:freshVolume,sleep:freshSleep,lamp:freshLamp,name:freshName)
                    guard original.isValid else{s.finishSelfTest(false);return}
                    s.performSettingTest(original,token:token)
                }
            }
        }
    }
    func performSettingTest(_ original:SettingsSnapshot,token:UUID) {
        guard token==workflowToken,isConnected else{finishSelfTest(false);return}
        saveRestore(original)
        selfTestFields=[]
        if original.volume != nil{selfTestFields.append("volume")}
        if original.sleep != nil{selfTestFields.append("sleep")}
        if original.lamp != nil{selfTestFields.append("lamp")}
        if original.name != nil{selfTestFields.append("name")}
        var steps:[(PanelCommand,PanelReply?)]=[]
        if let volume=original.volume {
            let other=volume==0 ? 1 : 0
            steps += [(.setVolume(other),.volume(other)),(.readVolume,.volume(other)),(.setVolume(volume),.volume(volume)),(.readVolume,.volume(volume))]
        }
        if let lamp=original.lamp {steps += [(.setLamp(!lamp),.lamp(!lamp)),(.readLamp,.lamp(!lamp)),(.setLamp(lamp),.lamp(lamp)),(.readLamp,.lamp(lamp))]}
        if let sleep=original.sleep {
            let other=sleep==180 ? 300 : 180
            steps += [(.setSleep(other),.sleepSeconds(other)),(.readSleep,.sleepSeconds(other)),(.setSleep(sleep),.sleepSeconds(sleep)),(.readSleep,.sleepSeconds(sleep))]
        }
        if let name=original.name {
            let alias=name=="小豹测试" ? "小豹验证" : "小豹测试"
            steps += [(.setName(alias),.acknowledged(true)),(.readName,.name(alias)),(.setName(name),.acknowledged(true)),(.readName,.name(name))]
        }
        sequence(steps,token:token){[weak self] passed in
            guard let s=self,token==s.workflowToken else{return}
            if passed {s.selfTestOutcome.completePrimarySuccessfully();s.saveRestore(nil);s.finishSelfTest(true)}
            else {
                s.selfTestOutcome.markPrimaryFailed()
                if s.isConnected {s.restoreSettings(original,token:token)}else{s.finishSelfTest(false)}
            }
        }
    }
    func restorePendingSettings() {
        guard canControl,let original=pendingRestore else{return}
        selfTestRunning=true;workflowToken=UUID();restoreSettings(original,token:workflowToken)
    }
    func restoreSettings(_ original:SettingsSnapshot,token:UUID) {
        selfTestOutcome.beginRestore()
        let steps=original.restorationPlan
        guard original.isValid,steps.allSatisfy({quarantine.allows($0.0)}) else{
            panelMessage="恢复依赖的回复已隔离，原值记录保留；请重新连接后恢复。";finishSelfTest(false);return
        }
        sequence(steps,token:token,readbackStatus:"恢复已确认"){[weak self] ok in
            guard let s=self,token==s.workflowToken else{return}
            s.selfTestOutcome.completeRestore(success:ok)
            if ok{s.saveRestore(nil)}
            s.finishSelfTest(ok)
        }
    }
    func finishSelfTest(_ ok:Bool) {
        selfTestRunning=false
        if !ok {
            if selfTestOutcome.primary == .running{selfTestOutcome.markPrimaryFailed()}
            if hasPendingRestore{selfTestOutcome.completeRestore(success:false)}
        }
        panelMessage=selfTestOutcome.message.replacingOccurrences(of:"自测全部通过",with:"本轮可验证项目自测通过")
        panelMessage += "；仅覆盖本轮可靠原值项目，未应答项目未改动。"
        mark("restore",selfTestOutcome.featureStatus,panelMessage)
        if let done=testCompletion {testCompletion=nil;done()}
    }
    func diagnosticData() -> Data? {
        let rows=featureChecks.map{["feature":$0.title,"status":$0.status,"detail":$0.detail]}
        var object:[String:Any]=["app_version":Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "development","generated_at":ISO8601DateFormatter().string(from:Date()),"features":rows,"heartbeat_count":heartbeatCount,"pending_restore":hasPendingRestore,"audio_bytes":recordingBytes,"privacy":"No SN, device name, raw info, audio payload or credentials included"]
        object["control_timeline"]=controlDiagnostics.map{$0.exportObject}
        object["generated_uptime_ms"]=Int(ProcessInfo.processInfo.systemUptime*1000)
        object["settings_primary_result"]=selfTestOutcome.primary.rawValue
        object["settings_restore_result"]=selfTestOutcome.restore.rawValue
        object["settings_scope_fields"]=selfTestFields
        object["continuous_active"]=continuousActive
        object["continuous_saving"]=continuousSaving
        object["continuous_last_result"]=continuousEvidence
        object["first_recording_failure"]=recordingFailure.first.map{$0.exportObject as Any} ?? NSNull()
        object["packet_boundary_window"]=recordingPacketDiagnostics.exportObjects
        object["packet_boundary_mapping_is_inferred"]=true
        object["packet_boundary_contains_audio_or_hashes"]=false
        object["live_transport_verified"]=liveTransportVerified
        object["continuous_source_confirmed"]=continuousSourceConfirmed
        return try? JSONSerialization.data(withJSONObject:object,options:[.prettyPrinted,.sortedKeys])
    }
    func exportDiagnostics() {
        guard let data=diagnosticData() else{return}
        let panel=NSSavePanel();panel.title="导出支持信息";panel.message="仅包含连接和运行状态，不含录音、设备名称或序列号。";panel.nameFieldStringValue="小豹支持信息.json";panel.allowedContentTypes=[.json]
        guard panel.runModal() == .OK,let url=panel.url else{return}
        do {try data.write(to:url,options:.atomic);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)}
        catch {
            let alert=NSAlert();alert.messageText="未能导出支持信息";alert.informativeText="请换一个保存位置后重试。";alert.addButton(withTitle:"好");alert.runModal()
        }
    }
}
