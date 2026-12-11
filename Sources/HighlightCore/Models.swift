import Foundation

/// How closely a highlight can be returned to.
public enum Precision: String, Codable, Sendable {
    /// The exact passage, shown highlighted in its source.
    case exact
    /// The right message in a conversation.
    case message
    /// The right document, file or session, but not the position inside it.
    case document
    /// Only the app; the saved quote and context are all there is.
    case app
}

/// Everything read from the screen when the hotkey fires.
public struct CaptureContext: Sendable {
    public var quote: String
    public var prefix: String
    public var suffix: String
    public var appBundleID: String
    public var appName: String
    public var windowTitle: String
    /// The window's document, as the app reports it (a file URL, or a folder for terminals).
    public var documentURL: String?
    /// The URL of the web page holding the selection, if any.
    public var webURL: String?
    public var capturedAt: Date
    /// The window's separate pieces of text in reading order (chat bubbles, say), and
    /// which of them holds the selection. Empty for apps where this is not collected.
    public var fragments: [String] = []
    public var fragmentIndex: Int?

    public init(
        quote: String, prefix: String = "", suffix: String = "", appBundleID: String,
        appName: String, windowTitle: String = "", documentURL: String? = nil,
        webURL: String? = nil, capturedAt: Date = Date()
    ) {
        self.quote = quote
        self.prefix = prefix
        self.suffix = suffix
        self.appBundleID = appBundleID
        self.appName = appName
        self.windowTitle = windowTitle
        self.documentURL = documentURL
        self.webURL = webURL
        self.capturedAt = capturedAt
    }
}

extension CaptureContext {
    /// What the hotkey would have captured had `range` (UTF-16, inside `text`) been selected by
    /// hand: the quote with `Tuning.savedContext` of text on each side. Nil for an empty or blank range.
    public static func selecting(
        _ range: TextSpan, in text: String, appBundleID: String, appName: String, windowTitle: String,
        documentURL: String? = nil, webURL: String? = nil
    ) -> CaptureContext? {
        let whole = text as NSString
        guard range.start >= 0, range.end <= whole.length, range.start < range.end else { return nil }
        let quote = whole.substring(with: NSRange(location: range.start, length: range.end - range.start))
        guard !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return CaptureContext(
            quote: quote, prefix: Anchors.slice(whole, range.start - Tuning.savedContext, range.start),
            suffix: Anchors.slice(whole, range.end, range.end + Tuning.savedContext), appBundleID: appBundleID,
            appName: appName, windowTitle: windowTitle, documentURL: documentURL, webURL: webURL)
    }
}

extension Highlight {
    /// This highlight carrying another's identity and look: what a highlight keeps when it is
    /// extended or resized, whichever adapter it belongs to.
    public func keepingIdentity(of saved: Highlight) -> Highlight {
        var kept = self
        kept.id = saved.id
        kept.createdAt = saved.createdAt
        kept.color = saved.color
        kept.author = saved.author
        kept.note = saved.note
        kept.label = saved.label
        kept.expiresAt = saved.expiresAt
        return kept
    }
}

/// Who made a highlight. Yours are the ones you saved; the agent's are pointers it put on
/// screen to show you something. Your hotkey never edits or removes the agent's.
public enum Author: String, Codable, Sendable {
    case you
    case agent
}

/// The colours a highlight can be painted in. A small fixed set, so each can carry a meaning.
public enum MarkColor: String, Codable, Sendable, CaseIterable {
    case yellow, blue, green, orange, red, purple

    public init?(name: String) {
        self.init(rawValue: name.lowercased().trimmingCharacters(in: .whitespaces))
    }
}

