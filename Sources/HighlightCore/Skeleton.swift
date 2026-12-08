import Foundation

/// The letters and digits of a text, with a map back to where each came from.
///
/// A terminal shows a message re-wrapped, indented, and with its markdown
/// rendered away, so the raw message and the on-screen text share little beyond
/// their letters and digits. Comparing skeletons lets one be found in the other.
struct Skeleton {
    var units: [UInt16] = []
    /// UTF-16 offset in the original text of each kept unit.
    var starts: [Int32] = []

    init(_ text: String, skipping skipped: [NSRange] = []) {
        units.reserveCapacity(text.utf16.count / 2)
        starts.reserveCapacity(text.utf16.count / 2)
        var offset = 0
        var skipIndex = 0
        for scalar in text.unicodeScalars {
            let width = UTF16.width(scalar)
            while skipIndex < skipped.count, NSMaxRange(skipped[skipIndex]) <= offset {
                skipIndex += 1
            }
            let isSkipped = skipIndex < skipped.count && skipped[skipIndex].location <= offset
            if !isSkipped && Skeleton.keeps(scalar) {
                var unit = 0
                for code in String(scalar).utf16 {
                    units.append(code)
                    starts.append(Int32(offset + unit))
                    unit += 1
                }
            }
            offset += width
        }
    }

    static func keeps(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
            .decimalNumber, .letterNumber, .otherNumber, .nonspacingMark, .spacingMark:
            return true
        default:
            return false
        }
    }

    /// The target part of markdown links, `(https://…)`, which terminals hide.
    static func markdownLinkTargets(in text: String) -> [NSRange] {
        let pattern = #"(?<=\])\((?:[^()\s]|\([^()\s]*\))+\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let whole = NSRange(location: 0, length: (text as NSString).length)
        return regex.matches(in: text, range: whole).map(\.range)
    }
}

public enum LocateResult: Equatable, Sendable {
    case found(TextSpan, score: Int)
    /// The quote appears more than once and the surrounding text cannot tell them apart.
    case ambiguous
    case missing
}

/// Finds on-screen text inside the raw sections it was rendered from.
public struct RenderedTextLocator {
    public let sections: [TextSection]
    private let variants: [Skeleton]
    static let contextUnits = Tuning.comparedContext
    /// A quote shorter than this needs surrounding text to agree before it is trusted.
    static let trustedLength = Tuning.trustedLength

    public init(sections: [TextSection]) {
        self.sections = sections
        let text = sections.map(\.text).joined()
        let links = Skeleton.markdownLinkTargets(in: text)
        var variants = [Skeleton(text)]
        if !links.isEmpty { variants.insert(Skeleton(text, skipping: links), at: 0) }
        self.variants = variants
    }

    /// Letters and digits fix the match; this adds back punctuation the quote began or
    /// ended with (a closing full stop, an opening bracket) when the raw text has it too.
    private func widened(_ span: TextSpan, toCover quote: String) -> TextSpan {
        let text = sections.map(\.text).joined() as NSString
        let markers = Set("*_`~".utf16)
        let scalars = Array(quote.unicodeScalars)
        let edgeMarks: ([Unicode.Scalar]) -> [UInt16] = { edge in
            edge.filter { !$0.properties.isWhitespace }.flatMap { Array(String($0).utf16) }
        }
        var span = span
        if let last = scalars.lastIndex(where: Skeleton.keeps) {
            var at = span.end
            var matched = true
            for unit in edgeMarks(Array(scalars[(last + 1)...])) {
                while at < text.length, markers.contains(text.character(at: at)), text.character(at: at) != unit { at += 1 }
                guard at < text.length, text.character(at: at) == unit else {
                    matched = false
                    break
                }
                at += 1
            }
            if matched { span.end = at }
        }
        if let first = scalars.firstIndex(where: Skeleton.keeps) {
            var at = span.start
            var matched = true
            for unit in edgeMarks(Array(scalars[..<first])).reversed() {
                while at > 0, markers.contains(text.character(at: at - 1)), text.character(at: at - 1) != unit { at -= 1 }
                guard at > 0, text.character(at: at - 1) == unit else {
                    matched = false
                    break
                }
                at -= 1
            }
            if matched { span.start = at }
        }
        return span
    }

    public func locate(quote: String, prefix: String = "", suffix: String = "") -> LocateResult {
        let needle = Skeleton(quote).units
        // A short quote is still found when its surroundings agree: the trust rule below decides.
        guard !needle.isEmpty else { return .missing }
        let before = Array(Skeleton(prefix).units.suffix(Self.contextUnits))
        let after = Array(Skeleton(suffix).units.prefix(Self.contextUnits))
        var sawAmbiguous = false
        for skeleton in variants {
            var best: Int?
            var score = -1
            var tie = false
            for at in UTF16Search.occurrences(of: needle, in: skeleton.units) {
                let candidate =
                    UTF16Search.commonSuffix(skeleton.units, endingAt: at, before)
                    + UTF16Search.commonPrefix(skeleton.units, startingAt: at + needle.count, after)
                if candidate > score {
                    best = at
                    score = candidate
                    tie = false
                } else if candidate == score {
                    tie = true
                }
            }
            guard let best else { continue }
            if tie {
                sawAmbiguous = true
                continue
            }
            if needle.count + score < Self.trustedLength { continue }
            let start = Int(skeleton.starts[best])
            let end = Int(skeleton.starts[best + needle.count - 1]) + 1
            return .found(widened(TextSpan(start, end), toCover: quote), score: score)
        }
        return sawAmbiguous ? .ambiguous : .missing
    }
}
