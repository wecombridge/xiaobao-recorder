import SwiftUI
import KeeperCore

@MainActor
struct KeeperView: View {
    @ObservedObject var model: KeeperModel
    @ObservedObject var workspace: SessionWorkspaceModel
    @State private var volumeDraft: Int?
    @State private var sleepDraft: Int?
    @State private var lampDraft: Bool?
    @State private var volumeEdited = false
    @State private var sleepEdited = false
    @State private var lampEdited = false
    @State private var nameDraft = ""
    @State private var settingsSubmitted = false
    @State private var confirmation: Confirmation?

    private enum Confirmation: String, Identifiable {
        case continuousRecording
        var id: String { rawValue }
    }
    private static var initialTab: KeeperPage { KeeperPage.initial(arguments: CommandLine.arguments) }
    private var continuousBusy: Bool { model.continuousActive || model.continuousSaving }
    private var controlsDisabled: Bool { !model.canControl || continuousBusy || model.isRecording }
    private var canStartContinuous: Bool {
        model.canControl && !model.hasPendingRestore && !continuousBusy && !workspace.isBusy
    }
    private var hasContinuousFolder: Bool {
        !model.continuousFolderText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var statusColor: Color {
        model.isConnected ? .green : (model.isRunning ? .orange : .secondary)
    }
    private var validName: Bool {
        !nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && nameDraft.utf8.count <= 26
            && nameDraft.rangeOfCharacter(from: .controlCharacters) == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            connectionHeader
            if continuousBusy {
                continuousActivityBanner
            }
            if !model.continuousUserWarning.isEmpty {
                Label(model.continuousUserWarning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.callout)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if model.hasPendingRestore {
                HStack {
                    Label("上次设置尚未恢复，请保持连接后尝试恢复。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("恢复原设置") { model.restorePendingSettings() }
                        .disabled(controlsDisabled)
                }.font(.callout)
            }
            navigationBar
            selectedContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(.background, in: RoundedRectangle(cornerRadius: 12))
                .productLayoutProbe("product-content")
            taskStatusBar
        }
        .padding(20)
        .frame(minWidth: 880, minHeight: 660)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            model.selectedPage = Self.initialTab
            if volumeDraft == nil { volumeDraft = model.volumeValue }
            if sleepDraft == nil { sleepDraft = model.sleepSeconds }
            if lampDraft == nil { lampDraft = model.lampOn }
        }
        .onChange(of: model.volumeValue) { _, value in if !volumeEdited { volumeDraft = value } }
        .onChange(of: model.sleepSeconds) { _, value in if !sleepEdited { sleepDraft = value } }
        .onChange(of: model.lampOn) { _, value in if !lampEdited { lampDraft = value } }
        .alert(item: $confirmation) { item in
            switch item {
            case .continuousRecording:
                return Alert(
                    title: Text("开始录音？"),
                    message: Text("请先取得现场人员同意。录音默认在本机保存，结束后合并；云转写需另行确认。可随时停止。期间保持Mac自动唤醒；手动睡眠或断线会结束，不自动恢复。" + (model.canExportRecording ? "\n\n未另存的短录音将被清除，请先另存。" : "")),
                    primaryButton: .default(Text("开始录音")) {
                        guard canStartContinuous else { return }
                        model.startUserRecording()
                    },
                    secondaryButton: .cancel(Text("取消"))
                )
            }
        }
    }

    /// A persistent status slot: task start/finish must never move global navigation.
    private var taskStatusBar:some View {
        HStack {
            if workspace.isBusy {
                ProgressView().controlSize(.small).frame(width:16,height:16)
                    .productLayoutProbe("product-task-progress")
                Text(workspace.message.isEmpty ? workspace.mergeStatus:workspace.message)
                    .lineLimit(1).truncationMode(.tail).frame(maxWidth:.infinity,alignment:.leading)
                    .help(workspace.message.isEmpty ? workspace.mergeStatus:workspace.message)
                Button(workspace.canStopWaiting ? "停止等待":"正在整理"){workspace.cancelWaiting()}
                    .controlSize(.small).disabled(!workspace.canStopWaiting)
            }else{
                Label("连接不会自动录音",systemImage:"mic.slash")
                Spacer()
                Text(continuousBusy ? "请使用停止按钮结束，保存完成前不要退出":"默认本机保存 · 上传需确认")
            }
        }.font(.caption).foregroundStyle(.secondary).frame(height:24)
            .productLayoutProbe("product-task-status")
    }

    private var connectionHeader: some View {
        let state = ProductConnectionPresentation(phase: model.engine.phase)
        return HStack(spacing: 20) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 38)).foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text("小豹录音").font(.title2.bold())
                HStack(spacing: 7) {
                    Circle().fill(statusColor).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(state.title).font(.callout.weight(.medium))
                    Text("·").foregroundStyle(.tertiary)
                    Text("电量 \(known(model.batteryText))").font(.callout).foregroundStyle(.secondary)
                        .help("电量状态：\(model.batteryUpdatedText)")
                }
                Text(state.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button { model.start() } label: { Label("连接设备", systemImage: "link") }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isRunning || continuousBusy || model.isRecording)
                Button("断开连接") { model.stop() }
                    .disabled(!model.isRunning || continuousBusy || model.isRecording)
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.06)) }
        .productLayoutProbe("product-header")
    }

    private var navigationBar: some View {
        HStack(spacing: 8) {
            ForEach(KeeperPage.allCases, id: \.self) { page in
                Button { model.selectedPage = page } label: {
                    Label(page.title, systemImage: page.symbol)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(model.selectedPage == page ? Color.accentColor : Color.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(model.selectedPage == page ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(page.title)
                .accessibilityValue(model.selectedPage == page ? "已选择" : "未选择")
            }
        }
        .productLayoutProbe("product-navigation")
    }

    private var selectedContent: some View {
        panel {
            switch model.selectedPage {
            case .overview: overview
            case .recording: recording
            case .library:
                SessionLibraryView(workspace:workspace,root:model.continuousFolder ?? model.defaultRecordingRoot,recordingBusy:continuousBusy || model.isRecording,onConfigure:{model.selectedPage = .settings})
            case .settings: settings
            }
        }
        .id(model.selectedPage)
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeading("设备概览", subtitle: "连接设备，查看状态，开始你的本地录音。")
                .productLayoutProbe("product-page-overview")
            HStack {
                Text("小豹 B01A").font(.headline)
                Spacer()
                Button { model.refreshAll() } label: { Label("刷新状态", systemImage: "arrow.clockwise") }
                    .disabled(controlsDisabled)
            }
            GroupBox("设备信息") {
                Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 14) {
                    valueRow("设备名称", model.deviceNameText)
                    valueRow("电量", model.batteryText)
                    valueRow("充电状态", model.chargingText)
                    valueRow("设备版本", model.firmwareText)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            GroupBox("当前设置") {
                HStack(spacing: 44) {
                    metric("音量", model.volumeValue.map(String.init) ?? "未知")
                    metric("自动休眠", model.sleepSeconds.map { "\($0 / 60) 分钟" } ?? "未知")
                    metric("指示灯", model.lampOn.map { $0 ? "开" : "关" } ?? "未知")
                    Spacer()
                }.padding(12)
            }
            Label("一次录音一个会话；结束后生成完整音频，原始分段保留备份。", systemImage: "folder")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeading("设备设置", subtitle: "调整声音、电源和名称，更改后点保存生效。")
                .productLayoutProbe("product-page-settings")
            HStack {
                Button("刷新当前设置") { resetSettingDrafts(); model.refreshAll(); settingsSubmitted = false }
                    .disabled(controlsDisabled)
                Button("撤销更改") { resetSettingDrafts(); settingsSubmitted = false }
                    .disabled(!volumeEdited && !sleepEdited && !lampEdited)
                Spacer()
            }
            GroupBox("声音与电源") {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        Picker("音量", selection: Binding(get: { volumeDraft }, set: { volumeDraft = $0; volumeEdited = true })) {
                            Text("请选择").tag(nil as Int?)
                            ForEach(0...4, id: \.self) { Text("\($0)").tag(Optional($0)) }
                        }.frame(maxWidth: 300)
                        Spacer()
                        Button("保存音量") { if let value = volumeDraft { volumeEdited = false; settingsSubmitted = true; model.applyVolume(value) } }
                            .disabled(controlsDisabled || volumeDraft == nil)
                    }
                    Text("当前音量：\(model.volumeValue.map(String.init) ?? "未知")")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    HStack {
                        Picker("自动休眠", selection: Binding(get: { sleepDraft }, set: { sleepDraft = $0; sleepEdited = true })) {
                            Text("请选择").tag(nil as Int?)
                            ForEach([180, 300, 600, 900], id: \.self) { Text("\($0 / 60) 分钟").tag(Optional($0)) }
                        }.frame(maxWidth: 300)
                        Spacer()
                        Button("保存休眠时间") { if let value = sleepDraft { sleepEdited = false; settingsSubmitted = true; model.applySleep(value) } }
                            .disabled(controlsDisabled || sleepDraft == nil)
                    }
                    Text("当前休眠：\(model.sleepSeconds.map { "\($0 / 60) 分钟" } ?? "未知")")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    HStack {
                        Picker("指示灯", selection: Binding(get: { lampDraft }, set: { lampDraft = $0; lampEdited = true })) {
                            Text("请选择").tag(nil as Bool?)
                            Text("开").tag(Optional(true)); Text("关").tag(Optional(false))
                        }.frame(maxWidth: 300)
                        Spacer()
                        Button("保存指示灯") { if let value = lampDraft { lampEdited = false; settingsSubmitted = true; model.applyLamp(value) } }
                            .disabled(controlsDisabled || lampDraft == nil)
                    }
                    Text("当前指示灯：\(model.lampOn.map { $0 ? "开" : "关" } ?? "未知")")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(12)
            }
            GroupBox("设备名称") {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("输入一个便于辨认的名称", text: $nameDraft).textFieldStyle(.roundedBorder)
                    HStack {
                        Text(nameDraft.utf8.count > 26 ? "名称过长，请缩短后再试。" : "支持中文与英文，请使用简短名称。")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("保存名称") { settingsSubmitted = true; model.rename(nameDraft) }
                            .disabled(controlsDisabled || !validName)
                    }
                }.padding(12)
            }
            if settingsSubmitted {
                Label(ProductSettingsFeedback.message(isBusy: model.isBusy, reply: model.panelMessage), systemImage: model.isBusy ? "clock" : "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            CloudSettingsView(workspace:workspace,recordingBusy:continuousBusy || model.isRecording)
            Text("录音期间暂不可更改设备设置，以免打断当前录音。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var continuousActivityBanner: some View {
        HStack(spacing: 10) {
            Circle().fill(.red).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(model.continuousUserStatus).fontWeight(.medium)
            Text(known(model.continuousElapsedText)).monospacedDigit()
            Spacer()
            Button("停止", role: .destructive) { model.stopRecording() }
        }
        .font(.callout).padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }

    private var recording: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeading("录音", subtitle: "专注记录，音频只保存在本机。")
                .productLayoutProbe("product-page-recording")
            VStack(spacing: 12) {
                Text(known(model.continuousElapsedText))
                    .font(.system(size: 64, weight: .light, design: .rounded))
                    .monospacedDigit().textSelection(.enabled)
                    .accessibilityLabel("录音时长 \(known(model.continuousElapsedText))")
                    .productLayoutProbe("product-recording-timer")
                Text(!model.isConnected && !continuousBusy ? "等待设备连接" : model.continuousUserStatus)
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if continuousBusy || model.isRecording {
                    Button("停止录音", role: .destructive) { model.stopRecording() }
                        .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                } else {
                    Button { confirmation = .continuousRecording } label: {
                        Label("开始录音", systemImage: "record.circle").frame(minWidth: 140)
                    }
                    .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                    .disabled(!canStartContinuous)
                    .productLayoutProbe("product-recording-action")
                }
                if !model.isConnected && !continuousBusy {
                    Text("请先唤醒设备并连接。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity).padding(.vertical, 16)
            continuousOutputSetup
            if !workspace.mergeStatus.isEmpty {Text(workspace.mergeStatus).font(.callout).foregroundStyle(.secondary)}
        }
    }

    private var continuousOutputSetup: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text("保存位置").font(.caption).foregroundStyle(.secondary)
                Text(hasContinuousFolder ? model.continuousFolderText : model.defaultRecordingRoot.path)
                    .font(.callout).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                Text("按日期保存会话；每10分钟保留分段，结束后合并完整音频。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("更改…") { model.chooseContinuousFolder() }
                .disabled(continuousBusy || model.isRecording)
            Button("打开") { model.revealContinuousOutput() }
        }
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    }

    private func resetSettingDrafts() {
        volumeDraft = model.volumeValue; sleepDraft = model.sleepSeconds; lampDraft = model.lampOn
        volumeEdited = false; sleepEdited = false; lampEdited = false
    }
    private func known(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未知" : value
    }
    private func panel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16, content: content)
                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
    private func sectionHeading(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.title3.weight(.semibold))
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).textSelection(.enabled)
        }
    }
    private func valueRow(_ title: String, _ value: String) -> some View {
        GridRow { Text(title).foregroundStyle(.secondary); Text(known(value)).textSelection(.enabled) }
    }
}
