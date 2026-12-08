import Foundation
import Testing

@testable import HighlightCore

// Going back to a passage in an AI chat in a browser. Measured in Chrome on claude.ai: the saved link
// opened the right conversation, but the page loaded its messages after Chrome looked for the text
// fragment, then scrolled itself to the bottom, leaving the passage ~1,900 points above the view.
// After opening, the app finds the passage in the page and scrolls to it itself.

private let chat = "https://claude.ai/chat/3876b8ba"
private let quote = "These inconsistent approaches make the code"

private func highlight() throws -> Highlight {
    let registry = AdapterRegistry.standard(
        claudeHome: FileManager.default.temporaryDirectory.appendingPathComponent("none"), codexHome: noCodex)
    return try #require(
        registry.capture(
            CaptureContext(
                quote: quote, prefix: "", suffix: " hard to follow.", appBundleID: "com.google.Chrome",
                appName: "Google Chrome", windowTitle: "Claude", webURL: chat)))
}

private func page(_ url: String = chat, loaded: Bool) -> WindowSnapshot {
    var snapshot = WindowSnapshot(
        appBundleID: "com.google.Chrome", title: "Claude",
        fragments: loaded ? ["New chat", "Earlier message", "\(quote) hard to follow.", "Latest reply"] : ["New chat"])
    snapshot.webURL = url
    return snapshot
}

private let start = Date(timeIntervalSince1970: 1_000)
private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

@Test func revealWaitsForTheConversationToLoadThenScrollsToThePassage() throws {
    var reveal = PassageReveal(try highlight(), now: start)
    #expect(reveal.next(page(loaded: false), visible: { _ in false }, now: at(0.3)) == .wait)
    #expect(reveal.next(nil, visible: { _ in false }, now: at(0.6)) == .wait)
    #expect(reveal.next(page(loaded: true), visible: { _ in false }, now: at(0.9)) == .scroll(fragment: 2))
}

@Test func revealLeavesAPassageAlreadyOnScreenAlone() throws {
    var reveal = PassageReveal(try highlight(), now: start)
    #expect(reveal.next(page(loaded: true), visible: { $0 == 2 }, now: at(0.3)) == .wait)
    #expect(reveal.next(page(loaded: true), visible: { $0 == 2 }, now: at(1.5)) == .wait)
    #expect(reveal.next(page(loaded: true), visible: { $0 == 2 }, now: at(2.5)) == .done)
}

@Test func revealScrollsAgainWhenThePageJumpsToTheBottomAfterward() throws {
    var reveal = PassageReveal(try highlight(), now: start)
    #expect(reveal.next(page(loaded: true), visible: { _ in false }, now: at(0.3)) == .scroll(fragment: 2))
    #expect(reveal.next(page(loaded: true), visible: { _ in true }, now: at(0.6)) == .wait)
    // The chat finishes loading and puts its latest message in view.
    #expect(reveal.next(page(loaded: true), visible: { _ in false }, now: at(0.9)) == .scroll(fragment: 2))
    #expect(reveal.next(page(loaded: true), visible: { _ in true }, now: at(1.2)) == .wait)
    #expect(reveal.next(page(loaded: true), visible: { _ in true }, now: at(3.3)) == .done)
}

@Test func revealGivesUpWhenThePassageNeverAppears() throws {
    var reveal = PassageReveal(try highlight(), now: start)
    #expect(reveal.next(page(loaded: false), visible: { _ in false }, now: at(5)) == .wait)
    #expect(reveal.next(page(loaded: false), visible: { _ in false }, now: at(10.5)) == .giveUp)
}

@Test func revealNeverScrollsAnotherPage() throws {
    var reveal = PassageReveal(try highlight(), now: start)
    let elsewhere = page("https://claude.ai/chat/other", loaded: true)
    #expect(reveal.next(elsewhere, visible: { _ in false }, now: at(0.3)) == .wait)
    #expect(reveal.next(elsewhere, visible: { _ in false }, now: at(11)) == .giveUp)
}

@Test func revealStopsFightingAPageThatKeepsScrollingAway() throws {
    var reveal = PassageReveal(try highlight(), now: start)
    var scrolls = 0
    for step in 1...30 {
        if case .scroll = reveal.next(page(loaded: true), visible: { _ in false }, now: at(Double(step) * 0.3)) { scrolls += 1 }
    }
    #expect(scrolls == PassageReveal.mostScrolls)
}

@Test func revealIsOnlyForWebPages() throws {
    #expect(PassageReveal.applies(to: try highlight()))
    var other = try highlight()
    other.adapterID = "document"
    #expect(!PassageReveal.applies(to: other))
}

// Measured in Chrome: a passage scrolled out of a chat's message pane is reported squashed to a
// strip one point high at the pane's edge, inside the window. That is not in view.
@Test func aPassageSquashedAtTheScrollEdgeIsNotInView() {
    let window = CGRect(x: 439, y: 613, width: 2047, height: 1019)
    #expect(!PassageReveal.inView(CGRect(x: 1133, y: 790, width: 875, height: 1), window: window))
    #expect(PassageReveal.inView(CGRect(x: 1133, y: 1230, width: 442, height: 29), window: window))
    #expect(!PassageReveal.inView(CGRect(x: 1133, y: 1700, width: 442, height: 29), window: window))
    #expect(!PassageReveal.inView(.zero, window: window))
}
