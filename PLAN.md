# PicoCap 下一步计划与激活提示词

## 已完成

- SwiftUI 应用 `build/PicoCap.app`（当前仅**设备文件**单页；串流截屏接口保留、
  暂不挂 UI，见下）：
  - ~~**串流截屏**：SCStream 实时预览 PICO 串流窗口、单张/连拍保存（需屏幕录制 TCC）~~
    → 已按需求移出 UI，`CaptureModel`/`StreamingView` 接口保留备用。
  - **设备文件**：`device list` 检索设备 → `shell find` 模糊匹配截屏/录屏目录
    （大小写 + typo 容忍）→ `files ls` 列文件 → `files pull` 拉取到
    `~/Desktop/PicoCaptures/device/<设备号>/<目录名>/`。
- CLI `build/picocap`：windows / capture / watch / capture --device。
- 授权设计（依据 macOS/SwiftUI 权限最佳实践，参考 skills.sh
  `makgunay/claude-swift-skills@macos-permissions` 的约束；安装因 GitHub 网络失败，
  按其原则自行设计）：
  - 受保护 API 调用前先 `CGPreflightScreenCaptureAccess` 检查；
  - 被拒绝后不再重复弹系统提示，改为深链引导「系统设置 → 录屏与系统录音」；
  - 缺权限时不阻塞整个应用：串流页降级提供「设备直抓」（pico-cli 直抓，不依赖 TCC），
    设备文件页完全不受影响；
  - 提供「重启应用使其生效」按钮（TCC 对已运行进程不生效，`open -n` 自重启）；
  - bundle 内含 `PrivacyInfo.xcprivacy`（无跟踪、无数据收集声明）。

## 已完成（本轮）

- **按钮全灰 bug 已修复**（12-15 15:36 实证问题的根因与处置）：
  - 根因分析（复合因素）：
    1. `DeviceModel` 未做 MainActor 隔离：async 方法在协作线程池写 @Observable
       属性（isBusy/statusText 等），与主线程渲染读取构成数据竞争，-O 下可读到旧值；
    2. `PicoCli.runJSON` 用 `proc.waitUntilExit()` 阻塞协作线程池线程；
    3. 无重入保护，快速连点会多 Task 交错写 isBusy；
    4. 旧实例残留：`open` 只激活旧进程，新构建二进制未运行（本轮已 pkill 后重启）。
  - 修复：`DeviceModel`/`CaptureModel` 加 `@MainActor`；按钮 disabled 全部改由
    显式状态机 `Phase`（idle/busy(label)）派生，`begin/end` 带重入拒绝并写日志；
    `runJSON` 重写为临时文件重定向 + terminationHandler continuation（不阻塞、
    无 Pipe 死锁），另加 130s 硬超时兜底防进程挂死导致永久 busy；
    phase / 设备 / 目录 / 文件 / status 的 didSet 全量写 app.log（消息去重防刷爆）。
  - 验证（app.log 07:51）：启动即自动跑完
    `idle → busy(刷新设备) → device list → devices:[1台] → find 目录 →
    candidateDirs:[ScreenRecording, Screenshots] → files ls → entries:4 → idle`，
    同秒完成、状态机正确回 idle；轮询期日志安静无重复。
- **设备页自动化与文件操作增强**：
  - 模型提升到 ContentView 持有，应用启动即自动「刷新设备 → 选中首台 →
    检索目录 → 列首目录 → 缩略图」全链路（bootstrapIfNeeded 幂等）；
  - 目录按「截屏 / 录屏」分组（ScreenCaptureMatcher.isRecordingDir）；
  - 图片缩略图：列目录后后台拉原图到 `.thumbs/` 缓存（最多前 24 个、≤30MB），
    缩小到 ≤96px 渲染；视频显示胶片图标；
  - 每文件行独立「拉取」按钮 + 行内状态（转圈/绿勾/红叹号）；多文件拉取状态栏
    确定性进度条（n/m）；拉取后行内「访达」按钮（activateFileViewerSelecting）；
    双击行直接预览打开（未拉取先拉取再打开）；右键菜单补齐三个入口；
  - 拉取链路已用 CLI 实证（files pull SUCCESS，1456885 字节与设备端一致）。
- **串流页附带修复**：无 PICO 串流窗口时不再随机抓最大窗口兜底（旧行为把
  无关窗口当目标、刷 TCC 错误日志）；改为提示等待，串流助手打开后 2s 轮询自动接上；
  `DeviceCapture`（设备直抓）改用绝对路径解析 node+pico-cli，修复 GUI 环境
  `/usr/bin/env pico-cli` 找不到命令的问题（CLI 实证 capture --device 成功）；
  `start()` 加 started 守卫，修复切标签页重复建 Timer 的问题。