public struct Highlight: Identifiable, Equatable, Sendable {
    public var id: String
    public var createdAt: Date
    public var quote: String
    public var prefix: String
    public var suffix: String
    public var appBundleID: String
    public var appName: String
    public var windowTitle: String
    public var url: String?
    public var adapterID: String
    public var adapterVersion: Int
    public var precision: Precision
    /// Adapter-owned JSON. Only the adapter named by `adapterID` reads it.
    public var locator: String
    public var color: MarkColor = .yellow
    public var author: Author = .you
    /// A short explanation shown beside the passage.
    public var note: String?
    /// A short tag drawn at the start of the passage, such as a step number.
    public var label: String?
    /// When the highlight removes itself. Nil keeps it.
    public var expiresAt: Date?

    public init(
        id: String = UUID().uuidString, createdAt: Date, quote: String, prefix: String,
        suffix: String, appBundleID: String, appName: String, windowTitle: String, url: String?,
        adapterID: String, adapterVersion: Int, precision: Precision, locator: String
    ) {
        self.id = id
        self.createdAt = createdAt
        self.quote = quote
        self.prefix = prefix
        self.suffix = suffix
        self.appBundleID = appBundleID
        self.appName = appName
        self.windowTitle = windowTitle
        self.url = url
        self.adapterID = adapterID
        self.adapterVersion = adapterVersion
        self.precision = precision
        self.locator = locator
    }
}

/// An adapter's answer to "can you say where this selection lives?".
public struct Claim: Sendable {
    public var precision: Precision
    public var locator: String
    public var url: String?

    public init(precision: Precision, locator: String, url: String? = nil) {
        self.precision = precision
        self.locator = locator
        self.url = url
    }

    public init<L: Encodable>(precision: Precision, encoding locator: L, url: String? = nil) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(locator)) ?? Data("{}".utf8)
        self.init(precision: precision, locator: String(decoding: data, as: UTF8.self), url: url)
    }
}

/// What the shell should do to take the user back. Adapters decide; the shell performs.
public enum ResolveAction: Sendable {
    case openURL(URL, bundleID: String?)
    case openFile(URL, bundleID: String?)
    case transcript(TranscriptView)
    case activate(bundleID: String)
    case unavailable(String)
}

/// A conversation message with the highlighted passage located inside it.
public struct TranscriptView: Sendable, Equatable {
    public struct Message: Sendable, Equatable {
        public var role: String
        public var timestamp: String?
        public var text: String
        /// UTF-16 range of the highlight inside `text`, when this is the target message.
        public var highlight: TextSpan?
    }
    public var title: String
    public var sessionID: String
    public var workingDirectory: String?
    /// Process ID of the session if it is still running in a terminal.
    public var livePID: Int32?
    public var messages: [Message]
    public var resumeCommand: String
}

/// What is on screen in one window right now, as plain data an adapter can reason about.
public struct WindowSnapshot: Sendable, Equatable {
    public var appBundleID: String
    public var title: String
    public var documentURL: String?
    /// The window's separate pieces of text, in reading order.
    public var fragments: [String]
    /// The address of the web page the window is showing, if it is showing one.
    public var webURL: String?
    /// The window server's number for the window, when known.
    public var windowID: UInt32?
    /// For a terminal window: the terminal device it shows, when its size identifies one.
    public var terminalDevice: String?

    public init(appBundleID: String, title: String, documentURL: String? = nil, fragments: [String]) {
        self.appBundleID = appBundleID
        self.title = title
        self.documentURL = documentURL
        self.fragments = fragments
    }

    /// All the fragments as one text, and where each fragment starts in it (UTF-16).
    public func joined() -> (text: String, starts: [Int]) {
        var starts: [Int] = []
        var offset = 0
        for fragment in fragments {
            starts.append(offset)
            offset += fragment.utf16.count + 1
        }
        return (fragments.joined(separator: "\n"), starts)
    }

