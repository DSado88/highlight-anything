import Foundation
import Testing

@testable import HighlightCore

// Editing by selection: pressing the hotkey on text that overlaps a saved highlight
// extends it; pressing it on text inside a saved highlight removes it.

private func terminalCapture(_ registry: AdapterRegistry, _ quote: String, screen: String, title: String = "Highlight anything app concept") throws
    -> Highlight
{
    let range = try #require(screen.range(of: quote))
    return try #require(
        registry.capture(
            CaptureContext(
                quote: quote, prefix: String(screen[..<range.lowerBound].suffix(200)), suffix: String(screen[range.upperBound...].prefix(200)),
                appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: title, documentURL: "file:///tmp/project-a/")))
}

@Test func overlappingTerminalSelectionExtendsTheHighlight() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-a", cwd: "/tmp/project-a", title: "Highlight anything app concept", messages: sampleMessages)
    let registry = AdapterRegistry.standard(claudeHome: fake.home, messagesDatabase: nil, codexHome: noCodex)
    // One long line, so each quote is a single run of on-screen text.
    let screen = renderForTerminal(sampleMessages[3].1, width: 400)
    let first = try terminalCapture(registry, "shows up painted on the original", screen: screen)
    let second = try terminalCapture(registry, "on the original depends on whether the medium", screen: screen)

    guard case .extended(let merged, let absorbed) = registry.reconcile(second, existing: [first]) else {
        Issue.record("expected the first highlight to be extended")
        return
    }
    #expect(merged.id == first.id)
    #expect(merged.createdAt == first.createdAt)
    #expect(absorbed.isEmpty)
    #expect(merged.quote == "shows up painted on the original depends on whether the medium")
    guard case .transcript(let view) = registry.resolve(merged) else {
        Issue.record("expected a transcript")
        return
    }
    let target = try #require(view.messages.first(where: { $0.highlight != nil }))
    let span = try #require(target.highlight)
    #expect((target.text as NSString).substring(with: NSRange(location: span.start, length: span.end - span.start)) == merged.quote)
    // The extended highlight can still be found on screen for painting.
    let window = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "Highlight anything app concept", fragments: [screen])
    #expect(registry.paintMatches([merged], in: window).count == 1)
}

@Test func selectionInsideAHighlightRemovesIt() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-a", cwd: "/tmp/project-a", title: "Highlight anything app concept", messages: sampleMessages)
    let registry = AdapterRegistry.standard(claudeHome: fake.home, messagesDatabase: nil, codexHome: noCodex)
    let screen = renderForTerminal(sampleMessages[3].1, width: 400)
    let saved = try terminalCapture(registry, "shows up painted on the original depends", screen: screen)
    let inside = try terminalCapture(registry, "painted on the original", screen: screen)
    let same = try terminalCapture(registry, "shows up painted on the original depends", screen: screen)
    #expect(registry.reconcile(inside, existing: [saved]) == .removed(saved))
    #expect(registry.reconcile(same, existing: [saved]) == .removed(saved))
}

@Test func separateSelectionsStaySeparateAndASpanningOneJoinsThem() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-a", cwd: "/tmp/project-a", title: "Highlight anything app concept", messages: sampleMessages)
    try fake.addSession(id: "sess-b", cwd: "/tmp/project-b", title: "Other chat", messages: sampleMessages)
    let registry = AdapterRegistry.standard(claudeHome: fake.home, messagesDatabase: nil, codexHome: noCodex)
    let screen = renderForTerminal(sampleMessages[3].1, width: 400)
    let left = try terminalCapture(registry, "The highlight lives in your database", screen: screen)
    let right = try terminalCapture(registry, "the medium lets you draw into it", screen: screen)
    #expect(registry.reconcile(right, existing: [left]) == .added(right))

    let bridge = try terminalCapture(
        registry, "in your database, and whether it also shows up painted on the original depends on whether the medium lets you", screen: screen)
    guard case .extended(let merged, let absorbed) = registry.reconcile(bridge, existing: [left, right]) else {
        Issue.record("expected both highlights to be joined")
        return
    }
    #expect(merged.id == left.id)
    #expect(absorbed == [right.id])
    #expect(merged.quote.hasPrefix("The highlight lives") && merged.quote.hasSuffix("draw into it"))

    // The same words in a different session are a different place.
    let elsewhere = try terminalCapture(registry, "lives in your database, and whether", screen: screen, title: "Other chat")
    #expect(registry.reconcile(elsewhere, existing: [left]) == .added(elsewhere))
}

