import CoreGraphics
import Foundation
import Testing

@testable import HighlightCore

/// Rows of a screen of text lines, each 6 pixel rows (4 of text, 2 blank), for any columns.
/// A screen of text lines, each 6 pixel rows (4 of text, 2 blank), the same for any columns.
private struct Screen {
    var rows: [StripShift.Row]
    init(_ lines: [Int]) {
        let ids = lines.flatMap { line in (0..<6).map { row in row < 4 && line != 0 ? line * 100 + row : 0 } }
        rows = ids.map { StripShift.Row(hash: UInt64($0 == 0 ? 7 : 1000 + $0), informative: $0 != 0) }
    }
}

private func rows(_ lines: [Int]) -> Screen { Screen(lines) }

extension MarkTracker {
    fileprivate mutating func frame(now: TimeInterval, rows screen: Screen) -> Update {
        frame(now: now, height: screen.rows.count) { _, wanted in Array(screen.rows[wanted]) }
    }
}

private func line(_ index: Int, id: String = "a") -> MarkTracker.Mark {
    MarkTracker.Mark(id: id, rows: (index * 6)..<(index * 6 + 6), columns: 0..<100)
}

@Suite struct MarkTrackerTests {
    @Test func aHighlightMovesWithItsText() {
        var tracker = MarkTracker()
        tracker.place([line(3)])
        _ = tracker.frame(now: 0, rows: rows([1, 2, 3, 4, 5, 6, 7]))
        let update = tracker.frame(now: 0.016, rows: rows([2, 3, 4, 5, 6, 7, 8]))
        #expect(update.offsets["a"] == -6)
        #expect(update.hidden.isEmpty)
        #expect(update.changed)
        // And again: the offset counts from where the full read placed it.
        let next = tracker.frame(now: 0.033, rows: rows([4, 5, 6, 7, 8, 9, 10]))
        #expect(next.offsets["a"] == -18)
        #expect(tracker.marks.first?.rows == 0..<6)
    }

    @Test func aStillFrameChangesNothing() {
        var tracker = MarkTracker()
        tracker.place([line(2)])
        _ = tracker.frame(now: 0, rows: rows([1, 2, 3, 4]))
        let update = tracker.frame(now: 0.1, rows: rows([1, 2, 3, 4]))
        #expect(update.offsets["a"] == 0)
        #expect(!update.changed)
    }

    @Test func fastScrollingHidesAndSlowingDownShowsAgain() {
        var tracker = MarkTracker(fastAbove: 20, slowBelow: 8)
        tracker.place([line(10)])
        let page = Array(1...40)
        _ = tracker.frame(now: 0, rows: rows(page))
        // Four lines (24 pixel rows) a frame.
        var update = tracker.frame(now: 0.016, rows: rows(Array(page.dropFirst(4)) + [0, 0, 0, 0]))
        #expect(update.hidden["a"] == .fast)
        // Still moving, but by nothing: speed decays, it comes back.
        update = tracker.frame(now: 0.033, rows: rows(Array(page.dropFirst(4)) + [0, 0, 0, 0]))
        update = tracker.frame(now: 0.05, rows: rows(Array(page.dropFirst(4)) + [0, 0, 0, 0]))
        #expect(update.hidden["a"] == nil)
        #expect(update.offsets["a"] == -24)
    }

    @Test func aHighlightScrolledAwayAndBackIsFoundAgain() {
        var tracker = MarkTracker()
        tracker.place([line(1)])
        _ = tracker.frame(now: 0, rows: rows([1, 2, 3, 4, 5]))
        _ = tracker.frame(now: 0.1, rows: rows([5, 6, 7, 8, 9]))
        var update = tracker.frame(now: 0.25, rows: rows([5, 6, 7, 8, 9]))
        #expect(update.hidden["a"] == .lost)
        // Scrolled back, one line further down than it started.
        update = tracker.frame(now: 0.2, rows: rows([0, 1, 2, 3, 4]))
        #expect(update.hidden["a"] == nil)
        #expect(update.offsets["a"] == 6)
    }

    @Test func settlingWaitsForStillPixels() {
        var tracker = MarkTracker(settleAfter: 0.15)
        tracker.place([line(2)])
        _ = tracker.frame(now: 0, rows: rows([1, 2, 3, 4, 5]))
        _ = tracker.frame(now: 1.0, rows: rows([2, 3, 4, 5, 6]))
        #expect(!tracker.settled(now: 1.1))
        #expect(tracker.settled(now: 1.16))
    }

    @Test func aReadThatAgreesKeepsTheFollowButOneThatDisagreesStartsOver() {
        var tracker = MarkTracker()
        tracker.place([line(3)])
        _ = tracker.frame(now: 0, rows: rows([1, 2, 3, 4, 5, 6]))
        _ = tracker.frame(now: 0.016, rows: rows([2, 3, 4, 5, 6, 7]))
        // The read agrees it is now on line 2: offsets restart from zero, pixels kept.
        tracker.place([line(2)])
        var update = tracker.frame(now: 0.03, rows: rows([2, 3, 4, 5, 6, 7]))
        #expect(update.offsets["a"] == 0)
        #expect(!update.changed)
        // A read that puts it somewhere else is believed, and following starts from there.
        tracker.place([line(4)])
        update = tracker.frame(now: 0.05, rows: rows([2, 3, 4, 5, 6, 7]))
        #expect(update.offsets["a"] == 0)
        #expect(tracker.marks.first?.rows == 24..<30)
    }

