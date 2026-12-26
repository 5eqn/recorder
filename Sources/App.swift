import SwiftUI
import AppKit

@main
struct Launcher {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = Controller()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

enum Phase: String {
    case idle = "开始录制", preparing = "准备录制…", recording = "停止录制", finishing = "正在保存…"
}

@MainActor
final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate, ObservableObject {
    @Published var prefs = Preferences.load() { didSet { prefs.save() } }
    @Published var phase = Phase.idle { didSet { updateStatus() } }
    @Published var settings = false
    @Published var windows = [WindowChoice]()
    @Published var screens = NSScreen.screens
    @Published var loading = false
    @Published var error: String?
    @Published var saved: URL?
    @Published var elapsed = "00:00"
    @Published var hardware = true
    @Published var dimensions = ""
    let shortcuts = Shortcuts()
    private var status: NSStatusItem!
    private var panel: NSWindow!
    private var selector: SelectionPanel?
    private var current: Recording?
    private var timer: Timer?
    private var interruption: Error?
    private var quitting = false

    var selected: NSScreen? { screens.first { $0.identifier == prefs.screen } }
    var region: CGRect? { prefs.regions[prefs.screen ?? ""] }
    var ready: Bool {
        switch prefs.mode {
        case .window: return prefs.window != nil
        case .region: return selected != nil && region != nil
        case .screen: return selected != nil
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if prefs.screen == nil { prefs.screen = screens.first?.identifier }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.target = self
        status.button?.action = #selector(togglePanel)
        updateStatus()
        panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 388, height: 328),
                         styleMask: [.titled, .closable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = "轻录"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: Dashboard(model: self, keys: shortcuts))
        panel.center()
        shortcuts.action = { [weak self] index in
            if index == 0 { self?.toggleRecording() } else { self?.openDirectory() }
        }
        show()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        screens = NSScreen.screens
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }

    func windowDidResignKey(_ notification: Notification) { shortcuts.cancel() }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if phase == .idle { return .terminateNow }
        quitting = true
        if phase == .recording { stop() }
        return .terminateLater
    }

    private func updateStatus() {
        let active = phase == .recording
        let symbol = active ? "record.circle.fill" : phase == .idle ? "record.circle" : "ellipsis.circle"
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: "轻录")
        status.button?.image = active ? icon?.withSymbolConfiguration(.init(paletteColors: [.systemRed])) : icon
        status.button?.title = active ? " " + elapsed : ""
        status.button?.toolTip = active ? "轻录 · 正在录制" : "轻录"
    }

    @objc private func togglePanel() {
        if panel.isVisible && panel.isKeyWindow { panel.orderOut(nil) } else { show() }
    }

    func show() {
        guard selector == nil else { return }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        if prefs.mode == .window && phase == .idle && CGPreflightScreenCaptureAccess() { refresh() }
    }

    func chooseMode(_ mode: Mode) {
        error = nil
        prefs.mode = mode
        if mode == .window { refresh() }
        if mode == .region && region == nil { selectRegion() }
    }

    func refresh() {
        guard !loading else { return }
        loading = true
        Task {
            defer { loading = false }
            do {
                let content = try await Source.content()
                windows = Source.windows(content).map(WindowChoice.init)
                if prefs.mode == .window {
                    error = windows.isEmpty ? "暂无可用窗口，请打开目标窗口后刷新。" : nil
                }
            } catch { if prefs.mode == .window { self.error = error.localizedDescription } }
        }
    }

    func selectRegion() {
        guard let screen = selected else { error = "请先选择显示器。"; return }
        panel.orderOut(nil)
        selector = SelectionPanel(screen: screen, previous: region) { [weak self] rect in
            guard let self else { return }
            if let rect { prefs.regions[screen.identifier] = rect }
            selector?.orderOut(nil)
            selector = nil
            show()
        }
        selector?.makeKeyAndOrderFront(nil)
    }

    func chooseDirectory() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.prompt = "选择目录"
        picker.directoryURL = prefs.directory
        picker.beginSheetModal(for: panel) { [weak self] result in
            if result == .OK, let url = picker.url { self?.prefs.directory = url }
        }
    }

    func openDirectory() {
        do {
            try prefs.ensureDirectory()
            if !NSWorkspace.shared.open(prefs.directory) { throw Failure("无法打开视频目录。") }
        } catch { self.error = error.localizedDescription; show() }
    }

    func toggleRecording() {
        guard selector == nil, panel.attachedSheet == nil, shortcuts.editing == nil else { return }
        if phase == .recording { stop(); return }
        guard phase == .idle else { return }
        settings = false
        guard ready else { show(); error = "请先选择录制目标。"; return }
        error = nil
        saved = nil
        interruption = nil
        elapsed = "00:00"
        phase = .preparing
        let snapshot = prefs
        panel.orderOut(nil)
        Task {
            do {
                let source = try await Source.prepare(snapshot)
                dimensions = "\(source.config.width) × \(source.config.height)"
                let job = try Recording(snapshot)
                current = job
                job.interrupted = { [weak self, weak job] reason in
                    Task { @MainActor in
                        guard let self, let job, self.current === job else { return }
                        self.interruption = reason
                        if self.phase == .recording { self.stop() }
                    }
                }
                hardware = try await job.start(source)
                phase = .recording
                let start = Date()
                timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        let t = max(0, Int(Date().timeIntervalSince(start)))
                        self.elapsed = String(format: "%02d:%02d", t / 60, t % 60)
                        self.updateStatus()
                    }
                }
                if quitting || interruption != nil { stop() }
            } catch { complete(error) }
        }
    }

    private func stop() {
        guard let job = current, phase == .recording else { return }
        timer?.invalidate()
        timer = nil
        phase = .finishing
        Task {
            do {
                saved = try await job.stop()
                complete(interruption)
            } catch { complete(error) }
        }
    }

    private func complete(_ failure: Error?) {
        current = nil
        phase = .idle
        error = failure?.localizedDescription
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
        else if failure != nil { show() }
    }
}
