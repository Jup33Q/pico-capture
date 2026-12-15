import CoreGraphics
import Foundation

// picocap — 在 PICO 串流开启时，从 Mac 端截取 PICO 串流窗口（或兜底走 pico-cli 直抓设备）。
//
// 用法：
//   picocap windows [--owner 子串]              列出屏幕窗口（--owner 过滤进程名）
//   picocap capture [--owner 子串] [--window-id N] [--out 文件] [--device]
//   picocap watch [--interval 秒] [--owner 子串] [--outdir 目录] [--max 次数]
//
// 默认在 PICO Connect / 串流助手 等窗口里选最大者截取；--device 改为调用 pico-cli 直接抓设备画面。

func argFlag(_ name: String) -> Bool { CommandLine.arguments.contains(name) }

func argValue(_ name: String) -> String? {
    guard let idx = CommandLine.arguments.firstIndex(of: name),
          idx + 1 < CommandLine.arguments.count else { return nil }
    return CommandLine.arguments[idx + 1]
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

func printHelp() {
    print("""
    picocap — PICO 串流窗口截屏工具

    命令：
      windows [--owner 子串]                 列出屏幕上的普通窗口
      capture [选项]                         截取一张 PICO 串流窗口画面
      watch   [选项]                         循环截屏直到 Ctrl-C

    capture/watch 选项：
      --owner 子串        按进程名过滤窗口（如 "PICO Connect"）
      --window-id N       直接指定窗口号
      --out 文件          输出文件
      --outdir 目录       watch 模式输出目录（默认 ~/Desktop/PicoCaptures）
      --interval 秒       watch 模式间隔（默认 1.0）
      --max 次数          watch 模式最多截几张（默认无限）
      --device            不用窗口截屏，改调 pico-cli 直接抓已连接设备画面

    示例：
      picocap windows --owner PICO
      picocap capture --out ~/Desktop/pico.png
      picocap watch --interval 0.5 --max 10
      picocap capture --device
    """)
}

func resolveOutURL(explicit: String?) -> URL {
    if let explicit, !explicit.isEmpty {
        let url = URL(fileURLWithPath: (explicit as NSString).expandingTildeInPath)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }
    return WindowCapture.defaultOutDir()
        .appendingPathComponent("pico-\(WindowCapture.timestampFormatter().string(from: Date())).png")
}

func captureOnce(windowID: CGWindowID?, owner: String?, outURL: URL) async throws {
    var target = windowID
    if target == nil {
        guard let win = WindowFinder.bestMatch(owner: owner) else {
            fail("未找到 PICO 串流窗口。请确认串流助手已打开并显示画面，或用 --owner / --window-id 指定。")
        }
        target = win.number
    }
    let img = try await WindowCapture.oneShotImage(windowID: target!)
    try WindowCapture.savePNG(img, to: outURL)
    print("已截取窗口 #\(target!) → \(outURL.path)")
}

func run() async throws {
    let command = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "help"

    switch command {
    case "windows":
        let owner = argValue("--owner")
        let wins = WindowFinder.onScreenWindows().filter {
            guard let owner, !owner.isEmpty else { return true }
            return $0.owner.localizedCaseInsensitiveContains(owner)
        }
        if wins.isEmpty {
            print("（没有匹配的窗口）")
            return
        }
        for w in wins {
            print("#\(w.number)\t\(w.owner)\t\(w.title.isEmpty ? "-" : w.title)\t\(w.sizeText)")
        }

    case "capture":
        if argFlag("--device") {
            let out = resolveOutURL(explicit: argValue("--out"))
            try DeviceCapture.screenshot(to: out)
            print("已截取设备画面 → \(out.path)")
            return
        }
        let owner = argValue("--owner")
        let windowID: CGWindowID? = argValue("--window-id").flatMap { CGWindowID($0) }
        try await captureOnce(windowID: windowID, owner: owner, outURL: resolveOutURL(explicit: argValue("--out")))

    case "watch":
        let owner = argValue("--owner")
        let interval = Double(argValue("--interval") ?? "1.0") ?? 1.0
        let maxCount = Int(argValue("--max") ?? "") ?? .max
        let dir = argValue("--outdir").map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
        } ?? WindowCapture.defaultOutDir()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var count = 0
        while count < maxCount {
            do {
                let out = dir.appendingPathComponent("pico-\(WindowCapture.timestampFormatter().string(from: Date())).png")
                try await captureOnce(windowID: nil, owner: owner, outURL: out)
                count += 1
            } catch {
                print("第 \(count + 1) 次截屏失败：\(error.localizedDescription)")
            }
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }

    default:
        printHelp()
    }
}

do {
    try await run()
} catch {
    fail("错误：\(error.localizedDescription)")
}