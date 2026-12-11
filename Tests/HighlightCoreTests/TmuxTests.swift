import ApplicationServices
import Foundation
import Testing

@testable import HighlightCore

// QA (Ghostty + tmux on this Mac, 2026-12-11): a Claude chat running in a tmux pane was captured but
// never painted. Claude runs on the pane's own tty (ttys069); the Ghostty window shows the tmux client's
// tty (ttys068). The window's device never equalled the session's, and the title was just "claude".

@Test func tmuxClientsShowingAPaneComeFromTheSharedTerminalMap() {
    let answer = """
        {"version":1,"pane_tty":"ttys069","clients":[{"tty":"ttys068","session":"chat","pane":"%163","full_window":true},{"tty":"ttys072","full_window":true}],
         "reason":null,"observed_at":"2026-12-11T17:00:00Z"}
        """
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: answer) == ["ttys068", "ttys072"])
    // Unverified, unavailable or unexpected answers are no match, never a guess.
    let none = #"{"version":1,"pane_tty":"ttys069","clients":[],"reason":"detached"}"#
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: none) == [])
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: nil) == [])
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: "not json") == [])
    let otherPane = #"{"version":1,"pane_tty":"ttys070","clients":[{"tty":"ttys068","full_window":true}]}"#
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: otherPane) == [])
    let newerVersion = #"{"version":2,"pane_tty":"ttys069","clients":[{"tty":"ttys068","full_window":true}]}"#
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: newerVersion) == [])
    let pathTTY = #"{"version":1,"pane_tty":"ttys069","clients":[{"tty":"/dev/ttys068","full_window":true}]}"#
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
    // That answer predates full_window: without proof the pane fills the client's window, no match.
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: mapped) == [])
    let notAPane = #"{"version": 1, "pane_tty": "ttys099", "clients": [], "observed_at": 1797008440.6688251, "reason": "not-a-pane"}"#
    #expect(Tmux.clientDevices(showingPaneOn: "ttys099", mapOutput: notAPane) == [])
}

@Test func theSharedTerminalMapsRealFullWindowAnswerIsRead() {
    // Recorded from the candidate terminal_map.py with full_window, on this Mac, 2026-12-11.
    let mapped = """
        {"version": 1, "pane_tty": "ttys069", "clients": [{"tty": "ttys068", "pane": "%163", "session": "$163", \
        "socket": "/private/tmp/tmux-501/default", "full_window": true}], "observed_at": 1797009108.2319438, "pane": \
        {"session": "$163", "session_name": "chat-340c3d8dc1ea432d", "window": "@163", "pane": "%163", "tty": "ttys069", \
        "pid": 98111, "pane_active": true, "window_panes": 1, "window_zoomed": false, "socket": \
        "/private/tmp/tmux-501/default"}, "reason": "mapped"}
        """
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: mapped) == ["ttys068"])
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

// Astra review of abf236d, P1: a client showing the pane in a split also shows its neighbour, whose
// text must not be painted as this session's. Only a pane that fills the client's window counts.
@Test func aClientCountsOnlyWhenThePaneFillsItsWindow() {
    let answer = """
        {"version":1,"pane_tty":"ttys069","clients":[{"tty":"ttys068","full_window":true},
        {"tty":"ttys070","full_window":false},{"tty":"ttys071"},{"tty":"ttys072","full_window":"yes"}]}
        """
    #expect(Tmux.clientDevices(showingPaneOn: "ttys069", mapOutput: answer) == ["ttys068"])
}

private final class Mapping: @unchecked Sendable {
    private let lock = NSLock()
    private var clients: [String] = []
    private var asked = 0
    func set(_ new: [String]) { lock.lock(); clients = new; lock.unlock() }
    func answer(_ pane: String) -> [String] { lock.lock(); defer { lock.unlock() }; asked += 1; return pane == "ttys069" ? clients : [] }
    var calls: Int { lock.lock(); defer { lock.unlock() }; return asked }
}

private func tmuxFixture(_ mapping: Mapping) throws -> (AdapterRegistry, Highlight, String, FakeClaudeHome) {
    let fake = try FakeClaudeHome()
    try fake.addSession(id: "sess-t", cwd: "/tmp/project-t", title: "Mapping keyboard shortcuts", messages: sampleMessages)
    let adapter = AgentSessionAdapter(
        id: "claude-code", source: OnPane(base: ClaudeSessionIndex(home: fake.home)), tmuxClients: { mapping.answer($0) })
    let registry = AdapterRegistry(adapters: [TerminalAdapter(children: [adapter]), GenericAdapter()])
    let screen = renderForTerminal(sampleMessages[3].1, width: 400)
    let quote = "The highlight lives in your database, and whether"
    let range = try #require(screen.range(of: quote))
    let highlight = try #require(
        registry.capture(
            CaptureContext(
                quote: quote, prefix: String(screen[..<range.lowerBound].suffix(200)), suffix: String(screen[range.upperBound...].prefix(200)),
                appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: "claude", documentURL: nil)))
    return (registry, highlight, screen, fake)
}

