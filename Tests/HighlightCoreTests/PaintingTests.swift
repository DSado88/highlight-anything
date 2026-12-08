import Foundation
import Testing

@testable import HighlightCore

// A 20-column, 4-row terminal on a 2x display: cells are 8 by 17 points, as measured on this Mac.
private let grid = TerminalGrid(columns: 20, rows: 4, pixelWidth: 20 * 16 + 6, pixelHeight: 4 * 34 + 3)
private let frame = CGRect(x: 100, y: 200, width: 20 * 8 + 10, height: 4 * 17 + 10)
private let padding = CGPoint(x: 2, y: 2)

@Test func terminalRangeBecomesOneRectanglePerRow() {
    let screen = "⏺ The quick brown\n  fox jumps over\n\n❯ next"
    let text = screen as NSString
    let start = text.range(of: "quick").location
    let end = NSMaxRange(text.range(of: "fox jumps"))
    let rects = grid.rectangles(for: TextSpan(start, end), in: screen, frame: frame, scale: 2, padding: padding)
    // Row 0 from column 6 ("quick brown"), row 1 from column 2 ("fox jumps"); the wrap indent is not painted.
    #expect(
        rects == [
            CGRect(x: 100 + 2 + 6 * 8, y: 200 + 2, width: 11 * 8, height: 17),
            CGRect(x: 100 + 2 + 2 * 8, y: 200 + 2 + 17, width: 9 * 8, height: 17),
        ])
}

@Test func doubleWidthCharactersShiftTheColumnsAfterThem() {
    let screen = "日本 ok\n\n\n"
    let start = (screen as NSString).range(of: "ok").location
    let rects = grid.rectangles(for: TextSpan(start, start + 2), in: screen, frame: frame, scale: 2, padding: padding)
    #expect(rects == [CGRect(x: 100 + 2 + 5 * 8, y: 202, width: 16, height: 17)])
}

@Test func textThatDoesNotMatchTheGridIsRefused() {
    // Three lines for a four-row grid: the rows cannot be trusted, so nothing is painted.
    #expect(grid.rectangles(for: TextSpan(0, 3), in: "abc\ndef\nghi", frame: frame, scale: 2, padding: padding).isEmpty)
    // A frame too small to hold the grid means the scale or the window is wrong.
    let small = CGRect(x: 0, y: 0, width: 50, height: 50)
    #expect(grid.rectangles(for: TextSpan(0, 3), in: "abc\n\n\n", frame: small, scale: 2, padding: padding).isEmpty)
}

@Test func gridIsReadFromTheKernelForAProcessWithATerminal() {
    // The test runner may or may not have a terminal; either answer must be self-consistent.
    if let grid = TerminalGrid.read(processID: getpid()) {
        #expect(grid.columns > 0 && grid.rows > 0 && grid.pixelWidth >= grid.columns)
    }
    #expect(TerminalGrid.read(processID: 1) == nil)
}

@Test func claudeCodeHighlightIsFoundOnScreenOnlyInItsOwnSession() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-a", cwd: "/tmp/project-a", title: "Highlight anything app concept", messages: sampleMessages)
    let registry = AdapterRegistry.standard(claudeHome: fake.home, messagesDatabase: nil, codexHome: noCodex)
    let screen = renderForTerminal(sampleMessages[3].1, width: 60)
    let quote = "whether it also shows up painted"
    let range = try #require(screen.range(of: quote))
    let highlight = try #require(
        registry.capture(
            CaptureContext(
                quote: quote, prefix: String(screen[..<range.lowerBound].suffix(200)), suffix: String(screen[range.upperBound...].prefix(200)),
                appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: "◑ Highlight anything app concept",
                documentURL: "file:///tmp/project-a/")))
    #expect(highlight.precision == .message)

    // Later, at a different window width, with other text above it.
    let later = "❯ earlier prompt\n\n" + renderForTerminal(sampleMessages[3].1, width: 90) + "\n\n❯ "
    let window = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "✳ Highlight anything app concept", fragments: [later])
    let match = try #require(registry.paintMatches([highlight], in: window).first)
    let painted = (later as NSString).substring(with: NSRange(location: match.range.start, length: match.range.end - match.range.start))
    #expect(painted.split(whereSeparator: \.isWhitespace).joined(separator: " ") == quote)

    // The same text in a window showing another session is left alone.
    let other = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "Check gh connection", fragments: [later])
    #expect(registry.paintMatches([highlight], in: other).isEmpty)
    // Scrolled away: nothing to paint.
    let gone = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "Highlight anything app concept", fragments: ["❯ something else entirely"])
    #expect(registry.paintMatches([highlight], in: gone).isEmpty)
}

