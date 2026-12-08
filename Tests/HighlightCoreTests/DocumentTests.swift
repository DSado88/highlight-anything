import Foundation
import Testing

@testable import HighlightCore

// Apps such as Outlook, Teams, Chrome and Electron apps expose a page as many small runs
// of text. A highlight there is anchored by its words plus the words around it.

private let email = [
    "Quarterly package", "Julie Chen", "Hi David,",
    "The reconciliation ties out for 262 of 266 accounts, and the four that remain are all ",
    "timing differences", " on intercompany transfers that clear in the first week of July.",
    "I will send the corrected schedule once Nancy confirms the cutoff.", "Thanks,", "Julie",
]

private func registry() -> AdapterRegistry {
    AdapterRegistry.standard(
        claudeHome: FileManager.default.temporaryDirectory.appendingPathComponent("hl-no-claude"), messagesDatabase: nil, codexHome: noCodex)
}

private func capture(_ quote: String, runs: [String], bundle: String = "com.microsoft.Outlook", url: String? = nil, title: String = "Inbox") throws
    -> Highlight
{
    var context = CaptureContext(quote: quote, appBundleID: bundle, appName: "App", windowTitle: title, webURL: url)
    context.fragments = runs
    let joined = runs.joined(separator: "\n")
    let found = try #require(Surroundings.find(quote: quote, in: joined, reportedRange: nil))
    context.prefix = found.prefix
    context.suffix = found.suffix
    return try #require(registry().capture(context))
}

private func painted(_ matches: [PaintMatch], in runs: [String]) -> String {
    matches.map { (runs[$0.fragmentIndex] as NSString).substring(with: NSRange(location: $0.range.start, length: $0.range.end - $0.range.start)) }
        .joined()
}

@Test func aHighlightAcrossSeveralRunsIsPaintedInEachOfThem() throws {
    let quote = "four that remain are all timing differences on intercompany transfers"
    let highlight = try capture(quote, runs: email)
    #expect(highlight.adapterID == "document")

    // Later the same email is shown with its runs split differently and a banner above it.
    let later = [
        "External sender", "Quarterly package", "Julie Chen", "Hi David,",
        "The reconciliation ties out for 262 of 266 accounts, and the four that remain are all ", "timing",
        " differences", " on intercompany transfers that clear in the first week of July.",
        "I will send the corrected schedule once Nancy confirms the cutoff.",
    ]
    let window = WindowSnapshot(appBundleID: "com.microsoft.Outlook", title: "Sent Items", fragments: later)
    let matches = registry().paintMatches([highlight], in: window)
    #expect(matches.map(\.fragmentIndex) == [4, 5, 6, 7])
    #expect(painted(matches, in: later) == "four that remain are all timing differences on intercompany transfers")
    #expect(matches.allSatisfy { $0.highlightID == highlight.id })
}

@Test func theSameSentenceInADifferentDocumentIsNotPainted() throws {
    let highlight = try capture("timing differences", runs: email)
    // Another email uses the same two words in other surroundings.
    let other = ["Budget review", "Sam", "Most of the variance is explained by ", "timing differences", " in payroll accruals this month."]
    #expect(registry().paintMatches([highlight], in: WindowSnapshot(appBundleID: "com.microsoft.Outlook", title: "Inbox", fragments: other)).isEmpty)
    // Same text in another app is another place.
    #expect(registry().paintMatches([highlight], in: WindowSnapshot(appBundleID: "com.microsoft.teams2", title: "Inbox", fragments: email)).isEmpty)
    // And it is still found in its own email.
    #expect(
        registry().paintMatches([highlight], in: WindowSnapshot(appBundleID: "com.microsoft.Outlook", title: "Inbox", fragments: email)).count == 1)
}

