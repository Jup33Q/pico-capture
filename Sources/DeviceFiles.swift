import Foundation
import SwiftUI

// 设备文件模块：通过 pico-cli 检索 PICO 设备、模糊查找 DCIM 下的
// screen recording / screenshots 目录（兼容大小写与 typo），并拉取图片视频到 Mac。
//
// 状态管理约定（修「按钮全灰」bug 后的设计）：
// - DeviceModel 是 @MainActor @Observable：所有属性变更都在主线程发生，
//   渲染读取与写入不会竞争（旧实现在协作线程池写 @Observable 属性，-O 下会读到旧值）；
// - 按钮 disabled 一律由显式状态机 phase（idle/busy）派生，begin/end 带重入拒绝；
// - phase / 关键属性 didSet 全部写 app.log，复现时可直接看日志定位卡点。

struct PicoDevice: Identifiable, Hashable {
    let id: String
    let name: String
    let type: String
    let state: String
}

struct PicoEntry: Identifiable, Hashable {
    let name: String
    let kind: String
    let size: Int
    let mtime: Int

    var id: String { name }

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    var mtimeText: String {
        Date(timeIntervalSince1970: TimeInterval(mtime))
            .formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
    }
}

enum PicoCli {
    struct Result {
        let stdout: String
        let exitCode: Int32
    }

    /// 安全超时：pico-cli 自身有 --timeout，这里兜底防进程挂死导致状态机永久 busy。
    static let hardTimeoutSeconds: UInt64 = 130

    static func runJSON(_ args: [String]) async throws -> Result {
        guard let cli = PicoToolchain.resolveCli() else {
            throw NSError(domain: "PicoCli", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "找不到 pico-cli，请确认已 npm 全局安装"])
        }
        let proc = Process()
        if let node = PicoToolchain.resolveNode() {
            proc.executableURL = node
            proc.arguments = [cli.path] + args + ["--format", "json"]
        } else {
            proc.executableURL = cli
            proc.arguments = args + ["--format", "json"]
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        proc.environment = env

        // 输出重定向到临时文件：不用 Pipe（无死锁风险）、不阻塞 waitUntilExit
        // （旧实现阻塞协作线程池线程，是 UI 状态错乱的诱因之一），全程挂起等待。
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("picocap-out-\(UUID().uuidString)")
        let errURL = FileManager.default.temporaryDirectory.appendingPathComponent("picocap-err-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: outURL)
        let errHandle = try FileHandle(forWritingTo: errURL)
        proc.standardOutput = outHandle
        proc.standardError = errHandle

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Result, Error>) in
            let timeoutWork = DispatchWorkItem {
                if proc.isRunning {
                    picoLog("pico-cli timeout(\(hardTimeoutSeconds)s): \(args.joined(separator: " "))")
                    proc.terminate()
                }
            }
            DispatchQueue.global().asyncAfter(
                deadline: .now() + .seconds(Int(hardTimeoutSeconds)), execute: timeoutWork)

            proc.terminationHandler = { p in
                timeoutWork.cancel()
                try? outHandle.close()
                try? errHandle.close()
                let stdout = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
                let stderr = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
                try? FileManager.default.removeItem(at: outURL)
                try? FileManager.default.removeItem(at: errURL)
                if p.terminationStatus == 0 {
                    cont.resume(returning: Result(stdout: stdout, exitCode: p.terminationStatus))
                } else {
                    cont.resume(throwing: NSError(domain: "PicoCli", code: Int(p.terminationStatus),
                                                  userInfo: [NSLocalizedDescriptionKey:
                                                      "pico-cli 失败(exit \(p.terminationStatus))：\(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"]))
                }
            }
            do {
                try proc.run()
                picoLog("pico-cli \(args.joined(separator: " "))")
            } catch {
                timeoutWork.cancel()
                try? outHandle.close()
                try? errHandle.close()
                try? FileManager.default.removeItem(at: outURL)
                try? FileManager.default.removeItem(at: errURL)
                cont.resume(throwing: error)
            }
        }
    }

    static func jsonObject(_ stdout: String) throws -> [String: Any] {
        guard let data = stdout.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "PicoCli", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "pico-cli 输出不是 JSON"])
        }
        return obj
    }

    static func dataDict(_ obj: [String: Any]) -> [String: Any] {
        (obj["data"] as? [String: Any]) ?? [:]
    }
}

