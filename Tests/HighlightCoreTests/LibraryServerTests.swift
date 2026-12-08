import Foundation
import Testing

@testable import HighlightCore

// `hl mcp`: an agent reads your library (highlights and notes) over the Model Context Protocol.

private struct Fixture {
    let path: URL
    let store: HighlightStore
    let server: LibraryServer
    let fox: Highlight
    let dog: Highlight

    init() throws {
        path = FileManager.default.temporaryDirectory.appendingPathComponent("hl-mcp-\(UUID().uuidString)/h.sqlite")
        store = try HighlightStore(path: path)
        func make(_ quote: String, app: String, at seconds: Double) -> Highlight {
            Highlight(
                createdAt: Date(timeIntervalSince1970: 1_800_000_000 + seconds), quote: quote, prefix: "Earlier words. ",
                suffix: " Later words.", appBundleID: "b.\(app)", appName: app, windowTitle: "Pricing chat", url: nil,
                adapterID: "generic", adapterVersion: 1, precision: .app, locator: "{}")
        }
        fox = make("The quick brown fox", app: "ChatGPT", at: 0)
        dog = make("jumps over the lazy dog", app: "Messages", at: 10)
        var pointer = make("an agent's pointer, not yours", app: "Ghostty", at: 20)
        pointer.author = .agent
        try store.insert(fox)
        try store.insert(dog)
        try store.insert(pointer)
        try store.setNote("use this in the pricing memo", of: fox.id)
        server = LibraryServer(store: store)
    }

    func remove() { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }

    /// Sends one request and returns the decoded reply.
    func call(_ method: String, _ params: [String: Any] = [:], id: Int = 1) throws -> [String: Any] {
        let request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        let line = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let reply = try #require(server.respond(to: line))
        #expect(!reply.contains("\n"))  // one message per line
        return try #require(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
    }

    /// Calls a tool and returns its text decoded as JSON, and whether it was an error.
    func tool(_ name: String, _ arguments: [String: Any]) throws -> (Any, Bool) {
        let reply = try call("tools/call", ["name": name, "arguments": arguments])
        let result = try #require(reply["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        let text = try #require(content.first?["text"] as? String)
        let error = result["isError"] as? Bool ?? false
        return ((try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? text, error)
    }
}

@Test func theServerIntroducesItselfWithTools() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let reply = try fixture.call("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test"]])
    let result = try #require(reply["result"] as? [String: Any])
    #expect(reply["id"] as? Int == 1)
    #expect(result["protocolVersion"] as? String == "2025-06-18")
    #expect((result["capabilities"] as? [String: Any])?["tools"] != nil)
    #expect((result["serverInfo"] as? [String: Any])?["name"] as? String == "highlight-anything")
}

@Test func anUnknownProtocolVersionIsAnsweredWithOneTheServerSpeaks() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let result = try #require(try fixture.call("initialize", ["protocolVersion": "1999-01-01"])["result"] as? [String: Any])
    #expect(LibraryServer.protocolVersions.contains(result["protocolVersion"] as? String ?? ""))
}

@Test func notificationsGetNoReply() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    #expect(fixture.server.respond(to: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
}

@Test func theToolsAreListedWithTheirInputs() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let result = try #require(try fixture.call("tools/list")["result"] as? [String: Any])
    let tools = try #require(result["tools"] as? [[String: Any]])
    #expect(Set(tools.compactMap { $0["name"] as? String }) == ["search_highlights", "get_highlight"])
    for tool in tools {
        #expect((tool["inputSchema"] as? [String: Any])?["type"] as? String == "object")
        #expect(!(tool["description"] as? String ?? "").isEmpty)
        #expect((tool["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true)
    }
}

@Test func searchFindsHighlightsByTheirNotesAndLeavesOutAgentPointers() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let (found, error) = try fixture.tool("search_highlights", ["query": "memo"])
    #expect(!error)
    let rows = try #require(found as? [[String: Any]])
    #expect(rows.count == 1)
    #expect(rows.first?["quote"] as? String == "The quick brown fox")
    #expect(rows.first?["note"] as? String == "use this in the pricing memo")
    #expect(rows.first?["app"] as? String == "ChatGPT")
    #expect(rows.first?["id"] as? String == fixture.fox.id)
    // With no query, the newest of yours, never the agent's own pointers.
    let all = try #require(try fixture.tool("search_highlights", [:]).0 as? [[String: Any]])
    #expect(all.compactMap { $0["quote"] as? String } == ["jumps over the lazy dog", "The quick brown fox"])
}

@Test func searchCanBeNarrowedToAnAppOrToHighlightsWithNotes() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let messages = try #require(try fixture.tool("search_highlights", ["app": "messages"]).0 as? [[String: Any]])
    #expect(messages.compactMap { $0["quote"] as? String } == ["jumps over the lazy dog"])
    let noted = try #require(try fixture.tool("search_highlights", ["has_note": true]).0 as? [[String: Any]])
    #expect(noted.compactMap { $0["quote"] as? String } == ["The quick brown fox"])
    let one = try #require(try fixture.tool("search_highlights", ["limit": 1]).0 as? [[String: Any]])
    #expect(one.count == 1)
}

@Test func oneHighlightComesWithTheTextAroundIt() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let (found, error) = try fixture.tool("get_highlight", ["id": String(fixture.fox.id.prefix(8))])
    #expect(!error)
    let row = try #require(found as? [String: Any])
    #expect(row["quote"] as? String == "The quick brown fox")
    #expect(row["before"] as? String == "Earlier words. ")
    #expect(row["after"] as? String == " Later words.")
    #expect(row["window_title"] as? String == "Pricing chat")
}

@Test func aMissingHighlightOrToolIsAnErrorTheAgentCanRead() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let (text, error) = try fixture.tool("get_highlight", ["id": "nope"])
    #expect(error)
    #expect((text as? String)?.isEmpty == false)
    #expect(try fixture.tool("delete_everything", [:]).1)
}

@Test func anUnknownMethodIsAProtocolError() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let reply = try fixture.call("resources/list", id: 7)
    #expect(reply["id"] as? Int == 7)
    #expect((reply["error"] as? [String: Any])?["code"] as? Int == -32601)
    // Malformed input gets a parse error, not a crash.
    let garbage = try #require(fixture.server.respond(to: "{not json"))
    #expect(garbage.contains("-32700"))
}
