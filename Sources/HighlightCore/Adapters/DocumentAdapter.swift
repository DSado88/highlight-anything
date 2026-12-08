import Foundation

/// Shared by the adapters whose highlights are anchored by their own words: finding them
/// among a window's runs of text, and joining or removing them by comparing text.
enum TextAnchoring {
    /// Finds the highlight in the window's joined text. `needsContext` demands that the words
    /// around the quote agree too, which is what identifies the document when nothing else does.
    static func locate(_ highlight: Highlight, in window: WindowSnapshot, needsContext: Bool) -> [PaintMatch] {
        guard !window.fragments.isEmpty else { return [] }
        let joined = window.joined()
        let finder = RenderedTextLocator(sections: [TextSection(id: "window", text: joined.text)])
        guard case .found(let span, let score) = finder.locate(quote: highlight.quote, prefix: highlight.prefix, suffix: highlight.suffix)
        else { return [] }
        if needsContext {
            // How much surrounding text was saved, and how much of it is here. A highlight saved
            // with almost nothing around it cannot be told from the same words somewhere else.
            let available =
                min(RenderedTextLocator.contextUnits, Skeleton(highlight.prefix).units.count)
                + min(RenderedTextLocator.contextUnits, Skeleton(highlight.suffix).units.count)
            guard available >= minimumContext, score >= min(strongContext, available) else { return [] }
        }
        return window.pieces(of: span, starts: joined.starts, highlightID: highlight.id)
    }

    /// Where a capture sits relative to a saved highlight, found by placing either one among the
    /// other's surroundings (a long capture can reach past the saved ones). Nil when neither places.
    static func relation(_ new: Highlight, to saved: Highlight) -> Combination.RangeRelation? {
        placement(new, to: saved).map { Combination.relate(saved: $0.saved, new: $0.new) }
    }

    /// Both captures' spans inside one shared text (either one's quote with its surroundings).
    static func placement(_ new: Highlight, to saved: Highlight) -> (text: NSString, saved: TextSpan, new: TextSpan)? {
        func place(_ inner: Highlight, among outer: Highlight) -> (text: NSString, inner: TextSpan, outer: TextSpan)? {
            let around = outer.prefix + outer.quote + outer.suffix
            let window = WindowSnapshot(appBundleID: outer.appBundleID, title: "", fragments: [around])
            guard let match = locate(inner, in: window, needsContext: false).first else { return nil }
            let start = (outer.prefix as NSString).length
            return (around as NSString, match.range, TextSpan(start, start + (outer.quote as NSString).length))
        }
        if let placed = place(new, among: saved) { return (placed.text, placed.outer, placed.inner) }
        if let placed = place(saved, among: new) { return (placed.text, placed.inner, placed.outer) }
        return nil
    }

    static let minimumContext = Tuning.minimumContext
    static let strongContext = Tuning.trustedLength

    /// Compares two captures of the same document as text: one inside the other, or the end
    /// of one running into the start of the other.
    static func combine(_ new: Highlight, with saved: Highlight) -> Combination {
        func flat(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let added = flat(new.quote)
        let existing = flat(saved.quote)
        guard !added.isEmpty, !existing.isEmpty else { return .unrelated }
        if existing.contains(added) { return .removes }
        var grown = saved
        // Keep the captured line breaks when the texts line up as captured: they mark paragraphs.
        if new.quote.contains(saved.quote) {
            grown.quote = new.quote
            grown.prefix = new.prefix
            grown.suffix = new.suffix
        } else if let overlap = BrowserAdapter.overlap(endOf: saved.quote, startOf: new.quote) {
            grown.quote = saved.quote + new.quote.dropFirst(overlap)
            grown.suffix = new.suffix
        } else if let overlap = BrowserAdapter.overlap(endOf: new.quote, startOf: saved.quote) {
            grown.quote = new.quote + saved.quote.dropFirst(overlap)
            grown.prefix = new.prefix
        } else if added.contains(existing) {
            grown.quote = added
            grown.prefix = new.prefix
            grown.suffix = new.suffix
        } else if let overlap = BrowserAdapter.overlap(endOf: existing, startOf: added) {
            grown.quote = existing + added.dropFirst(overlap)
            grown.suffix = new.suffix
        } else if let overlap = BrowserAdapter.overlap(endOf: added, startOf: existing) {
            grown.quote = added + existing.dropFirst(overlap)
            grown.prefix = new.prefix
        } else {
            return .unrelated
        }
        return .extends(grown)
    }
}

public struct DocumentLocator: Codable, Equatable, Sendable {
    public var bundleID: String
    public var windowTitle: String
    /// A file the window was showing, if it said so.
    public var fileURL: String?
}

/// Any app that shows its content as runs of text: Outlook, Teams, Slack, Notes, Word and
/// the rest. There is no message ID or address to go by, so a highlight is identified by
/// its words together with the words around it, and painted wherever that passage appears
/// in the same app.
public struct DocumentAdapter: HighlightAdapter {
    public let id = "document"
    public let version = 1

    public init() {}

    public func claim(_ context: CaptureContext) -> Claim? {
        // Without enough surrounding text there is nothing to identify the place by.
        let around = Skeleton(context.prefix).units.count + Skeleton(context.suffix).units.count
        // A quote with no letters or digits cannot be found again, so it is not a document highlight.
        guard !context.fragments.isEmpty, around >= TextAnchoring.minimumContext, !Skeleton(context.quote).units.isEmpty
        else { return nil }
        var file: String?
        if let document = context.documentURL, let url = URL(string: document), url.isFileURL, !url.hasDirectoryPath { file = document }
        return Claim(
            precision: .document,
            encoding: DocumentLocator(bundleID: context.appBundleID, windowTitle: context.windowTitle, fileURL: file), url: file)
    }

    public func resolve(_ highlight: Highlight) -> ResolveAction {
        let locator = try? JSONDecoder().decode(DocumentLocator.self, from: Data(highlight.locator.utf8))
        if let file = locator?.fileURL, let url = URL(string: file), FileManager.default.fileExists(atPath: url.path) {
            return .openFile(url, bundleID: highlight.appBundleID)
        }
        return .activate(bundleID: highlight.appBundleID)
    }

    public func locateAll(_ highlight: Highlight, in window: WindowSnapshot) -> [PaintMatch] {
        guard highlight.appBundleID == window.appBundleID else { return [] }
        return TextAnchoring.locate(highlight, in: window, needsContext: true)
    }

    public func combine(_ new: Highlight, with saved: Highlight) -> Combination {
        // Two captures are in the same document when one is found among the other's surroundings.
        guard new.appBundleID == saved.appBundleID, let relation = TextAnchoring.relation(new, to: saved)
        else { return .unrelated }
        if relation == .apart { return .unrelated }
        let combined = TextAnchoring.combine(new, with: saved)
        if combined == .removes, relation != .inside { return .unrelated }
        // The text join is kept only when it spells what lies between the captures' positions;
        // on repetitive text it can join at the wrong spot, and with little text in common it fails.
        if case .union(let span) = relation, let placed = TextAnchoring.placement(new, to: saved) {
            let between = placed.text.substring(with: NSRange(location: span.start, length: span.end - span.start))
            if case .extends(let joined) = combined, Skeleton(joined.quote).units == Skeleton(between).units {
                return combined
            }
            var grown = saved
            grown.quote = between
            grown.prefix = placed.saved.start <= placed.new.start ? saved.prefix : new.prefix
            grown.suffix = placed.saved.end >= placed.new.end ? saved.suffix : new.suffix
            return .extends(grown)
        }
        return combined
    }
}
