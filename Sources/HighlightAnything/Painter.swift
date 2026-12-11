import AppKit
import HighlightCore

/// Keeps saved highlights painted over their source text whenever it is on screen.
///
/// Three things are kept apart, because mixing them is what makes paint flicker:
///   - *content*: reading windows and working out rectangles, done off the main thread;
///   - *stacking*: which overlay sits above which window, redone the instant focus changes,
///     from the last known content, without waiting for a new read;
///   - *hover*: the grips and remove button on the highlight under the mouse.
/// Work that was started before the user scrolled or edited is thrown away, not painted.
@MainActor
final class Painter {
    private let registry: AdapterRegistry
    private let highlights: () -> [Highlight]
    private let sessions = ClaudeSessionIndex()
    private let work = DispatchQueue(label: "highlight-anything.painter", qos: .userInitiated)
    var enabled = true { didSet { if enabled { invalidate() } else { clear() } } }

    // Content. `base` is what the last full reads found; `current` is what is drawn: the same paint
    // moved along with its text since then, by the pixels.
    private var base: [CGWindowID: PaintComputer.Painting] = [:]
    private var current: [CGWindowID: PaintComputer.Painting] = [:]
    private let pixels = MotionFollower()
    private var motion: [CGWindowID: MotionFollower.Motion] = [:]
    /// A full read of a terminal is only trusted this long after its text last moved: the
    /// terminal keeps the text it hands to other apps for up to half a second.
    private static let terminalReadLag: TimeInterval = 0.6
    private var misses: [CGWindowID: Int] = [:]
    private var generation = 0
    /// Counts full reads applied, so paint brought back from an older state never replaces a newer read.
    private var applied = 0
    private var busy = false
    private var pending = false
    private var timer: Timer?
    /// Apps whose windows take long to read are read less often, in proportion to their cost.
    private var notBefore: [pid_t: Date] = [:]
    /// Apps whose reads hang are left alone for a while, so they hold up no one else's paint.
    private var watchdog = ReadWatchdog()
    /// Apps whose watched windows have not changed since their last read are not read again.
    private var gate = ReadGate()
    /// Each app's ordinary windows on screen, as of the last pass.
    private var windowsOf: [pid_t: [CGWindowID]] = [:]
    private var skippedReads = 0
    private var skipsLoggedAt: TimeInterval = 0
    private var busyReadAt = Date.distantPast
    private static let busyReadEvery: TimeInterval = 2
    private static let followedReadEvery: TimeInterval = 1
    private var running: [NSRunningApplication] = []
    private var runningListedAt = Date.distantPast
    private var runningFor = Set<String>()
    private var forceAll = true
    /// Set when the saved highlights change (a capture, an edit): the next read ignores slow-read benches,
    /// so a new highlight is painted at once.
    private var pardonBenched = false

    // Stacking
    private var overlays: [CGWindowID: Overlay] = [:]
    private var focusedWindow: CGWindowID?
    private var stacking: [CGWindowID] = []

    // Scrolling: the scrolled window's paint fades out, and comes back when the scroll stops.
    // An overlay drawn by another app cannot stay locked to moving text, and paint that
    // trails or jumps looks worse than paint that steps aside.
    private var scrolling = Set<CGWindowID>()
    private var scrollTarget: CGWindowID?
    private var lastScroll = Date.distantPast
    private var scrollEnded: DispatchWorkItem?
    private let follower = DispatchQueue(label: "highlight-anything.follow", qos: .userInteractive)
    private let restacker = DispatchQueue(label: "highlight-anything.restack", qos: .userInteractive)

    // Terminals: while an agent is working its output pushes text up, with no scroll event and
    // no way to learn the new position until after it is drawn. Paint that trails moving text
    // looks broken, so a terminal's highlights step aside while its text is on the move and
    // come back once it is at rest. Two signs of motion are used: the window title changing
    // (agents animate a spinner there the moment they start work, before any text moves), and
    // a highlight turning up somewhere new between two reads.
    private let titles = TitleWatcher()
    /// When each terminal window's highlights step aside and come back. Tested in the core.
    private var rest = RestTracker()

