import AppKit
import HighlightCore

/// The small controls that appear on a painted highlight under the mouse: a grip at each
/// end to drag, and a button to remove it. Unlike the overlay, these take clicks, but they
/// never take focus from the app underneath.
final class HandleView: NSView {
    enum Kind { case grip, remove }
    var kind = Kind.grip
    var onDown: (() -> Void)?
    var onDrag: (() -> Void)?
    var onUp: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onDown?() }
    override func mouseDragged(with event: NSEvent) { onDrag?() }
    override func mouseUp(with event: NSEvent) { onUp?() }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: kind == .grip ? .resizeLeftRight : .pointingHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        switch kind {
        case .grip:
            NSColor.systemOrange.setFill()
            NSBezierPath(roundedRect: NSRect(x: bounds.midX - 1.5, y: 0, width: 3, height: bounds.height), xRadius: 1.5, yRadius: 1.5).fill()
            NSBezierPath(ovalIn: NSRect(x: bounds.midX - 4.5, y: bounds.height - 9, width: 9, height: 9)).fill()
        case .remove:
            // A red disc with a white ring reads on both dark and light backgrounds.
            let disc = bounds.insetBy(dx: 2, dy: 2)
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: disc).fill()
            NSColor.white.setStroke()
            let ring = NSBezierPath(ovalIn: disc)
            ring.lineWidth = 1.5
            ring.stroke()
            let cross = NSBezierPath()
            let inset = bounds.insetBy(dx: 8, dy: 8)
            cross.move(to: NSPoint(x: inset.minX, y: inset.minY))
            cross.line(to: NSPoint(x: inset.maxX, y: inset.maxY))
            cross.move(to: NSPoint(x: inset.minX, y: inset.maxY))
            cross.line(to: NSPoint(x: inset.maxX, y: inset.minY))
            cross.lineWidth = 2
            cross.lineCapStyle = .round
            cross.stroke()
        }
    }
}

@MainActor
final class Handles {
    private let start = Handles.makePanel(.grip)
    private let end = Handles.makePanel(.grip)
    private let remove = Handles.makePanel(.remove)
    private(set) var isShowing = false
    /// Called with the edge being dragged at mouse down, on every drag movement, and at mouse up.
    var onBegin: ((TerminalGrid.Edge) -> Void)?
    var onDrag: (() -> Void)?
    var onEnd: (() -> Void)?
    var onRemove: (() -> Void)?

    init() {
        for (panel, edge) in [(start, TerminalGrid.Edge.start), (end, .end)] {
            let view = panel.contentView as! HandleView
            view.onDown = { [weak self] in self?.onBegin?(edge) }
            view.onDrag = { [weak self] in self?.onDrag?() }
            view.onUp = { [weak self] in self?.onEnd?() }
        }
        (remove.contentView as! HandleView).onUp = { [weak self] in self?.onRemove?() }
    }

    private static func makePanel(_ kind: HandleView.Kind) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = kind == .remove
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .stationary, .transient]
        let view = HandleView()
        view.kind = kind
        panel.contentView = view
        return panel
    }

    private var placedOn: [CGRect] = []
    private var showsGrips = true

    /// Places the controls on a highlight's rectangles, given in accessibility coordinates.
    /// Does nothing when they are already there, so repeated calls cost and flash nothing.
    /// Without `resizable` only the remove button shows: the app cannot say which character is where.
    func show(on rects: [CGRect], resizable: Bool) {
        guard let first = rects.first, let last = rects.last, let mainHeight = NSScreen.screens.first?.frame.height else {
            hide()
            return
        }
        if isShowing, placedOn == [first, last], showsGrips == resizable { return }
        placedOn = [first, last]
        if showsGrips != resizable {
            showsGrips = resizable
            if !resizable { [start, end].forEach { $0.orderOut(nil) } }
        }
        let wasShowing = isShowing
        func place(_ panel: NSPanel, _ rect: CGRect) {
            let frame = NSRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            if !wasShowing { panel.orderFrontRegardless() }
        }
        let gripWidth: CGFloat = 12
        if resizable {
            if !wasShowing || !start.isVisible { start.orderFrontRegardless() }
            if !wasShowing || !end.isVisible { end.orderFrontRegardless() }
            place(start, CGRect(x: first.minX - gripWidth / 2, y: first.minY - 5, width: gripWidth, height: first.height + 5))
            place(end, CGRect(x: last.maxX - gripWidth / 2, y: last.minY - 5, width: gripWidth, height: last.height + 5))
        }
        place(remove, CGRect(x: last.maxX + 10, y: last.midY - 12, width: 24, height: 24))
        isShowing = true
    }

    func hide() {
        guard isShowing else { return }
        [start, end, remove].forEach { $0.orderOut(nil) }
        isShowing = false
        placedOn = []
    }

    /// True when a point (Cocoa screen coordinates) is on one of the controls.
    func contains(_ point: NSPoint) -> Bool {
        isShowing && [start, end, remove].contains { $0.isVisible && $0.frame.insetBy(dx: -6, dy: -6).contains(point) }
    }
}