enum ScreenCaptureMatcher {
    /// 目录名是否属于「截屏/录屏」目录：大小写不敏感 + 关键词 + 小 typo 容忍（编辑距离 ≤2）。
    static func isScreenCaptureDir(_ path: String) -> Bool {
        let base = (path as NSString).lastPathComponent
        let norm = base.lowercased().filter { $0.isLetter || $0.isNumber }
        guard !norm.isEmpty else { return false }
        let keywords = ["screenshot", "screenrecording", "screenrecord", "screencapture", "screencast"]
        for k in keywords where norm.contains(k) { return true }
        if norm.contains("screen") && norm.contains("rec") { return true }
        for k in keywords where editDistance(norm, k) <= 2 { return true }
        return false
    }

    /// 目录属于「录屏」还是「截屏」（列表分组展示用）。
    static func isRecordingDir(_ path: String) -> Bool {
        let base = (path as NSString).lastPathComponent.lowercased()
        return base.contains("record") || base.contains("cast") || base.contains("录制")
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let ac = Array(a), bc = Array(b)
        if ac.isEmpty { return bc.count }
        if bc.isEmpty { return ac.count }
        var prev = Array(0...bc.count)
        var curr = [Int](repeating: 0, count: bc.count + 1)
        for i in 1...ac.count {
            curr[0] = i
            for j in 1...bc.count {
                let cost = ac[i - 1] == bc[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[bc.count]
    }
}

enum DeviceService {
    static let scanRoots = ["/sdcard/DCIM", "/sdcard/Movies", "/sdcard/Pictures", "/sdcard/Recordings"]

    static let imageExts: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "webp", "bmp", "gif", "tiff", "tif"]
    static let videoExts: Set<String> = ["mp4", "mov", "mkv", "avi", "m4v", "3gp"]

    static func ext(_ name: String) -> String {
        (name as NSString).pathExtension.lowercased()
    }

    static func isImageFile(_ name: String) -> Bool { imageExts.contains(ext(name)) }
    static func isVideoFile(_ name: String) -> Bool { videoExts.contains(ext(name)) }

    static func iconFor(_ name: String) -> String {
        if isImageFile(name) { return "photo" }
        if isVideoFile(name) { return "film" }
        return "doc"
    }

    static func devices() async throws -> [PicoDevice] {
        let res = try await PicoCli.runJSON(["device", "list"])
        let arr = PicoCli.dataDict(try PicoCli.jsonObject(res.stdout))["devices"] as? [[String: Any]] ?? []
        return arr.compactMap { d -> PicoDevice? in
            guard let id = d["id"] as? String else { return nil }
            return PicoDevice(
                id: id,
                name: (d["name"] as? String) ?? id,
                type: (d["type"] as? String) ?? "",
                state: (d["state"] as? String) ?? "")
        }.filter { $0.state == "device" }
    }

    static func scanScreenCaptureDirs(device: String) async throws -> [String] {
        // 个别子目录可能无读权限导致 find 退出码非 0（pico-cli 会判 FAILED），用 `; true` 归零。
        let cmd = "find \(scanRoots.joined(separator: " ")) -maxdepth 3 -type d 2>/dev/null; true"
        let res = try await PicoCli.runJSON(["shell", "--device", device, cmd, "--timeout", "60s"])
        let obj = try PicoCli.jsonObject(res.stdout)
        let stdout = (PicoCli.dataDict(obj)["stdout"] as? String) ?? res.stdout
        return stdout
            .split(separator: "\n")
            .map(String.init)
            .filter { ScreenCaptureMatcher.isScreenCaptureDir($0) }
            .sorted()
    }

    static func listFiles(device: String, dir: String) async throws -> [PicoEntry] {
        let res = try await PicoCli.runJSON(["files", "ls", dir, "--device", device])
        let entries = PicoCli.dataDict(try PicoCli.jsonObject(res.stdout))["entries"] as? [[String: Any]] ?? []
        return entries
            .filter { ($0["type"] as? String) == "file" }
            .map { e in
                PicoEntry(
                    name: (e["name"] as? String) ?? "",
                    kind: "file",
                    size: (e["size"] as? Int) ?? 0,
                    mtime: (e["mtime"] as? Int) ?? 0)
            }
            .sorted { $0.mtime > $1.mtime }
    }

    /// 拉取单个文件到 localDir，返回本地路径。
    static func pull(device: String, remoteFile: String, localDir: URL) async throws -> URL {
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        _ = try await PicoCli.runJSON([
            "files", "pull", remoteFile, localDir.path,
            "--replace", "--device", device, "--timeout", "10m",
        ])
        let localName = (remoteFile as NSString).lastPathComponent
        let localURL = localDir.appendingPathComponent(localName)
        guard FileManager.default.fileExists(atPath: localURL.path) else {
            throw NSError(domain: "PicoCli", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "pull 完成但本地未见 \(localName)"])
        }
        return localURL
    }

    /// 删除设备端单个文件（CRUD 的 D）。
    ///
    /// 安全约束：
    /// - 只删单个文件，永不带 `--recursive`（本期不做目录删除，降低误删面）；
    /// - **永不带 `--allow-dangerous-path`**（受保护路径保持 guarded）；
    /// - `--yes` 非交互批准——GUI 必须带，否则可能卡在交互提示。
    /// 错误经 PicoCli.runJSON 抛出（已含 stderr 与 130s 硬超时）。
    static func delete(device: String, remotePath: String) async throws {
        _ = try await PicoCli.runJSON([
            "files", "rm", remotePath, "--device", device, "--yes",
        ])
    }
}

#if !PICOCAP_HEADLESS
@Observable
@MainActor
final class DeviceModel {
    /// 显式状态机：所有按钮的 disabled 都由它派生，取代旧的裸 isBusy 布尔量。
    enum Phase: Equatable {
        case idle
        case busy(String)