- **串流截屏移出 UI（只留接口，暂时不用）**：`ContentView` 不再挂载 StreamingView
  标签页，只保留设备文件页；`CaptureModel`/`StreamingView`/`WindowStreamCapturer`
  与 CLI capture/watch 全部保留，需要时把标签页加回 ContentView 即可恢复。
- **复制输出目录路径**：设备文件页新增「复制路径」按钮，把当前选中目录的
  输出路径（未选目录时为根输出目录 `~/Desktop/PicoCaptures/`）写入剪贴板，
  并回写状态栏与 app.log（`deviceModel.copy-path`）。
- **应用图标**：`tools/make_icon.py`（Pillow+numpy）程序化生成——深蓝→紫渐变
  Big Sur 圆角底 + 白色 VR 头显面罩 + 青色取景器角框 + 红色录制点；
  `iconutil` 打包 `assets/PicoCap.icns`，build.sh 自动嵌入 bundle 并写
  `CFBundleIconFile`（已实证 Resources 内有 icns、plist 键正确）。
- **构建到桌面 + 开源发布**：`~/Desktop/PicoCap.app`（带图标）；仓库初始化并推送
  到 https://github.com/Jup33Q/pico-capture（public，main）；Release v1.0.0 附
  `PicoCap.app.zip`；README 增加「仅 macOS」声明、下载/部署两种途径与 MIT 许可章节；
  LICENSE（MIT © 2026 Jup33Q）与 .gitignore 入库（构建产物 dist/、iconset 不入库）。

## 已知问题 / 下一步计划

1. **串流截屏 TCC 验证暂缓**：功能已按需求移出 UI（接口保留），TCC 授权验证
   推迟到功能恢复时再做；届时用户操作为：系统设置 → 隐私与安全性 →
   录屏与系统录音 勾选 PicoCap → 打开串流助手，观察 app.log
   （`start: hasPermission=` / `restartCapturer:` / `status:`）。
2. 缩略图交互待用户在 UI 点「Screenshots」目录实测（本轮无辅助控制权限，
   无法代点；逻辑与已实证的 pull 链路同构）。
3. 视频时长显示：pico-cli files ls 不提供时长，需设备端媒体库查询或 ffprobe，
   暂以胶片图标 + 大小代替。
4. 授权设计收尾：
   - 把「denied / notDetermined / granted」三态在 UI 上显式区分并持久化提示；
   - 如未来上架 App Store：补沙箱与 entitlements 评审（参考本地技能
     `~/.kimi-code/skills/audit-xcode-security-settings`）。
5. ~~工程化：把 `-DPICOCAP_HEADLESS` 集成测试脚本固化（`scripts/devtest.sh`），
   覆盖 devices / scan / list / pull 全链路~~ → 已完成（见下节，含删除环）。

## 已完成：删除功能（CRUD 的 D）

pico-cli 原生支持全套文件操作（`files push/mkdir/ls/cat/stat/pull/rm`）。
按原「删除功能计划」实现完毕（2026-12-15，设备 PB3210MGLC040371B）：

- **服务层** `DeviceService.delete(device:remotePath:)`：
  `pico-cli files rm <path> --device <dev> --yes`（runJSON 自动追加 `--format json`，
  复用日志与 130s 硬超时，错误抛出带 stderr）；**永不带 `--recursive`**
  （本期只删文件，降低误删面）、**永不带 `--allow-dangerous-path`**
  （受保护路径保持 guarded）；`--yes` 非交互批准（GUI 必须，否则可能卡交互提示）。
- **模型层** `DeviceModel.deleteEntries(_ targets:)`：复用 Phase 状态机
  （`begin("删除文件")`，重入拒绝）；逐条删除并写 statusText（n/m）；
  完成后无论成败都 `performListDir(当前目录)` 重新拉真实列表刷新 entries，
  清理被删条目的 `pulledFiles`/`thumbnails`/`pullStates`/`deleteStates`；
  新增 `DeleteState`（删除中行内转圈、失败红叹号悬停看原因）；
  全链路日志 `delete-ok` / `delete-result n/m`；切换设备/检索目录时同步清空。
- **视图层**：行尾红色垃圾桶按钮 + 右键菜单「删除」+ 工具栏「删除选中(n)」，
  三入口统一 `.confirmationDialog` 二次确认（列出至多 8 个文件名、明确提示
  设备端删除不可恢复）；targets 只来自当前列出的 entries；无确认不调模型；
  删除期间 phase busy 禁用其余按钮。