@Test func aPointMapsBackToTheTextPositionNearestIt() throws {
    let screen = "⏺ The quick brown\n  fox jumps over\n\n❯ next"
    let text = screen as NSString
    func point(column: CGFloat, row: CGFloat) -> CGPoint { CGPoint(x: 100 + 2 + column * 8, y: 200 + 2 + row * 17 + 8) }
    func offset(_ column: CGFloat, _ row: CGFloat) -> Int? {
        grid.offset(at: point(column: column, row: row), in: screen, frame: frame, scale: 2, padding: padding)
    }
    // Just right of the boundary before "quick" snaps to it; past the middle of the "q" snaps after it.
    #expect(offset(6.2, 0) == text.range(of: "quick").location)
    #expect(offset(6.7, 0) == text.range(of: "quick").location + 1)
    #expect(offset(2, 1) == text.range(of: "fox").location)
    // Beyond the end of a short row is the end of that row; above and below clamp to the first and last rows.
    #expect(offset(19, 1) == NSMaxRange(text.range(of: "over")))
    #expect(offset(0, -3) == 0)
    #expect(offset(0, 9) == text.range(of: "❯").location)

    // Rectangles and offsets agree: the edges of a range's rectangle map back to the range.
    let range = TextSpan(text.range(of: "fox").location, NSMaxRange(text.range(of: "jumps")))
    let rect = try #require(grid.rectangles(for: range, in: screen, frame: frame, scale: 2, padding: padding).first)
    #expect(grid.offset(at: CGPoint(x: rect.minX, y: rect.midY), in: screen, frame: frame, scale: 2, padding: padding) == range.start)
    #expect(grid.offset(at: CGPoint(x: rect.maxX, y: rect.midY), in: screen, frame: frame, scale: 2, padding: padding) == range.end)
    #expect(grid.offset(at: .zero, in: "too\nfew", frame: frame, scale: 2, padding: padding) == nil)
}

@Test func draggingAHandleResizesTheHighlightAndCanShrinkIt() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-a", cwd: "/tmp/project-a", title: "Highlight anything app concept", messages: sampleMessages)
    let registry = AdapterRegistry.standard(claudeHome: fake.home, messagesDatabase: nil, codexHome: noCodex)
    let screen = renderForTerminal(sampleMessages[3].1, width: 400)
    func context(_ quote: String, title: String = "Highlight anything app concept") throws -> CaptureContext {
        let range = try #require(screen.range(of: quote))
        return CaptureContext(
            quote: quote, prefix: String(screen[..<range.lowerBound].suffix(300)), suffix: String(screen[range.upperBound...].prefix(300)),
            appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: title, documentURL: "file:///tmp/project-a/")
    }
    let saved = try #require(registry.capture(try context("shows up painted on the original depends")))

    let shrunk = try #require(registry.resize(saved, to: try context("painted on the original")))
    #expect(shrunk.id == saved.id && shrunk.createdAt == saved.createdAt)
    #expect(shrunk.quote == "painted on the original")

    let grown = try #require(
        registry.resize(saved, to: try context("whether it also shows up painted on the original depends on whether the medium")))
    #expect(grown.id == saved.id)
    guard case .transcript(let view) = registry.resolve(grown) else {
        Issue.record("expected a transcript")
        return
    }
    let span = try #require(view.messages.compactMap(\.highlight).first)
    #expect(span.end - span.start == (grown.quote as NSString).length)

    // Dragged onto text from a different message: refused, so the highlight stays as it was.
    let otherMessage = renderForTerminal(sampleMessages[1].1, width: 400)
    let range = try #require(otherMessage.range(of: "Capture is easy"))
    let elsewhere = CaptureContext(
        quote: "Capture is easy", prefix: String(otherMessage[..<range.lowerBound].suffix(300)),
        suffix: String(otherMessage[range.upperBound...].prefix(300)),
        appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: "Highlight anything app concept", documentURL: "file:///tmp/project-a/"
    )
    #expect(registry.resize(saved, to: elsewhere) == nil)
}

