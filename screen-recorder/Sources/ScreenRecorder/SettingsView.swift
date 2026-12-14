import AppKit
import SwiftUI

// MARK: - 主设置页面（客户端页面）
// 菜单栏只保留高频操作，这里集中放置全部可调选项。

struct SettingsView: View {
    let onOpenExclude: () -> Void
    let onOpenSchedule: () -> Void
    let onOpenEditor: () -> Void
    let onCheckPermissions: () -> Void
    let onClose: () -> Void

    private let accent = Color(red: 0.0, green: 0.85, blue: 1.0)

    // 声音与画面
    @State private var sysAudio = Recorder.shared.recordSystemAudio
    @State private var mic = Recorder.shared.recordMicrophone
    @State private var cursor = Recorder.shared.showCursor
    // 画面质量
    @State private var quality = Recorder.shared.quality
    @State private var fps = Recorder.shared.frameRate
    // 开始与停止
    @State private var countdown = UserDefaults.standard.integer(forKey: "countdownSeconds")
    @State private var limit = UserDefaults.standard.double(forKey: "recordLimitSeconds")
    @State private var reminder = UserDefaults.standard.integer(forKey: "reminderHours")
    // 排除
    @State private var excluded: [String] = []
    // 保存与系统
    @State private var savePath = videoFolderURL().path
    @State private var launchAtLogin = isLaunchAtLoginEnabled()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    soundSection
                    qualitySection
                    timingSection
                    scheduleSection
                    excludeSection
                    hotkeySection
                    saveSection
                    otherSection
                }
                .padding(18)
            }
        }
        .frame(minWidth: 620, minHeight: 760)
        .background(Color.black.opacity(0.35))
        .preferredColorScheme(.dark)
        .tint(accent)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: .recorderSettingsDidChange)) { _ in
            refresh()
        }
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.0, green: 0.5, blue: 1.0),
                                                  Color(red: 0.0, green: 0.85, blue: 1.0)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 46, height: 46)
                Image(systemName: "video.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("录屏助手")
                    .font(.title2.bold())
                Text("设置中心 · 声音 / 画面 / 录制选项都可以在这里调节")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button("完成") { onClose() }
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.04))
    }

    // MARK: - 分组

    private func group<Content: View>(_ title: String, image: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: image)
                .font(.headline)
                .foregroundColor(accent)
            content()
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.05)))
        }
    }

    private func toggleRow(_ title: String, _ subtitle: String, binding: Binding<Bool>, onChange: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { binding.wrappedValue },
                             set: { v in binding.wrappedValue = v; onChange(v) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .toggleStyle(.switch)
    }

    private func pickerRow<T: Hashable>(_ title: String, options: [(T, String)], value: Binding<T>, onChange: @escaping (T) -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            Picker("", selection: Binding(get: { value.wrappedValue },
                                          set: { v in value.wrappedValue = v; onChange(v) })) {
                ForEach(options, id: \.0) { opt in
                    Text(opt.1).tag(opt.0)
                }
            }
            .labelsHidden()
            .frame(width: 190)
        }
    }

    // MARK: - 声音与画面

    private var soundSection: some View {
        group("声音与画面", image: "speaker.wave.2.fill") {
            VStack(spacing: 12) {
                toggleRow("录制系统声音", "录下电脑里播放的声音（视频、音乐、会议）",
                          binding: $sysAudio) { on in Recorder.shared.recordSystemAudio = on }
                Divider().opacity(0.5)
                toggleRow("录制麦克风声音", "优先使用 Mac 内置麦克风或有线麦克风，保持蓝牙耳机正常播放",
                          binding: $mic) { on in Recorder.shared.setMicrophoneEnabled(on) }
                Divider().opacity(0.5)
                toggleRow("显示鼠标光标", "把鼠标指针一起录进画面",
                          binding: $cursor) { on in Recorder.shared.showCursor = on }
            }
        }
    }

    private var qualitySection: some View {
        group("画面质量", image: "4k.tv.fill") {
            VStack(spacing: 12) {
                pickerRow("清晰度",
                          options: QualityPreset.allCases.map { ($0, $0.label) },
                          value: $quality) { q in Recorder.shared.quality = q }
                Divider().opacity(0.5)
                pickerRow("帧率（每秒画面数）",
                          options: [(60, "60 帧/秒"), (30, "30 帧/秒"), (24, "24 帧/秒"), (15, "15 帧/秒")],
                          value: $fps) { f in Recorder.shared.frameRate = f }
            }
        }
    }

    private var timingSection: some View {
        group("开始与停止", image: "timer") {
            VStack(spacing: 12) {
                pickerRow("开始前倒计时",
                          options: [(0, "关闭"), (3, "3 秒"), (5, "5 秒"), (10, "10 秒")],
                          value: $countdown) { v in UserDefaults.standard.set(v, forKey: "countdownSeconds") }
                Divider().opacity(0.5)
                pickerRow("到点自动停止",
                          options: [(0, "关闭"), (30, "30 秒"), (60, "1 分钟"), (180, "3 分钟"),
                                    (300, "5 分钟"), (600, "10 分钟"), (1800, "30 分钟"), (3600, "1 小时")],
                          value: $limit) { v in UserDefaults.standard.set(v, forKey: "recordLimitSeconds") }
                Divider().opacity(0.5)
                pickerRow("录制提醒",
                          options: [(0, "从不"), (1, "1 小时"), (2, "2 小时"), (3, "3 小时")],
                          value: $reminder) { v in UserDefaults.standard.set(v, forKey: "reminderHours") }
                Text("「录制提醒」：当一次录制持续到设定时长（如 1 小时）时，弹出提醒告诉你注意磁盘剩余空间；提醒不会停止录制。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var scheduleSection: some View {
        group("定时录制", image: "calendar.badge.clock") {
            HStack {
                Text("到设定时间自动开始录制，无需守在电脑前")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("设置定时录制…") { onOpenSchedule() }
                    .controlSize(.large)
            }
        }
    }

    private var excludeSection: some View {
        group("排除应用（全屏 / 区域录制时不录进去）", image: "eye.slash.fill") {
            VStack(alignment: .leading, spacing: 10) {
                Text(excluded.isEmpty ? "尚未排除任何 App" : excluded.map { appDisplayName(forBundleID: $0) }.joined(separator: "、"))
                    .font(.callout)
                    .foregroundColor(excluded.isEmpty ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("选择要排除的 App…") { onOpenExclude() }
                        .controlSize(.large)
                    Button("清除全部排除") {
                        Recorder.shared.excludedAppIDs = []
                    }
                    .controlSize(.large)
                    .disabled(excluded.isEmpty)
                    Spacer()
                }
                Text("被排除的 App 窗口会在画面中显示为桌面空白，不会被录进去。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var hotkeySection: some View {
        group("全局快捷键", image: "keyboard") {
            Text("开始 / 停止：⌥⌘R    暂停 / 继续：⌥⌘P    停止并保存：⌥⌘S    停止并丢弃：⌥⌘X")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var saveSection: some View {
        group("保存位置", image: "folder.fill") {
            VStack(alignment: .leading, spacing: 10) {
                Text(savePath)
                    .font(.callout.monospaced())
                    .lineLimit(2)
                    .truncationMode(.middle)
                HStack {
                    Button("更改保存位置…") { chooseFolder() }
                        .controlSize(.large)
                    Button("恢复默认") { resetFolder() }
                        .controlSize(.large)
                    Button("打开视频文件夹") { NSWorkspace.shared.open(videoFolderURL()) }
                        .controlSize(.large)
                    Spacer()
                }
            }
        }
    }

    private var otherSection: some View {
        group("其他", image: "gearshape.fill") {
            VStack(spacing: 12) {
                toggleRow("开机自启动", "登录 Mac 后自动在菜单栏启动录屏助手",
                          binding: $launchAtLogin) { on in setLaunchAtLogin(on); launchAtLogin = isLaunchAtLoginEnabled() }
                Divider().opacity(0.5)
                HStack {
                    Text("屏幕录制 / 麦克风权限检查")
                        .font(.callout)
                    Spacer()
                    Button("检查权限…") { onCheckPermissions() }
                        .controlSize(.large)
                }
                HStack {
                    Text("去 macOS「系统设置」里授权屏幕录制")
                        .font(.callout)
                    Spacer()
                    Button("打开 macOS 授权设置") { openScreenRecordingSettings() }
                        .controlSize(.large)
                }
            }
        }
    }

    // MARK: - 动作

    private func refresh() {
        sysAudio = Recorder.shared.recordSystemAudio
        mic = Recorder.shared.recordMicrophone
        cursor = Recorder.shared.showCursor
        quality = Recorder.shared.quality
        fps = Recorder.shared.frameRate
        countdown = UserDefaults.standard.integer(forKey: "countdownSeconds")
        limit = UserDefaults.standard.double(forKey: "recordLimitSeconds")
        reminder = UserDefaults.standard.integer(forKey: "reminderHours")
        excluded = Recorder.shared.excludedAppIDs.sorted()
        savePath = videoFolderURL().path
        launchAtLogin = isLaunchAtLoginEnabled()
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "选择录制文件的保存位置"
        panel.prompt = "选择"
        panel.directoryURL = URL(fileURLWithPath: savePath)
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            UserDefaults.standard.set(url.path, forKey: "saveFolderPath")
            self.savePath = url.path
        }
    }

    private func resetFolder() {
        UserDefaults.standard.removeObject(forKey: "saveFolderPath")
        savePath = videoFolderURL().path
    }
}
