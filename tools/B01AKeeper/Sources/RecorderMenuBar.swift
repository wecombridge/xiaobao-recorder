import AppKit
import Combine
import KeeperCore

/// Keeps the native status item alive independently of the main window.
@MainActor
final class RecorderMenuBarController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let model: KeeperModel
    private let workspace: SessionWorkspaceModel
    private let openWindow: () -> Void
    private var observation: AnyCancellable?
    private var recordingStatus: NSMenuItem?

    init(model: KeeperModel, workspace: SessionWorkspaceModel, openWindow: @escaping () -> Void) {
        self.model = model
        self.workspace = workspace
        self.openWindow = openWindow
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        updateStatus()
        observation = model.objectWillChange.merge(with: workspace.objectWillChange).sink { [weak self] in
            DispatchQueue.main.async { self?.updateStatus() }
        }
    }

    private var canStart: Bool { model.canStartUserRecording(workspaceBusy: workspace.isBusy) }
    private var hasActiveRecording: Bool {
        model.continuousSession != nil || model.continuousActive || model.continuousSaving || model.isRecording
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(row(ProductConnectionPresentation(phase: model.engine.phase).title))
        let status = row("")
        menu.addItem(status)
        recordingStatus = status
        updateStatus()

        if !model.continuousUserWarning.isEmpty {
            menu.addItem(row(model.continuousUserWarning))
        }
        if !model.isRunning && !hasActiveRecording {
            menu.addItem(row("连接设备", action: #selector(connect)))
        }
        if hasActiveRecording {
            menu.addItem(row("停止录音", action: #selector(stop),
                             enabled: model.continuousSession?.stopRequested != true && !model.audioStopping))
        } else {
            menu.addItem(row("开始录音…", action: #selector(confirmStart), enabled: canStart))
        }
        menu.addItem(.separator())
        menu.addItem(row("打开最近一条录音", action: #selector(openLatest)))
        menu.addItem(row("打开小豹录音", action: #selector(showMainWindow)))
        menu.addItem(row("退出小豹录音", action: #selector(quit)))
    }

    private func row(_ title: String, action: Selector? = nil, enabled: Bool = true) -> NSMenuItem {
        let row = NSMenuItem(title: title, action: action, keyEquivalent: "")
        row.target = self
        row.isEnabled = action != nil && enabled
        return row
    }

    private func updateStatus() {
        let recording = model.userRecordingPresentation
        let merging = workspace.localMergeActive && recording.menuBarSymbol == "mic"
        let symbol = merging ? "arrow.down.circle" : recording.menuBarSymbol
        let status = merging ? "正在合并完整音频" : recording.status
        let statusText = recording.menuBarIsRecording ? "\(status) · \(model.continuousElapsedText)" : status
        if recordingStatus?.title != statusText { recordingStatus?.title = statusText }
        guard let button = item.button, button.toolTip != "小豹录音 · \(status)" else { return }
        let base = NSImage(systemSymbolName: symbol, accessibilityDescription: "小豹录音")
        let image = recording.menuBarIsRecording
            ? base?.withSymbolConfiguration(.init(paletteColors: [.systemRed, .labelColor]))
            : base
        image?.isTemplate = !recording.menuBarIsRecording
        button.image = image
        button.toolTip = "小豹录音 · \(status)"
        button.setAccessibilityLabel("小豹录音")
        button.setAccessibilityValue(status)
    }

    @objc private func connect() {
        guard !model.isRunning, !hasActiveRecording else { return }
        model.start()
    }

    @objc private func stop() {
        model.stopRecording()
    }

    @objc private func confirmStart() {
        guard canStart else { return }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "开始录音？"
        alert.informativeText = model.recordingConsentMessage
        alert.addButton(withTitle: "开始录音")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn, canStart else { return }
        model.startUserRecording()
    }

    @objc private func openLatest() {
        model.selectedPage = .library
        workspace.openLatestRecording(root: model.continuousFolder ?? model.defaultRecordingRoot)
        showMainWindow()
    }

    @objc private func quit() {
        NSApp.activate()
        if hasActiveRecording && model.continuousSession?.stopRequested != true && !model.audioStopping {
            let alert = NSAlert()
            alert.messageText = "停止录音并退出？"
            alert.informativeText = "小豹录音会先结束录音并保存，再退出。"
            alert.addButton(withTitle: "继续录音")
            alert.addButton(withTitle: "停止并退出")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        NSApp.terminate(nil)
    }

    @objc private func showMainWindow() {
        openWindow()
        NSApp.activate()
    }
}