/// From review: a character built from several code points (a family emoji, an accented
/// letter) was counted once per code point, so everything after it was painted too far right.
@Test func multiCodePointCharactersTakeTheirTrueWidth() {
    let family = "👨‍👩‍👧"  // three people joined: one character, two cells
    let accented = "e\u{301}"  // e + combining accent: one character, one cell
    let screen = "\(family) \(accented)x ok\n\n\n"
    let start = (screen as NSString).range(of: "ok").location
    let rects = grid.rectangles(for: TextSpan(start, start + 2), in: screen, frame: frame, scale: 2, padding: padding)
    // family (2) + space (1) + é (1) + x (1) + space (1) = column 6
    #expect(rects == [CGRect(x: 100 + 2 + 6 * 8, y: 202, width: 16, height: 17)])
    // A point in the middle of the family emoji lands on one side of it, never inside.
    let inside = grid.offset(at: CGPoint(x: 100 + 2 + 0.9 * 8, y: 210), in: screen, frame: frame, scale: 2, padding: padding)
    #expect(inside == 0 || inside == family.utf16.count)
    #expect(TerminalGrid.cellWidth(Character("❤️")) == 2)
    #expect(TerminalGrid.cellWidth(Character("⏺")) == 1)
}

@Test func aRowWiderThanTheGridMeansTheTextIsNotThisTerminals() {
    let wide = String(repeating: "x", count: 21) + "\n\n\n"
    #expect(grid.rectangles(for: TextSpan(0, 3), in: wide, frame: frame, scale: 2, padding: padding).isEmpty)
    #expect(grid.offset(at: CGPoint(x: 110, y: 210), in: wide, frame: frame, scale: 2, padding: padding) == nil)
}

@Test func wordRowsKeepsSurrogatePairsTogether() {
    let text = "😀x y" as NSString
    let rects = WindowReader.wordRows(range: TextSpan(0, text.length), text: text) { start, length in
        // Accessibility rejects a range that cuts through a surrogate pair.
        guard !(start == 0 && length == 1) else { return nil }
        return CGRect(x: start * 10, y: 0, width: length * 10, height: 12)
    }
    #expect(rects == [CGRect(x: 0, y: 0, width: 30, height: 12).union(CGRect(x: 40, y: 0, width: 10, height: 12))])
}

@Test func wrappedWordDoesNotPaintABoxAcrossLines() {
    let text = "unbreakable" as NSString
    let rects = WindowReader.wordRows(range: TextSpan(0, text.length), text: text) { _, length in
        length == 1
            ? CGRect(x: 0, y: 0, width: 8, height: 12)
            : CGRect(x: 0, y: 0, width: 64, height: 28)
    }
    #expect(rects.isEmpty)
}

@Test func invalidWordRangeIsRefused() {
    let text = "abc" as NSString
    let rects = WindowReader.wordRows(range: TextSpan(-1, 2), text: text) { _, _ in
        CGRect(x: 0, y: 0, width: 10, height: 12)
    }
    #expect(rects.isEmpty)
}

@Test func scaleUsesVisibleScreenOverlap() {
    let screens: [(CGRect, CGFloat)] = [
        (CGRect(x: 0, y: 0, width: 100, height: 100), 1),
        (CGRect(x: 300, y: 0, width: 100, height: 100), 2),
    ]
    // AX y=0 is the top of the main display. The window's centre is in the gap,
    // but it is still partly visible on the 1x display.
    let window = CGRect(x: 80, y: 10, width: 100, height: 80)
    #expect(PaintComputer.scale(at: window, screens: screens, mainHeight: 100) == 1)
}

@Test func terminalPaddingBelongsOnlyToGhostty() {
    let ghostty = CGPoint(x: 12, y: 8)
    #expect(PaintComputer.padding(for: "com.mitchellh.ghostty", ghosttyPadding: ghostty) == ghostty)
    #expect(PaintComputer.padding(for: "com.apple.Terminal", ghosttyPadding: ghostty) == .zero)
    #expect(PaintComputer.padding(for: "com.googlecode.iterm2", ghosttyPadding: ghostty) == .zero)
}

@Test func terminalPaddingLookupIsLazyForOtherApps() {
    var lookedUpGhostty = false
    let padding = PaintComputer.padding(
        for: "com.apple.Terminal",
        ghosttyPadding: {
            lookedUpGhostty = true
            return CGPoint(x: 12, y: 8)
        }())
    #expect(padding == .zero)
    #expect(!lookedUpGhostty)
}

