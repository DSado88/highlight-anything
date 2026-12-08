import CoreGraphics
import Foundation

/// Answers kept for a short while, an answer of none included. Safe to share between threads.
public final class Expiring<Key: Hashable, Value>: @unchecked Sendable {
    public let lifetime: TimeInterval
    private let lock = NSLock()
    private var kept: [Key: (at: TimeInterval, value: Value)] = [:]

    public init(lifetime: TimeInterval) { self.lifetime = lifetime }

    /// The kept answer for `key`, or a new one from `make` once the kept one is `lifetime` old.
    public func value(for key: Key, now: TimeInterval = ProcessInfo.processInfo.systemUptime, make: () -> Value) -> Value {
        lock.lock()
        if let entry = kept[key], now - entry.at < lifetime {
            lock.unlock()
            return entry.value
        }
        lock.unlock()
        // Made outside the lock: two threads may both make it, which costs time but is never wrong.
        let value = make()
        lock.lock()
        kept[key] = (now, value)
        if kept.count > 256 { kept = kept.filter { now - $0.value.at < lifetime } }
        lock.unlock()
        return value
    }
}

/// Decides whether an app's windows need reading again. A window whose pixels are watched and have
/// not changed since its last read shows the same text in the same places, so reading it again
/// would find exactly what was found before.
public struct ReadGate {
    /// An app is read at least this often even when nothing on screen changed, in case a change
    /// was missed (a stream that stalled without saying so).
    public static let longestSkip: TimeInterval = 10

    private var last: [pid_t: (at: TimeInterval, frames: [CGWindowID: Int])] = [:]

    public init() {}

    /// `windows` are the app's windows on screen now; `frames` counts the frames seen for a window,
    /// nil when its pixels are not watched.
    public func needsRead(_ app: pid_t, windows: [CGWindowID], frames: (CGWindowID) -> Int?, now: TimeInterval) -> Bool {
        guard let last = last[app], !windows.isEmpty, now - last.at < Self.longestSkip,
            Set(windows) == Set(last.frames.keys)
        else { return true }
        return windows.contains { window in
            guard let count = frames(window) else { return true }
            return count != last.frames[window]
        }
    }

    /// Records a read that began when the frame counts were these.
    public mutating func read(_ app: pid_t, windows: [CGWindowID], frames: (CGWindowID) -> Int?, now: TimeInterval) {
        var counts: [CGWindowID: Int] = [:]
        for window in windows { counts[window] = frames(window) ?? -1 }
        last[app] = (now, counts)
    }

    public mutating func forget(_ app: pid_t) { last[app] = nil }
}
