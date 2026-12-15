import SwiftUI
import AppKit
import CoreGraphics

// PicoCap — SwiftUI 版 PICO 串流截屏工具。
// 实时预览 PICO Connect（串流助手）窗口画面，一键/连拍保存 PNG 到 ~/Desktop/PicoCaptures。
// 代码遵循 swiftui-specialist 技能：@Observable 模型、窗口号作稳定 id、视图按职责拆分、无 AnyView。

@Observable
@MainActor
final class CaptureModel {
    var windows: [WindowInfo] = []
    var selectedWindowID: CGWindowID?
    var previewImage: NSImage?
    var statusText = "正在初始化…" {
        didSet { if oldValue != statusText { log("status: \(statusText)") } }
    }
    var hasPermission = CGPreflightScreenCaptureAccess()
    /// 请求被用户明确拒绝后置位：之后不再弹系统提示，改为引导去系统设置。
    var deniedAfterRequest = false
    var isLoopRunning = false

    private let capturer = WindowStreamCapturer()
    private var windowRefreshTimer: Timer?
    private var loopTimer: Timer?
    private var started = false
    private var lastWindowNote: String?

    /// 同一状态周期性重复时只记一次，避免 app.log 被轮询日志刷爆。
    private func logWindowNote(_ note: String) {
        guard note != lastWindowNote else { return }
        lastWindowNote = note
        log("refreshWindows: \(note)")
    }

    func start() {
        // .onAppear 在 TabView 切回时会重复触发；旧实现每次都新建 Timer，造成重复刷新与日志噪音。
        guard !started else { return }
        started = true
        log("start: hasPermission=\(CGPreflightScreenCaptureAccess())")
        capturer.onFrame = { [weak self] cg in
            let image = NSImage(cgImage: cg, size: .zero)
            DispatchQueue.main.async { self?.previewImage = image }
        }
        capturer.onError = { [weak self] message in
            DispatchQueue.main.async { self?.statusText = message }
        }
        refreshWindows()
        windowRefreshTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshWindows()
                self?.recheckPermission()
            }
        }
    }

    /// 周期性检查屏幕录制授权状态：用户在系统设置里补授权后，自动重启窗口捕获。
    private func recheckPermission() {
        let now = CGPreflightScreenCaptureAccess()
        guard now != hasPermission else { return }
        hasPermission = now
        if now {
            statusText = "屏幕录制权限已生效，正在重新捕获…"
            restartCapturer()
        }
    }

    func refreshWindows() {
        let wins = WindowFinder.onScreenWindows()
        windows = wins
        let stillPresent = selectedWindowID.flatMap { id in wins.contains { $0.id == id } } ?? false
        if stillPresent { return }
        if let pico = WindowFinder.bestMatch() {
            selectedWindowID = pico.id
            logWindowNote("自动选中 PICO 窗口 #\(pico.id)")
        } else if selectedWindowID != nil {
            // 之前选的窗口已消失且没有 PICO 串流窗口：不再随机抓一个窗口兜底。
            logWindowNote("窗口已消失且未找到 PICO 串流窗口，停止捕获")
            selectedWindowID = nil
            statusText = "PICO 串流窗口已关闭；未找到其他 PICO 窗口（可手动选窗口）"
        } else {
            logWindowNote("未找到 PICO 串流窗口，等待打开或手动选择")
            statusText = "未找到 PICO 串流窗口：请打开 PICO Connect / 串流助手，或在上方手动选择窗口"
        }
        restartCapturer()
    }

    func select(_ id: CGWindowID?) {
        selectedWindowID = id
        restartCapturer()
        previewImage = nil
        statusText = id == nil ? "未选择窗口" : "正在捕获窗口 #\(id!)…"
    }

    private func restartCapturer() {
        if let id = selectedWindowID {
            log("restartCapturer: window=\(id)")
            capturer.start(windowID: id)
        } else {
            // 无窗口是周期性轮询的常态（未开串流），静默停止，避免刷爆 app.log。
            capturer.stop()
        }
    }

    func requestPermission() {
        hasPermission = CGRequestScreenCaptureAccess()
        if hasPermission {
            statusText = "已获屏幕录制权限"
            restartCapturer()
        } else {
            deniedAfterRequest = true
            statusText = "屏幕录制未授权：请在系统设置中打开 PicoCap 开关后重启应用"
        }
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// TCC 授权对已运行进程不生效，提供一个干净的自重启入口（open -n 新实例后退出旧实例）。
    func restartApp() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-n", Bundle.main.bundlePath]
        try? proc.run()
        NSApp.terminate(nil)
    }

    /// 降级能力：无屏幕录制权限时仍可经 pico-cli 直抓设备画面。
    func captureViaDevice() {
        statusText = "正在经 pico-cli 直抓设备画面…"
        let out = WindowCapture.defaultOutDir()
            .appendingPathComponent("device-shot-\(WindowCapture.timestampFormatter().string(from: Date())).png")
        DispatchQueue.global().async {
            do {
                try DeviceCapture.screenshot(to: out)
                DispatchQueue.main.async { self.statusText = "已保存设备截图 \(out.lastPathComponent)" }
            } catch {
                DispatchQueue.main.async { self.statusText = "设备直抓失败：\(error.localizedDescription)" }
            }
        }
    }

    func toggleLoop() {
        if isLoopRunning {
            loopTimer?.invalidate()
            loopTimer = nil
            isLoopRunning = false
            statusText = "已停止连拍"
        } else {
            loopTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    _ = self?.saveFrame()
                }
            }
            isLoopRunning = true
            statusText = "连拍中（每 1 秒一张）…"
        }
    }

    @discardableResult
    func saveFrame() -> URL? {
        guard let cg = capturer.latest else {
            statusText = "截屏失败：还没有捕获到画面（需要屏幕录制权限，且窗口已打开）"
            return nil
        }
        let url = WindowCapture.defaultOutDir()
            .appendingPathComponent("pico-\(WindowCapture.timestampFormatter().string(from: Date())).png")
        do {
            try WindowCapture.savePNG(cg, to: url)
            statusText = "已保存 \(url.lastPathComponent)"
            return url
        } catch {
            statusText = "保存失败：\(error.localizedDescription)"
            return nil
        }
    }

    func openCapturesFolder() {
        NSWorkspace.shared.open(WindowCapture.defaultOutDir())
    }

    private func log(_ message: String) {
        picoLog(message)
    }
}

