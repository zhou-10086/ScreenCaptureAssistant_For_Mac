# 开发说明

## 环境

macOS 14+，Swift 5.9+。首次安装编译工具可运行 `xcode-select --install`。项目使用 Swift Package Manager，可在 Xcode 中打开 `Package.swift`，或运行 `swift build` / `./Scripts/test.sh`。

测试脚本使用独立 Swift 测试程序，无需 XCTest 或完整 Xcode；不会启动 App。

不需要下载第三方 Swift 依赖。ScreenCaptureKit、AVFoundation、AppKit、SwiftUI 和 CoreAudio 均来自系统 SDK。

直接运行命令行二进制可能产生与应用包不同的权限身份；真实录制请用 `./build.sh` 生成的 ZIP 解压后的应用或安装 DMG 后进行。

## 代码导航

- `Recorder.swift`：屏幕/音频采集、权限、写入器、会话启停与保存。
- `AudioMixer.swift`：48 kHz Float32 立体声混音与音频样本封装。
- `AppDelegate.swift` / `Hotkeys.swift`：菜单、窗口、定时、快捷键与保存入口。
- `SelectionController.swift`：窗口和区域选择。
- `ControlBar.swift` / `NoteOverlay.swift`：录制控制条和屏幕批注。
- `SettingsView.swift`：设置中心。
- `EditorView.swift`：MP4 列表、预览、缩略图和片段导出。

## 会话约束

开始时检查 `canStart`，防止启动与保存期间重复启动。停止时先停止采集，排空串行音视频队列，再结束写入、移动文件。成功后释放保存状态再恢复录制入口。不要恢复为成功后调用 `NSAlert.runModal()`。

“重新录制”通过旧会话清理完成回调启动，不应使用固定延时猜测资源是否已释放。

麦克风用独立 AVCaptureSession，避开蓝牙输入；不要为了录音修改系统默认输出设备。改变音频格式或线程处理后，需要验证系统音频、麦克风、两者混合以及无麦克风时的回退。

## 设置与本地数据

设置使用应用 UserDefaults；录制文件在用户选择目录或 `~/Movies/录屏/`；日志在 `~/Library/Logs/录屏助手.log`。登录启动通过用户级 LaunchAgent 实现。不要把这些机器相关文件提交进仓库。

## 验证范围

编译通过不代表硬件路径已验证。单元测试不申请屏幕或麦克风权限；手工/端到端录制测试会访问这些设备，需在自己的桌面上明确启动，详情见 TESTING.md。