        var text: String {
            switch self {
            case .idle: return "idle"
            case .busy(let label): return "busy(\(label))"
            }
        }
    }

    // MARK: - 可观察状态（didSet 全部写 app.log，便于复现定位）

    private(set) var phase: Phase = .idle {
        didSet { picoLog("deviceModel.phase: \(oldValue.text) → \(phase.text)") }
    }
    var devices: [PicoDevice] = [] {
        didSet { picoLog("deviceModel.devices: \(devices.map(\.id))") }
    }
    var selectedDeviceID: String? {
        didSet { picoLog("deviceModel.selectedDeviceID: \(selectedDeviceID ?? "nil")") }
    }
    var candidateDirs: [String] = [] {
        didSet { picoLog("deviceModel.candidateDirs: \(candidateDirs)") }
    }
    var selectedDir: String? {
        didSet { picoLog("deviceModel.selectedDir: \(selectedDir ?? "nil")") }
    }
    var entries: [PicoEntry] = [] {
        didSet { picoLog("deviceModel.entries: \(entries.count) 个") }
    }
    var selection: Set<PicoEntry.ID> = []
    var statusText = "正在初始化…" {
        didSet { picoLog("deviceModel.status: \(statusText)") }
    }

    var isBusy: Bool {
        if case .busy = phase { return true }
        return false
    }

    /// 每文件拉取状态（行内 spinner / 对勾 / 错误）。
    enum PullState: Equatable {
        case pulling
        case done
        case failed(String)
    }
    var pullStates: [PicoEntry.ID: PullState] = [:]
    /// 每文件删除状态：删除中行内转圈、失败红叹号（悬停看原因）；成功后移除键。
    enum DeleteState: Equatable {
        case deleting
        case failed(String)
    }
    var deleteStates: [PicoEntry.ID: DeleteState] = [:]
    /// 已拉取文件的本地路径（决定「访达中显示」「双击打开」是否可用）。
    var pulledFiles: [PicoEntry.ID: URL] = [:]
    /// 多文件拉取进度（done/total），statusBar 画确定性进度条。
    var pullProgress: (done: Int, total: Int)?

    /// 缩略图（已缩小到 ≤96px，内存安全）。
    var thumbnails: [PicoEntry.ID: NSImage] = [:]
    private var thumbTask: Task<Void, Never>?