@Test func messagesHighlightsExtendAndRemoveWithinTheirBubble() throws {
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    let bubbles = ["Are we still on for Thursday?", "Yes, see you at the usual place at noon", "ok"]
    func capture(_ quote: String, bubble: Int, conversation: String = "Sam") throws -> Highlight {
        var context = CaptureContext(quote: quote, appBundleID: MessagesAdapter.bundleID, appName: "Messages", windowTitle: conversation)
        context.fragments = bubbles
        context.fragmentIndex = bubble
        return try #require(registry.capture(context))
    }
    let saved = try capture("usual place", bubble: 1)
    guard case .extended(let merged, _) = registry.reconcile(try capture("place at noon", bubble: 1), existing: [saved]) else {
        Issue.record("expected an extension")
        return
    }
    #expect(merged.quote == "usual place at noon")
    #expect(merged.id == saved.id)
    let window = WindowSnapshot(appBundleID: MessagesAdapter.bundleID, title: "Sam", fragments: bubbles)
    let match = try #require(registry.paintMatches([merged], in: window).first)
    #expect(
        (bubbles[1] as NSString).substring(with: NSRange(location: match.range.start, length: match.range.end - match.range.start))
            == "usual place at noon")

    #expect(registry.reconcile(try capture("place", bubble: 1), existing: [saved]) == .removed(saved))
    let otherBubble = try capture("Thursday", bubble: 0)
    #expect(registry.reconcile(otherBubble, existing: [saved]) == .added(otherBubble))
    let otherChat = try capture("usual place at", bubble: 1, conversation: "Alex")
    #expect(registry.reconcile(otherChat, existing: [saved]) == .added(otherChat))
}

@Test func webHighlightsExtendAndRemoveByTheirText() throws {
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    func capture(_ quote: String, url: String = "https://example.com/a#top") throws -> Highlight {
        try #require(registry.capture(CaptureContext(quote: quote, appBundleID: "com.apple.Safari", appName: "Safari", webURL: url)))
    }
    let saved = try capture("logged forty-two ships that winter")
    guard case .extended(let merged, _) = registry.reconcile(try capture("ships that winter, and every one of them"), existing: [saved]) else {
        Issue.record("expected an extension")
        return
    }
    #expect(merged.quote == "logged forty-two ships that winter, and every one of them")
    guard case .extended(let wider, _) = registry.reconcile(try capture("keeper logged forty-two ships that winter today"), existing: [saved]) else {
        Issue.record("expected an extension")
        return
    }
    #expect(wider.quote == "keeper logged forty-two ships that winter today")
    #expect(registry.reconcile(try capture("forty-two ships", url: "https://example.com/a#other"), existing: [saved]) == .removed(saved))
    let otherPage = try capture("forty-two ships", url: "https://example.com/b")
    #expect(registry.reconcile(otherPage, existing: [saved]) == .added(otherPage))
    let unrelated = try capture("a different sentence altogether")
    #expect(registry.reconcile(unrelated, existing: [saved]) == .added(unrelated))
}

@Test func storeReplacesAnEditedHighlightAndKeepsSearchInStep() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("hl-\(UUID().uuidString)/h.sqlite")
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    var highlight = Highlight(
        createdAt: Date(timeIntervalSince1970: 1_800_000_000), quote: "usual place", prefix: "", suffix: "", appBundleID: "b",
        appName: "Messages", windowTitle: "Sam", url: nil, adapterID: "messages", adapterVersion: 1, precision: .message, locator: "{}")
    try store.insert(highlight)
    highlight.quote = "usual place at noon"
    try store.update(highlight)
    #expect(try store.recent() == [highlight])
    #expect(try store.search("noon").count == 1)
    #expect(try store.search("usual").count == 1)
}

