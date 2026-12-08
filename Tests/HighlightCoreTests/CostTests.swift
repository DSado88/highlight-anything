import Foundation
import Testing

@testable import HighlightCore

// What painting costs. Measured on this Mac: most of a busy minute went to finding which terminal a
// Claude Code session runs on, per highlight, per window, per read (listing the session registry,
// then scanning /dev for the device's name), and to re-reading windows whose pixels had not changed.

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.lock(); count += 1; lock.unlock() }
    var total: Int { lock.lock(); defer { lock.unlock() }; return count }
}

private struct CountingSource: AgentSessionSource {
    var base: ClaudeSessionIndex
    var device: String
    var calls: Calls
    func candidates(workingDirectory: String?) -> [ClaudeSessionCandidate] { base.candidates(workingDirectory: workingDirectory) }
    func read(_ path: URL) throws -> ClaudeTranscript { try base.read(path) }
    func find(sessionID: String, workingDirectory: String?) -> URL? { base.find(sessionID: sessionID, workingDirectory: workingDirectory) }
    func livePID(sessionID: String) -> Int32? { base.livePID(sessionID: sessionID) }
    func resumeCommand(sessionID: String) -> String { base.resumeCommand(sessionID: sessionID) }
    var titleIdentifiesWindow: Bool { true }
    func currentTitle(sessionPath: String) -> String? { base.currentTitle(sessionPath: sessionPath) }
    func terminalDevice(sessionID: String) -> String? {
        calls.add()
        return device
    }
}

private func terminalHighlight(_ registry: AdapterRegistry, title: String) throws -> (Highlight, String) {
    let screen = renderForTerminal(sampleMessages[3].1, width: 400)
    let quote = "The highlight lives in your database, and whether"
    let range = try #require(screen.range(of: quote))
    let highlight = try #require(
        registry.capture(
            CaptureContext(
                quote: quote, prefix: String(screen[..<range.lowerBound].suffix(200)), suffix: String(screen[range.upperBound...].prefix(200)),
                appBundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: title, documentURL: "file:///tmp/project-e/")))
    return (highlight, screen)
}

@Test func aWindowNamedForItsSessionNeverAsksWhichTerminalTheSessionIsOn() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-e", cwd: "/tmp/project-e", title: "Painting cost investigation", messages: sampleMessages)
    let calls = Calls()
    let adapter = AgentSessionAdapter(
        id: "claude-code", source: CountingSource(base: ClaudeSessionIndex(home: fake.home), device: "ttys005", calls: calls))
    let registry = AdapterRegistry(adapters: [TerminalAdapter(children: [adapter]), GenericAdapter()])
    let (highlight, screen) = try terminalHighlight(registry, title: "✳ Painting cost investigation")
    var window = WindowSnapshot(
        appBundleID: "com.mitchellh.ghostty", title: "✳ Painting cost investigation", documentURL: "file:///tmp/project-e/", fragments: [screen])
    window.terminalDevice = "ttys005"
    #expect(registry.paintMatches([highlight], in: window).count == 1)
    #expect(calls.total == 0)
}

@Test func aSessionsTerminalIsLookedUpOnceForManyReads() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    try fake.addSession(id: "sess-f", cwd: "/tmp/project-e", title: "Painting cost investigation", messages: sampleMessages)
    let calls = Calls()
    let adapter = AgentSessionAdapter(
        id: "claude-code", source: CountingSource(base: ClaudeSessionIndex(home: fake.home), device: "ttys005", calls: calls))
    let registry = AdapterRegistry(adapters: [TerminalAdapter(children: [adapter]), GenericAdapter()])
    let (highlight, screen) = try terminalHighlight(registry, title: "documents")
    var window = WindowSnapshot(appBundleID: "com.mitchellh.ghostty", title: "documents", documentURL: "file:///tmp/project-e/", fragments: [screen])
    window.terminalDevice = "ttys005"
    for _ in 0..<5 {
        #expect(AdapterRegistry(adapters: [TerminalAdapter(children: [adapter]), GenericAdapter()]).paintMatches([highlight], in: window).count == 1)
    }
    #expect(calls.total == 1)
}

@Test func anExpiringCacheKeepsAnswersIncludingNoneUntilTheyAreOld() {
    let cache = Expiring<String, String?>(lifetime: 2)
    var computed = 0
    func lookup(_ now: TimeInterval) -> String? {
        cache.value(for: "s", now: now) {
            computed += 1
            return nil
        }
    }
    _ = lookup(0)
    _ = lookup(1.9)
    #expect(computed == 1)
    _ = lookup(2.1)
    #expect(computed == 2)
}

// MARK: Reading only what can have changed

@Test func anAppWhoseWindowsAreAllWatchedAndStillIsNotReadAgain() {
    var gate = ReadGate()
    #expect(gate.needsRead(1, windows: [10], frames: { _ in 7 }, now: 0))
    gate.read(1, windows: [10], frames: { _ in 7 }, now: 0)
    #expect(!gate.needsRead(1, windows: [10], frames: { _ in 7 }, now: 1))
}

@Test func aNewFrameMeansTheAppIsReadAgain() {
    var gate = ReadGate()
    gate.read(1, windows: [10], frames: { _ in 7 }, now: 0)
    #expect(gate.needsRead(1, windows: [10], frames: { _ in 8 }, now: 1))
}

@Test func aWindowWhosePixelsAreNotWatchedIsAlwaysRead() {
    var gate = ReadGate()
    gate.read(1, windows: [10, 11], frames: { $0 == 10 ? 7 : nil }, now: 0)
    #expect(gate.needsRead(1, windows: [10, 11], frames: { $0 == 10 ? 7 : nil }, now: 1))
}

@Test func aWindowThatAppearedMeansTheAppIsReadAgain() {
    var gate = ReadGate()
    gate.read(1, windows: [10], frames: { _ in 7 }, now: 0)
    #expect(gate.needsRead(1, windows: [10, 12], frames: { _ in 7 }, now: 1))
}

@Test func anAppWithNoWindowsOnScreenIsRead() {
    var gate = ReadGate()
    gate.read(1, windows: [], frames: { _ in 7 }, now: 0)
    #expect(gate.needsRead(1, windows: [], frames: { _ in 7 }, now: 1))
}

@Test func evenAStillAppIsReadNowAndThen() {
    var gate = ReadGate()
    gate.read(1, windows: [10], frames: { _ in 7 }, now: 0)
    #expect(!gate.needsRead(1, windows: [10], frames: { _ in 7 }, now: ReadGate.longestSkip - 0.1))
    #expect(gate.needsRead(1, windows: [10], frames: { _ in 7 }, now: ReadGate.longestSkip))
}
