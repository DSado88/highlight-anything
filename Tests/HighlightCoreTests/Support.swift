import Foundation

@testable import HighlightCore

/// Deterministic random numbers, so a failing sample can be reproduced.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

func renderForTerminal(_ markdown: String, width: Int = 100, marker: String = "⏺") -> String {
    TerminalApproximation.render(markdown, width: width, marker: marker)
}

/// A throwaway `~/.claude` with one live session per transcript given.
struct FakeClaudeHome {
    let home: URL

    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("hl-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent("sessions"), withIntermediateDirectories: true)
    }

    /// `messages` are (role, text) pairs. Returns the session file.
    @discardableResult
    func addSession(
        id: String, cwd: String, title: String?, messages: [(String, String)], live: Bool = true,
        pidOffset: Int32 = 0
    ) throws -> URL {
        let directory = home.appendingPathComponent("projects/\(ClaudeSessionIndex.slug(cwd))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var lines: [String] = []
        func line(_ object: [String: Any]) throws {
            lines.append(String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self))
        }
        for (position, (role, text)) in messages.enumerated() {
            let content: Any = role == "user" ? text : [["type": "text", "text": text]]
            try line([
                "type": role, "uuid": "\(id)-m\(position)", "sessionId": id, "cwd": cwd,
                "timestamp": "2026-12-02T10:00:0\(position % 10)Z",
                "message": ["role": role, "content": content],
            ])
        }
        if let title { try line(["type": "ai-title", "aiTitle": title, "sessionId": id]) }
        let file = directory.appendingPathComponent("\(id).jsonl")
        try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        if live {
            // This test process is certainly alive, so its PID stands in for a running session.
            let pid = ProcessInfo.processInfo.processIdentifier + pidOffset
            let registry: [String: Any] = ["pid": Int(pid), "sessionId": id, "cwd": cwd]
            try JSONSerialization.data(withJSONObject: registry)
                .write(to: home.appendingPathComponent("sessions/\(id).json"))
        }
        return file
    }

    func remove() { try? FileManager.default.removeItem(at: home) }
}

/// An empty stand-in for `~/.codex`, so tests never read the real one.
let noCodex = FileManager.default.temporaryDirectory.appendingPathComponent("hl-no-codex")

let sampleMessages: [(String, String)] = [
    ("user", "i have this idea for a piece of software called highlight anything"),
    (
        "assistant",
        """
        Buildable, and Swift is the right pick: the whole thing lives on macOS Accessibility APIs, global hotkeys, and AppleScript, where Rust only adds FFI friction.

        **Capture is easy.** On Cmd+Shift+H, read the selected text from the focused element via the Accessibility API, falling back to a simulated Cmd+C when an app exposes nothing (some Electron apps).

        **Jumping back is the hard part,** because every app needs its own resolver:
        - **Browsers:** URL plus a text fragment (`#:~:text=`) scrolls to the passage and highlights it; this is the best case.
        - **Mail:** `message://` links open the exact email, but not the position inside it.
        - **[Tidbits](https://www.producthunt.com/p/tidbits):** closest on capture. Open source, select text, press a hotkey, and it saves locally.
        """
    ),
    ("user", "does this become a layer over meaning it would reserve that highlight on whatever the medium is?"),
    (
        "assistant",
        """
        Only in some places. The highlight lives in your database, and whether it also shows up painted on the original depends on whether the medium lets you draw into it.

        ## Where painting works
        - **Web pages:** yes. A browser extension can repaint your highlights every time you revisit the page.
        - **PDFs:** yes, and more durably. You can write a real highlight annotation into the file, so it shows in any PDF reader, but that modifies the file.

        So I'd build the database plus jump-back with a flash as the universal behavior, and add persistent painting for browsers and PDFs.
        """
    ),
]
