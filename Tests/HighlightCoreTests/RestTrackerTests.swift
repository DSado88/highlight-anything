import CoreGraphics
import Foundation
import Testing

@testable import HighlightCore

private let place = [CGRect(x: 10, y: 20, width: 100, height: 17)]
private let start = Date(timeIntervalSince1970: 1_900_000_000)
private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

/// The bug that left highlights hidden for good: a window whose agent was already working when
/// the app started was skipped as busy, no title change was ever heard, and nothing cleared it.
@Test func workAlreadyUnderWayEndsWhenTheWindowIsNextReadIdle() {
    var tracker = RestTracker()
    tracker.busy(7)
    tracker.busy(7)
    #expect(tracker.isMoving(7, hasTerminalMarks: true, title: "✳ Chat", now: at(0)))
    // The agent finishes; no notification was heard, but the window is read with an idle title.
    #expect(tracker.read(7, rects: place, now: at(1)) == true)
    #expect(tracker.isMoving(7, hasTerminalMarks: true, title: "✳ Chat", now: at(1.2)))  // settling
    tracker.read(7, rects: place, now: at(1.3))
    #expect(tracker.isMoving(7, hasTerminalMarks: true, title: "✳ Chat", now: at(2.0)) == true)  // still within the settle time
    #expect(tracker.isMoving(7, hasTerminalMarks: true, title: "✳ Chat", now: at(2.6)) == false)  // back
}

/// The flicker: a short idle-looking moment between spells of work must not bring paint back.
@Test func aShortPauseInTheWorkDoesNotBringPaintBack() {
    var tracker = RestTracker()
    tracker.read(3, rects: place, now: at(0))
    tracker.read(3, rects: place, now: at(0.2))
    #expect(!tracker.isMoving(3, hasTerminalMarks: true, title: "✳ Chat", now: at(0.3)))
    tracker.title(3, "◐ Chat", now: at(1))
    #expect(tracker.isMoving(3, hasTerminalMarks: true, title: "✳ Chat", now: at(1.1)))
    #expect(tracker.title(3, "✳ Chat", now: at(2)) == true)
    tracker.read(3, rects: place, now: at(2.1))
    tracker.read(3, rects: place, now: at(2.3))
    for moment in [2.4, 2.9, 3.4] {  // the pause, shorter than the settle time
        #expect(tracker.isMoving(3, hasTerminalMarks: true, title: "✳ Chat", now: at(moment)), "shown at \(moment)")
    }
    tracker.title(3, "◐ Chat", now: at(3.45))
    #expect(tracker.isMoving(3, hasTerminalMarks: true, title: "◐ Chat", now: at(3.6)))
}

@Test func streamingOutputKeepsPaintAsideUntilThePassageStopsMoving() {
    var tracker = RestTracker()
    var y: CGFloat = 300
    for beat in 0..<5 {
        y -= 17
        tracker.read(9, rects: [CGRect(x: 10, y: y, width: 100, height: 17)], now: at(Double(beat) * 0.15))
        #expect(tracker.isMoving(9, hasTerminalMarks: true, title: "zsh", now: at(Double(beat) * 0.15 + 0.01)))
    }
    tracker.read(9, rects: [CGRect(x: 10, y: y, width: 100, height: 17)], now: at(1))
    #expect(!tracker.isMoving(9, hasTerminalMarks: true, title: "zsh", now: at(1.01)))
}

@Test func windowsWithoutTerminalHighlightsNeverStepAside() {
    var tracker = RestTracker()
    tracker.busy(4)
    #expect(!tracker.isMoving(4, hasTerminalMarks: false, title: "◐ Working", now: at(0)))
}

@Test func forgottenWindowsStartFresh() {
    var tracker = RestTracker()
    tracker.busy(5)
    tracker.forget(allBut: [6])
    #expect(!tracker.isWorking(5))
}
