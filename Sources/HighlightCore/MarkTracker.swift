import CoreGraphics
import Foundation

/// Follows one window's highlights from frame to frame of its pixels.
///
/// Positions come from the pixels; which text a highlight belongs to comes from the full read.
/// A full read places the highlights (`place`); every frame after that moves them with their text
/// (`frame`), hides one whose text has gone or is moving too fast to follow without trailing, and
/// finds it again if it comes back. Once the pixels have been still for a moment the window is
/// `settled`, and a full read may confirm or correct the positions.
public struct MarkTracker: Sendable {
    public struct Mark: Equatable, Sendable {
        public var id: String
        /// Pixel rows and columns of the frame the highlight covers.
        public var rows: Range<Int>
        public var columns: Range<Int>
        public init(id: String, rows: Range<Int>, columns: Range<Int>) {
            self.id = id
            self.rows = rows
            self.columns = columns
        }
    }

    public enum Hidden: Equatable, Sendable {
        /// Its text is moving too fast to follow without trailing behind it.
        case fast
        /// Its text is nowhere in the window right now.
        case lost
    }

    public struct Update: Equatable, Sendable {
        /// Pixel rows each highlight has moved since it was placed (down is positive).
        public var offsets: [String: Int]
        public var hidden: [String: Hidden]
        /// Something about the highlights changed in this frame.
        public var changed: Bool
    }

    /// Speed (pixel rows per frame, smoothed) above which a highlight is hidden rather than shown trailing.
    public var fastAbove: Double
    /// Speed below which a highlight hidden for speed comes back.
    public var slowBelow: Double
    /// How long the pixels must be still before the window counts as settled.
    public var settleAfter: TimeInterval
    /// How long a highlight may go unseen before it is hidden.
    public var lostAfter: TimeInterval = 0.12

    private struct State: Sendable {
        var mark: Mark
        var offset = 0
        var reference: [StripShift.Row]?
        /// Where the highlight was in `reference`; differs from `mark.rows` only while it is lost.
        var referenceRows: Range<Int>
        var lastShift: Int?
        var speed = 0.0
        var hidden: Hidden?
        /// When it was first missed, while it is still shown: a single frame caught mid-scroll
        /// between pixels matches nothing, and must not blink it off.
        var missedSince: TimeInterval?
    }

    private var states: [String: State] = [:]
    private var order: [String] = []
    public private(set) var lastMotion: TimeInterval = -.infinity

    public init(fastAbove: Double = 100, slowBelow: Double = 30, settleAfter: TimeInterval = 0.15) {
        self.fastAbove = fastAbove
        self.slowBelow = slowBelow
        self.settleAfter = settleAfter
    }

    /// Positions from a full read. Highlights already followed keep their reference pixels only if
    /// the read put them where they were being followed to; otherwise they start again.
    public mutating func place(_ marks: [Mark]) {
        var next: [String: State] = [:]
        for mark in marks {
            if var state = states[mark.id], state.hidden == nil, state.mark == mark {
                state.offset = 0
                next[mark.id] = state
            } else {
                next[mark.id] = State(mark: mark, referenceRows: mark.rows)
            }
        }
        states = next
        order = marks.map(\.id)
    }

    public var marks: [Mark] { order.compactMap { states[$0]?.mark } }

    /// Takes one frame of `height` rows. `rows(columns, rows)` hashes the given rows of the frame over
    /// the given columns.
    public mutating func frame(now: TimeInterval, height: Int, rows: (Range<Int>, Range<Int>) -> [StripShift.Row]) -> Update {
        var changed = false
        for id in order {
            guard var state = states[id] else { continue }
            defer { states[id] = state }
            guard let reference = state.reference, reference.count == height else {
                state.reference = rows(state.mark.columns, 0..<height)
                state.referenceRows = state.mark.rows
                continue
            }
            // Most frames change nothing under a highlight: look at its own rows before the whole window.
            let own = state.referenceRows.clamped(to: 0..<height)
            let unmoved = !own.isEmpty && rows(state.mark.columns, own).elementsEqual(reference[own])
            let current = unmoved ? reference : rows(state.mark.columns, 0..<height)
            let result =
                unmoved
                ? StripShift.Result.unchanged
                : StripShift.find(previous: reference, current: current, rows: state.referenceRows, expected: state.lastShift)
            if result != .lost { state.missedSince = nil }
            switch result {
            case .moved(let shift):
                let total = state.referenceRows.lowerBound + shift - state.mark.rows.lowerBound
                state.mark.rows = (state.referenceRows.lowerBound + shift)..<(state.referenceRows.upperBound + shift)
                state.offset += total
                state.lastShift = shift
                state.speed = state.speed * 0.5 + Double(abs(total))
                state.reference = current
                state.referenceRows = state.mark.rows
                let was = state.hidden
                if state.speed > fastAbove {
                    state.hidden = .fast
                } else if state.hidden == .lost || (state.hidden == .fast && state.speed < slowBelow) {
                    state.hidden = nil
                }
                if total != 0 || was != state.hidden { changed = true }
                lastMotion = now
            case .unchanged, .altered:
                state.speed *= 0.5
                if state.hidden == .lost || (state.hidden == .fast && state.speed < slowBelow) {
                    state.hidden = nil
                    changed = true
                }
                if result == .altered || state.hidden == nil {
                    state.reference = current
                    state.referenceRows = state.mark.rows
                }
                state.lastShift = 0
            case .lost:
                // Keep the last pixels it was seen in, so it can be found if it comes back.
                if state.hidden != .lost {
                    if let since = state.missedSince, now - since >= lostAfter {
                        state.hidden = .lost
                        state.missedSince = nil
                        changed = true
                    } else if state.missedSince == nil {
                        state.missedSince = now
                    }
                    lastMotion = now
                }
            case .unknown:
                state.reference = current
                state.referenceRows = state.mark.rows
            }
        }
        return update(changed: changed)
    }