// Astra review of abf236d, P1: switching a tmux client to another session keeps its tty. The pane it
// shows is asked fresh for every decision, so the switch is seen at once.
@Test func aClientSwitchedToAnotherSessionStopsMatchingAtOnce() throws {
    let mapping = Mapping()
    mapping.set(["ttys068"])
    let (registry, highlight, screen, fake) = try tmuxFixture(mapping)
    defer { fake.remove() }
    var window = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "claude", documentURL: nil, fragments: [screen])
    window.terminalDevice = "ttys068"
    #expect(registry.paintMatches([highlight], in: window).count == 1)
    mapping.set([])  // the client now shows another session, with the same words on screen
    #expect(registry.paintMatches([highlight], in: window).isEmpty)
}

@Test func aWindowOnTheSessionsOwnTerminalNeverAsksTmux() throws {
    let mapping = Mapping()
    let (registry, highlight, screen, fake) = try tmuxFixture(mapping)
    defer { fake.remove() }
    var window = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "claude", documentURL: nil, fragments: [screen])
    window.terminalDevice = "ttys069"
    #expect(registry.paintMatches([highlight], in: window).count == 1)
    #expect(mapping.calls == 0)
}

// Astra review, P2: adapters built for tests must not reach the user's real tmux or Star Command map.
@Test func anAdapterBuiltFromASourceAsksNoRealTmuxUnlessGivenOne() {
    let adapter = AgentSessionAdapter(id: "claude-code", source: ClaudeSessionIndex(home: URL(fileURLWithPath: "/nonexistent")))
    #expect(adapter.tmuxClients("ttys069") == [])
}

// Astra review, P2: a helper's output is read while it runs, and one deadline covers all of it.
@Test func aHelpersLargeOutputIsReadWhileItRuns() {
    let output = TerminalProcess.output(of: "/usr/bin/python3", ["-c", "import sys; sys.stdout.write('x' * (1 << 20))"])
    #expect(output?.count == 1 << 20)
}

@Test func aHelperThatLeavesItsOutputOpenIsGivenUpAtTheDeadline() {
    let started = Date()
    let output = TerminalProcess.output(
        of: "/usr/bin/python3",
        ["-c", "import subprocess, sys; print('hi', flush=True); subprocess.Popen(['/bin/sleep', '3'])"], timeout: 0.5)
    #expect(Date().timeIntervalSince(started) < 1.5)
    #expect(output == nil)
}

// Astra re-review, P1: painting keeps matches for unchanged text, which must not also keep the
// decision that the window shows the session. Kept matches are checked again before use.
@Test func keptMatchesAreCheckedAgainstTheSessionBeforeUse() throws {
    let mapping = Mapping()
    mapping.set(["ttys068"])
    let (registry, highlight, screen, fake) = try tmuxFixture(mapping)
    defer { fake.remove() }
    var window = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "claude", documentURL: nil, fragments: [screen])
    window.terminalDevice = "ttys068"
    let reading = WindowReading(
        snapshot: window, elements: [], window: AXUIElementCreateSystemWide(), frame: .zero, processID: 0, windowID: 987_654)
    let paint = { PaintComputer.remembered(for: reading, highlights: [highlight], registry: registry) }
    #expect(paint().count == 1)
    mapping.set([])  // the same client now shows another session, with the same text
    #expect(paint().isEmpty)
}

// Astra re-review, P2: a helper that closes its output but keeps running is given up at the deadline.
@Test func aHelperThatClosesItsOutputButKeepsRunningIsGivenUpAtTheDeadline() {
    let started = Date()
    let output = TerminalProcess.output(of: "/usr/bin/python3", ["-c", "import os, time; os.close(1); time.sleep(3)"], timeout: 0.3)
    #expect(Date().timeIntervalSince(started) < 1.2)
    #expect(output == nil)
}

// Astra third pass, P1: paint brought back after a scroll is found by the exact painted text, which
// says nothing about which session the window shows now. It is checked like any other match.
@Test func paintBroughtBackAfterAScrollIsCheckedAgainstTheSession() throws {
    let mapping = Mapping()
    mapping.set(["ttys068"])
    let (registry, highlight, screen, fake) = try tmuxFixture(mapping)
    defer { fake.remove() }
    var window = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "claude", documentURL: nil, fragments: [screen])
    window.terminalDevice = "ttys068"
    let painted = try #require(registry.paintMatches([highlight], in: window).first?.range)
    let scrolled = "a new line\n" + screen
    #expect(PaintComputer.refound(painted, from: screen, highlight: highlight, in: window, now: scrolled, registry: registry) != nil)
    mapping.set([])  // the client switched to another session while it scrolled
    #expect(PaintComputer.refound(painted, from: screen, highlight: highlight, in: window, now: scrolled, registry: registry) == nil)
}

