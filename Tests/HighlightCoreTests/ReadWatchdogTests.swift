import Foundation
import Testing

@testable import HighlightCore

@Suite struct ReadWatchdogTests {
    // QA (2026-12-11, Fable): after a capture the app must be read at once to paint it, even while
    // benched for slow reads, or a new highlight shows up only minutes later. Pardoning one read keeps
    // the strikes, so a slow pardoned read benches it again for longer.
    @Test func aPardonedAppIsReadOnceButKeepsItsStrikes() {
        var watchdog = ReadWatchdog(hangAfter: 0.8, benchFor: 15, longestBench: 120)
        watchdog.record(42, seconds: 1.2, now: 100)
        #expect(!watchdog.allows(42, now: 101))
        watchdog.pardon(42)
        #expect(watchdog.allows(42, now: 101))
        watchdog.record(42, seconds: 1.2, now: 102)
        #expect(!watchdog.allows(42, now: 102 + 29))  // second strike: 30 s
        #expect(watchdog.allows(42, now: 102 + 30.1))
    }

    @Test func aQuickAppIsAlwaysRead() {
        var watchdog = ReadWatchdog()
        watchdog.record(42, seconds: 0.05, now: 0)
        #expect(watchdog.allows(42, now: 0.01))
    }

    @Test func anAppThatHangsIsBenchedThenTriedAgain() {
        var watchdog = ReadWatchdog(hangAfter: 0.8, benchFor: 15)
        let benched = watchdog.record(42, seconds: 1.2, now: 100)
        #expect(benched)
        #expect(!watchdog.allows(42, now: 101))
        #expect(!watchdog.allows(42, now: 114))
        #expect(watchdog.allows(42, now: 115.1))
        // Other apps are not held up by it.
        #expect(watchdog.allows(7, now: 101))
    }

    @Test func anAppThatKeepsHangingIsBenchedLongerUntilItRecovers() {
        var watchdog = ReadWatchdog(hangAfter: 0.8, benchFor: 15, longestBench: 120)
        watchdog.record(42, seconds: 2, now: 0)
        watchdog.record(42, seconds: 2, now: 16)
        #expect(!watchdog.allows(42, now: 16 + 29))
        #expect(watchdog.allows(42, now: 16 + 30.1))
        for strike in 0..<10 { watchdog.record(42, seconds: 2, now: 1000 + Double(strike) * 200) }
        #expect(watchdog.allows(42, now: 2800 + 120.1))
        // A quick read clears its record.
        watchdog.record(42, seconds: 0.1, now: 3000)
        watchdog.record(42, seconds: 2, now: 3001)
        #expect(watchdog.allows(42, now: 3001 + 15.1))
    }
}
