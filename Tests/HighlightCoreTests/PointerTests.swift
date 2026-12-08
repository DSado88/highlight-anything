import Foundation
import Testing

@testable import HighlightCore

// Pointers: marks an agent puts on screen to show the user something. They carry a colour
// and a short note, belong to the agent rather than the user, and expire.

private func tempStorePath() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("hl-\(UUID().uuidString)/h.sqlite")
}

private func mark(_ quote: String, author: Author, color: MarkColor = .yellow, expires: Date? = nil, offset: Double = 0) -> Highlight {
    var highlight = Highlight(
        createdAt: Date(timeIntervalSince1970: 1_800_000_000 + offset), quote: quote, prefix: "", suffix: "",
        appBundleID: "com.example.app", appName: "Example", windowTitle: "Window", url: nil, adapterID: "generic",
        adapterVersion: 1, precision: .app, locator: #"{"bundleID":"com.example.app"}"#)
    highlight.author = author
    highlight.color = color
    highlight.expiresAt = expires
    return highlight
}

@Test func pointerFieldsAreSavedAndReadBack() throws {
    let path = tempStorePath()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    var pointer = mark("look here", author: .agent, color: .red, expires: Date(timeIntervalSince1970: 1_900_000_000))
    pointer.note = "This is the risky line"
    pointer.label = "2"
    try HighlightStore(path: path).insert(pointer)
    let read = try #require(try HighlightStore(path: path).get(pointer.id))
    #expect(read == pointer)
    #expect(read.color == .red && read.author == .agent && read.note == "This is the risky line" && read.label == "2")
}

@Test func aDatabaseFromBeforePointersIsUpgradedInPlace() throws {
    let path = tempStorePath()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
    // The table exactly as the first version created it, with one saved highlight.
    let setup = Process()
    setup.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    setup.arguments = [
        path.path,
        """
        CREATE TABLE highlights(
          id TEXT PRIMARY KEY, created_at REAL NOT NULL, quote TEXT NOT NULL,
          prefix TEXT NOT NULL, suffix TEXT NOT NULL, app_bundle_id TEXT NOT NULL,
          app_name TEXT NOT NULL, window_title TEXT NOT NULL, url TEXT,
          adapter_id TEXT NOT NULL, adapter_version INTEGER NOT NULL,
          precision TEXT NOT NULL, locator TEXT NOT NULL);
        INSERT INTO highlights VALUES ('OLD-1', 1800000000, 'kept from before', '', '', 'b', 'App', 'W', NULL, 'generic', 1, 'app', '{}');
        """,
    ]
    try setup.run()
    setup.waitUntilExit()
    let store = try HighlightStore(path: path)
    let old = try #require(try store.get("OLD-1"))
    #expect(old.quote == "kept from before")
    #expect(old.author == .you && old.color == .yellow && old.note == nil && old.expiresAt == nil)
    // And new rows with every field can now be written to it.
    let pointer = mark("new", author: .agent, color: .green)
    try store.insert(pointer)
    #expect(try store.get(pointer.id) == pointer)
    #expect(try store.search("kept").map(\.id) == ["OLD-1"])
}

@Test func expiredPointersAreRemovedAndNothingElseIs() throws {
    let path = tempStorePath()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    let now = Date(timeIntervalSince1970: 1_850_000_000)
    let stale = mark("stale", author: .agent, expires: now.addingTimeInterval(-1))
    let live = mark("live", author: .agent, expires: now.addingTimeInterval(60))
    let keep = mark("kept", author: .agent)
    let yours = mark("yours", author: .you)
    for highlight in [stale, live, keep, yours] { try store.insert(highlight) }
    #expect(try store.purgeExpired(now: now) == 1)
    #expect(Set(try store.recent().map(\.quote)) == ["live", "kept", "yours"])
}

@Test func clearingTheAgentsMarksLeavesYoursAlone() throws {
    let path = tempStorePath()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    try store.insert(mark("one", author: .agent))
    try store.insert(mark("two", author: .agent, offset: 1))
    try store.insert(mark("yours", author: .you, offset: 2))
    #expect(try store.deleteAll(by: .agent) == 2)
    #expect(try store.recent().map(\.quote) == ["yours"])
}

@Test func yourHotkeyNeverEditsOrRemovesTheAgentsMarks() throws {
    let path = tempStorePath()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    let registry = AdapterRegistry.standard(
        claudeHome: FileManager.default.temporaryDirectory.appendingPathComponent("hl-no-claude"), messagesDatabase: nil, codexHome: noCodex)
    func capture(_ quote: String) throws -> Highlight {
        try #require(
            registry.capture(CaptureContext(quote: quote, appBundleID: "com.apple.Safari", appName: "Safari", webURL: "https://example.com/a")))
    }
    var pointer = try capture("logged forty-two ships that winter")
    // A whole-second time, so the comparison below is not thrown by rounding in the stored time.
    pointer.createdAt = Date(timeIntervalSince1970: 1_800_000_000)
    pointer.author = .agent
    pointer.color = .blue
    try store.insert(pointer)
    // The same words selected by you are a highlight of your own, not a removal of the agent's.
    let outcome = try store.record(try capture("forty-two ships"), using: registry)
    guard case .added(let yours) = outcome else {
        Issue.record("expected a new highlight, got \(outcome)")
        return
    }
    #expect(yours.author == .you)
    let kept = try store.get(pointer.id)
    #expect(kept == pointer, "\(String(describing: kept)) vs \(pointer)")
}

