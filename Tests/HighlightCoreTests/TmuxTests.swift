import Foundation
import Testing

@testable import HighlightCore

// QA (Ghostty + tmux on this Mac, 2026-12-11): a Claude chat running in a tmux pane was captured but
// never painted. Claude runs on the pane's own tty (ttys069); the Ghostty window shows the tmux client's
// tty (ttys068). The window's device never equalled the session's, and the title was just "claude".

@Test func tmuxClientsShowingAPaneAreFoundFromTheirListing() {
    let listing = """
        /dev/ttys068 /dev/ttys069
        /dev/ttys067 /dev/ttys071
        /dev/ttys072 /dev/ttys069

        """
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", listing: listing) == ["ttys068", "ttys072"])
    #expect(Tmux.clientDevices(showingPaneOn: "ttys099", listing: listing) == [])
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", listing: nil) == [])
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
