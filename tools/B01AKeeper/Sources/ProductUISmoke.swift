import AppKit
import Darwin
import SwiftUI
import KeeperCore

/// A layout-only marker in our own window; never uses Accessibility or screen capture.
@MainActor
private struct ProductLayoutProbe: NSViewRepresentable {
    let name: String

    final class Marker: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView {
        let view = Marker()
        view.identifier = NSUserInterfaceItemIdentifier(name)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.identifier = NSUserInterfaceItemIdentifier(name)
    }
}

extension View {
    /// No native marker, text, hit region, or layout change in ordinary product use.
    @ViewBuilder
    func productLayoutProbe(_ id: String) -> some View {
        if CommandLine.arguments.contains("--smoke-test") {
            self.background(ProductLayoutProbe(name: id).allowsHitTesting(false))
        } else {
            self
        }
    }
}

/// Retained by its queued main-run-loop steps until completion. Never drives hardware controls.
@MainActor
final class ProductUISmoke {
    private let model: KeeperModel
    private let workspace:SessionWorkspaceModel
    private let arguments = CommandLine.arguments
    private let pages: [KeeperPage] = [.recording, .library, .overview, .settings, .recording, .library, .settings, .recording]
    private var window: NSWindow?
    private var baselineHeader: NSRect?
    private var baselineNavigation: NSRect?
    private var layoutDirectory: URL?
    private var screenshot: URL?
    private var cycle = false
    private var settingsScrolls = 0

    private init(model: KeeperModel,workspace:SessionWorkspaceModel) { self.model = model;self.workspace=workspace }

