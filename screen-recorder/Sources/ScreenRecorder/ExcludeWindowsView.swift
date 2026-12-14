import AppKit
import ScreenCaptureKit
import SwiftUI

/// 让用户勾选「全屏录制时不要录进去的 App」（复选框多选）
struct ExcludeWindowsView: View {
    @Environment(\.presentationMode) private var presentationMode

    struct AppRow: Identifiable {
        let id: String      // bundle id
        let name: String
        let bundleID: String
        let icon: NSImage?
        let windowCount: Int
    }

    @State private var apps: [AppRow] = []
    @State private var selected: Set<String> = []
    @State private var loading = true
    @State private var errorMessage = ""

    var onDone: (Set<String>) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择在全屏录制时【不录入】的 App")
                .font(.headline)
            Text("可勾选多个。只有「有可见窗口」的 App 排除后才有效果。")
                .font(.subheadline)
                .foregroundColor(.secondary)

            if loading {
                ProgressView("正在获取应用列表…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !errorMessage.isEmpty {
                Text(errorMessage)
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(apps) { app in
                            HStack(spacing: 10) {
                                if let icon = app.icon {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .frame(width: 26, height: 26)
                                        .clipShape(RoundedRectangle(cornerRadius: 5))
                                } else {
                                    Image(systemName: "app")
                                        .frame(width: 26, height: 26)
                                        .foregroundColor(.secondary)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(app.name.isEmpty ? app.bundleID : app.name)
                                        .lineLimit(1)
                                    HStack(spacing: 4) {
                                        Text(app.bundleID)
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                        if app.windowCount > 0 {
                                            Text("\(app.windowCount) 个窗口")
                                                .font(.caption2)
                                                .foregroundColor(.blue)
                                        } else {
                                            Text("无可见窗口")
                                                .font(.caption2)
                                                .foregroundColor(.red)
                                        }
                                    }
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { selected.contains(app.id) },
                                    set: { on in
                                        if on { selected.insert(app.id) } else { selected.remove(app.id) }
                                    }
                                ))
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                            }
                            .padding(.vertical, 3)
                            .padding(.horizontal, 6)
                            .contentShape(Rectangle())
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(minHeight: 320)
                Text("已选择 \(selected.count) 个 App")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            HStack {
                Spacer()
                Button("全选") {
                    selected = Set(apps.map { $0.id })
                }
                Button("清除选择") {
                    selected.removeAll()
                }
                Button("取消") {
                    presentationMode.wrappedValue.dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("保存") {
                    onDone(selected)
                    presentationMode.wrappedValue.dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 500, height: 520)
        .preferredColorScheme(.dark)
        .tint(Color(red: 0.0, green: 0.85, blue: 1.0))
        .onAppear(perform: load)
    }

    private func load() {
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                var seen = Set<String>()
                var list: [AppRow] = []
                let allApps = content.applications.sorted {
                    ($0.applicationName ?? "") < ($1.applicationName ?? "")
                }
                for a in allApps {
                    let bid = a.bundleIdentifier ?? ""
                    guard !bid.isEmpty, !seen.contains(bid) else { continue }
                    seen.insert(bid)
                    // 用系统本地化名称（中文 App 显示中文名），并取图标
                    let running = NSRunningApplication(processIdentifier: a.processID)
                    let name = running?.localizedName ?? a.applicationName ?? ""
                    var icon: NSImage?
                    if let bundleURL = running?.bundleURL {
                        icon = NSWorkspace.shared.icon(forFile: bundleURL.path)
                    }
                    let winCount = content.windows.filter { $0.owningApplication?.bundleIdentifier == bid }.count
                    list.append(AppRow(id: bid, name: name, bundleID: bid, icon: icon, windowCount: winCount))
                }
                // 有窗口的排在前面
                list.sort { $0.windowCount > $1.windowCount }
                await MainActor.run {
                    apps = list
                    selected = Recorder.shared.excludedAppIDs.intersection(list.map { $0.id })
                    loading = false
                    errorMessage = ""
                }
            } catch {
                await MainActor.run {
                    loading = false
                    errorMessage = "无法获取应用列表：\(error.localizedDescription)"
                }
            }
        }
    }
}
