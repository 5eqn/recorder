import AppKit
import ScreenCaptureKit
import AVFoundation

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum Mode: String, Codable, CaseIterable {
    case screen = "全屏", window = "窗口", region = "区域"
}

struct WindowChoice: Codable, Equatable {
    var id: CGWindowID
    var pid: pid_t
    var bundle, app, title: String
    var label: String { title.isEmpty ? "\(app) · #\(id)" : "\(app) · \(title)" }

    init(_ window: SCWindow) {
        id = window.windowID
        pid = window.owningApplication?.processID ?? -1
        bundle = window.owningApplication?.bundleIdentifier ?? ""
        app = window.owningApplication?.applicationName ?? ""
        title = window.title ?? ""
    }

    func resolve(in choices: [WindowChoice]) -> WindowChoice? {
        let sameApp = choices.filter { $0.bundle == bundle && $0.app == app }
        if let live = sameApp.first(where: { $0.id == id && $0.pid == pid }) { return live }
        let matches = sameApp.filter { $0.title == title }
        return !title.isEmpty && matches.count == 1 ? matches.first : nil
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
    }

    var identifier: String {
        if let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() {
            return CFUUIDCreateString(nil, uuid) as String
        }
        return String(displayID)
    }
}

struct Preferences: Codable {
    var mode = Mode.screen
    var screen: String?
    var window: WindowChoice?
    var regions: [String: CGRect] = [:]
    var fps = 60
    var quality = 50
    var audio = true
    var directory = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("轻录", isDirectory: true)

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: "capture"),
              let saved = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return saved
    }

    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "capture")
    }

    func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    static func dimensions(_ size: CGSize, scale: CGFloat) -> (Int, Int) {
        let factor = min(scale, 1920 / max(size.width, size.height), 1080 / min(size.width, size.height))
        func even(_ n: CGFloat) -> Int { max(2, Int((n * factor / 2).rounded()) * 2) }
        return (even(size.width), even(size.height))
    }
}

struct Source {
    let filter: SCContentFilter
    let config: SCStreamConfiguration

    static func content() async throws -> SCShareableContent {
        do {
            return try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            if !CGPreflightScreenCaptureAccess() {
                throw Failure("请在「系统设置 → 隐私与安全性 → 屏幕与系统录音」中允许轻录，然后重新打开应用。")
            }
            throw error
        }
    }

    static func windows(_ content: SCShareableContent) -> [SCWindow] {
        content.windows.filter {
            $0.windowLayer == 0 && $0.isOnScreen && $0.owningApplication != nil &&
            $0.owningApplication?.processID != getpid() && $0.frame.width >= 32 && $0.frame.height >= 32
        }
    }

    @MainActor
    static func prepare(_ p: Preferences) async throws -> Source {
        let content = try await content()
        let filter: SCContentFilter
        let config = SCStreamConfiguration()
        let size: CGSize
        if p.mode == .window {
            let available = windows(content)
            guard let choice = p.window?.resolve(in: available.map(WindowChoice.init)),
                  let window = available.first(where: { $0.windowID == choice.id }) else {
                throw Failure("找不到已选窗口，请恢复窗口或重新选择。")
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            config.ignoreShadowsSingleWindow = true
            size = window.frame.size
        } else {
            guard let screen = NSScreen.screens.first(where: { $0.identifier == p.screen }),
                  let display = content.displays.first(where: { $0.displayID == screen.displayID }) else {
                throw Failure("显示器已断开，请重新选择。")
            }
            let own = content.applications.filter { $0.processID == getpid() }
            filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            if p.mode == .region {
                guard let rect = p.regions[screen.identifier],
                      CGRect(origin: .zero, size: screen.frame.size).contains(rect) else {
                    throw Failure("请在当前显示器上重新框选区域。")
                }
                config.sourceRect = rect
                size = rect.size
            } else {
                size = screen.frame.size
            }
        }
        (config.width, config.height) = Preferences.dimensions(size, scale: CGFloat(filter.pointPixelScale))
        config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(p.fps))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        config.colorSpaceName = CGColorSpace.itur_709
        config.showsCursor = true
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.queueDepth = 5
        config.capturesAudio = p.audio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        return Source(filter: filter, config: config)
    }
}

func check(_ code: Int32) throws {
    guard code < 0 else { return }
    var message = [CChar](repeating: 0, count: 256)
    encoder_message(code, &message, message.count)
    throw Failure("录制失败 · " + String(cString: message))
}

enum Remux {
    static func run(_ mkv: URL) throws -> URL {
        let output = mkv.deletingPathExtension().appendingPathExtension("mp4")
        let temp = output.deletingLastPathComponent().appendingPathComponent(".\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: temp) }
        let task = Process()
        guard let path = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }) else { throw Failure("找不到 FFmpeg。请通过 Homebrew 安装 ffmpeg。") }
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = ["-nostdin", "-v", "error", "-xerror", "-n", "-i", mkv.path,
                          "-map", "0:v:0", "-map", "0:a?", "-c", "copy", "-movflags", "+faststart", temp.path]
        let errors = Pipe()
        task.standardError = errors
        try task.run()
        let log = errors.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw Failure(String(decoding: log.suffix(500), as: UTF8.self))
        }
        try FileManager.default.moveItem(at: temp, to: output)
        return output
    }
}