@Test func lineRectanglesRefuseIncompleteRanges() {
    let full = WindowReader.lineRectangles(
        for: TextSpan(0, 201),
        lineRange: { index in
            NSRange(location: index, length: 1)
        },
        bounds: { index, _ in
            CGRect(x: 0, y: index * 12, width: 8, height: 12)
        })
    #expect(full == nil)
    let withinLimit = WindowReader.lineRectangles(
        for: TextSpan(0, 200),
        lineRange: { index in
            NSRange(location: index, length: 1)
        },
        bounds: { index, _ in
            CGRect(x: 0, y: index * 12, width: 8, height: 12)
        })
    #expect(withinLimit?.count == 200)
}

@Test func resizedTerminalContextKeepsAppName() throws {
    let placement = PaintComputer.TerminalPlacement(
        grid: grid, frame: frame, scale: 2, padding: padding, text: "selected text",
        windowTitle: "Project", documentURL: nil, appBundleID: "com.mitchellh.ghostty", appName: "Ghostty")
    let context = try #require(placement.context(for: TextSpan(0, 8)))
    #expect(context.appName == "Ghostty")
}

@Test func logicalLineThatWrapsIsNotPaintedAsOneBox() {
    let rects = WindowReader.lineRectangles(
        for: TextSpan(0, 10),
        lineRange: { _ in
            NSRange(location: 0, length: 10)
        },
        bounds: { _, length in
            length == 1
                ? CGRect(x: 0, y: 0, width: 8, height: 12)
                : CGRect(x: 0, y: 0, width: 64, height: 28)
        })
    #expect(rects == nil)
}

@Test func wordRectangleFallbackHasAnAttemptBudget() {
    let text = String(repeating: "x ", count: 201) as NSString
    var calls = 0
    let rects = WindowReader.wordRows(range: TextSpan(0, text.length), text: text) { start, length in
        calls += 1
        return CGRect(x: start * 8, y: 0, width: length * 8, height: 12)
    }
    #expect(rects.isEmpty)
    #expect(calls <= 400)
}

@Test func lineRangeMustContainRequestedIndex() {
    let rects = WindowReader.lineRectangles(
        for: TextSpan(0, 4),
        lineRange: { _ in
            NSRange(location: 1, length: 4)
        },
        bounds: { _, _ in
            CGRect(x: 0, y: 0, width: 32, height: 12)
        })
    #expect(rects == nil)
}

@Test func singleCharacterWordsReuseTheirBounds() {
    let text = "a b c" as NSString
    var calls = 0
    let rects = WindowReader.wordRows(range: TextSpan(0, text.length), text: text) { start, length in
        calls += 1
        return CGRect(x: start * 8, y: 0, width: length * 8, height: 12)
    }
    #expect(!rects.isEmpty)
    #expect(calls == 3)
}

@Test func singleUnitLinesReuseTheirBounds() {
    var calls = 0
    let rects = WindowReader.lineRectangles(
        for: TextSpan(0, 3),
        lineRange: { index in
            NSRange(location: index, length: 1)
        },
        bounds: { index, length in
            calls += 1
            return CGRect(x: 0, y: index * 12, width: length * 8, height: 12)
        })
    #expect(rects?.count == 3)
    #expect(calls == 3)
}

@Test func rangeInsensitiveBoundsAreRefused() {
    let wholeElement = CGRect(x: 0, y: 0, width: 200, height: 14)
    let words = WindowReader.wordRows(range: TextSpan(0, 5), text: "hello" as NSString) { _, _ in
        wholeElement
    }
    #expect(words.isEmpty)
    let lines = WindowReader.lineRectangles(
        for: TextSpan(0, 5),
        lineRange: { _ in
            NSRange(location: 0, length: 5)
        }, bounds: { _, _ in wholeElement })
    #expect(lines == nil)
}

@Test func nonfiniteTextBoundsAreRefused() {
    let bad = CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 12)
    #expect(WindowReader.wordRows(range: TextSpan(0, 1), text: "x" as NSString) { _, _ in bad }.isEmpty)
    let lines = WindowReader.lineRectangles(
        for: TextSpan(0, 1),
        lineRange: { _ in
            NSRange(location: 0, length: 1)
        }, bounds: { _, _ in bad })
    #expect(lines == nil)
}

@Test func lineBoundsUseWholeFirstCharacter() {
    let text = "😀ab" as NSString
    let rects = WindowReader.lineRectangles(
        for: TextSpan(0, text.length), text: text,
        lineRange: { _ in
            NSRange(location: 0, length: text.length)
        },
        bounds: { start, length in
            if start == 0 && length == 1 { return nil }  // AX refuses half of the surrogate pair.
            return CGRect(x: 0, y: 0, width: length * 8, height: 12)
        })
    #expect(rects == [CGRect(x: 0, y: 0, width: text.length * 8, height: 12)])
}

