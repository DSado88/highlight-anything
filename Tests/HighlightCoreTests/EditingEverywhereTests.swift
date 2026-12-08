import Foundation
import Testing

@testable import HighlightCore

// Every adapter edits the same way: a highlight dragged to new edges keeps its identity and its
// look, and is refused if the new edges are not in the same place (message, document, session).

private func registry() -> AdapterRegistry {
    AdapterRegistry.standard(
        claudeHome: FileManager.default.temporaryDirectory.appendingPathComponent("hl-no-claude"), messagesDatabase: nil, codexHome: noCodex)
}

private func dressed(_ highlight: Highlight) -> Highlight {
    var dressed = highlight
    dressed.color = .purple
    dressed.note = "check this"
    dressed.label = "1"
    return dressed
}

private let email = [
    "Quarterly package", "Julie Chen", "Hi David,",
    "The reconciliation ties out for 262 of 266 accounts, and the four that remain are all timing differences on intercompany transfers that clear in the first week of July.",
    "Thanks,", "Julie",
]

private func documentContext(_ quote: String, runs: [String] = email, title: String = "Inbox") throws -> CaptureContext {
    let index = try #require(runs.firstIndex { $0.contains(quote) })
    let range = (runs[index] as NSString).range(of: quote)
    var context = try #require(
        CaptureContext.selecting(
            TextSpan(range.location, NSMaxRange(range)), in: runs[index], appBundleID: "com.microsoft.Outlook", appName: "Outlook",
            windowTitle: title))
    let joined = runs.joined(separator: "\n")
    let found = try #require(Surroundings.find(quote: quote, in: joined, reportedRange: nil))
    context.prefix = found.prefix
    context.suffix = found.suffix
    context.fragments = runs
    context.fragmentIndex = index
    return context
}

@Test func aDocumentHighlightCanBeResizedAndKeepsItsLook() throws {
    let registry = registry()
    let saved = dressed(try #require(registry.capture(try documentContext("four that remain are all timing differences"))))
    let resized = try #require(registry.resize(saved, to: try documentContext("timing differences on intercompany transfers")))
    #expect(resized.id == saved.id && resized.createdAt == saved.createdAt)
    #expect(resized.quote == "timing differences on intercompany transfers")
    #expect(resized.color == .purple && resized.note == "check this" && resized.label == "1" && resized.author == saved.author)
}

@Test func aDocumentHighlightIsNotResizedIntoAnotherDocument() throws {
    let registry = registry()
    let saved = try #require(registry.capture(try documentContext("four that remain are all timing differences")))
    #expect(registry.resize(saved, to: try documentContext("timing differences on intercompany", title: "Another email")) == nil)
}

@Test func aMessagesHighlightCanBeResizedWithinItsBubbleOnly() throws {
    let registry = registry()
    let bubbles = ["See you at the usual place at noon tomorrow", "sounds good, bring the notes", "will do"]
    func context(_ quote: String, bubble index: Int) throws -> CaptureContext {
        let range = (bubbles[index] as NSString).range(of: quote)
        var context = try #require(
            CaptureContext.selecting(
                TextSpan(range.location, NSMaxRange(range)), in: bubbles[index], appBundleID: MessagesAdapter.bundleID, appName: "Messages",
                windowTitle: "Sam"))
        context.fragments = bubbles
        context.fragmentIndex = index
        return context
    }
    let saved = dressed(try #require(registry.capture(try context("usual place", bubble: 0))))
    let resized = try #require(registry.resize(saved, to: try context("the usual place at noon", bubble: 0)))
    #expect(resized.id == saved.id && resized.quote == "the usual place at noon")
    #expect(resized.color == .purple && resized.note == "check this")
    #expect(registry.resize(saved, to: try context("bring the notes", bubble: 1)) == nil)
}

@Test func aTerminalHighlightKeepsItsLookWhenResized() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-a", cwd: "/tmp/project-a", title: "Highlight anything app concept", messages: sampleMessages)
    let registry = AdapterRegistry.standard(claudeHome: fake.home, messagesDatabase: nil, codexHome: noCodex)
    let screen = renderForTerminal(sampleMessages[3].1, width: 400)
    func context(_ quote: String) throws -> CaptureContext {
        let range = (screen as NSString).range(of: quote)
        return try #require(
            CaptureContext.selecting(
                TextSpan(range.location, NSMaxRange(range)), in: screen, appBundleID: "com.mitchellh.ghostty", appName: "Ghostty",
                windowTitle: "Highlight anything app concept", documentURL: "file:///tmp/project-a/"))
    }
    let saved = dressed(try #require(registry.capture(try context("shows up painted on the original depends"))))
    let resized = try #require(registry.resize(saved, to: try context("painted on the original")))
    #expect(resized.color == .purple && resized.note == "check this" && resized.label == "1")
}

@Test func aPointIsMappedToTheNearestCharacterEdge() {
    // Two lines of four 10-point characters: "abcd" over "efgh".
    let characters: [CGRect?] = (0..<8).map { index in
        CGRect(x: CGFloat(index % 4) * 10, y: CGFloat(index / 4) * 20, width: 10, height: 18)
    }
    // Left half of "b" is before it, right half after.
    #expect(ElementPlacement.nearestEdge(to: CGPoint(x: 12, y: 5), characters: characters) == 1)
    #expect(ElementPlacement.nearestEdge(to: CGPoint(x: 18, y: 5), characters: characters) == 2)
    // Past the end of the second line is its end; above the first line is on the first line.
    #expect(ElementPlacement.nearestEdge(to: CGPoint(x: 90, y: 25), characters: characters) == 8)
    #expect(ElementPlacement.nearestEdge(to: CGPoint(x: 1, y: -30), characters: characters) == 0)
    // Characters the app gave no position for are skipped.
    #expect(ElementPlacement.nearestEdge(to: CGPoint(x: 5, y: 5), characters: [nil, nil]) == nil)
}
