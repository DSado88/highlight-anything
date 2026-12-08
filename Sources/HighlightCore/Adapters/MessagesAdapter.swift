import Foundation
import SQLite3

/// Read-only lookups in the Messages database. Needs Full Disk Access; without it every
/// lookup returns nil and the adapter falls back to what is visible on screen.
public struct MessagesDatabase: Sendable {
    public var path: URL

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db")
    }

    public init(_ path: URL) {
        self.path = path
    }

    public struct Message: Equatable, Sendable {
        public var guid: String
        public var chatIdentifier: String?
    }

    /// The one message whose text is exactly `text`. Nil when none or several match:
    /// "ok" has been sent a thousand times and must not be pinned to any one of them.
    public func uniqueMessage(withText text: String) -> Message? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, Tuning.messagesDatabaseWait)
        // Recent macOS versions keep the text only inside an archived blob, written as "+", the
        // text's length in bytes, then the text. Searching for all three finds exactly this text:
        // a bare substring search would also find "ok" inside "book".
        let select = """
            SELECT m.guid, c.chat_identifier FROM message m
            LEFT JOIN chat_message_join j ON j.message_id = m.ROWID
            LEFT JOIN chat c ON c.ROWID = j.chat_id
            """
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func run(_ condition: String) -> [Message]? {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, select + " WHERE " + condition + " LIMIT 3", -1, &statement, nil) == SQLITE_OK
            else { return nil }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, text, -1, transient)
            let marker = Self.archivedMarker(for: text)
            _ = marker.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), transient) }
            var rows: [Message] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let guid = sqlite3_column_text(statement, 0) else { continue }
                let chat = sqlite3_column_text(statement, 1).map { String(cString: $0) }
                rows.append(Message(guid: String(cString: guid), chatIdentifier: chat))
            }
            return rows
        }
        // Both kinds of row are asked for: the same words can be in an old plain-text message and
        // a newer archived one, and then neither is unique.
        guard let plain = run("m.text = ?1"),
            let archived = run("m.text IS NULL AND ?2 IS NOT NULL AND instr(m.attributedBody, ?2) > 0")
        else { return nil }
        let found = plain + archived
        let guids = Set(found.map(\.guid))
        return guids.count == 1 ? found[0] : nil
    }

    /// Whether a bubble shown next to the message matches the message next to it in its own chat.
    /// A message found by its words alone may be in another conversation; this confirms it is not.
    public func neighboursAgree(guid: String, previous: String?, next: String?) -> Bool {
        guard previous != nil || next != nil else { return false }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return false
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, Tuning.messagesDatabaseWait)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        // The message just before or after this one in the same chat, and whether it has the given words.
        func adjacent(_ before: Bool, _ words: String) -> Bool {
            let sql = """
                SELECT m.text = ?2 OR (m.text IS NULL AND instr(m.attributedBody, ?3) > 0) FROM message m
                JOIN chat_message_join j ON j.message_id = m.ROWID
                WHERE j.chat_id = (SELECT chat_id FROM chat_message_join WHERE message_id = (SELECT ROWID FROM message WHERE guid = ?1) LIMIT 1)
                  AND m.ROWID \(before ? "<" : ">") (SELECT ROWID FROM message WHERE guid = ?1)
                ORDER BY m.ROWID \(before ? "DESC" : "ASC") LIMIT 1
                """
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, guid, -1, transient)
            sqlite3_bind_text(statement, 2, words, -1, transient)
            let marker = Self.archivedMarker(for: words)
            _ = marker.withUnsafeBytes { sqlite3_bind_blob(statement, 3, $0.baseAddress, Int32($0.count), transient) }
            return sqlite3_step(statement) == SQLITE_ROW && sqlite3_column_int(statement, 0) == 1
        }
        return previous.map { adjacent(true, $0) } == true || next.map { adjacent(false, $0) } == true
    }

    /// How an archived message body spells out its text: "+", the length in bytes (one byte below
    /// 128, otherwise 0x81 and two bytes, low first), then the text itself.
    static func archivedMarker(for text: String) -> Data {
        let bytes = Array(text.utf8)
        var marker = Data([0x2B])
        if bytes.count < 0x80 {
            marker.append(UInt8(bytes.count))
        } else if bytes.count <= 0xFFFF {
            marker.append(contentsOf: [0x81, UInt8(bytes.count & 0xFF), UInt8(bytes.count >> 8)])
        } else {
            return Data()
        }
        marker.append(contentsOf: bytes)
        return marker
    }
}