@Test func wholeRangeFallbackUsesWholeFirstCharacter() {
    let text = ("😀" + String(repeating: "a", count: 1300)) as NSString
    let rect = WindowReader.singleLineRectangle(for: TextSpan(0, text.length), text: text) { start, length in
        if start == 0 && length == 1 { return nil }  // AX refuses half of the surrogate pair.
        return CGRect(x: 0, y: 0, width: length * 8, height: 12)
    }
    #expect(rect == CGRect(x: 0, y: 0, width: text.length * 8, height: 12))
}

@Test func wordRowsRefuseSameRowAcrossHardNewline() {
    let text = "one\ntwo" as NSString
    let rects = WindowReader.wordRows(range: TextSpan(0, text.length), text: text) { start, length in
        CGRect(x: start * 8, y: 0, width: length * 8, height: 12)
    }
    #expect(rects.isEmpty)
}

@Test func hardNewlineCannotBeOneLineRectangle() {
    let text = "one\ntwo" as NSString
    let bounds: (Int, Int) -> CGRect? = { start, length in
        CGRect(x: start * 8, y: 0, width: length * 8, height: 12)
    }
    let line = WindowReader.lineRectangles(
        for: TextSpan(0, text.length), text: text,
        lineRange: { _ in
            NSRange(location: 0, length: text.length)
        }, bounds: bounds)
    #expect(line == nil)
    #expect(WindowReader.singleLineRectangle(for: TextSpan(0, text.length), text: text, bounds: bounds) == nil)
}

@Test func trailingCRLFDoesNotInvalidateLineBounds() {
    let text = "one\r\n" as NSString
    let rect = CGRect(x: 0, y: 0, width: 24, height: 12)
    let bounds: (Int, Int) -> CGRect? = { _, length in
        length == 1 ? CGRect(x: 0, y: 0, width: 8, height: 12) : rect
    }
    let line = WindowReader.lineRectangles(
        for: TextSpan(0, text.length), text: text,
        lineRange: { _ in
            NSRange(location: 0, length: text.length)
        }, bounds: bounds)
    #expect(line == [rect])
    #expect(WindowReader.singleLineRectangle(for: TextSpan(0, text.length), text: text, bounds: bounds) == rect)
}

@Test func overflowingFarEdgeIsNotUsableTextBounds() {
    let huge = CGFloat.greatestFiniteMagnitude
    let rect = CGRect(x: huge, y: 0, width: huge, height: 12)
    let isUsable = WindowReader.usable(rect)
    #expect(isUsable == false)
}

@Test func multilineWholeRangeSkipsBoundsCall() {
    let text = "one\ntwo" as NSString
    var calls = 0
    let rect = WindowReader.singleLineRectangle(for: TextSpan(0, text.length), text: text) { _, _ in
        calls += 1
        return CGRect(x: 0, y: 0, width: 56, height: 12)
    }
    #expect(rect == nil)
    #expect(calls == 0)
}

/// Streamed terminal output pushes a painted passage up the screen unchanged. Finding it
/// again must be a plain search, and must refuse when the same characters are on screen twice.
@Test func aPassagePushedUpTheScreenIsFoundByItsExactCharacters() {
    let before = "❯ question\n\n⏺ The answer is forty-two,\n  give or take.\n\n❯ "
    let range = TextSpan((before as NSString).range(of: "forty-two").location, NSMaxRange((before as NSString).range(of: "give or take")))
    let after = "⏺ The answer is forty-two,\n  give or take.\n\n⏺ More output has arrived\n  since then.\n❯ "
    let moved = PaintComputer.shifted(range, from: before, to: after)
    #expect(moved.map { (after as NSString).substring(with: NSRange(location: $0.start, length: $0.end - $0.start)) } == "forty-two,\n  give or take")
    #expect(PaintComputer.shifted(range, from: before, to: before) == range)
    // Re-wrapped at a new width: not found this way, so the full matcher takes over.
    #expect(PaintComputer.shifted(range, from: before, to: "⏺ The answer is forty-two, give or take.") == nil)
    // On screen twice: no guess.
    #expect(PaintComputer.shifted(range, from: before, to: after + "\n" + after) == nil)
    #expect(PaintComputer.shifted(TextSpan(5, 999), from: before, to: after) == nil)
}