final class Recording: NSObject, SCStreamOutput, SCStreamDelegate {
    let mkv: URL
    let prefs: Preferences
    let queue = DispatchQueue(label: "recorder.writer", qos: .userInitiated)
    private var stream: SCStream?
    private var encoder: OpaquePointer?
    private var timer: DispatchSourceTimer?
    private var origin: Double?
    private var failure: Error?
    private var startedAt = 0.0
    var interrupted: ((Error) -> Void)?
    private var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    init(_ preferences: Preferences) throws {
        prefs = preferences
        try preferences.ensureDirectory()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stem = formatter.string(from: Date())
        var name = stem
        var i = 1
        while ["mkv", "mp4"].contains(where: {
            FileManager.default.fileExists(atPath: preferences.directory.appendingPathComponent(name + "." + $0).path)
        }) {
            i += 1
            name = "\(stem) (\(i))"
        }
        mkv = preferences.directory.appendingPathComponent(name + ".mkv")
    }

    deinit {
        timer?.cancel()
        if let encoder { encoder_destroy(encoder) }
    }

    func start(_ source: Source) async throws -> Bool {
        let c = source.config
        let capture = SCStream(filter: source.filter, configuration: c, delegate: self)
        stream = capture
        try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if prefs.audio { try capture.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        var code: Int32 = 0
        guard let enc = encoder_create(mkv.path, Int32(c.width), Int32(c.height), Int32(prefs.fps),
                                       Int32(prefs.quality), prefs.audio, false, &code) else {
            try check(code)
            throw Failure("无法创建编码器。")
        }
        encoder = enc
        let hardware = encoder_hardware(enc)
        try await capture.startCapture()
        queue.sync {
            startedAt = now
            let ticker = DispatchSource.makeTimerSource(queue: queue)
            timer = ticker
            ticker.schedule(deadline: .now() + 0.2, repeating: 0.2)
            ticker.setEventHandler { [weak self] in self?.tick() }
            ticker.resume()
        }
        return hardware
    }

    private func tick() {
        guard let encoder, failure == nil else { return }
        guard let origin else {
            if now - startedAt > 5 { fail(Failure("未收到画面，请检查录屏权限和录制目标。")) }
            return
        }
        do {
            // Leave room for samples still in transit from ScreenCaptureKit.
            let elapsed = max(0, now - origin - 0.25)
            try check(encoder_advance(encoder, Int64(elapsed * Double(prefs.fps))))
            if prefs.audio {
                try check(encoder_audio(encoder, nil, nil, 0, 0, Int64(elapsed * 48000)))
            }
        } catch { fail(error) }
    }

    private func fail(_ error: Error) {
        guard failure == nil, encoder != nil else { return }
        failure = error
        interrupted?(error)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { self.fail(error) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sample.isValid, let encoder, failure == nil else { return }
        let pts = sample.presentationTimeStamp.seconds
        guard pts.isFinite else { return }
        do {
            switch type {
            case .screen:
                guard let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                                  as? [[SCStreamFrameInfo: Any]])?.first,
                      let status = info[.status] as? Int, status == SCFrameStatus.complete.rawValue,
                      let image = sample.imageBuffer else { return }
                if origin == nil { origin = pts }
                let index = Int64(((pts - origin!) * Double(prefs.fps)).rounded())
                try check(encoder_advance(encoder, index))
                try check(encoder_image(encoder, image))
                try check(encoder_advance(encoder, index + 1))
            case .audio:
                guard let origin else { return }
                try writeAudio(sample, to: encoder, at: Int64(((pts - origin) * 48000).rounded()))
            default: break
            }
        } catch { fail(error) }
    }

    private func writeAudio(_ sample: CMSampleBuffer, to enc: OpaquePointer, at start: Int64) throws {
        let invalid = Failure("系统音频格式异常，请关闭系统声音后重试。")
        guard let format = sample.formatDescription?.audioStreamBasicDescription,
              format.mSampleRate == 48000, format.mChannelsPerFrame == 2,
              format.mFormatID == kAudioFormatLinearPCM, format.mBitsPerChannel == 32,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { throw invalid }
        try sample.withAudioBufferList { list, _ in
            guard list.count == 1 || list.count == 2 else { throw invalid }
            let stride: Int32 = list.count == 1 ? 2 : 1
            let bytes = sample.numSamples * Int(stride) * MemoryLayout<Float>.size
            guard list.allSatisfy({ $0.mData != nil && $0.mDataByteSize >= bytes }) else { throw invalid }
            let left = list[0].mData!.assumingMemoryBound(to: Float.self)
            let right = list.count == 1 ? left + 1 : list[1].mData!.assumingMemoryBound(to: Float.self)
            try check(encoder_audio(enc, left, right, stride, Int32(sample.numSamples), start))
        }
    }

    func stop() async throws -> URL {
        let end = now
        try? await stream?.stopCapture()
        stream = nil
        try queue.sync {
            timer?.cancel()
            guard let enc = encoder else { throw Failure("尚未开始录制。") }
            defer {
                encoder_destroy(enc)
                encoder = nil
            }
            guard let origin else {
                throw failure ?? Failure("没有收到画面，未生成视频。")
            }
            if failure == nil {
                try check(encoder_advance(enc, max(1, Int64(((end - origin) * Double(prefs.fps)).rounded()))))
            }
            try check(encoder_finish(enc))
        }
        do { return try Remux.run(mkv) }
        catch { throw Failure("转封装失败，已保留 \(mkv.lastPathComponent)。\n\(error.localizedDescription)") }
    }
}
