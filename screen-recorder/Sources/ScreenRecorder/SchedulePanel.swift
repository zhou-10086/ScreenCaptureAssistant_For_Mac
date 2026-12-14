import SwiftUI

/// 定时录制面板：到点自动开始录制
struct SchedulePanelView: View {
    let onClose: () -> Void
    let onSchedule: (Date, ScheduleMode, Int) -> Void

    enum ScheduleMode: String, CaseIterable, Identifiable {
        case fullScreen = "全屏录制"
        case audio = "声音录制"
        var id: String { rawValue }
    }

    @State private var date = Date().addingTimeInterval(120)
    @State private var mode: ScheduleMode = .fullScreen
    @State private var limitMinutes: Int = 0 // 0 = 不限制（分钟）

    private let accent = Color(red: 0.0, green: 0.85, blue: 1.0)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "clock.badge")
                    .font(.title2)
                    .foregroundColor(accent)
                Text("定时录制")
                    .font(.title3.bold())
            }
            Text("到设定时间后自动开始录制，无需守在电脑前。")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            DatePicker("开始时间", selection: $date, displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.field)

            Picker("录制内容", selection: $mode) {
                ForEach(ScheduleMode.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }

            Picker("自动停止", selection: $limitMinutes) {
                Text("不限制").tag(0)
                Text("1 分钟").tag(1)
                Text("3 分钟").tag(3)
                Text("5 分钟").tag(5)
                Text("10 分钟").tag(10)
                Text("30 分钟").tag(30)
                Text("1 小时").tag(60)
            }

            HStack {
                Spacer()
                Button("取消") {
                    onClose()
                }
                .keyboardShortcut(.cancelAction)
                Button("确定定时") {
                    onSchedule(date, mode, limitMinutes)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(accent)
            }
        }
        .padding(22)
        .frame(width: 400)
        .preferredColorScheme(.dark)
    }
}