    var selectedDevice: PicoDevice? {
        devices.first { $0.id == selectedDeviceID }
    }

    // MARK: - 状态机辅助（重入拒绝 + 日志）

    private func begin(_ label: String) -> Bool {
        if case .busy(let current) = phase {
            picoLog("deviceModel.busy-reject: \(label)（当前正在\(current)）")
            return false
        }
        phase = .busy(label)
        return true
    }

    private func end() {
        phase = .idle
    }

    // MARK: - 动作

    /// 页面出现时：还没有设备就自动走「刷新设备 → 检索目录 → 列首目录」全链路。
    func bootstrapIfNeeded() async {
        guard devices.isEmpty, !isBusy else { return }
        await refreshDevices()
    }

    func refreshDevices() async {
        guard begin("刷新设备") else { return }
        defer { end() }
        do {
            let found = try await DeviceService.devices()
            devices = found
            if selectedDeviceID == nil || !found.contains(where: { $0.id == selectedDeviceID }) {
                selectedDeviceID = found.first?.id
            }
            if found.isEmpty {
                statusText = "未发现已连接设备（请确认设备已连接并处于串流/调试授权状态）"
                return
            }
            statusText = "已连接设备 \(found.count) 台" + (selectedDevice.map { "（当前 \($0.id)）" } ?? "")
            // 设备检索成功后自动检索目录并列出首个目录——用户不必再点按钮。
            if selectedDeviceID != nil {
                await performScanDirs()
            }
        } catch {
            statusText = "设备检索失败：\(error.localizedDescription)"
        }
    }

    /// 设备 Picker 切换：清空旧目录/文件并自动检索新设备的目录。
    func selectDevice(_ id: String?) async {
        guard id != selectedDeviceID else { return }
        guard begin("切换设备") else { return }
        defer { end() }
        selectedDeviceID = id
        candidateDirs = []
        selectedDir = nil
        entries = []
        selection = []
        pullStates = [:]
        deleteStates = [:]
        thumbnails = [:]
        thumbTask?.cancel()
        guard let id else {
            statusText = "未选择设备"
            return
        }
        statusText = "已切换到设备 \(id)，正在检索截屏/录屏目录…"
        await performScanDirs()
    }

    func scanDirs() async {
        guard selectedDeviceID != nil else {
            statusText = "先选择一台设备"
            return
        }
        guard begin("检索目录") else { return }
        defer { end() }
        await performScanDirs()
    }

    /// 目录检索（内部实现：由已持有状态机的调用方进入，不再重复 begin）。
    private func performScanDirs() async {
        guard let device = selectedDeviceID else { return }
        do {
            let dirs = try await DeviceService.scanScreenCaptureDirs(device: device)
            candidateDirs = dirs
            selection = []
            pullStates = [:]
            deleteStates = [:]
            thumbnails = [:]
            thumbTask?.cancel()
            if let first = dirs.first {
                selectedDir = first
                statusText = "匹配到 \(dirs.count) 个截屏/录屏目录，正在列出 \(first)…"
                await performListDir(first)
            } else {
                selectedDir = nil
                entries = []
                statusText = "未匹配到截屏/录屏目录（可手动看 DCIM 下实际名称）"
            }
        } catch {
            statusText = "目录检索失败：\(error.localizedDescription)"
        }
    }

    /// 目录列表点选：切换并列出该目录（忙时拒绝，保持原选中不漂移）。
    func selectDir(_ dir: String?) async {
        guard dir != selectedDir else { return }
        guard let dir else {
            selectedDir = nil
            entries = []
            selection = []
            return
        }
        guard begin("列目录") else { return }
        defer { end() }
        selectedDir = dir
        await performListDir(dir)
    }

    /// 列目录并刷新 entries。返回是否成功（deleteEntries 据此决定是否覆盖状态文案）。
    @discardableResult
    private func performListDir(_ dir: String) async -> Bool {
        guard let device = selectedDeviceID else { return false }
        do {
            let list = try await DeviceService.listFiles(device: device, dir: dir)
            entries = list
            selection = []
            statusText = "\((dir as NSString).lastPathComponent)：\(list.count) 个文件"
            startThumbnailJobsIfNeeded()
            return true
        } catch {
            statusText = "列目录失败：\(error.localizedDescription)"
            return false
        }
    }