    /// Splits a range of the joined text into one piece per fragment it touches.
    public func pieces(of span: TextSpan, starts: [Int], highlightID: String) -> [PaintMatch] {
        guard starts.count == fragments.count, let lastStart = starts.last, let last = fragments.last,
            span.start >= 0, span.end > span.start, span.end <= lastStart + last.utf16.count
        else { return [] }
        var pieces: [PaintMatch] = []
        for (index, fragment) in fragments.enumerated() {
            let start = starts[index]
            let end = start + fragment.utf16.count
            let from = max(span.start, start)
            let to = min(span.end, end)
            if from < to {
                pieces.append(PaintMatch(highlightID: highlightID, fragmentIndex: index, range: TextSpan(from - start, to - start)))
            }
        }
        return pieces
    }
}

/// Where a saved highlight sits in a window snapshot: a UTF-16 range inside one fragment.
public struct PaintMatch: Sendable, Equatable {
    public var highlightID: String
    public var fragmentIndex: Int
    public var range: TextSpan

    public init(highlightID: String, fragmentIndex: Int, range: TextSpan) {
        self.highlightID = highlightID
        self.fragmentIndex = fragmentIndex
        self.range = range
    }
}

/// How a fresh capture relates to a highlight already saved in the same place.
public enum Combination: Sendable, Equatable {
    /// Somewhere else, or not touching.
    case unrelated
    /// The capture lies within the saved highlight: pressing the hotkey there removes it.
    case removes
    /// The capture overlaps the saved highlight: this is the saved one, grown to cover both.
    case extends(Highlight)

    /// Compares two ranges inside the same piece of text.
    static func relate(saved: TextSpan, new: TextSpan) -> RangeRelation {
        if new.start >= saved.start, new.end <= saved.end { return .inside }
        if new.start >= saved.end || new.end <= saved.start { return .apart }
        return .union(TextSpan(min(saved.start, new.start), max(saved.end, new.end)))
    }

    enum RangeRelation: Equatable {
        case apart
        case inside
        case union(TextSpan)
    }
}

/// What pressing the hotkey did.
public enum CaptureOutcome: Sendable, Equatable {
    case added(Highlight)
    /// A saved highlight grew. `absorbed` are other saved highlights it swallowed on the way.
    case extended(Highlight, absorbed: [String])
    case removed(Highlight)
}

public protocol HighlightAdapter: Sendable {
    var id: String { get }
    var version: Int { get }
    /// More specific adapters this one hands off to before answering itself.
    var children: [any HighlightAdapter] { get }
    func claim(_ context: CaptureContext) -> Claim?
    func resolve(_ highlight: Highlight) -> ResolveAction
    /// Where this highlight is in the window, or nil if it is not there or cannot be told
    /// apart from a lookalike. Painting in the wrong place is worse than not painting.
    func locate(_ highlight: Highlight, in window: WindowSnapshot) -> PaintMatch?
    /// The same, for highlights that can run across several fragments.
    func locateAll(_ highlight: Highlight, in window: WindowSnapshot) -> [PaintMatch]
    /// How a new capture relates to one of this adapter's saved highlights.
    func combine(_ new: Highlight, with saved: Highlight) -> Combination
    /// The saved highlight moved to cover exactly what `new` covers, when both are in the
    /// same place. This is what dragging a handle does, and unlike `combine` it can shrink.
    /// Whether a fresh capture is in the same place as a saved highlight (the same message, the
    /// same document), so that the saved one may take its edges.
    func isSamePlace(_ saved: Highlight, as new: Highlight) -> Bool
    /// For highlights that live in a terminal: the process whose terminal shows them, so the
    /// terminal's character grid can be read.
    func terminalProcess(for highlight: Highlight) -> Int32?
    /// False only when the highlight cannot possibly be in a window with this title and document,
    /// so the window's text need not be read for it. When in doubt, true.
    func couldAppear(_ highlight: Highlight, inWindowTitled title: String, documentURL: String?) -> Bool
    /// For a window of `bundleID` titled `title`: the terminal devices its own app says the window
    /// shows, asked only when the window's size cannot tell. Nil when this adapter cannot say.
    func windowDevices(bundleID: String, title: String) -> Set<String>?
    /// Whether a window still shows this highlight's place, asked before reusing a match found in
    /// the same text earlier. Only the identity checks that can change without the text changing.
    func stillShows(_ highlight: Highlight, in window: WindowSnapshot) -> Bool
}

