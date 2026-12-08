import Foundation

// Swift port of the Reader highlight SDK's anchor and re-find logic
// (TheGeneral/reader-parser/highlight-sdk/src/index.ts). Offsets are UTF-16
// code units, matching both the SDK and the macOS Accessibility API.

public struct TextSection: Codable, Equatable, Sendable {
    public var id: String
    public var text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

/// Wire-compatible with the SDK's `TextHighlightAnchor`.
public struct TextAnchor: Codable, Equatable, Sendable {
    public var id: String
    public var sectionID: String
    public var endSectionID: String?
    public var start: Int
    public var end: Int
    public var exact: String
    public var prefix: String
    public var suffix: String
    public var displayText: String?

    enum CodingKeys: String, CodingKey {
        case id
        case sectionID = "section_id"
        case endSectionID = "end_section_id"
        case start, end, exact, prefix, suffix
        case displayText = "display_text"
    }

    public init(
        id: String, sectionID: String, endSectionID: String? = nil, start: Int, end: Int,
        exact: String, prefix: String, suffix: String, displayText: String? = nil
    ) {
        self.id = id
        self.sectionID = sectionID
        self.endSectionID = endSectionID
        self.start = start
        self.end = end
        self.exact = exact
        self.prefix = prefix
        self.suffix = suffix
        self.displayText = displayText
    }
}

/// A half-open range of UTF-16 offsets into the joined section texts.
public struct TextSpan: Equatable, Sendable {
    public var start: Int
    public var end: Int

    public init(_ start: Int, _ end: Int) {
        self.start = start
        self.end = end
    }
}

public enum Anchors {
    static let contextLength = Tuning.anchorContext

    static func joined(_ sections: [TextSection]) -> NSString {
        sections.map(\.text).joined() as NSString
    }

    /// Slice by UTF-16 offsets without leaving half of a surrogate pair at either end.
    static func slice(_ text: NSString, _ from: Int, _ to: Int) -> String {
        var a = max(0, min(text.length, from))
        var b = max(a, min(text.length, to))
        if a < b, UTF16.isTrailSurrogate(text.character(at: a)) { a += 1 }
        if a < b, UTF16.isLeadSurrogate(text.character(at: b - 1)) { b -= 1 }
        return text.substring(with: NSRange(location: a, length: b - a))
    }

    private static func locate(_ sections: [TextSection], _ position: Int, start: Bool)
        -> (index: Int, offset: Int)?
    {
        var base = 0
        for (index, section) in sections.enumerated() {
            let end = base + (section.text as NSString).length
            if (start && position < end) || (!start && position <= end) {
                return (index, position - base)
            }
            base = end
        }
        return nil
    }

    /// Create a durable quote-and-position anchor from global document offsets.
    public static func anchorFromOffsets(
        _ sections: [TextSection], start: Int, end: Int, id: String
    ) -> TextAnchor? {
        let text = joined(sections)
        guard start >= 0, end <= text.length, end > start,
            let first = locate(sections, start, start: true),
            let last = locate(sections, end, start: false)
        else { return nil }
        return TextAnchor(
            id: id,
            sectionID: sections[first.index].id,
            endSectionID: first.index == last.index ? nil : sections[last.index].id,
            start: first.offset,
            end: last.offset,
            exact: text.substring(with: NSRange(location: start, length: end - start)),
            prefix: slice(text, start - contextLength, start),
            suffix: slice(text, end, end + contextLength)
        )
    }

    /// Verify a saved placement against the document revision that owns it.
    public static func committedRange(_ sections: [TextSection], _ anchor: TextAnchor) -> TextSpan? {
        guard !anchor.exact.isEmpty, anchor.start >= 0, anchor.end >= 0 else { return nil }
        let lastID = anchor.endSectionID ?? anchor.sectionID
        guard let first = sections.firstIndex(where: { $0.id == anchor.sectionID }),
            let last = sections.firstIndex(where: { $0.id == lastID }),
            first <= last,
            anchor.start < (sections[first].text as NSString).length,
            anchor.end <= (sections[last].text as NSString).length
        else { return nil }
        let lengths = sections.map { ($0.text as NSString).length }
        let start = lengths[..<first].reduce(0, +) + anchor.start
        let end = lengths[..<last].reduce(0, +) + anchor.end
        let text = joined(sections)
        guard end > start,
            text.substring(with: NSRange(location: start, length: end - start)) == anchor.exact
        else { return nil }
        return TextSpan(start, end)
    }

    private enum Found {
        case at(TextSpan)
        case ambiguous
        case missing
    }

