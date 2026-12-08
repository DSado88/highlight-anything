import Foundation
import Testing

@testable import HighlightCore

private func terminalContext(quote: String, title: String, cwd: String, screen: String = "") -> CaptureContext {
    var prefix = ""
    var suffix = ""
    if let range = screen.range(of: quote) {
        prefix = String(screen[..<range.lowerBound].suffix(200))
        suffix = String(screen[range.upperBound...].prefix(200))
    }
    return CaptureContext(
        quote: quote, prefix: prefix, suffix: suffix, appBundleID: "com.mitchellh.ghostty",
        appName: "Ghostty", windowTitle: title, documentURL: "file://\(cwd)/")
}

@Test func terminalSelectionBecomesAMessageHighlightAndResolves() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-a", cwd: "/tmp/project-a", title: "Highlight anything app concept", messages: sampleMessages)
    try fake.addSession(
        id: "sess-b", cwd: "/tmp/project-b", title: "Check gh connection",
        messages: [("user", "is gh connected"), ("assistant", "Yes, the GitHub CLI is signed in and working on this machine.")])
    let registry = AdapterRegistry.standard(claudeHome: fake.home, codexHome: noCodex)
    let screen = renderForTerminal(sampleMessages[3].1, width: 90)
    let quote = "The highlight lives in your database, and whether it also shows up painted"
    let context = terminalContext(quote: quote, title: "◑ Highlight anything app concept | project-a", cwd: "/tmp/project-a", screen: screen)

    let highlight = try #require(registry.capture(context))
    #expect(highlight.adapterID == "claude-code")
    #expect(highlight.precision == .message)
    let locator = try JSONDecoder().decode(ClaudeLocator.self, from: Data(highlight.locator.utf8))
    #expect(locator.sessionID == "sess-a")
    #expect(locator.messageUUID == "sess-a-m3")

    guard case .transcript(let view) = registry.resolve(highlight) else {
        Issue.record("expected a transcript")
        return
    }
    let target = try #require(view.messages.first(where: { $0.highlight != nil }))
    let span = try #require(target.highlight)
    let marked = (target.text as NSString).substring(with: NSRange(location: span.start, length: span.end - span.start))
    #expect(marked == quote)
    #expect(view.resumeCommand == "claude --resume sess-a")
    #expect(view.livePID != nil)
}

@Test func toolOutputInAnIdentifiedWindowKeepsTheSessionButNoMessage() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-a", cwd: "/tmp/project-a", title: "Highlight anything app concept", messages: sampleMessages)
    // Another session happens to contain the selected text; it must not be chosen.
    try fake.addSession(
        id: "sess-b", cwd: "/tmp/project-b", title: "Other work",
        messages: [("assistant", "Build complete with zero warnings and all eleven vectors passing today.")])
    let registry = AdapterRegistry.standard(claudeHome: fake.home, codexHome: noCodex)
    let context = terminalContext(
        quote: "Build complete with zero warnings and all eleven vectors passing",
        title: "Highlight anything app concept", cwd: "/tmp/project-a")
    let highlight = try #require(registry.capture(context))
    #expect(highlight.adapterID == "claude-code")
    #expect(highlight.precision == .document)
    let locator = try JSONDecoder().decode(ClaudeLocator.self, from: Data(highlight.locator.utf8))
    #expect(locator.sessionID == "sess-a")
    #expect(locator.anchor == nil)
}

@Test func samePassageInTwoUnidentifiedSessionsFallsBackToGeneric() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    let shared = [("assistant", "Paste this exact paragraph into both chats so that neither one is unique.")]
    try fake.addSession(id: "sess-a", cwd: "/tmp/project-a", title: nil, messages: shared)
    try fake.addSession(id: "sess-b", cwd: "/tmp/project-a", title: nil, messages: shared)
    let registry = AdapterRegistry.standard(claudeHome: fake.home, codexHome: noCodex)
    let context = terminalContext(quote: "Paste this exact paragraph into both chats", title: "zsh", cwd: "/tmp/project-a")
    let highlight = try #require(registry.capture(context))
    #expect(highlight.adapterID == "generic")
    #expect(highlight.precision == .app)
}

