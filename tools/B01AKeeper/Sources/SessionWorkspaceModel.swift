import Foundation
import AppKit
import Combine
import KeeperCore

/// Product workspace. Construction never scans recordings, opens keys, or starts cloud work.
@MainActor
final class SessionWorkspaceModel:ObservableObject {
    @Published var sessions:[SessionRecord]=[]
    @Published var selectedSessionID:String?
    @Published var isBusy=false
    @Published var message=""
    @Published var mergeStatus=""
    @Published var hasCredentials=false
    @Published var configurationMessage=""
    @Published var products:[String:String]=[:]
    @Published var paidRepeatSession:SessionRecord?
    var recordingStateProvider:(()->Bool)?
    private var pendingMerges:[(directory:URL,root:URL)]=[]
    private(set) var localMergeActive=false
    private var selectLatestRoot: URL?
    private var indexGeneration = UUID()
    private var localMergeBatchFailed=false
    private var root:URL?
    private var work:Task<Void,Never>?
    private var generation=UUID()
    private let vault=CloudCredentialVault()
    let isSmokeTest:Bool
    private let workflow=RecorderCloudWorkflow(transport:RecorderHTTPTransport())

    init(isSmokeTest:Bool=CommandLine.arguments.contains("--smoke-test")){self.isSmokeTest=isSmokeTest}
    var canStopWaiting:Bool{isBusy && !localMergeActive}
    var publicPreferences:[String:String] {
        guard !isSmokeTest else{return [:]}
        return UserDefaults.standard.dictionary(forKey:"cloud.publicPreferences.v1") as? [String:String] ?? [:]
    }
    func refreshCloudAvailability(){hasCredentials = !isSmokeTest && vault.hasSavedCredentials()}
    func openLatestRecording(root: URL) {
        selectLatestRoot = root
        refresh(root: root)
    }

