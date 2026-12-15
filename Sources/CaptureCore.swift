import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// 运行日志统一写 ~/Desktop/PicoCaptures/app.log（CLI 与 GUI 共用）。
func picoLog(_ message: String) {
    let url = WindowCapture.defaultOutDir().appendingPathComponent("app.log")
    let line = "\(Date().formatted(.iso8601)) \(message)\n"
    guard let data = line.data(using: .utf8) else { return }
    if FileManager.default.fileExists(atPath: url.path),
       let fh = try? FileHandle(forUpdating: url) {
        fh.seekToEndOfFile()
        fh.write(data)
        try? fh.close()
    } else {
        try? data.write(to: url)
    }
}

/// GUI 应用 PATH 极简，node 与 pico-cli 都要按绝对路径解析（CLI 与 GUI 共用）。
enum PicoToolchain {
    static let nodeCandidates = ["/usr/local/bin/node", "/opt/homebrew/bin/node", "/usr/bin/node"]
    static let cliCandidates = [
        NSHomeDirectory() + "/.npm-global/bin/pico-cli",
        "/usr/local/bin/pico-cli",
        "/opt/homebrew/bin/pico-cli",
        "/usr/bin/pico-cli",
    ]

    static func resolveNode() -> URL? {
        for c in nodeCandidates where FileManager.default.isExecutableFile(atPath: c) {
            return URL(fileURLWithPath: c)
        }
        let nvmRoot = NSHomeDirectory() + "/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmRoot) {
            for v in versions.sorted().reversed() {
                let p = "\(nvmRoot)/\(v)/bin/node"
                if FileManager.default.isExecutableFile(atPath: p) { return URL(fileURLWithPath: p) }
            }
        }
        return nil
    }

    static func resolveCli() -> URL? {
        for c in cliCandidates where FileManager.default.isExecutableFile(atPath: c) {
            return URL(fileURLWithPath: c)
        }
        return nil
    }
}

/// 一个屏幕窗口的描述信息。`id` 使用稳定的窗口号，可直接用于 SwiftUI 的 ForEach/Picker。
struct WindowInfo: Identifiable, Hashable {
    let number: CGWindowID
    let owner: String
    let title: String
    let bounds: CGRect
    let layer: Int

    var id: CGWindowID { number }
    var sizeText: String { "\(Int(bounds.width))x\(Int(bounds.height))" }
    var displayName: String { title.isEmpty ? owner : "\(owner) — \(title)" }
}

enum WindowFinder {
    /// 默认匹配 PICO 串流（PICO Connect / 串流助手）相关窗口。
    static let defaultOwnerMatchers = ["PICO Connect", "串流助手", "PICO Streaming", "PICO Connect Assistant"]

    static func onScreenWindows() -> [WindowInfo] {
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var result: [WindowInfo] = []
        for w in raw {
            let layer = (w[kCGWindowLayer as String] as? Int) ?? -1
            guard layer == 0 else { continue }
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let rect = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            guard rect.width > 8, rect.height > 8 else { continue }
            result.append(WindowInfo(
                number: (w[kCGWindowNumber as String] as? CGWindowID) ?? 0,
                owner: w[kCGWindowOwnerName as String] as? String ?? "",
                title: w[kCGWindowName as String] as? String ?? "",
                bounds: rect,
                layer: layer))
        }
        // 大窗口优先，串流主画面通常远大于控制条/小窗。
        return result.sorted { ($0.bounds.width * $0.bounds.height) > ($1.bounds.width * $1.bounds.height) }
    }

    static func picoWindows(matchers: [String] = defaultOwnerMatchers) -> [WindowInfo] {
        onScreenWindows().filter { info in
            matchers.contains { !$0.isEmpty && info.owner.localizedCaseInsensitiveContains($0) }
        }
    }

    /// 找到最合适的串流窗口：指定 owner 时在该进程窗口里选最大的，否则在默认 PICO 匹配里选最大的。
    static func bestMatch(owner: String? = nil, matchers: [String] = defaultOwnerMatchers) -> WindowInfo? {
        let pool: [WindowInfo]
        if let owner, !owner.isEmpty {
            pool = onScreenWindows().filter { $0.owner.localizedCaseInsensitiveContains(owner) }
        } else {
            pool = picoWindows(matchers: matchers)
        }
        return pool.max { ($0.bounds.width * $0.bounds.height) < ($1.bounds.width * $1.bounds.height) }
    }
}

