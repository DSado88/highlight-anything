import Foundation
import Testing

@testable import HighlightCore

private func sections(_ messages: [(String, String)]) -> [TextSection] {
    messages.enumerated().map { TextSection(id: "m\($0.offset)", text: $0.element.1) }
}

@Test func findsBoldTextThroughRenderedMarkdown() throws {
    let locator = RenderedTextLocator(sections: sections(sampleMessages))
    // On screen the bold markers are gone and the line is wrapped and indented.
    let result = locator.locate(quote: "Capture is easy. On Cmd+Shift+H, read the\n  selected text from the focused element")
    guard case .found(let span, _) = result else {
        Issue.record("expected a match, got \(result)")
        return
    }
    let anchor = try #require(Anchors.anchorFromOffsets(locator.sections, start: span.start, end: span.end, id: "t"))
    #expect(anchor.sectionID == "m1")
    #expect(anchor.exact.hasPrefix("Capture is easy.** On Cmd+Shift+H"))
}

@Test func findsTextAcrossHiddenLinkTarget() throws {
    let locator = RenderedTextLocator(sections: sections(sampleMessages))
    let result = locator.locate(quote: "Tidbits: closest on capture. Open source, select text")
    guard case .found(let span, _) = result else {
        Issue.record("expected a match, got \(result)")
        return
    }
    let anchor = try #require(Anchors.anchorFromOffsets(locator.sections, start: span.start, end: span.end, id: "t"))
    #expect(anchor.exact.contains("producthunt.com"))
}

@Test func refusesToGuessBetweenRepeatedText() {
    let repeated = [
        TextSection(id: "a", text: "Run the tests again and confirm that every case passes cleanly."),
        TextSection(id: "b", text: "Run the tests again and confirm that every case passes cleanly."),
    ]
    let locator = RenderedTextLocator(sections: repeated)
    #expect(locator.locate(quote: "confirm that every case passes cleanly") == .ambiguous)
}

@Test func contextSeparatesRepeatedText() throws {
    let repeated = [
        TextSection(id: "a", text: "First attempt. Run the tests again and confirm that every case passes."),
        TextSection(id: "b", text: "Second attempt. Run the tests again and confirm that every case passes."),
    ]
    let locator = RenderedTextLocator(sections: repeated)
    let result = locator.locate(quote: "Run the tests again and confirm", prefix: "⏺ Second attempt. ", suffix: " that every")
    guard case .found(let span, _) = result else {
        Issue.record("expected a match, got \(result)")
        return
    }
    let anchor = try #require(Anchors.anchorFromOffsets(repeated, start: span.start, end: span.end, id: "t"))
    #expect(anchor.sectionID == "b")
}

@Test func shortQuoteNeedsAgreeingContext() {
    let locator = RenderedTextLocator(sections: sections(sampleMessages))
    // "Mail" appears once, but four letters with no context is not evidence of anything.
    #expect(locator.locate(quote: "Mail") == .missing)
    #expect(locator.locate(quote: "text that is nowhere in this conversation at all") == .missing)
}

/// The MVP's acceptance check: random selections from rendered messages must map
/// back to the right message, and a miss must be a refusal, never a wrong answer.
@Test func randomTerminalSelectionsMapToTheRightMessage() throws {
    let raw = sections(sampleMessages)
    let locator = RenderedTextLocator(sections: raw)
    var generator = SeededGenerator(state: 20261202)
    var matched = 0
    var wrong = 0
    let samples = 200
    for _ in 0..<samples {
        let index = Int.random(in: 0..<raw.count, using: &generator)
        let role = sampleMessages[index].0
        let screen = renderForTerminal(raw[index].text, width: Int.random(in: 60...140, using: &generator), marker: role == "user" ? "❯" : "⏺")
        let characters = Array(screen)
        let length = min(characters.count - 2, Int.random(in: 30...160, using: &generator))
        let start = Int.random(in: 2...(characters.count - length), using: &generator)
        let quote = String(characters[start..<start + length])
        let prefix = String(characters[max(0, start - 200)..<start])
        let suffix = String(characters[(start + length)..<min(characters.count, start + length + 200)])
        guard case .found(let span, _) = locator.locate(quote: quote, prefix: prefix, suffix: suffix),
            let anchor = Anchors.anchorFromOffsets(raw, start: span.start, end: span.end, id: "t")
        else { continue }
        matched += 1
        let sameLetters =
            Skeleton(anchor.exact, skipping: Skeleton.markdownLinkTargets(in: anchor.exact)).units == Skeleton(quote).units
            || Skeleton(anchor.exact).units == Skeleton(quote).units
        if anchor.sectionID != raw[index].id || anchor.endSectionID != nil || !sameLetters { wrong += 1 }
    }
    #expect(wrong == 0)
    #expect(Double(matched) / Double(samples) >= 0.9, "matched \(matched) of \(samples)")
}
