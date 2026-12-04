import SwiftUI
import AppKit
import UniformTypeIdentifiers
import KeeperCore

@MainActor
struct CloudSettingsView:View {
    @ObservedObject var workspace:SessionWorkspaceModel
    let recordingBusy:Bool
    @State private var apiKey=""
    @State private var accessKeyID=""
    @State private var accessKeySecret=""
    @State private var endpoint="oss-cn-beijing.aliyuncs.com"
    @State private var bucket=""
    @State private var prefix="recordings"
    @State private var apiBase="https://dashscope.aliyuncs.com"
    @State private var importMessage=""
    var body:some View {
        GroupBox("转写与AI") {
            VStack(alignment:.leading,spacing:14) {
                HStack {
                    Label(workspace.hasCredentials ? "已配置云服务":"尚未配置",systemImage:workspace.hasCredentials ? "checkmark.shield":"lock.shield")
                    Spacer()
                    Text("Paraformer-v2 · Qwen Plus").font(.caption).foregroundStyle(.secondary)
                }
                Text("仅在录音库中手动确认后，才会上传本次音频并生成转写、摘要和纪要。可能产生阿里云费用；OSS中的音频不会自动删除。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Grid(alignment:.leading,horizontalSpacing:14,verticalSpacing:12) {
                    GridRow {Text("业务空间地址");TextField("https://dashscope.aliyuncs.com",text:$apiBase)}
                    GridRow {Text("转写与AI密钥");SecureField(workspace.hasCredentials ? "已保存，留空不变":"DashScope API Key",text:$apiKey)}
                    GridRow {Text("OSS AccessKey ID");SecureField(workspace.hasCredentials ? "已保存，留空不变":"AccessKey ID",text:$accessKeyID)}
                    GridRow {Text("OSS AccessKey Secret");SecureField(workspace.hasCredentials ? "已保存，留空不变":"AccessKey Secret",text:$accessKeySecret)}
                    GridRow {Text("OSS区域地址");TextField("oss-cn-beijing.aliyuncs.com",text:$endpoint)}
                    GridRow {Text("私有存储桶");TextField("Bucket名称",text:$bucket)}
                    GridRow {Text("存储目录");TextField("recordings",text:$prefix)}
                }.textFieldStyle(.roundedBorder)
                HStack {
                    Button("导入已有配置…") {importConfiguration()}
                    Spacer()
                    Button("保存到钥匙串") {
                        workspace.saveConfiguration(apiKey:apiKey,accessKeyID:accessKeyID,accessKeySecret:accessKeySecret,endpoint:endpoint,bucket:bucket,prefix:prefix,apiBase:apiBase)
                        // Do not retain secrets in the view after a save attempt.
                        apiKey="";accessKeyID="";accessKeySecret=""
                    }.buttonStyle(.borderedProminent)
                }
                Text("密钥只保存到这台Mac的钥匙串，不写入录音文件或支持信息。请为私有OSS存储桶配置最小权限，并按需设置生命周期清理。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                if !importMessage.isEmpty{Text(importMessage).font(.callout).foregroundStyle(.secondary)}
                if !workspace.configurationMessage.isEmpty{Text(workspace.configurationMessage).font(.callout).foregroundStyle(.secondary)}
            }.padding(12)
        }
        .disabled(recordingBusy || workspace.isBusy || workspace.isSmokeTest)
        .onAppear {
            workspace.refreshCloudAvailability()
            let prefs=workspace.publicPreferences
            endpoint=prefs["endpoint"] ?? endpoint;bucket=prefs["bucket"] ?? bucket;prefix=prefs["prefix"] ?? prefix;apiBase=prefs["apiBase"] ?? apiBase
        }
    }
    private func importConfiguration(){
        let panel=NSOpenPanel();panel.title="导入本机云服务配置"
        panel.message="请选择仅本人可读写的JSON文件。内容仅填入本机表单，点保存后才写入钥匙串。"
        panel.allowedContentTypes=[.json];panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        guard panel.runModal() == .OK,let url=panel.url else{return}
        do {
            let fields=try workspace.importPrivateFile(url)
            apiKey=fields.apiKey;accessKeyID=fields.accessKeyID;accessKeySecret=fields.accessKeySecret
            endpoint=fields.endpoint;bucket=fields.bucket;prefix=fields.prefix;apiBase=fields.apiBase
            importMessage="配置已填入，确认后点击保存。"
        }catch{importMessage="未能导入配置，请检查文件格式与本机私密权限。"}
    }
}