    /// Resolve an anchor after the saved document revision has changed or is unknown.
    public static func reattachAnchor(_ sections: [TextSection], _ anchor: TextAnchor) -> TextSpan? {
        guard !anchor.exact.isEmpty else { return nil }
        let text = joined(sections)
        let lastID = anchor.endSectionID ?? anchor.sectionID
        let first = sections.firstIndex(where: { $0.id == anchor.sectionID })
        let last = sections.firstIndex(where: { $0.id == lastID })
        let requireContext = first == nil || last == nil
        let prefix = anchor.prefix as NSString
        let suffix = anchor.suffix as NSString

        func findQuote(_ quoteText: String) -> Found {
            let quote = quoteText as NSString
            var best: TextSpan?
            var score = -1
            var tie = false
            for at in UTF16Search.occurrences(of: quote, in: text) {
                let candidate =
                    UTF16Search.commonSuffix(text, endingAt: at, prefix)
                    + UTF16Search.commonPrefix(text, startingAt: at + quote.length, suffix)
                if candidate > score {
                    best = TextSpan(at, at + quote.length)
                    score = candidate
                    tie = false
                } else if candidate == score {
                    tie = true
                }
            }
            guard let best else { return .missing }
            if tie { return .ambiguous }
            let available = prefix.length + suffix.length
            let minimum: Int
            if !requireContext || (available == 0 && quote.length >= 32) {
                minimum = 0
            } else if available == 0 {
                return .missing
            } else {
                minimum = min(available, 8)
            }
            return score < minimum ? .missing : .at(best)
        }

        switch findQuote(anchor.exact) {
        case .at(let span): return span
        case .ambiguous: return nil
        case .missing: break
        }
        if let display = anchor.displayText, display != anchor.exact {
            switch findQuote(display) {
            case .at(let span): return span
            case .ambiguous: return nil
            case .missing: break
            }
        }
        if let first, first == last, anchor.endSectionID == nil {
            return reattachNormalized(text, anchor)
        }
        return nil
    }

    /// Preserve a placement across a reparse when its anchored section is unchanged.
    public static func reattachReparsed(
        before: [TextSection], after: [TextSection], _ anchor: TextAnchor
    ) -> TextSpan? {
        let lastID = anchor.endSectionID ?? anchor.sectionID
        func span(_ sections: [TextSection]) -> [TextSection] {
            guard let a = sections.firstIndex(where: { $0.id == anchor.sectionID }),
                let b = sections.firstIndex(where: { $0.id == lastID }), b >= a
            else { return [] }
            return Array(sections[a...b])
        }
        let oldSpan = span(before)
        let newSpan = span(after)
        if !oldSpan.isEmpty, oldSpan == newSpan, let committed = committedRange(after, anchor) {
            return committed
        }
        let origin = committedRange(before, anchor)
        let oldResolution = origin != nil ? reattachAnchor(before, anchor) : nil
        if let origin, oldResolution != origin {
            // The saved context no longer identifies the original spot, so rebuild
            // context from the old revision and search only the same section.
            if anchor.endSectionID != nil { return nil }
            guard let oldSection = before.first(where: { $0.id == anchor.sectionID }),
                let newIndex = after.firstIndex(where: { $0.id == anchor.sectionID })
            else { return nil }
            _ = origin
            let oldText = oldSection.text as NSString
            var local = anchor
            local.prefix = slice(oldText, anchor.start - contextLength, anchor.start)
            local.suffix = slice(oldText, anchor.end, anchor.end + contextLength)
            guard let found = reattachNormalized(after[newIndex].text as NSString, local) else {
                return nil
            }
            let base = after[..<newIndex].reduce(0) { $0 + ($1.text as NSString).length }
            return TextSpan(base + found.start, base + found.end)
        }
        return reattachAnchor(after, anchor)
    }

    // MARK: Whitespace- and hyphenation-tolerant fallback

    struct Normalized {
        var value: [UInt16] = []
        var starts: [Int] = []
        var ends: [Int] = []
    }