public struct MessagesLocator: Codable, Equatable, Sendable {
    /// The conversation's name as the window shows it.
    public var conversation: String
    /// The whole text of the bubble the highlight is in.
    public var bubble: String
    /// The bubbles just before and after, which tell apart two bubbles with the same text.
    public var previousBubble: String?
    public var nextBubble: String?
    /// UTF-16 range of the quote inside the bubble.
    public var start: Int
    public var end: Int
    /// The message's permanent identifier, when the Messages database could be read.
    public var guid: String?
}

/// Highlights inside Apple Messages: pinned to one bubble, and returned to by message.
public struct MessagesAdapter: HighlightAdapter {
    public let id = "messages"
    public let version = 1
    public static let bundleID = "com.apple.MobileSMS"
    public var database: MessagesDatabase?

    public init(database: MessagesDatabase? = MessagesDatabase(MessagesDatabase.defaultURL)) {
        self.database = database
    }

    public func claim(_ context: CaptureContext) -> Claim? {
        guard context.appBundleID == Self.bundleID else { return nil }
        let fragments = context.fragments
        // Which bubble holds the selection: the one named at capture, else the only one containing the quote.
        var index = context.fragmentIndex
        if index == nil {
            let holders = fragments.indices.filter { fragments[$0].contains(context.quote) }
            if holders.count == 1 { index = holders[0] }
        }
        guard let index, fragments.indices.contains(index) else { return nil }
        let bubble = fragments[index] as NSString
        // Place the quote inside the bubble, using the captured context if the quote repeats there.
        let places = UTF16Search.occurrences(of: context.quote as NSString, in: bubble)
        // Score each place by how much of the captured context agrees; refuse a tie.
        let quoteLength = (context.quote as NSString).length
        let scored = places.map {
            (
                $0,
                UTF16Search.commonSuffix(bubble, endingAt: $0, context.prefix as NSString)
                    + UTF16Search.commonPrefix(bubble, startingAt: $0 + quoteLength, context.suffix as NSString)
            )
        }
        let best = scored.map(\.1).max() ?? 0
        let winners = scored.filter { $0.1 == best }
        guard
            let start = places.count == 1
                ? places[0]
                : (best > 0 && winners.count == 1 ? winners[0].0 : nil)
        else { return nil }
        let locator = MessagesLocator(
            conversation: context.windowTitle, bubble: bubble as String,
            previousBubble: index > 0 ? fragments[index - 1] : nil,
            nextBubble: index + 1 < fragments.count ? fragments[index + 1] : nil,
            start: start, end: start + (context.quote as NSString).length,
            guid: guid(
                for: bubble as String, previous: index > 0 ? fragments[index - 1] : nil,
                next: index + 1 < fragments.count ? fragments[index + 1] : nil))
        return Claim(precision: .message, encoding: locator)
    }

    /// The message's permanent ID, only when it is unique and a neighbouring bubble confirms it is in
    /// this conversation and not another.
    func guid(for bubble: String, previous: String?, next: String?) -> String? {
        guard let database, let found = database.uniqueMessage(withText: bubble),
            database.neighboursAgree(guid: found.guid, previous: previous, next: next)
        else { return nil }
        return found.guid
    }

    public func resolve(_ highlight: Highlight) -> ResolveAction {
        guard let locator = try? JSONDecoder().decode(MessagesLocator.self, from: Data(highlight.locator.utf8)),
            let guid = locator.guid,
            var link = URLComponents(string: "messages://open")
        else { return .activate(bundleID: Self.bundleID) }
        // Messages opens the conversation scrolled to this message.
        link.queryItems = [URLQueryItem(name: "message-guid", value: guid)]
        return link.url.map { .openURL($0, bundleID: nil) } ?? .activate(bundleID: Self.bundleID)
    }