@Test func colourNamesAreAFixedPalette() {
    #expect(MarkColor(name: "Red") == .red)
    #expect(MarkColor(name: "purple") == .purple)
    #expect(MarkColor(name: "magenta") == nil)
    #expect(MarkColor.allCases.count == 6)
}

// Pointers by text alone, set up before the text is on screen.

private func registryForPointers() -> AdapterRegistry {
    AdapterRegistry.standard(
        claudeHome: FileManager.default.temporaryDirectory.appendingPathComponent("hl-no-claude"), messagesDatabase: nil, codexHome: noCodex)
}

@Test func aPointerWaitsForItsTextAndPaintsItWhereverItWraps() throws {
    let pointer = try #require(
        ScreenTextAdapter.pointer(
            quote: "the risky part is the database migration", bundleID: "com.mitchellh.ghostty", appName: "Ghostty",
            windowTitle: "Highlight anything app concept", processID: nil))
    let registry = registryForPointers()
    func window(_ text: String, title: String = "◑ Highlight anything app concept") -> WindowSnapshot {
        WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: title, fragments: [text])
    }
    // Before the reply is written there is nothing to paint.
    #expect(registry.paintMatches([pointer], in: window("❯ what is risky?\n\n✻ Thinking…")).isEmpty)
    // Once it is, the passage is found even though the terminal wrapped and bolded it.
    let reply = "❯ what is risky?\n\n⏺ In short, the risky part is the\n  **database migration**, because it runs once."
    let match = try #require(registry.paintMatches([pointer], in: window(reply)).first)
    let painted = (reply as NSString).substring(with: NSRange(location: match.range.start, length: match.range.end - match.range.start))
    #expect(painted.hasPrefix("the risky part is the") && painted.hasSuffix("database migration"))
    // Another window, or the same words twice, paints nothing.
    #expect(registry.paintMatches([pointer], in: window(reply, title: "Check gh connection")).isEmpty)
    #expect(registry.paintMatches([pointer], in: window(reply + "\n" + reply)).isEmpty)
}

@Test func aPointerByTextAloneMustBeLongEnoughToBeDistinctive() {
    #expect(ScreenTextAdapter.pointer(quote: "the cache", bundleID: "b", appName: "A", windowTitle: "W", processID: nil) == nil)
    #expect(
        ScreenTextAdapter.pointer(quote: "the cache is rebuilt on every launch", bundleID: "b", appName: "A", windowTitle: "W", processID: nil) != nil
    )
    #expect(
        ScreenTextAdapter.pointer(quote: "the cache is rebuilt on every launch", bundleID: "b", appName: "A", windowTitle: "", processID: nil) == nil)
}