// Astra third pass, P2: highlights in one session ask the map once per read of a window, not once each.
@Test func highlightsInOneSessionAskTheMapOncePerRead() throws {
    let mapping = Mapping()
    mapping.set(["ttys068"])
    let (registry, highlight, screen, fake) = try tmuxFixture(mapping)
    defer { fake.remove() }
    var window = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "claude", documentURL: nil, fragments: [screen])
    window.terminalDevice = "ttys068"
    var second = highlight
    second.id = "second"
    var third = highlight
    third.id = "third"
    _ = registry.paintMatches([highlight, second, third], in: window)
    #expect(mapping.calls == 1)
}

// Astra fourth pass, P2: an answer shared within a read belongs to the adapter that asked: another
// adapter with its own lookup, on the same tty, must ask its own.
@Test func adaptersWithTheirOwnLookupsDoNotShareAnswers() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-t", cwd: "/tmp/project-t", title: "Mapping keyboard shortcuts", messages: sampleMessages)
    let allow = AgentSessionAdapter(id: "allow", source: OnPane(base: ClaudeSessionIndex(home: fake.home)), tmuxClients: { _ in ["ttys068"] })
    let deny = AgentSessionAdapter(id: "deny", source: OnPane(base: ClaudeSessionIndex(home: fake.home)), tmuxClients: { _ in [] })
    let registry = AdapterRegistry(adapters: [TerminalAdapter(children: [allow, deny]), GenericAdapter()])
    let screen = renderForTerminal(sampleMessages[3].1, width: 400)
    let quote = "The highlight lives in your database, and whether"
    let range = try #require(screen.range(of: quote))
    var first = try #require(
        registry.capture(
            CaptureContext(
                quote: quote, prefix: String(screen[..<range.lowerBound].suffix(200)), suffix: String(screen[range.upperBound...].prefix(200)),
                appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: "claude", documentURL: nil)))
    first.adapterID = "allow"
    var second = first
    second.id = "second"
    second.adapterID = "deny"
    var window = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "claude", documentURL: nil, fragments: [screen])
    window.terminalDevice = "ttys068"
    #expect(registry.paintMatches([first, second], in: window).map(\.highlightID) == [first.id])
}

// Live check with the shared map (2026-12-11): the outer Ghostty window keeps the folder and title of
// the shell that ran `tmux attach`, so neither matched the session and the window was never read.
// A session that a tmux client shows full-window lets windows through to be read; painting still
// needs the window's own device to be that client.
@Test func aWindowAttachedToTheSessionsPaneIsReadWhateverItsTitleAndFolder() throws {
    let mapping = Mapping()
    mapping.set(["ttys014"])
    let (registry, highlight, _, fake) = try tmuxFixture(mapping)
    defer { fake.remove() }
    #expect(registry.couldAppear([highlight], inWindowTitled: "Terminal mapping live check", documentURL: "file:///tmp/elsewhere/"))
    mapping.set([])
    #expect(!registry.couldAppear([highlight], inWindowTitled: "Terminal mapping live check", documentURL: "file:///tmp/elsewhere/"))
}

// Astra sixth pass, P1: what discovery learned before a window's text was read is never proof for
// that text. Matching asks again after the read.
@Test func discoveryNeverAuthorisesTheTextReadAfterIt() throws {
    let mapping = Mapping()
    mapping.set(["ttys068"])
    let (registry, highlight, screen, fake) = try tmuxFixture(mapping)
    defer { fake.remove() }
    #expect(registry.couldAppear([highlight], inWindowTitled: "elsewhere", documentURL: "file:///tmp/elsewhere/"))
    mapping.set([])  // the client switched while windows were being read
    var window = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "elsewhere", documentURL: "file:///tmp/elsewhere/", fragments: [screen])
    window.terminalDevice = "ttys068"
    #expect(registry.paintMatches([highlight], in: window).isEmpty)
}

// Astra sixth pass, P2: in the app, discovery is answered from what was last learned and refreshed in
// the background, so a paint pass never waits on the map to decide which windows to read.
@Test func backgroundDiscoveryNeverWaitsOnTheMap() async throws {
    let answers = BackgroundAnswers(lifetime: 1)
    let started = Date()
    let first = answers.value(for: "ttys069") {
        Thread.sleep(forTimeInterval: 0.3)
        return ["ttys068"]
    }
    #expect(first == nil)  // nothing learned yet: the window is not read this pass
    #expect(Date().timeIntervalSince(started) < 0.1)
    try await Task.sleep(nanoseconds: 500_000_000)
    #expect(answers.value(for: "ttys069") { ["never asked"] } == ["ttys068"])
}

