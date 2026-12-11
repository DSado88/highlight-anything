import AppKit
import ApplicationServices

/// Works out, for the front window of an app, where each saved highlight should be drawn.
public enum PaintComputer {
    public struct Painting: Sendable {
        /// The target window, in accessibility coordinates.
        public var frame: CGRect
        public var rects: [CGRect]
        public var matches: [PaintMatch]
        /// What was read, for diagnostics.
        public var windowTitle: String = ""
        public var fragmentLengths: [Int] = []
        public var windowID: CGWindowID = 0
        public var isFocused = false
        public var processID: pid_t = 0
        /// The same paint, kept apart per highlight, with what is needed to edit it in place.
        public var marks: [Mark] = []
        /// Why a match could not be drawn, for diagnostics.
        public var notes: [String] = []
    }

    /// One highlight as painted in one window.
    public struct Mark: Sendable {
        public var highlightID: String
        public var rects: [CGRect]
        public var range: TextSpan
        /// Present for terminals: everything needed to turn a screen point back into a text position.
        public var terminal: TerminalPlacement?
        /// How to edit this highlight in place, whatever app it is in: present when the app can say
        /// which character is under a point. Nil once the paint has moved since it was read.
        public var placement: (any MarkPlacement)?
        /// The part of the window its text can be seen in: inside every scrolling area around it,
        /// so paint never sits on a fixed header or the box you type in. Nil means the whole window.
        public var visibleArea: CGRect?
        /// Where the text is, before any clipping. Paint is cut from this afresh every time it moves.
        public var raw: [CGRect] = []
        /// Things floating over the text (a reply box, a sticky header), found by hit testing.
        public var covers: [CGRect] = []
    }

    /// The paint for text at `raw`: inside the visible area, with whatever floats over the text cut away.
    public static func clip(_ raw: [CGRect], area: CGRect, covers: [CGRect]) -> [CGRect] {
        raw.flatMap { rect -> [CGRect] in
            let inside = rect.intersection(area)
            guard !inside.isNull else { return [] }
            return covers.reduce([inside]) { pieces, cover in pieces.flatMap { subtract(cover, from: $0) } }
        }
        .filter { $0.width > 1 && $0.height > 1 }
    }

