import AppKit
import HighlightCore

/// One highlight as drawn: where, in what colour, and for the agent's pointers, a badge and a note.
struct OverlayItem: Equatable {
    var rects: [CGRect]
    var color: MarkColor
    /// Pointers the agent made get an outline, a badge and a note; your own highlights are plain ink.
    var isPointer: Bool
    var label: String?
    var note: String?
    /// Drawn bolder for a moment when a pointer first appears, so the eye is drawn to it.
    var emphasized: Bool
    /// Where this highlight's text can be seen, and what floats over it. Drawing is clipped to this
    /// too, so outlines, badges and notes never spill over a header or reply box.
    var visible: CGRect? = nil
    var covers: [CGRect] = []
}

extension MarkColor {
    var nsColor: NSColor {
        switch self {
        case .yellow: return .systemYellow
        case .blue: return .systemBlue
        case .green: return .systemGreen
        case .orange: return .systemOrange
        case .red: return .systemRed
        case .purple: return .systemPurple
        }
    }
}

/// Draws highlight rectangles over another app's window. Never takes clicks or focus.
final class OverlayView: NSView {
    var items: [OverlayItem] = [] { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }  // same top-left origin as accessibility coordinates

    override func draw(_ dirtyRect: NSRect) {
        for item in items {
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            if let visible = item.visible {
                let region = NSBezierPath(rect: visible)
                item.covers.forEach { region.appendRect($0) }
                region.windingRule = .evenOdd
                region.addClip()
            }
            let color = item.color.nsColor
            color.withAlphaComponent(item.color == .yellow ? 0.38 : (item.emphasized ? 0.42 : 0.30)).setFill()
            for rect in item.rects {
                let path = NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: 0), xRadius: 3, yRadius: 3)
                path.fill()
                if item.isPointer {
                    color.withAlphaComponent(0.95).setStroke()
                    path.lineWidth = item.emphasized ? 3 : 1.5
                    path.stroke()
                }
            }
            guard item.isPointer, let first = item.rects.first, let last = item.rects.last else { continue }
            if let label = item.label, !label.isEmpty { drawBadge(label, color: color, beside: first) }
            if let note = item.note, !note.isEmpty { drawNote(note, color: color, first: first, last: last) }
        }
    }

    /// A small solid disc with the label, just left of where the passage starts.
    private func drawBadge(_ label: String, color: NSColor, beside first: CGRect) {
        let size: CGFloat = 18
        var origin = CGPoint(x: first.minX - size - 3, y: first.midY - size / 2)
        // No room on the left: sit it above the start of the passage instead.
        if origin.x < 1 { origin = CGPoint(x: first.minX, y: first.minY - size - 2) }
        let disc = CGRect(origin: origin, size: CGSize(width: size, height: size))
        color.setFill()
        NSBezierPath(ovalIn: disc).fill()
        let text = NSAttributedString(
            string: String(label.prefix(2)),
            attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.white])
        let textSize = text.size()
        text.draw(at: CGPoint(x: disc.midX - textSize.width / 2, y: disc.midY - textSize.height / 2))
    }

    /// A short note in a tag of the same colour, above the passage, or below it if there is no room.
    private func drawNote(_ note: String, color: NSColor, first: CGRect, last: CGRect) {
        let text = NSAttributedString(
            string: note,
            attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white])
        let maxWidth = min(360, bounds.width - 8)
        guard maxWidth > 40 else { return }  // a window too narrow for a note gets none
        let measured = text.boundingRect(with: CGSize(width: maxWidth - 12, height: 200), options: [.usesLineFragmentOrigin])
        let size = CGSize(width: ceil(measured.width) + 12, height: ceil(measured.height) + 6)
        var origin = CGPoint(x: first.minX, y: first.minY - size.height - 3)
        if origin.y < 1 { origin.y = last.maxY + 3 }
        origin.x = max(4, min(origin.x, bounds.width - size.width - 4))
        let tag = CGRect(origin: origin, size: size)
        color.withAlphaComponent(0.93).setFill()
        NSBezierPath(roundedRect: tag, xRadius: 5, yRadius: 5).fill()
        text.draw(with: tag.insetBy(dx: 6, dy: 3), options: [.usesLineFragmentOrigin])
    }
}

/// One overlay per target window, kept directly above that window in the stacking order,
/// so anything covering the window covers its highlights too.
@MainActor
final class Overlay {
    private let panel: NSPanel
    private let view = OverlayView()
    private(set) var isShowing = false
    private var fadingOut = false
    var windowNumber: CGWindowID { CGWindowID(panel.windowNumber) }

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .stationary, .transient]
        panel.contentView = view
    }

    /// `windowFrame` and `rects` are in accessibility coordinates: origin at the top-left of the main display.
    /// `stacking` is every on-screen window number, frontmost first.
    func show(windowFrame: CGRect, items: [OverlayItem], above target: CGWindowID, focused: Bool, stacking: [CGWindowID]) {
        guard items.contains(where: { !$0.rects.isEmpty }), let mainHeight = NSScreen.screens.first?.frame.height else {
            hide()
            return
        }
        let frame = NSRect(x: windowFrame.minX, y: mainHeight - windowFrame.maxY, width: windowFrame.width, height: windowFrame.height)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        let local = items.map { item -> OverlayItem in
            var moved = item
            moved.rects = item.rects.map { $0.offsetBy(dx: -windowFrame.minX, dy: -windowFrame.minY) }
            moved.visible = item.visible?.offsetBy(dx: -windowFrame.minX, dy: -windowFrame.minY)
            moved.covers = item.covers.map { $0.offsetBy(dx: -windowFrame.minX, dy: -windowFrame.minY) }
            return moved
        }
        if view.items != local { view.items = local }

        // The focused window is on top of everything ordinary, so its overlay can simply float one
        // level up and never falls behind when the window is clicked. A background window's overlay
        // stays at the ordinary level, slotted in directly above its window.
        let level: NSWindow.Level = focused ? NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1) : .normal
        if panel.level != level { panel.level = level }
        let appearing = !isShowing || fadingOut
        if !isShowing { panel.alphaValue = 0 }
        if focused {
            if !isShowing { panel.orderFrontRegardless() }
        } else {
            let mine = stacking.firstIndex(of: windowNumber)
            let theirs = stacking.firstIndex(of: target)
            let directlyAbove = mine != nil && theirs != nil && mine! + 1 == theirs!
            if !isShowing || !directlyAbove { panel.order(.above, relativeTo: Int(target)) }
        }
        isShowing = true
        if appearing {
            // Ease in, so paint returning after a scroll does not pop.
            fadingOut = false
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                panel.animator().alphaValue = 1
            }
        }
    }

    /// `animated` eases the paint out, for when the window underneath starts to scroll.
    func hide(animated: Bool = false) {
        // A panel mid-fade is still showing; a plain hide must take it down too.
        guard isShowing || fadingOut else { return }
        guard animated else {
            fadingOut = false
            panel.alphaValue = 1
            panel.orderOut(nil)
            isShowing = false
            return
        }
        guard !fadingOut else { return }
        fadingOut = true
        NSAnimationContext.runAnimationGroup(
            { context in
                context.duration = 0.07
                panel.animator().alphaValue = 0
            },
            completionHandler: { [weak self] in
                Task { @MainActor in
                    // If it was shown again in the meantime, leave it alone.
                    guard let self, self.fadingOut else { return }
                    self.fadingOut = false
                    self.panel.orderOut(nil)
                    self.isShowing = false
                }
            })
    }
}
