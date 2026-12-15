import Foundation

// 无头集成测试入口（仅 scripts/devtest.sh 编译，不属于正式产物）：
// 用与 GUI 完全相同的 DeviceService / DeviceModel 代码跑设备文件全链路：
//   devices → 检索目录 → 列文件 → files push 测试文件 → 列表（可见）→
//   files pull → DeviceModel.deleteEntries（UI 同路径）→ 列表与 files ls 双重复核（已消失）。
// DeviceModel 的 Phase 状态机与 app.log 日志链路一并被实证。

@main
struct DevTest {
    @MainActor
    static func main() async {
        func fail(_ msg: String) -> Never {
            picoLog("devtest FAIL: \(msg)")
            FileHandle.standardError.write(("devtest FAIL: \(msg)\n").data(using: .utf8)!)
            exit(1)
        }
        func ok(_ msg: String) {
            picoLog("devtest OK: \(msg)")
            print("OK  \(msg)")
        }

        let stamp = Int(Date().timeIntervalSince1970)
        let testFileName = "picocap-devtest-\(stamp).txt"

        // 1. DeviceModel 自动链路：刷新设备 → 选中首台 → 检索目录 → 列首目录
        let model = DeviceModel()
        await model.refreshDevices()
        guard let device = model.selectedDeviceID, let dir = model.selectedDir else {
            fail("无可用设备或目录（status: \(model.statusText)）")
        }
        ok("设备 \(device)，目录 \(dir)，已列出 \(model.entries.count) 个文件")

        // 2. push 测试文件到当前列出的目录
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(testFileName)
        do {
            try "pico-capture devtest \(Date())".write(to: local, atomically: true, encoding: .utf8)
        } catch {
            fail("写本地测试文件失败：\(error.localizedDescription)")
        }
        defer { try? FileManager.default.removeItem(at: local) }
        do {
            _ = try await PicoCli.runJSON([
                "files", "push", local.path, "\(dir)/\(testFileName)", "--device", device,
            ])
            ok("push 测试文件 → \(dir)/\(testFileName)")
        } catch {
            fail("push 失败：\(error.localizedDescription)")
        }

        // 3. 刷新列表：测试文件必须可见
        await model.scanDirs()
        guard model.entries.contains(where: { $0.name == testFileName }) else {
            fail("push 后列表未见测试文件（status: \(model.statusText)）")
        }
        ok("push 后列表可见测试文件")

        // 4. pull 链路：把测试文件拉到临时目录（验证拉取环未被删除功能破坏）
        let pullDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picocap-devtest-pull-\(stamp)", isDirectory: true)
        do {
            let url = try await DeviceService.pull(
                device: device, remoteFile: "\(dir)/\(testFileName)", localDir: pullDir)
            ok("pull 成功 → \(url.path)")
        } catch {
            fail("pull 失败：\(error.localizedDescription)")
        }
        try? FileManager.default.removeItem(at: pullDir)

        // 5. 经模型删除（与 UI 按钮/右键菜单/确认对话框同一条路径）
        guard let target = model.entries.first(where: { $0.name == testFileName }) else {
            fail("model.entries 未找到测试文件")
        }
        await model.deleteEntries([target])
        ok("deleteEntries 完成（phase=\(model.phase.text)）")
        guard case .idle = model.phase else {
            fail("状态机未回到 idle：\(model.phase.text)")
        }

        // 6. 双重复核：模型列表与独立 files ls 都不应再有测试文件
        guard !model.entries.contains(where: { $0.name == testFileName }) else {
            fail("删除后模型列表仍含测试文件")
        }
        do {
            let fresh = try await DeviceService.listFiles(device: device, dir: dir)
            guard !fresh.contains(where: { $0.name == testFileName }) else {
                fail("设备端 files ls 仍含测试文件（删除未生效）")
            }
            ok("双重复核通过：设备与列表均已无测试文件（目录现有 \(fresh.count) 个文件）")
        } catch {
            fail("复核 files ls 失败：\(error.localizedDescription)")
        }

        picoLog("devtest PASS")
        print("PASS")
        exit(0)
    }
}