    /// What is left of `rect` with `cover` taken out: up to four pieces, above, below, left and right.
    static func subtract(_ cover: CGRect, from rect: CGRect) -> [CGRect] {
        let overlap = rect.intersection(cover)
        guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { return [rect] }
        var pieces: [CGRect] = []
        if overlap.minY > rect.minY { pieces.append(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: overlap.minY - rect.minY)) }
        if overlap.maxY < rect.maxY { pieces.append(CGRect(x: rect.minX, y: overlap.maxY, width: rect.width, height: rect.maxY - overlap.maxY)) }
        if overlap.minX > rect.minX { pieces.append(CGRect(x: rect.minX, y: overlap.minY, width: overlap.minX - rect.minX, height: overlap.height)) }
        if overlap.maxX < rect.maxX {
            pieces.append(CGRect(x: overlap.maxX, y: overlap.minY, width: rect.maxX - overlap.maxX, height: overlap.height))
        }
        return pieces
    }

    /// What covers a painted line, given the chain of elements a hit test on the line found (the hit
    /// first, then its ancestors) and the text element's own chain. The cover is the outermost part of
    /// the hit that is not shared with the text: the whole reply box, not the field inside it. Nothing
    /// when the hit is the text, part of its paragraph, or too big to be told apart from the page.
    static func occluder<ID: Equatable>(hit: [(ID, CGRect)], text: [(ID, CGRect)], area: CGRect) -> CGRect? {
        guard let first = hit.first else { return nil }
        // The text itself, or one of its ancestors (the hit landed on its paragraph's padding).
        if text.contains(where: { $0.0 == first.0 }) || hit.contains(where: { $0.0 == text.first?.0 }) { return nil }
        guard let shared = hit.firstIndex(where: { node in text.contains(where: { $0.0 == node.0 }) }), shared > 0,
            let depth = text.firstIndex(where: { $0.0 == hit[shared].0 })
        else { return nil }
        // Sharing the text's own parent means an inline neighbour on the same line, such as a link.
        guard depth > 1 else { return nil }
        let cover = hit[shared - 1].1
        let covered = cover.intersection(area)
        guard !covered.isNull, covered.width * covered.height < 0.9 * area.width * area.height else { return nil }
        return cover
    }

    /// Where text inside these scrolling areas can be seen: the part of the window they all overlap.
    public static func visibleArea(window: CGRect, scrollingAncestors: [CGRect]) -> CGRect {
        scrollingAncestors.reduce(window) { area, frame in
            area.intersection(frame)
        }
    }

    /// What floats over the text on these lines (a reply box, a sticky header): each line is hit
    /// tested near its top, middle and bottom, and a hit that is not the text is traced to the outermost
    /// element it does not share with the text. Lines past a dozen are not tested, to bound the cost.
    static func covers(over lines: [CGRect], of element: AXUIElement, processID: pid_t, area: CGRect) -> [CGRect] {
        let candidates = lines.map { $0.intersection(area) }.filter { !$0.isNull && $0.height > 1 }.prefix(12)
        guard !candidates.isEmpty else { return [] }
        let app = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(app, 0.1)
        let text = chain(from: element)
        var found: [CGRect] = []
        for line in candidates {
            for y in [line.minY + line.height * 0.2, line.midY, line.maxY - line.height * 0.2] {
                var hit: AXUIElement?
                guard AXUIElementCopyElementAtPosition(app, Float(line.midX), Float(y), &hit) == .success, let hit else { continue }
                let hitChain = chain(from: hit, stoppingAt: text.map(\.0))
                if let cover = occluder(hit: hitChain, text: text, area: area), !found.contains(cover) { found.append(cover) }
            }
        }
        return found
    }

    /// An element and its ancestors, each with its frame, up to the window; stopping after the first
    /// element that is one of `stoppingAt`.
    static func chain(from element: AXUIElement, stoppingAt: [Same] = []) -> [(Same, CGRect)] {
        var nodes: [(Same, CGRect)] = []
        var current: AXUIElement? = element
        for _ in 0..<32 {
            guard let node = current else { break }
            let same = Same(node)
            nodes.append((same, WindowReader.frame(node) ?? .null))
            if stoppingAt.contains(same) { break }
            if ScreenCapture.string(node, kAXRoleAttribute as String) == kAXWindowRole as String { break }
            current = ScreenCapture.element(node, kAXParentAttribute as String)
        }
        return nodes
    }

    /// An accessibility element compared by identity.
    struct Same: Equatable {
        let element: AXUIElement
        init(_ element: AXUIElement) { self.element = element }
        static func == (a: Same, b: Same) -> Bool { CFEqual(a.element, b.element) }
    }

    /// The frames of the scrolling areas an element sits in, nearest first.
    static func scrollingAncestors(of element: AXUIElement) -> [CGRect] {
        var frames: [CGRect] = []
        var current = element
        for _ in 0..<16 {
            guard let parent = ScreenCapture.element(current, kAXParentAttribute as String) else { break }
            let role = ScreenCapture.string(parent, kAXRoleAttribute as String)
            if role == kAXWindowRole as String { break }
            if role == kAXScrollAreaRole as String, let frame = WindowReader.frame(parent) { frames.append(frame) }
            current = parent
        }
        return frames
    }

    public struct TerminalPlacement: MarkPlacement {
        public var grid: TerminalGrid
        public var frame: CGRect
        public var scale: CGFloat
        public var padding: CGPoint
        public var text: String
        public var windowTitle: String
        public var documentURL: String?
        public var appBundleID: String
        public var appName: String

        public func rectangles(for range: TextSpan) -> [CGRect] {
            grid.rectangles(for: range, in: text, frame: frame, scale: scale, padding: padding)
        }

        public func offset(at point: CGPoint) -> Int? {
            grid.offset(at: point, in: text, frame: frame, scale: scale, padding: padding)
        }

        /// What the hotkey would have captured had `range` been selected by hand.
        public func context(for range: TextSpan) -> CaptureContext? {
            CaptureContext.selecting(
                range, in: text, appBundleID: appBundleID, appName: appName, windowTitle: windowTitle, documentURL: documentURL)
        }
    }

    /// A painting whose window has moved by (dx, dy) without anything inside it changing.
    public static func moved(_ painting: Painting, by dx: CGFloat, _ dy: CGFloat) -> Painting {
        var moved = painting
        moved.frame = painting.frame.offsetBy(dx: dx, dy: dy)
        moved.rects = painting.rects.map { $0.offsetBy(dx: dx, dy: dy) }
        moved.marks = painting.marks.map { mark in
            var shifted = mark
            shifted.rects = mark.rects.map { $0.offsetBy(dx: dx, dy: dy) }
            shifted.visibleArea = mark.visibleArea?.offsetBy(dx: dx, dy: dy)
            shifted.raw = mark.raw.map { $0.offsetBy(dx: dx, dy: dy) }
            shifted.covers = mark.covers.map { $0.offsetBy(dx: dx, dy: dy) }
            if var placement = shifted.terminal {
                placement.frame = placement.frame.offsetBy(dx: dx, dy: dy)
                shifted.terminal = placement
                shifted.placement = placement
            }
            return shifted
        }
        return moved
    }

    public struct Pass: Sendable {
        public var paintings: [Painting] = []
        /// Windows that are on screen but could not be read this time; their paint should be kept, not dropped.
        public var unread: [CGWindowID] = []
        /// Windows skipped because an agent in them is working.
        public var busy: [CGWindowID] = []
        /// How long the pass took, so slow apps can be read less often.
        public var seconds: Double = 0

        public init(paintings: [Painting] = [], unread: [CGWindowID] = []) {
            self.paintings = paintings
            self.unread = unread
        }
    }

    /// One painting per readable on-screen window of the app, including windows with nothing to paint.
    public static func compute(
        app: NSRunningApplication, highlights: [Highlight], registry: AdapterRegistry, sessions: ClaudeSessionIndex,
        onScreen: Set<CGWindowID>? = nil, skipBusy: Bool = false
    ) -> Pass {
        // One pass over the app is one read: what is asked about which session a window shows is
        // shared by every window and highlight in it, and asked again next pass.
        ReadScope.run {
            computeOnce(app: app, highlights: highlights, registry: registry, sessions: sessions, onScreen: onScreen, skipBusy: skipBusy)
        }
    }

    private static func computeOnce(
        app: NSRunningApplication, highlights: [Highlight], registry: AdapterRegistry, sessions: ClaudeSessionIndex,
        onScreen: Set<CGWindowID>?, skipBusy: Bool
    ) -> Pass {
        let started = Date()
        let scan = WindowReader.readAll(
            app: app, onScreen: onScreen, skipBusy: skipBusy,
            wanted: { title, document in registry.couldAppear(highlights, inWindowTitled: title, documentURL: document) },
            windowDevices: { bundleID, title in registry.windowDevices(bundleID: bundleID, title: title) })
        // A session's terminal is looked up once per pass, however many highlights share it.
        var grids: [String: (grid: TerminalGrid, pid: pid_t)?] = [:]
        var openGrids: [TerminalGrid]?
        var pass = Pass(unread: scan.unread)
        pass.busy = scan.busy
        for reading in scan.readings {
            let matches = remembered(for: reading, highlights: highlights, registry: registry)
            let isTerminal = TerminalAdapter.bundleIDs.contains(reading.snapshot.appBundleID)
            var marks: [Mark] = []
            var notes: [String] = []
            var followed: [Followed] = []
            for match in matches where reading.elements.indices.contains(match.fragmentIndex) {
                let element = reading.elements[match.fragmentIndex]
                var mark = Mark(highlightID: match.highlightID, rects: [], range: match.range, terminal: nil, placement: nil, visibleArea: nil)
                if isTerminal {
                    guard let highlight = highlights.first(where: { $0.id == match.highlightID }),
                        let frame = elementFrame(element)
                    else { continue }
                    // Highlights from one session share its terminal; anything else is looked up on its own.
                    let session = (try? JSONDecoder().decode(ClaudeLocator.self, from: Data(highlight.locator.utf8)))?.sessionID
                    let key = highlight.adapterID + ":" + (session ?? highlight.id)
                    if grids[key] == nil {
                        let found: (grid: TerminalGrid, pid: pid_t)? = registry.terminalProcess(for: highlight).flatMap { pid in
                            TerminalGrid.read(processID: pid).map { ($0, pid) }
                        }
                        grids[key] = found
                    }
                    let screenText = reading.snapshot.fragments[match.fragmentIndex]
                    guard
                        let grid = terminalGrid(
                            for: screenText, frame: frame, scale: scale(at: frame),
                            padding: padding(for: reading.snapshot.appBundleID, ghosttyPadding: terminalPadding),
                            processGrid: grids[key]??.grid,
                            among: {
                                // Every terminal's size is read only when it is needed, and once per pass.
                                if openGrids == nil { openGrids = TerminalGrid.allOpen() }
                                return openGrids ?? []
                            }())
                    else {
                        notes.append("\(match.highlightID.prefix(8)): no terminal's grid fits this window")
                        continue
                    }
                    let placement = TerminalPlacement(
                        grid: grid, frame: frame, scale: scale(at: frame),
                        padding: padding(for: reading.snapshot.appBundleID, ghosttyPadding: terminalPadding),
                        text: reading.snapshot.fragments[match.fragmentIndex], windowTitle: reading.snapshot.title,
                        documentURL: reading.snapshot.documentURL, appBundleID: reading.snapshot.appBundleID,
                        appName: app.localizedName ?? reading.snapshot.appBundleID)
                    mark.rects = placement.rectangles(for: match.range)
                    mark.terminal = placement
                    mark.placement = placement
                    followed.append(
                        Followed(highlightID: match.highlightID, element: element, range: match.range, text: placement.text, terminal: placement))
                    if mark.rects.isEmpty {
                        let lines = placement.text.components(separatedBy: "\n")
                        let widest = lines.map { TerminalGrid.cells(of: $0).last.map { $0.column + $0.width } ?? 0 }.max() ?? 0
                        notes.append(
                            "\(match.highlightID.prefix(8)): grid \(grid.columns)x\(grid.rows) cells, \(grid.pixelWidth)x\(grid.pixelHeight) px, scale \(placement.scale); screen text \(lines.count) rows, widest \(widest); frame \(Int(frame.width))x\(Int(frame.height))"
                        )
                    }
                } else {
                    mark.rects = WindowReader.rectangles(for: match.range, in: element, text: reading.snapshot.fragments[match.fragmentIndex])
                    if ElementPlacement.canPoint(element) {
                        mark.placement = ElementPlacement(
                            element: element, snapshot: reading.snapshot, fragmentIndex: match.fragmentIndex,
                            appName: app.localizedName ?? reading.snapshot.appBundleID)
                    }
                    if mark.rects.isEmpty {
                        let box = elementFrame(element)
                        let place =
                            box.map { reading.frame.intersects($0) ? "inside the window" : "outside the window (scrolled away)" } ?? "with no frame"
                        notes.append(
                            "\(match.highlightID.prefix(8)): piece \(match.fragmentIndex) is \(place); the app gave no position for the range")
                    }
                    followed.append(
                        Followed(
                            highlightID: match.highlightID, element: element, range: match.range,
                            text: reading.snapshot.fragments[match.fragmentIndex], terminal: nil))
                }
                // Keep paint where the text can be seen: inside the window, and for app text inside
                // the scrolling area it is in, clear of fixed headers and the box you type in.
                if !isTerminal {
                    mark.visibleArea = visibleArea(window: reading.frame, scrollingAncestors: scrollingAncestors(of: element))
                }
                let area = mark.visibleArea ?? reading.frame
                mark.raw = mark.rects
                if !isTerminal { mark.covers = covers(over: mark.raw, of: element, processID: reading.processID, area: area) }
                mark.rects = clip(mark.raw, area: area, covers: mark.covers)
                if let index = followed.lastIndex(where: { $0.highlightID == match.highlightID }) {
                    followed[index].visibleArea = mark.visibleArea
                    followed[index].covers = mark.covers
                }
                if !mark.rects.isEmpty { marks.append(mark) }
            }
            remember(
                FollowedWindow(
                    window: reading.window, frame: reading.frame, title: reading.snapshot.title, processID: reading.processID,
                    marks: followed, terminalDevice: reading.snapshot.terminalDevice),
                for: reading.windowID)
            pass.paintings.append(
                Painting(
                    frame: reading.frame, rects: marks.flatMap(\.rects), matches: matches, windowTitle: reading.snapshot.title,
                    fragmentLengths: reading.snapshot.fragments.map { $0.utf16.count }, windowID: reading.windowID,
                    isFocused: reading.isFocused, processID: reading.processID, marks: marks, notes: notes))
        }
        pass.seconds = Date().timeIntervalSince(started)
        return pass
    }

    // MARK: Not matching the same text twice

    private static let matchLock = NSLock()
    nonisolated(unsafe) private static var matchCache: [CGWindowID: (key: Int, matches: [PaintMatch], at: Date)] = [:]

    /// Finding highlights in a window's text is the expensive step, and most of the time the
    /// text is the same as it was a moment ago. The matches are kept until the window's text
    /// or the saved highlights change; positions are still worked out afresh every time,
    /// because text can move without changing.
    /// Only the text matching is kept: whether the window still shows each highlight's place (a tmux
    /// client switched to another session keeps its tty and text) is asked again every time.
    static func remembered(for reading: WindowReading, highlights: [Highlight], registry: AdapterRegistry) -> [PaintMatch] {
        var hasher = Hasher()
        hasher.combine(reading.snapshot.fragments)
        hasher.combine(reading.snapshot.title)
        hasher.combine(reading.snapshot.documentURL)
        hasher.combine(reading.snapshot.webURL)
        hasher.combine(reading.snapshot.terminalDevice)
        for highlight in highlights {
            hasher.combine(highlight.id)
            hasher.combine(highlight.quote)
            hasher.combine(highlight.locator)
        }
        let key = hasher.finalize()
        matchLock.lock()
        let cached = matchCache[reading.windowID]
        matchLock.unlock()
        // Kept at most two seconds: some answers depend on files the key cannot see (a session
        // renamed after its window title changed), and those must be looked at again.
        if let cached, cached.key == key, Date().timeIntervalSince(cached.at) < 2 {
            return registry.stillShown(cached.matches, highlights: highlights, in: reading.snapshot)
        }
        let matches = registry.paintMatches(highlights, in: reading.snapshot)
        matchLock.lock()
        matchCache[reading.windowID] = (key, matches, Date())
        if matchCache.count > 128 { matchCache = matchCache.filter { $0.key == reading.windowID } }
        matchLock.unlock()
        return matches
    }

    // MARK: Following a scroll

    /// One highlight's place in a window as of the last full read: the element it is in and
    /// the range inside that element. Enough to ask again where it is without re-reading the window.
    struct Followed {
        var highlightID: String
        var element: AXUIElement
        var range: TextSpan
        var text: String
        var terminal: TerminalPlacement?
        var visibleArea: CGRect? = nil
        var covers: [CGRect] = []
    }

    struct FollowedWindow {
        var window: AXUIElement
        var frame: CGRect
        var title: String
        var processID: pid_t
        var marks: [Followed]
        /// The terminal device the window showed at the last full read, for checking which session it shows.
        var terminalDevice: String? = nil
    }

    private static let followLock = NSLock()
    nonisolated(unsafe) private static var followedWindows: [CGWindowID: FollowedWindow] = [:]

    private static func remember(_ window: FollowedWindow, for windowID: CGWindowID) {
        followLock.lock()
        followedWindows[windowID] = window
        if followedWindows.count > 64 { followedWindows = followedWindows.filter { $0.key == windowID || !$0.value.marks.isEmpty } }
        followLock.unlock()
    }

    /// Where a window's known highlights are right now, asked of the elements found by the last
    /// full read. This is what keeps paint attached while the window scrolls: a handful of
    /// position lookups instead of a walk over the whole window. Nil when nothing is known.
    public static func follow(windowID: CGWindowID, highlights: [Highlight], registry: AdapterRegistry) -> Painting? {
        // One read of the window: its highlights share whatever is asked about which session it shows.
        ReadScope.run { followOnce(windowID: windowID, highlights: highlights, registry: registry) }
    }

    private static func followOnce(windowID: CGWindowID, highlights: [Highlight], registry: AdapterRegistry) -> Painting? {
        followLock.lock()
        let known = followedWindows[windowID]
        followLock.unlock()
        guard let known, !known.marks.isEmpty else { return nil }
        let frame = WindowReader.frame(known.window) ?? known.frame
        var marks: [Mark] = []
        // A terminal's text moves under a scroll, so its screen is read once and each highlight found again in it.
        var screens: [(element: AXUIElement, text: String, frame: CGRect?)] = []
        for item in known.marks {
            var mark = Mark(highlightID: item.highlightID, rects: [], range: item.range, terminal: nil, placement: nil, visibleArea: nil)
            if var placement = item.terminal {
                guard let highlight = highlights.first(where: { $0.id == item.highlightID }) else { continue }
                var screen = screens.first(where: { CFEqual($0.element, item.element) })
                if screen == nil {
                    let fresh = (
                        element: item.element, text: ScreenCapture.string(item.element, kAXValueAttribute as String) ?? "",
                        frame: elementFrame(item.element)
                    )
                    screens.append(fresh)
                    screen = fresh
                }
                guard let screen, !screen.text.isEmpty else { continue }
                var snapshot = WindowSnapshot(
                    appBundleID: placement.appBundleID,
                    title: ScreenCapture.string(known.window, kAXTitleAttribute as String) ?? placement.windowTitle,
                    documentURL: placement.documentURL, fragments: [screen.text])
                snapshot.webURL = nil
                snapshot.terminalDevice = known.terminalDevice
                let range = refound(item.range, from: item.text, highlight: highlight, in: snapshot, now: screen.text, registry: registry)
                guard let range else { continue }
                let match = (range: range, ())
                placement.text = screen.text
                if let moved = screen.frame { placement.frame = moved }
                mark.range = match.range
                mark.rects = placement.rectangles(for: match.range)
                mark.terminal = placement
            } else {
                mark.rects = WindowReader.rectangles(for: item.range, in: item.element, text: item.text)
            }
            // What was visible, and what covered the text, at the last full read, moved with the window.
            let dx = frame.minX - known.frame.minX, dy = frame.minY - known.frame.minY
            mark.visibleArea = item.visibleArea?.offsetBy(dx: dx, dy: dy)
            mark.covers = item.covers.map { $0.offsetBy(dx: dx, dy: dy) }
            mark.raw = mark.rects
            mark.rects = clip(mark.raw, area: mark.visibleArea ?? frame, covers: mark.covers)
            if !mark.rects.isEmpty { marks.append(mark) }
        }
        return Painting(
            frame: frame, rects: marks.flatMap(\.rects), matches: [], windowTitle: known.title, fragmentLengths: [],
            windowID: windowID, isFocused: false, processID: known.processID, marks: marks, notes: [])
    }

    /// Where a painted passage is in a terminal's new screen text, once the window is confirmed to still
    /// show the highlight's place. Output usually pushes the passage up unchanged, so the exact painted
    /// characters are looked for first, a plain search; the full matcher only when it was re-wrapped.
    static func refound(
        _ range: TextSpan, from old: String, highlight: Highlight, in window: WindowSnapshot, now screen: String, registry: AdapterRegistry
    ) -> TextSpan? {
        var current = window
        current.fragments = [screen]
        let kept = PaintMatch(highlightID: highlight.id, fragmentIndex: 0, range: range)
        guard !registry.stillShown([kept], highlights: [highlight], in: current).isEmpty else { return nil }
        return shifted(range, from: old, to: screen) ?? registry.paintMatches([highlight], in: current).first?.range
    }

    /// Where the characters at `range` of `old` are in `new`, when they appear there exactly once.
    static func shifted(_ range: TextSpan, from old: String, to new: String) -> TextSpan? {
        let before = old as NSString
        guard range.start >= 0, range.end <= before.length, range.start < range.end else { return nil }
        if old == new { return range }
        let passage = before.substring(with: NSRange(location: range.start, length: range.end - range.start))
        let after = new as NSString
        let first = after.range(of: passage, options: .literal)
        guard first.location != NSNotFound else { return nil }
        // A second copy on screen means this cannot say which one is the highlight.
        let rest = NSRange(location: first.location + 1, length: after.length - first.location - 1)
        guard after.range(of: passage, options: .literal, range: rest).location == NSNotFound else { return nil }
        return TextSpan(first.location, first.location + first.length)
    }

    /// How many highlights the last full read placed in a window, on screen or just off it.
    public static func followedCount(windowID: CGWindowID) -> Int {
        followLock.lock()
        defer { followLock.unlock() }
        return followedWindows[windowID]?.marks.count ?? 0
    }

    /// The grid to measure a terminal window by: its own process's, when that is known and fits
    /// the window, otherwise the one open terminal whose size fits it.
    public static func terminalGrid(
        for screen: String, frame: CGRect, scale: CGFloat, padding: CGPoint, processGrid: TerminalGrid?,
        among open: @autoclosure () -> [TerminalGrid]
    ) -> TerminalGrid? {
        let lines = screen.components(separatedBy: "\n").count
        if let processGrid, TerminalGrid.fitting(lines: lines, frame: frame, scale: scale, padding: padding, among: [processGrid]) != nil {
            return processGrid
        }
        return TerminalGrid.fitting(lines: lines, frame: frame, scale: scale, padding: padding, among: open())
    }

    /// The display a frame is on decides how many pixels make a point.
    static func scale(at frame: CGRect) -> CGFloat {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let screens = NSScreen.screens.map { ($0.frame, $0.backingScaleFactor) }
        return scale(at: frame, screens: screens, mainHeight: mainHeight)
    }

    static func scale(at frame: CGRect, screens: [(CGRect, CGFloat)], mainHeight: CGFloat) -> CGFloat {
        let cocoaFrame = CGRect(x: frame.minX, y: mainHeight - frame.maxY, width: frame.width, height: frame.height)
        let mostVisible = screens.map { screen -> (area: CGFloat, scale: CGFloat) in
            let visible = screen.0.intersection(cocoaFrame)
            return (visible.isNull ? 0 : visible.width * visible.height, screen.1)
        }.max { $0.area < $1.area }
        return mostVisible.map { $0.area > 0 ? $0.scale : 2 } ?? 2
    }

    static func elementFrame(_ element: AXUIElement) -> CGRect? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, "AXFrame" as CFString, &value) == .success, let value,
            CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(value as! AXValue, .cgRect, &rect) ? rect : nil
    }

    static func padding(for bundleID: String, ghosttyPadding: @autoclosure () -> CGPoint) -> CGPoint {
        bundleID == "com.mitchellh.ghostty" ? ghosttyPadding() : .zero
    }

    /// Ghostty's `window-padding-x` and `-y`, read once from its own configuration.
    static let terminalPadding: CGPoint = {
        var padding = CGPoint(x: 2, y: 2)
        let binary = "/Applications/Ghostty.app/Contents/MacOS/ghostty"
        guard FileManager.default.isExecutableFile(atPath: binary) else { return padding }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["+show-config"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return padding }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let value = Double(parts[1].split(separator: ",").first ?? "") else { continue }
            if parts[0] == "window-padding-x" { padding.x = value }
            if parts[0] == "window-padding-y" { padding.y = value }
        }
        return padding
    }()
}