@Test func theTerminalOfAnAgentIsFoundThroughItsParents() {
    // The test runner may have no terminal of its own; whatever is found must have a grid.
    if let pid = TerminalGrid.terminalAncestor(of: getpid()) {
        #expect(TerminalGrid.read(processID: pid) != nil)
    }
    #expect(TerminalGrid.terminalAncestor(of: 999_999) == nil)
}

/// QA: `hl show` without --title passes an empty title, and "abc".contains("") is false in
/// Foundation, so no terminal window ever matched.
@Test func noTitleMeansAnyWindowWhenFindingTerminalText() throws {
    let screens = [
        ScreenCapture.TerminalScreen(
            appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", title: "one", documentURL: nil, text: "alpha beta gamma delta"),
        ScreenCapture.TerminalScreen(
            appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", title: "two", documentURL: nil, text: "epsilon zeta eta theta"),
    ]
    let context = try #require(ScreenCapture.TerminalScreen.captureContext(in: screens, titleContaining: "", quote: "zeta eta"))
    #expect(context.windowTitle == "two")
    #expect(ScreenCapture.TerminalScreen.captureContext(in: screens, titleContaining: "one", quote: "zeta eta") == nil)
}

/// QA (BUGHUNT finding): recolouring or resizing a highlight that was deleted meanwhile put it back.
@Test func updatingADeletedHighlightDoesNotBringItBack() throws {
    let path = tempStorePath()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    var highlight = mark("gone", author: .you)
    try store.insert(highlight)
    try store.delete(highlight.id)
    highlight.color = .red
    #expect(try store.update(highlight) == false)
    #expect(try store.recent().isEmpty)
    // An existing one is still replaced.
    var kept = mark("kept", author: .you, offset: 5)
    try store.insert(kept)
    kept.color = .green
    #expect(try store.update(kept) == true)
    #expect(try store.get(kept.id)?.color == .green)
}

/// QA: the menu list filtered to your highlights after taking the newest N, so the agent's marks
/// could push every one of yours out of the list.
@Test func yourListIsNotCrowdedOutByTheAgentsMarks() throws {
    let path = tempStorePath()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    try store.insert(mark("yours from earlier", author: .you, offset: 0))
    for index in 1...3 { try store.insert(mark("agent mark \(index)", author: .agent, offset: Double(index))) }
    #expect(try store.recent(limit: 2, author: .you).map(\.quote) == ["yours from earlier"])
    #expect(try store.search("", limit: 2, author: .you).map(\.quote) == ["yours from earlier"])
    #expect(try store.search("earlier", limit: 2, author: .you).map(\.quote) == ["yours from earlier"])
    #expect(try store.search("mark", limit: 5, author: .you).isEmpty)
    #expect(try store.recent(limit: 2).count == 2)
}

/// QA: which terminal titles mean an agent is working. Taken from real window titles on this Mac:
/// Claude Code holds ◐ (not a ticking spinner) the whole time it works and shows ✳ when idle;
/// Codex shows a braille spinner while working and nothing when idle.
@Test func agentWorkIsReadFromTheTitleGlyph() {
    for working in ["◐ Highlight anything app concept", "◑ Gloss chat", "⠧ Check gh connection | bala-hub", "✻ Thinking"] {
        #expect(TerminalAdapter.showsAgentWork(working), "\(working)")
    }
    for idle in ["✳ LMAD projections chat", "Check gh connection | bala-hub", "documents for firsttrust", "", "zsh", "~/Programs"] {
        #expect(!TerminalAdapter.showsAgentWork(idle), "\(idle)")
    }
}

/// QA: a highlight saved from a working agent's terminal kept the status glyph in its window
/// title, so the list showed "◐ Highlight anything…" or "⠧ Check gh…" forever after.
@Test func savedTerminalTitlesDropTheAgentStatusGlyph() throws {
    let registry = AdapterRegistry.standard(
        claudeHome: FileManager.default.temporaryDirectory.appendingPathComponent("hl-no-claude"), messagesDatabase: nil, codexHome: noCodex)
    for (title, expected) in [
        ("◐ Highlight anything app concept", "Highlight anything app concept"),
        ("✳ LMAD projections chat", "LMAD projections chat"),
        ("⠧ Check gh connection | bala-hub", "Check gh connection | bala-hub"),
        ("documents for firsttrust", "documents for firsttrust"),
    ] {
        let highlight = try #require(
            registry.capture(
                CaptureContext(
                    quote: "some selected words", appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: title)))
        #expect(highlight.windowTitle == expected)
    }
    // Other apps' titles are left as they are.
    let mail = try #require(
        registry.capture(CaptureContext(quote: "words", appBundleID: "com.apple.mail", appName: "Mail", windowTitle: "✳ Starred")))
    #expect(mail.windowTitle == "✳ Starred")
}

