import Foundation
import CoreVideo

@main
struct Integration {
    static func checkSettings() throws {
        var prefs = Preferences()
        prefs.mode = .region
        prefs.screen = "monitor-A"
        prefs.regions["monitor-A"] = CGRect(x: 31, y: 57, width: 525, height: 300)
        prefs.regions["monitor-B"] = CGRect(x: 10, y: 20, width: 400, height: 200)
        let data = try JSONEncoder().encode(prefs)
        let restored = try JSONDecoder().decode(Preferences.self, from: data)
        precondition(restored.mode == .region && restored.screen == prefs.screen)
        precondition(restored.regions == prefs.regions)

        let json = #"{"id":7,"pid":42,"app":"Demo","bundle":"local.demo","title":"Document"}"#
        let original = try JSONDecoder().decode(WindowChoice.self, from: Data(json.utf8))
        var reopened = original
        reopened.pid = 43
        reopened.id = 8
        var duplicate = reopened
        duplicate.id = 9
        precondition(original.resolve(in: [reopened]) == reopened)
        precondition(original.resolve(in: [reopened, duplicate]) == nil)
        precondition(original.resolve(in: [duplicate, original]) == original)
        duplicate.bundle = "other.demo"
        precondition(original.resolve(in: [duplicate]) == nil)
    }

    static func main() throws {
        try checkSettings()
        precondition(Preferences.dimensions(CGSize(width: 2560, height: 1440), scale: 2) == (1920, 1080))
        precondition(Preferences.dimensions(CGSize(width: 319, height: 181), scale: 1) == (320, 182))
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        for software in [true, false] {
            let name = software ? "silent" : "stereo"
            let url = dir.appendingPathComponent(name + ".mkv")
            let fps = software ? 30 : 60
            let w = software ? 320 : 1920
            let h = software ? 180 : 1080
            var code: Int32 = 0
            guard let enc = encoder_create(url.path, Int32(w), Int32(h), Int32(fps), 50, !software, software, &code)
            else { try check(code); fatalError("encoder") }
            defer { encoder_destroy(enc) }
            print(name, encoder_hardware(enc) ? "VideoToolbox" : "x264")
            var buffer: CVPixelBuffer?
            precondition(CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                             nil, &buffer) == kCVReturnSuccess)
            let image = buffer!
            for i in 0..<(fps * 3) {
                if i < fps {
                    CVPixelBufferLockBaseAddress(image, [])
                    for plane in 0...1 {
                        memset(CVPixelBufferGetBaseAddressOfPlane(image, plane), plane == 0 ? Int32(20 + i * 3) : 128,
                               CVPixelBufferGetBytesPerRowOfPlane(image, plane) * CVPixelBufferGetHeightOfPlane(image, plane))
                    }
                    CVPixelBufferUnlockBaseAddress(image, [])
                    try check(encoder_image(enc, image))
                }
                try check(encoder_advance(enc, Int64(i + 1)))
                if !software && i != fps {
                    let samples = (0..<800).map { Float(sin(Double(i * 800 + $0) * 0.05) * 0.2) }
                    try check(encoder_audio(enc, samples, samples, 1, 800, Int64(i * 800 - 50)))
                }
            }
            try check(encoder_finish(enc))
            let output = try Remux.run(url)
            precondition(FileManager.default.fileExists(atPath: output.path))
            do {
                _ = try Remux.run(url)
                fatalError("replaced existing MP4")
            } catch {}
        }
    }
}
