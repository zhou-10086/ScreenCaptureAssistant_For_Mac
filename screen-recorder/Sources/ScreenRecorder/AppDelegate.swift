import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {

    private var statusItem: NSStatusItem!
    private var startFullItem: NSMenuItem!
    /// 录制开始相关的菜单项（录制中禁用，防止重复开始）
    private var recordingStartItems: [NSMenuItem] = []
    private var timer: Timer?
    private var editorWindow: NSWindow?
    private var excludeWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var welcomeWindow: NSWindow?
    private let picker = SelectionController()
    // 定时录制 / 限时自动停止 / 长时间提醒
    private var scheduleWindow: NSWindow?
    private var scheduleTimer: Timer?
    private var scheduleDate: Date?
    private var scheduledMode: SchedulePanelView.ScheduleMode?
    private var scheduleCancelItem: NSMenuItem?
    private var pendingLimitForStart: Double?
    private var autoStopLimit: Double = 0
    private var reminderDone = false
    private var latestRecordingURL: URL?

    // MARK: - 启动

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        buildMenu()
        Recorder.shared.onStateChange = { [weak self] in
            self?.updateMenuState()
            self?.updateControlBar()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateStatusTitle()
        }
        GlobalHotkeys.shared.start() // 全局快捷键：⌥⌘R 开始/停止 等
        updateMenuState()
        if ProcessInfo.processInfo.arguments.contains("--self-test")
            || ProcessInfo.processInfo.arguments.contains("--self-test-audio")
            || ProcessInfo.processInfo.arguments.contains("--self-test-window")
            || ProcessInfo.processInfo.arguments.contains("--self-test-repeat") {
            runSelfTest()
        } else {
            showWelcomeIfNeeded()
        }
    }

    /// 自测模式：自动录制 6 秒全屏 / 纯音频 / 指定窗口，用于验证真实录制流程
    private func runSelfTest() {
        let audioOnly = ProcessInfo.processInfo.arguments.contains("--self-test-audio")
        let windowTest = ProcessInfo.processInfo.arguments.contains("--self-test-window")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if audioOnly {
                Recorder.shared.startAudioOnly()
            } else if windowTest {
                // 录制窗口（复现/验证「窗口录制黑屏」问题）
                let args = ProcessInfo.processInfo.arguments
                if let idx = args.firstIndex(of: "--self-test-window"), idx + 1 < args.count, let wid = UInt32(args[idx + 1]) {
                    Recorder.shared.start(mode: .window(CGWindowID(wid)))
                } else if let idx = args.firstIndex(of: "--self-test-pid"), idx + 1 < args.count, let pid = Int32(args[idx + 1]) {
                    // 录制某个 App 的最大窗口（按 pid 找）
                    Task {
                        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return }
                        if let win = content.windows.filter({ $0.owningApplication?.processID == pid && $0.isOnScreen })
                            .max(by: { ($0.frame.width * $0.frame.height) < ($1.frame.width * $1.frame.height) }) {
                            recLog("SELFTEST-WINDOW: 录制 pid=\(pid) 窗口 #\(win.windowID) frame=\(win.frame)")
                            Recorder.shared.start(mode: .window(win.windowID))
                        } else {
                            recLog("SELFTEST-WINDOW: pid=\(pid) 没有可录制窗口")
                        }
                    }
                } else {
                    Task {
                        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
                            recLog("SELFTEST-WINDOW: 获取可录制内容失败")
                            return
                        }
                        let selfPID = ProcessInfo.processInfo.processIdentifier
                        // 跳过 Dock/桌面等特殊窗口，挑最大的普通应用窗口
                        let candidates = content.windows.filter { win in
                            guard let app = win.owningApplication, app.processID != selfPID, win.isOnScreen else { return false }
                            let name = app.applicationName
                            return name != "程序坞" && name != "Dock" && name != "Window Server"
                        }
                        if let win = candidates.max(by: { ($0.frame.width * $0.frame.height) < ($1.frame.width * $1.frame.height) }) {
                            recLog("SELFTEST-WINDOW: 录制窗口 #\(win.windowID) \(win.owningApplication?.applicationName ?? "?") frame=\(win.frame)")
                            Recorder.shared.start(mode: .window(win.windowID))
                        } else {
                            recLog("SELFTEST-WINDOW: 没有找到可录制的窗口")
                        }
                    }
                }
            } else {
                Recorder.shared.start(mode: .fullScreen)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 9) {
            Recorder.shared.stop { url in
                recLog("SELFTEST: 保存结果 -> \(url?.path ?? "nil")")
                if ProcessInfo.processInfo.arguments.contains("--self-test-repeat"), url != nil {
                    recLog("SELFTEST-REPEAT: 首次保存后 canStart=\(Recorder.shared.canStart)")
                    Recorder.shared.start(mode: .fullScreen)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                        Recorder.shared.stop { secondURL in
                            recLog("SELFTEST-REPEAT: 第二次保存 -> \(secondURL?.path ?? "nil") canStart=\(Recorder.shared.canStart)")
                            NSApp.terminate(nil)
                        }
                    }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        NSApp.terminate(nil)
                    }
                }
            }
        }
    }

    // 再次点击应用图标时（已运行状态）重新弹出提示窗口
    // 再次点击应用图标（已运行状态）时打开主设置页面（客户端页面）
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return true
    }

    private func showWelcomeIfNeeded() {
        if UserDefaults.standard.bool(forKey: "hideWelcome") { return }
        showWelcome()
    }

    private func showWelcome() {
        if welcomeWindow == nil {
            let hosting = NSHostingController(rootView: WelcomeView(onDone: { [weak self] in
                self?.welcomeWindow?.orderOut(nil)
            }))
            let win = NSWindow(contentViewController: hosting)
            win.title = "录屏助手"
            win.styleMask = [.titled, .closable]
            win.isReleasedWhenClosed = false
            win.level = .floating
            win.appearance = NSAppearance(named: .darkAqua)
            win.center()
            welcomeWindow = win
        }
        NSApp.activate(ignoringOtherApps: true)
        welcomeWindow?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        cancelScheduledRecording()
        guard Recorder.shared.isRecording else { return .terminateNow }
        // 正在录制：先保存再退出，避免视频丢失
        showSavingIndicator()
        Recorder.shared.stop { _ in
            DispatchQueue.main.async {
                self.hideSavingIndicator()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    private var savingWindow: NSWindow?

    private func showSavingIndicator() {
        if savingWindow == nil {
            let hosting = NSHostingController(rootView: SavingView())
            let win = NSWindow(contentViewController: hosting)
            win.styleMask = [.borderless]
            win.isOpaque = false
            win.backgroundColor = .clear
            win.level = .floating
            win.center()
            win.isReleasedWhenClosed = false
            savingWindow = win
        }
        savingWindow?.makeKeyAndOrderFront(nil)
    }

    private func hideSavingIndicator() {
        savingWindow?.orderOut(nil)
    }

    // MARK: - 状态栏

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem.button {
            if let img = NSImage(systemSymbolName: "video", accessibilityDescription: "录屏助手") {
                img.isTemplate = true
                btn.image = img
            }
            btn.imagePosition = .imageLeading
            btn.title = ""
        }
        // 设置 menu 后点击图标会自动弹出菜单
    }

    private func updateStatusTitle() {
        guard let btn = statusItem.button else { return }
        if Recorder.shared.isRecording {
            let t = formatTime(Recorder.shared.currentElapsed())
            btn.title = " ● \(t)"
            // 录制时长：到点自动停止并保存
            if autoStopLimit > 0, Recorder.shared.currentElapsed() >= autoStopLimit {
                autoStopLimit = 0
                stopRecording()
                return
            }
            // 长时间录制提醒
            let remHours = UserDefaults.standard.integer(forKey: "reminderHours")
            if remHours > 0, !reminderDone, Recorder.shared.currentElapsed() >= Double(remHours) * 3600 {
                reminderDone = true
                alert(title: "录制提醒", message: "已录制 \(remHours) 小时，请注意磁盘剩余空间。", style: .informational)
            }
        } else {
            btn.title = ""
        }
    }

    // MARK: - 菜单

    // MARK: - 菜单（只保留高频操作；其余设置全部放在「打开系统设置」主页面里）

    private func buildMenu() {
        let menu = NSMenu()

        func makeStartItem(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            recordingStartItems.append(item)
            return item
        }

        startFullItem = makeStartItem("开始录制（全屏）", #selector(startFullScreen), "f")
        startFullItem.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(startFullItem)

        menu.addItem(makeStartItem("录制指定窗口…", #selector(pickWindow), "w"))
        menu.addItem(makeStartItem("录制指定区域…", #selector(pickRegion), "r"))
        menu.addItem(makeStartItem("录制声音（纯音频）", #selector(startAudioRecording), "d"))

        menu.addItem(withTitle: "查看最近录制文件", action: #selector(revealLatestRecording), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "视频编辑…", action: #selector(openEditor), keyEquivalent: "v")
            .target = self
        menu.addItem(withTitle: "打开系统设置…", action: #selector(openSettings), keyEquivalent: "")
            .target = self

        menu.addItem(.separator())
        menu.addItem(withTitle: "退出录屏助手", action: #selector(quit), keyEquivalent: "q")
            .target = self

        statusItem.menu = menu
    }

    private func updateMenuState() {
        let recording = Recorder.shared.isRecording
        // 会话级限时：定时录制带过来的优先，否则用默认「录制时长」
        if recording {
            if let l = pendingLimitForStart {
                autoStopLimit = l
                pendingLimitForStart = nil
            } else {
                autoStopLimit = UserDefaults.standard.double(forKey: "recordLimitSeconds")
            }
        } else {
            autoStopLimit = 0
            reminderDone = false
        }
        for item in recordingStartItems {
            item.isEnabled = Recorder.shared.canStart
        }
        updateStatusTitle()
    }

    // MARK: - 动作

    @objc private func startFullScreen() {
        beginWithCountdown(mode: .fullScreen)
    }

    @objc private func pickWindow() {
        picker.begin(kind: .window) { result in
            if case .window(let id) = result {
                self.beginWithCountdown(mode: .window(id))
            }
        }
    }

    @objc private func pickRegion() {
        picker.begin(kind: .region) { result in
            if case .region(let rect, let displayID) = result {
                self.beginWithCountdown(mode: .region(rect, displayID))
            }
        }
    }

    /// 按设置的倒计时开始录制
    private func beginWithCountdown(mode: RecordMode) {
        let cd = UserDefaults.standard.integer(forKey: "countdownSeconds")
        if cd > 0 {
            CountdownController.shared.start(seconds: cd) {
                Recorder.shared.start(mode: mode)
            }
        } else {
            Recorder.shared.start(mode: mode)
        }
    }

    @objc func openExcludePanel() {
        excludeWindow?.close()
        let hosting = NSHostingController(rootView: ExcludeWindowsView { ids in
            Recorder.shared.excludedAppIDs = ids
            self.updateMenuState()
        })
        let win = NSWindow(contentViewController: hosting)
        win.title = "排除应用"
        win.styleMask = [.titled, .closable]
        win.isReleasedWhenClosed = false
        win.level = .floating
        win.appearance = NSAppearance(named: .darkAqua)
        win.delegate = self
        excludeWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.center()
        win.makeKeyAndOrderFront(nil)
    }

    // MARK: - 新增功能

    /// 纯音频录制（声音录制）
    @objc private func startAudioRecording() {
        Recorder.shared.startAudioOnly()
    }

    /// 定时录制面板
    @objc func openSchedulePanel() {
        scheduleWindow?.close()
        let hosting = NSHostingController(rootView: SchedulePanelView(
            onClose: { [weak self] in self?.scheduleWindow?.close() },
            onSchedule: { [weak self] date, mode, limitMinutes in
                self?.scheduleWindow?.close()
                self?.scheduleRecording(at: date, mode: mode, limitMinutes: limitMinutes)
            }))
        let win = NSWindow(contentViewController: hosting)
        win.title = "定时录制"
        win.styleMask = [.titled, .closable]
        win.isReleasedWhenClosed = false
        win.level = .floating
        win.appearance = NSAppearance(named: .darkAqua)
        win.delegate = self
        scheduleWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.center()
        win.makeKeyAndOrderFront(nil)
    }

    private func scheduleRecording(at date: Date, mode: SchedulePanelView.ScheduleMode, limitMinutes: Int) {
        cancelScheduledRecording()
        scheduleDate = date
        scheduledMode = mode
        let interval = max(5, date.timeIntervalSinceNow)
        let limitSec = Double(limitMinutes * 60)
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        scheduleTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            self?.fireScheduledRecording(limitSec: limitSec)
        }
        scheduleCancelItem = statusItem.menu?.insertItem(
            withTitle: "取消定时录制（\(f.string(from: date)) 开始）",
            action: #selector(cancelScheduledRecordingAction),
            keyEquivalent: "",
            at: 0)
        scheduleCancelItem?.target = self
        alert(title: "已定时", message: "将在 \(f.string(from: date)) 自动开始\(mode.rawValue)。\n可在菜单顶部取消。", style: .informational)
    }

    private func fireScheduledRecording(limitSec: Double) {
        scheduleTimer = nil
        scheduleDate = nil
        if let item = scheduleCancelItem {
            item.menu?.removeItem(item)
            scheduleCancelItem = nil
        }
        let m = scheduledMode ?? .fullScreen
        scheduledMode = nil
        pendingLimitForStart = limitSec > 0 ? limitSec : nil
        switch m {
        case .fullScreen:
            beginWithCountdown(mode: .fullScreen)
        case .audio:
            Recorder.shared.startAudioOnly()
        }
    }

    @objc private func cancelScheduledRecordingAction() {
        cancelScheduledRecording()
    }

    private func cancelScheduledRecording() {
        scheduleTimer?.invalidate()
        scheduleTimer = nil
        scheduleDate = nil
        scheduledMode = nil
        if let item = scheduleCancelItem {
            item.menu?.removeItem(item)
            scheduleCancelItem = nil
        }
    }

    /// 全局快捷键触发的停止（与菜单停止行为一致）
    func stopRecordingFromHotkey() {
        stopRecording()
    }

    @objc private func pauseRecording() {
        if Recorder.shared.isPaused {
            Recorder.shared.resume()
        } else {
            Recorder.shared.pause()
        }
    }

    @objc func stopRecording() {
        Recorder.shared.stop { url in
            if let url = url {
                self.latestRecordingURL = url
                self.statusItem.button?.toolTip = "已保存：\(url.lastPathComponent)"
            } else if !Recorder.shared.shouldSuppressSaveError {
                alert(title: "保存失败", message: "录制内容未能保存，请重试。")
            }
            Recorder.shared.shouldSuppressSaveError = false
        }
    }

    @objc private func revealLatestRecording() {
        if let url = latestRecordingURL {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(Recorder.destinationURL().deletingLastPathComponent())
        }
    }

    /// 打开主设置页面（客户端页面）：菜单栏里没放的设置都在这里调节
    @objc func openSettings() {
        settingsWindow?.close()
        let hosting = NSHostingController(rootView: SettingsView(
            onOpenExclude: { [weak self] in self?.openExcludePanel() },
            onOpenSchedule: { [weak self] in self?.openSchedulePanel() },
            onOpenEditor: { [weak self] in self?.openEditor() },
            onCheckPermissions: { [weak self] in self?.checkPermissions() },
            onClose: { [weak self] in self?.settingsWindow?.close() }
        ))
        let win = NSWindow(contentViewController: hosting)
        win.title = "录屏助手 · 设置中心"
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.appearance = NSAppearance(named: .darkAqua)
        win.setContentSize(NSSize(width: 640, height: 760))
        win.isReleasedWhenClosed = false
        win.delegate = self
        settingsWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.center()
        win.makeKeyAndOrderFront(nil)
    }

    @objc func openEditor() {
        openEditorWindow(selecting: nil)
    }

    func openEditorWindow(selecting url: URL?) {
        editorWindow?.close()
        let hosting = NSHostingController(rootView: EditorView(initialSelectionURL: url))
        let win = NSWindow(contentViewController: hosting)
        win.title = "视频编辑"
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.appearance = NSAppearance(named: .darkAqua)
        win.setContentSize(NSSize(width: 980, height: 620))
        win.isReleasedWhenClosed = false
        win.delegate = self
        editorWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    /// 录制中笔记开关
    func toggleNotes() {
        NoteOverlayController.shared.toggle()
    }

    /// 录制状态变化时显示/隐藏悬浮控制条
    private func updateControlBar() {
        if Recorder.shared.isRecording {
            ControlBarController.shared.show()
        } else {
            ControlBarController.shared.hide()
            NoteOverlayController.shared.hide()
        }
    }

    @objc func checkPermissions() {
        let screenOK = CGPreflightScreenCaptureAccess()
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let micText: String
        switch mic {
        case .authorized: micText = "已授权 ✅"
        case .denied, .restricted: micText = "未授权 ❌（可在系统设置中开启）"
        case .notDetermined: micText = "尚未请求"
        @unknown default: micText = "未知"
        }
        var msg = "屏幕录制权限：\(screenOK ? "已授权 ✅" : "未授权 ❌")\n麦克风权限：\(micText)"
        if screenOK {
            alert(title: "权限状态", message: msg, style: .informational)
            return
        }
        msg += "\n\n请到「系统设置 → 隐私与安全性 → 屏幕录制」打开「录屏助手」的开关。打开开关后通常需要重启应用才会生效。"
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "屏幕录制权限未开启"
        a.informativeText = msg
        a.addButton(withTitle: "重启应用")
        a.addButton(withTitle: "打开系统设置")
        a.addButton(withTitle: "取消")
        switch a.runModal() {
        case .alertFirstButtonReturn:
            relaunchApp()
        case .alertSecondButtonReturn:
            openScreenRecordingSettings()
        default:
            break
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        if let w = notification.object as? NSWindow, w === settingsWindow {
            settingsWindow = nil
        }
        if let w = notification.object as? NSWindow, w === editorWindow {
            editorWindow = nil
        }
        if let w = notification.object as? NSWindow, w === excludeWindow {
            excludeWindow = nil
        }
        if let w = notification.object as? NSWindow, w === scheduleWindow {
            scheduleWindow = nil
        }
    }
}