extension HighlightAdapter {
    public var children: [any HighlightAdapter] { [] }
    public func locate(_ highlight: Highlight, in window: WindowSnapshot) -> PaintMatch? { nil }
    public func locateAll(_ highlight: Highlight, in window: WindowSnapshot) -> [PaintMatch] {
        locate(highlight, in: window).map { [$0] } ?? []
    }
    public func combine(_ new: Highlight, with saved: Highlight) -> Combination { .unrelated }
    /// By default: the same app, the same window title and the same address.
    public func isSamePlace(_ saved: Highlight, as new: Highlight) -> Bool {
        saved.appBundleID == new.appBundleID && saved.windowTitle == new.windowTitle && saved.url == new.url
    }
    public func terminalProcess(for highlight: Highlight) -> Int32? { nil }
    public func couldAppear(_ highlight: Highlight, inWindowTitled title: String, documentURL: String?) -> Bool { true }
    public func windowDevices(bundleID: String, title: String) -> Set<String>? { nil }
    public func stillShows(_ highlight: Highlight, in window: WindowSnapshot) -> Bool { true }
}

/// Runs the adapter chain. The first adapter to claim a capture owns the highlight.
public struct AdapterRegistry: Sendable {
    public var adapters: [any HighlightAdapter]

    public init(adapters: [any HighlightAdapter]) {
        self.adapters = adapters
    }

    private func claim(_ adapters: [any HighlightAdapter], _ context: CaptureContext)
        -> (any HighlightAdapter, Claim)?
    {
        for adapter in adapters {
            if let nested = claim(adapter.children, context) { return nested }
            if let own = adapter.claim(context) { return (adapter, own) }
        }
        return nil
    }

    public func capture(_ context: CaptureContext) -> Highlight? {
        guard !context.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let (adapter, claim) = claim(adapters, context)
        else { return nil }
        return Highlight(
            createdAt: context.capturedAt, quote: context.quote, prefix: context.prefix,
            suffix: context.suffix, appBundleID: context.appBundleID, appName: context.appName,
            windowTitle: TerminalAdapter.bundleIDs.contains(context.appBundleID)
                ? TerminalAdapter.cleanTitle(context.windowTitle) : context.windowTitle, url: claim.url ?? context.webURL,
            adapterID: adapter.id, adapterVersion: adapter.version, precision: claim.precision,
            locator: claim.locator)
    }

    private func find(_ adapters: [any HighlightAdapter], _ id: String) -> (any HighlightAdapter)? {
        for adapter in adapters {
            if adapter.id == id { return adapter }
            if let nested = find(adapter.children, id) { return nested }
        }
        return nil
    }

    public func resolve(_ highlight: Highlight) -> ResolveAction {
        guard let adapter = find(adapters, highlight.adapterID) else {
            return .activate(bundleID: highlight.appBundleID)
        }
        return adapter.resolve(highlight)
    }

    /// Decides what a new capture means given what is already saved: a new highlight, an
    /// extension of one it overlaps, or the removal of one it lies inside.
    public func reconcile(_ new: Highlight, existing: [Highlight]) -> CaptureOutcome {
        guard let adapter = find(adapters, new.adapterID) else { return .added(new) }
        let neighbours = existing.filter { $0.adapterID == new.adapterID && $0.appBundleID == new.appBundleID && $0.id != new.id }
        if let container = neighbours.first(where: { adapter.combine(new, with: $0) == .removes }) {
            return .removed(container)
        }
        var grown: Highlight?
        var absorbed: [String] = []
        var current = new
        for saved in neighbours {
            guard case .extends(var merged) = adapter.combine(current, with: saved) else { continue }
            if let first = grown {
                // A second saved highlight is bridged by the same selection: fold it into the first.
                // It survives as itself: its identity and its own settings, not the absorbed one's.
                absorbed.append(saved.id)
                merged = merged.keepingIdentity(of: first)
            } else {
                merged = merged.keepingIdentity(of: saved)
            }
            grown = merged
            current = merged
        }
        if let grown { return .extended(grown, absorbed: absorbed) }
        return .added(new)
    }

