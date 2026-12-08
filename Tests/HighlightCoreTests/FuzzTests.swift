import Foundation
import Testing

@testable import HighlightCore

// QA fuzzing: random text built from awkward pieces (emoji with joiners, combining accents,
// wide characters, tabs, blank lines, markdown markers) run through every text-position routine.
// Each must return positions inside the text, on character boundaries, and never crash.

private let pieces = [
    "a", "word", " ", "  ", "\n", "\n\n", "\t", "é", "e\u{301}", "👨‍👩‍👧", "❤️", "🖥", "日本", "한", "**", "`", "[x](http://a.b/c)",
    "-", "—", "…", "\u{00A0}", "0", "42", ".", ",", "⏺ ", "❯ ", "\r\n", "\u{200D}", "\u{FE0F}",
]

private func randomText(_ generator: inout SeededGenerator, length: Int) -> String {
    (0..<length).map { _ in pieces[Int.random(in: 0..<pieces.count, using: &generator)] }.joined()
}

/// A random slice of `text` on character boundaries, as UTF-16 offsets.
private func randomSlice(_ text: String, _ generator: inout SeededGenerator) -> (String, TextSpan)? {
    let characters = Array(text)
    guard characters.count >= 2 else { return nil }
    let start = Int.random(in: 0..<(characters.count - 1), using: &generator)
    let end = Int.random(in: (start + 1)...characters.count, using: &generator)
    let before = String(characters[..<start]).utf16.count
    let slice = String(characters[start..<end])
    return (slice, TextSpan(before, before + slice.utf16.count))
}

private func onBoundary(_ text: String, _ offset: Int) -> Bool {
    let utf16 = text.utf16
    guard offset >= 0, offset <= utf16.count else { return false }
    let index = utf16.index(utf16.startIndex, offsetBy: offset)
    return index.samePosition(in: text.unicodeScalars) != nil
}

@Test func matchingNeverCrashesOrReturnsPositionsOutsideTheText() {
    var generator = SeededGenerator(state: 77)
    for _ in 0..<600 {
        let text = randomText(&generator, length: Int.random(in: 1...60, using: &generator))
        let length = text.utf16.count
        guard let (quote, _) = randomSlice(text, &generator) else { continue }
        let locator = RenderedTextLocator(sections: [TextSection(id: "s", text: text)])
        if case .found(let span, _) = locator.locate(quote: quote, prefix: "", suffix: "") {
            #expect(span.start >= 0 && span.end <= length && span.start < span.end, "\(text.debugDescription) / \(quote.debugDescription)")
            #expect(onBoundary(text, span.start) && onBoundary(text, span.end), "split character: \(text.debugDescription)")
            // What was found must be the quote: the same letters and digits, nothing more or less.
            let found = (text as NSString).substring(with: NSRange(location: span.start, length: span.end - span.start))
            let skip = Skeleton.markdownLinkTargets(in: found)
            #expect(
                Skeleton(found, skipping: skip).units == Skeleton(quote, skipping: Skeleton.markdownLinkTargets(in: quote)).units
                    || Skeleton(found).units == Skeleton(quote).units,
                "found \(found.debugDescription) for \(quote.debugDescription)")
        }
        if let found = Surroundings.find(quote: quote, in: text, reportedRange: nil) {
            #expect(found.prefix.utf16.count <= length && found.suffix.utf16.count <= length)
        }
        _ = Surroundings.find(quote: quote, in: text, reportedRange: NSRange(location: Int.random(in: -3...length + 3, using: &generator), length: 5))
    }
}

@Test func anchoringNeverCrashesOrSplitsCharacters() {
    var generator = SeededGenerator(state: 78)
    for _ in 0..<600 {
        let sections = (0..<Int.random(in: 1...3, using: &generator)).map {
            TextSection(id: "s\($0)", text: randomText(&generator, length: Int.random(in: 0...25, using: &generator)))
        }
        let joined = sections.map(\.text).joined()
        guard let (_, span) = randomSlice(joined, &generator),
            let anchor = Anchors.anchorFromOffsets(sections, start: span.start, end: span.end, id: "f")
        else { continue }
        #expect(Anchors.committedRange(sections, anchor) == span)
        // Edit the text a little and re-find: any answer must lie inside the new text.
        var edited = sections
        edited[0].text = randomText(&generator, length: 2) + edited[0].text
        if let moved = Anchors.reattachReparsed(before: sections, after: edited, anchor) {
            let total = edited.map(\.text).joined().utf16.count
            #expect(moved.start >= 0 && moved.end <= total && moved.start < moved.end)
        }
    }
}