/// QA (BUGHUNT finding): a Claude Code highlight was only painted while the window title still
/// showed the session's title from when it was saved, so renaming the session hid it for good.
@Test func renamingASessionKeepsItsHighlightsPainted() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    let file = try fake.addSession(id: "sess-r", cwd: "/tmp/project-r", title: "Old session name", messages: sampleMessages)
    let registry = AdapterRegistry.standard(claudeHome: fake.home, messagesDatabase: nil, codexHome: noCodex)
    let screen = renderForTerminal(sampleMessages[3].1, width: 400)
    let quote = "The highlight lives in your database, and whether"
    let range = try #require(screen.range(of: quote))
    let highlight = try #require(
        registry.capture(
            CaptureContext(
                quote: quote, prefix: String(screen[..<range.lowerBound].suffix(200)), suffix: String(screen[range.upperBound...].prefix(200)),
                appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: "✳ Old session name", documentURL: "file:///tmp/project-r/")))
    #expect(highlight.precision == .message)

    // The user renames the session; Claude Code records it in the session file and the window title follows.
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("\n{\"type\":\"custom-title\",\"customTitle\":\"Renamed session\",\"sessionId\":\"sess-r\"}".utf8))
    try handle.close()
    let renamed = WindowSnapshot(
        appBundleID: "com.mitchellh.ghostty", title: "✳ Renamed session", documentURL: "file:///tmp/project-r/", fragments: [screen])
    #expect(registry.paintMatches([highlight], in: renamed).count == 1)
    // A window showing some other session still gets nothing.
    let other = WindowSnapshot(
        appBundleID: "com.mitchellh.ghostty", title: "✳ Something else", documentURL: "file:///tmp/project-r/", fragments: [screen])
    #expect(registry.paintMatches([highlight], in: other).isEmpty)
}

/// QA: a terminal window's grid, when its process is unknown, is the open terminal whose size fits it.
@Test func aTerminalWindowsGridIsTheOneThatFitsIt() {
    let small = TerminalGrid(columns: 132, rows: 78, pixelWidth: 2126, pixelHeight: 2676)  // 16x34 px cells
    let wide = TerminalGrid(columns: 208, rows: 64, pixelWidth: 3328, pixelHeight: 2176)
    let otherFont = TerminalGrid(columns: 145, rows: 72, pixelWidth: 3480, pixelHeight: 3456)  // 24x48 px cells
    let padding = CGPoint(x: 2, y: 2)
    let frame = CGRect(x: 0, y: 0, width: 1067, height: 1342)
    #expect(TerminalGrid.fitting(lines: 78, frame: frame, scale: 2, padding: padding, among: [wide, small, otherFont]) == small)
    // The right number of rows but the wrong size for this window: not it.
    #expect(TerminalGrid.fitting(lines: 64, frame: frame, scale: 2, padding: padding, among: [wide]) == nil)
    // Two different shapes that would both fit: cannot tell, so no answer.
    let twin = TerminalGrid(columns: 133, rows: 78, pixelWidth: 133 * 16, pixelHeight: 2676)  // one more column, still fits
    #expect(TerminalGrid.fitting(lines: 78, frame: frame, scale: 2, padding: padding, among: [small, twin]) == nil)
    // Two windows of the same shape are one answer.
    #expect(TerminalGrid.fitting(lines: 78, frame: frame, scale: 2, padding: padding, among: [small, small]) == small)
    #expect(TerminalGrid.fitting(lines: 0, frame: frame, scale: 2, padding: padding, among: [small]) == nil)
}

/// QA: pointing at text in a terminal whose process is unknown (command output, a plain shell)
/// had no way to measure the window, so it could never be painted.
@Test func aPointerInAWindowWithNoKnownProcessIsPlacedByTheFittingGrid() throws {
    let pointer = try #require(
        ScreenTextAdapter.pointer(
            quote: "error: build failed with three warnings", bundleID: "com.mitchellh.ghostty", appName: "Ghostty",
            windowTitle: "zsh", processID: nil))
    let lines = ["$ make", "error: build failed with three warnings", "$ "]
    let screen = lines.joined(separator: "\n")
    let grid = TerminalGrid(columns: 40, rows: 3, pixelWidth: 40 * 16, pixelHeight: 3 * 34)
    let frame = CGRect(x: 10, y: 20, width: 40 * 8 + 4, height: 3 * 17 + 4)
    let placed = try #require(
        PaintComputer.terminalGrid(for: screen, frame: frame, scale: 2, padding: CGPoint(x: 2, y: 2), processGrid: nil, among: [grid]))
    let registry = AdapterRegistry.standard(
        claudeHome: FileManager.default.temporaryDirectory.appendingPathComponent("hl-no-claude"), messagesDatabase: nil, codexHome: noCodex)
    let match = try #require(
        registry.paintMatches([pointer], in: WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "zsh", fragments: [screen])).first)
    let rects = placed.rectangles(for: match.range, in: screen, frame: frame, scale: 2, padding: CGPoint(x: 2, y: 2))
    #expect(rects == [CGRect(x: 10 + 2, y: 20 + 2 + 17, width: 39 * 8, height: 17)])
    // A process grid that does not fit the window (another window's) is not used.
    let wrong = TerminalGrid(columns: 80, rows: 24, pixelWidth: 80 * 16, pixelHeight: 24 * 34)
    #expect(PaintComputer.terminalGrid(for: screen, frame: frame, scale: 2, padding: CGPoint(x: 2, y: 2), processGrid: wrong, among: [grid]) == grid)
}

