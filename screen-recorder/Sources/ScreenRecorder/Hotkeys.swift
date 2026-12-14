import AppKit

/// 全局快捷键：不用打开菜单，随时开始 / 暂停 / 停止
/// ⌥⌘R 开始录制（按上次模式；录制中则停止并保存）
/// ⌥⌘P 暂停 / 继续
/// ⌥⌘S 停止并保存
/// ⌥⌘X 停止并丢弃（不保存）
final class GlobalHotkeys {
    static let shared = GlobalHotkeys()
    private var monitor: Any?

    // ANSI keyCodes
    private let keyR: UInt16 = 15
    private let keyP: UInt16 = 35
    private let keyS: UInt16 = 1
    private let keyX: UInt16 = 7

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event)
        }
    }

    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
    }

    private func handle(_ event: NSEvent) {
        guard !event.isARepeat else { return }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags == [.command, .option] else { return }
        let rec = Recorder.shared
        switch event.keyCode {
        case keyR:
            DispatchQueue.main.async {
                if rec.isRecording {
                    (NSApp.delegate as? AppDelegate)?.stopRecordingFromHotkey()
                } else if let session = rec.lastSession {
                    switch session {
                    case .screen(let mode): rec.start(mode: mode)
                    case .audio: rec.startAudioOnly()
                    }
                } else {
                    rec.start(mode: .fullScreen)
                }
            }
        case keyP:
            DispatchQueue.main.async {
                guard rec.isRecording else { return }
                if rec.isPaused { rec.resume() } else { rec.pause() }
            }
        case keyS:
            DispatchQueue.main.async {
                if rec.isRecording {
                    (NSApp.delegate as? AppDelegate)?.stopRecordingFromHotkey()
                }
            }
        case keyX:
            DispatchQueue.main.async {
                if rec.isRecording {
                    rec.stopAndDiscard()
                }
            }
        default:
            break
        }
    }
}
