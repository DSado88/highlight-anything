import Foundation
import Testing

@testable import HighlightCore

private let conversation = ["Are we still on for Thursday?", "Yes, see you at the usual place at noon", "ok", "Bring the contract with you", "ok"]

private func capture(_ quote: String, bubble index: Int, title: String = "Sam") throws -> Highlight {
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    var context = CaptureContext(quote: quote, appBundleID: MessagesAdapter.bundleID, appName: "Messages", windowTitle: title)
    context.fragments = conversation
    context.fragmentIndex = index
    return try #require(registry.capture(context))
}

private func window(_ fragments: [String], title: String = "Sam") -> WindowSnapshot {
    WindowSnapshot(appBundleID: MessagesAdapter.bundleID, title: title, fragments: fragments)
}

@Test func messagesHighlightIsPinnedToItsBubbleAndFoundAgain() throws {
    let highlight = try capture("usual place", bubble: 1)
    #expect(highlight.adapterID == "messages")
    #expect(highlight.precision == .message)
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    // Later the conversation has scrolled: the bubble is at a different position.
    let later = ["Earlier message", "Are we still on for Thursday?", "Yes, see you at the usual place at noon", "ok"]
    let matches = registry.paintMatches([highlight], in: window(later))
    #expect(matches == [PaintMatch(highlightID: highlight.id, fragmentIndex: 2, range: TextSpan(20, 31))])
    #expect((later[2] as NSString).substring(with: NSRange(location: 20, length: 11)) == "usual place")
}

@Test func identicalBubblesAreToldApartByTheirNeighbours() throws {
    let highlight = try capture("ok", bubble: 4)  // the second "ok", after "Bring the contract"
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    #expect(registry.paintMatches([highlight], in: window(conversation)).map(\.fragmentIndex) == [4])
    // Only the first "ok" is on screen: same words, different message, so nothing is painted.
    #expect(registry.paintMatches([highlight], in: window(Array(conversation.prefix(3)))).isEmpty)
}

@Test func sameTextInAnotherConversationIsNotPainted() throws {
    let highlight = try capture("usual place", bubble: 1)
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    #expect(registry.paintMatches([highlight], in: window(conversation, title: "Alex")).isEmpty)
    let otherApp = WindowSnapshot(appBundleID: "com.apple.mail", title: "Sam", fragments: conversation)
    #expect(registry.paintMatches([highlight], in: otherApp).isEmpty)
}

@Test func aLoneMatchingBubbleWithNoNeighbourInViewIsNotTrusted() throws {
    let highlight = try capture("usual place", bubble: 1)
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    #expect(registry.paintMatches([highlight], in: window(["Yes, see you at the usual place at noon"])).isEmpty)
}

@Test func messagesReturnsByMessageIdentifierWhenTheDatabaseKnowsIt() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("hl-chat-\(UUID().uuidString).db")
    defer { try? FileManager.default.removeItem(at: path) }
    let setup = Process()
    setup.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    setup.arguments = [
        path.path,
        """
        CREATE TABLE message(ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB);
        CREATE TABLE chat(ROWID INTEGER PRIMARY KEY, chat_identifier TEXT);
        CREATE TABLE chat_message_join(chat_id INTEGER, message_id INTEGER);
        INSERT INTO message VALUES (1,'GUID-NOON','Yes, see you at the usual place at noon',NULL);
        INSERT INTO message VALUES (2,'GUID-OK-1','ok',NULL);
        INSERT INTO message VALUES (3,'GUID-OK-2','ok',NULL);
        INSERT INTO message VALUES (4,'GUID-BLOB',NULL,X'8401' || CAST('+' AS BLOB) || X'1B' || CAST('Bring the contract with you' AS BLOB) || X'86');
        INSERT INTO chat VALUES (1,'+15550100');
        INSERT INTO chat_message_join VALUES (1,1),(1,2),(1,3),(1,4);
        """,
    ]
    try setup.run()
    setup.waitUntilExit()
    let database = MessagesDatabase(path)
    #expect(database.uniqueMessage(withText: "Yes, see you at the usual place at noon")?.guid == "GUID-NOON")
    #expect(database.uniqueMessage(withText: "Bring the contract with you")?.guid == "GUID-BLOB")
    #expect(database.uniqueMessage(withText: "ok") == nil)
    #expect(database.uniqueMessage(withText: "never sent") == nil)

    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: path, codexHome: noCodex)
    var context = CaptureContext(quote: "usual place", appBundleID: MessagesAdapter.bundleID, appName: "Messages", windowTitle: "Sam")
    context.fragments = conversation
    context.fragmentIndex = 1
    let highlight = try #require(registry.capture(context))
    guard case .openURL(let url, _) = registry.resolve(highlight) else {
        Issue.record("expected a link to the message")
        return
    }
    #expect(url.absoluteString == "messages://open?message-guid=GUID-NOON")
}