    func refresh(root:URL){
        self.root=root
        if selectLatestRoot != root { selectLatestRoot = nil }
        guard !isSmokeTest else{sessions=[];return}
        let indexToken = UUID()
        indexGeneration = indexToken
        Task {
            do {
                let rows=try await Task.detached(priority:.utility){try SessionLibrary.scan(root:root)}.value
                guard self.root == root, indexGeneration == indexToken else { return };sessions=rows
                if selectLatestRoot == root {
                    selectLatestRoot = nil
                    let latestID = rows.first {
                        $0.segmentCount > 0 && ($0.state == .complete || $0.state == .incomplete || $0.state == .legacySplit)
                    }?.id
                    if latestID != selectedSessionID {
                        products = [:]
                        selectedSessionID = latestID
                    }
                }
                if let selectedSessionID,!rows.contains(where:{$0.id==selectedSessionID}){self.selectedSessionID=nil;products=[:]}
            } catch {
                guard self.root == root, indexGeneration == indexToken else { return }
                if selectLatestRoot == root { selectLatestRoot = nil }
                message = "暂时无法读取录音库，请确认保存位置仍在本机且可访问。"
            }
        }
    }
    func recordingFinished(directory:URL,root:URL,queued:Bool=false){
        guard !isSmokeTest else{return}
        if !isBusy && !queued{localMergeBatchFailed=false}
        if isBusy {
            if !pendingMerges.contains(where:{$0.directory==directory}){pendingMerges.append((directory,root))}
            mergeStatus="录音已保存，当前任务结束后会自动合并。";return
        }
        self.root=root;isBusy=true;localMergeActive=true;mergeStatus="正在合并完整音频，原始分段会保留…"
        let token=UUID();generation=token
        work=Task {
            do {
                _ = try await Task.detached(priority:.utility){
                    let session=try SessionLibrary.session(at:directory)
                    let store=try SessionArtifactStore(sessionDirectory:directory)
                    let lock=try store.acquireProcessingLock();try lock.verify()
                    let merged=try SessionAudioMerge.merge(session:session);try lock.verify();return merged
                }.value
                guard generation==token else{return};mergeStatus="完整音频已生成，转写和AI需在录音库手动开始。"
            }catch{guard generation==token else{return};localMergeBatchFailed=true;mergeStatus="分段录音已保留；完整音频尚未合并，请到录音库重试。"}
            guard generation==token else{return};localMergeActive=false;isBusy=false;work=nil;refresh(root:root);drainPendingMerges()
        }
    }
    func merge(_ session:SessionRecord){
        guard !isSmokeTest,!isBusy,session.canProcess else{return}
        isBusy=true;localMergeActive=true;localMergeBatchFailed=false;message="正在合并完整音频…";let token=UUID();generation=token
        work=Task {
            do {
                _=try await Task.detached(priority:.utility){
                    let store=try SessionArtifactStore(sessionDirectory:session.directory)
                    let lock=try store.acquireProcessingLock();try lock.verify()
                    let result=try SessionAudioMerge.merge(session:session);try lock.verify();return result
                }.value
                guard generation==token else{return};message="完整音频已就绪，原始分段已保留。"
            }catch{guard generation==token else{return};localMergeBatchFailed=true;message="无法安全合并这次录音，原始分段未改动。请确认录音完整且文件未被移动或替换。"}
            guard generation==token else{return};localMergeActive=false;isBusy=false;work=nil;if let root{refresh(root:root)};drainPendingMerges()
        }
    }
    /// Called only by the per-session upload consent button, never by recordingFinished.
    func process(_ session:SessionRecord,allowRepeatPaidRequest:Bool=false){
        guard !isSmokeTest,!isBusy,session.canProcess else{return}
        let fields:CloudConfigurationFields
        do{fields=try vault.load()}catch{configurationMessage="请先在设置中配置并保存云服务密钥。";message=configurationMessage;return}
        isBusy=true;paidRepeatSession=nil;message="正在准备本次录音…"
        let token=UUID();generation=token
        work=Task { [self] in
            do {
                _=try await workflow.process(session:session,configuration:fields,allowRepeatPaidRequest:allowRepeatPaidRequest,progress:{[weak self] value in
                    Task{@MainActor in guard let self,self.generation==token,self.isBusy else{return};self.message=value}
                })
                guard generation==token else{return};message="转写、摘要和纪要已保存到本次会话文件夹。"
            }catch let failure as RecorderCloudWorkflowError {
                guard generation==token else{return};message=failure.localizedDescription
                if failure == .requiresPaidRepeat{paidRepeatSession=session}
            }catch{guard generation==token else{return};message="处理尚未完成。已保存的内容和任务进度会保留，可稍后手动继续。"}
            guard generation==token else{return};isBusy=false;work=nil;if let root{refresh(root:root)};loadProducts(session);drainPendingMerges()
        }
    }
    private func drainPendingMerges(){
        guard !isBusy,!pendingMerges.isEmpty else{return}
        let next=pendingMerges.removeFirst();recordingFinished(directory:next.directory,root:next.root,queued:true)
    }
    func waitForLocalMerge()async->Bool {
        while localMergeActive || !pendingMerges.isEmpty {
            if let work{await work.value}else{drainPendingMerges()}
        }
        return !localMergeBatchFailed
    }
    func moveToTrash(_ session:SessionRecord,root:URL,recordingBusy:Bool){
        guard !isSmokeTest,!isBusy,!(recordingStateProvider?() ?? recordingBusy),session.state != .unsealed else{return}
        isBusy=true;message="正在将选定会话移到废纸篓…";let token=UUID();generation=token
        work=Task {
            do {
                _=try await Task.detached(priority:.utility){
                    try SessionTrash.moveToTrash(session:session,root:root,confirmedSessionID:session.id)
                }.value
                guard generation==token else{return};message="该会话已移到废纸篓，可通过系统废纸篓恢复。设备与云端数据未改动。"
                if selectedSessionID==session.id{selectedSessionID=nil;products=[:]}
            }catch{guard generation==token else{return};message="未能确认删除完成，请检查原目录和系统废纸篓；正在录音或处理的会话不可删除。"}
            guard generation==token else{return};isBusy=false;work=nil;refresh(root:root);drainPendingMerges()
        }
    }
    func cancelWaiting(){
        if localMergeActive{message="正在合并本地完整音频，无法立即中断；原始分段会保留。";return}
        work?.cancel();message="正在停止本地等待；已提交的云端任务可能仍会继续。"}
    func loadProducts(_ session:SessionRecord){
        products=[:];guard !isSmokeTest else{return}
        Task {
            do {
                let values=try await Task.detached(priority:.utility){()->[String:String] in
                    let store=try SessionArtifactStore(sessionDirectory:session.directory)
                    guard let run=try store.latestRunID() else{return [:]}
                    var values=[String:String]()
                    for name in ["transcript.txt","summary.md","minutes.md"] {
                        if let bytes=try store.readArtifact(runID:run,name:name),let text=String(data:bytes,encoding:.utf8){values[name]=text}
                    }
                    return values
                }.value
                guard selectedSessionID==session.id else{return};products=values
            }catch{guard selectedSessionID==session.id else{return};message="结果文件暂不可读取，未更改任何录音。"}
        }
    }
    func rename(_ session:SessionRecord,title:String){
        guard !isSmokeTest,!isBusy else{return}
        do{try SessionArtifactStore(sessionDirectory:session.directory).setTitle(title);if let root{refresh(root:root)}}
        catch{message="名称未能保存，请使用简短标题且不要移动会话文件夹。"}
    }
    func importPrivateFile(_ url:URL)throws->CloudConfigurationFields {
        guard !isSmokeTest else{throw CloudCredentialVault.Failure.unavailable}
        return try vault.importPrivateFile(url)
    }
    func saveConfiguration(apiKey:String,accessKeyID:String,accessKeySecret:String,endpoint:String,bucket:String,prefix:String,apiBase:String="https://dashscope.aliyuncs.com"){
        guard !isSmokeTest,!isBusy else{return}
        do {
            let old:CloudConfigurationFields? = (apiKey.isEmpty || accessKeyID.isEmpty || accessKeySecret.isEmpty) ? try? vault.load():nil
            let fields=try CloudConfigurationFields(apiKey:apiKey.isEmpty ? old?.apiKey ?? "":apiKey,accessKeyID:accessKeyID.isEmpty ? old?.accessKeyID ?? "":accessKeyID,accessKeySecret:accessKeySecret.isEmpty ? old?.accessKeySecret ?? "":accessKeySecret,endpoint:endpoint,bucket:bucket,prefix:prefix,apiBase:apiBase)
            try vault.save(fields);hasCredentials=true;configurationMessage="配置已保存到本机钥匙串。录音不会自动上传。"
        }catch let failure as CloudConfigurationError{configurationMessage=failure.localizedDescription}
        catch{configurationMessage="配置未能保存，请解锁本机钥匙串后重试。"}
    }
}
