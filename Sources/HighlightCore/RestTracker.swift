import CoreGraphics
import Foundation

/// Decides when a terminal window's highlights should step aside because its text is moving,
/// and when they may come back. Text moves while an agent works (its output pushes lines up)
/// and while plain output streams; highlights drawn over moving text trail it and look broken.
///
/// Signs of motion, any of which is enough:
///   - the window title shows an agent working (a spinner glyph), heard as it changes or read;
///   - the window was skipped because its title showed work;
///   - the work ended less than `settleAfterWork` ago, so the last output may still be landing;
///   - the highlights' own positions changed since the previous read.
public struct RestTracker: Sendable {
    public static let settleAfterWork: TimeInterval = 1.5

    private var working = Set<UInt32>()
    private var workEndedAt: [UInt32: Date] = [:]
    private var lastRects: [UInt32: [CGRect]] = [:]
    private var steadyReads: [UInt32: Int] = [:]

    public init() {}

    /// The window was skipped this beat because its title showed an agent working.
    public mutating func busy(_ window: UInt32) {
        working.insert(window)
    }

    /// The window was read, so its title did not show work. `rects` are its terminal highlights'
    /// places, or nil if it has none. Returns true when this read is what ended a spell of work.
    @discardableResult
    public mutating func read(_ window: UInt32, rects: [CGRect]?, now: Date) -> Bool {
        let ended = endWork(window, now: now)
        guard let rects else { return ended }
        steadyReads[window] = lastRects[window] == rects ? (steadyReads[window] ?? 0) + 1 : 0
        lastRects[window] = rects
        return ended
    }

    /// The window's title changed to `title`. Returns true when this ended a spell of work.
    @discardableResult
    public mutating func title(_ window: UInt32, _ title: String, now: Date) -> Bool {
        if TerminalAdapter.showsAgentWork(title) {
            working.insert(window)
            return false
        }
        return endWork(window, now: now)
    }

    private mutating func endWork(_ window: UInt32, now: Date) -> Bool {
        guard working.remove(window) != nil else { return false }
        workEndedAt[window] = now
        return true
    }

    /// Whether the window's terminal highlights should be stepped aside right now.
    public func isMoving(_ window: UInt32, hasTerminalMarks: Bool, title: String, now: Date) -> Bool {
        guard hasTerminalMarks else { return false }
        // The whole time an agent is working counts, not only the moments its spinner ticks.
        if working.contains(window) || TerminalAdapter.showsAgentWork(title) { return true }
        if now.timeIntervalSince(workEndedAt[window] ?? .distantPast) < Self.settleAfterWork { return true }
        return (steadyReads[window] ?? 0) < 1
    }

    public func isWorking(_ window: UInt32) -> Bool { working.contains(window) }

    /// Drops what is known about windows that are gone.
    public mutating func forget(allBut windows: Set<UInt32>) {
        working = working.intersection(windows)
        workEndedAt = workEndedAt.filter { windows.contains($0.key) }
        lastRects = lastRects.filter { windows.contains($0.key) }
        steadyReads = steadyReads.filter { windows.contains($0.key) }
    }
}
