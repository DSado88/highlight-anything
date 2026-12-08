import AppKit
import HighlightCore

/// Keeps highlights on their text while it moves, by watching each painted window's pixels.
///
/// The full read (accessibility, terminal grid) says which text a highlight belongs to and where
/// it was at that moment; this follows it from there, frame by frame, the moment the text moves.
/// One stream per painted window, a handful at most, the focused window first. Without Screen
/// Recording permission nothing is followed and the painter falls back to stepping aside.
@MainActor
final class MotionFollower {
    /// What one window's highlights look like now: how far each has moved since it was placed
    /// (points, down is positive) and which are hidden.
    struct Motion {
        var offsets: [String: CGFloat]
        var hidden: Set<String>
    }

    /// Reports new motion for a window. Called on the main thread.
    var moved: ((CGWindowID, Motion) -> Void)?
    /// Reports that a window's pixels have stopped moving, so a full read can be trusted again.
    var settled: ((CGWindowID) -> Void)?

    let enabled = WindowStream.permitted

    init() {
        // Ask once. macOS shows its own prompt and Settings pane; the grant takes effect at the next launch.
        let asked = "askedForScreenRecording"
        if !enabled, !UserDefaults.standard.bool(forKey: asked) {
            UserDefaults.standard.set(true, forKey: asked)
            CGRequestScreenCaptureAccess()
        }
    }
    static let maximumStreams = 6

    /// Shared between the main thread and one stream's queue.
    private final class Watch: @unchecked Sendable {
        let lock = NSLock()
        var tracker = MarkTracker()
        /// Highlights to place at the next frame, as rectangles relative to the window's top-left.
        var pending: [(id: String, rects: [CGRect])]?
        var scale: CGFloat = 2
        var size: CGSize
        var lastMotion: TimeInterval = -.infinity
        /// Frames seen: the window's pixels changed this many times.
        var frames = 0
        init(size: CGSize) { self.size = size }
    }

    private var streams: [CGWindowID: WindowStream] = [:]
    private var watches: [CGWindowID: Watch] = [:]
    private var starting = Set<CGWindowID>()
    private var failedAt: [CGWindowID: Date] = [:]
    private var settleChecks: [CGWindowID: DispatchWorkItem] = [:]

    /// Whether a window's highlights are being followed right now.
    func follows(_ windowID: CGWindowID) -> Bool { watches[windowID] != nil && streams[windowID] != nil }

    /// When a followed highlight in this window last moved, on the `systemUptime` clock.
    func lastMotion(_ windowID: CGWindowID) -> TimeInterval {
        guard let watch = watches[windowID] else { return -.infinity }
        watch.lock.lock()
        defer { watch.lock.unlock() }
        return watch.lastMotion
    }

    /// How many times a followed window's pixels have changed; nil when it is not followed.
    func frames(_ windowID: CGWindowID) -> Int? {
        guard follows(windowID), let watch = watches[windowID] else { return nil }
        watch.lock.lock()
        defer { watch.lock.unlock() }
        return watch.frames
    }

    /// Streams the windows that have paint, most important first, and stops the rest.
    func sync(_ paintings: [PaintComputer.Painting], focused: CGWindowID?) {
        guard enabled else { return }
        let wanted = paintings.filter { !$0.marks.isEmpty }
            .sorted { ($0.windowID == focused ? 0 : 1) < ($1.windowID == focused ? 0 : 1) }
            .prefix(Self.maximumStreams)
        let keep = Set(wanted.map(\.windowID))
        for windowID in Array(streams.keys) + Array(starting) where !keep.contains(windowID) { stop(windowID) }
        for painting in wanted {
            let windowID = painting.windowID
            // A window that changed size is streamed afresh at its new size.
            if let stream = streams[windowID],
                abs(stream.capturedSize.width - painting.frame.width) > 1
                    || abs(stream.capturedSize.height - painting.frame.height) > 1
            {
                stop(windowID)
            }
            guard streams[windowID] == nil, !starting.contains(windowID) else { continue }
            if let failed = failedAt[windowID], Date().timeIntervalSince(failed) < 5 { continue }
            start(painting)
        }
    }

