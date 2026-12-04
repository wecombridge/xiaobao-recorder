import Foundation
import AppKit
import CoreBluetooth
import KeeperCore
import UniformTypeIdentifiers

extension KeeperModel {
    func audioAfter(_ delay:Double,token:UUID,_ action:@escaping()->Void) {
        let item=DispatchWorkItem{[weak self] in guard self?.audioToken==token else{return};action()}
        audioTimers.append(item);DispatchQueue.main.asyncAfter(deadline:.now()+delay,execute:item)
    }
    /// This is only called after the UI's explicit short-recording confirmation.
    func startShortRecording() {
        guard canControl,let p=target,let c=audioNotifier,c.properties.contains(.notify) else{
            panelMessage="请先连接并等待音频特征准备完成";return
        }
        isRecording=true;audioAccepting=true;audioStopping=false;canExportRecording=false
        audioStopConfirmed=false;recordingDeadline.cancel()
        audioToken=UUID();audioSawSession=false;audioExpectedBytes=nil;audioRawPackets=[];audioCompressed=nil
        audioReceiver=nil;audioACKs=[];lastPartialACK=nil;recordingBytes=0
        recordingState="准备5秒测试；不静默更改绑定模式"
        send(.panelBegin)
        guard engine.phase == .panelBusy,let token=audioToken else{cancelAudioLocally(message:"连接忙，请稍后重试");return}
        audioAfter(16,token:token){[weak self] in self?.abortAudio("达到硬时限；未确认设备已停录，请留意设备指示")}
        audioStartAfterSubscription=true
        if c.isNotifying {audioStartAfterSubscription=false;prepareAudioCommands()}
        else {p.setNotifyValue(true,for:c)}
    }
    func prepareAudioCommands() {
        if continuousSession != nil {continuousPrepareAfterSubscription();return}
        guard let token=audioToken,isRecording,!audioStopping else{return}
        let size=packetLimit>=40 ? 40 : 20
        let commands:[PanelCommand]=[.readSN,.setPacketSize(size),.record(.enter),.record(.start)]
        audioStep(commands,token:token){[weak self] ok in
            guard let s=self,s.audioToken==token,!s.audioStopping else{return}
            guard ok else{s.abortAudio("设备未确认录音控制；未自动重绑record03");return}
            s.recordingState="正在接收 · 5秒请求窗口不可延长"
            s.scheduleAudioACK(token:token)
        }
    }
    func audioStep(_ commands:[PanelCommand],token:UUID,completion:@escaping(Bool)->Void) {
        guard audioToken==token,isRecording else{completion(false);return}
        guard let first=commands.first else{completion(true);return}
        enqueue(first){[weak self] result in
            guard let s=self,s.audioToken==token else{completion(false);return}
            guard case .success=result else{completion(false);return}
            s.audioStep(Array(commands.dropFirst()),token:token,completion:completion)
        }
    }
    func startAudioDeadlineIfNeeded() {
        if continuousSession != nil {continuousStartSubmitted();return}
        guard isRecording,!audioStopping,let token=audioToken,
              let delay=recordingDeadline.start(now:ProcessInfo.processInfo.systemUptime) else{return}
        audioAfter(delay,token:token){[weak self] in self?.requestAudioStop(manual:false)}
    }
    func scheduleAudioACK(token:UUID) {
        audioAfter(0.5,token:token){[weak self] in
            guard let s=self,s.isRecording,!s.audioStopping else{return}
            if let ack=s.lastPartialACK {s.queueAudioACK(ack)}
            s.scheduleAudioACK(token:token)
        }
    }
    func receiveAudioControl(_ packet:[UInt8]) {
        if continuousSession != nil {receiveContinuousControl(packet);return}
        guard let token=audioToken,isRecording else{return}
        if packet==[9,1],!audioSawSession,let size=packetSize {
            startAudioDeadlineIfNeeded()
            audioSawSession=true;audioReceiver=AudioReceiver(packetSize:size,maxBytes:400000);audioReceiver?.begin()
            record("设备开启音频会话；只记录计数，不记录载荷")
        }
        if packet.first==0x0B,packet.count>=5 {
            let count=(0..<4).reduce(0){$0 | (Int(packet[$1+1])<<(8*$1))}
            guard count>0,count<=400000 else{abortAudio("设备音频长度超出安全范围");return}
            audioExpectedBytes=count
            if let ack=lastPartialACK {queueAudioACK(ack)}
            attemptAudioFinish()
            if !audioStopping {requestAudioStop(manual:false)}
            audioAfter(1.5,token:token){[weak self] in self?.attemptAudioFinish()}
        }
    }
    func receiveAudio(_ packet:[UInt8]) {
        if continuousSession != nil {receiveContinuousAudio(packet);return}
        guard isRecording,audioAccepting,audioToken != nil else{return}
        guard packet.count<=80,audioRawPackets.count<12000 else{abortAudio("音频通知超限");return}
        startAudioDeadlineIfNeeded()
        audioRawPackets.append(packet)
        guard audioSawSession,audioReceiver != nil else{return}
        let result=audioReceiver!.ingest(packet)
        recordingBytes=audioReceiver!.totalBytes
        if result.failure != nil {abortAudio("音频重组校验失败；不伪造缺包数据");return}
        let count=Int(ceil(360.0/Double((packetSize ?? 20)-1)))
        let masks=(0..<3).map{byte in (0..<8).reduce(UInt8(0)){v,bit in byte*8+bit<count ? v | (1<<(7-bit)) : v}}
        for ack in result.acknowledgements {
            if Array(ack.suffix(3))==masks {queueAudioACK(ack);lastPartialACK=nil}
            else {lastPartialACK=ack}
        }
        if audioExpectedBytes != nil {attemptAudioFinish()}
    }
    func queueAudioACK(_ packet:[UInt8]) {
        guard isRecording,audioToken != nil,packet.count==5,packet.first==8 else{return}
        switch AudioACKCoalescer.decide(packet:packet,queued:audioACKs) {
        case .duplicate:break
        case .replace(let index):audioACKs[index]=packet
        case .append:audioACKs.append(packet)
        case .invalid:captureRecordingFailure(.ackBacklog);abortAudio("音频确认队列格式不可靠，已中止");return
        case .overflow:captureRecordingFailure(.ackBacklog);abortAudio("音频确认积压，已中止");return
        }
        pumpWrites()
    }
    func attemptAudioFinish() {
        guard audioCompressed==nil,let expected=audioExpectedBytes,audioReceiver != nil else{return}
        guard let bytes=try? audioReceiver!.finish(expectedBytes:expected) else{return}
        audioCompressed=bytes;canExportRecording=true;recordingBytes=bytes.count
        recordingState="已接收完整压缩数据，尚未验证可播放"
        mark("record","已接收","总长度与连续帧一致；解码仍需验证，未自动保存")
    }
    func stopRecording() {requestAudioStop(manual:true)}
    func requestAudioStop(manual:Bool) {
        if continuousSession != nil {requestContinuousStop();return}
        guard isRecording,!audioStopping,let token=audioToken else{return}
        audioStopping=true
        if manual {audioAccepting=false;audioACKs.removeAll();lastPartialACK=nil}
        recordingState=manual ? "已停止接收，正在请求设备结束" : "5秒到达，正在结束并核验完整性"
        // Cancel an unfinished prepare command, retaining its outstanding ATT write barrier.
        if let op=activeJob {
            operationTimer?.cancel();operationTimer=nil;operationToken=UUID();activeJob=nil
            op.completion(.failure(.cancelled))
        }
        jobs.removeAll()
        audioStep([.record(.stop),.record(.exit)],token:token){[weak self] ok in
            guard let s=self,s.audioToken==token else{return}
            guard ok else{s.abortAudio("未确认设备停止；若设备仍显示录音请按设备按钮");return}
            s.audioStopConfirmed=true
            s.audioAfter(1,token:token){[weak s] in s?.completeAudioStop()}
        }
        audioAfter(3,token:token){[weak self] in
            guard let s=self,s.isRecording else{return}
            s.attemptAudioFinish()
            if s.activeJob==nil {s.completeAudioStop()}
            else{s.abortAudio("停止未获确认，已断开；请检查设备录音指示")}
        }
    }
    func completeAudioStop() {
        attemptAudioFinish()
        if let p=target,let c=audioNotifier,c.isNotifying {p.setNotifyValue(false,for:c)}
        let complete=audioCompressed != nil
        let hasRaw = !audioRawPackets.isEmpty
        cancelAudioLocally(message:complete ? "已停止；完整压缩数据可手动解码保存" : "已停止；缺少完整数据/结束长度，仅可保存原始通知")
        canExportRecording=complete || hasRaw
        if !complete {mark("record",hasRaw ? "不完整" : "未通过","未取得可靠完整数据；不会声称可播放")}
        pumpPanel()
    }
    func cancelAudioLocally(message:String) {
        if continuousSession != nil {cancelContinuousLocally(message:message);return}
        guard isRecording || audioToken != nil else{return}
        recordingDeadline.cancel()
        audioTimers.forEach{$0.cancel()};audioTimers=[]
        audioToken=nil;audioAccepting=false;isRecording=false;audioStopping=false;audioStartAfterSubscription=false
        audioReceiver=nil;audioACKs=[];lastPartialACK=nil
        recordingState=audioStopConfirmed ? message : message+"；设备停录未确认，请检查设备指示"
        canExportRecording=audioCompressed != nil || !audioRawPackets.isEmpty
    }
    func abortAudio(_ message:String) {
        if continuousSession != nil {abortContinuous(message);return}
        let active=isRecording
        cancelAudioLocally(message:message)
        panelMessage=message;mark("record","未通过",message)
        if active,engine.phase == .panelBusy {send(.panelFailed)}
    }
    func saveRecording() {
        guard !isRecording,canExportRecording,decodeToken==nil,continuousSession==nil,!continuousActive,!continuousSaving else{return}
        if let frames=audioCompressed,!frames.isEmpty,frames.count%40==0 {
            let panel=NSSavePanel();panel.nameFieldStringValue="小豹短录音.wav";panel.allowedContentTypes=[.wav]
            panel.title="本地实验解码；只有校验通过才保存WAV"
            guard panel.runModal() == .OK,let destination=panel.url else{return}
            let token=UUID();decodeToken=token
            panelMessage="正在本地解码与校验；没有上传音频。"
            DispatchQueue.global(qos:.userInitiated).async{[weak self] in
                let result=LocalAudioDecoder.decode(frames,onProcess:{[weak self] process in
                    DispatchQueue.main.async{
                        guard let s=self,s.decodeToken==token else{if let p=process,p.isRunning{p.terminate()};return}
                        s.decoderProcess=process
                    }
                })
                DispatchQueue.main.async{[weak self] in
                    guard let s=self,s.decodeToken==token else{return}
                    s.decodeToken=nil;s.decoderProcess=nil
                    switch result {
                    case .success(let wav):
                        do {try wav.write(to:destination,options:.atomic);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:destination.path)
                            s.recordingState="WAV已保存 · 16kHz/单声道/16bit";s.mark("record","已解码","完整长度、PCM格式与样本数校验通过；未自动播放")
                        }catch{s.panelMessage="WAV保存失败，没有报告成功"}
                    case .failure:
                        s.panelMessage="严格解码未通过或本地解码组件不可用，未写入WAV；可另存压缩数据。"
                        s.saveCompressedFrames(frames)
                    }
                }
            }
        } else {
            let alert=NSAlert();alert.messageText="只取得不完整的原始通知";alert.informativeText="这不是可播放的录音。仅保存作离线排查，文件仍可能包含语音。";alert.addButton(withTitle:"保存原始通知");alert.addButton(withTitle:"取消")
            guard alert.runModal() == .alertFirstButtonReturn else{return}
            let panel=NSSavePanel();panel.nameFieldStringValue="小豹录音原始通知.b01araw";panel.allowedContentTypes=[.data]
            guard panel.runModal() == .OK,let url=panel.url else{return}
            do {let data=try JSONSerialization.data(withJSONObject:["complete":false,"packet_size":packetSize ?? 0,"packets":audioRawPackets],options:[])
                try data.write(to:url,options:.atomic);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
                panelMessage="已保存不完整原始通知；不是WAV，也不保证可恢复。"
            }catch{panelMessage="原始数据保存失败"}
        }
    }
    func saveCompressedFrames(_ frames:[UInt8]) {
        let panel=NSSavePanel();panel.nameFieldStringValue="小豹压缩音频.siren";panel.allowedContentTypes=[.data]
        panel.title="保存完整压缩数据（未验证可播放，不是WAV）"
        guard panel.runModal() == .OK,let url=panel.url else{return}
        do {try Data(frames).write(to:url,options:.atomic);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path);panelMessage="完整压缩数据已保存；未验证可播放。"}
        catch{panelMessage="压缩数据保存失败"}
    }
}