    /// Two captures are in the same place when they sit in the same bubble of the same conversation.
    /// The same bubble of the same conversation.
    public func isSamePlace(_ saved: Highlight, as new: Highlight) -> Bool {
        let decoder = JSONDecoder()
        guard let fresh = try? decoder.decode(MessagesLocator.self, from: Data(new.locator.utf8)),
            let kept = try? decoder.decode(MessagesLocator.self, from: Data(saved.locator.utf8))
        else { return false }
        func agree(_ a: String?, _ b: String?) -> Bool { a == nil || b == nil || a == b }
        return fresh.conversation == kept.conversation && fresh.bubble == kept.bubble
            && agree(fresh.previousBubble, kept.previousBubble) && agree(fresh.nextBubble, kept.nextBubble)
    }

    public func combine(_ new: Highlight, with saved: Highlight) -> Combination {
        let decoder = JSONDecoder()
        guard let fresh = try? decoder.decode(MessagesLocator.self, from: Data(new.locator.utf8)),
            var kept = try? decoder.decode(MessagesLocator.self, from: Data(saved.locator.utf8)),
            fresh.conversation == kept.conversation, fresh.bubble == kept.bubble,
            fresh.guid == nil || kept.guid == nil || fresh.guid == kept.guid,
            // With no permanent identifier, the neighbouring bubbles must agree as well.
            // A neighbour out of view on both sides is unknown, not agreement.
            (fresh.guid != nil && kept.guid != nil)
                || (fresh.previousBubble != nil && fresh.previousBubble == kept.previousBubble)
                || (fresh.nextBubble != nil && fresh.nextBubble == kept.nextBubble)
        else { return .unrelated }
        switch Combination.relate(saved: TextSpan(kept.start, kept.end), new: TextSpan(fresh.start, fresh.end)) {
        case .apart: return .unrelated
        case .inside: return .removes
        case .union(let span):
            let bubble = kept.bubble as NSString
            guard span.end <= bubble.length else { return .unrelated }
            kept.start = span.start
            kept.end = span.end
            var grown = saved
            grown.quote = bubble.substring(with: NSRange(location: span.start, length: span.end - span.start))
            grown.prefix = Anchors.slice(bubble, span.start - Tuning.savedContext, span.start)
            grown.suffix = Anchors.slice(bubble, span.end, span.end + Tuning.savedContext)
            grown.locator = Claim(precision: .message, encoding: kept).locator
            return .extends(grown)
        }
    }

    public func locate(_ highlight: Highlight, in window: WindowSnapshot) -> PaintMatch? {
        guard window.appBundleID == Self.bundleID,
            let locator = try? JSONDecoder().decode(MessagesLocator.self, from: Data(highlight.locator.utf8)),
            window.title == locator.conversation
        else { return nil }
        let fragments = window.fragments
        let same = fragments.indices.filter { fragments[$0] == locator.bubble }
        func neighboursAgree(_ index: Int) -> Bool {
            let before = index > 0 ? fragments[index - 1] : nil
            let after = index + 1 < fragments.count ? fragments[index + 1] : nil
            // A neighbour that has scrolled out of view is unknown, not a disagreement.
            let beforeOK = locator.previousBubble != nil && before == locator.previousBubble
            let afterOK = locator.nextBubble != nil && after == locator.nextBubble
            return beforeOK || afterOK
        }
        // The same words can be sent twice in one conversation, so the bubble's own text is
        // never enough: a neighbouring bubble has to match as well.
        let confirmed = same.filter(neighboursAgree)
        guard confirmed.count == 1 else { return nil }
        return PaintMatch(
            highlightID: highlight.id, fragmentIndex: confirmed[0], range: TextSpan(locator.start, locator.end))
    }
}
