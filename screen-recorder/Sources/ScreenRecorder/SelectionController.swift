import AppKit
import ScreenCaptureKit

/// 让用户点击选择要录制的窗口，或拖动框选录制区域
final class SelectionController {

    enum Kind {
        case window
        case region
    }

    enum Result {
        case window(CGWindowID)
        case region(CGRect, CGDirectDisplayID)
        case cancelled
    }

    private var kind: Kind = .window
    private var completion: ((Result) -> Void)?
    private var overlay: NSWindow?
    private var overlayView: OverlayView?
    private var targetScreen: NSScreen?
    private var displayID: CGDirectDisplayID = 0

    private var mouseMonitor: Any?
    private var clickMonitor: Any?
    private var upMonitor: Any?
    private var keyMonitor: Any?

    private var dragStart: CGPoint = .zero
    private var isDragging = false

    func begin(kind: Kind, completion: @escaping (Result) -> Void) {
        cancelPending()
        self.kind = kind
        self.completion = completion

        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else {
            self.completion?(.cancelled)
            return
        }
        targetScreen = screen
        let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        displayID = num.map { CGDirectDisplayID($0.uint32Value) } ?? CGMainDisplayID()

        showOverlay(on: screen)
        installMonitors()
    }

    func cancel() {
        complete(.cancelled)
    }

    // MARK: - 界面

    private func showOverlay(on screen: NSScreen) {
        let view = OverlayView(frame: screen.frame)
        overlayView = view
        let win = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.level = .screenSaver
        win.backgroundColor = .clear
        win.isOpaque = false
        win.hasShadow = false
        // 覆盖层必须「吃掉」鼠标事件，否则框选时会穿透选中下层文件/图标
        win.ignoresMouseEvents = false
        win.acceptsMouseMovedEvents = true
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.contentView = view
        win.setFrame(screen.frame, display: true)
        overlay = win
        win.makeKeyAndOrderFront(nil)
        view.hint = (kind == .window) ? "点击要录制的窗口 · 按 Esc 取消" : "按住拖动选择录制区域 · 按 Esc 取消"
    }