    @Test func pixelsAreMappedFromWindowPoints() {
        let mapping = FrameMapping(window: CGRect(x: 100, y: 50, width: 400, height: 300), scale: 2, width: 800, height: 600)
        let pixels = mapping.pixels(of: [CGRect(x: 110, y: 60, width: 50, height: 17), CGRect(x: 100, y: 77, width: 20, height: 17)])
        #expect(pixels?.rows == 20..<88)
        #expect(pixels?.columns == 0..<120)
        #expect(mapping.points(-34) == -17)
        // Wholly outside the window: nothing to follow.
        #expect(mapping.pixels(of: [CGRect(x: 600, y: 60, width: 10, height: 10)]) == nil)
    }
}

@Suite struct FollowedPaintingTests {
    private func painting() -> PaintComputer.Painting {
        var painting = PaintComputer.Painting(frame: CGRect(x: 0, y: 0, width: 400, height: 300), rects: [], matches: [])
        painting.marks = [
            PaintComputer.Mark(highlightID: "a", rects: [CGRect(x: 10, y: 100, width: 50, height: 17)], range: TextSpan(0, 5)),
            PaintComputer.Mark(highlightID: "b", rects: [CGRect(x: 10, y: 200, width: 50, height: 17)], range: TextSpan(9, 12)),
        ]
        painting.rects = painting.marks.flatMap(\.rects)
        return painting
    }

    @Test func marksMoveByTheirOwnOffsets() {
        let moved = PaintComputer.followed(painting(), offsets: ["a": -34, "b": 0], hidden: [])
        #expect(moved.marks.map(\.rects) == [[CGRect(x: 10, y: 66, width: 50, height: 17)], [CGRect(x: 10, y: 200, width: 50, height: 17)]])
        #expect(moved.rects.count == 2)
    }

    @Test func hiddenMarksAndMarksPushedOutOfTheWindowAreLeftOut() {
        let moved = PaintComputer.followed(painting(), offsets: ["a": -120], hidden: ["b"])
        #expect(moved.marks.isEmpty)
        #expect(moved.rects.isEmpty)
    }

    @Test func aMarkHalfOutOfTheWindowIsClipped() {
        let moved = PaintComputer.followed(painting(), offsets: ["a": -108], hidden: [])
        #expect(moved.marks.first?.rects == [CGRect(x: 10, y: 0, width: 50, height: 9)])
    }
}

@Suite struct MarkTrackerFlickerTests {
    @Test func aHighlightMissedForASingleFrameStaysShown() {
        // Smooth scrolling: every other frame is caught between pixels and matches nothing.
        var tracker = MarkTracker()
        tracker.place([line(3)])
        _ = tracker.frame(now: 0, rows: rows([1, 2, 3, 4, 5, 6, 7]))
        var update = tracker.frame(now: 0.016, rows: rows([2, 3, 4, 5, 6, 7, 8]))
        #expect(update.hidden.isEmpty)
        // A blurred frame: nothing matches.
        update = tracker.frame(now: 0.033, rows: rows([91, 92, 93, 94, 95, 96, 97]))
        #expect(update.hidden.isEmpty)
        update = tracker.frame(now: 0.05, rows: rows([3, 4, 5, 6, 7, 8, 9]))
        #expect(update.hidden.isEmpty)
        #expect(update.offsets["a"] == -12)
    }

    @Test func aHighlightGoneForLongerIsHidden() {
        var tracker = MarkTracker()
        tracker.place([line(1)])
        _ = tracker.frame(now: 0, rows: rows([1, 2, 3, 4, 5]))
        _ = tracker.frame(now: 0.016, rows: rows([5, 6, 7, 8, 9]))
        let update = tracker.frame(now: 0.2, rows: rows([5, 6, 7, 8, 9]))
        #expect(update.hidden["a"] == .lost)
    }
}

@Suite struct ScrollAreaClipTests {
    @Test func aMarkSlidingUnderAFixedHeaderIsTrimmedAtTheScrollAreasEdge() {
        // A chat: a 60-point header, then the scrolling conversation, then a 60-point composer.
        var painting = PaintComputer.Painting(frame: CGRect(x: 0, y: 0, width: 400, height: 300), rects: [], matches: [])
        var mark = PaintComputer.Mark(highlightID: "a", rects: [CGRect(x: 10, y: 100, width: 50, height: 17)], range: TextSpan(0, 5))
        mark.visibleArea = CGRect(x: 0, y: 60, width: 400, height: 180)
        painting.marks = [mark]
        // Scrolled up 50 points: the top 10 points are now under the header, 7 still show.
        let moved = PaintComputer.followed(painting, offsets: ["a": -50], hidden: [])
        #expect(moved.marks.first?.rects == [CGRect(x: 10, y: 60, width: 50, height: 7)])
        // Scrolled down into the composer: gone.
        let under = PaintComputer.followed(painting, offsets: ["a": 150], hidden: [])
        #expect(under.marks.isEmpty)
    }

    @Test func theScrollAreaIsWhereEveryScrollingAncestorOverlaps() {
        let window = CGRect(x: 0, y: 0, width: 400, height: 300)
        let area = PaintComputer.visibleArea(
            window: window,
            scrollingAncestors: [
                CGRect(x: 0, y: 60, width: 400, height: 2000),  // the conversation, much taller than the window
                CGRect(x: 0, y: 40, width: 400, height: 200),  // its viewport
            ])
        #expect(area == CGRect(x: 0, y: 60, width: 400, height: 180))
        #expect(PaintComputer.visibleArea(window: window, scrollingAncestors: []) == window)
    }
}