/// QA (cost): every terminal window was read several times a second even when none of the saved
/// highlights could be in it. Agent-chat highlights name their window by session title or folder,
/// and pointers by window title, so most windows can be ruled out before their text is read.
@Test func windowsThatCannotHoldAHighlightAreRuledOutByTitleAlone() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-w", cwd: "/tmp/project-w", title: "Highlight anything app concept", messages: sampleMessages)
    let registry = AdapterRegistry.standard(claudeHome: fake.home, messagesDatabase: nil, codexHome: noCodex)
    let screen = renderForTerminal(sampleMessages[3].1, width: 400)
    let quote = "The highlight lives in your database, and whether"
    let range = try #require(screen.range(of: quote))
    let chat = try #require(
        registry.capture(
            CaptureContext(
                quote: quote, prefix: String(screen[..<range.lowerBound].suffix(200)), suffix: String(screen[range.upperBound...].prefix(200)),
                appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: "✳ Highlight anything app concept",
                documentURL: "file:///tmp/project-w/")))
    let pointer = try #require(
        ScreenTextAdapter.pointer(
            quote: "error: build failed with three warnings", bundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: "zsh",
            processID: nil))
    #expect(registry.couldAppear([chat], inWindowTitled: "◐ Highlight anything app concept", documentURL: nil))
    #expect(!registry.couldAppear([chat], inWindowTitled: "✳ LMAD projections chat", documentURL: "file:///tmp/elsewhere/"))
    // Same folder, other title: it may be the session's window with a hand-set title, so it is read
    // and then matched by terminal device (see aWindowWithAHandSetTitleIsMatchedToItsSessionByTerminalDevice).
    #expect(registry.couldAppear([chat], inWindowTitled: "✳ LMAD projections chat", documentURL: "file:///tmp/project-w/"))
    #expect(registry.couldAppear([pointer], inWindowTitled: "zsh", documentURL: nil))
    #expect(!registry.couldAppear([chat, pointer], inWindowTitled: "Check gh connection | bala-hub", documentURL: "file:///tmp/other/"))
    // Highlights from adapters that cannot tell from a title (anything that reads the text itself) never rule a window out.
    let document = Highlight(
        createdAt: Date(), quote: "q", prefix: "", suffix: "", appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: "",
        url: nil, adapterID: "document", adapterVersion: 1, precision: .document, locator: "{}")
    #expect(registry.couldAppear([document], inWindowTitled: "anything", documentURL: nil))
}

/// QA: a window that moved without changing carries its paint with it: every rectangle, the
/// window frame and the terminal frame used to map points back to text all shift together.
@Test func aMovedWindowCarriesItsPaintWithIt() {
    let grid = TerminalGrid(columns: 20, rows: 4, pixelWidth: 20 * 16, pixelHeight: 4 * 34)
    let placement = PaintComputer.TerminalPlacement(
        grid: grid, frame: CGRect(x: 100, y: 200, width: 164, height: 72), scale: 2, padding: CGPoint(x: 2, y: 2),
        text: "abc def\n\n\n", windowTitle: "w", documentURL: nil, appBundleID: "com.mitchellh.ghostty", appName: "Ghostty")
    let mark = PaintComputer.Mark(
        highlightID: "h", rects: [CGRect(x: 102, y: 202, width: 24, height: 17)], range: TextSpan(0, 3), terminal: placement)
    let painting = PaintComputer.Painting(
        frame: CGRect(x: 90, y: 180, width: 200, height: 100), rects: mark.rects, matches: [], windowTitle: "w",
        fragmentLengths: [], windowID: 1, isFocused: false, processID: 1, marks: [mark], notes: [])
    let moved = PaintComputer.moved(painting, by: 50, -30)
    #expect(moved.frame == CGRect(x: 140, y: 150, width: 200, height: 100))
    #expect(moved.rects == [CGRect(x: 152, y: 172, width: 24, height: 17)])
    #expect(moved.marks[0].rects == moved.rects)
    let shifted = try? #require(moved.marks[0].terminal)
    #expect(shifted?.rectangles(for: TextSpan(0, 3)) == moved.rects)
    #expect(shifted?.offset(at: CGPoint(x: 152, y: 180)) == 0)
}