@Test func withoutSurroundingsThereIsNoIdentitySoNothingIsAnchored() throws {
    // A lone line with nothing around it could be anywhere; it is saved, but as app-only.
    var context = CaptureContext(quote: "Thanks", appBundleID: "com.microsoft.Outlook", appName: "Outlook", windowTitle: "Inbox")
    context.fragments = ["Thanks"]
    let highlight = try #require(registry().capture(context))
    #expect(highlight.adapterID == "generic")
}

@Test func aWebPageIsIdentifiedByItsAddress() throws {
    let page = ["Ledger", "Accounts payable", "Invoice 4471 was ", "approved by the controller", " on the third."]
    let highlight = try capture("approved by the controller", runs: page, bundle: "com.google.Chrome", url: "https://example.com/ledger?id=7#row")
    #expect(highlight.adapterID == "browser")
    func window(_ url: String?) -> WindowSnapshot {
        var snapshot = WindowSnapshot(appBundleID: "com.google.Chrome", title: "Ledger", fragments: page)
        snapshot.webURL = url
        return snapshot
    }
    let matches = registry().paintMatches([highlight], in: window("https://example.com/ledger?id=7#other"))
    #expect(painted(matches, in: page) == "approved by the controller")
    #expect(registry().paintMatches([highlight], in: window("https://example.com/ledger?id=8")).isEmpty)
    #expect(registry().paintMatches([highlight], in: window(nil)).isEmpty)
}

@Test func documentHighlightsExtendAndRemove() throws {
    let saved = try capture("four that remain are all timing differences", runs: email)
    guard
        case .extended(let merged, _) = registry().reconcile(
            try capture("timing differences on intercompany transfers", runs: email), existing: [saved])
    else {
        Issue.record("expected an extension")
        return
    }
    #expect(merged.id == saved.id)
    #expect(merged.quote == "four that remain are all timing differences on intercompany transfers")
    let window = WindowSnapshot(appBundleID: "com.microsoft.Outlook", title: "Inbox", fragments: email)
    #expect(
        painted(registry().paintMatches([merged], in: window), in: email) == "four that remain are all timing differences on intercompany transfers")
    #expect(registry().reconcile(try capture("remain are all", runs: email), existing: [saved]) == .removed(saved))
}

@Test func selectingSameWordsBesideAHighlightDoesNotRemoveIt() throws {
    let runs = [
        "Weekly notes", "The budget review moved to Friday, so please prepare the budget review deck with final numbers for the board.", "Thanks",
    ]
    let joined = runs.joined(separator: "\n") as NSString
    func at(_ quote: String, _ range: NSRange) throws -> Highlight {
        var context = CaptureContext(quote: quote, appBundleID: "com.microsoft.Outlook", appName: "Outlook", windowTitle: "Inbox")
        context.fragments = runs
        let found = try #require(Surroundings.find(quote: quote, in: joined as String, reportedRange: range))
        context.prefix = found.prefix
        context.suffix = found.suffix
        return try #require(registry().capture(context))
    }
    let deck = "budget review deck with final numbers"
    let saved = try at(deck, joined.range(of: deck))
    // The earlier "budget review", in the sentence before the highlight, is selected.
    let earlier = try at("budget review", joined.range(of: "budget review"))
    #expect(registry().reconcile(earlier, existing: [saved]) == .added(earlier))
    // Selecting inside the highlight still removes it.
    let inside = try at("budget review", NSRange(location: joined.range(of: deck).location, length: 13))
    #expect(registry().reconcile(inside, existing: [saved]) == .removed(saved))
}

