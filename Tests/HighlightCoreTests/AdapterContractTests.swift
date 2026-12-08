import Foundation
import Testing

@testable import HighlightCore

// The adapter contract: the rules every adapter keeps, checked the same way for each.
//
// Adding an adapter? Add one `AdapterExample` for it to `adapterExamples` below. The coverage
// test fails until you do. Then every rule in this file runs against your adapter for free.
// See docs/ADAPTERS.md.

/// One worked example of an adapter doing its job, built from fakes (never the real
/// `~/.claude`, `~/.codex` or Messages database).
struct AdapterExample: @unchecked Sendable, CustomTestStringConvertible {
    /// Shown in test output.
    var name: String
    /// The adapter that must own the highlight.
    var adapterID: String
    /// The registry, built with any fakes the adapter needs.
    var registry: AdapterRegistry
    /// What the hotkey captured. Nil for adapters whose highlights are made on purpose
    /// (pointers), in which case `made` is given instead.
    var capture: CaptureContext?
    var made: Highlight?
    /// A window showing the passage, for adapters that paint. The passage must be found there.
    var showing: WindowSnapshot?
    /// The same words somewhere that is not this place. Nothing may be painted there:
    /// painting in the wrong place is worse than not painting.
    var lookalike: WindowSnapshot?
    /// Whether selecting the same passage again removes the highlight (the hotkey's toggle).
    /// True for every adapter that can tell where a capture is; false only for app-level ones.
    var togglesOff = true
    /// Clean-up for fakes made on disk.
    var cleanUp: () -> Void = {}

    var testDescription: String { name }

    func highlight() throws -> Highlight {
        if let made { return made }
        let context = try #require(capture, "an example needs a capture or a made highlight")
        return try #require(registry.capture(context), "\(name): nothing claimed the capture")
    }
}

/// Adapters that route to others and never own a highlight themselves. Each needs a reason.
let routerAdapters: [String: String] = [
    "terminal": "hands terminal captures to the agent adapters inside it; claims nothing itself"
]

private let plainRegistry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)

/// A paragraph a document or web page might show, with a sentence that appears in it once.
private let article = [
    "Quarterly planning notes",
    "The team agreed that the launch moves to March because the vendor contract is still unsigned and legal needs two more weeks.",
    "Action items are tracked in the shared sheet.",
]
private let articleQuote = "the vendor contract is still unsigned"

private func surroundings(of quote: String, in text: String) -> (prefix: String, suffix: String) {
    guard let range = text.range(of: quote) else { return ("", "") }
    return (String(text[..<range.lowerBound].suffix(Tuning.savedContext)), String(text[range.upperBound...].prefix(Tuning.savedContext)))
}

