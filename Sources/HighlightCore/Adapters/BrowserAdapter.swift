import Foundation

public struct BrowserLocator: Codable, Equatable, Sendable {
    public var url: String
    public var bundleID: String
}

/// Returns to a web page scrolled to the passage, using the browser's own text-fragment links.
public struct BrowserAdapter: HighlightAdapter {
    public let id = "browser"
    public let version = 1

    public static let bundleIDs: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome",
        "com.google.Chrome.canary", "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.brave.Browser", "com.microsoft.edgemac", "org.mozilla.firefox", "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera", "org.chromium.Chromium",
    ]

    public init() {}

    public func claim(_ context: CaptureContext) -> Claim? {
        guard Self.bundleIDs.contains(context.appBundleID), let url = context.webURL,
            url.hasPrefix("http://") || url.hasPrefix("https://")
        else { return nil }
        // Punctuation alone names no passage: the page is all that can be returned to.
        let anchored = !Skeleton(context.quote).units.isEmpty
        return Claim(
            precision: anchored ? .exact : .document, encoding: BrowserLocator(url: url, bundleID: context.appBundleID), url: url)
    }

    public func resolve(_ highlight: Highlight) -> ResolveAction {
        guard let locator = try? JSONDecoder().decode(BrowserLocator.self, from: Data(highlight.locator.utf8)),
            let url = Skeleton(highlight.quote).units.isEmpty
                ? URL(string: locator.url) : Self.textFragmentURL(page: locator.url, quote: highlight.quote)
        else { return .unavailable("This highlight's saved web address could not be read.") }
        return .openURL(url, bundleID: locator.bundleID)
    }

    /// Painted wherever the passage appears on the same page, which the address identifies.
    public func locateAll(_ highlight: Highlight, in window: WindowSnapshot) -> [PaintMatch] {
        guard highlight.appBundleID == window.appBundleID,
            let locator = try? JSONDecoder().decode(BrowserLocator.self, from: Data(highlight.locator.utf8)),
            let showing = window.webURL, Self.page(showing) == Self.page(locator.url)
        else { return [] }
        return TextAnchoring.locate(highlight, in: window, needsContext: false)
    }

    /// A web capture carries no position, only its text, so two captures on the same page are
    /// compared as text: one inside the other, or the end of one running into the start of the other.
    public func combine(_ new: Highlight, with saved: Highlight) -> Combination {
        let decoder = JSONDecoder()
        guard let fresh = try? decoder.decode(BrowserLocator.self, from: Data(new.locator.utf8)),
            let kept = try? decoder.decode(BrowserLocator.self, from: Data(saved.locator.utf8)),
            Self.page(fresh.url) == Self.page(kept.url)
        else { return .unrelated }
        // The words recurring is not enough: when the captures can be placed among each other's
        // surroundings, a capture elsewhere on the page neither removes nor grows (moves) the highlight.
        let relation = TextAnchoring.relation(new, to: saved)
        if relation == .apart { return .unrelated }
        // Overlapping captures with their surroundings always place, unless a quote outruns the
        // saved surroundings; so with context on both and short quotes, no placement means elsewhere.
        func placeable(_ h: Highlight) -> Bool {
            // Punctuation alone can never be placed, so it is compared as text only.
            !(h.prefix.isEmpty && h.suffix.isEmpty) && (h.quote as NSString).length < Tuning.longestTextFragment
                && !Skeleton(h.quote).units.isEmpty
        }
        if relation == nil, placeable(new), placeable(saved) { return .unrelated }
        let combined = TextAnchoring.combine(new, with: saved)
        if combined == .removes, let relation, relation != .inside { return .unrelated }
        // As for documents: a text join must spell what lies between the captures' positions.
        if case .union(let span)? = relation, let placed = TextAnchoring.placement(new, to: saved) {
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

    /// The address without its fragment: the same page whichever heading it was opened at.
    static func page(_ url: String) -> String {
        String(url.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }

    /// Length of the longest run that ends `first` and begins `second`, if it is long enough to trust.
    static func overlap(endOf first: String, startOf second: String, minimum: Int = 8) -> Int? {
        let a = Array(first)
        let b = Array(second)
        var length = min(a.count, b.count)
        while length >= minimum {
            if a[(a.count - length)...].elementsEqual(b[..<length]) { return length }
            length -= 1
        }
        return nil
    }

    /// Builds `page#:~:text=…`, which makes the browser scroll to and highlight the quote.
    public static func textFragmentURL(page: String, quote: String) -> URL? {
        let words = quote.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return URL(string: page) }
        let spansBlocks = quote.trimmingCharacters(in: .whitespacesAndNewlines).contains(where: \.isNewline)
        let whole = words.joined(separator: " ")
        var directive: String
        // A quote crossing paragraphs, or a long one, is matched by its first and last words.
        if (spansBlocks && words.count >= 2) || (whole.count > Tuning.longestTextFragment && words.count >= 4) {
            let edge = min(5, words.count / 2)
            let start = words.prefix(edge).joined(separator: " ")
            let end = words.suffix(edge).joined(separator: " ")
            directive = "\(encode(start)),\(encode(end))"
        } else {
            directive = encode(whole)
        }
        directive = "text=" + directive
        var base = page
        if let existing = base.range(of: ":~:") { base = String(base[..<existing.lowerBound]) }
        if base.hasSuffix("#") { base.removeLast() }
        let joiner = base.contains("#") ? ":~:" : "#:~:"
        return URL(string: base + joiner + directive)
    }

    /// Text fragments give `-`, `,` and `&` meaning, so everything but letters and digits is escaped.
    static func encode(_ text: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}
