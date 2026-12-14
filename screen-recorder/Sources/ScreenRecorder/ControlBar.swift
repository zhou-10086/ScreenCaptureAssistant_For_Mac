import AppKit

/// 录制中的悬浮控制条（屏幕右上角）
final class ControlBarController {
    static let shared = ControlBarController()

    private var panel: NSPanel?
    private var timerLabel: NSTextField?
    private var pauseButton: NSButton?
    private var notesButton: NSButton?
    private var refreshTimer: Timer?

    var isVisible: Bool { panel?.isVisible ?? false }

    func show() {
        if panel == nil { buildPanel() }
        positionPanel()
        panel?.orderFrontRegardless()
        startRefreshTimer()
    }

    func hide() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        panel?.orderOut(nil)
    }

    // MARK: - 构建界面

    private func buildPanel() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 44),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .statusBar
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.worksWhenModal = true
        p.isMovableByWindowBackground = true
        p.becomesKeyOnlyIfNeeded = true
        p.appearance = NSAppearance(named: .darkAqua)

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 44))

        // 浅色圆角背景（更精致）
        let bg = NSVisualEffectView(frame: content.bounds)
        bg.material = .hudWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 11
        bg.layer?.cornerCurve = .continuous
        bg.autoresizingMask = [.width, .height]
        content.addSubview(bg)

        // 录制红点（更小）
        let dot = NSView(frame: NSRect(x: 0, y: 0, width: 9, height: 9))
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        dot.layer?.cornerRadius = 4.5

        // 计时（00:00:00）
        let timer = NSTextField(labelWithString: "00:00:00")
        timer.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        timer.textColor = .labelColor
        timerLabel = timer

        // 暂停 / 继续（图标按钮）
        let pause = NSButton(image: NSImage(systemSymbolName: "pause.fill", accessibilityDescription: "暂停")!, target: self, action: #selector(togglePause))
        pause.bezelStyle = .texturedRounded
        pause.imagePosition = .imageOnly
        pause.toolTip = "暂停录制"
        pauseButton = pause

        // 笔记（图标按钮）
        let notes = NSButton(image: NSImage(systemSymbolName: "pencil", accessibilityDescription: "笔记")!, target: self, action: #selector(toggleNotes))
        notes.bezelStyle = .texturedRounded
        notes.imagePosition = .imageOnly
        notes.toolTip = "屏幕笔记"
        notesButton = notes

        // 停止并保存（红色小方块图标，轻量）
        let stop = NSButton(image: NSImage(systemSymbolName: "stop.fill", accessibilityDescription: "停止并保存")!, target: self, action: #selector(stopSave))
        stop.bezelStyle = .texturedRounded
        stop.imagePosition = .imageOnly
        stop.contentTintColor = .systemRed
        stop.toolTip = "停止录制并保存"

        // 更多操作
        let more = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 26, height: 24), pullsDown: true)
        more.addItems(withTitles: ["⋯", "停止录制并保存视频", "停止录制不保存视频", "重新录制（不保存当前）"])
        more.target = self
        more.action = #selector(moreSelected(_:))

        let stack = NSStackView(views: [dot, timer, pause, notes, stop, more])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])

        p.contentView = content
        panel = p
    }

    private func positionPanel() {
        guard let panel = panel,
              let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main else { return }
        let vf = screen.visibleFrame
        let s = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: vf.maxX - s.width - 12, y: vf.maxY - s.height - 6))
    }

    private func startRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.update()
        }
        update()
    }

    private func update() {
        let rec = Recorder.shared
        guard rec.isRecording else { return }
        timerLabel?.stringValue = formatClock(rec.currentElapsed())
        let icon = rec.isPaused ? "play.fill" : "pause.fill"
        pauseButton?.image = NSImage(systemSymbolName: icon, accessibilityDescription: rec.isPaused ? "继续" : "暂停")
        pauseButton?.toolTip = rec.isPaused ? "继续录制" : "暂停录制"
    }

    // MARK: - 按钮动作

    @objc private func togglePause() {
        let rec = Recorder.shared
        if rec.isPaused { rec.resume() } else { rec.pause() }
    }

    @objc private func toggleNotes() {
        (NSApp.delegate as? AppDelegate)?.toggleNotes()
    }

    @objc private func stopSave() {
        (NSApp.delegate as? AppDelegate)?.stopRecording()
    }

    @objc private func moreSelected(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        sender.selectItem(at: 0)
        switch idx {
        case 1: stopSave()
        case 2: stopDiscard()
        case 3: restartRecording()
        default: break
        }
    }

    @objc private func stopDiscard() {
        Recorder.shared.stopAndDiscard()
    }

    @objc private func restartRecording() {
        guard let session = Recorder.shared.lastSession else { return }
        Recorder.shared.stopAndDiscard {
            switch session {
            case .screen(let mode):
                Recorder.shared.start(mode: mode)
            case .audio:
                Recorder.shared.startAudioOnly()
            }
        }
    }
}