enum WindowCaptureError: LocalizedError {
    case captureFailed(String)
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .captureFailed(let reason):
            return "窗口截屏失败：\(reason)。若提示权限问题，请在「系统设置 → 隐私与安全性 → 屏幕录制」中授权。"
        case .writeFailed:
            return "PNG 写入失败。"
        }
    }
}

enum WindowCapture {
    /// ScreenCaptureKit 单帧截取：找到指定窗口并抓一张 CGImage。
    static func oneShotImage(windowID: CGWindowID) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let shared = content.windows.first(where: { $0.windowID == windowID }) else {
            throw WindowCaptureError.captureFailed("窗口 #\(windowID) 不在可共享窗口列表中（可能已关闭）")
        }
        let filter = SCContentFilter(desktopIndependentWindow: shared)
        let config = SCStreamConfiguration()
        config.width = Int(shared.frame.width)
        config.height = Int(shared.frame.height)
        config.captureResolution = .best
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw WindowCaptureError.captureFailed(String(describing: error))
        }
    }

    @discardableResult
    static func savePNG(_ image: CGImage, to url: URL) throws -> URL {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw WindowCaptureError.writeFailed
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw WindowCaptureError.writeFailed }
        return url
    }

    static func timestampFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }

    static func defaultOutDir() -> URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop", isDirectory: true)
            .appendingPathComponent("PicoCaptures", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// 基于 SCStream 的窗口持续捕获，用于 SwiftUI 实时预览；保留最近一帧供「截屏」保存。
final class WindowStreamCapturer: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let ciContext = CIContext()
    private let lock = NSLock()
    private var _latest: CGImage?

    var onFrame: ((CGImage) -> Void)?
    var onError: ((String) -> Void)?

    var latest: CGImage? {
        lock.lock()
        defer { lock.unlock() }
        return _latest
    }

    func start(windowID: CGWindowID) {
        Task { await configure(windowID: windowID) }
    }

    func stop() {
        Task { await stopCapture() }
    }

    private func configure(windowID: CGWindowID) async {
        await stopCapture()
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let shared = content.windows.first(where: { $0.windowID == windowID }) else {
                onError?("窗口 #\(windowID) 已不可用")
                return
            }
            let filter = SCContentFilter(desktopIndependentWindow: shared)
            let config = SCStreamConfiguration()
            config.width = Int(shared.frame.width)
            config.height = Int(shared.frame.height)
            config.minimumFrameInterval = CMTime(value: 1, timescale: 10)
            let newStream = SCStream(filter: filter, configuration: config, delegate: self)
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue.global(qos: .userInitiated))
            try await newStream.startCapture()
            stream = newStream
        } catch {
            onError?("启动窗口捕获失败：\(error.localizedDescription)")
        }
    }

    private func stopCapture() async {
        guard let s = stream else { return }
        stream = nil
        try? await s.stopCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pixelBuffer = buffer.imageBuffer else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cg = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
        lock.lock()
        _latest = cg
        lock.unlock()
        onFrame?(cg)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onError?("窗口捕获中断：\(error.localizedDescription)")
    }
}

/// 通过 pico-cli 直接从已连接（串流中的）PICO 设备抓取一帧，作为窗口方案的兜底。
enum DeviceCapture {
    static func screenshot(to url: URL) throws {
        let proc = Process()
        if let node = PicoToolchain.resolveNode() {
            guard let cli = PicoToolchain.resolveCli() else {
                throw NSError(domain: "DeviceCapture", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "找不到 pico-cli，请确认已 npm 全局安装"])
            }
            proc.executableURL = node
            proc.arguments = [cli.path, "capture", "screenshot", "--out", url.path]
        } else {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = ["pico-cli", "capture", "screenshot", "--out", url.path]
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        proc.environment = env
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        picoLog("device capture: \(url.lastPathComponent)")
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
              FileManager.default.fileExists(atPath: url.path) else {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw NSError(domain: "DeviceCapture", code: Int(proc.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "pico-cli 截屏失败：\(msg.trimmingCharacters(in: .whitespacesAndNewlines))"])
        }
    }
}
