import AppKit

final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    init(screen: NSScreen, previous: CGRect?, onEnd: @escaping (CGRect?) -> Void) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        level = .screenSaver
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.end = onEnd
        if let previous, view.bounds.contains(previous) { view.selection = previous }
        contentView = view
        makeFirstResponder(view)
    }
}

private final class SelectionView: NSView {
    var end: ((CGRect?) -> Void)?
    var selection: CGRect?
    private var anchor: CGPoint?
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        anchor = convert(event.locationInWindow, from: nil)
        selection = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        let point = convert(event.locationInWindow, from: nil)
        selection = CGRect(x: anchor.x, y: anchor.y, width: point.x - anchor.x,
                           height: point.y - anchor.y).standardized.integral.intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        anchor = nil
        accept()
    }

    private func accept() {
        if let selection, selection.width >= 32, selection.height >= 32 { end?(selection) }
        else { NSSound.beep() }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { end?(nil) }
        if event.keyCode == 36 { accept() }
    }

    override func rightMouseDown(with event: NSEvent) { end?(nil) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.48).setFill()
        bounds.fill()
        var text = "拖动框选区域  ·  至少 32 × 32  ·  Esc 取消"
        if let rect = selection, !rect.isEmpty {
            NSColor.clear.setFill()
            rect.fill(using: .copy)
            NSColor.white.setStroke()
            let path = NSBezierPath(rect: rect)
            path.lineWidth = 2
            path.stroke()
            text = "\(Int(rect.width)) × \(Int(rect.height))  ·  " +
                (anchor == nil ? "回车沿用或拖动重选" : "松开确认") + "  ·  Esc 取消"
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 14, weight: .medium)
        ]
        let size = text.size(withAttributes: attributes)
        let origin = CGPoint(x: bounds.midX - size.width / 2, y: 50)
        NSColor.black.withAlphaComponent(0.82).setFill()
        NSBezierPath(roundedRect: NSRect(origin: origin, size: size).insetBy(dx: -16, dy: -10),
                     xRadius: 12, yRadius: 12).fill()
        text.draw(at: origin, withAttributes: attributes)
    }
}
