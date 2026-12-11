import Foundation
import Testing

@testable import HighlightCore

// QA (Ghostty + tmux on this Mac, 2026-12-11): a Claude chat running in a tmux pane was captured but
// never painted. Claude runs on the pane's own tty (ttys069); the Ghostty window shows the tmux client's
// tty (ttys068). The window's device never equalled the session's, and the title was just "claude".

@Test func tmuxClientsShowingAPaneComeFromTheSharedTerminalMap() {
    let answer = """
        {"version":1,"pane_tty":"ttys069","clients":[{"tty":"ttys068","session":"chat","pane":"%163"},{"tty":"ttys072"}],
         "reason":null,"observed_at":"2026-12-11T17:00:00Z"}
        """
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: answer) == ["ttys068", "ttys072"])
    // Unverified, unavailable or unexpected answers are no match, never a guess.
    let none = #"{"version":1,"pane_tty":"ttys069","clients":[],"reason":"detached"}"#
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: none) == [])
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: nil) == [])
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: "not json") == [])
    let otherPane = #"{"version":1,"pane_tty":"ttys070","clients":[{"tty":"ttys068"}]}"#
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: otherPane) == [])
    let newerVersion = #"{"version":2,"pane_tty":"ttys069","clients":[{"tty":"ttys068"}]}"#
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: newerVersion) == [])
    let pathTTY = #"{"version":1,"pane_tty":"ttys069","clients":[{"tty":"/dev/ttys068"}]}"#
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: pathTTY) == [])
}

@Test func theSharedTerminalMapsRealAnswerIsRead() {
    // Recorded from Star Command's candidate terminal_map.py on this Mac, 2026-12-11.
    let mapped = """
        {"version": 1, "pane_tty": "ttys069", "clients": [{"tty": "ttys068", "pane": "%163", "session": "$163", \
        "socket": "/private/tmp/tmux-501/default"}], "observed_at": 1797008440.620688, "pane": {"session": "$163", \
        "session_name": "chat-340c3d8dc1ea432d", "window": "@163", "pane": "%163", "tty": "ttys069", "pid": 98111, \
        "socket": "/private/tmp/tmux-501/default"}, "reason": "mapped"}
        """
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: mapped) == ["ttys068"])
    let notAPane = #"{"version": 1, "pane_tty": "ttys099", "clients": [], "observed_at": 1797008440.6688251, "reason": "not-a-pane"}"#
    #expect(Tmux.clientDevices(showingPaneOn: "ttys099", mapOutput: notAPane) == [])
}

@Test func theSharedTerminalMapIsAskedForExactlyThePane() {
    let arguments = Tmux.mapArguments(paneDevice: "ttys069")
    #expect(arguments.last(where: { $0.hasSuffix("terminal_map.py") }) != nil)
    #expect(Array(arguments.suffix(4)) == ["clients", "--pane-tty", "ttys069", "--json"])
}

private struct OnPane: AgentSessionSource {
    var base: ClaudeSessionIndex
    func candidates(workingDirectory: String?) -> [ClaudeSessionCandidate] { base.candidates(workingDirectory: workingDirectory) }
    func read(_ path: URL) throws -> ClaudeTranscript { try base.read(path) }
    func find(sessionID: String, workingDirectory: String?) -> URL? { base.find(sessionID: sessionID, workingDirectory: workingDirectory) }
    func livePID(sessionID: String) -> Int32? { base.livePID(sessionID: sessionID) }
    func resumeCommand(sessionID: String) -> String { base.resumeCommand(sessionID: sessionID) }
    var titleIdentifiesWindow: Bool { true }
    func currentTitle(sessionPath: String) -> String? { base.currentTitle(sessionPath: sessionPath) }
    func terminalDevice(sessionID: String) -> String? { sessionID == "sess-t" ? "ttys069" : nil }
}

@Test func aSessionInATmuxPaneIsMatchedToTheWindowOfTheClientShowingThatPane() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-t", cwd: "/tmp/project-t", title: "Mapping keyboard shortcuts", messages: sampleMessages)
    let adapter = AgentSessionAdapter(
        id: "claude-code", source: OnPane(base: ClaudeSessionIndex(home: fake.home)),
        tmuxClients: { $0 == "ttys069" ? ["ttys068"] : [] })
    let registry = AdapterRegistry(adapters: [TerminalAdapter(children: [adapter]), GenericAdapter()])
    let screen = renderForTerminal(sampleMessages[3].1, width: 400)
    let quote = "The highlight lives in your database, and whether"
    let range = try #require(screen.range(of: quote))
    let highlight = try #require(
        registry.capture(
            CaptureContext(
                quote: quote, prefix: String(screen[..<range.lowerBound].suffix(200)), suffix: String(screen[range.upperBound...].prefix(200)),
                appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: "claude", documentURL: nil)))
    var window = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "claude", documentURL: nil, fragments: [screen])
    window.terminalDevice = "ttys068"  // the tmux client showing the session's pane
    #expect(registry.paintMatches([highlight], in: window).count == 1)
    window.terminalDevice = "ttys067"  // a client showing another pane, with the same words
    #expect(registry.paintMatches([highlight], in: window).isEmpty)
    window.terminalDevice = "ttys069"  // the pane itself (not in tmux) still counts
    #expect(registry.paintMatches([highlight], in: window).count == 1)
}

@Test func aWindowOfTheSameSizeAsAnotherIsToldApartByTheTerminalsItsAppListsForIt() {
    var a = TerminalGrid(columns: 159, rows: 42, pixelWidth: 1274, pixelHeight: 718)
    a.device = "ttys067"
    var b = a
    b.device = "ttys068"
    let frame = CGRect(x: 0, y: 0, width: 1278, height: 722)
    let padding = CGPoint(x: 2, y: 2)
    #expect(TerminalGrid.device(lines: 42, frame: frame, scale: 1, padding: padding, among: [a, b]) == nil)
    #expect(TerminalGrid.device(lines: 42, frame: frame, scale: 1, padding: padding, among: [a, b], within: ["ttys068"]) == "ttys068")
    // The app's list narrows the sizes; it never names a terminal whose size does not fit.
    #expect(TerminalGrid.device(lines: 42, frame: frame, scale: 1, padding: padding, among: [a], within: ["ttys068"]) == nil)
}

@Test func ghosttyWindowListingGivesTheTerminalsOfWindowsWithATitle() {
    let listing = "claude\t/dev/ttys068\nclaude\t/dev/ttys070\nSoven\t/dev/ttys012\n"
    #expect(GhosttyTerminals.devices(inWindowsTitled: "claude", listing: listing) == ["ttys068", "ttys070"])
    #expect(GhosttyTerminals.devices(inWindowsTitled: "nothing", listing: listing) == [])
}