/// QA (found by check-terminals on this Mac): a window whose title was set by hand ("documents for
/// firsttrust") never showed its session's title, so its highlights were never painted. The window's
/// terminal device, found from its size, ties it to the session running on that device.
@Test func aWindowWithAHandSetTitleIsMatchedToItsSessionByTerminalDevice() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-d", cwd: "/tmp/project-d", title: "Julie's handling of bank requests", messages: sampleMessages)
    struct OnDevice: AgentSessionSource {
        var base: ClaudeSessionIndex
        var device: String
        func candidates(workingDirectory: String?) -> [ClaudeSessionCandidate] { base.candidates(workingDirectory: workingDirectory) }
        func read(_ path: URL) throws -> ClaudeTranscript { try base.read(path) }
        func find(sessionID: String, workingDirectory: String?) -> URL? { base.find(sessionID: sessionID, workingDirectory: workingDirectory) }
        func livePID(sessionID: String) -> Int32? { base.livePID(sessionID: sessionID) }
        func resumeCommand(sessionID: String) -> String { base.resumeCommand(sessionID: sessionID) }
        var titleIdentifiesWindow: Bool { true }
        func currentTitle(sessionPath: String) -> String? { base.currentTitle(sessionPath: sessionPath) }
        func terminalDevice(sessionID: String) -> String? { sessionID == "sess-d" ? device : nil }
    }
    let adapter = AgentSessionAdapter(id: "claude-code", source: OnDevice(base: ClaudeSessionIndex(home: fake.home), device: "ttys005"))
    let registry = AdapterRegistry(adapters: [TerminalAdapter(children: [adapter]), GenericAdapter()])
    let screen = renderForTerminal(sampleMessages[3].1, width: 400)
    let quote = "The highlight lives in your database, and whether"
    let range = try #require(screen.range(of: quote))
    let highlight = try #require(
        registry.capture(
            CaptureContext(
                quote: quote, prefix: String(screen[..<range.lowerBound].suffix(200)), suffix: String(screen[range.upperBound...].prefix(200)),
                appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: "documents for firsttrust",
                documentURL: "file:///tmp/project-d/")))
    #expect(highlight.precision == .message)
    var window = WindowSnapshot(
        appBundleID: "com.mitchellh.ghostty", title: "documents for firsttrust", documentURL: "file:///tmp/project-d/", fragments: [screen])
    window.terminalDevice = "ttys005"
    #expect(registry.paintMatches([highlight], in: window).count == 1)
    window.terminalDevice = "ttys009"  // another terminal showing the same words
    #expect(registry.paintMatches([highlight], in: window).isEmpty)
    window.terminalDevice = nil  // device unknown: the title is all there is
    #expect(registry.paintMatches([highlight], in: window).isEmpty)
    // The folder lets such a window through the cheap title check, so it is read at all.
    #expect(registry.couldAppear([highlight], inWindowTitled: "documents for firsttrust", documentURL: "file:///tmp/project-d/"))
}

@Test func aWindowsDeviceIsKnownOnlyWhenExactlyOneTerminalFitsIt() {
    var a = TerminalGrid(columns: 132, rows: 78, pixelWidth: 2126, pixelHeight: 2676)
    a.device = "ttys001"
    var b = a
    b.device = "ttys002"  // a second window of exactly the same size
    var c = TerminalGrid(columns: 208, rows: 64, pixelWidth: 3328, pixelHeight: 2176)
    c.device = "ttys003"
    let frame = CGRect(x: 0, y: 0, width: 1067, height: 1342)
    let padding = CGPoint(x: 2, y: 2)
    #expect(TerminalGrid.device(lines: 78, frame: frame, scale: 2, padding: padding, among: [a, c]) == "ttys001")
    #expect(TerminalGrid.device(lines: 78, frame: frame, scale: 2, padding: padding, among: [a, b, c]) == nil)
}