/// Editing a highlight where it is painted: from a point on screen to a place in its text, from a
/// range of its text to rectangles, and from a range to what a capture of it would be. Each kind of
/// window supplies its own; the painter edits them all the same way.
public protocol MarkPlacement: Sendable {
    func rectangles(for range: TextSpan) -> [CGRect]
    /// The text position (UTF-16) nearest a screen point, in accessibility coordinates.
    func offset(at point: CGPoint) -> Int?
    func context(for range: TextSpan) -> CaptureContext?
}

/// Placement in an app's own text element (Messages, Outlook, Teams, browsers), asked of the app.
public struct ElementPlacement: MarkPlacement, @unchecked Sendable {
    let element: AXUIElement
    let snapshot: WindowSnapshot
    let fragmentIndex: Int
    let appName: String
    /// Each character's rectangle, measured once on first use, for apps that can give the
    /// position of a range but cannot say which character is at a point.
    private let measured = Measured()

    private final class Measured: @unchecked Sendable {
        let lock = NSLock()
        var rects: [CGRect?]?
    }

    var text: String { snapshot.fragments[fragmentIndex] }

    /// The longest piece of text whose characters are measured one by one.
    static let longestMeasured = 4000

    /// Whether positions in the element can be worked out at all.
    static func canPoint(_ element: AXUIElement) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyParameterizedAttributeNames(element, &names) == .success, let list = names as? [String] else { return false }
        return list.contains("AXBoundsForRange")
    }

    public func rectangles(for range: TextSpan) -> [CGRect] {
        WindowReader.rectangles(for: range, in: element, text: text)
    }

    public func offset(at point: CGPoint) -> Int? {
        let length = (text as NSString).length
        if let asked = askedOffset(at: point, length: length) { return asked }
        // Measure every character once, then find the nearest edge here.
        measured.lock.lock()
        defer { measured.lock.unlock() }
        if measured.rects == nil {
            guard length <= Self.longestMeasured else { return nil }
            measured.rects = (0..<length).map { index in
                WindowReader.rectangles(for: TextSpan(index, index + 1), in: element, text: text).first
            }
        }
        return Self.nearestEdge(to: point, characters: measured.rects ?? [])
    }

    /// The text position nearest a point, given each character's rectangle (nil where unknown):
    /// the line the point is on (or the nearest line), then the edge nearest it along that line.
    static func nearestEdge(to point: CGPoint, characters: [CGRect?]) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for (index, rect) in characters.enumerated() {
            guard let rect, rect.width > 0 || rect.height > 0 else { continue }
            let dy = point.y < rect.minY ? rect.minY - point.y : (point.y > rect.maxY ? point.y - rect.maxY : 0)
            let dx = point.x < rect.minX ? rect.minX - point.x : (point.x > rect.maxX ? point.x - rect.maxX : 0)
            // Being on the right line matters far more than being near along it.
            let distance = dy * 1000 + dx
            if best == nil || distance < best!.distance { best = (index, distance) }
        }
        guard let best, let rect = characters[best.index] else { return nil }
        return best.index + (point.x > rect.midX ? 1 : 0)
    }

    private func askedOffset(at point: CGPoint, length: Int) -> Int? {
        var position = point
        guard let parameter = AXValueCreate(.cgPoint, &position) else { return nil }
        var value: AnyObject?
        guard AXUIElementCopyParameterizedAttributeValue(element, "AXRangeForPosition" as CFString, parameter, &value) == .success,
            let found = value, CFGetTypeID(found) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(found as! AXValue, .cfRange, &range), range.location >= 0, range.location <= length else { return nil }
        // The edge nearest the point: past the middle of a character is after it.
        let character = rectangles(for: TextSpan(range.location, min(length, range.location + max(1, range.length)))).first
        let after = character.map { point.x > $0.midX } ?? false
        return min(length, range.location + (after ? max(1, range.length) : 0))
    }

    public func context(for range: TextSpan) -> CaptureContext? {
        guard
            var context = CaptureContext.selecting(
                range, in: text, appBundleID: snapshot.appBundleID, appName: appName, windowTitle: snapshot.title,
                documentURL: snapshot.documentURL, webURL: snapshot.webURL)
        else { return nil }
        context.fragments = snapshot.fragments
        context.fragmentIndex = fragmentIndex
        // Run-of-text apps save the words around the quote across the runs, as a capture would.
        let joined = snapshot.joined()
        if joined.starts.indices.contains(fragmentIndex) {
            let start = joined.starts[fragmentIndex]
            let whole = joined.text as NSString
            context.prefix = Anchors.slice(whole, start + range.start - Tuning.savedContext, start + range.start)
            context.suffix = Anchors.slice(whole, start + range.end, start + range.end + Tuning.savedContext)
        }
        return context
    }
}
