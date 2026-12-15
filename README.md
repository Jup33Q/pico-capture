# pico-capture — PICO 串流模式下的 Mac 端截屏

> **平台：仅 macOS（14.0+）。** 本项目依赖 ScreenCaptureKit / SwiftUI / AppKit 与
> macOS 的 pico-cli 工具链，**Windows / Linux 无法运行**。
>
> 许可：**MIT**，见 [LICENSE](LICENSE)。

在 PICO 串流（PICO Connect / 串流助手）开启时，从 Mac 端访问 PICO 屏幕并截屏。

两种截屏来源：

1. **窗口截屏（默认）**：定位 Mac 上的 PICO Connect / 串流助手窗口，用 `CGWindowListCreateImage`
   截取窗口内容。需要「屏幕录制」权限。
2. **设备直抓（兜底）**：`--device` 模式调用 `pico-cli capture screenshot`，直接从已连接的
   PICO 设备抓一帧（串流开启时设备处于连接状态）。

## 下载与部署

**方式一：直接下载预编译应用（推荐，无需装 Xcode）**

1. 到 [Releases](../../releases) 下载 `PicoCap.app.zip`（或 `PicoCap.app`）；
2. 解压后把 `PicoCap.app` 拖进「应用程序」，双击打开；
3. 首次运行如提示屏幕录制权限，到「系统设置 → 隐私与安全性 → 录屏与系统录音」勾选 PicoCap。

**方式二：从源码构建（需要 Xcode 命令行工具）**

```bash
git clone https://github.com/Jup33Q/pico-capture.git
cd pico-capture
./build.sh            # 产出 build/picocap 与 build/PicoCap.app
open build/PicoCap.app
```

