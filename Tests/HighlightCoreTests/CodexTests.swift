import Foundation
import Testing

@testable import HighlightCore

/// A throwaway `~/.codex` holding one session file in Codex's own format.
func fakeCodexHome(id: String, cwd: String, messages: [(String, String)]) throws -> URL {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("hl-codex-\(UUID().uuidString)")
    let day = home.appendingPathComponent("sessions/2026/12/02")
    try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
    func line(_ object: [String: Any]) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self) }
    var lines = [try line(["type": "session_meta", "payload": ["id": id, "cwd": cwd, "base_instructions": String(repeating: "x", count: 5000)]])]
    for (position, (role, text)) in messages.enumerated() {
        lines.append(
            try line([
                "type": "response_item", "timestamp": "2026-12-02T10:00:0\(position)Z",
                "payload": [
                    "type": "message", "role": role, "id": "msg_\(position)",
                    "content": [["type": role == "user" ? "input_text" : "output_text", "text": text]],
                ],
            ]))
        // Noise that must be ignored: tool calls and reasoning sit between messages.
        lines.append(try line(["type": "response_item", "payload": ["type": "function_call_output", "output": "ignored \(text)"]]))
    }
    try lines.joined(separator: "\n").write(
        to: day.appendingPathComponent("rollout-2026-12-02T10-00-00-\(id).jsonl"), atomically: true, encoding: .utf8)
    try #"{"id":"\#(id)","thread_name":"Check gh connection","updated_at":"2026-12-02T10:00:00Z"}"#
        .write(to: home.appendingPathComponent("session_index.jsonl"), atomically: true, encoding: .utf8)
    return home
}

@Test func codexSelectionBecomesAMessageHighlightThatResolvesAndPaints() throws {
    let id = "01a23832-ebd9-7123-bc66-48ef19f2de85"
    let home = try fakeCodexHome(id: id, cwd: "/tmp/project-c", messages: sampleMessages)
    defer { try? FileManager.default.removeItem(at: home) }
    let registry = AdapterRegistry.standard(
        claudeHome: FileManager.default.temporaryDirectory.appendingPathComponent("hl-no-claude"), messagesDatabase: nil, codexHome: home)
    let screen = renderForTerminal(sampleMessages[3].1, width: 400, marker: "•")
    let quote = "The highlight lives in your database, and whether it also shows up painted"
    let range = try #require(screen.range(of: quote))
    let context = CaptureContext(
        quote: quote, prefix: String(screen[..<range.lowerBound].suffix(200)), suffix: String(screen[range.upperBound...].prefix(200)),
        appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: "Check gh connection | project-c",
        documentURL: "file:///tmp/project-c/")
    let highlight = try #require(registry.capture(context))
    #expect(highlight.adapterID == "codex")
    #expect(highlight.precision == .message)
    let locator = try JSONDecoder().decode(ClaudeLocator.self, from: Data(highlight.locator.utf8))
    #expect(locator.sessionID == id)
    #expect(locator.messageUUID == "msg_3")

    guard case .transcript(let view) = registry.resolve(highlight) else {
        Issue.record("expected a transcript")
        return
    }
    #expect(view.title == "Check gh connection")
    #expect(view.resumeCommand == "codex resume \(id)")
    let target = try #require(view.messages.first(where: { $0.highlight != nil }))
    let span = try #require(target.highlight)
    #expect((target.text as NSString).substring(with: NSRange(location: span.start, length: span.end - span.start)) == quote)

    // Painting: found in a window in the session's folder, refused in a window somewhere else.
    let here = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "anything", documentURL: "file:///tmp/project-c/", fragments: [screen])
    #expect(registry.paintMatches([highlight], in: here).count == 1)
    let elsewhere = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "anything", documentURL: "file:///tmp/other/", fragments: [screen])
    #expect(registry.paintMatches([highlight], in: elsewhere).isEmpty)

    // Editing works the same as for Claude Code.
    let moreRange = try #require(screen.range(of: "shows up painted on the original"))
    let more = try #require(
        registry.capture(
            CaptureContext(
                quote: "shows up painted on the original", prefix: String(screen[..<moreRange.lowerBound].suffix(200)),
                suffix: String(screen[moreRange.upperBound...].prefix(200)), appBundleID: "com.mitchellh.ghostty", appName: "Ghostty",
                windowTitle: "Check gh connection | project-c", documentURL: "file:///tmp/project-c/")))
    guard case .extended(let merged, _) = registry.reconcile(more, existing: [highlight]) else {
        Issue.record("expected an extension")
        return
    }
    #expect(merged.quote.hasSuffix("painted on the original"))
}

@Test func toolOutputInACodexWindowIsNotMistakenForAMessage() throws {
    let home = try fakeCodexHome(id: "01a23832-0000-7000-8000-000000000001", cwd: "/tmp/project-c", messages: sampleMessages)
    defer { try? FileManager.default.removeItem(at: home) }
    let registry = AdapterRegistry.standard(
        claudeHome: FileManager.default.temporaryDirectory.appendingPathComponent("hl-no-claude"), messagesDatabase: nil, codexHome: home)
    // Text that exists only in a tool-output line of the session file.
    let context = CaptureContext(
        quote: "ignored i have this idea for a piece of software", appBundleID: "com.mitchellh.ghostty", appName: "Ghostty",
        windowTitle: "Check gh connection", documentURL: "file:///tmp/project-c/")
    let highlight = try #require(registry.capture(context))
    #expect(highlight.adapterID == "generic")
}

@Test func runningProcessesAreFoundByTheFilesTheyHoldOpen() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hl-held-\(UUID().uuidString)").resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("rollout-held.jsonl")
    try "x".write(to: file, atomically: true, encoding: .utf8)
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    // The temporary folder is reached through a symlink; the lookup must see through it.
    let holders = ProcessFiles.holders(ofFilesUnder: directory.path)
    #expect(holders.contains(where: { $0.pid == getpid() && $0.path.hasSuffix("/rollout-held.jsonl") }))
    #expect(ProcessFiles.holders(ofFilesUnder: "/nonexistent-folder-for-test").isEmpty)
}

@Test func filesInASiblingFolderWithTheSamePrefixAreNotHeldUnderIt() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("hl-sib-\(UUID().uuidString)").resolvingSymlinksInPath()
    let sessions = base.appendingPathComponent("sessions")
    let sibling = base.appendingPathComponent("sessions-old")
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let file = sibling.appendingPathComponent("rollout-sibling.jsonl")
    try "x".write(to: file, atomically: true, encoding: .utf8)
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    #expect(ProcessFiles.holders(ofFilesUnder: sibling.path).contains(where: { $0.pid == getpid() }))
    #expect(!ProcessFiles.holders(ofFilesUnder: sessions.path).contains(where: { $0.path.hasSuffix("/rollout-sibling.jsonl") }))
}