@Test func browserSelectionResolvesToATextFragmentLink() throws {
    let registry = AdapterRegistry.standard(claudeHome: FileManager.default.temporaryDirectory.appendingPathComponent("none"), codexHome: noCodex)
    let context = CaptureContext(
        quote: "durable highlights, 100% return-to-spot", appBundleID: "com.apple.Safari", appName: "Safari",
        windowTitle: "Example", webURL: "https://example.com/page?x=1#intro")
    let highlight = try #require(registry.capture(context))
    #expect(highlight.adapterID == "browser")
    #expect(highlight.precision == .exact)
    guard case .openURL(let url, let bundleID) = registry.resolve(highlight) else {
        Issue.record("expected a URL")
        return
    }
    #expect(bundleID == "com.apple.Safari")
    #expect(url.absoluteString == "https://example.com/page?x=1#intro:~:text=durable%20highlights%2C%20100%25%20return%2Dto%2Dspot")
}

@Test func textFragmentForMultiParagraphQuoteUsesFirstAndLastWords() throws {
    let quote = "Alpha beta gamma delta epsilon zeta.\n\nEta theta iota kappa lambda mu."
    let url = try #require(BrowserAdapter.textFragmentURL(page: "https://example.com/a#:~:text=old", quote: quote))
    #expect(url.absoluteString == "https://example.com/a#:~:text=Alpha%20beta%20gamma%20delta%20epsilon,theta%20iota%20kappa%20lambda%20mu%2E")
}

@Test func otherAppsFallBackToDocumentOrApp() throws {
    let registry = AdapterRegistry.standard(claudeHome: FileManager.default.temporaryDirectory.appendingPathComponent("none"), codexHome: noCodex)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("hl-\(UUID().uuidString).txt")
    try "hello".write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: file) }
    let withFile = try #require(
        registry.capture(
            CaptureContext(quote: "hello", appBundleID: "com.apple.TextEdit", appName: "TextEdit", documentURL: file.absoluteString)))
    #expect(withFile.precision == .document)
    guard case .openFile(let opened, _) = registry.resolve(withFile) else {
        Issue.record("expected a file")
        return
    }
    #expect(opened.path == file.path)

    let bare = try #require(registry.capture(CaptureContext(quote: "hello", appBundleID: "com.apple.MobileSMS", appName: "Messages")))
    #expect(bare.precision == .app)
    guard case .activate(let bundleID) = registry.resolve(bare) else {
        Issue.record("expected activation")
        return
    }
    #expect(bundleID == "com.apple.MobileSMS")
    #expect(registry.capture(CaptureContext(quote: "  \n", appBundleID: "x", appName: "x")) == nil)
}

@Test func storeSavesSearchesAndDeletes() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("hl-\(UUID().uuidString)/h.sqlite")
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    func make(_ quote: String, _ app: String, _ offset: Double) -> Highlight {
        Highlight(
            createdAt: Date(timeIntervalSince1970: 1_800_000_000 + offset), quote: quote, prefix: "before", suffix: "after",
            appBundleID: "b.\(app)", appName: app, windowTitle: "Window \(app)", url: nil, adapterID: "generic",
            adapterVersion: 1, precision: .app, locator: #"{"bundleID":"b"}"#)
    }
    let first = make("The quick brown fox", "Safari", 0)
    let second = make("jumps over the lazy dog's émigré", "Ghostty", 10)
    try store.insert(first)
    try store.insert(second)
    #expect(try store.recent().map(\.id) == [second.id, first.id])
    #expect(try store.search("quick").map(\.id) == [first.id])
    #expect(try store.search("laz").map(\.id) == [second.id])
    #expect(try store.search("ghostty").map(\.id) == [second.id])
    #expect(try store.search("fox dog").isEmpty)
    #expect(try store.get(String(first.id.prefix(8))) == first)
    try store.delete(first.id)
    #expect(try store.search("quick").isEmpty)
    #expect(try HighlightStore(path: path).recent() == [second])
}

@Test func aRenamedSessionKeepsItsNameWhenAnAITitleFollows() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("hl-title-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: path) }
    let lines = [
        #"{"type":"custom-title","customTitle":"My chosen name","sessionId":"s"}"#,
        #"{"type":"user","uuid":"u1","cwd":"/tmp","message":{"role":"user","content":"hello there"}}"#,
        #"{"type":"ai-title","aiTitle":"Generated name","sessionId":"s"}"#,
    ]
    try lines.joined(separator: "\n").write(to: path, atomically: true, encoding: .utf8)
    #expect(ClaudeTranscript.title(of: path) == "My chosen name")
    #expect(try ClaudeTranscript.read(path).title == "My chosen name")
}