@Test func aLongSelectionOverlappingAHighlightGrowsIt() throws {
    let tail = (0..<120).map { "word\($0)" }.joined(separator: " ")
    let runs = ["Weekly notes", "The quarterly budget review moved to Friday afternoon. " + tail, "Thanks"]
    let joined = runs.joined(separator: "\n") as NSString
    func at(_ range: NSRange) throws -> Highlight {
        let quote = joined.substring(with: range)
        var context = CaptureContext(quote: quote, appBundleID: "com.microsoft.Outlook", appName: "Outlook", windowTitle: "Inbox")
        context.fragments = runs
        let found = try #require(Surroundings.find(quote: quote, in: joined as String, reportedRange: range))
        context.prefix = found.prefix
        context.suffix = found.suffix
        return try #require(registry().capture(context))
    }
    let saved = try at(joined.range(of: "budget review moved"))
    // From inside the highlight to well past the 300 characters saved after it.
    let start = joined.range(of: "review moved").location
    let end = NSMaxRange(joined.range(of: "word100"))
    let long = try at(NSRange(location: start, length: end - start))
    guard case .extended(let merged, _) = registry().reconcile(long, existing: [saved]) else {
        Issue.record("expected the highlight to grow")
        return
    }
    #expect(merged.id == saved.id)
    #expect(merged.quote.hasPrefix("budget review moved to Friday"))
    #expect(merged.quote.hasSuffix("word100"))
}

@Test func aShortQuoteWithItsContextPaintsAndCanBeRemoved() throws {
    let runs = ["Weekly notes", "Can you make Friday at noon for the review? Yes. Then we can ship it after lunch.", "Thanks"]
    let saved = try capture("Yes.", runs: runs)
    #expect(saved.adapterID == "document")
    let window = WindowSnapshot(appBundleID: "com.microsoft.Outlook", title: "Inbox", fragments: runs)
    #expect(painted(registry().paintMatches([saved], in: window), in: runs) == "Yes.")
    let again = try capture("Yes.", runs: runs)
    #expect(registry().reconcile(again, existing: [saved]) == .removed(saved))
}

@Test func aPunctuationOnlySelectionIsNotADocumentHighlight() throws {
    let runs = ["Weekly notes", "Some Electron apps report nothing (none at all), so we fall back to the app.", "Thanks"]
    let highlight = try capture("),", runs: runs)
    #expect(highlight.adapterID == "generic")
}

@Test func aShortOverlapStillGrowsTheHighlight() throws {
    let runs = ["Weekly notes", "The quarterly budget review moved to Friday afternoon, so please plan around it.", "Thanks"]
    let saved = try capture("budget review", runs: runs)
    let new = try capture("review moved to Friday", runs: runs)
    guard case .extended(let merged, _) = registry().reconcile(new, existing: [saved]) else {
        Issue.record("expected the highlight to grow")
        return
    }
    #expect(merged.id == saved.id)
    #expect(merged.quote == "budget review moved to Friday")
    #expect(merged.prefix == saved.prefix)
    #expect(merged.suffix == new.suffix)
}

@Test func growingOnRepetitiveTextJoinsWhereTheSelectionsOverlap() throws {
    let runs = ["Re: plan", "ok ok ok, yes. Yes. The plan is fine. The plan is fine. The plan is fine.", "Thanks"]
    let joined = runs.joined(separator: "\n") as NSString
    func at(_ range: NSRange) throws -> Highlight {
        let quote = joined.substring(with: range)
        var context = CaptureContext(quote: quote, appBundleID: "com.microsoft.Outlook", appName: "Outlook", windowTitle: "Inbox")
        context.fragments = runs
        let found = try #require(Surroundings.find(quote: quote, in: joined as String, reportedRange: range))
        context.prefix = found.prefix
        context.suffix = found.suffix
        return try #require(registry().capture(context))
    }
    let base = joined.range(of: "The plan is fine.").location
    // " plan is fine." then "s fine. The plan is ": their texts also overlap the other way round
    // (" plan is "), which is not where the selections meet.
    let saved = try at(NSRange(location: base + 3, length: 14))
    let new = try at(NSRange(location: base + 10, length: 20))
    guard case .extended(let merged, _) = registry().reconcile(new, existing: [saved]) else {
        Issue.record("expected the highlight to grow")
        return
    }
    #expect(Skeleton(merged.quote).units == Skeleton("plan is fine. The plan is").units)
}