    /// Positions from a full read: following starts again from here.
    func place(_ painting: PaintComputer.Painting) {
        guard let watch = watches[painting.windowID] else { return }
        let origin = painting.frame.origin
        let marks = painting.marks.map { mark in
            (id: mark.highlightID, rects: mark.rects.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) })
        }
        watch.lock.lock()
        watch.pending = marks
        watch.lock.unlock()
    }

    func stopAll() {
        for windowID in Array(streams.keys) + Array(starting) { stop(windowID) }
    }

    private func start(_ painting: PaintComputer.Painting) {
        let windowID = painting.windowID
        let watch = Watch(size: painting.frame.size)
        let stream = WindowStream(windowID: windowID) { [weak self] frame in
            Self.take(frame, watch: watch) { motion in
                DispatchQueue.main.async { self?.report(windowID, motion) }
            }
        }
        stream.onStop = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.streams[windowID] === stream else { return }
                self.failedAt[windowID] = Date()
                self.stop(windowID)
            }
        }
        starting.insert(windowID)
        watches[windowID] = watch
        place(painting)
        Task { @MainActor in
            do {
                try await stream.start()
                // Stopped or replaced while it was starting.
                guard self.starting.remove(windowID) != nil, self.watches[windowID] === watch else {
                    stream.stop()
                    return
                }
                self.streams[windowID] = stream
                ScreenCapture.log("follow window \(windowID): streaming")
            } catch {
                self.starting.remove(windowID)
                if self.watches[windowID] === watch { self.watches[windowID] = nil }
                self.failedAt[windowID] = Date()
                ScreenCapture.log("follow window \(windowID): could not stream (\(error.localizedDescription))")
            }
        }
    }

    private func stop(_ windowID: CGWindowID) {
        streams.removeValue(forKey: windowID)?.stop()
        starting.remove(windowID)
        watches[windowID] = nil
        settleChecks.removeValue(forKey: windowID)?.cancel()
    }

    /// One frame, on the stream's queue.
    nonisolated private static func take(_ frame: WindowStream.Frame, watch: Watch, report: (Motion) -> Void) {
        watch.lock.lock()
        defer { watch.lock.unlock() }
        watch.frames += 1
        watch.scale = frame.scale
        if let pending = watch.pending {
            watch.pending = nil
            let mapping = FrameMapping(
                window: CGRect(origin: .zero, size: watch.size), scale: frame.scale, width: frame.width, height: frame.height)
            watch.tracker.place(
                pending.compactMap { mark in
                    mapping.pixels(of: mark.rects).map { MarkTracker.Mark(id: mark.id, rows: $0.rows, columns: $0.columns) }
                })
        }
        let update = watch.tracker.frame(now: frame.time, height: frame.height) { frame.rows(columns: $0, rows: $1) }
        guard update.changed else { return }
        watch.lastMotion = ProcessInfo.processInfo.systemUptime
        report(
            Motion(
                offsets: update.offsets.mapValues { CGFloat($0) / frame.scale },
                hidden: Set(update.hidden.keys)))
    }

    private func report(_ windowID: CGWindowID, _ motion: Motion) {
        guard watches[windowID] != nil else { return }
        moved?(windowID, motion)
        // Settled once a little time passes with no further motion.
        settleChecks[windowID]?.cancel()
        let check = DispatchWorkItem { [weak self] in self?.checkSettled(windowID) }
        settleChecks[windowID] = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: check)
    }

    private func checkSettled(_ windowID: CGWindowID) {
        settleChecks[windowID] = nil
        guard let watch = watches[windowID] else { return }
        let now = ProcessInfo.processInfo.systemUptime
        watch.lock.lock()
        let update = watch.tracker.settle(now: now)
        let scale = watch.scale
        watch.lock.unlock()
        if update.changed {
            moved?(windowID, Motion(offsets: update.offsets.mapValues { CGFloat($0) / scale }, hidden: Set(update.hidden.keys)))
        }
        settled?(windowID)
    }
}