@Test func terminalGeometryNeverCrashesOnAwkwardScreens() {
    var generator = SeededGenerator(state: 79)
    let grid = TerminalGrid(columns: 30, rows: 6, pixelWidth: 30 * 16, pixelHeight: 6 * 34)
    let frame = CGRect(x: 0, y: 0, width: 30 * 8 + 4, height: 6 * 17 + 4)
    for _ in 0..<600 {
        // Six rows of random content, some too wide for the grid.
        let screen = (0..<6).map { _ in
            randomText(&generator, length: Int.random(in: 0...14, using: &generator)).replacingOccurrences(of: "\n", with: " ").replacingOccurrences(
                of: "\r", with: " ")
        }
        .joined(separator: "\n")
        let length = screen.utf16.count
        let start = Int.random(in: -2...length + 2, using: &generator)
        let end = Int.random(in: -2...length + 4, using: &generator)
        for rect in grid.rectangles(for: TextSpan(start, end), in: screen, frame: frame, scale: 2, padding: CGPoint(x: 2, y: 2)) {
            #expect(frame.insetBy(dx: -1, dy: -1).contains(rect), "\(rect) outside \(frame)")
        }
        let point = CGPoint(x: Double.random(in: -20...300, using: &generator), y: Double.random(in: -20...130, using: &generator))
        if let offset = grid.offset(at: point, in: screen, frame: frame, scale: 2, padding: CGPoint(x: 2, y: 2)) {
            #expect(onBoundary(screen, offset), "offset \(offset) splits a character in \(screen.debugDescription)")
        }
    }
}

@Test func pushedUpPassagesAreFoundWithoutSplittingCharacters() {
    var generator = SeededGenerator(state: 80)
    for _ in 0..<600 {
        let old = randomText(&generator, length: Int.random(in: 2...30, using: &generator))
        guard let (_, span) = randomSlice(old, &generator) else { continue }
        let new = randomText(&generator, length: 3) + old + randomText(&generator, length: 3)
        if let moved = PaintComputer.shifted(span, from: old, to: new) {
            #expect(moved.end <= new.utf16.count && moved.start < moved.end)
        }
        _ = PaintComputer.shifted(
            TextSpan(Int.random(in: -3...40, using: &generator), Int.random(in: -3...40, using: &generator)), from: old, to: new)
    }
}