    public func terminalProcess(for highlight: Highlight) -> Int32? {
        find(adapters, highlight.adapterID)?.terminalProcess(for: highlight)
    }

    /// The kept matches whose window still shows their highlight's place.
    public func stillShown(_ matches: [PaintMatch], highlights: [Highlight], in window: WindowSnapshot) -> [PaintMatch] {
        ReadScope.run { keptStillShown(matches, highlights: highlights, in: window) }
    }

    private func keptStillShown(_ matches: [PaintMatch], highlights: [Highlight], in window: WindowSnapshot) -> [PaintMatch] {
        let byID = Dictionary(highlights.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return matches.filter { match in
            guard let highlight = byID[match.highlightID] else { return false }
            return find(adapters, highlight.adapterID)?.stillShows(highlight, in: window) ?? true
        }
    }

    /// The terminal devices a window's own app says it shows, from the first adapter that can say.
    public func windowDevices(bundleID: String, title: String) -> Set<String>? {
        for adapter in adapters { if let devices = adapter.windowDevices(bundleID: bundleID, title: title) { return devices } }
        return nil
    }

    /// Whether any of the highlights could be in a window with this title and document.
    public func couldAppear(_ highlights: [Highlight], inWindowTitled title: String, documentURL: String?) -> Bool {
        highlights.contains { highlight in
            find(adapters, highlight.adapterID)?.couldAppear(highlight, inWindowTitled: title, documentURL: documentURL) ?? true
        }
    }

    /// Re-captures `context` and, if it lands in the same place as `saved`, returns `saved`
    /// resized to it. Nil when the new range is somewhere else or cannot be pinned down.
    /// A saved highlight given new edges, as if `context` had been selected by hand. The same rule
    /// for every adapter: the new edges must be claimed by the same adapter and lie in the same
    /// place (the adapter says what "same place" means), and the highlight keeps its identity and look.
    public func resize(_ saved: Highlight, to context: CaptureContext) -> Highlight? {
        guard let candidate = capture(context), candidate.adapterID == saved.adapterID,
            let adapter = find(adapters, saved.adapterID), adapter.isSamePlace(saved, as: candidate)
        else { return nil }
        return candidate.keepingIdentity(of: saved)
    }

    /// Every saved highlight that can be placed, without doubt, in what the window shows.
    public func paintMatches(_ highlights: [Highlight], in window: WindowSnapshot) -> [PaintMatch] {
        ReadScope.run {
            highlights.flatMap { highlight -> [PaintMatch] in
                guard highlight.appBundleID == window.appBundleID else { return [] }
                return find(adapters, highlight.adapterID)?.locateAll(highlight, in: window) ?? []
            }
        }
    }
}

/// Answers shared by every highlight looked for in one read of one window, and never beyond it:
/// what a window shows can change between reads.
public enum ReadScope {
    private static let key = "HighlightCore.ReadScope"

    final class Answers { var values: [String: Any] = [:] }

    /// Runs `body` with a fresh scope, unless one is already open on this thread.
    static func run<T>(_ body: () -> T) -> T {
        let thread = Thread.current.threadDictionary
        if thread[key] != nil { return body() }
        thread[key] = Answers()
        defer { thread[key] = nil }
        return body()
    }

    /// The answer to `name` in the open scope, worked out once. Without a scope, worked out every time.
    static func memo<T>(_ name: String, _ make: () -> T) -> T {
        guard let answers = Thread.current.threadDictionary[key] as? Answers else { return make() }
        if let kept = answers.values[name] as? T { return kept }
        let value = make()
        answers.values[name] = value
        return value
    }
}
