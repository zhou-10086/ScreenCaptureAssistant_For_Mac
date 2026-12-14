import AppKit

/// 录制中在屏幕上做笔记（涂鸦标注）的覆盖层
final class NoteOverlayController {
    static let shared = NoteOverlayController()

    private var panel: NSPanel?
    private var canvas: NoteCanvasView?

    var isVisible: Bool { panel?.isVisible ?? false }
    var toolbarVisible: Bool { canvas?.toolbarVisible ?? true }

    func toggle() {
        if isVisible {
            if let canvas = canvas, !canvas.toolbarVisible {
                canvas.showToolbar()
            } else {
                hide()
            }
        } else {
            show()
        }
    }

    func show() {
        if panel == nil { buildPanel() }
        panel?.orderFrontRegardless()
        panel?.ignoresMouseEvents = false
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func buildPanel() {
        guard let screen = NSScreen.main else { return }
        let p = NSPanel(contentRect: screen.frame,
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .floating
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // 允许被屏幕录制捕获，这样批注能录进视频
        p.sharingType = .readOnly
        p.ignoresMouseEvents = false
        let cv = NoteCanvasView(frame: screen.frame)
        canvas = cv
        p.contentView = cv
        panel = p
    }
}

/// 涂鸦画布
final class NoteCanvasView: NSView {

    struct Stroke {
        let color: NSColor
        let width: CGFloat
        var points: [CGPoint] = []
    }

    private var strokes: [Stroke] = []
    private var current: Stroke?
    private(set) var toolbarVisible = true
    private var currentColor: NSColor = .systemYellow
    private var eraserMode = false
    private var toolbarButtons: [NSButton] = []
    private var colorButtons: [NSButton] = []
    private var eraserButton: NSButton?
    private let palette: [(NSColor, String)] = [
        (.systemYellow, "黄"), (.systemRed, "红"), (.systemBlue, "蓝"),
        (.systemGreen, "绿"), (.white, "白"), (.black, "黑"),
    ]

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        buildToolbar()
    }

    // MARK: - 工具栏

    private func buildToolbar() {
        guard toolbarButtons.isEmpty else { return }

        // 颜色按钮（圆形色块，无文字）
        for (i, (color, name)) in palette.enumerated() {
            let b = NSButton(frame: .zero)
            b.title = ""
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.backgroundColor = color.cgColor
            b.layer?.cornerRadius = 19
            b.layer?.borderWidth = 2
            b.layer?.borderColor = NSColor.white.cgColor
            b.setButtonType(.momentaryPushIn)
            b.target = self
            b.action = #selector(pickColor(_:))
            b.tag = i
            b.toolTip = name
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 38).isActive = true
            b.heightAnchor.constraint(equalToConstant: 38).isActive = true
            addSubview(b)
            toolbarButtons.append(b)
            colorButtons.append(b)
        }
        updateColorSelection()

        // 功能按钮
        let eraser = NSButton(title: "橡皮擦", target: self, action: #selector(toggleEraser))
        eraser.bezelStyle = .rounded
        eraser.setButtonType(.pushOnPushOff)
        eraser.controlSize = .large
        eraserButton = eraser
        let undo = NSButton(title: "撤销", target: self, action: #selector(undo))
        undo.bezelStyle = .rounded
        undo.controlSize = .large
        let clear = NSButton(title: "清除", target: self, action: #selector(clearAll))
        clear.bezelStyle = .rounded
        clear.controlSize = .large
        let done = NSButton(title: "完成", target: self, action: #selector(finish))
        done.bezelStyle = .rounded
        done.controlSize = .large
        for b in [eraser, undo, clear, done] {
            toolbarButtons.append(b)
        }

        let stack = NSStackView(views: toolbarButtons)
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 46),
        ])
    }

    private func updateColorSelection() {
        for (i, b) in colorButtons.enumerated() {
            let isSel = (i == palette.firstIndex(where: { $0.0 == currentColor }))
            b.layer?.borderColor = (isSel ? NSColor.systemBlue : NSColor.white).cgColor
            b.layer?.borderWidth = (isSel ? 3 : 1.5)
        }
    }

    func showToolbar() {
        toolbarVisible = true
        for b in toolbarButtons { b.isHidden = false }
        window?.ignoresMouseEvents = false
    }

    @objc private func pickColor(_ sender: NSButton) {
        let i = sender.tag
        if i >= 0 && i < palette.count {
            currentColor = palette[i].0
            eraserMode = false
            eraserButton?.state = .off
            updateColorSelection()
        }
    }

    @objc private func toggleEraser(_ sender: NSButton) {
        eraserMode = (sender.state == .on)
    }

    @objc private func undo() {
        if !strokes.isEmpty { strokes.removeLast() }
        needsDisplay = true
    }

    @objc private func clearAll() {
        strokes.removeAll()
        current = nil
        needsDisplay = true
    }

    @objc private func finish() {
        toolbarVisible = false
        for b in toolbarButtons { b.isHidden = true }
        window?.ignoresMouseEvents = true
        needsDisplay = true
    }

    // MARK: - 鼠标涂鸦 / 橡皮擦

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if eraserMode {
            erase(at: p)
            return
        }
        current = Stroke(color: currentColor, width: 6, points: [p])
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if eraserMode {
            erase(at: p)
            return
        }
        guard current != nil else { return }
        current?.points.append(p)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard !eraserMode else { return }
        guard var s = current else { return }
        s.points.append(convert(event.locationInWindow, from: nil))
        strokes.append(s)
        current = nil
        needsDisplay = true
    }

    /// 橡皮擦：删除与擦除点距离小于半径的笔画
    private func erase(at p: CGPoint) {
        let radius: CGFloat = 22
        var removed = false
        strokes.removeAll { stroke in
            for sp in stroke.points {
                let dx = sp.x - p.x, dy = sp.y - p.y
                if dx*dx + dy*dy <= radius*radius {
                    removed = true
                    return true
                }
            }
            return false
        }
        if removed { needsDisplay = true }
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for s in strokes { drawStroke(s) }
        if let s = current { drawStroke(s) }
    }

    private func drawStroke(_ s: Stroke) {
        guard let first = s.points.first else { return }
        if s.points.count < 2 {
            s.color.setFill()
            let r = NSRect(x: first.x - 2.5, y: first.y - 2.5, width: 5, height: 5)
            NSBezierPath(ovalIn: r).fill()
            return
        }
        let path = NSBezierPath()
        path.move(to: first)
        for p in s.points.dropFirst() { path.line(to: p) }
        path.lineWidth = s.width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        s.color.setStroke()
        path.stroke()
    }
}