验证（app.log 08:27–08:28）：

1. `scripts/devtest.sh`（新增，顺带固化原「下一步计划」第 5 条工程化项）：
   无头二进制用与 GUI 相同的 `DeviceService`/`DeviceModel` 代码跑全链路——
   devices → 检索目录 → 列文件 → `files push` 测试文件 → 列表（可见）→
   `files pull` → `deleteEntries` → 列表与 `files ls` 双重复核（已消失），PASS；
   状态机回 idle，日志链完整（`files rm … --yes` / `delete-result 1/1`）。
   注意：devtest 编译同样需要 `-plugin-path`（宏插件），已写入脚本。
2. GUI 实测（用户亲点）：确认对话框 → 「删除（不可恢复）」→
   `files rm /sdcard/DCIM/Screenshots/Screenshot_2026.12.15-16.03.17.jpeg --yes` →
   `delete-result 1/1` → 自动重列（Screenshots 2→1 个文件）→ `files ls` 复核
   设备端确实消失。`/sdcard/DCIM/ScreenRecording/picocap-ui-delete-test.txt`
   留在设备供用户自测删除入口（行内垃圾桶/右键/工具栏三条路径）。

## 激活提示词（新会话直接粘贴；约定：一律用 ``` 代码块包裹）

```
继续开发 pico-capture 项目（/Users/jup33q/Documents/deepseek-harness/default-workspace/pico-capture），
先读 README.md 与 PLAN.md 恢复上下文。

环境约束：
- 用 Xcode 工具链编译：export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer，
  TMPDIR=/tmp，-module-cache-path 放项目 .build/modcache，宏编译加 -plugin-path
  "$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"；
  直接 ./build.sh 即可产出 build/picocap 与 build/PicoCap.app。
- pico-cli 在 ~/.npm-global/bin，node 在 /usr/local/bin/node，GUI 应用按绝对路径解析。
- git push 需走本地代理：git -c http.proxy=http://127.0.0.1:7890
  -c https.proxy=http://127.0.0.1:7890 push（直连 github.com:443 会超时）。
- 运行日志在 ~/Desktop/PicoCaptures/app.log。

本次任务（实现设备文件 CRUD 的 D 操作，方案见 PLAN.md「删除功能计划」）：
0. 服务层加 DeviceService.delete(device:remotePath:)，命令
   pico-cli files rm <path> --device <dev> --yes；永不传 --allow-dangerous-path；
1. DeviceModel.deleteEntries 复用 Phase 状态机，删完重新列当前目录刷新
   entries 并清理 pulledFiles/thumbnails/pullStates，全链路写 app.log；
2. 视图：行尾红色垃圾桶按钮 + 右键菜单「删除」+ 工具栏「删除选中(n)」，
   统一 .confirmationDialog 二次确认（列文件名、提示不可恢复）；
3. 实证：files push 测试文件 → UI 删除 → files ls 复核；顺带固化
   scripts/devtest.sh 覆盖删除环；
4. 更新 README 与 PLAN 状态，git commit 并 push（记得代理参数）。
```
## 激活提示词（新会话直接粘贴）

```
继续开发 pico-capture 项目（/Users/jup33q/Documents/deepseek-harness/default-workspace/pico-capture），
先读 README.md 与 PLAN.md 恢复上下文。

环境约束：
- 用 Xcode 工具链编译：export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer，
  TMPDIR=/tmp，-module-cache-path 放项目 .build/modcache，宏编译加 -plugin-path
  "$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"；
  直接 ./build.sh 即可产出 build/picocap 与 build/PicoCap.app。
- pico-cli 在 ~/.npm-global/bin，node 在 /usr/local/bin/node，GUI 应用按绝对路径解析。
- 屏幕录制 TCC：PicoCap 需在系统设置→录屏与系统录音 单独授权；运行日志在
  ~/Desktop/PicoCaptures/app.log。

本次任务（按 PLAN.md「下一步计划」顺序）：
0. 优先修按钮全灰 bug：检索设备成功后所有按钮置灰、列表为空
   （服务层已完成但 UI 仍 disabled；在 isBusy/selectedDeviceID 变化处加
   app.log 复现，检查 defer 复位与 @Observable 更新，兜底改显式状态机）；
1. 设备文件页：选中设备后自动检索目录并列出首个目录文件；
2. 文件列表加图片缩略图预览与每文件独立「拉取」按钮、进度条、拉取后在访达中显示；
3. 验证串流截屏页在用户授权后的预览/保存链路（用 app.log 判断 TCC 状态）；
4. 完成后更新 README 与 PLAN 状态。
```
