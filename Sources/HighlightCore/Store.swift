import Foundation
import SQLite3

public struct StoreError: Error, CustomStringConvertible {
    public var description: String
}

/// Highlights in one SQLite file, with full-text search over quote, app and window title.
public final class HighlightStore: @unchecked Sendable {
    private var db: OpaquePointer?
    /// One connection is shared by the app's threads. Every statement, and every transaction as a
    /// whole, runs under this lock; it is recursive so a transaction can run statements inside it.
    private let lock = NSRecursiveLock()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public static var defaultURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("HighlightAnything/highlights.sqlite")
    }

    public init(path: URL = HighlightStore.defaultURL) throws {
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(path.path, &db) == SQLITE_OK else {
            throw StoreError(description: "Could not open \(path.path): \(message)")
        }
        try run("PRAGMA journal_mode=WAL")
        try run("PRAGMA busy_timeout=3000")
        try run(
            """
            CREATE TABLE IF NOT EXISTS highlights(
              id TEXT PRIMARY KEY, created_at REAL NOT NULL, quote TEXT NOT NULL,
              prefix TEXT NOT NULL, suffix TEXT NOT NULL, app_bundle_id TEXT NOT NULL,
              app_name TEXT NOT NULL, window_title TEXT NOT NULL, url TEXT,
              adapter_id TEXT NOT NULL, adapter_version INTEGER NOT NULL,
              precision TEXT NOT NULL, locator TEXT NOT NULL,
              color TEXT NOT NULL DEFAULT 'yellow', author TEXT NOT NULL DEFAULT 'you',
              note TEXT, label TEXT, expires_at REAL)
            """)
        // A database made before these columns existed gets them added, keeping every row.
        let existing = Set(try columnNames("highlights"))
        for (name, definition) in [
            ("color", "TEXT NOT NULL DEFAULT 'yellow'"), ("author", "TEXT NOT NULL DEFAULT 'you'"),
            ("note", "TEXT"), ("label", "TEXT"), ("expires_at", "REAL"),
        ] where !existing.contains(name) {
            // The app and the command-line tool can both open an old database at the same moment;
            // whichever adds a column second gets "duplicate column", which is fine.
            try? run("ALTER TABLE highlights ADD COLUMN \(name) \(definition)")
        }
        let upgraded = Set(try columnNames("highlights"))
        guard ["color", "author", "note", "label", "expires_at"].allSatisfy(upgraded.contains) else {
            throw StoreError(description: "Could not add the new columns to \(path.path): \(message)")
        }
        try prepareSearchIndex()
    }

    /// The search index covers the quote, app, window title, address and note. An index made by an
    /// earlier version (no note) is rebuilt from the rows, which are never touched. All in one
    /// write, so the app and the command-line tool opening the same database at once cannot both do it.
    private func prepareSearchIndex() throws {
        let wanted = ["quote", "app_name", "window_title", "url", "note"]
        if try tableExists("highlights_fts"), try columnNames("highlights_fts") == wanted, try tableExists("highlights_au") { return }
        try run("BEGIN IMMEDIATE")
        do {
            if try !(tableExists("highlights_fts") && columnNames("highlights_fts") == wanted && tableExists("highlights_au")) {
                for trigger in ["highlights_ai", "highlights_ad", "highlights_au"] { try run("DROP TRIGGER IF EXISTS \(trigger)") }
                try run("DROP TABLE IF EXISTS highlights_fts")
                try run(
                    """
                    CREATE VIRTUAL TABLE highlights_fts USING fts5(
                      quote, app_name, window_title, url, note, content='highlights', content_rowid='rowid')
                    """)
                let new = "new.rowid, new.quote, new.app_name, new.window_title, new.url, new.note"
                let old = "'delete', old.rowid, old.quote, old.app_name, old.window_title, old.url, old.note"
                let columns = "rowid, quote, app_name, window_title, url, note"
                try run(
                    """
                    CREATE TRIGGER highlights_ai AFTER INSERT ON highlights BEGIN
                      INSERT INTO highlights_fts(\(columns)) VALUES (\(new));
                    END
                    """)
                try run(
                    """
                    CREATE TRIGGER highlights_ad AFTER DELETE ON highlights BEGIN
                      INSERT INTO highlights_fts(highlights_fts, \(columns)) VALUES (\(old));
                    END
                    """)
                try run(
                    """
                    CREATE TRIGGER highlights_au AFTER UPDATE ON highlights BEGIN
                      INSERT INTO highlights_fts(highlights_fts, \(columns)) VALUES (\(old));
                      INSERT INTO highlights_fts(\(columns)) VALUES (\(new));
                    END
                    """)
                try run("INSERT INTO highlights_fts(highlights_fts) VALUES('rebuild')")
            }
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private func tableExists(_ name: String) throws -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE name = ?", -1, &statement, nil) == SQLITE_OK else {
            throw StoreError(description: message)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, name, -1, Self.transient)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    deinit { sqlite3_close(db) }

    private var message: String { String(cString: sqlite3_errmsg(db)) }

    private func run(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw StoreError(description: message)
        }
    }

    private func columnNames(_ table: String) throws -> [String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK else {
            throw StoreError(description: message)
        }
        defer { sqlite3_finalize(statement) }
        var names: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let name = sqlite3_column_text(statement, 1) { names.append(String(cString: name)) }
        }
        return names
    }

    /// Runs a statement that changes rows, and says how many it changed.
    private func execute(_ sql: String, _ values: [Any?]) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StoreError(description: message)
        }
        defer { sqlite3_finalize(statement) }
        bind(statement, values)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError(description: message) }
        return Int(sqlite3_changes(db))
    }

    private func bind(_ statement: OpaquePointer?, _ values: [Any?]) {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case let text as String: sqlite3_bind_text(statement, index, text, -1, Self.transient)
            case let number as Int: sqlite3_bind_int64(statement, index, Int64(number))
            case let number as Double: sqlite3_bind_double(statement, index, number)
            default: sqlite3_bind_null(statement, index)
            }
        }
    }

    private func query(_ sql: String, _ values: [Any?]) throws -> [Highlight] {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StoreError(description: message)
        }
        defer { sqlite3_finalize(statement) }
        bind(statement, values)
        var rows: [Highlight] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw StoreError(description: message) }
            guard sqlite3_column_count(statement) >= 18 else { continue }
            func text(_ column: Int32) -> String? {
                sqlite3_column_text(statement, column).map { String(cString: $0) }
            }
            var highlight = Highlight(
                id: text(0) ?? "", createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                quote: text(2) ?? "", prefix: text(3) ?? "", suffix: text(4) ?? "",
                appBundleID: text(5) ?? "", appName: text(6) ?? "", windowTitle: text(7) ?? "",
                url: text(8), adapterID: text(9) ?? "", adapterVersion: Int(sqlite3_column_int64(statement, 10)),
                precision: Precision(rawValue: text(11) ?? "") ?? .app, locator: text(12) ?? "{}")
            highlight.color = MarkColor(rawValue: text(13) ?? "") ?? .yellow
            highlight.author = Author(rawValue: text(14) ?? "") ?? .you
            highlight.note = text(15)
            highlight.label = text(16)
            if sqlite3_column_type(statement, 17) != SQLITE_NULL {
                highlight.expiresAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 17))
            }
            rows.append(highlight)
        }
        return rows
    }

    private static let columns =
        "h.id, h.created_at, h.quote, h.prefix, h.suffix, h.app_bundle_id, h.app_name, h.window_title, h.url, h.adapter_id, h.adapter_version, h.precision, h.locator, h.color, h.author, h.note, h.label, h.expires_at"

    public func insert(_ highlight: Highlight) throws {
        _ = try query(
            """
            INSERT INTO highlights (id, created_at, quote, prefix, suffix, app_bundle_id, app_name, window_title, url,
              adapter_id, adapter_version, precision, locator, color, author, note, label, expires_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """,
            [
                highlight.id, highlight.createdAt.timeIntervalSince1970, highlight.quote, highlight.prefix,
                highlight.suffix, highlight.appBundleID, highlight.appName, highlight.windowTitle,
                highlight.url, highlight.adapterID, highlight.adapterVersion, highlight.precision.rawValue,
                highlight.locator, highlight.color.rawValue, highlight.author.rawValue, highlight.note, highlight.label,
                highlight.expiresAt?.timeIntervalSince1970,
            ])
    }

    /// Removes highlights whose time is up. Returns how many went.
    @discardableResult
    public func purgeExpired(now: Date = Date()) throws -> Int {
        try execute("DELETE FROM highlights WHERE expires_at IS NOT NULL AND expires_at <= ?", [now.timeIntervalSince1970])
    }

    /// Removes every highlight one author made. Returns how many went.
    @discardableResult
    public func deleteAll(by author: Author) throws -> Int {
        try execute("DELETE FROM highlights WHERE author = ?", [author.rawValue])
    }

    /// Replaces a saved highlight with an edited version of itself.
    /// Replaces a saved highlight with an edited version of itself. Returns false, changing
    /// nothing, when it is no longer there: an edit must not bring back something deleted.
    @discardableResult
    public func update(_ highlight: Highlight) throws -> Bool {
        var replaced = false
        try transaction {
            guard try execute("DELETE FROM highlights WHERE id = ?", [highlight.id]) > 0 else { return }
            try insert(highlight)
            replaced = true
        }
        return replaced
    }

    /// Runs `body` as one write: if any step fails, nothing it did is kept.
    private func transaction(_ body: () throws -> Void) throws {
        // Held for the whole transaction: another thread's statements must not land inside it.
        lock.lock()
        defer { lock.unlock() }
        try run("SAVEPOINT store_write")
        do {
            try body()
            try run("RELEASE store_write")
        } catch {
            try? run("ROLLBACK TO store_write")
            try? run("RELEASE store_write")
            throw error
        }
    }

    /// Saves what a hotkey press amounted to: a new highlight, a grown one, or a removal.
    @discardableResult
    public func record(_ new: Highlight, using registry: AdapterRegistry) throws -> CaptureOutcome {
        // Only highlights from the same app, adapter and author can combine with it, however old
        // they are: your hotkey never edits or removes a mark the agent made.
        let neighbours = try query(
            "SELECT \(Self.columns) FROM highlights h WHERE h.app_bundle_id = ? AND h.adapter_id = ? AND h.author = ? ORDER BY h.created_at DESC",
            [new.appBundleID, new.adapterID, new.author.rawValue])
        let outcome = registry.reconcile(new, existing: neighbours)
        switch outcome {
        case .added(let highlight): try insert(highlight)
        case .extended(let highlight, let absorbed):
            try transaction {
                // If the one being grown was deleted meanwhile, the grown highlight is still what
                // the user asked for: keep it as a new one rather than saving nothing.
                if try !update(highlight) { try insert(highlight) }
                for id in absorbed { try delete(id) }
            }
        case .removed(let highlight): try delete(highlight.id)
        }
        return outcome
    }

    /// The newest highlights, optionally only one author's. The author is filtered before the
    /// limit, so one author's many marks cannot crowd the other's out.
    public func recent(limit: Int = 200, author: Author? = nil) throws -> [Highlight] {
        guard let author else {
            return try query("SELECT \(Self.columns) FROM highlights h ORDER BY h.created_at DESC LIMIT ?", [limit])
        }
        return try query(
            "SELECT \(Self.columns) FROM highlights h WHERE h.author = ? ORDER BY h.created_at DESC LIMIT ?", [author.rawValue, limit])
    }

    public func get(_ id: String) throws -> Highlight? {
        // Accept a unique prefix so short IDs from the command line work.
        let rows = try query(
            "SELECT \(Self.columns) FROM highlights h WHERE h.id = ? OR h.id LIKE ? LIMIT 2", [id, id + "%"])
        return rows.count == 1 ? rows[0] : rows.first(where: { $0.id == id })
    }

    /// Sets a highlight's note, trimmed; a blank one removes it. Changes nothing else, and returns
    /// false when the highlight is gone: a note must not bring back something deleted.
    @discardableResult
    public func setNote(_ note: String?, of id: String) throws -> Bool {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value: String? = (trimmed?.isEmpty ?? true) ? nil : trimmed
        return try execute("UPDATE highlights SET note = ? WHERE id = ?", [value, id]) > 0
    }

    public func delete(_ id: String) throws {
        _ = try query("DELETE FROM highlights WHERE id = ?", [id])
    }

    /// Every word must appear; the last word may be a prefix, so results narrow while typing.
    public func search(_ text: String, limit: Int = 200, author: Author? = nil) throws -> [Highlight] {
        let words = text.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
        guard !words.isEmpty else { return try recent(limit: limit, author: author) }
        // The tokenizer keeps an unspaced run (Chinese, Japanese) as one token, so a word inside
        // one is found by a plain substring test instead.
        // Spaced (ASCII) words keep the word-or-prefix rule.
        let fts = "h.rowid IN (SELECT rowid FROM highlights_fts WHERE highlights_fts MATCH ?)"
        let loose = """
            (\(fts) OR instr(h.quote, ?) > 0 OR instr(h.app_name, ?) > 0 OR instr(h.window_title, ?) > 0
             OR instr(IFNULL(h.url, ''), ?) > 0 OR instr(IFNULL(h.note, ''), ?) > 0)
            """
        let unspaced = { (word: String) in word.unicodeScalars.contains { !$0.isASCII } }
        var conditions = words.map { unspaced($0) ? loose : fts }
        var values: [Any?] = words.flatMap { word -> [Any?] in
            unspaced(word) ? ["\"\(word)\"*", word, word, word, word, word] : ["\"\(word)\"*"]
        }
        if let author {
            conditions.append("h.author = ?")
            values.append(author.rawValue)
        }
        return try query(
            """
            SELECT \(Self.columns) FROM highlights h
            WHERE \(conditions.joined(separator: " AND "))
            ORDER BY h.created_at DESC LIMIT ?
            """, values + [limit])
    }
}