    /// 拉取选中 / 拉取全部 / 单文件拉取的统一入口。
    func pullEntries(_ targets: [PicoEntry]) async {
        guard let device = selectedDeviceID, let dir = selectedDir, !targets.isEmpty else { return }
        guard begin("拉取文件") else { return }
        defer {
            pullProgress = nil
            end()
        }
        thumbTask?.cancel() // 避免缩略图任务与用户拉取并发跑 pico-cli
        let localDir = Self.localOutputDir(device: device, dir: dir)
        pullProgress = (0, targets.count)
        var ok = 0
        for (idx, entry) in targets.enumerated() {
            pullStates[entry.id] = .pulling
            statusText = "拉取中 \(idx + 1)/\(targets.count)：\(entry.name)"
            do {
                let url = try await DeviceService.pull(device: device, remoteFile: "\(dir)/\(entry.name)", localDir: localDir)
                pullStates[entry.id] = .done
                pulledFiles[entry.id] = url
                ok += 1
            } catch {
                pullStates[entry.id] = .failed(error.localizedDescription)
                picoLog("deviceModel.pull-failed \(entry.name)：\(error.localizedDescription)")
            }
            pullProgress = (idx + 1, targets.count)
        }
        statusText = "已拉取 \(ok)/\(targets.count) 个文件 → \(localDir.path)"
        picoLog("deviceModel.pull-result \(ok)/\(targets.count) → \(localDir.path)")
    }

    func pullSingle(_ entry: PicoEntry) async {
        await pullEntries([entry])
    }

    /// 删除选中文件的统一入口（CRUD 的 D）：逐条删除，完成后重新列当前目录刷新。
    ///
    /// 安全约束：
    /// - targets 必须来自当前列出的 entries（视图层保证，不接受任意路径）；
    /// - 复用 Phase 状态机（busy 时重入拒绝）；
    /// - 无论删了多少成功，都重新列当前目录（真实设备状态为准）；
    /// - 清理被删条目的 pulledFiles/thumbnails/pullStates/deleteStates。
    func deleteEntries(_ targets: [PicoEntry]) async {
        guard let device = selectedDeviceID, let dir = selectedDir, !targets.isEmpty else { return }
        guard begin("删除文件") else { return }
        defer { end() }
        thumbTask?.cancel() // 避免缩略图任务与删除并发跑 pico-cli
        deleteStates = [:]
        var ok = 0
        var deletedIDs: Set<PicoEntry.ID> = []
        for (idx, entry) in targets.enumerated() {
            deleteStates[entry.id] = .deleting
            statusText = "删除中 \(idx + 1)/\(targets.count)：\(entry.name)"
            do {
                try await DeviceService.delete(device: device, remotePath: "\(dir)/\(entry.name)")
                ok += 1
                deletedIDs.insert(entry.id)
                picoLog("deviceModel.delete-ok \(entry.name)")
            } catch {
                deleteStates[entry.id] = .failed(error.localizedDescription)
                picoLog("deviceModel.delete-failed \(entry.name)：\(error.localizedDescription)")
            }
        }
        picoLog("deviceModel.delete-result \(ok)/\(targets.count)")
        // 成功/失败都重新列当前目录刷新（performListDir 内部会清空 selection 并重启缩略图任务）。
        let refreshed = await performListDir(dir)
        // 清理被删条目的本地缓存状态（thumbnails 已被 performListDir 整体重置，这里兜底）。
        for id in deletedIDs {
            pulledFiles[id] = nil
            pullStates[id] = nil
            deleteStates[id] = nil
        }
        if refreshed {
            statusText = "已删除 \(ok)/\(targets.count) 个文件（列表已刷新）"
        }
    }

