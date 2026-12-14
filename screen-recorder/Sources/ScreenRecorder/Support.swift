import AppKit
import Foundation
import CoreMedia

// MARK: - 时间与系统辅助

/// mach_absolute_time 时钟的 tick 与秒的换算系数
let machTickToSeconds: Double = {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return Double(info.numer) / Double(info.denom) / 1_000_000_000
}()

func hostTimeSeconds(_ t: UInt64) -> Double {
    Double(t) * machTickToSeconds
}

/// ScreenCaptureKit 交付的时间戳是「主机时钟」的 tick（数量级远超 1 秒），
/// 这里统一换算成秒；若本身已是秒则原样返回。
func adjustedSeconds(_ pts: CMTime) -> Double {
    let raw = CMTimeGetSeconds(pts)
    if raw > 1_000_000 { return raw * machTickToSeconds }
    return raw
}

func alert(title: String, message: String, style: NSAlert.Style = .warning) {
    let a = NSAlert()
    a.alertStyle = style
    a.messageText = title
    a.informativeText = message
    a.addButton(withTitle: "好")
    a.runModal()
}

func openScreenRecordingSettings() {
    let candidates = [
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
    ]
    for u in candidates {
        if let url = URL(string: u), NSWorkspace.shared.open(url) { break }
    }
}

func formatTime(_ s: Double) -> String {
    let total = max(0, Int(s.rounded()))
    let h = total / 3600
    let m = (total % 3600) / 60
    let sec = total % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
    return String(format: "%02d:%02d", m, sec)
}

func videoFolderURL() -> URL {
    // 用户自定义保存目录
    if let custom = UserDefaults.standard.string(forKey: "saveFolderPath"),
       !custom.isEmpty {
        let url = URL(fileURLWithPath: custom, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    let base = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies")
    let dir = base.appendingPathComponent("录屏", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// 纯音频录制的文件名（与视频区分开）
func audioDestinationURL() -> URL {
    let dir = videoFolderURL()
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH-mm-ss"
    var url = dir.appendingPathComponent("录音 \(f.string(from: Date())).m4a")
    var i = 1
    while FileManager.default.fileExists(atPath: url.path) {
        url = dir.appendingPathComponent("录音 \(f.string(from: Date())) (\(i)).m4a")
        i += 1
    }
    return url
}

func even(_ v: Int) -> Int {
    max(2, v & ~1)
}

/// 重启当前应用（用于授权后让权限生效）
func relaunchApp() {
    let bundlePath = Bundle.main.bundlePath
    let task = Process()
    task.launchPath = "/bin/sh"
    task.arguments = ["-c", "sleep 1; open \"$APP_PATH\""]
    var env = ProcessInfo.processInfo.environment
    env["APP_PATH"] = bundlePath
    task.environment = env
    do {
        try task.run()
    } catch {
        // 兜底：直接终止
    }
    NSApp.terminate(nil)
}

/// 简易日志（写到 ~/Library/Logs/录屏助手.log，便于排查问题）
func recLog(_ msg: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/录屏助手.log")
    let line = "\(Date()) \(msg)\n"
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile()
        if let d = line.data(using: .utf8) { h.write(d) }
        try? h.close()
    } else {
        try? line.data(using: .utf8)?.write(to: url)
    }
}

/// 始终显示 HH:MM:SS 的计时格式（如 00:00:07）
func formatClock(_ s: Double) -> String {
    let total = max(0, Int(s))
    let h = total / 3600
    let m = (total % 3600) / 60
    let sec = total % 60
    return String(format: "%02d:%02d:%02d", h, m, sec)
}

// MARK: - 设置页面辅助（App 显示名 / 开机自启动 / 设置变更通知）

extension Notification.Name {
    /// 设置被外部窗口修改（如排除列表变化）时发出，主设置页面据此刷新
    static let recorderSettingsDidChange = Notification.Name("recorderSettingsDidChange")
}

/// 根据 bundle id 显示 App 名称（优先中文本地化名称）
func appDisplayName(forBundleID id: String) -> String {
    if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first,
       let name = app.localizedName, !name.isEmpty {
        return name
    }
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
        let name = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? id
        if !name.isEmpty { return name }
    }
    return id
}

/// 是否已开启「开机自启动」（LaunchAgent，自签名应用也能用）
func isLaunchAtLoginEnabled() -> Bool {
    let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/com.local.screenrecorder.plist")
    return FileManager.default.fileExists(atPath: url.path)
}

func setLaunchAtLogin(_ enable: Bool) {
    let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/com.local.screenrecorder.plist")
    let fm = FileManager.default
    if enable {
        let plist: [String: Any] = [
            "Label": "com.local.screenrecorder",
            "ProgramArguments": [Bundle.main.bundlePath],
            "RunAtLoad": true,
        ]
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: url)
        } catch {
            recLog("写入自启动 plist 失败: \(error)")
        }
    } else {
        try? fm.removeItem(at: url)
    }
}
