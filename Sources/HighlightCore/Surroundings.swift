import Foundation

/// Works out the text around a selection from the full text of the element it is in.
public enum Surroundings {
    public struct Context: Equatable, Sendable {
        public var prefix: String
        public var suffix: String
    }

    /// Apps report where the selection sits, but not always usefully: Ghostty gives no
    /// usable position. So the reported range is trusted only when it really holds the
    /// quote; otherwise the quote is searched for, and used only if it appears once.
    public static func find(
        quote: String, in value: String, reportedRange: NSRange?, contextLength: Int = Tuning.savedContext
    ) -> Context? {
        let text = value as NSString
        let needle = quote as NSString
        guard needle.length > 0 else { return nil }

        func context(_ start: Int, _ end: Int) -> Context {
            Context(
                prefix: Anchors.slice(text, start - contextLength, start),
                suffix: Anchors.slice(text, end, end + contextLength))
        }

        if let range = reportedRange, range.location >= 0, range.length > 0, NSMaxRange(range) <= text.length,
            sameIgnoringWhitespace(text.substring(with: range), quote)
        {
            return context(range.location, NSMaxRange(range))
        }

        // A selection can join lines the screen text breaks, so it must also be unique when
        // compared without whitespace: "into " can match exactly elsewhere than "into⏎".
        let compactQuote = Anchors.normalized(quote).value
        let compactText = Anchors.normalized(value)
        let loose = UTF16Search.occurrences(of: compactQuote, in: compactText.value)
        let exact = UTF16Search.occurrences(of: needle, in: text)
        if exact.count > 1 || loose.count > 1 { return nil }
        if exact.count == 1 { return context(exact[0], exact[0] + needle.length) }
        guard loose.count == 1, !compactQuote.isEmpty else { return nil }
        return context(compactText.starts[loose[0]], compactText.ends[loose[0] + compactQuote.count - 1])
    }

    private static func sameIgnoringWhitespace(_ a: String, _ b: String) -> Bool {
        Anchors.normalized(a).value == Anchors.normalized(b).value
    }
}
