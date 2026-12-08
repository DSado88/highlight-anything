import Darwin
import Foundation

public struct ScreenTextLocator: Codable, Equatable, Sendable {
    public var bundleID: String
    /// Part of the title of the window the text will be in.
    public var windowTitle: String
    /// For a terminal: a process attached to it, from which its character grid is read.
    public var processID: Int32?
    /// The window it was placed in, when that was known. Window titles repeat ("zsh"); this does not.
    public var windowID: UInt32?
}

/// Pointers placed by text alone: "paint this passage when it is on screen in that window".
/// They need nothing from the app but its visible text, so they can be set up before the
/// text exists. An agent uses this to point at words in the reply it is about to write.
///
/// Because the words are the only anchor, a pointer is painted only where they appear once,
/// and only when they are long enough to be unlikely anywhere else by chance.
public struct ScreenTextAdapter: HighlightAdapter {
    public let id = "screen"
    public let version = 1
    /// Letters and digits a passage needs before it is trusted on its own.
    public static let minimumLength = RenderedTextLocator.trustedLength

    public init() {}

    /// Never made from a selection: these are created on purpose, with `pointer(...)`.
    public func claim(_ context: CaptureContext) -> Claim? { nil }

    public func resolve(_ highlight: Highlight) -> ResolveAction { .activate(bundleID: highlight.appBundleID) }

    /// Whether a passage is long enough to be pointed at by its words alone.
    public static func isDistinctive(_ quote: String) -> Bool {
        Skeleton(quote).units.count >= minimumLength
    }

    public static func pointer(
        quote: String, bundleID: String, appName: String, windowTitle: String, processID: Int32?, windowID: UInt32? = nil,
        at date: Date = Date()
    ) -> Highlight? {
        guard isDistinctive(quote), !windowTitle.isEmpty else { return nil }
        let locator = Claim(
            precision: .document,
            encoding: ScreenTextLocator(bundleID: bundleID, windowTitle: windowTitle, processID: processID, windowID: windowID)
        ).locator
        return Highlight(
            createdAt: date, quote: quote, prefix: "", suffix: "", appBundleID: bundleID, appName: appName,
            windowTitle: windowTitle, url: nil, adapterID: "screen", adapterVersion: 1, precision: .document, locator: locator)
    }

    public func locateAll(_ highlight: Highlight, in window: WindowSnapshot) -> [PaintMatch] {
        guard let locator = try? JSONDecoder().decode(ScreenTextLocator.self, from: Data(highlight.locator.utf8)),
            window.appBundleID == locator.bundleID, Self.isDistinctive(highlight.quote)
        else { return [] }
        // The window it was placed in, when known, is the whole test: titles change and repeat.
        if let wanted = locator.windowID, let shown = window.windowID {
            guard wanted == shown else { return [] }
        } else if !window.title.contains(locator.windowTitle) {
            return []
        }
        // Wrapped, indented or with its markdown drawn away, the passage is still the same letters.
        let joined = window.joined()
        let finder = RenderedTextLocator(sections: [TextSection(id: "window", text: joined.text)])
        guard case .found(let span, _) = finder.locate(quote: highlight.quote) else { return [] }
        return window.pieces(of: span, starts: joined.starts, highlightID: highlight.id)
    }

    public func couldAppear(_ highlight: Highlight, inWindowTitled title: String, documentURL: String?) -> Bool {
        guard let locator = try? JSONDecoder().decode(ScreenTextLocator.self, from: Data(highlight.locator.utf8)) else { return true }
        // Pinned to a window: its title says nothing, so the window cannot be ruled out by it.
        return locator.windowID != nil || title.contains(locator.windowTitle)
    }

    public func terminalProcess(for highlight: Highlight) -> Int32? {
        guard let locator = try? JSONDecoder().decode(ScreenTextLocator.self, from: Data(highlight.locator.utf8)),
            let pid = locator.processID, kill(pid, 0) == 0 || errno == EPERM
        else { return nil }
        return pid
    }
}