    /// The pixels have been still long enough for a full read to be trusted.
    public func settled(now: TimeInterval) -> Bool { now - lastMotion >= settleAfter }

    /// A highlight hidden for speed comes back once the window settles at its followed place.
    public mutating func settle(now: TimeInterval) -> Update {
        guard settled(now: now) else { return update(changed: false) }
        var changed = false
        for id in order where states[id]?.hidden == .fast {
            states[id]?.hidden = nil
            states[id]?.speed = 0
            changed = true
        }
        // Missed and never seen again before the pixels came to rest: gone.
        for id in order where states[id]?.missedSince != nil && states[id]?.hidden == nil {
            states[id]?.hidden = .lost
            states[id]?.missedSince = nil
            changed = true
        }
        return update(changed: changed)
    }

    private func update(changed: Bool) -> Update {
        Update(
            offsets: states.mapValues(\.offset),
            hidden: states.compactMapValues(\.hidden),
            changed: changed)
    }
}

/// Converts between a window's points (accessibility coordinates) and its frame's pixels.
public struct FrameMapping: Equatable, Sendable {
    /// The window's frame in accessibility coordinates.
    public var window: CGRect
    /// Pixels per point in the captured frame.
    public var scale: CGFloat
    public var width: Int
    public var height: Int

    public init(window: CGRect, scale: CGFloat, width: Int, height: Int) {
        self.window = window
        self.scale = scale
        self.width = width
        self.height = height
    }

    /// The pixel rows and columns covering some rectangles (screen points), clipped to the frame.
    public func pixels(of rects: [CGRect]) -> (rows: Range<Int>, columns: Range<Int>)? {
        guard let first = rects.first else { return nil }
        let union = rects.dropFirst().reduce(first) { $0.union($1) }
        let top = Int(((union.minY - window.minY) * scale).rounded(.down))
        let bottom = Int(((union.maxY - window.minY) * scale).rounded(.up))
        let left = Int(((union.minX - window.minX) * scale).rounded(.down))
        let right = Int(((union.maxX - window.minX) * scale).rounded(.up))
        let top0 = max(0, top), bottom0 = min(height, bottom), left0 = max(0, left), right0 = min(width, right)
        guard top0 < bottom0, left0 < right0 else { return nil }
        return (top0..<bottom0, left0..<right0)
    }

    /// Points moved for a number of pixel rows.
    public func points(_ pixelRows: Int) -> CGFloat { CGFloat(pixelRows) / scale }
}

extension PaintComputer {
    /// A window's paint moved along with its text: each highlight by its own offset (points, down
    /// is positive), highlights whose text is gone or moving too fast left out, and nothing drawn
    /// outside the window. A highlight that has moved cannot be edited in place until a full read
    /// has placed it again, since its text positions are those of the old place.
    public static func followed(_ painting: Painting, offsets: [String: CGFloat], hidden: Set<String>) -> Painting {
        var result = painting
        result.marks = painting.marks.compactMap { mark in
            guard !hidden.contains(mark.highlightID) else { return nil }
            let offset = offsets[mark.highlightID] ?? 0
            guard offset != 0 else { return mark }
            var moved = mark
            // Cut afresh from where the text is, so a line coming out from under a header grows back.
            if mark.raw.isEmpty {
                moved.rects = mark.rects.compactMap { rect in
                    let clipped = rect.offsetBy(dx: 0, dy: offset).intersection(mark.visibleArea ?? painting.frame)
                    return clipped.isNull || clipped.height < 1 ? nil : clipped
                }
            } else {
                moved.raw = mark.raw.map { $0.offsetBy(dx: 0, dy: offset) }
                moved.rects = clip(moved.raw, area: mark.visibleArea ?? painting.frame, covers: mark.covers)
            }
            moved.terminal = nil
            moved.placement = nil
            return moved.rects.isEmpty ? nil : moved
        }
        result.rects = result.marks.flatMap(\.rects)
        return result
    }
}