构建依赖：Xcode（提供 `swiftc` / `iconutil`），macOS 14+ SDK。设备文件功能另需
[pico-cli](https://www.npmjs.com/package/pico-cli) 全局安装（`npm i -g pico-cli`）与一台
已连接的 PICO 设备；纯窗口截屏（CLI `capture`）不需要设备。

## 构建

```bash
./build.sh
```

使用 Xcode 工具链编译（CLT 编译器与 SDK 不匹配），产物：

- `build/picocap` — 命令行工具
- `build/PicoCap.app` — SwiftUI 图形界面应用

## 命令行用法

```bash
build/picocap windows --owner PICO     # 查看 PICO 相关窗口
build/picocap capture                  # 截取最大的 PICO 串流窗口 → ~/Desktop/PicoCaptures/
build/picocap capture --out ~/Desktop/pico.png
build/picocap capture --window-id 102  # 指定窗口号
build/picocap capture --device         # 兜底：pico-cli 直抓设备画面
build/picocap watch --interval 0.5 --max 20   # 循环截屏
```

## SwiftUI 应用

打开 `build/PicoCap.app`，当前只提供**设备文件**一个页面。

> 串流截屏（SCStream 实时预览 + 单张/连拍保存）的功能代码仍保留在
> `CaptureModel` / `StreamingView` 中，但暂时不从 UI 挂载（`ContentView` 不再放
> 串流标签页），即「只留接口、暂时不用」。需要恢复时把 `StreamingView` 加回
> `ContentView` 即可。命令行 `picocap capture/watch` 不受影响，仍可用。

### 设备文件（DCIM 截屏/录屏拉取）

通过 pico-cli（GUI 应用里按绝对路径解析 node + pico-cli，不依赖 PATH）。
**应用启动即自动跑全链路，无需点任何按钮**：刷新设备 → 自动选中首台设备 →
检索截屏/录屏目录 → 自动列出首个目录的文件 → 后台拉图片缩略图。

- `pico-cli device list` 检索设备，Picker 可切换（切换后自动重新检索目录）；
- 「检索截屏/录屏目录」→ `pico-cli shell find /sdcard/DCIM /sdcard/Movies
  /sdcard/Pictures /sdcard/Recordings -maxdepth 3 -type d`，目录名做
  大小写不敏感 + 关键词 + 编辑距离 ≤2 的 typo 容忍匹配
  （如 `Screenshots` / `ScreenRecording` / `screen_recording` 都能命中）；
- 目录按「截屏 / 录屏」分组展示；选中目录 → `pico-cli files ls` 列文件（时间倒序）；
- 文件行：图片显示**缩略图**（自动拉原图到输出目录下 `.thumbs/` 缓存后缩小渲染，
  最多前 24 个、单个 ≤30MB）；视频显示胶片图标与大小；
- 拉取：每行独立「拉取」按钮；顶部「拉取选中 / 拉取全部」，状态栏有**进度条**（n/m）；
  行内状态图标：转圈=拉取中、绿勾=已拉取、红叹号=失败（悬停看原因）；
- 拉取后：行内出现「访达」按钮（**在访达中显示**）；**双击文件行**直接用预览打开
  （未拉取会先拉取再打开）；右键菜单也提供 拉取/打开/在访达中显示；
- 删除（CRUD 的 D）：行尾**红色垃圾桶按钮**、右键「删除」、工具栏「删除选中(n)」
  三个入口统一走 `.confirmationDialog` 二次确认（列出文件名、明确提示设备端删除
  **不可恢复**）；确认后执行 `pico-cli files rm <path> --device <dev> --yes`
  （**永不递归删目录、永不带 --allow-dangerous-path**）；删除后自动重新列当前目录
  刷新列表并清理已拉取/缩略图缓存；行内状态：删除中转圈、失败红叹号（悬停看原因）；
- 输出到 `~/Desktop/PicoCaptures/device/<设备号>/<目录名>/`；
- 「打开输出目录」在访达中打开该目录；「复制路径」把该目录路径复制到剪贴板
  （未选中目录时复制根输出目录 `~/Desktop/PicoCaptures/`），方便粘贴到终端或其他地方；
- 运行日志写在 `~/Desktop/PicoCaptures/app.log`。

诊断约定：UI 状态机（idle/busy）的每次切换、设备/目录/文件列表变化、每次
pico-cli 调用、重入拒绝（busy-reject）都写 app.log；复现 UI 问题时直接看日志
即可定位卡在哪个状态。pico-cli 调用带 130s 硬超时兜底，进程挂死不会永久 busy。

注意：`find` 个别子目录无读权限会返回非 0，pico-cli 判 FAILED，
命令末尾已用 `; true` 归零。

### 构建说明

- 宏插件（SwiftUI/Observation）在沙箱环境下需要 `TMPDIR=/tmp` 与 `-plugin-path`
  （build.sh 已处理）；
- `-DPICOCAP_HEADLESS` 可编译不含 SwiftUI 模型/视图的服务层，用于命令行集成测试。
- 集成测试：`scripts/devtest.sh` 用与 GUI 相同的 `DeviceService`/`DeviceModel`
  代码跑设备文件全链路（devices → 检索目录 → 列文件 → push 测试文件 → 列表可见 →
  pull → 删除 → files ls 双重复核），日志链路同步写 app.log。

首次运行若截屏失败，到「系统设置 → 隐私与安全性 → 屏幕录制」中勾选 PicoCap（或终端），
然后重启应用/终端。

## 代码约定

SwiftUI 部分遵循 kimi-code 的 `swiftui-specialist` 技能（Apple 官方最佳实践）：
`@Observable` 模型、窗口号作稳定 `id`、视图按职责拆分、无 `AnyView`、条件修饰符用三元。

## 应用图标

图标由 `tools/make_icon.py` 程序化生成（Pillow + numpy）：深蓝→紫渐变圆角底、
白色 VR 头显面罩、青色取景器角框、右上红色录制点。`build.sh` 会自动把
`assets/PicoCap.icns` 嵌入 app bundle。重新生成：

```bash
python3 tools/make_icon.py --iconset   # 需 Pillow / numpy
```

## 许可

[MIT](LICENSE) © 2026 Jup33Q