    // Hover and editing
    private struct Placed: Equatable {
        var windowID: CGWindowID
        var mark: PaintComputer.Mark
        static func == (a: Placed, b: Placed) -> Bool { a.windowID == b.windowID && a.mark.highlightID == b.mark.highlightID }
    }
    private let handles = Handles()
    private var hovered: Placed?
    private var drag: (target: Placed, edge: TerminalGrid.Edge, range: TextSpan, original: TextSpan)?
    private var hideHandles: DispatchWorkItem?
    private var lastHoverCheck = Date.distantPast
    private var monitors: [Any] = []
    private var dragReleasedSince: Date?
    /// When stacking was last put right after a click; a slower pass begun before then must not undo it.
    private var restackedAt = Date.distantPast
    private var lastSummary = ""

    /// Saves a resized highlight, deletes one, and reports a problem to the user.
    var save: ((Highlight) -> Void)?
    var delete: ((String) -> Void)?
    var report: ((String, String) -> Void)?

    init(registry: AdapterRegistry, highlights: @escaping () -> [Highlight]) {
        self.registry = registry
        self.highlights = highlights
        handles.onBegin = { [weak self] edge in self?.beginDrag(edge) }
        handles.onDrag = { [weak self] in self?.continueDrag() }
        handles.onEnd = { [weak self] in self?.endDrag() }
        handles.onRemove = { [weak self] in self?.removeHovered() }
        pixels.moved = { [weak self] windowID, motion in self?.followed(windowID, motion) }
        pixels.settled = { [weak self] _ in self?.invalidate() }
        ScreenCapture.log("painter: following moving text \(pixels.enabled ? "by its pixels" : "is off (no Screen Recording permission)")")
    }