@Test func aShortQuoteAcrossParagraphsLinksByItsFirstAndLastWords() throws {
    let url = try #require(BrowserAdapter.textFragmentURL(page: "https://example.com/a", quote: "Results\nRevenue grew"))
    #expect(url.absoluteString == "https://example.com/a#:~:text=Results,grew")
    let two = try #require(BrowserAdapter.textFragmentURL(page: "https://example.com/a", quote: "Results\n\nRevenue"))
    #expect(two.absoluteString == "https://example.com/a#:~:text=Results,Revenue")
}

@Test func searchFindsAWordInsideUnspacedText() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("hl-\(UUID().uuidString)/h.sqlite")
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    func make(_ quote: String, _ offset: Double) -> Highlight {
        Highlight(
            createdAt: Date(timeIntervalSince1970: 1_800_000_000 + offset), quote: quote, prefix: "", suffix: "",
            appBundleID: "b.app", appName: "App", windowTitle: "Window", url: nil, adapterID: "generic",
            adapterVersion: 1, precision: .app, locator: #"{"bundleID":"b"}"#)
    }
    let japanese = make("会議は金曜日に移動しました", 0)
    let english = make("The budget review moved", 10)
    try store.insert(japanese)
    try store.insert(english)
    #expect(try store.search("金曜日").map(\.id) == [japanese.id])
    #expect(try store.search("budget rev").map(\.id) == [english.id])
    #expect(try store.search("金曜日 budget").isEmpty)
}

@Test func aFailedUpdateKeepsTheSavedHighlight() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("hl-\(UUID().uuidString)/h.sqlite")
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    let saved = Highlight(
        createdAt: Date(timeIntervalSince1970: 1_800_000_000), quote: "kept", prefix: "", suffix: "",
        appBundleID: "b.app", appName: "App", windowTitle: "Window", url: nil, adapterID: "generic",
        adapterVersion: 1, precision: .app, locator: #"{"bundleID":"b"}"#)
    try store.insert(saved)
    // Make the next write fail the way a full disk or a locked file would, after the delete.
    let setup = Process()
    setup.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    setup.arguments = [
        path.path, "CREATE TRIGGER refuse BEFORE INSERT ON highlights WHEN new.quote = 'grown' BEGIN SELECT RAISE(ABORT, 'refused'); END;",
    ]
    try setup.run()
    setup.waitUntilExit()
    var grown = saved
    grown.quote = "grown"
    #expect(throws: (any Error).self) { try store.update(grown) }
    #expect(try store.get(saved.id) == saved)
}

@Test func sessionsFromAnotherFolderWithTheSameSlugAreNotCandidates() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    // "/tmp/my.app" and "/tmp/my-app" share one project folder name.
    try fake.addSession(id: "dotted", cwd: "/tmp/my.app", title: "Dotted work", messages: sampleMessages, live: false)
    try fake.addSession(id: "dashed", cwd: "/tmp/my-app", title: "Dashed work", messages: sampleMessages, live: false)
    let index = ClaudeSessionIndex(home: fake.home)
    let found = index.candidates(workingDirectory: "file:///tmp/my-app/")
    #expect(found.map(\.sessionID) == ["dashed"])
}

@Test func searchKeepsWordRulesForSpacedText() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("hl-\(UUID().uuidString)/h.sqlite")
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    let english = Highlight(
        createdAt: Date(timeIntervalSince1970: 1_800_000_000), quote: "The budget review moved", prefix: "", suffix: "",
        appBundleID: "b.app", appName: "App", windowTitle: "Window", url: nil, adapterID: "generic",
        adapterVersion: 1, precision: .app, locator: #"{"bundleID":"b"}"#)
    try store.insert(english)
    #expect(try store.search("view").isEmpty)
    #expect(try store.search("revi").map(\.id) == [english.id])
}

@Test func aPunctuationOnlyWebSelectionIsPageLevel() throws {
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    let highlight = try #require(
        registry.capture(
            CaptureContext(
                quote: "),", prefix: "Some apps report nothing (none at all", suffix: " so we fall back.", appBundleID: "com.apple.Safari",
                appName: "Safari", windowTitle: "Notes", webURL: "https://example.com/notes")))
    #expect(highlight.adapterID == "browser")
    #expect(highlight.precision == .document)
    guard case .openURL(let url, _) = registry.resolve(highlight) else {
        Issue.record("expected a link")
        return
    }
    #expect(url.absoluteString == "https://example.com/notes")
}

