import AppKit

/// 录制开始前的倒计时浮窗
final class CountdownController {
    static let shared = CountdownController()

    private var panel: NSPanel?
    private var label: NSTextField?
    private var timer: Timer?
    private var remaining = 0
    private var completion: (() -> Void)?

    func start(seconds: Int, completion: @escaping () -> Void) {
        guard seconds > 0 else { completion(); return }
        self.completion = completion
        remaining = seconds
        preparePanel()
        positionPanel()
        panel?.orderFrontRegardless()
        updateLabel()
        NSSound.beep()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func tick() {
        remaining -= 1
        if remaining > 0 {
            updateLabel()
            NSSound.beep()
        } else {
            timer?.invalidate()
            timer = nil
            panel?.orderOut(nil)
            if let s = NSSound(named: "Glass") { s.play() }
            let c = completion
            completion = nil
            c?()
        }
    }

    private func updateLabel() {
        label?.stringValue = "\(remaining)"
        label?.textColor = remaining <= 3 ? .systemRed : .white
    }

    private func preparePanel() {
        guard panel == nil else { return }
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 180),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .screenSaver
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let bg = RoundBackgroundView(frame: NSRect(x: 0, y: 0, width: 220, height: 180))
        let lab = NSTextField(labelWithString: "")
        lab.font = .monospacedDigitSystemFont(ofSize: 100, weight: .bold)
        lab.alignment = .center
        lab.textColor = .white
        lab.frame = bg.bounds
        lab.autoresizingMask = [.width, .height]
        bg.addSubview(lab)
        p.contentView = bg
        panel = p
        label = lab
    }

    private func positionPanel() {
        guard let panel = panel, let screen = NSScreen.main else { return }
        let f = screen.frame
        let s = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: f.midX - s.width / 2, y: f.midY - s.height / 2))
    }
}

final class RoundBackgroundView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 6), xRadius: 24, yRadius: 24)
        NSColor(calibratedWhite: 0, alpha: 0.65).setFill()
        path.fill()
    }
}