    func start() {
        // The steady beat catches content that changes without any event.
        timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        titles.changed = { [weak self] windowID, title in self?.titleChanged(windowID, title: title) }
        func global(_ mask: NSEvent.EventTypeMask, _ handler: @escaping @MainActor (NSEvent) -> Void) {
            if let monitor = NSEvent.addGlobalMonitorForEvents(
                matching: mask,
                handler: { event in
                    Task { @MainActor in handler(event) }
                })
            {
                monitors.append(monitor)
            }
        }
        global(.scrollWheel) { [weak self] _ in self?.scrolled() }
        global(.mouseMoved) { [weak self] _ in self?.mouseMoved() }
        // A click can change which window is in front; restack at once, then again once it has settled.
        global([.leftMouseDown, .leftMouseUp]) { [weak self] _ in
            self?.restack()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { self?.restack() }
        }
        if let local = NSEvent.addLocalMonitorForEvents(
            matching: .mouseMoved,
            handler: { [weak self] event in
                Task { @MainActor in self?.mouseMoved() }
                return event
            })
        {
            monitors.append(local)
        }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.restack()
                self?.refresh()
            }
        }
        center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.clear()
                self?.invalidate()
            }
        }
    }

    /// Something changed that makes work in flight worthless (a scroll, an edit, a new Space).
    /// The saved highlights changed: read everything at once, even apps benched for slow reads.
    func highlightsChanged() {
        pardonBenched = true
        invalidate()
    }

    func invalidate() {
        generation += 1
        forceAll = true
        // On the next turn of the run loop, so it can never start inside a refresh already running
        // (asking for the saved highlights can itself report a change).
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    private func clear() {
        current = [:]
        base = [:]
        motion = [:]
        pixels.stopAll()
        overlays.values.forEach { $0.hide() }
        // A drag in progress loses its grip panel here, so its mouse-up will never arrive.
        drag = nil
        dropHandles()
    }

    // MARK: Content

    private func refresh() {
        // A drag whose mouse-up was lost (its grip went away mid-drag) must not freeze painting. The
        // button reads as released a moment before the mouse-up arrives, so only a release that has
        // lasted half a second counts.
        if drag != nil, NSEvent.pressedMouseButtons & 1 == 0 {
            if let since = dragReleasedSince, Date().timeIntervalSince(since) > 0.5 {
                drag = nil
                dragReleasedSince = nil
                dropHandles()
            } else if dragReleasedSince == nil {
                dragReleasedSince = Date()
            }
        } else {
            dragReleasedSince = nil
        }
        guard enabled, drag == nil else { return }
        // Nothing is painted in a window while it scrolls, so there is nothing to read for until it stops.
        if !scrolling.isEmpty, !forceAll { return }
        if busy {
            pending = true
            return
        }
        // Only apps with saved highlights are ever read.
        // Web highlights the browser extension is painting inside the page are left to it.
        let painted = ExtensionPaint.read()
        let reportedAt = Date()
        let saved = highlights().filter { !ExtensionPaint.paints($0, in: $0.appBundleID, report: painted, now: reportedAt) }
        let bundles = Set(saved.map(\.appBundleID)).filter(WindowReader.canRead)
        // Asking the system for every running app is slow, so the answer is kept for a couple
        // of seconds; an app launched meanwhile is picked up on the next refresh of the list.
        if Date().timeIntervalSince(runningListedAt) > 2 || bundles != runningFor {
            running = NSWorkspace.shared.runningApplications.filter { app in
                app.bundleIdentifier.map(bundles.contains) == true
            }
            runningListedAt = Date()
            runningFor = bundles
        }
        let apps = running.filter { !$0.isTerminated && !$0.isHidden }
        guard !apps.isEmpty else {
            if !current.isEmpty { clear() }
            return
        }
        // On the steady beat, an app that is expensive to read waits its turn; after a scroll
        // or an edit everything is read at once.
        let now = Date()
        let everything = forceAll
        forceAll = false
        if pardonBenched {
            pardonBenched = false
            for app in apps { watchdog.pardon(app.processIdentifier) }
        }
        let uptime = ProcessInfo.processInfo.systemUptime
        let frames: (CGWindowID) -> Int? = { [pixels] in pixels.frames($0) }
        let due = apps.filter {
            let pid = $0.processIdentifier
            guard watchdog.allows(pid, now: uptime), everything || now >= (notBefore[pid] ?? .distantPast) else { return false }
            // Nothing on screen changed since the last read: it would find the same.
            if !everything, !gate.needsRead(pid, windows: windowsOf[pid] ?? [], frames: frames, now: uptime) {
                skippedReads += 1
                return false
            }
            return true
        }
        if uptime - skipsLoggedAt > 30 {
            if skippedReads > 0 { ScreenCapture.log("reads skipped, pixels unchanged: \(skippedReads)") }
            skippedReads = 0
            skipsLoggedAt = uptime
        }
        for app in due {
            gate.read(app.processIdentifier, windows: windowsOf[app.processIdentifier] ?? [], frames: frames, now: uptime)
        }
        let waiting = Set(apps.map(\.processIdentifier)).subtracting(due.map(\.processIdentifier))
        // Even with no app due to be read, the windows themselves are checked every beat: paint for
        // a window that closed, moved or lost focus must not wait for its app's next read.
        busy = true
        let started = generation
        let registry = registry
        let sessions = sessions
        let passBegan = Date()
        let readBegan = ProcessInfo.processInfo.systemUptime
        // Windows whose agent is working are read too when paint follows its text by the pixels,
        // but only every couple of seconds: the pixels keep their paint in place meanwhile, and a
        // working terminal is large and its text a moment stale anyway.
        let readBusy = pixels.enabled && Date().timeIntervalSince(busyReadAt) > Self.busyReadEvery
        if readBusy { busyReadAt = Date() }
        let followsByPixels = readBusy
        work.async { [weak self] in
            let owners = WindowReader.windowOwnersOnScreen()
            let ordinary = Dictionary(grouping: owners.filter { $0.layer == 0 }, by: \.owner).mapValues { $0.map(\.window) }
            let order = owners.map(\.window)
            let onScreen = Set(order)
            let ownerOf = Dictionary(owners.map { ($0.window, $0.owner) }, uniquingKeysWith: { first, _ in first })
            let boundsOf = Dictionary(owners.map { ($0.window, $0.bounds) }, uniquingKeysWith: { first, _ in first })
            var pass = PaintComputer.Pass()
            var cost: [pid_t: Double] = [:]
            // Each app is read at the same time as the others: a slow one adds nothing to their wait.
            let parts = Self.inParallel(due) { app in
                PaintComputer.compute(
                    app: app, highlights: saved.filter { $0.appBundleID == app.bundleIdentifier }, registry: registry,
                    sessions: sessions, onScreen: onScreen, skipBusy: !followsByPixels)
            }
            for (app, part) in zip(due, parts) {
                pass.paintings += part.paintings
                pass.unread += part.unread
                pass.busy += part.busy
                cost[app.processIdentifier] = part.seconds
            }
            let focused = WindowReader.focusedWindowID()
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.windowsOf = ordinary
                let rerun = self.pending
                self.pending = false
                let names = Dictionary(due.map { ($0.processIdentifier, $0.localizedName ?? "an app") }, uniquingKeysWith: { a, _ in a })
                for (pid, seconds) in cost {
                    if self.watchdog.record(pid, seconds: seconds, now: ProcessInfo.processInfo.systemUptime) {
                        ScreenCapture.log(String(format: "reading %@ took %.1fs: left alone for a while", names[pid] ?? "an app", seconds))
                    }
                    // Spend at most about a sixth of the time reading any one app. An app whose every
                    // painted window is followed by its pixels needs reading far less: only to notice
                    // new text, and it is read at once whenever its text comes to rest anyway.
                    let followed = self.base.values.filter { $0.processID == pid }
                    let allFollowed = !followed.isEmpty && followed.allSatisfy { self.pixels.follows($0.windowID) }
                    let floor: TimeInterval = allFollowed ? Self.followedReadEvery : 0
                    self.notBefore[pid] = Date().addingTimeInterval(min(3, max(floor, seconds * 6 - 0.15)))
                }
                // Started before the latest scroll or edit: its geometry describes a screen that is gone.
                guard self.generation == started, self.enabled, self.drag == nil else {
                    self.forceAll = true
                    self.refresh()
                    return
                }
                self.accept(pass, onScreen: onScreen, waiting: waiting, ownerOf: ownerOf, boundsOf: boundsOf, readBegan: readBegan)
                self.applied += 1
                // Window order and focus from before a click that has since been acted on are stale.
                if self.restackedAt < passBegan {
                    self.focusedWindow = focused
                    self.stacking = order
                }
                self.render()
                if rerun { self.refresh() }
            }
        }
    }

    /// Runs `work` on every item at once and returns the results in order.
    nonisolated private static func inParallel<Item, Result>(_ items: [Item], _ work: (Item) -> Result) -> [Result] {
        guard items.count > 1 else { return items.map(work) }
        var results = [Result?](repeating: nil, count: items.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: items.count) { index in
            let result = work(items[index])
            lock.lock()
            results[index] = result
            lock.unlock()
        }
        return results.map { $0! }
    }

    private func accept(
        _ pass: PaintComputer.Pass, onScreen: Set<CGWindowID>, waiting: Set<pid_t>, ownerOf: [CGWindowID: pid_t],
        boundsOf: [CGWindowID: CGRect], readBegan: TimeInterval
    ) {
        var next: [CGWindowID: PaintComputer.Painting] = [:]
        var placed: [PaintComputer.Painting] = []
        var retryIn: TimeInterval?
        // Windows of apps that were not read this beat keep what they had, as long as the window
        // number still belongs to the same app (numbers of closed windows get reused). A window
        // that has moved takes its paint with it; one that changed size is left for its next read.
        for (windowID, painting) in base
        where waiting.contains(painting.processID) && onScreen.contains(windowID) && ownerOf[windowID] == painting.processID {
            guard let bounds = boundsOf[windowID], !bounds.isNull else { continue }
            let sameSize = abs(bounds.width - painting.frame.width) < 1 && abs(bounds.height - painting.frame.height) < 1
            guard sameSize else { continue }
            let dx = bounds.minX - painting.frame.minX, dy = bounds.minY - painting.frame.minY
            next[windowID] = abs(dx) < 0.5 && abs(dy) < 0.5 ? painting : PaintComputer.moved(painting, by: dx, dy)
        }
        for painting in pass.paintings {
            // Text that was moving when the read began may have been read where it used to be: the
            // pixels know better. Keep following them, and read again once the text has been still.
            if pixels.follows(painting.windowID), let kept = base[painting.windowID], ownerOf[painting.windowID] == kept.processID {
                let lag = painting.marks.contains(where: { $0.terminal != nil }) ? Self.terminalReadLag : 0.02
                let trustedFrom = pixels.lastMotion(painting.windowID) + lag
                if readBegan < trustedFrom {
                    next[painting.windowID] = kept
                    retryIn = min(retryIn ?? .infinity, trustedFrom - readBegan + 0.05)
                    continue
                }
            }
            next[painting.windowID] = painting
            placed.append(painting)
            misses[painting.windowID] = 0
            let terminal = painting.marks.contains(where: { $0.terminal != nil })
            // Only the highlights' own places count as motion: a clock or status line changing elsewhere does not.
            if rest.read(painting.windowID, rects: terminal ? painting.rects : nil, now: Date()) { returnAfterWork() }
            if terminal { titles.watch(processID: painting.processID) }
        }
        // A window whose agent is working keeps what it had, stepped aside until the work ends.
        for windowID in pass.busy {
            rest.busy(windowID)
            if let kept = base[windowID], ownerOf[windowID] == kept.processID { next[windowID] = kept }
            // Listen for this window's title too, or the end of the work could go unnoticed.
            if let owner = ownerOf[windowID] { titles.watch(processID: owner) }
        }
        // A window that could not be read has not been shown to be empty: keep its paint for a
        // few beats instead of blinking it off, then give up.
        for windowID in pass.unread {
            misses[windowID, default: 0] += 1
            if misses[windowID, default: 0] <= 4, let kept = base[windowID], ownerOf[windowID] == kept.processID { next[windowID] = kept }
        }
        // How far the pixels had drifted from the truth: a fresh read against what was being shown.
        for painting in placed where motion[painting.windowID] != nil {
            let shown = Dictionary((current[painting.windowID]?.marks ?? []).map { ($0.highlightID, $0) }, uniquingKeysWith: { a, _ in a })
            let errors = painting.marks.compactMap { mark -> String? in
                guard let was = shown[mark.highlightID]?.rects.first, let now = mark.rects.first else { return nil }
                return String(format: "%.0f", now.minY - was.minY)
            }
            ScreenCapture.log("follow window \(painting.windowID): read corrects by \(errors.joined(separator: ",")) pt")
        }
        base = next
        // Freshly read paint is where its text is now: following starts again from there.
        for painting in placed {
            motion[painting.windowID] = nil
            pixels.place(painting)
        }
        motion = motion.filter { next[$0.key] != nil }
        current = next.mapValues { painting in
            motion[painting.windowID].map { PaintComputer.followed(painting, offsets: $0.offsets, hidden: $0.hidden) } ?? painting
        }
        if let retryIn {
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, retryIn)) { [weak self] in self?.invalidate() }
        }
        misses = misses.filter { onScreen.contains($0.key) }
        rest.forget(allBut: onScreen)
    }

    // MARK: Stacking

    /// Puts every overlay where the last known content and the current focus say it belongs.
    private func render() {
        guard enabled else { return }
        var shown = Set<CGWindowID>()
        for (windowID, painting) in current
        where !painting.rects.isEmpty && stacking.contains(windowID)
            && (pixels.follows(windowID) || (!scrolling.contains(windowID) && !isMoving(windowID, painting)))
        {
            if drag?.target.windowID == windowID { shown.insert(windowID); continue }
            shown.insert(windowID)
            let overlay = overlays[windowID] ?? Overlay()
            overlays[windowID] = overlay
            overlay.show(
                windowFrame: painting.frame, items: items(for: painting.marks), above: windowID, focused: windowID == focusedWindow,
                stacking: stacking)
        }
        for (windowID, overlay) in overlays where !shown.contains(windowID) {
            overlay.hide(animated: scrolling.contains(windowID) || current[windowID].map { isMoving(windowID, $0) } == true)
            if !stacking.contains(windowID), !scrolling.contains(windowID) {
                // Taken down now: a fade still running would otherwise leave it on screen, unowned.
                overlay.hide(animated: false)
                overlays[windowID] = nil
            }
        }
        reconcileHover()
        // Follow the text of every painted window on screen, whether or not anything shows right now.
        pixels.sync(base.values.filter { stacking.contains($0.windowID) }, focused: focusedWindow)
        let summary = shown.sorted().map { "window \($0) rects=\(current[$0]?.rects.count ?? 0)\($0 == focusedWindow ? " focused" : "")" }
            .joined(separator: "; ")
        if summary != lastSummary {
            lastSummary = summary
            ScreenCapture.log("paint \(summary.isEmpty ? "nothing" : summary)")
        }
    }

    /// Focus or window order changed. No text is re-read: the paint is right, only its place in the stack is not.
    private func restack() {
        guard enabled, !current.isEmpty, drag == nil else { return }
        // On its own queue: neither a slow read nor a slow position lookup may hold it up.
        restacker.async { [weak self] in
            let order = WindowReader.windowsOnScreen()
            let focused = WindowReader.focusedWindowID()
            DispatchQueue.main.async {
                guard let self, self.drag == nil else { return }
                self.stacking = order
                self.focusedWindow = focused
                self.restackedAt = Date()
                self.render()
            }
        }
    }

    // MARK: Scrolling

    private func scrolled() {
        guard enabled, drag == nil else { return }
        let now = Date()
        // Find the window being scrolled once per gesture, not once per event.
        let newGesture = scrollTarget == nil || now.timeIntervalSince(lastScroll) > 0.15
        if newGesture {
            scrollTarget = Self.topWindow(at: mousePoint)
            // Any read begun before the scroll describes positions that are about to be wrong,
            // whether or not anything is painted in this window yet.
            generation += 1
        }
        lastScroll = now
        scrollEnded?.cancel()
        let ended = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let stopped = self.scrolling
            self.scrolling.removeAll()
            self.scrollTarget = nil
            self.invalidate()  // a full read confirms everything
            // Meanwhile, bring the paint back at once from the elements already known.
            for windowID in stopped { self.restore(windowID) }
        }
        scrollEnded = ended
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: ended)
        guard let target = scrollTarget, current[target]?.rects.isEmpty == false || PaintComputer.followedCount(windowID: target) > 0
        else { return }
        // Paint that moves with its text has no need to step aside.
        if pixels.follows(target) { return }
        if scrolling.insert(target).inserted {
            overlays[target]?.hide(animated: true)
            if hovered?.windowID == target { dropHandles() }
        }
    }

    /// Repaints one window from the elements the last full read found: a few quick position
    /// lookups, so the paint is back within a frame or two of the scroll stopping.
    private func restore(_ windowID: CGWindowID) {
        let saved = highlights()
        let registry = registry
        let seen = applied
        let began = generation
        follower.async { [weak self] in
            let painting = PaintComputer.follow(windowID: windowID, highlights: saved, registry: registry)
            DispatchQueue.main.async {
                guard let self, let painting, self.enabled, self.drag == nil, !self.scrolling.contains(windowID), self.applied == seen,
                    self.generation == began
                else { return }
                self.base[windowID] = painting
                self.motion[windowID] = nil
                self.pixels.place(painting)
                self.current[windowID] = painting
                self.render()
            }
        }
    }

    // MARK: Following moving text

    /// The pixels say a window's text moved: draw its paint where the text is now, at once.
    private func followed(_ windowID: CGWindowID, _ newMotion: MotionFollower.Motion) {
        guard enabled, drag == nil, let painting = base[windowID] else { return }
        // A read in flight may describe where the text used to be; `accept` keeps the followed paint
        // over any read that began before the text came to rest.
        let offsets = newMotion.offsets.values.map { String(format: "%.0f", $0) }.sorted().joined(separator: ",")
        ScreenCapture.log("follow window \(windowID): moved [\(offsets)] pt, hidden \(newMotion.hidden.count)")
        motion[windowID] = newMotion
        current[windowID] = PaintComputer.followed(painting, offsets: newMotion.offsets, hidden: newMotion.hidden)
        if hovered?.windowID == windowID { dropHandles() }
        render()
    }

    // MARK: Colours, badges and notes

    private var firstShown: [String: Date] = [:]
    private var emphasisEnds: DispatchWorkItem?
    private static let emphasisFor = 1.6

    /// What to draw for a window's marks: each in its highlight's colour, the agent's pointers
    /// with their badge and note, and a pointer that has only just appeared drawn bolder.
    private func items(for marks: [PaintComputer.Mark]) -> [OverlayItem] {
        let saved = Dictionary(highlights().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let now = Date()
        var stillEmphasized = false
        let items = marks.compactMap { mark -> OverlayItem? in
            guard let highlight = saved[mark.highlightID] else { return nil }
            let isPointer = highlight.author == .agent
            var emphasized = false
            if isPointer {
                let since = firstShown[mark.highlightID] ?? now
                firstShown[mark.highlightID] = since
                emphasized = now.timeIntervalSince(since) < Self.emphasisFor
                stillEmphasized = stillEmphasized || emphasized
            }
            return OverlayItem(
                rects: mark.rects, color: highlight.color, isPointer: isPointer, label: highlight.label, note: highlight.note,
                emphasized: emphasized, visible: mark.visibleArea, covers: mark.covers)
        }
        if stillEmphasized, emphasisEnds == nil {
            // Redraw once the emphasis has run its course, to settle to the normal look.
            let settle = DispatchWorkItem { [weak self] in
                self?.emphasisEnds = nil
                self?.render()
            }
            emphasisEnds = settle
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.emphasisFor + 0.05, execute: settle)
        }
        if firstShown.count > 500 { firstShown = firstShown.filter { saved[$0.key] != nil } }
        return items
    }

    // MARK: Terminals

    /// True while a terminal window's text is moving or has only just stopped.
    private func isMoving(_ windowID: CGWindowID, _ painting: PaintComputer.Painting) -> Bool {
        rest.isMoving(
            windowID, hasTerminalMarks: painting.marks.contains(where: { $0.terminal != nil }), title: painting.windowTitle, now: Date())
    }

    /// Comes back once the last of an agent's output has settled, without waiting for the next beat.
    private func returnAfterWork() {
        DispatchQueue.main.asyncAfter(deadline: .now() + RestTracker.settleAfterWork + 0.05) { [weak self] in self?.invalidate() }
    }

    /// The agent in this window has started or is still working: step aside before the text moves.
    private func titleChanged(_ windowID: CGWindowID, title: String) {
        if rest.title(windowID, title, now: Date()) { returnAfterWork() }
        guard TerminalAdapter.showsAgentWork(title), !pixels.follows(windowID) else { return }
        guard let overlay = overlays[windowID], overlay.isShowing, current[windowID]?.marks.contains(where: { $0.terminal != nil }) == true
        else { return }
        overlay.hide(animated: true)
        if hovered?.windowID == windowID, drag == nil { dropHandles() }
    }

    // MARK: Hover

    private var mainHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// The mouse position in accessibility coordinates (origin at the top-left of the main display).
    private var mousePoint: CGPoint {
        let location = NSEvent.mouseLocation
        return CGPoint(x: location.x, y: mainHeight - location.y)
    }

    private func mouseMoved() {
        // Mouse events arrive far faster than a decision is needed.
        guard Date().timeIntervalSince(lastHoverCheck) > 0.03 else { return }
        lastHoverCheck = Date()
        reconcileHover()
    }

    /// Highlights that are painted right now and can be edited in place.
    private var editable: [Placed] {
        current.flatMap { windowID, painting -> [Placed] in
            guard !scrolling.contains(windowID), overlays[windowID]?.isShowing == true else { return [] }
            // Every highlight can be removed; those whose app can point at characters can be resized.
            return painting.marks.map { Placed(windowID: windowID, mark: $0) }
        }
    }

    /// Makes the controls agree with what is painted and where the mouse is. Called when the
    /// mouse moves and after every repaint, so a still mouse gets its controls back too.
    private func reconcileHover() {
        guard enabled, drag == nil else { return }
        let point = mousePoint
        let candidates = editable
        let under = candidates.first { item in
            item.mark.rects.contains { $0.insetBy(dx: -3, dy: -3).contains(point) } && Self.topWindow(at: point) == item.windowID
        }
        if let under {
            hideHandles?.cancel()
            hideHandles = nil
            hovered = under
            handles.show(on: under.mark.rects, resizable: under.mark.placement != nil)
            return
        }
        guard let shownFor = hovered, handles.isShowing else { return }
        // The highlight the controls belong to has gone (scrolled away, deleted, covered): drop them now.
        guard let still = candidates.first(where: { $0 == shownFor }) else {
            dropHandles()
            return
        }
        if handles.contains(NSEvent.mouseLocation) {
            hideHandles?.cancel()
            hideHandles = nil
            hovered = still
            handles.show(on: still.mark.rects, resizable: still.mark.placement != nil)  // follow the highlight if it moved
        } else if hideHandles == nil {
            // A short grace period, so the mouse can travel from the text to a grip.
            let leave = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.hideHandles = nil
                if self.drag == nil, !self.handles.contains(NSEvent.mouseLocation) { self.dropHandles() }
            }
            hideHandles = leave
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: leave)
        }
    }

    private func dropHandles() {
        hideHandles?.cancel()
        hideHandles = nil
        handles.hide()
        hovered = nil
    }

    /// The frontmost ordinary window at a point, ignoring this app's own overlays and controls.
    private static func topWindow(at point: CGPoint) -> CGWindowID? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let own = ProcessInfo.processInfo.processIdentifier
        for window in list {
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value != own,
                (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                let bounds = window[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: bounds),
                rect.contains(point)
            else { continue }
            return (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        }
        return nil
    }

    // MARK: Dragging a grip

    private func beginDrag(_ edge: TerminalGrid.Edge) {
        guard let hovered else { return }
        hideHandles?.cancel()
        hideHandles = nil
        generation += 1  // anything being worked out now would overwrite the preview
        guard hovered.mark.placement != nil else { return }
        drag = (hovered, edge, hovered.mark.range, hovered.mark.range)
    }

    private func continueDrag() {
        guard var active = drag, let placement = active.target.mark.placement, let offset = placement.offset(at: mousePoint),
            let painting = current[active.target.windowID]
        else { return }
        // The moving end may not cross the fixed one.
        var range = active.range
        switch active.edge {
        case .start: if offset < range.end { range.start = offset } else { return }
        case .end: if offset > range.start { range.end = offset } else { return }
        }
        guard range != active.range else { return }
        let rects = placement.rectangles(for: range)
        guard !rects.isEmpty else { return }
        active.range = range
        active.target.mark.range = range
        active.target.mark.rects = rects
        drag = active
        // Preview: this highlight at its new size, the window's other highlights unchanged.
        let marks = painting.marks.map { $0.highlightID == active.target.mark.highlightID ? active.target.mark : $0 }
        overlays[active.target.windowID]?.show(
            windowFrame: painting.frame, items: items(for: marks), above: active.target.windowID,
            focused: active.target.windowID == focusedWindow, stacking: stacking)
        handles.show(on: rects, resizable: true)
    }

    private func endDrag() {
        guard let finished = drag else { return }
        func finish() {
            drag = nil
            dropHandles()
            invalidate()
        }
        guard let placement = finished.target.mark.placement, finished.range != finished.original,
            let saved = highlights().first(where: { $0.id == finished.target.mark.highlightID }),
            let context = placement.context(for: finished.range)
        else {
            finish()
            return
        }
        let registry = registry
        work.async { [weak self] in
            // Re-capturing reads the session file, so it stays off the main thread.
            let resized = registry.resize(saved, to: context)
            DispatchQueue.main.async {
                guard let self else { return }
                if let resized {
                    self.save?(resized)
                } else {
                    self.report?("Could not resize the highlight", "The new range is not all inside the same message.")
                }
                finish()
            }
        }
    }

    private func removeHovered() {
        guard let hovered else { return }
        delete?(hovered.mark.highlightID)
        // Take it off the screen now; the next read will confirm it.
        func without(_ painting: PaintComputer.Painting?) -> PaintComputer.Painting? {
            guard var painting else { return nil }
            painting.marks.removeAll { $0.highlightID == hovered.mark.highlightID }
            painting.rects = painting.marks.flatMap(\.rects)
            return painting
        }
        if let painting = without(base[hovered.windowID]) { base[hovered.windowID] = painting }
        if let painting = without(current[hovered.windowID]) { current[hovered.windowID] = painting }
        dropHandles()
        render()
        invalidate()
    }
}