// Astra sixth pass, P2: a registry over a given Claude home (tests) asks no live tmux.
@Test func aRegistryOverAGivenHomeAsksNoLiveTmux() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    let registry = AdapterRegistry.standard(claudeHome: fake.home, messagesDatabase: nil, codexHome: noCodex)
    let adapters = registry.adapters.flatMap { $0.children }.compactMap { $0 as? AgentSessionAdapter }
    #expect(!adapters.isEmpty)
    #expect(adapters.allSatisfy { $0.tmuxClients("ttys069").isEmpty && !$0.discoversInBackground })
}

// QA (2026-12-11, Astra): one chat resumed in a second terminal is registered twice, by two live
// processes. Counting it as two sessions made every passage "ambiguous", so captures fell to the generic
// adapter and were never painted. One conversation is one candidate, whatever runs it.
@Test func aChatRunningInTwoTerminalsIsOneSession() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-twice", cwd: "/tmp/project-twice", title: "Mapping keyboard shortcuts", messages: sampleMessages)
    let second: [String: Any] = ["pid": Int(ProcessInfo.processInfo.processIdentifier), "sessionId": "sess-twice", "cwd": "/tmp/project-twice"]
    try JSONSerialization.data(withJSONObject: second).write(to: fake.home.appendingPathComponent("sessions/99999.json"))
    let registry = AdapterRegistry.standard(claudeHome: fake.home, messagesDatabase: nil, codexHome: noCodex)
    let screen = renderForTerminal(sampleMessages[3].1, width: 400)
    let quote = "The highlight lives in your database, and whether"
    let range = try #require(screen.range(of: quote))
    let highlight = try #require(
        registry.capture(
            CaptureContext(
                quote: quote, prefix: String(screen[..<range.lowerBound].suffix(200)), suffix: String(screen[range.upperBound...].prefix(200)),
                appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: "✳ Mapping keyboard shortcuts",
                documentURL: "file:///tmp/project-twice/")))
    #expect(highlight.adapterID == "claude-code")
    #expect(highlight.precision == .message)
}

// QA (2026-12-11, Astra): generic highlights are never painted, yet made every window be read.
@Test func aHighlightThatIsNeverPaintedReadsNoWindows() {
    let generic = Highlight(
        id: "g", createdAt: Date(), quote: "words", prefix: "", suffix: "", appBundleID: "com.mitchellh.ghostty", appName: "Ghostty",
        windowTitle: "anything", url: nil, adapterID: "generic", adapterVersion: 1, precision: .app,
        locator: #"{"bundleID":"com.mitchellh.ghostty"}"#)
    let registry = AdapterRegistry(adapters: [GenericAdapter()])
    #expect(!registry.couldAppear([generic], inWindowTitled: "anything", documentURL: nil))
}

// Astra review of 778e057, P1: when one chat's registrations disagree on folder, merging them must keep
// the best evidence, so a different chat with the same words is never made the only match.
@Test func mergingAChatsRegistrationsKeepsItsBestEvidence() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-a", cwd: "/tmp/old-directory", title: "Shared title", messages: sampleMessages)
    try fake.addSession(id: "sess-b", cwd: "/tmp/current-directory", title: "Shared title", messages: sampleMessages)
    let pid = Int(ProcessInfo.processInfo.processIdentifier)
    for (name, cwd) in [("0-a-old", "/tmp/old-directory"), ("1-a-current", "/tmp/current-directory")] {
        let registration: [String: Any] = ["pid": pid, "sessionId": "sess-a", "cwd": cwd]
        try JSONSerialization.data(withJSONObject: registration).write(to: fake.home.appendingPathComponent("sessions/\(name).json"))
    }
    try? FileManager.default.removeItem(at: fake.home.appendingPathComponent("sessions/sess-a.json"))
    let registry = AdapterRegistry.standard(claudeHome: fake.home, messagesDatabase: nil, codexHome: noCodex)
    let screen = renderForTerminal(sampleMessages[3].1, width: 400)
    let quote = "The highlight lives in your database, and whether"
    let range = try #require(screen.range(of: quote))
    let highlight = try #require(
        registry.capture(
            CaptureContext(
                quote: quote, prefix: String(screen[..<range.lowerBound].suffix(200)), suffix: String(screen[range.upperBound...].prefix(200)),
                appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: "✳ Shared title",
                documentURL: "file:///tmp/current-directory/")))
    #expect(highlight.adapterID != "claude-code")  // A and B are tied: never guess
}