func adapterExamples() throws -> [AdapterExample] {
    var examples: [AdapterExample] = []

    // Browser: the page address names the place.
    do {
        let page = "https://example.com/notes/q1"
        let joined = article.joined(separator: "\n")
        let around = surroundings(of: articleQuote, in: joined)
        var context = CaptureContext(
            quote: articleQuote, prefix: around.prefix, suffix: around.suffix, appBundleID: "com.google.Chrome", appName: "Chrome",
            windowTitle: "Notes", webURL: page)
        context.fragments = article
        var showing = WindowSnapshot(appBundleID: "com.google.Chrome", title: "Notes", fragments: article)
        showing.webURL = page + "#section"
        var elsewhere = showing
        elsewhere.webURL = "https://example.com/notes/q2"
        examples.append(
            AdapterExample(
                name: "browser", adapterID: "browser", registry: plainRegistry, capture: context, showing: showing, lookalike: elsewhere))
    }

    // Document: any app with runs of text; the passage is placed by its words and their surroundings.
    do {
        let joined = article.joined(separator: "\n")
        let around = surroundings(of: articleQuote, in: joined)
        var context = CaptureContext(
            quote: articleQuote, prefix: around.prefix, suffix: around.suffix, appBundleID: "com.microsoft.Outlook", appName: "Outlook",
            windowTitle: "Inbox")
        context.fragments = article
        let showing = WindowSnapshot(appBundleID: "com.microsoft.Outlook", title: "Inbox", fragments: ["Earlier mail"] + article)
        // The same words in a different email: the surroundings do not match.
        let lookalike = WindowSnapshot(
            appBundleID: "com.microsoft.Outlook", title: "Inbox",
            fragments: ["Different thread", "Reminder: the vendor contract is still unsigned, please chase.", "Thanks"])
        examples.append(
            AdapterExample(
                name: "document", adapterID: "document", registry: plainRegistry, capture: context, showing: showing, lookalike: lookalike))
    }

    // Messages: a bubble, told apart from identical bubbles by its neighbours.
    do {
        let conversation = ["Are we still on for Thursday?", "Yes, see you at the usual place at noon", "ok", "Bring the contract with you"]
        var context = CaptureContext(quote: "usual place", appBundleID: MessagesAdapter.bundleID, appName: "Messages", windowTitle: "Sam")
        context.fragments = conversation
        context.fragmentIndex = 1
        let showing = WindowSnapshot(appBundleID: MessagesAdapter.bundleID, title: "Sam", fragments: ["Earlier"] + conversation)
        let lookalike = WindowSnapshot(appBundleID: MessagesAdapter.bundleID, title: "Alex", fragments: conversation)
        examples.append(
            AdapterExample(
                name: "messages", adapterID: "messages", registry: plainRegistry, capture: context, showing: showing, lookalike: lookalike))
    }

    // Claude Code: the terminal shows a message from a session file.
    do {
        let fake = try FakeClaudeHome()
        try fake.addSession(id: "sess-a", cwd: "/tmp/project-a", title: "Highlight anything app concept", messages: sampleMessages)
        let registry = AdapterRegistry.standard(claudeHome: fake.home, messagesDatabase: nil, codexHome: noCodex)
        let screen = renderForTerminal(sampleMessages[3].1, width: 90)
        let quote = "The highlight lives in your database, and whether it also shows up painted"
        let around = surroundings(of: quote, in: screen)
        let context = CaptureContext(
            quote: quote, prefix: around.prefix, suffix: around.suffix, appBundleID: "com.mitchellh.ghostty", appName: "Ghostty",
            windowTitle: "Highlight anything app concept | project-a", documentURL: "file:///tmp/project-a/")
        let showing = WindowSnapshot(
            appBundleID: "com.mitchellh.ghostty", title: "Highlight anything app concept", documentURL: "file:///tmp/project-a/",
            fragments: [screen])
        let lookalike = WindowSnapshot(
            appBundleID: "com.mitchellh.ghostty", title: "zsh", documentURL: "file:///tmp/other/", fragments: [screen])
        examples.append(
            AdapterExample(
                name: "claude-code", adapterID: "claude-code", registry: registry, capture: context, showing: showing, lookalike: lookalike,
                cleanUp: fake.remove))
    }

    // Codex: the same, from Codex's session files.
    do {
        let id = "01a23832-ebd9-7123-bc66-48ef19f2de85"
        let home = try fakeCodexHome(id: id, cwd: "/tmp/project-c", messages: sampleMessages)
        let registry = AdapterRegistry.standard(
            claudeHome: FileManager.default.temporaryDirectory.appendingPathComponent("hl-no-claude"), messagesDatabase: nil, codexHome: home)
        let screen = renderForTerminal(sampleMessages[3].1, width: 400, marker: "•")
        let quote = "The highlight lives in your database, and whether it also shows up painted"
        let around = surroundings(of: quote, in: screen)
        let context = CaptureContext(
            quote: quote, prefix: around.prefix, suffix: around.suffix, appBundleID: "com.mitchellh.ghostty", appName: "Ghostty",
            windowTitle: "Check gh connection | project-c", documentURL: "file:///tmp/project-c/")
        let showing = WindowSnapshot(
            appBundleID: "com.mitchellh.ghostty", title: "anything", documentURL: "file:///tmp/project-c/", fragments: [screen])
        let lookalike = WindowSnapshot(
            appBundleID: "com.mitchellh.ghostty", title: "anything", documentURL: "file:///tmp/other/", fragments: [screen])
        examples.append(
            AdapterExample(
                name: "codex", adapterID: "codex", registry: registry, capture: context, showing: showing, lookalike: lookalike,
                cleanUp: { try? FileManager.default.removeItem(at: home) }))
    }

    // Screen pointers: made on purpose by an agent, placed by their words in one window.
    do {
        let words = "the migration finished without a single failed row"
        let pointer = try #require(
            ScreenTextAdapter.pointer(
                quote: words, bundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: "deploy", processID: nil))
        let showing = WindowSnapshot(
            appBundleID: "com.mitchellh.ghostty", title: "deploy log", fragments: ["$ ./migrate", "OK: \(words).", "$"])
        let lookalike = WindowSnapshot(
            appBundleID: "com.mitchellh.ghostty", title: "notes", fragments: ["OK: \(words)."])
        examples.append(
            AdapterExample(
                name: "screen pointer", adapterID: "screen", registry: plainRegistry, made: pointer, showing: showing, lookalike: lookalike,
                togglesOff: false))
    }

    // Generic: the fallback. Only the app (or file) can be returned to; nothing is painted.
    do {
        let context = CaptureContext(quote: "anything at all", appBundleID: "com.example.unknown", appName: "Unknown")
        examples.append(
            AdapterExample(
                name: "generic", adapterID: "generic", registry: plainRegistry, capture: context, togglesOff: false))
    }

    return examples
}

