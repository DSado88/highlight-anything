import Foundation

/// Keeps one slow app from holding up the paint of every other.
///
/// An app whose window takes too long to read (Outlook while its Copilot pane loads, any app that
/// has stopped answering) is left alone for a while, longer each time it happens again, and tried
/// again afterwards. Its paint stays as it was meanwhile.
public struct ReadWatchdog: Sendable {
    public var hangAfter: TimeInterval
    public var benchFor: TimeInterval
    public var longestBench: TimeInterval
    private var benchedUntil: [pid_t: TimeInterval] = [:]
    private var strikes: [pid_t: Int] = [:]

    public init(hangAfter: TimeInterval = 0.8, benchFor: TimeInterval = 15, longestBench: TimeInterval = 120) {
        self.hangAfter = hangAfter
        self.benchFor = benchFor
        self.longestBench = longestBench
    }

    public func allows(_ pid: pid_t, now: TimeInterval) -> Bool { now >= (benchedUntil[pid] ?? -.infinity) }

    /// Lets the app be read once more now, as after a capture that must be painted. Its strikes stay,
    /// so if that read is slow too it is benched again, for longer.
    public mutating func pardon(_ pid: pid_t) { benchedUntil[pid] = nil }

    /// Records how long a read of the app took. True if this read got it benched.
    @discardableResult
    public mutating func record(_ pid: pid_t, seconds: TimeInterval, now: TimeInterval) -> Bool {
        guard seconds > hangAfter else {
            strikes[pid] = nil
            return false
        }
        let strike = (strikes[pid] ?? 0) + 1
        strikes[pid] = strike
        benchedUntil[pid] = now + min(longestBench, benchFor * pow(2, Double(strike - 1)))
        return true
    }
}