@Test func repeatedQuoteInsideOneBubbleIsPlacedByItsWholePrefix() throws {
    // The last "ha" of six; the 12 characters before it also precede the fifth "ha".
    let bubble = "ha ha ha ha ha ha"
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    var context = CaptureContext(quote: "ha", appBundleID: MessagesAdapter.bundleID, appName: "Messages", windowTitle: "Sam")
    context.fragments = ["lol", bubble, "ok"]
    context.fragmentIndex = 1
    context.prefix = "ha ha ha ha ha "
    context.suffix = ""
    let highlight = try #require(registry.capture(context))
    let locator = try JSONDecoder().decode(MessagesLocator.self, from: Data(highlight.locator.utf8))
    #expect(locator.start == 15)
    #expect(locator.end == 17)
}

@Test func identicalBubblesAtTheTopOfViewAreNotTheSamePlace() throws {
    let registry = AdapterRegistry.standard(claudeHome: nil, messagesDatabase: nil, codexHome: noCodex)
    func top(_ fragments: [String]) throws -> Highlight {
        var context = CaptureContext(quote: "ok", appBundleID: MessagesAdapter.bundleID, appName: "Messages", windowTitle: "Sam")
        context.fragments = fragments
        context.fragmentIndex = 0
        return try #require(registry.capture(context))
    }
    // Two different "ok" messages, each captured while it was the first bubble in view.
    let saved = try top(["ok", "See you Thursday"])
    let other = try top(["ok", "Bring the contract with you"])
    #expect(registry.reconcile(other, existing: [saved]) == .added(other))
}

@Test func anExactTextMatchIsNotSpoiledByABlobContainingIt() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("hl-chat-\(UUID().uuidString).db")
    defer { try? FileManager.default.removeItem(at: path) }
    let setup = Process()
    setup.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    setup.arguments = [
        path.path,
        """
        CREATE TABLE message(ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB);
        CREATE TABLE chat(ROWID INTEGER PRIMARY KEY, chat_identifier TEXT);
        CREATE TABLE chat_message_join(chat_id INTEGER, message_id INTEGER);
        INSERT INTO message VALUES (1,'GUID-OK','ok',NULL);
        INSERT INTO message VALUES (2,'GUID-BOOK',NULL,CAST('xxDid you read the book?xx' AS BLOB));
        INSERT INTO chat VALUES (1,'+15550100');
        INSERT INTO chat_message_join VALUES (1,1),(1,2);
        """,
    ]
    try setup.run()
    setup.waitUntilExit()
    #expect(MessagesDatabase(path).uniqueMessage(withText: "ok")?.guid == "GUID-OK")
}

/// QA (BUGHUNT finding): a message kept only in archived form was found by a raw substring of the
/// archive, so a short message ("ok") also matched every archived message containing those
/// letters ("book") and could never be identified. Messages stores the text after a "+" and its
/// exact length, which identifies it precisely.
@Test func archivedMessagesAreMatchedByTheirExactText() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("hl-chat-\(UUID().uuidString).db")
    defer { try? FileManager.default.removeItem(at: path) }
    let long = String(repeating: "a long message that crosses one hundred and twenty eight bytes ", count: 3)
    let longBytes = long.utf8.count
    let setup = Process()
    setup.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    setup.arguments = [
        path.path,
        """
        CREATE TABLE message(ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB);
        CREATE TABLE chat(ROWID INTEGER PRIMARY KEY, chat_identifier TEXT);
        CREATE TABLE chat_message_join(chat_id INTEGER, message_id INTEGER);
        INSERT INTO message VALUES (1,'GUID-OK',NULL,X'8401' || CAST('+' AS BLOB) || X'02' || CAST('ok' AS BLOB) || X'86');
        INSERT INTO message VALUES (2,'GUID-BOOK',NULL,X'8401' || CAST('+' AS BLOB) || X'04' || CAST('book' AS BLOB) || X'86');
        INSERT INTO message VALUES (3,'GUID-OKAY',NULL,X'8401' || CAST('+' AS BLOB) || X'04' || CAST('okay' AS BLOB) || X'86');
        INSERT INTO message VALUES (4,'GUID-LONG',NULL,X'8401' || CAST('+' AS BLOB) || X'81' || X'\(String(format: "%02X%02X", longBytes % 256, longBytes / 256))' || CAST('\(long)' AS BLOB) || X'86');
        """,
    ]
    try setup.run()
    setup.waitUntilExit()
    let database = MessagesDatabase(path)
    #expect(database.uniqueMessage(withText: "ok")?.guid == "GUID-OK")
    #expect(database.uniqueMessage(withText: "book")?.guid == "GUID-BOOK")
    #expect(database.uniqueMessage(withText: long)?.guid == "GUID-LONG")
    #expect(database.uniqueMessage(withText: "oo") == nil)
}