    static func run(model: KeeperModel,workspace:SessionWorkspaceModel) {
        let runner = ProductUISmoke(model:model,workspace:workspace)
        do {
            try runner.configure()
            runner.later(1.5) { runner.begin() }
        } catch {
            runner.fail(error, code: 2)
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private func option(_ flag: String) throws -> String? {
        guard let index = arguments.firstIndex(of: flag) else { return nil }
        guard arguments.indices.contains(index + 1), !arguments[index + 1].hasPrefix("--") else {
            throw Failure("missing value for \(flag)")
        }
        return arguments[index + 1]
    }

    private func configure() throws {
        cycle = arguments.contains("--smoke-cycle-tabs")
        if let path = try option("--screenshot") { screenshot = URL(fileURLWithPath: path) }
        if let name = try option("--tab") {
            guard let page = KeeperPage(rawValue: name) else { throw Failure("unknown product tab") }
            model.selectedPage = page
        }
        if let size = try option("--smoke-window-size"), !["small", "large"].contains(size) {
            throw Failure("--smoke-window-size must be small or large")
        }
        if let path = try option("--smoke-layout-dir") {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700,
                  try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty else {
                throw Failure("layout directory must already exist, be empty, non-symlink, and mode 0700")
            }
            layoutDirectory = url
        }
    }

    private func later(_ delay: Double = 0.35, _ action: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { action() }
    }

    private func begin() {
        do {
            try requireIdle()
            guard let ownWindow = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else {
                throw Failure("no visible application window")
            }
            window = ownWindow
            if let size = try option("--smoke-window-size") {
                ownWindow.setContentSize(size == "small" ? NSSize(width: 880, height: 660) : NSSize(width: 980, height: 780))
            }
            if arguments.contains("--smoke-library-selection") || arguments.contains("--smoke-busy-navigation") {
                LibrarySelectionSmoke.run(model:model,workspace:workspace,window:ownWindow);return
            }
            if cycle { step(0) } else {
                later { self.singlePage() }
            }
        } catch { fail(error) }
    }

    private func requireIdle() throws {
        guard !model.isRunning, !model.isConnected, model.heartbeatCount == 0,
              !model.isRecording, !model.stopInProgress, !model.continuousActive,
              !model.continuousSaving, model.continuousSession == nil,
              model.audioReceiver == nil, model.audioToken == nil,
              model.decoderProcess == nil else { throw Failure("defaultIdle=false: hardware/audio activity detected") }
    }

    private func content() throws -> NSView {
        guard let window = window, window.isVisible, let view = window.contentView else {
            throw Failure("original window no longer visible")
        }
        view.layoutSubtreeIfNeeded()
        return view
    }

    private func markers(_ id: String, in view: NSView) -> [NSView] {
        (view.identifier?.rawValue == id ? [view] : []) + view.subviews.flatMap { markers(id, in: $0) }
    }

    private func marker(_ id: String, in root: NSView) throws -> NSView {
        let matches = markers(id, in: root).filter { !$0.isHiddenOrHasHiddenAncestor && $0.window === window }
        guard matches.count == 1, let view = matches.first else {
            throw Failure("expected one live layout probe: \(id), found \(matches.count)")
        }
        return view
    }

    /// Intersect the actual NSView visibleRect with every enclosing native scroll clip.
    private func visibleFrame(_ view: NSView, in root: NSView) -> NSRect {
        var visible = view.convert(view.visibleRect, to: root).intersection(root.bounds)
        var ancestor: NSView? = view
        while let current = ancestor {
            if let clip = current as? NSClipView {
                visible = visible.intersection(clip.convert(clip.bounds, to: root))
            }
            ancestor = current.superview
        }
        return visible
    }

    private func validate(_ view: NSView, in root: NSView, name: String) throws -> NSRect {
        let frame = view.convert(view.bounds, to: root)
        let visible = visibleFrame(view, in: root)
        guard view.bounds.width > 0, view.bounds.height > 0,
              !visible.isNull, visible.width > 0, visible.height > 0,
              visible.width >= frame.width - 1, visible.height >= frame.height - 1 else {
            throw Failure("\(name) not fully in visible viewport: frame=\(frame) visible=\(visible)")
        }
        return frame
    }

    private func stable(_ current: NSRect, baseline: NSRect?, name: String) throws {
        guard let baseline = baseline else { return }
        guard abs(current.minX - baseline.minX) <= 1, abs(current.minY - baseline.minY) <= 1,
              abs(current.width - baseline.width) <= 1, abs(current.height - baseline.height) <= 1 else {
            throw Failure("\(name) geometry changed: \(baseline) -> \(current)")
        }
    }

    private func inspect(page: KeeperPage) throws -> [String: Any] {
        try requireIdle()
        guard model.selectedPage == page else { throw Failure("model page changed unexpectedly") }
        let root = try content()
        let header = try validate(marker("product-header", in: root), in: root, name: "header")
        let nav = try validate(marker("product-navigation", in: root), in: root, name: "navigation")
        let heading = try marker("product-page-\(page.rawValue)", in: root)
        let headingFrame = try validate(heading, in: root, name: "\(page.rawValue) heading")
        try stable(header, baseline: baselineHeader, name: "header")
        try stable(nav, baseline: baselineNavigation, name: "navigation")
        if baselineHeader == nil { baselineHeader = header; baselineNavigation = nav }
        if page == .recording {
            _ = try validate(marker("product-recording-timer", in: root), in: root, name: "recording timer")
            _ = try validate(marker("product-recording-action", in: root), in: root, name: "recording primary action")
        }
        return ["recordingControlsVisible": page == .recording,
                "page": page.rawValue, "headingFrame": rect(headingFrame),
                "headingVisibleRect": rect(visibleFrame(heading, in: root)),
                "headerFrame": rect(header), "navigationFrame": rect(nav),
                "contentBounds": rect(root.bounds), "defaultIdle": true,
                "headingVisible": true, "geometryStable": true, "heartbeatCount": 0]
    }

    private func rect(_ value: NSRect) -> [String: Double] {
        ["x": Double(value.minX), "y": Double(value.minY), "width": Double(value.width), "height": Double(value.height)]
    }

    private func step(_ index: Int) {
        guard index < pages.count else { finish(); return }
        model.selectedPage = pages[index]
        later {
            do {
                let metrics = try self.inspect(page: self.pages[index])
                try self.saveStep(String(format: "%02d-%@", index, self.pages[index].rawValue), metrics: metrics)
                if self.pages[index] == .settings {
                    try self.scrollSettings(index: index)
                } else { self.step(index + 1) }
            } catch { self.fail(error) }
        }
    }

    private func scrollSettings(index: Int) throws {
        let root = try content()
        let heading = try marker("product-page-settings", in: root)
        guard let scroll = heading.enclosingScrollView, let document = scroll.documentView else {
            throw Failure("settings heading has no native scroll viewport")
        }
        let clip = scroll.contentView
        let before = clip.bounds.origin
        let bottomY = document.isFlipped ? max(document.bounds.minY, document.bounds.maxY - clip.bounds.height) : document.bounds.minY
        clip.scroll(to: NSPoint(x: before.x, y: bottomY))
        scroll.reflectScrolledClipView(clip)
        later {
            do {
                try self.requireIdle()
                guard abs(clip.bounds.origin.y - before.y) > 1 else {
                    throw Failure("settings did not scroll; cannot prove scrolled-settings return regression")
                }
                self.settingsScrolls += 1
                try self.saveStep(String(format: "%02d-settings-bottom", index), metrics: [
                    "page": "settings", "scrolledToBottom": true,
                    "clipBounds": self.rect(clip.bounds), "documentBounds": self.rect(document.bounds),
                    "headingVisibleRect": self.rect(self.visibleFrame(heading, in: root)), "defaultIdle": true
                ])
                self.step(index + 1)
            } catch { self.fail(error) }
        }
    }

    private func png() throws -> Data {
        let view = try content()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw Failure("own-window bitmap unavailable")
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw Failure("own-window PNG encoding failed")
        }
        return data
    }

    private func saveStep(_ name: String, metrics: [String: Any]) throws {
        guard let directory = layoutDirectory else { return }
        do {
            try png().write(to: directory.appendingPathComponent(name + ".png"), options: .withoutOverwriting)
            try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent(name + ".json"), options: .withoutOverwriting)
        } catch { fail(error, code: 2) }
    }

    private func singlePage() {
        do {
            let metrics = try inspect(page: model.selectedPage)
            try saveStep("00-\(model.selectedPage.rawValue)", metrics: metrics)
            finish()
        } catch { fail(error) }
    }

    private func finish() {
        do {
            try requireIdle()
            if cycle {
                guard settingsScrolls == 2, model.selectedPage == .recording else {
                    throw Failure("incomplete tab cycle")
                }
                _ = try inspect(page: .recording)
            }
            if let screenshot = screenshot {
                do { try png().write(to: screenshot, options: .withoutOverwriting) }
                catch { fail(error, code: 2) }
            }
            print("GUI_SMOKE_PASSED defaultIdle=true heartbeatCount=0 windowVisible=true")
            if cycle {
                print("GUI_TAB_CYCLE_PASSED pages=4 cycles=2 steps=7 settingsScrolled=2 recordingVisible=true geometryStable=true defaultIdle=true")
            }
            fflush(stdout)
            NSApp.terminate(nil)
        } catch { fail(error) }
    }

    private func fail(_ error: Error, code: Int32 = 1) -> Never {
        print("GUI_SMOKE_FAILED error=\(error)")
        fflush(stdout)
        exit(code)
    }
}
