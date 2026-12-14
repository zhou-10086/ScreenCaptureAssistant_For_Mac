import SwiftUI

/// 启动时的欢迎提示窗口：深色科技风
struct WelcomeView: View {
    let onDone: () -> Void
    @AppStorage("hideWelcome") private var hideWelcome = false

    private let accent = Color(red: 0.0, green: 0.85, blue: 1.0)

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.02, green: 0.04, blue: 0.14),
                    Color(red: 0.10, green: 0.03, blue: 0.28),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(accent.opacity(0.12))
                        .frame(width: 84, height: 84)
                    Image(systemName: "video.badge.checkmark")
                        .font(.system(size: 44))
                        .foregroundColor(accent)
                        .shadow(color: accent.opacity(0.7), radius: 14)
                }
                Text("录屏助手已启动")
                    .font(.title2.bold())
                    .foregroundColor(.white)
                Text("点击屏幕右上角菜单栏的【相机图标】\n即可选择录制方式并开始录屏")
                    .multilineTextAlignment(.center)
                    .foregroundColor(.white.opacity(0.7))
                Toggle("下次启动不再显示这个提示", isOn: $hideWelcome)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.85))
                Button("知道了") {
                    onDone()
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(accent)
            }
            .padding(28)
            .frame(width: 360)
        }
        .preferredColorScheme(.dark)
    }
}
