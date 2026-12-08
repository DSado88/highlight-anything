import AppKit
import SwiftUI

/// A brief confirmation near the top of the screen that never takes focus.
final class Toast {
    private var panel: NSPanel?
    private var dismissal: DispatchWorkItem?

    func show(title: String, detail: String, symbol: String, tint: Color) {
        dismissal?.cancel()
        panel?.orderOut(nil)
        let view = HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.title2).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if !detail.isEmpty {
                    Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .padding(14)
        .frame(width: 380, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        let hosting = NSHostingView(rootView: view)
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = hosting
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 24))
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        self.panel = panel
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup(
                { context in
                    context.duration = 0.3
                    panel.animator().alphaValue = 0
                },
                completionHandler: {
                    panel.orderOut(nil)
                    if self?.panel === panel { self?.panel = nil }
                })
        }
        dismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }
}
