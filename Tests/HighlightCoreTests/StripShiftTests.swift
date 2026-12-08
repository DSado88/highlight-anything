import Testing

@testable import HighlightCore

/// A frame as rows of pixels: 0 is a blank row, any other number a row of distinct text pixels.
private func frame(_ ids: [Int]) -> [StripShift.Row] {
    ids.map { StripShift.Row(hash: UInt64($0 == 0 ? 7 : 1000 + $0), informative: $0 != 0) }
}

/// A screen of `lines` text lines, each `lineHeight` rows: the top rows of a line hold its text,
/// the bottom two are the blank gap between lines.
private func screen(lines: [Int], lineHeight: Int = 6) -> [Int] {
    lines.flatMap { line -> [Int] in
        (0..<lineHeight).map { row in row < lineHeight - 2 && line != 0 ? line * 100 + row : 0 }
    }
}

@Suite struct StripShiftTests {
    @Test func aStripThatDidNotMoveIsUnchanged() {
        let rows = frame(screen(lines: [1, 2, 3, 4, 5]))
        #expect(StripShift.find(previous: rows, current: rows, rows: 12..<18) == .unchanged)
    }

    @Test func textPushedUpByTwoLinesIsFollowed() {
        // A terminal: output arrives at the bottom and everything above moves up two lines.
        let before = frame(screen(lines: [1, 2, 3, 4, 5, 6]))
        let after = frame(screen(lines: [3, 4, 5, 6, 7, 8]))
        // The highlight is on line 4 (rows 18..<24); it is now two lines (12 rows) higher.
        #expect(StripShift.find(previous: before, current: after, rows: 18..<24) == .moved(-12))
    }

    @Test func aFixedFooterThatChangesDoesNotStopTheFollow() {
        // Claude Code: the input box at the bottom stays put and its spinner changes every frame.
        let before = frame(screen(lines: [1, 2, 3, 4, 90, 91]))
        let after = frame(screen(lines: [2, 3, 4, 5, 90, 92]))
        #expect(StripShift.find(previous: before, current: after, rows: 12..<18) == .moved(-6))
    }

    @Test func scrollingByAFewPixelsIsFollowed() {
        // A chat scrolled by three pixel rows: not a whole line.
        let lines = screen(lines: [1, 2, 3, 4, 5, 6, 7])
        let before = frame(Array(lines[0..<36]))
        let after = frame(Array(lines[3..<39]))
        #expect(StripShift.find(previous: before, current: after, rows: 12..<18) == .moved(-3))
    }

    @Test func aRedrawnScreenIsLost() {
        // A different conversation, or a terminal cleared and redrawn: nothing is where it was.
        let before = frame(screen(lines: [1, 2, 3, 4, 5]))
        let after = frame(screen(lines: [6, 7, 8, 9, 10]))
        #expect(StripShift.find(previous: before, current: after, rows: 12..<18) == .lost)
    }

    @Test func aSelectionOverStillTextIsOnlyAltered() {
        // Line 3 is selected: its pixels change, the lines around it do not move.
        let before = frame(screen(lines: [1, 2, 3, 4, 5]))
        let after = frame(screen(lines: [1, 2, 33, 4, 5]))
        #expect(StripShift.find(previous: before, current: after, rows: 12..<18) == .altered)
    }

    @Test func textScrolledOutOfTheWindowIsLost() {
        let before = frame(screen(lines: [1, 2, 3, 4, 5]))
        let after = frame(screen(lines: [4, 5, 6, 7, 8]))
        // Line 2 is gone off the top.
        #expect(StripShift.find(previous: before, current: after, rows: 6..<12) == .lost)
    }

    @Test func aBlankStripCannotBeFollowed() {
        let before = frame(screen(lines: [1, 0, 3]))
        #expect(StripShift.find(previous: before, current: before, rows: 6..<12) == .unknown)
    }

    @Test func twoIdenticalLinesAreToldApartByWhatIsAroundThem() {
        // Lines 5 and 5 again: the highlight is on the first. After one line of push-up, only the
        // context says which copy is which.
        let before = frame(screen(lines: [1, 5, 2, 5, 3]))
        let after = frame(screen(lines: [5, 2, 5, 3, 4]))
        #expect(StripShift.find(previous: before, current: after, rows: 6..<12) == .moved(-6))
    }

    @Test func theShiftSeenLastTimeWinsATrueTie() {
        // A blank screen apart from one repeated line: every copy fits as well as the others.
        let before = frame(screen(lines: [0, 5, 0, 5, 0, 5, 0]))
        let after = before
        // Unchanged rows win outright.
        #expect(StripShift.find(previous: before, current: after, rows: 6..<12) == .unchanged)
        let shifted = frame(screen(lines: [5, 0, 5, 0, 5, 0, 0]))
        #expect(StripShift.find(previous: before, current: shifted, rows: 6..<12, context: 0, expected: -6) == .moved(-6))
    }

    @Test func rowsAreHashedOverTheGivenColumnsOnly() {
        // Two rows that differ only outside the columns hash the same.
        var pixels: [UInt8] = Array(repeating: 0, count: 2 * 10)
        for x in 0..<5 { pixels[x] = UInt8(x * 50); pixels[10 + x] = UInt8(x * 50) }
        pixels[9] = 200  // outside columns 0..<5, first row only
        let rows = pixels.withUnsafeBufferPointer {
            StripShift.rows(luma: $0.baseAddress!, width: 10, height: 2, bytesPerRow: 10, columns: 0..<5)
        }
        #expect(rows[0] == rows[1])
        #expect(rows[0].informative)
        let blank = [UInt8](repeating: 30, count: 10)
        let flat = blank.withUnsafeBufferPointer {
            StripShift.rows(luma: $0.baseAddress!, width: 10, height: 1, bytesPerRow: 10, columns: 0..<10)
        }
        #expect(!flat[0].informative)
    }
}