/// QA: a pointer placed on text in one terminal was also painted in any other window with the same
/// title (every plain shell is "zsh") that happened to show the same words.
@Test func aPointerOnScreenTextStaysInTheWindowItWasPlacedIn() throws {
    var pointer = try #require(
        ScreenTextAdapter.pointer(
            quote: "error: build failed with three warnings", bundleID: "com.mitchellh.ghostty", appName: "Ghostty",
            windowTitle: "zsh", processID: nil, windowID: 4242))
    let registry = registryForPointers()
    let screen = "$ make\nerror: build failed with three warnings\n$ "
    var here = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "zsh", fragments: [screen])
    here.windowID = 4242
    var there = here
    there.windowID = 5151
    #expect(registry.paintMatches([pointer], in: here).count == 1)
    #expect(registry.paintMatches([pointer], in: there).isEmpty)
    // A pending pointer, made before its window is known, still goes by title alone.
    pointer = try #require(
        ScreenTextAdapter.pointer(
            quote: "error: build failed with three warnings", bundleID: "com.mitchellh.ghostty", appName: "Ghostty",
            windowTitle: "zsh", processID: nil))
    #expect(registry.paintMatches([pointer], in: there).count == 1)
}

/// QA (review): a pointer pinned to its window still required the window's title to match, so it
/// vanished when the title changed (a shell showing its current command, a session renamed).
@Test func aPointerPinnedToItsWindowSurvivesATitleChange() throws {
    let pointer = try #require(
        ScreenTextAdapter.pointer(
            quote: "error: build failed with three warnings", bundleID: "com.mitchellh.ghostty", appName: "Ghostty",
            windowTitle: "zsh", processID: nil, windowID: 4242))
    let registry = registryForPointers()
    var renamed = WindowSnapshot(
        appBundleID: "com.mitchellh.ghostty", title: "make test", fragments: ["$ make\nerror: build failed with three warnings\n$ "])
    renamed.windowID = 4242
    #expect(registry.paintMatches([pointer], in: renamed).count == 1)
    #expect(registry.couldAppear([pointer], inWindowTitled: "make test", documentURL: nil))
}

/// QA (review #5): the app saves from a background thread (a hotkey capture) while the main thread
/// recolours or deletes. The savepoint statements were not under the store's lock, so two writes
/// could interleave on one connection and one could undo or commit the other's half-done work.
@Test func concurrentWritesToOneStoreDoNotInterfere() async throws {
    let path = tempStorePath()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    var seeds: [Highlight] = []
    for index in 0..<40 {
        let highlight = mark("seed \(index)", author: .you, offset: Double(index))
        try store.insert(highlight)
        seeds.append(highlight)
    }
    let failures = await withTaskGroup(of: Int.self) { group -> Int in
        for (index, seed) in seeds.enumerated() {
            group.addTask {
                do {
                    var changed = seed
                    changed.color = index.isMultiple(of: 2) ? .red : .blue
                    for _ in 0..<20 { _ = try store.update(changed) }
                    return 0
                } catch { return 1 }
            }
        }
        return await group.reduce(0, +)
    }
    #expect(failures == 0)
    let all = try store.recent(limit: 100)
    #expect(all.count == 40)
    #expect(Set(all.map(\.id)) == Set(seeds.map(\.id)))
}