private func everyAdapter(_ adapters: [any HighlightAdapter]) -> [any HighlightAdapter] {
    adapters.flatMap { [$0] + everyAdapter($0.children) }
}

// MARK: - Rules for the set of adapters

@Test func adapterIDsAreUniqueAndVersioned() {
    let adapters = everyAdapter(AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex).adapters)
    let ids = adapters.map(\.id)
    #expect(Set(ids).count == ids.count, "two adapters share an id: \(ids)")
    for adapter in adapters {
        #expect(!adapter.id.isEmpty)
        #expect(adapter.version >= 1, "\(adapter.id) needs a version of at least 1")
    }
}

@Test func everyRegisteredAdapterHasAContractExample() throws {
    let examples = try adapterExamples()
    defer { examples.forEach { $0.cleanUp() } }
    let covered = Set(examples.map(\.adapterID))
    let registered = everyAdapter(AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex).adapters).map(\.id)
    for id in registered where routerAdapters[id] == nil {
        #expect(covered.contains(id), "adapter '\(id)' has no AdapterExample in AdapterContractTests.swift")
    }
}

@Test func theFallbackAdapterIsLast() {
    let adapters = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex).adapters
    #expect(adapters.last?.id == "generic", "GenericAdapter always claims, so anything after it never runs")
}

// MARK: - Rules for each adapter

@Test(arguments: try adapterExamples())
func theRightAdapterOwnsTheCapture(_ example: AdapterExample) throws {
    defer { example.cleanUp() }
    let highlight = try example.highlight()
    #expect(highlight.adapterID == example.adapterID)
    #expect(!highlight.locator.isEmpty)
    #expect(highlight.adapterVersion >= 1)
}

@Test(arguments: try adapterExamples())
func aHighlightCanBeReturnedTo(_ example: AdapterExample) throws {
    defer { example.cleanUp() }
    let highlight = try example.highlight()
    if case .unavailable(let reason) = example.registry.resolve(highlight) {
        Issue.record("\(example.name): a fresh highlight cannot be returned to: \(reason)")
    }
}

@Test(arguments: try adapterExamples())
func theLocatorSurvivesBeingSavedAndRead(_ example: AdapterExample) throws {
    defer { example.cleanUp() }
    let highlight = try example.highlight()
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("hl-contract-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: file) }
    let store = try HighlightStore(path: file)
    try store.insert(highlight)
    let read = try #require(try store.get(highlight.id))
    #expect(read.locator == highlight.locator)
    #expect(read.adapterID == highlight.adapterID)
}

@Test(arguments: try adapterExamples())
func aHighlightIsInTheSamePlaceAsItself(_ example: AdapterExample) throws {
    defer { example.cleanUp() }
    let highlight = try example.highlight()
    let adapter = try #require(everyAdapter(example.registry.adapters).first { $0.id == example.adapterID })
    #expect(adapter.isSamePlace(highlight, as: highlight))
}

@Test(arguments: try adapterExamples().filter { $0.showing != nil })
func thePassageIsPaintedWhereItIsShown(_ example: AdapterExample) throws {
    defer { example.cleanUp() }
    let highlight = try example.highlight()
    let window = try #require(example.showing)
    let matches = example.registry.paintMatches([highlight], in: window)
    #expect(!matches.isEmpty, "\(example.name): not painted in a window showing it")
    let painted = matches.map { match in
        (window.fragments[match.fragmentIndex] as NSString).substring(
            with: NSRange(location: match.range.start, length: match.range.end - match.range.start))
    }.joined(separator: " ")
    #expect(Skeleton(painted).units == Skeleton(highlight.quote).units, "\(example.name): painted '\(painted)'")
}

@Test(arguments: try adapterExamples().filter { $0.lookalike != nil })
func aLookalikeElsewhereIsNeverPainted(_ example: AdapterExample) throws {
    defer { example.cleanUp() }
    let highlight = try example.highlight()
    let window = try #require(example.lookalike)
    #expect(example.registry.paintMatches([highlight], in: window).isEmpty)
}

@Test(arguments: try adapterExamples().filter { $0.togglesOff })
func selectingTheSamePassageAgainRemovesIt(_ example: AdapterExample) throws {
    defer { example.cleanUp() }
    let saved = try example.highlight()
    let again = try example.highlight()
    guard case .removed(let removed) = example.registry.reconcile(again, existing: [saved]) else {
        Issue.record("\(example.name): selecting the same passage again did not remove it")
        return
    }
    #expect(removed.id == saved.id)
}