    /// 双击：已拉取则直接用默认应用（预览）打开；未拉取先拉取再打开。
    func openFile(_ entry: PicoEntry) async {
        if let url = pulledFiles[entry.id] {
            picoLog("deviceModel.open \(url.path)")
            NSWorkspace.shared.open(url)
            return
        }
        guard case .idle = phase else {
            statusText = "正在忙，请稍后再打开 \(entry.name)"
            return
        }
        guard let device = selectedDeviceID, let dir = selectedDir else { return }
        guard begin("拉取并打开") else { return }
        defer { end() }
        let localDir = Self.localOutputDir(device: device, dir: dir)
        do {
            let url = try await DeviceService.pull(device: device, remoteFile: "\(dir)/\(entry.name)", localDir: localDir)
            pullStates[entry.id] = .done
            pulledFiles[entry.id] = url
            picoLog("deviceModel.open \(url.path)")
            NSWorkspace.shared.open(url)
            statusText = "已打开 \(entry.name)"
        } catch {
            pullStates[entry.id] = .failed(error.localizedDescription)
            statusText = "打开失败：\(error.localizedDescription)"
        }
    }

    /// 在访达中显示已拉取的文件。
    func revealInFinder(_ entry: PicoEntry) {
        guard let url = pulledFiles[entry.id] else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openOutputFolder() {
        guard let device = selectedDeviceID, let dir = selectedDir else { return }
        let localDir = Self.localOutputDir(device: device, dir: dir)
        try? FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(localDir)
    }

    /// 复制输出目录路径到剪贴板：已选中目录时复制该目录，否则复制根输出目录。
    func copyOutputPath() {
        let localDir: URL
        if let device = selectedDeviceID, let dir = selectedDir {
            localDir = Self.localOutputDir(device: device, dir: dir)
        } else {
            localDir = WindowCapture.defaultOutDir()
        }
        try? FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(localDir.path, forType: .string)
        statusText = "已复制路径：\(localDir.path)"
        picoLog("deviceModel.copy-path \(localDir.path)")
    }

    static func localOutputDir(device: String, dir: String) -> URL {
        WindowCapture.defaultOutDir()
            .appendingPathComponent("device", isDirectory: true)
            .appendingPathComponent(device, isDirectory: true)
            .appendingPathComponent((dir as NSString).lastPathComponent, isDirectory: true)
    }

    // MARK: - 缩略图

    /// 图片文件后台自动取缩略图（最多前 24 个、单个 ≤30MB），缓存到输出目录下 .thumbs/。
    private func startThumbnailJobsIfNeeded() {
        thumbnails = [:]
        thumbTask?.cancel()
        let candidates = entries
            .filter { DeviceService.isImageFile($0.name) && $0.size > 0 && $0.size <= 30 * 1024 * 1024 }
            .prefix(24)
        guard !candidates.isEmpty,
              let device = selectedDeviceID,
              let dir = selectedDir else { return }
        let list = Array(candidates)
        let localDir = Self.localOutputDir(device: device, dir: dir)
        let thumbDir = localDir.appendingPathComponent(".thumbs", isDirectory: true)
        picoLog("deviceModel.thumb-start \(list.count) 张图片")
        thumbTask = Task { [weak self] in
            for entry in list {
                if Task.isCancelled { return }
                await self?.loadThumbnail(entry, device: device, dir: dir, thumbDir: thumbDir)
            }
        }
    }

    private func loadThumbnail(_ entry: PicoEntry, device: String, dir: String, thumbDir: URL) async {
        guard thumbnails[entry.id] == nil else { return }
        let cached = thumbDir.appendingPathComponent(entry.name)
        do {
            if !FileManager.default.fileExists(atPath: cached.path) {
                try? FileManager.default.createDirectory(at: thumbDir, withIntermediateDirectories: true)
                _ = try await DeviceService.pull(device: device, remoteFile: "\(dir)/\(entry.name)", localDir: thumbDir)
            }
            guard let img = NSImage(contentsOf: cached) else {
                picoLog("deviceModel.thumb-decode-failed \(entry.name)")
                return
            }
            thumbnails[entry.id] = Self.downscaled(img, maxDimension: 96)
        } catch {
            picoLog("deviceModel.thumb-failed \(entry.name)：\(error.localizedDescription)")
        }
    }

    static func downscaled(_ image: NSImage, maxDimension: CGFloat) -> NSImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let scale = min(maxDimension / size.width, maxDimension / size.height, 1)
        let target = NSSize(width: size.width * scale, height: size.height * scale)
        return NSImage(size: target, flipped: false) { rect in
            image.draw(in: rect, from: NSRect(origin: .zero, size: size), operation: .copy, fraction: 1)
            return true
        }
    }
}

struct DeviceFilesView: View {
    /// 模型由 ContentView 持有（@State），应用启动即引导设备链路，不等首次切到本标签。
    let model: DeviceModel