@Test func selectingRepeatedWordsElsewhereOnAPageDoesNotRemoveTheHighlight() throws {
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    let page = "The budget review moved to Friday, so please prepare the budget review deck with final numbers for the board." as NSString
    func at(_ range: NSRange) throws -> Highlight {
        let quote = page.substring(with: range)
        let found = try #require(Surroundings.find(quote: quote, in: page as String, reportedRange: range))
        return try #require(
            registry.capture(
                CaptureContext(
                    quote: quote, prefix: found.prefix, suffix: found.suffix, appBundleID: "com.apple.Safari",
                    appName: "Safari", windowTitle: "Notes", webURL: "https://example.com/notes")))
    }
    let deck = page.range(of: "budget review deck with final numbers")
    let saved = try at(deck)
    #expect(saved.adapterID == "browser")
    // The earlier "budget review", before the highlight, is selected.
    let earlier = try at(page.range(of: "budget review"))
    #expect(registry.reconcile(earlier, existing: [saved]) == .added(earlier))
    // The same words inside the highlight still remove it.
    let inside = try at(NSRange(location: deck.location, length: 13))
    #expect(registry.reconcile(inside, existing: [saved]) == .removed(saved))
}

@Test func growingAWebHighlightAcrossParagraphsKeepsTheLineBreak() throws {
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    let page = "The reconciliation ties out for most accounts.\nThe four that remain clear in the first week of July." as NSString
    func at(_ quote: String) throws -> Highlight {
        let range = page.range(of: quote)
        let found = try #require(Surroundings.find(quote: quote, in: page as String, reportedRange: range))
        return try #require(
            registry.capture(
                CaptureContext(
                    quote: quote, prefix: found.prefix, suffix: found.suffix, appBundleID: "com.apple.Safari",
                    appName: "Safari", windowTitle: "Notes", webURL: "https://example.com/notes")))
    }
    let saved = try at("ties out for most accounts.")
    let new = try at("most accounts.\nThe four that remain")
    guard case .extended(let merged, _) = registry.reconcile(new, existing: [saved]) else {
        Issue.record("expected the saved highlight to grow")
        return
    }
    #expect(merged.quote == "ties out for most accounts.\nThe four that remain")
    guard case .openURL(let url, _) = registry.resolve(merged) else {
        Issue.record("expected a link")
        return
    }
    // Crossing a paragraph, the link names the passage by its first and last words.
    #expect(url.absoluteString.hasSuffix("#:~:text=ties%20out%20for%20most,The%20four%20that%20remain"))
}

@Test func aLongerSelectionElsewhereOnAPageDoesNotMoveTheHighlight() throws {
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    let page = "The budget review moved to Friday, so please prepare the budget review deck with final numbers for the board." as NSString
    func at(_ range: NSRange) throws -> Highlight {
        let quote = page.substring(with: range)
        let found = try #require(Surroundings.find(quote: quote, in: page as String, reportedRange: range))
        return try #require(
            registry.capture(
                CaptureContext(
                    quote: quote, prefix: found.prefix, suffix: found.suffix, appBundleID: "com.apple.Safari",
                    appName: "Safari", windowTitle: "Notes", webURL: "https://example.com/notes")))
    }
    // The second "budget review", in "the budget review deck".
    let saved = try at(NSRange(location: page.range(of: "budget review deck").location, length: 13))
    let earlier = try at(page.range(of: "The budget review moved"))
    #expect(registry.reconcile(earlier, existing: [saved]) == .added(earlier))
}

@Test func aFarSelectionSharingAnEdgeDoesNotGrowAWebHighlight() throws {
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    let filler = (0..<80).map { "filler\($0)" }.joined(separator: " ")
    let page =
        ("We agreed it would reserve that highlight for later review. " + filler
        + " At the very end, highlight anything you like on this page.") as NSString
    func at(_ quote: String) throws -> Highlight {
        let range = page.range(of: quote)
        let found = try #require(Surroundings.find(quote: quote, in: page as String, reportedRange: range))
        return try #require(
            registry.capture(
                CaptureContext(
                    quote: quote, prefix: found.prefix, suffix: found.suffix, appBundleID: "com.apple.Safari",
                    appName: "Safari", windowTitle: "Notes", webURL: "https://example.com/notes")))
    }
    let saved = try at("it would reserve that highlight")
    let far = try at("highlight anything you like")
    #expect(registry.reconcile(far, existing: [saved]) == .added(far))
}

