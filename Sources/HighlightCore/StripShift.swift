import Foundation

/// Follows a highlight's own strip of pixels from one frame of its window to the next.
///
/// Text that scrolls, or that a terminal pushes up, moves as a block: the rows of pixels under a
/// highlight turn up again, unchanged, some rows higher or lower. Finding that shift tells where the
/// highlight is now, in the same frame the text moved, without asking the app anything. Anything
/// else (the text under the highlight rewritten, scrolled out of the window) is reported as such,
/// so the highlight can step aside until a full read finds it again.
public enum StripShift {
    /// One row of a strip: a hash of its pixels, and whether it has anything in it. Blank rows
    /// (the space between lines) look the same everywhere, so they cannot say where text went.
    public struct Row: Equatable, Sendable {
        public var hash: UInt64
        public var informative: Bool
        public init(hash: UInt64, informative: Bool) {
            self.hash = hash
            self.informative = informative
        }
    }

    public enum Result: Equatable, Sendable {
        /// The strip is where it was.
        case unchanged
        /// The strip moved down by this many rows (up, if negative).
        case moved(Int)
        /// The strip is no longer anywhere in the frame: rewritten, or scrolled out of sight.
        case lost
        /// The strip changed where it stands while everything around it stayed put: a selection,
        /// a hover tint, a cursor. The text has not gone anywhere, so the highlight stays.
        case altered
        /// The strip has too little in it to follow (it is blank, or mostly outside the frame).
        case unknown
    }

    /// Hashes every row of a luminance image over the given columns. Brightness is quantised a
    /// little so that faint noise does not count as a change.
    public static func rows(
        luma: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int, columns: Range<Int>, rows wanted: Range<Int>? = nil
    ) -> [Row] {
        let lower = max(0, min(width, columns.lowerBound)), upper = max(lower, min(width, columns.upperBound))
        var result: [Row] = []
        let span = (wanted ?? 0..<height).clamped(to: 0..<height)
        result.reserveCapacity(span.count)
        for y in span {
            let line = luma + y * bytesPerRow
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            var low: UInt8 = 255, high: UInt8 = 0
            for x in lower..<upper {
                let value = line[x]
                if value < low { low = value }
                if value > high { high = value }
                hash = (hash ^ UInt64(value >> 2)) &* 0x0000_0100_0000_01b3
            }
            result.append(Row(hash: hash, informative: upper > lower && high &- low > 24))
        }
        return result
    }

    /// Where the strip `rows` of `previous` is in `current`.
    ///
    /// `context` rows above and below the strip break ties between places that match equally (two
    /// identical lines), but never decide on their own: a status line under the highlight may
    /// change freely. `expected` is the shift seen last time, preferred when it fits as well.
    public static func find(
        previous: [Row], current: [Row], rows: Range<Int>, context: Int = 24, maxShift: Int? = nil, expected: Int? = nil
    ) -> Result {
        let height = min(previous.count, current.count)
        let strip = rows.clamped(to: 0..<height)
        let own = strip.filter { previous[$0].informative }
        guard own.count >= 2, own.count * 3 >= rows.count / 2 || own.count >= 4 else { return .unknown }
        let around =
            Array(max(0, strip.lowerBound - context)..<strip.lowerBound)
            + Array(strip.upperBound..<min(height, strip.upperBound + context))
        let aroundRows = around.filter { previous[$0].informative }

        func matches(_ rows: [Int], _ shift: Int) -> (hit: Int, inside: Int) {
            var hit = 0, inside = 0
            for row in rows {
                let target = row + shift
                guard target >= 0, target < height else { continue }
                inside += 1
                if current[target].hash == previous[row].hash { hit += 1 }
            }
            return (hit, inside)
        }

        // Most frames change nothing under the highlight.
        let still = matches(own, 0)
        if still.hit == own.count { return .unchanged }

        let limit = maxShift ?? height
        var best: (shift: Int, score: Int, tieBreak: Int)?
        for shift in -limit...limit {
            let mine = matches(own, shift)
            // Most of the highlight must still be inside the frame, and nearly all of that must match.
            guard mine.inside * 2 >= own.count, mine.hit * 100 >= mine.inside * 90 else { continue }
            let score = mine.hit * 4 + matches(aroundRows, shift).hit
            let preferred = expected ?? 0
            let tieBreak = -abs(shift - preferred)
            if best == nil || score > best!.score || (score == best!.score && tieBreak > best!.tieBreak) {
                best = (shift, score, tieBreak)
            }
        }
        guard let best else {
            // Nothing explains the strip. If the lines around it are all where they were, the text
            // did not move: it was only painted over.
            let still = matches(aroundRows, 0)
            return aroundRows.count >= 4 && still.hit * 100 >= aroundRows.count * 90 ? .altered : .lost
        }
        return best.shift == 0 ? .unchanged : .moved(best.shift)
    }
}