    /// 待删除文件：非空即触发 .confirmationDialog 二次确认（行内垃圾桶/右键菜单/工具栏统一入口）。
    @State private var pendingDelete: [PicoEntry] = []

    var body: some View {
        VStack(spacing: 0) {
            controlsBar
            Divider()
            HStack(spacing: 0) {
                dirList.frame(width: 260)
                Divider()
                fileList
            }
            Divider()
            statusBar
        }
        .frame(minWidth: 900, minHeight: 480)
        .onAppear {
            picoLog("deviceView.onAppear: devices=\(model.devices.count) phase=\(model.phase.text)")
            Task { await model.bootstrapIfNeeded() }
        }
        .confirmationDialog(
            "删除 \(pendingDelete.count) 个文件？",
            isPresented: Binding(
                get: { !pendingDelete.isEmpty },
                set: { if !$0 { pendingDelete = [] } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除（不可恢复）", role: .destructive) {
                let targets = pendingDelete
                picoLog("deviceView.delete-confirm \(targets.map(\.name))")
                Task { await model.deleteEntries(targets) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(deleteConfirmDetail)
        }
    }

    private var controlsBar: some View {
        HStack(spacing: 12) {
            Picker("设备", selection: Binding(
                get: { model.selectedDeviceID },
                set: { newValue in Task { await model.selectDevice(newValue) } }
            )) {
                Text("（未选择）").tag(String?.none)
                ForEach(model.devices) { d in
                    Text("\(d.id) \(d.name)").tag(String?.some(d.id))
                }
            }
            .frame(maxWidth: 300)

            Button("刷新设备") { Task { await model.refreshDevices() } }
                .disabled(model.isBusy)
            Button("检索截屏/录屏目录") { Task { await model.scanDirs() } }
                .disabled(model.isBusy || model.selectedDeviceID == nil)
            Button("拉取选中(\(model.selection.count))") {
                let targets = model.entries.filter { model.selection.contains($0.id) }
                Task { await model.pullEntries(targets) }
            }
            .disabled(model.isBusy || model.selection.isEmpty)
            Button("拉取全部") {
                Task { await model.pullEntries(model.entries) }
            }
            .disabled(model.isBusy || model.entries.isEmpty)
            Button("删除选中(\(model.selection.count))") {
                pendingDelete = model.entries.filter { model.selection.contains($0.id) }
            }
            .disabled(model.isBusy || model.selection.isEmpty)
            .help("从设备删除选中的文件（不可恢复，删除前需二次确认）")
            Button("打开输出目录") { model.openOutputFolder() }
                .disabled(model.selectedDir == nil)
            Button("复制路径") { model.copyOutputPath() }
                .help("复制输出目录路径到剪贴板（未选中目录时复制根输出目录）")
            Spacer()
            if let dev = model.selectedDevice {
                Text(dev.id)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
    }

    private var screenshotDirs: [String] {
        model.candidateDirs.filter { !ScreenCaptureMatcher.isRecordingDir($0) }
    }

    private var recordingDirs: [String] {
        model.candidateDirs.filter { ScreenCaptureMatcher.isRecordingDir($0) }
    }

    private var dirList: some View {
        List(selection: Binding(
            get: { model.selectedDir },
            set: { newValue in Task { await model.selectDir(newValue) } }
        )) {
            if !screenshotDirs.isEmpty {
                Section("截屏") {
                    ForEach(screenshotDirs, id: \.self) { dir in dirRow(dir) }
                }
            }
            if !recordingDirs.isEmpty {
                Section("录屏") {
                    ForEach(recordingDirs, id: \.self) { dir in dirRow(dir) }
                }
            }
            if model.candidateDirs.isEmpty {
                Section {
                    Text(model.selectedDeviceID == nil
                         ? "未选择设备"
                         : "未匹配到目录，可点「检索截屏/录屏目录」重试")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func dirRow(_ dir: String) -> some View {
        VStack(alignment: .leading) {
            Text((dir as NSString).lastPathComponent).font(.body)
            Text(dir).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .tag(dir)
    }

    private var fileList: some View {
        List(selection: Binding(
            get: { model.selection },
            set: { model.selection = $0 }
        )) {
            ForEach(model.entries) { e in
                fileRow(e)
            }
        }
    }

    private func fileRow(_ e: PicoEntry) -> some View {
        HStack(spacing: 10) {
            thumbCell(e)
                .frame(width: 44, height: 44)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 5))

            VStack(alignment: .leading, spacing: 2) {
                Text(e.name).lineLimit(1)
                HStack(spacing: 8) {
                    Image(systemName: DeviceService.iconFor(e.name))
                        .foregroundStyle(.secondary)
                    Text(e.mtimeText)
                        .foregroundStyle(.secondary)
                    Text(e.sizeText)
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
            }

            Spacer()

            rowStatus(e)

            Button {
                Task { await model.pullSingle(e) }
            } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.title3)
            }
            .buttonStyle(.borderless)
            .help("拉取这个文件")
            .disabled(model.isBusy || model.pullStates[e.id] == .pulling)

            if model.pulledFiles[e.id] != nil {
                Button {
                    model.revealInFinder(e)
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help("在访达中显示")
            }

            Button {
                pendingDelete = [e]
            } label: {
                Image(systemName: "trash")
                    .font(.title3)
                    .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
            .help("从设备删除这个文件（不可恢复，删除前需二次确认）")
            .disabled(model.isBusy)
        }
        .tag(e.id)
        .onTapGesture(count: 2) {
            Task { await model.openFile(e) }
        }
        .contextMenu {
            Button("拉取") { Task { await model.pullSingle(e) } }
            Button("打开") { Task { await model.openFile(e) } }
            if model.pulledFiles[e.id] != nil {
                Button("在访达中显示") { model.revealInFinder(e) }
            }
            Divider()
            Button("删除", role: .destructive) { pendingDelete = [e] }
                .disabled(model.isBusy)
        }
    }

    @ViewBuilder
    private func thumbCell(_ e: PicoEntry) -> some View {
        if let img = model.thumbnails[e.id] {
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .padding(2)
        } else {
            Image(systemName: DeviceService.isImageFile(e.name) ? "photo" : "film")
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private func rowStatus(_ e: PicoEntry) -> some View {
        if let ds = model.deleteStates[e.id] {
            // 删除状态优先：删除中转圈、失败红叹号（悬停看原因）。
            switch ds {
            case .deleting:
                ProgressView()
                    .controlSize(.small)
            case .failed(let msg):
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .help("删除失败：\(msg)")
            }
        } else {
            switch model.pullStates[e.id] {
            case .none:
                EmptyView()
            case .pulling:
                ProgressView()
                    .controlSize(.small)
            case .done:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .help("已拉取")
            case .failed(let msg):
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .help(msg)
            }
        }
    }

    /// 删除确认对话框正文：列出文件名（最多 8 个，超出显示总数），明确提示设备端删除不可恢复。
    private var deleteConfirmDetail: String {
        let names = pendingDelete.prefix(8).map(\.name).joined(separator: "、")
        let more = pendingDelete.count > 8 ? " 等 \(pendingDelete.count) 个文件" : ""
        return "将从设备删除：\(names)\(more)。\n\n设备端删除后不可恢复，确定继续？"
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            if let p = model.pullProgress, p.total > 0 {
                ProgressView(value: Double(p.done), total: Double(p.total))
                    .frame(width: 160)
                Text("\(p.done)/\(p.total)")
            } else if model.isBusy {
                ProgressView()
                    .controlSize(.small)
            }
            Text(model.statusText)
                .lineLimit(1)
            Spacer()
            Text("设备 \(model.devices.count) · 目录 \(model.candidateDirs.count) · 文件 \(model.entries.count)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
#endif
