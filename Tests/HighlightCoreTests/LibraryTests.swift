import Foundation
import SQLite3
import Testing

@testable import HighlightCore

private func temporaryStorePath() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("hl-library-\(UUID().uuidString)/h.sqlite")
}

private func make(_ quote: String, app: String = "Safari", at seconds: Double = 0) -> Highlight {
    Highlight(
        createdAt: Date(timeIntervalSince1970: 1_800_000_000 + seconds), quote: quote, prefix: "", suffix: "",
        appBundleID: "b.\(app)", appName: app, windowTitle: "Window", url: nil, adapterID: "generic",
        adapterVersion: 1, precision: .app, locator: "{}")
}

// MARK: Notes

@Test func aNoteIsSavedTrimmedAndAnEmptyOneClearsIt() throws {
    let path = temporaryStorePath()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    let highlight = make("The quick brown fox")
    try store.insert(highlight)
    #expect(try store.setNote("  remember this for the memo \n", of: highlight.id))
    #expect(try store.get(highlight.id)?.note == "remember this for the memo")
    #expect(try store.setNote("   ", of: highlight.id))
    #expect(try store.get(highlight.id)?.note == nil)
}

@Test func aNoteOnAHighlightThatWasDeletedDoesNotBringItBack() throws {
    let path = temporaryStorePath()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    let highlight = make("The quick brown fox")
    try store.insert(highlight)
    try store.delete(highlight.id)
    #expect(try !store.setNote("too late", of: highlight.id))
    #expect(try store.recent().isEmpty)
}

@Test func aNoteChangesNothingElseAboutTheHighlight() throws {
    let path = temporaryStorePath()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    var highlight = make("The quick brown fox")
    highlight.color = .purple
    try store.insert(highlight)
    try store.setNote("a thought", of: highlight.id)
    var expected = highlight
    expected.note = "a thought"
    #expect(try store.get(highlight.id) == expected)
}

@Test func highlightsAreFoundByTheWordsOfTheirNotes() throws {
    let path = temporaryStorePath()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try HighlightStore(path: path)
    let fox = make("The quick brown fox")
    let dog = make("jumps over the lazy dog", at: 10)
    try store.insert(fox)
    try store.insert(dog)
    try store.setNote("budget question for Tuesday", of: fox.id)
    #expect(try store.search("budget").map(\.id) == [fox.id])
    #expect(try store.search("tues").map(\.id) == [fox.id])
    // A note rewritten no longer matches its old words.
    try store.setNote("ask about hiring", of: fox.id)
    #expect(try store.search("budget").isEmpty)
    #expect(try store.search("hiring").map(\.id) == [fox.id])
    // Deleting still keeps the index right.
    try store.delete(fox.id)
    #expect(try store.search("hiring").isEmpty)
}

@Test func aDatabaseFromBeforeNotesWereSearchableKeepsEveryHighlightAndFindsNotes() throws {
    let path = temporaryStorePath()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
    // The database exactly as the previous version made it, with one highlight carrying a note.
    var db: OpaquePointer?
    #expect(sqlite3_open(path.path, &db) == SQLITE_OK)
    let old = """
        CREATE TABLE highlights(
          id TEXT PRIMARY KEY, created_at REAL NOT NULL, quote TEXT NOT NULL,
          prefix TEXT NOT NULL, suffix TEXT NOT NULL, app_bundle_id TEXT NOT NULL,
          app_name TEXT NOT NULL, window_title TEXT NOT NULL, url TEXT,
          adapter_id TEXT NOT NULL, adapter_version INTEGER NOT NULL,
          precision TEXT NOT NULL, locator TEXT NOT NULL,
          color TEXT NOT NULL DEFAULT 'yellow', author TEXT NOT NULL DEFAULT 'you',
          note TEXT, label TEXT, expires_at REAL);
        CREATE VIRTUAL TABLE highlights_fts USING fts5(
          quote, app_name, window_title, url, content='highlights', content_rowid='rowid');
        CREATE TRIGGER highlights_ai AFTER INSERT ON highlights BEGIN
          INSERT INTO highlights_fts(rowid, quote, app_name, window_title, url)
          VALUES (new.rowid, new.quote, new.app_name, new.window_title, new.url);
        END;
        CREATE TRIGGER highlights_ad AFTER DELETE ON highlights BEGIN
          INSERT INTO highlights_fts(highlights_fts, rowid, quote, app_name, window_title, url)
          VALUES ('delete', old.rowid, old.quote, old.app_name, old.window_title, old.url);
        END;
        INSERT INTO highlights VALUES ('old-1', 1800000000, 'The quick brown fox', '', '', 'b.Safari', 'Safari',
          'Window', NULL, 'generic', 1, 'app', '{}', 'yellow', 'you', 'pricing idea', NULL, NULL);
        INSERT INTO highlights VALUES ('old-2', 1800000010, 'jumps over the lazy dog', '', '', 'b.Safari', 'Safari',
          'Window', NULL, 'generic', 1, 'app', '{}', 'yellow', 'you', NULL, NULL, NULL);
        """
    #expect(sqlite3_exec(db, old, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)

    let store = try HighlightStore(path: path)
    #expect(try store.recent().map(\.id) == ["old-2", "old-1"])
    #expect(try store.search("pricing").map(\.id) == ["old-1"])
    #expect(try store.search("lazy").map(\.id) == ["old-2"])
    // Opening it again changes nothing more.
    #expect(try HighlightStore(path: path).search("pricing").map(\.id) == ["old-1"])
}

// MARK: The library's shelves

@Test func highlightsAreShelvedByDayNewestFirst() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 15)))
    func at(_ day: Int, _ hour: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))! }
    var a = make("a"), b = make("b"), c = make("c"), d = make("d"), e = make("e")
    a.createdAt = at(6, 9)
    b.createdAt = at(6, 14)
    c.createdAt = at(5, 20)
    d.createdAt = at(2, 10)
    e.createdAt = calendar.date(from: DateComponents(year: 2026, month: 10, day: 3, hour: 10))!
    let shelves = LibraryShelf.byDay([a, c, e, b, d], now: now, calendar: calendar)
    #expect(shelves.map(\.title) == ["Today", "Yesterday", "Earlier this week", "October 2026"])
    #expect(shelves[0].highlights.map(\.quote) == ["b", "a"])
    #expect(shelves.flatMap(\.highlights).count == 5)
}

@Test func highlightsAreShelvedByAppBiggestShelfFirst() {
    let shelves = LibraryShelf.byApp([
        make("1", app: "Messages"), make("2", app: "Ghostty", at: 5), make("3", app: "Messages", at: 9),
        make("4", app: "Outlook"),
    ])
    #expect(shelves.map(\.title) == ["Messages", "Ghostty", "Outlook"])
    #expect(shelves[0].highlights.map(\.quote) == ["3", "1"])
}