// 串流截屏视图与 CaptureModel 暂时移出 UI（接口保留，暂时不用）：
// 需要恢复时，把 StreamingView 加回 ContentView 的标签页/布局即可。
struct StreamingView: View {
    @State private var model = CaptureModel()

    var body: some View {
        VStack(spacing: 0) {
            if !model.hasPermission {
                permissionBanner
                Divider()
            }
            toolbarBar
            Divider()
            previewPane
            Divider()
            statusBar
        }
        .frame(minWidth: 720, minHeight: 480)
        .onAppear { model.start() }
    }

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                Text(model.deniedAfterRequest
                     ? "屏幕录制被拒绝。请在「系统设置 → 隐私与安全性 → 录屏与系统录音」打开 PicoCap，然后重启应用。设备文件页不受影响。"
                     : "需要屏幕录制权限才能截取窗口画面（设备文件页不受影响）。")
                Spacer()
            }
            HStack(spacing: 8) {
                if !model.deniedAfterRequest {
                    Button("去授权") { model.requestPermission() }
                }
                Button("打开系统设置") { model.openScreenRecordingSettings() }
                if model.hasPermission {
                    Button("重启应用使其生效") { model.restartApp() }
                }
            }
        }
        .padding(8)
        .background(.yellow.opacity(0.15))
    }

    private var toolbarBar: some View {
        HStack(spacing: 12) {
            Picker("窗口", selection: Binding(
                get: { model.selectedWindowID },
                set: { model.select($0) }
            )) {
                Text("（无窗口）").tag(CGWindowID?.none)
                ForEach(model.windows) { w in
                    Text("#\(w.id) \(w.owner) \(w.sizeText)").tag(CGWindowID?.some(w.id))
                }
            }
            .frame(maxWidth: 400)

            Button("刷新") { model.refreshWindows() }
            Button("截屏") { model.saveFrame() }
            Button("设备直抓") { model.captureViaDevice() }
                .help("无屏幕录制权限时的降级方案：经 pico-cli 直抓设备画面")
            Button(model.isLoopRunning ? "停止连拍" : "连拍") { model.toggleLoop() }
            Button("打开截图目录") { model.openCapturesFolder() }
            Spacer()
        }
        .padding(8)
    }

    private var previewPane: some View {
        Group {
            if let img = model.previewImage {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(8)
            } else {
                Text("未捕获到画面（确认串流窗口已打开，且已授予屏幕录制权限）")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
    }

    private var statusBar: some View {
        HStack {
            Text(model.statusText)
            Spacer()
            Text("窗口数 \(model.windows.count)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

struct ContentView: View {
    /// 设备模型提升到 ContentView 持有：应用启动即在后台跑
    /// 「刷新设备 → 检索目录 → 列首目录 → 缩略图」全链路，用户无需先点按钮。
    @State private var deviceModel = DeviceModel()

    var body: some View {
        // 串流截屏暂时下线（StreamingView/CaptureModel 接口保留，暂时不用），只提供设备文件页。
        DeviceFilesView(model: deviceModel)
            .onAppear {
                Task { await deviceModel.bootstrapIfNeeded() }
            }
    }
}

@main
struct PicoCapApp: App {
    var body: some Scene {
        WindowGroup("PicoCap — PICO 设备文件") {
            ContentView()
        }
    }
}