/// QA property: two overlapping selections on a web page join into exactly the text they cover
/// together, and a selection inside a saved highlight removes it. Checked over random documents.
@Test(arguments: ["com.apple.Safari", "com.microsoft.Outlook"])
func overlappingSelectionsJoinIntoExactlyTheTextTheyCover(app: String) throws {
    var generator = SeededGenerator(state: 81)
    let registry = AdapterRegistry.standard(
        claudeHome: FileManager.default.temporaryDirectory.appendingPathComponent("hl-no-claude"), messagesDatabase: nil, codexHome: noCodex)
    let vocabulary = [
        "ships", "harbour", "winter", "lighthouse", "keeper", "logged", "forty", "every", "one", "reached", "safely", "storm",
        "north", "the", "of", "and", "a", "cold", "night", "lamp",
    ]
    var checked = 0
    for _ in 0..<400 {
        let words = (0..<40).map { _ in vocabulary[Int.random(in: 0..<vocabulary.count, using: &generator)] }
        let text = words.joined(separator: " ")
        func slice(_ from: Int, _ to: Int) -> String { words[from..<to].joined(separator: " ") }
        let a = Int.random(in: 0..<30, using: &generator)
        let aEnd = a + Int.random(in: 3...8, using: &generator)
        let b = Int.random(in: (a + 1)..<aEnd, using: &generator)  // overlaps the first
        let bEnd = min(40, max(aEnd + 1, b + Int.random(in: 3...8, using: &generator)))
        let first = slice(a, aEnd), second = slice(b, bEnd), union = slice(a, bEnd)
        // Only cases where each piece is unique in the page are meaningful for text-based joining.
        guard text.components(separatedBy: first).count == 2, text.components(separatedBy: second).count == 2,
            first.count >= 12, second.count >= 12
        else { continue }
        // As a real capture in a browser: with the page text around the selection.
        func capture(_ quote: String) throws -> Highlight {
            let range = try #require(text.range(of: quote))
            var context = CaptureContext(
                quote: quote, appBundleID: app, appName: "App", webURL: app == "com.apple.Safari" ? "https://example.com/p" : nil)
            context.prefix = String(text[..<range.lowerBound].suffix(300))
            context.suffix = String(text[range.upperBound...].prefix(300))
            context.fragments = [text]
            let captured = try #require(registry.capture(context))
            #expect(captured.adapterID == (app == "com.apple.Safari" ? "browser" : "document"))
            return captured
        }
        let saved = try capture(first)
        let outcome = registry.reconcile(try capture(second), existing: [saved])
        guard case .extended(let merged, _) = outcome else {
            Issue.record("expected a join for \(first.debugDescription) + \(second.debugDescription), got \(outcome)")
            continue
        }
        #expect(merged.quote == union, "\(first.debugDescription) + \(second.debugDescription) gave \(merged.quote.debugDescription)")
        checked += 1
        let inner = slice(a + 1, aEnd - 1)
        if inner.count >= 3, text.components(separatedBy: inner).count == 2, !first.hasPrefix(inner) {
            #expect(registry.reconcile(try capture(inner), existing: [saved]) == .removed(saved))
        }
    }
    #expect(checked > 20)
}

/// QA property: a painted range's rectangle edges, clicked on, give back the range's ends
/// (what dragging a grip relies on), for random screens with wide and combined characters.
@Test func rectangleEdgesMapBackToTheRangeTheyPaint() {
    var generator = SeededGenerator(state: 82)
    let grid = TerminalGrid(columns: 40, rows: 4, pixelWidth: 40 * 16, pixelHeight: 4 * 34)
    let frame = CGRect(x: 0, y: 0, width: 40 * 8 + 4, height: 4 * 17 + 4)
    let padding = CGPoint(x: 2, y: 2)
    let wordPieces = ["ab", "word", "é", "e\u{301}", "日本", "👨‍👩‍👧", "❤️", "x", "42"]
    var checked = 0
    for _ in 0..<500 {
        // One row of words separated by single spaces, short enough to fit, plus three blank rows.
        var row = ""
        while true {
            let word = (0..<Int.random(in: 1...2, using: &generator)).map { _ in wordPieces[Int.random(in: 0..<wordPieces.count, using: &generator)] }
                .joined()
            let next = row.isEmpty ? word : row + " " + word
            if TerminalGrid.cells(of: next).reduce(0, { $0 + $1.width }) > 36 { break }
            row = next
        }
        let words = row.components(separatedBy: " ")
        guard words.count >= 2 else { continue }
        let screen = row + "\n\n\n"
        let first = Int.random(in: 0..<words.count, using: &generator)
        let last = Int.random(in: first..<words.count, using: &generator)
        let start = words[..<first].reduce(0) { $0 + $1.utf16.count + 1 }
        let end = start + words[first...last].joined(separator: " ").utf16.count
        let rects = grid.rectangles(for: TextSpan(start, end), in: screen, frame: frame, scale: 2, padding: padding)
        guard let rect = rects.first, rects.count == 1 else {
            Issue.record("expected one rectangle for \(row.debugDescription) \(start)..<\(end), got \(rects)")
            continue
        }
        #expect(
            grid.offset(at: CGPoint(x: rect.minX, y: rect.midY), in: screen, frame: frame, scale: 2, padding: padding) == start,
            "\(row.debugDescription)")
        #expect(
            grid.offset(at: CGPoint(x: rect.maxX, y: rect.midY), in: screen, frame: frame, scale: 2, padding: padding) == end,
            "\(row.debugDescription)")
        checked += 1
    }
    #expect(checked > 300)
}
