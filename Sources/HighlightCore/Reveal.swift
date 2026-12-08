import AppKit
import ApplicationServices

/// After a browser opens a saved page, brings the passage into view if the page itself did not.
///
/// Text-fragment links are found by the browser once, as the page loads. Chat sites (claude.ai,
/// chatgpt.com) load their messages after that and then scroll to the latest one, so the browser's
/// search finds nothing and the passage stays out of view. This decides, read by read, when to
/// scroll to the passage: once it is in the page, again if the page scrolls away, and never on
/// another page. Driven by `Returner.reveal`, which reads the window and performs the scroll.
public struct PassageReveal {
    public enum Step: Equatable { case wait, scroll(fragment: Int), done, giveUp }

    /// A page that keeps scrolling away after this many tries is left as it is.
    public static let mostScrolls = 3
    /// How long the passage must stay in view before the page is judged settled.
    static let settle: TimeInterval = 2
    /// How long to wait for the page to load the passage at all.
    static let patience: TimeInterval = 10
    /// After a scroll, how long to give the browser to move before trying again.
    static let retryAfter: TimeInterval = 1

    public static func applies(to highlight: Highlight) -> Bool { highlight.adapterID == BrowserAdapter().id }

    private let highlight: Highlight
    private let started: Date
    private var scrolls = 0
    private var lastScroll: Date?
    private var seenSinceScroll = false
    private var inViewSince: Date?

    public init(_ highlight: Highlight, now: Date) {
        self.highlight = highlight
        started = now
    }

    /// The next thing to do, given the window just read (nil when it could not be read) and which of
    /// its fragments are in view.
    public mutating func next(_ snapshot: WindowSnapshot?, visible: (Int) -> Bool, now: Date) -> Step {
        let fragment = snapshot.flatMap { BrowserAdapter().locateAll(highlight, in: $0).first?.fragmentIndex }
        if let fragment, visible(fragment) {
            seenSinceScroll = true
            let since = inViewSince ?? now
            inViewSince = since
            return now.timeIntervalSince(since) >= Self.settle ? .done : .wait
        }
        inViewSince = nil
        if now.timeIntervalSince(started) > Self.patience { return .giveUp }
        guard let fragment else { return .wait }
        if let lastScroll, !seenSinceScroll, now.timeIntervalSince(lastScroll) < Self.retryAfter { return .wait }
        guard scrolls < Self.mostScrolls else { return .giveUp }
        scrolls += 1
        lastScroll = now
        seenSinceScroll = false
        return .scroll(fragment: fragment)
    }
}

extension Returner {
    /// Watches the browser's front window after a saved page was opened and scrolls the passage into
    /// view if the page did not. Blocks for up to `PassageReveal.patience` (about ten seconds), so call it
    /// off the main thread. Returns what happened, for the log.
    @discardableResult
    public static func reveal(_ highlight: Highlight, bundleID: String) -> String {
        var reveal = PassageReveal(highlight, now: Date())
        var scrolled = 0
        while true {
            Thread.sleep(forTimeInterval: 0.3)
            let reading = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
                .flatMap { WindowReader.read(app: $0) }
            let step = reveal.next(
                reading?.snapshot,
                visible: { index in
                    guard let reading, index < reading.elements.count, let frame = WindowReader.frame(reading.elements[index])
                    else { return false }
                    return PassageReveal.inView(frame, window: reading.frame)
                }, now: Date())
            switch step {
            case .wait: continue
            case .scroll(let index):
                guard let reading, index < reading.elements.count else { continue }
                AXUIElementPerformAction(reading.elements[index], "AXScrollToVisible" as CFString)
                scrolled += 1
            case .done: return scrolled == 0 ? "passage was already in view" : "scrolled to the passage (\(scrolled)×)"
            case .giveUp: return scrolled == 0 ? "passage not found on the page" : "page kept scrolling away (\(scrolled)×)"
            }
        }
    }
}

extension PassageReveal {
    /// Whether the passage's text is showing. Chrome reports text scrolled out of a pane as a strip
    /// a point or two high at the pane's edge, so a real line of text is required, inside the window.
    public static func inView(_ passage: CGRect, window: CGRect) -> Bool {
        WindowReader.usable(passage) && passage.height > 3 && window.contains(CGPoint(x: passage.midX, y: passage.midY))
    }
}