@Test func anOldHighlightBeyondTheNewest5000CanStillBeRemoved() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("hl-\(UUID().uuidString)/h.sqlite")
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    func capture(_ index: Int, at time: Date) throws -> Highlight {
        var context = CaptureContext(quote: "usual place", appBundleID: MessagesAdapter.bundleID, appName: "Messages", windowTitle: "Sam")
        context.fragments = ["Are we still on?", "Yes, see you at the usual place at noon", "ok"]
        context.fragmentIndex = 1
        context.capturedAt = time
        return try #require(registry.capture(context))
    }
    let old = try capture(1, at: Date(timeIntervalSince1970: 1_700_000_000))
    try store.insert(old)
    // 5000 newer highlights from another app.
    let fill = Process()
    fill.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    fill.arguments = [
        path.path,
        """
        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 5000)
        INSERT INTO highlights SELECT 'fill-' || i, 1800000000 + i, 'q', '', '', 'b.other', 'Other', 'W', NULL,
          'generic', 1, 'app', '{}' FROM n;
        """,
    ]
    try fill.run()
    fill.waitUntilExit()
    let again = try capture(2, at: Date(timeIntervalSince1970: 1_900_000_000))
    #expect(try store.record(again, using: registry) == .removed(old))
}

@Test func aPunctuationOnlyWebHighlightIsRemovedBySelectingItAgain() throws {
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    func capture() throws -> Highlight {
        try #require(
            registry.capture(
                CaptureContext(
                    quote: "),", prefix: "Some apps report nothing (none at all", suffix: " so we fall back.", appBundleID: "com.apple.Safari",
                    appName: "Safari", windowTitle: "Notes", webURL: "https://example.com/notes")))
    }
    let saved = try capture()
    #expect(registry.reconcile(try capture(), existing: [saved]) == .removed(saved))
}

/// QA (review): the quick title lookup read only the last 512 KB, so a name the user gave a
/// session early on was lost once the file grew, and a later generated title was used instead.
@Test func aNameGivenEarlyIsKeptAfterTheSessionFileGrows() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("hl-title-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }
    var lines = [#"{"type":"custom-title","customTitle":"My chosen name","sessionId":"s"}"#]
    let filler = #"{"type":"user","uuid":"u","message":{"role":"user","content":"\#(String(repeating: "x", count: 1000))"}}"#
    lines += Array(repeating: filler, count: 700)  // about 700 KB
    lines.append(#"{"type":"ai-title","aiTitle":"Generated","sessionId":"s"}"#)
    try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    #expect(ClaudeTranscript.title(of: file) == "My chosen name")
    #expect(try ClaudeTranscript.read(file).title == "My chosen name")
}

/// QA (review): Claude Code names a project's folder by replacing every non-alphanumeric UTF-16
/// unit of its path with "-" (JavaScript strings are UTF-16), so an emoji becomes "--". Counting
/// per Unicode character gave "-", and that folder's sessions were never found.
@Test func projectFolderNamesFollowClaudeCodesUTF16Rule() {
    #expect(ClaudeSessionIndex.slug("/Users/me/Programs") == "-Users-me-Programs")
    #expect(ClaudeSessionIndex.slug("/a🚀b") == "-a--b")
    #expect(ClaudeSessionIndex.slug("/café") == "-caf-")
}

/// QA (final review): a rename was lost once later output pushed it out of the part of the file
/// read for titles, because the full-file scan was remembered from before the rename.
@Test func aRenamePushedOutByLaterOutputIsStillUsed() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("hl-title-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }
    let filler = #"{"type":"user","uuid":"u","message":{"role":"user","content":"\#(String(repeating: "x", count: 1000))"}}"#
    func append(_ lines: [String]) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(("\n" + lines.joined(separator: "\n")).utf8))
        try handle.close()
    }
    try ([#"{"type":"custom-title","customTitle":"Old name","sessionId":"s"}"#] + Array(repeating: filler, count: 700))
        .joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    #expect(ClaudeTranscript.title(of: file) == "Old name")
    try append([#"{"type":"custom-title","customTitle":"New name","sessionId":"s"}"#])
    #expect(ClaudeTranscript.title(of: file) == "New name")
    try append(Array(repeating: filler, count: 700))  // pushes the rename out of the tail
    #expect(ClaudeTranscript.title(of: file) == "New name")
}
