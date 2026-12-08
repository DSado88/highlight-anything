import Foundation

/// Lets an agent read your library, your highlights and the notes on them, over the Model Context
/// Protocol: one JSON-RPC message per line in, one per line out (`hl mcp` runs it on stdin and
/// stdout). Read-only, and only your own highlights: an agent's pointers are not part of it.
public struct LibraryServer {
    public static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private let store: HighlightStore

    public init(store: HighlightStore) { self.store = store }

    /// The reply to one line, or nil for a notification, which gets none.
    public func respond(to line: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)),
            let message = object as? [String: Any], let method = message["method"] as? String
        else { return Self.encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Not a JSON-RPC request"]]) }
        guard let id = message["id"], !(id is NSNull) else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        var reply: [String: Any] = ["jsonrpc": "2.0", "id": id]
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            reply["result"] = [
                "protocolVersion": Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[0],
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "highlight-anything", "version": "0.1.0"],
                "instructions":
                    "The user's saved highlights: passages they marked in any Mac app (AI chats, Messages, email, terminals, web pages), with their notes. Search them to learn what the user found worth keeping.",
            ]
        case "ping":
            reply["result"] = [String: Any]()
        case "tools/list":
            reply["result"] = ["tools": Self.tools]
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            reply["result"] = call(name, arguments)
        default:
            reply["error"] = ["code": -32601, "message": "Unknown method \(method)"]
        }
        return Self.encode(reply)
    }

    private static let tools: [[String: Any]] = [
        [
            "name": "search_highlights",
            "title": "Search highlights",
            "description":
                "Search the user's saved highlights and their notes, newest first. With no query, returns the most recent. Each result has the quote, the user's note, the app and window it came from, and an id for get_highlight.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": [
                        "type": "string",
                        "description": "Words to find in quotes, notes, app names, window titles or web addresses. The last word may be a prefix.",
                    ],
                    "app": ["type": "string", "description": "Only highlights from this app, by name (e.g. ChatGPT, Messages, Ghostty)."],
                    "has_note": ["type": "boolean", "description": "Only highlights the user wrote a note on."],
                    "limit": ["type": "integer", "description": "Most results to return (default 20, at most 200).", "minimum": 1, "maximum": 200],
                ],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "get_highlight",
            "title": "Get one highlight",
            "description": "One saved highlight by id (or the start of one), with the text just before and after it as it was when saved.",
            "inputSchema": [
                "type": "object",
                "properties": ["id": ["type": "string", "description": "The highlight's id, or its first few characters."]],
                "required": ["id"],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
    ]

    private func call(_ name: String, _ arguments: [String: Any]) -> [String: Any] {
        do {
            switch name {
            case "search_highlights":
                let query = arguments["query"] as? String ?? ""
                let limit = min(200, max(1, (arguments["limit"] as? NSNumber)?.intValue ?? 20))
                let app = (arguments["app"] as? String)?.lowercased().trimmingCharacters(in: .whitespaces) ?? ""
                let noted = arguments["has_note"] as? Bool ?? false
                let found = try store.search(query, limit: 5000, author: .you).filter { highlight in
                    (app.isEmpty || highlight.appName.lowercased().contains(app) || highlight.appBundleID.lowercased() == app)
                        && (!noted || highlight.note != nil)
                }
                return Self.text(found.prefix(limit).map { Self.summary($0) })
            case "get_highlight":
                let id = (arguments["id"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                guard !id.isEmpty, let highlight = try store.get(id), highlight.author == .you else {
                    return Self.failure("No highlight has the id \(id.isEmpty ? "(none given)" : id). Use search_highlights to find ids.")
                }
                var row = Self.summary(highlight)
                row["before"] = highlight.prefix
                row["after"] = highlight.suffix
                return Self.text(row)
            default:
                return Self.failure("There is no tool called \(name). The tools are search_highlights and get_highlight.")
            }
        } catch {
            return Self.failure("The highlight library could not be read: \(error)")
        }
    }

    private static func summary(_ highlight: Highlight) -> [String: Any] {
        var row: [String: Any] = [
            "id": highlight.id,
            "quote": highlight.quote,
            "app": highlight.appName,
            "created": ISO8601DateFormatter().string(from: highlight.createdAt),
            "color": highlight.color.rawValue,
        ]
        if let note = highlight.note { row["note"] = note }
        if !highlight.windowTitle.isEmpty { row["window_title"] = highlight.windowTitle }
        if let url = highlight.url { row["url"] = url }
        return row
    }

    private static func text(_ value: Any) -> [String: Any] {
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("[]".utf8)
        return ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]], "isError": false]
    }

    private static func failure(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true]
    }

    private static func encode(_ object: [String: Any]) -> String {
        // JSON never contains a raw newline unless asked to pretty-print, so one message stays one line.
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