    private func installMonitors() {
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.handleMouse(event, isDrag: event.type == .leftMouseDragged)
        }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            self?.handleClick(event)
        }
        upMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            self?.handleUp(event)
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Esc
                self?.cancel()
                return nil
            }
            return event
        }
    }

    // MARK: - 坐标（统一使用 NSEvent.mouseLocation：Cocoa 屏幕坐标，左下原点）

    /// 当前鼠标位置
    private var mousePoint: CGPoint { NSEvent.mouseLocation }

    /// 当前鼠标位置 → 目标屏幕本地坐标（左下原点，覆盖层视图坐标系）
    private func overlayLocalPoint() -> CGPoint {
        guard let screen = targetScreen else { return .zero }
        return CGPoint(x: mousePoint.x - screen.frame.minX, y: mousePoint.y - screen.frame.minY)
    }

    /// 目标屏幕本地坐标（左下原点）→ 全局 Quartz 坐标（左上原点，用于 CGWindowList）
    private func globalQuartzPoint(from local: CGPoint) -> CGPoint {
        guard let screen = targetScreen else { return local }
        let globalCocoa = CGPoint(x: local.x + screen.frame.minX, y: local.y + screen.frame.minY)
        let globalTopCocoa = NSScreen.screens.map { $0.frame.maxY }.max() ?? 0
        return CGPoint(x: globalCocoa.x, y: globalTopCocoa - globalCocoa.y)
    }

    /// CGWindow（全局 Quartz 左上原点）→ 目标屏幕本地 Cocoa 矩形（左下原点）
    private func overlayRect(fromCGWindow info: [String: Any]) -> CGRect {
        guard let bd = info[kCGWindowBounds as String] as? [String: Any],
              let b = CGRect(dictionaryRepresentation: bd as CFDictionary),
              let screen = targetScreen else { return .zero }
        let globalTopCocoa = NSScreen.screens.map { $0.frame.maxY }.max() ?? 0
        let quartzBottomY = b.maxY  // 窗口底边到屏幕顶的距离
        let globalCocoaBottom = globalTopCocoa - quartzBottomY
        let localY = globalCocoaBottom - screen.frame.minY
        return CGRect(x: b.minX - screen.frame.minX, y: localY, width: b.width, height: b.height)
    }

    private func normalizedRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
               width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// 查询指定 Quartz 点下最上层的普通窗口
    private func windowInfo(at p: CGPoint) -> [String: Any]? {
        let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let sorted = infos.sorted { a, b in
            let la = a[kCGWindowLayer as String] as? Int ?? 0
            let lb = b[kCGWindowLayer as String] as? Int ?? 0
            if la != lb { return la < lb }
            return (a[kCGWindowNumber as String] as? Int ?? 0) > (b[kCGWindowNumber as String] as? Int ?? 0)
        }
        for info in sorted {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let bd = info[kCGWindowBounds as String] as? [String: Any],
                  let b = CGRect(dictionaryRepresentation: bd as CFDictionary) else { continue }
            if b.contains(p) { return info }
        }
        return nil
    }

    // MARK: - 事件处理

    private func handleMouse(_ event: NSEvent, isDrag: Bool) {
        let local = overlayLocalPoint()
        guard let view = overlayView else { return }
        if kind == .window {
            let q = globalQuartzPoint(from: local)
            let info = windowInfo(at: q)
            let pid = ProcessInfo.processInfo.processIdentifier
            if let info = info, ((info[kCGWindowOwnerPID as String] as? Int) ?? -1) != pid {
                view.highlightRect = overlayRect(fromCGWindow: info)
                view.needsDisplay = true
            } else {
                view.highlightRect = nil
                view.needsDisplay = true
            }
        } else if kind == .region {
            if isDragging {
                view.regionRect = normalizedRect(from: dragStart, to: local)
                view.needsDisplay = true
            }
        }
    }

    private func handleClick(_ event: NSEvent) {
        if kind == .window {
            let local = overlayLocalPoint()
            let q = globalQuartzPoint(from: local)
            guard let info = windowInfo(at: q) else { return }
            let pid = ProcessInfo.processInfo.processIdentifier
            guard ((info[kCGWindowOwnerPID as String] as? Int) ?? -1) != pid else { return }
            let windowID = CGWindowID(info[kCGWindowNumber as String] as? Int ?? 0)
            guard windowID != 0 else { return }
            complete(.window(windowID))
        } else if kind == .region {
            isDragging = true
            dragStart = overlayLocalPoint()
        }
    }

    private func handleUp(_ event: NSEvent) {
        guard kind == .region, isDragging else { return }
        isDragging = false
        let end = overlayLocalPoint()
        let rect = normalizedRect(from: dragStart, to: end)
        guard rect.width >= 8, rect.height >= 8 else {
            overlayView?.regionRect = nil
            overlayView?.needsDisplay = true
            return
        }
        guard let screen = targetScreen else { return }
        // 转成显示器本地坐标（左上原点，SCStream 的 sourceRect 使用）
        let cgLocal = CGRect(x: rect.minX,
                             y: screen.frame.height - rect.maxY,
                             width: rect.width,
                             height: rect.height)
        complete(.region(cgLocal, displayID))
    }

    // MARK: - 清理

    private func complete(_ result: Result) {
        cancelPending()
        completion?(result)
        completion = nil
    }

    private func cancelPending() {
        if let m = mouseMonitor { NSEvent.removeMonitor(m); mouseMonitor = nil }
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        if let m = upMonitor { NSEvent.removeMonitor(m); upMonitor = nil }
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        overlay?.orderOut(nil)
        overlay = nil
        overlayView = nil
        isDragging = false
    }
}

// MARK: - 选择覆盖层视图

final class OverlayView: NSView {

    var highlightRect: CGRect?
    var regionRect: CGRect?
    var hint = ""

    override var isFlipped: Bool { false }

    // 吞掉所有鼠标事件：选择逻辑由全局监听器驱动，
    // 这里吃掉事件是为了不让鼠标操作穿透到下层窗口（避免框选时选中文件/图标）
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        NSColor(calibratedWhite: 0, alpha: 0.12).setFill()
        bounds.fill()

        if let r = highlightRect {
            drawHighlight(r, color: NSColor(calibratedRed: 0.20, green: 0.55, blue: 1.0, alpha: 1.0))
        }
        if let r = regionRect {
            drawHighlight(r, color: NSColor.systemRed)
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let size = (hint as NSString).size(withAttributes: attrs)
        let textRect = NSRect(x: bounds.midX - size.width / 2,
                              y: bounds.maxY - size.height - 36,
                              width: size.width + 32,
                              height: size.height + 12)
        let pill = NSBezierPath(roundedRect: textRect, xRadius: 9, yRadius: 9)
        NSColor(calibratedWhite: 0, alpha: 0.55).setFill()
        pill.fill()
        (hint as NSString).draw(at: NSPoint(x: textRect.minX + 16, y: textRect.minY + 6), withAttributes: attrs)
    }

    private func drawHighlight(_ r: CGRect, color: NSColor) {
        let path = NSBezierPath(rect: r)
        color.setStroke()
        path.lineWidth = 4
        path.stroke()
        color.withAlphaComponent(0.12).setFill()
        path.fill()
    }
}