    static func isJSWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F,
            0x3000, 0xFEFF:
            return true
        default:
            return false
        }
    }

    static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
            return true
        default:
            return false
        }
    }

    static func normalized(_ text: String) -> Normalized {
        let scalars = Array(text.unicodeScalars)
        var result = Normalized()
        var offset = 0
        for (index, scalar) in scalars.enumerated() {
            let width = UTF16.width(scalar)
            var dropHyphen = false
            if (scalar == "-" || scalar.value == 0xAD), index > 0, isLetter(scalars[index - 1]) {
                let next = scalars[(index + 1)...].first(where: { !isJSWhitespace($0) })
                dropHyphen = next.map(isLetter) ?? false
            }
            if !isJSWhitespace(scalar) && !dropHyphen {
                for (unit, code) in String(scalar).utf16.enumerated() {
                    result.value.append(code)
                    result.starts.append(offset + unit)
                    result.ends.append(offset + unit + 1)
                }
            }
            offset += width
        }
        return result
    }

    static func reattachNormalized(_ text: NSString, _ anchor: TextAnchor) -> TextSpan? {
        let prefixLength = (anchor.prefix as NSString).length
        let exactLength = (anchor.exact as NSString).length
        guard prefixLength + (anchor.suffix as NSString).length >= 8 else { return nil }
        let old = normalized(anchor.prefix + anchor.exact + anchor.suffix)
        let begin = old.ends.filter { $0 <= prefixLength }.count
        let finish = old.ends.filter { $0 <= prefixLength + exactLength }.count
        let quote = Array(old.value[begin..<finish])
        guard quote.count >= 3 else { return nil }
        let before = Array(old.value[max(0, begin - contextLength)..<begin])
        let after = Array(old.value[finish..<min(old.value.count, finish + contextLength)])
        let current = normalized(text as String)
        var best: TextSpan?
        var score = -1
        var tie = false
        for at in UTF16Search.occurrences(of: quote, in: current.value) {
            let start = current.starts[at]
            let end = current.ends[at + quote.count - 1]
            if end - start > exactLength * 2 + 32 { continue }
            let candidate =
                UTF16Search.commonSuffix(current.value, endingAt: at, before)
                + UTF16Search.commonPrefix(current.value, startingAt: at + quote.count, after)
            if candidate > score {
                best = TextSpan(start, end)
                score = candidate
                tie = false
            } else if candidate == score {
                tie = true
            }
        }
        guard let best, !tie, score >= 8 else { return nil }
        return best
    }
}

/// Exact, overlapping substring search over UTF-16 code units.
enum UTF16Search {
    static func occurrences(of needle: NSString, in haystack: NSString) -> [Int] {
        guard needle.length > 0, needle.length <= haystack.length else { return [] }
        var found: [Int] = []
        var at = 0
        while at + needle.length <= haystack.length {
            let range = haystack.range(
                of: needle as String, options: .literal,
                range: NSRange(location: at, length: haystack.length - at))
            if range.location == NSNotFound { break }
            found.append(range.location)
            at = range.location + 1
        }
        return found
    }

    static func occurrences(of needle: [UInt16], in haystack: [UInt16]) -> [Int] {
        guard !needle.isEmpty, needle.count <= haystack.count else { return [] }
        var found: [Int] = []
        let unit = MemoryLayout<UInt16>.size
        haystack.withUnsafeBytes { hay in
            needle.withUnsafeBytes { pin in
                var byte = 0
                while byte + pin.count <= hay.count {
                    guard
                        let hit = memmem(
                            hay.baseAddress! + byte, hay.count - byte, pin.baseAddress!, pin.count)
                    else { break }
                    let position = hay.baseAddress!.distance(to: UnsafeRawPointer(hit))
                    // A hit on an odd byte straddles two code units and is not a real match.
                    if position % unit == 0 {
                        found.append(position / unit)
                        byte = position + unit
                    } else {
                        byte = position + 1
                    }
                }
            }
        }
        return found
    }

    static func commonSuffix(_ text: NSString, endingAt end: Int, _ context: NSString) -> Int {
        var count = 0
        while count < context.length, end - count - 1 >= 0,
            text.character(at: end - count - 1) == context.character(at: context.length - count - 1)
        { count += 1 }
        return count
    }

    static func commonPrefix(_ text: NSString, startingAt start: Int, _ context: NSString) -> Int {
        var count = 0
        while count < context.length, start + count < text.length,
            text.character(at: start + count) == context.character(at: count)
        { count += 1 }
        return count
    }

    static func commonSuffix(_ text: [UInt16], endingAt end: Int, _ context: [UInt16]) -> Int {
        var count = 0
        while count < context.count, end - count - 1 >= 0,
            text[end - count - 1] == context[context.count - count - 1]
        { count += 1 }
        return count
    }

    static func commonPrefix(_ text: [UInt16], startingAt start: Int, _ context: [UInt16]) -> Int {
        var count = 0
        while count < context.count, start + count < text.count,
            text[start + count] == context[count]
        { count += 1 }
        return count
    }
}