/// QA (review): the same words in an old message with plain text and a newer one stored only in
/// archived form counted as "unique", because the archive was only searched when no plain-text
/// row matched. Returning to the highlight opened the old message.
@Test func theSameWordsInPlainAndArchivedMessagesAreNotUnique() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("hl-chat-\(UUID().uuidString).db")
    defer { try? FileManager.default.removeItem(at: path) }
    let setup = Process()
    setup.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    setup.arguments = [
        path.path,
        """
        CREATE TABLE message(ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB);
        CREATE TABLE chat(ROWID INTEGER PRIMARY KEY, chat_identifier TEXT);
        CREATE TABLE chat_message_join(chat_id INTEGER, message_id INTEGER);
        INSERT INTO message VALUES (1,'OLD','see you at noon',NULL);
        INSERT INTO message VALUES (2,'NEW',NULL,X'8401' || CAST('+' AS BLOB) || X'0F' || CAST('see you at noon' AS BLOB) || X'86');
        INSERT INTO message VALUES (3,'ONLY',NULL,X'8401' || CAST('+' AS BLOB) || X'0B' || CAST('only archive' AS BLOB) || X'86');
        """,
    ]
    try setup.run()
    setup.waitUntilExit()
    let database = MessagesDatabase(path)
    #expect(database.uniqueMessage(withText: "see you at noon") == nil)
}

/// QA (review): the message lookup searched every conversation, so when the bubble's stored text
/// differs from what is shown, the only exact match could be a message in another chat, and its ID
/// was saved. A found message is now kept only if a neighbouring bubble on screen matches the
/// message next to it in its own chat.
@Test func aMessageFoundInAnotherConversationIsNotUsed() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("hl-chat-\(UUID().uuidString).db")
    defer { try? FileManager.default.removeItem(at: path) }
    let setup = Process()
    setup.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    setup.arguments = [
        path.path,
        """
        CREATE TABLE message(ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB);
        CREATE TABLE chat(ROWID INTEGER PRIMARY KEY, chat_identifier TEXT);
        CREATE TABLE chat_message_join(chat_id INTEGER, message_id INTEGER);
        INSERT INTO chat VALUES (1,'sam'),(2,'alex');
        INSERT INTO message VALUES (1,'A1','Are we on for Thursday?',NULL),(2,'A2','Sounds like a plan to me',NULL),(3,'A3','Great',NULL);
        INSERT INTO message VALUES (4,'B1','Lunch tomorrow?',NULL),(5,'B2',NULL,X'8401' || CAST('+' AS BLOB) || X'0C' || CAST('Yes, at noon' AS BLOB) || X'86'),(6,'B3','See you',NULL);
        INSERT INTO chat_message_join VALUES (1,1),(1,2),(1,3),(2,4),(2,5),(2,6);
        """,
    ]
    try setup.run()
    setup.waitUntilExit()
    let database = MessagesDatabase(path)
    // Shown in Sam's chat between bubbles that are not its neighbours in Alex's chat: not used.
    #expect(!database.neighboursAgree(guid: "A2", previous: "Lunch tomorrow?", next: "See you"))
    // Its real neighbours, one of them stored only in archived form: used.
    #expect(database.neighboursAgree(guid: "A2", previous: "Are we on for Thursday?", next: nil))
    #expect(database.neighboursAgree(guid: "B1", previous: nil, next: "Yes, at noon"))
    // No neighbour shown at all: nothing to go on, so not used.
    #expect(!database.neighboursAgree(guid: "A2", previous: nil, next: nil))
}