@Test func theSameSelectionAcrossTwoMessagesRemovesItsHighlight() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-a", cwd: "/tmp/project-a", title: "Highlight anything app concept", messages: sampleMessages)
    let registry = AdapterRegistry.standard(claudeHome: fake.home, messagesDatabase: nil, codexHome: noCodex)
    let screen = sampleMessages.map { renderForTerminal($0.1, width: 100, marker: $0.0 == "user" ? "❯" : "⏺") }.joined(separator: "\n\n")
    // The end of the first message and the start of the second.
    let first = renderForTerminal(sampleMessages[0].1, width: 100, marker: "❯")
    let second = renderForTerminal(sampleMessages[1].1, width: 100, marker: "⏺")
    let quote = String(first.suffix(20)) + "\n\n" + String(second.prefix(30))
    let saved = try terminalCapture(registry, quote, screen: screen)
    #expect(saved.precision == .message)
    let again = try terminalCapture(registry, quote, screen: screen)
    #expect(registry.reconcile(again, existing: [saved]) == .removed(saved))
}

@Test func aGrownTerminalHighlightKeepsTheScreenText() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-a", cwd: "/tmp/project-a", title: "Highlight anything app concept", messages: sampleMessages)
    let registry = AdapterRegistry.standard(claudeHome: fake.home, messagesDatabase: nil, codexHome: noCodex)
    let screen = renderForTerminal(sampleMessages[1].1, width: 400)
    let first = try terminalCapture(registry, "Jumping back is the hard", screen: screen)
    let second = try terminalCapture(registry, "the hard part, because every app", screen: screen)
    guard case .extended(let merged, _) = registry.reconcile(second, existing: [first]) else {
        Issue.record("expected the highlight to grow")
        return
    }
    #expect(merged.quote == "Jumping back is the hard part, because every app")
    #expect(merged.prefix == first.prefix)
    #expect(merged.suffix == second.suffix)
    #expect(
        registry.paintMatches(
            [merged],
            in: WindowSnapshot(
                appBundleID: "com.mitchellh.ghostty", title: "Highlight anything app concept", fragments: [screen])
        ).count == 1)
}

@Test func growingAWebHighlightOnRepetitiveTextJoinsWhereTheSelectionsOverlap() throws {
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    let page = "Re: plan. ok ok ok, yes. Yes. The plan is fine. The plan is fine. The plan is fine. Thanks" as NSString
    func at(_ range: NSRange) throws -> Highlight {
        let quote = page.substring(with: range)
        let found = try #require(Surroundings.find(quote: quote, in: page as String, reportedRange: range))
        return try #require(
            registry.capture(
                CaptureContext(
                    quote: quote, prefix: found.prefix, suffix: found.suffix, appBundleID: "com.apple.Safari",
                    appName: "Safari", windowTitle: "Notes", webURL: "https://example.com/notes")))
    }
    let base = page.range(of: "The plan is fine.").location
    let saved = try at(NSRange(location: base + 3, length: 14))
    let new = try at(NSRange(location: base + 10, length: 20))
    guard case .extended(let merged, _) = registry.reconcile(new, existing: [saved]) else {
        Issue.record("expected the highlight to grow")
        return
    }
    #expect(Skeleton(merged.quote).units == Skeleton("plan is fine. The plan is").units)
}

/// QA (review): when one selection bridged two saved highlights, the result kept the first one's
/// identity but took the second one's colour and note, so the kept highlight changed colour.
@Test func bridgingTwoHighlightsKeepsTheSurvivorsOwnColourAndNote() throws {
    let registry = AdapterRegistry.standard(
        claudeHome: FileManager.default.temporaryDirectory.appendingPathComponent("hl-no-claude"), messagesDatabase: nil, codexHome: noCodex)
    func capture(_ quote: String) throws -> Highlight {
        try #require(
            registry.capture(CaptureContext(quote: quote, appBundleID: "com.apple.Safari", appName: "Safari", webURL: "https://example.com/a")))
    }
    var newer = try capture("forty-two ships that winter")
    newer.color = .green
    newer.note = "B"
    var older = try capture("every one of them reached harbour")
    older.color = .red
    older.note = "A"
    let bridge = try capture("ships that winter, and every one of them")
    guard case .extended(let merged, let absorbed) = registry.reconcile(bridge, existing: [newer, older]) else {
        Issue.record("expected the two to be joined")
        return
    }
    #expect(absorbed.count == 1)
    let survivor = absorbed == [older.id] ? newer : older
    #expect(merged.id == survivor.id)
    #expect(merged.color == survivor.color && merged.note == survivor.note)
}
