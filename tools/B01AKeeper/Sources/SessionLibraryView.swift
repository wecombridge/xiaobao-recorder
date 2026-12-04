import SwiftUI
import AppKit
import KeeperCore

@MainActor
struct SessionLibraryView:View {
    @ObservedObject var workspace:SessionWorkspaceModel
    let root:URL
    let recordingBusy:Bool
    let onConfigure:()->Void
    @State private var titleDraft=""
    @State private var selectedProduct="transcript.txt"
    @State private var consent:CloudConsent?
    @State private var pendingTrash:SessionRecord?
    @State private var showTrashConfirmation=false
    private struct CloudConsent:Identifiable {
        let session:SessionRecord
        let repeatPaidRequest:Bool
        var id:String{session.id+(repeatPaidRequest ? "-repeat":"-start")}
    }
    private var selected:SessionRecord? {workspace.sessions.first{$0.id==workspace.selectedSessionID}}
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            VStack(alignment:.leading,spacing:5) {
                Text("录音库").font(.title3.weight(.semibold))
                Text("停止录音后会自动合并。一次录音的音频、转写、摘要和纪要保存在一起。")
                    .font(.callout).foregroundStyle(.secondary)
            }.productLayoutProbe("product-page-library")
            HStack {
                Text("\(workspace.sessions.count) 条录音").foregroundStyle(.secondary)
                Spacer()
                Button("刷新") {workspace.refresh(root:root)}.disabled(workspace.isBusy)
            }
            if workspace.sessions.isEmpty {
                VStack(spacing:10) {
                    Image(systemName:"waveform").font(.largeTitle).foregroundStyle(.secondary)
                    Text("还没有可显示的录音")
                    Text("录音结束后会自动生成完整音频；旧录音不会被移动或覆盖。")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity).padding(.vertical,24)
            } else {
                List(selection:$workspace.selectedSessionID) {
                    ForEach(workspace.sessions){session in
                        HStack {
                            Image(systemName:session.canProcess ? "waveform":"exclamationmark.triangle")
                                .foregroundStyle(session.canProcess ? Color.accentColor:Color.orange)
                            VStack(alignment:.leading,spacing:4) {
                                Text(session.title).lineLimit(1)
                                Text(session.startedAt.formatted(date:.abbreviated,time:.shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(duration(session.durationSeconds)).monospacedDigit().foregroundStyle(.secondary)
                            Text(session.canProcess ? (session.hasMergedAudio ? "已合并":"已保存"):"未完整")
                                .font(.caption).foregroundStyle(.secondary)
                        }.tag(session.id).padding(.vertical,4)
                    }
                }.listStyle(.inset).frame(height:200).productLayoutProbe("product-library-list")
            }
            if !workspace.sessions.isEmpty {
            // Reserve inspector space before selection: adding a scroller must not narrow the list.
            GroupBox("本次录音") {
                if let session=selected {
                    VStack(alignment:.leading,spacing:12) {
                        HStack {
                            TextField("录音标题",text:$titleDraft).textFieldStyle(.roundedBorder)
                            Button("保存标题") {workspace.rename(session,title:titleDraft)}
                                .disabled(workspace.isBusy || titleDraft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        }
                        Text("\(duration(session.durationSeconds)) · 原始分段\(session.segmentCount)个，作为备份保留")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("打开会话文件夹") {NSWorkspace.shared.open(session.directory)}
                            if let url=session.mergedAudioURL {
                                Button("显示完整音频") {NSWorkspace.shared.activateFileViewerSelecting([url])}
                            }
                            Spacer()
                            if !session.hasMergedAudio {
                                Button("补做合并") {workspace.merge(session)}
                                    .disabled(!session.canProcess || recordingBusy || workspace.isBusy)
                            }
                            Button("转写与AI…") {consent=CloudConsent(session:session,repeatPaidRequest:false)}
                                .buttonStyle(.borderedProminent)
                                .disabled(!session.canProcess || !workspace.hasCredentials || recordingBusy || workspace.isBusy)
                            Button("移到废纸篓",role:.destructive) {pendingTrash=session;showTrashConfirmation=true}
                                .disabled(recordingBusy || workspace.isBusy || session.state == .unsealed || session.isLegacySplit)
                        }
                        if !session.canProcess {
                            Label(session.isLegacySplit ? "这是旧版跨日会话，暂不自动合并或上传；原文件保持原样。":"这条录音尚未完整封口，或文件状态无法确认，因此不会上传。",systemImage:"exclamationmark.triangle")
                                .font(.callout).foregroundStyle(.orange)
                        }
                        if !workspace.hasCredentials {
                            HStack {Text("转写前请先配置云服务。").font(.caption).foregroundStyle(.secondary);Button("前往设置",action:onConfigure)}
                        }
                        Picker("查看结果",selection:$selectedProduct) {
                            Text("逐字稿").tag("transcript.txt")
                            Text("摘要").tag("summary.md")
                            Text("纪要与待办").tag("minutes.md")
                        }.pickerStyle(.segmented)
                        ScrollView {
                            Text(workspace.products[selectedProduct] ?? "尚未生成。点击“转写与AI”后，结果会保存在本次会话文件夹。")
                                .font(.system(size:13)).textSelection(.enabled)
                                .frame(maxWidth:.infinity,alignment:.topLeading).padding(10)
                        }.frame(height:240).background(Color.primary.opacity(0.025),in:RoundedRectangle(cornerRadius:8))
                        Text("AI内容请对照逐字稿核对；说话人、责任人和日期不明确时，不应直接视为已确认。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(12)
                }else{
                    VStack(spacing:10){
                        Image(systemName:"waveform").font(.largeTitle).foregroundStyle(.secondary)
                        Text("选择一条录音")
                        Text("在上方选择录音，查看完整音频、转写、摘要和纪要。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity,minHeight:480).padding(12)
                }
            }.frame(minHeight:560,alignment:.topLeading).productLayoutProbe("product-library-inspector")
            }
            if !workspace.isBusy && !workspace.message.isEmpty{Text(workspace.message).font(.callout).foregroundStyle(.secondary)}
        }
        .onAppear {
            workspace.refresh(root:root);workspace.refreshCloudAvailability()
            if let selected{titleDraft=selected.title;workspace.loadProducts(selected)}
        }
        .onChange(of:root){_,root in workspace.refresh(root:root)}
        .onChange(of:workspace.selectedSessionID){_,_ in
            if let selected {titleDraft=selected.title;workspace.loadProducts(selected)}else{titleDraft="";workspace.products=[:]}
        }
        .onChange(of:workspace.paidRepeatSession){_,session in
            if let session{consent=CloudConsent(session:session,repeatPaidRequest:true);workspace.paidRepeatSession=nil}
        }
        .confirmationDialog("将这次录音移到废纸篓？",isPresented:$showTrashConfirmation,titleVisibility:.visible,presenting:pendingTrash){session in
            Button("移到废纸篓",role:.destructive){workspace.moveToTrash(session,root:root,recordingBusy:recordingBusy)}
            Button("取消",role:.cancel){}
        }message:{session in
            Text("会话：\(session.title)（\(duration(session.durationSeconds))）。将整个会话文件夹移到废纸篓，包含原始录音、完整音频、转写、摘要和纪要，可在系统废纸篓恢复。不会删除设备或云端数据。")
        }
        .alert(item:$consent){intent in
            if intent.repeatPaidRequest {
                return Alert(title:Text("上次请求结果不确定"),message:Text("这次录音：\(intent.session.title)。上次转写或AI请求结果不确定，重新请求可能重复产生费用。请先在阿里云控制台核对；只有确认需要重试时才继续。原始录音不会被删除。"),primaryButton:.default(Text("确认重新请求")){
                    workspace.process(intent.session,allowRepeatPaidRequest: true)
                },secondaryButton:.cancel(Text("暂不重试")))
            }
            return Alert(title:Text("转写并生成AI结果？"),message:Text("仅处理选中的这次录音：\(intent.session.title)。完整音频会上传至你配置的阿里云OSS，由Paraformer转写，逐字稿发送Qwen生成摘要和纪要，可能产生费用。OSS音频不会自动删除，签名链接过期不等于删除。已有任务优先恢复，不会自动提交其他录音。"),primaryButton:.default(Text("上传并开始")){
                workspace.process(intent.session)
            },secondaryButton:.cancel(Text("取消")))
        }
    }
    private func duration(_ seconds:Double)->String {
        let value=max(0,Int(seconds.rounded(.down)));let h=value/3600,m=(value%3600)/60,s=value%60
        return h>0 ? String(format:"%d:%02d:%02d",h,m,s):String(format:"%02d:%02d",m,s)
    }
}
