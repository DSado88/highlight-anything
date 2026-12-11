import Foundation

/// Hands a terminal window off to whatever is running inside it.
public struct TerminalAdapter: HighlightAdapter {
    public let id = "terminal"
    public let version = 1
    public let children: [any HighlightAdapter]

    public static let bundleIDs: Set<String> = [
        "com.mitchellh.ghostty", "com.apple.Terminal", "com.googlecode.iterm2",
        "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm",
    ]

    public init(children: [any HighlightAdapter]) {
        self.children = children
    }

    public func windowDevices(bundleID: String, title: String) -> Set<String>? {
        bundleID == "com.mitchellh.ghostty" ? GhosttyTerminals.devices(inWindowsTitled: title) : nil
    }

    /// Whether a terminal's title says an agent in it is working. Agents put a glyph at the start
    /// of the title: Claude Code a half-filled circle while working and ✳ when idle, Codex a
    /// braille spinner while working and nothing when idle.
    public static func showsAgentWork(_ title: String) -> Bool {
        guard let first = title.unicodeScalars.first else { return false }
        switch first.value {
        case 0x2800...0x28FF: return true  // braille spinner
        case 0x25D0...0x25D3: return true  // ◐ ◑ ◒ ◓
        case 0x2722, 0x2736, 0x273B, 0x273D: return true  // ✢ ✶ ✻ ✽
        default: return false  // includes ✳, the idle mark
        }
    }

    /// A terminal title without the agent's status glyph in front: that glyph says what the agent
    /// was doing at that moment, not what the window is.
    public static func cleanTitle(_ title: String) -> String {
        guard let first = title.unicodeScalars.first,
            showsAgentWork(title) || first.value == 0x2733  // ✳, the idle mark
        else { return title }
        return String(title.unicodeScalars.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    // The terminal itself has nothing durable to point at; scrollback is temporary.
    public func claim(_ context: CaptureContext) -> Claim? { nil }

    public func resolve(_ highlight: Highlight) -> ResolveAction {
        .activate(bundleID: highlight.appBundleID)
    }
}

public struct ClaudeLocator: Codable, Equatable, Sendable {
    public var sessionID: String
    public var sessionPath: String
    public var workingDirectory: String?
    public var title: String?
    public var messageUUID: String?
    public var role: String?
    public var timestamp: String?
    public var anchor: TextAnchor?
}

/// Where a coding agent keeps its conversations, and how to tell which are running.
/// Claude Code and Codex differ only in this; everything else about them is shared.
public protocol AgentSessionSource: Sendable {
    /// Sessions a terminal window showing `workingDirectory` could be displaying.
    func candidates(workingDirectory: String?) -> [ClaudeSessionCandidate]
    func read(_ path: URL) throws -> ClaudeTranscript
    func find(sessionID: String, workingDirectory: String?) -> URL?
    /// The process running a session in a terminal right now, if any.
    func livePID(sessionID: String) -> Int32?
    func resumeCommand(sessionID: String) -> String
    /// True when the terminal's window title names the session, so the title alone can identify it.
    var titleIdentifiesWindow: Bool { get }
    /// The session's title as it is now.
    func currentTitle(sessionPath: String) -> String?
    /// The terminal device the session is running on, if it is running.
    func terminalDevice(sessionID: String) -> String?
}

extension AgentSessionSource {
    public func currentTitle(sessionPath: String) -> String? { nil }
    public func terminalDevice(sessionID: String) -> String? {
        livePID(sessionID: sessionID).flatMap(TerminalGrid.read)?.device
    }
}

/// Session titles, re-read only when their file has changed: painting asks often.
enum SessionTitles {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: (modified: Date, size: Int, title: String?)] = [:]
    nonisolated(unsafe) private static var checked: [String: Date] = [:]

    static func title(of path: String, now: Date = Date()) -> String? {
        // A title is checked against its file at most once a second: painting asks many times a second.
        lock.lock()
        if let at = checked[path], now.timeIntervalSince(at) < 1, let cached = cache[path] {
            lock.unlock()
            return cached.title
        }
        checked[path] = now
        if checked.count > 256 { checked = checked.filter { $0.key == path } }
        lock.unlock()
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        guard let modified = attributes?[.modificationDate] as? Date, let size = (attributes?[.size] as? NSNumber)?.intValue else { return nil }
        lock.lock()
        if let cached = cache[path], cached.modified == modified, cached.size == size {
            lock.unlock()
            return cached.title
        }
        lock.unlock()
        let title = ClaudeTranscript.title(of: URL(fileURLWithPath: path))
        lock.lock()
        cache[path] = (modified, size, title)
        if cache.count > 256 { cache = cache.filter { $0.key == path } }
        lock.unlock()
        return title
    }
}

extension ClaudeSessionIndex: AgentSessionSource {
    public func candidates(workingDirectory: String?) -> [ClaudeSessionCandidate] {
        candidates(workingDirectory: workingDirectory, recentDays: 14, recentLimit: 8)
    }
    public func read(_ path: URL) throws -> ClaudeTranscript { try ClaudeTranscript.read(path) }
    public func resumeCommand(sessionID: String) -> String { "claude --resume \(sessionID)" }
    public var titleIdentifiesWindow: Bool { true }
    public func currentTitle(sessionPath: String) -> String? { SessionTitles.title(of: sessionPath) }
}

public typealias ClaudeCodeAdapter = AgentSessionAdapter

/// Maps text selected in a terminal to the message of the agent conversation it came from.
public struct AgentSessionAdapter: HighlightAdapter {
    public let id: String
    public let version = 1
    public var source: any AgentSessionSource
    private var index: any AgentSessionSource { source }
    /// Which terminal each running session is on, kept for two seconds.
    private let devices = Expiring<String, String?>(lifetime: 2)
    /// The tmux client ttys whose whole window shows the pane on a tty. Asked fresh for every decision:
    /// a client switched to another session keeps its tty.
    let tmuxClients: @Sendable (String) -> [String]
    /// Names this adapter's answers within a read, so another adapter's lookup is never taken for its own.
    private let lookupName = UUID().uuidString

    /// Which tmux clients show each session's pane, for choosing which windows to read only: learned in
    /// the background so a paint pass never waits on it, and never taken as proof for painting.
    private let discovery = BackgroundAnswers(lifetime: 1)
    /// True in the app: discovery answers from what was last learned. False in tests: asked at once.
    let discoversInBackground: Bool

    /// Claude Code, reading `~/.claude`.
    public init(
        index: ClaudeSessionIndex = ClaudeSessionIndex(),
        tmuxClients: @escaping @Sendable (String) -> [String] = { Tmux.clientDevices(showingPaneOn: $0) },
        discoversInBackground: Bool = true
    ) {
        self.id = "claude-code"
        self.source = index
        self.tmuxClients = tmuxClients
        self.discoversInBackground = discoversInBackground
    }

    public init(
        id: String, source: any AgentSessionSource, tmuxClients: @escaping @Sendable (String) -> [String] = { _ in [] },
        discoversInBackground: Bool = false
    ) {
        self.id = id
        self.source = source
        self.tmuxClients = tmuxClients
        self.discoversInBackground = discoversInBackground
    }

    /// Codex, reading `~/.codex`.
    public static func codex(
        home: URL? = nil, tmuxClients: @escaping @Sendable (String) -> [String] = { Tmux.clientDevices(showingPaneOn: $0) },
        discoversInBackground: Bool = true
    ) -> AgentSessionAdapter {
        AgentSessionAdapter(
            id: "codex", source: CodexSessionIndex(home: home), tmuxClients: tmuxClients, discoversInBackground: discoversInBackground)
    }

    public func terminalProcess(for highlight: Highlight) -> Int32? {
        guard let locator = try? JSONDecoder().decode(ClaudeLocator.self, from: Data(highlight.locator.utf8)) else { return nil }
        return source.livePID(sessionID: locator.sessionID)
    }

    /// The same window rules as `locate`, without the text.
    public func couldAppear(_ highlight: Highlight, inWindowTitled title: String, documentURL: String?) -> Bool {
        guard let locator = try? JSONDecoder().decode(ClaudeLocator.self, from: Data(highlight.locator.utf8)) else { return true }
        guard locator.anchor != nil else { return false }  // a session-level highlight is never painted
        if source.titleIdentifiesWindow {
            let titles = [source.currentTitle(sessionPath: locator.sessionPath), locator.title].compactMap { $0 }
            // The session's own folder lets a hand-titled window through, to be matched by device.
            // A window that reports no folder cannot be ruled out either: its device may still match.
            // A tmux client showing the session's pane full-window keeps the title and folder of the shell
            // that attached it, so it too is let through, to be matched by its device in `locate`.
            return titles.contains { $0.count >= 4 && title.contains($0) } || documentURL == nil
                || ClaudeSessionIndex.samePath(locator.workingDirectory, documentURL) || !discovered(locator).isEmpty
        }
        return ClaudeSessionIndex.samePath(locator.workingDirectory, documentURL)
    }

    /// Higher means more likely to be the session this window is showing.
    func rank(_ candidate: ClaudeSessionCandidate, _ context: CaptureContext) -> Int {
        var rank = 0
        if source.titleIdentifiesWindow, let title = candidate.title, title.count >= 4, context.windowTitle.contains(title) { rank += 4 }
        if ClaudeSessionIndex.samePath(candidate.workingDirectory, context.documentURL) { rank += 2 }
        if candidate.livePID != nil { rank += 1 }
        return rank
    }

    public func claim(_ context: CaptureContext) -> Claim? {
        guard TerminalAdapter.bundleIDs.contains(context.appBundleID) else { return nil }
        // A chat resumed in a second terminal is registered by both processes: one conversation, counted
        // once, by whichever registration matches this window best.
        let candidates = Dictionary(grouping: index.candidates(workingDirectory: context.documentURL), by: \.sessionID).values
            .compactMap { $0.max { rank($0, context) < rank($1, context) } }
        let groups = Dictionary(grouping: candidates) { rank($0, context) }
        for rank in groups.keys.sorted(by: >) {
            let group = groups[rank] ?? []
            // A window whose title and folder both name one session identifies that session.
            let identified = rank >= 6 && group.count == 1
            var hits: [(ClaudeSessionCandidate, ClaudeTranscript, TextSpan)] = []
            var unclear = false
            for candidate in group {
                guard let transcript = try? source.read(candidate.path) else { continue }
                let locator = RenderedTextLocator(sections: transcript.textSections)
                switch locator.locate(quote: context.quote, prefix: context.prefix, suffix: context.suffix) {
                case .found(let span, _): hits.append((candidate, transcript, span))
                case .ambiguous: unclear = true
                case .missing: break
                }
            }
            if hits.count == 1, !unclear {
                let (candidate, transcript, span) = hits[0]
                return messageClaim(candidate, transcript, span, context)
            }
            // Text that is not in a message (tool output, say), or that repeats: keep the
            // session but never guess a message, and never look in some other session.
            if identified { return sessionClaim(group[0]) }
            // The same passage in two sessions, or twice in one: never guess between them.
            if hits.count > 1 || unclear { return nil }
        }
        return nil
    }

    private func messageClaim(
        _ candidate: ClaudeSessionCandidate, _ transcript: ClaudeTranscript, _ span: TextSpan,
        _ context: CaptureContext
    ) -> Claim? {
        guard
            var anchor = Anchors.anchorFromOffsets(
                transcript.textSections, start: span.start, end: span.end, id: UUID().uuidString)
        else { return nil }
        anchor.displayText = context.quote
        let section = transcript.sections.first(where: { $0.id == anchor.sectionID })
        let locator = ClaudeLocator(
            sessionID: candidate.sessionID, sessionPath: candidate.path.path,
            workingDirectory: candidate.workingDirectory ?? transcript.workingDirectory,
            title: candidate.title ?? transcript.title, messageUUID: section?.uuid,
            role: section?.role, timestamp: section?.timestamp, anchor: anchor)
        return Claim(precision: .message, encoding: locator)
    }

    private func sessionClaim(_ candidate: ClaudeSessionCandidate) -> Claim {
        Claim(
            precision: .document,
            encoding: ClaudeLocator(
                sessionID: candidate.sessionID, sessionPath: candidate.path.path,
                workingDirectory: candidate.workingDirectory, title: candidate.title))
    }

    /// Two captures are in the same place when they sit in the same block of the same message.
    public func combine(_ new: Highlight, with saved: Highlight) -> Combination {
        let decoder = JSONDecoder()
        guard let fresh = try? decoder.decode(ClaudeLocator.self, from: Data(new.locator.utf8)),
            var kept = try? decoder.decode(ClaudeLocator.self, from: Data(saved.locator.utf8)),
            fresh.sessionID == kept.sessionID, let freshAnchor = fresh.anchor, let keptAnchor = kept.anchor,
            freshAnchor.sectionID == keptAnchor.sectionID
        else { return .unrelated }
        // A highlight across messages is never grown, but the same selection (or one inside it,
        // across the same messages) still removes it.
        if freshAnchor.endSectionID != nil || keptAnchor.endSectionID != nil {
            let inside =
                freshAnchor.endSectionID == keptAnchor.endSectionID
                && freshAnchor.start >= keptAnchor.start && freshAnchor.end <= keptAnchor.end
            return inside ? .removes : .unrelated
        }
        let relation = Combination.relate(
            saved: TextSpan(keptAnchor.start, keptAnchor.end), new: TextSpan(freshAnchor.start, freshAnchor.end))
        switch relation {
        case .apart: return .unrelated
        case .inside: return .removes
        case .union(let span):
            // Re-anchor the grown range against the message itself, so the quote and its context are exact.
            var path = URL(fileURLWithPath: kept.sessionPath)
            if !FileManager.default.fileExists(atPath: path.path),
                let moved = index.find(sessionID: kept.sessionID, workingDirectory: kept.workingDirectory)
            {
                path = moved
            }
            guard let transcript = try? source.read(path) else { return .unrelated }
            let sections = transcript.textSections
            guard let position = sections.firstIndex(where: { $0.id == keptAnchor.sectionID }) else { return .unrelated }
            let base = sections[..<position].reduce(0) { $0 + ($1.text as NSString).length }
            guard let anchor = Anchors.anchorFromOffsets(sections, start: base + span.start, end: base + span.end, id: keptAnchor.id)
            else { return .unrelated }
            kept.anchor = anchor
            var grown = saved
            // Prefer what the screen showed: the two captures joined where they overlap, with the
            // context of whichever starts first and ends last. Raw text carries markdown and link
            // targets the terminal hides.
            let savedFirst = keptAnchor.start <= freshAnchor.start
            let savedLast = keptAnchor.end >= freshAnchor.end
            let (first, second) = savedFirst ? (saved, new) : (new, saved)
            // The joined screen text must spell the same letters and digits as the raw union.
            let raw = Skeleton(Self.withoutLinkTargets(anchor.exact)).units
            if !savedFirst && !savedLast, Skeleton(new.quote).units == raw {
                grown.quote = new.quote
                grown.prefix = new.prefix
                grown.suffix = new.suffix
            } else if let overlap = BrowserAdapter.overlap(endOf: first.quote, startOf: second.quote, minimum: 1),
                Skeleton(first.quote + second.quote.dropFirst(overlap)).units == raw
            {
                grown.quote = first.quote + second.quote.dropFirst(overlap)
                grown.prefix = first.prefix
                grown.suffix = second.suffix
            } else {
                // On screen the link targets are hidden, so the quote used for matching leaves them out.
                grown.quote = Self.withoutLinkTargets(anchor.exact)
                grown.prefix = anchor.prefix
                grown.suffix = anchor.suffix
            }
            grown.locator = Claim(precision: .message, encoding: kept).locator
            return .extends(grown)
        }
    }

    /// The same message of the same session.
    public func isSamePlace(_ saved: Highlight, as new: Highlight) -> Bool {
        let decoder = JSONDecoder()
        guard let fresh = try? decoder.decode(ClaudeLocator.self, from: Data(new.locator.utf8)),
            let kept = try? decoder.decode(ClaudeLocator.self, from: Data(saved.locator.utf8)),
            fresh.sessionID == kept.sessionID, let freshAnchor = fresh.anchor, let keptAnchor = kept.anchor
        else { return false }
        return freshAnchor.sectionID == keptAnchor.sectionID && freshAnchor.endSectionID == nil && keptAnchor.endSectionID == nil
    }

    static func withoutLinkTargets(_ text: String) -> String {
        let result = NSMutableString(string: text)
        for range in Skeleton.markdownLinkTargets(in: text).reversed() { result.deleteCharacters(in: range) }
        return result as String
    }

    /// The tmux client ttys showing the session's pane full-window, asked once per read.
    private func attachedClients(_ own: String) -> [String] {
        ReadScope.memo("tmux-clients:\(lookupName):\(own)") { tmuxClients(own) }
    }

    /// For choosing windows to read only: never proof that a window shows the session.
    private func discovered(_ locator: ClaudeLocator) -> [String] {
        guard let own = devices.value(for: locator.sessionID, make: { source.terminalDevice(sessionID: locator.sessionID) }) else { return [] }
        guard discoversInBackground else { return tmuxClients(own) }
        return discovery.value(for: own) { tmuxClients(own) } ?? []
    }

    public func stillShows(_ highlight: Highlight, in window: WindowSnapshot) -> Bool {
        guard let locator = try? JSONDecoder().decode(ClaudeLocator.self, from: Data(highlight.locator.utf8)) else { return false }
        return shows(locator, in: window)
    }

    /// Whether the window shows the session: by its title, by the terminal it is on, or, for agents
    /// whose title says nothing, by its folder (the passage is then also checked with its surroundings).
    private func shows(_ locator: ClaudeLocator, in window: WindowSnapshot) -> Bool {
        if source.titleIdentifiesWindow {
            // The session's title now, which may have been renamed since, or the one from when it was
            // saved. A window whose title was set by hand is matched by the terminal device instead.
            let titles = [source.currentTitle(sessionPath: locator.sessionPath), locator.title].compactMap { $0 }
            let named = titles.contains(where: { $0.count >= 4 && window.title.contains($0) })
            // Asked only when the title did not decide it: finding a session's terminal is the
            // costliest thing painting does, so its answer is also kept for a moment.
            guard
                named
                    || window.terminalDevice.map({ device in
                        guard let own = devices.value(for: locator.sessionID, make: { source.terminalDevice(sessionID: locator.sessionID) })
                        else { return false }
                        return device == own || attachedClients(own).contains(device)
                    }) == true
            else { return false }
        } else {
            // No title to go by: the window must at least be in the session's folder, and the
            // passage must be found with its surroundings (checked below by the matcher).
            guard ClaudeSessionIndex.samePath(locator.workingDirectory, window.documentURL) else { return false }
        }
        return true
    }

    /// Finds the highlight in a terminal's visible text. The window must be showing the
    /// same session (by its title), and the passage must be found once, with its context.
    public func locate(_ highlight: Highlight, in window: WindowSnapshot) -> PaintMatch? {
        guard TerminalAdapter.bundleIDs.contains(window.appBundleID),
            let locator = try? JSONDecoder().decode(ClaudeLocator.self, from: Data(highlight.locator.utf8)),
            locator.anchor != nil
        else { return nil }
        guard shows(locator, in: window) else { return nil }
        var found: PaintMatch?
        for (index, screen) in window.fragments.enumerated() {
            let finder = RenderedTextLocator(sections: [TextSection(id: "screen", text: screen)])
            switch finder.locate(quote: highlight.quote, prefix: highlight.prefix, suffix: highlight.suffix) {
            case .found(let span, _):
                if found != nil { return nil }  // on screen in two panes: cannot tell which
                found = PaintMatch(highlightID: highlight.id, fragmentIndex: index, range: span)
            case .ambiguous: return nil
            case .missing: continue
            }
        }
        return found
    }

    public func resolve(_ highlight: Highlight) -> ResolveAction {
        guard let locator = try? JSONDecoder().decode(ClaudeLocator.self, from: Data(highlight.locator.utf8))
        else { return .unavailable("This highlight's saved location could not be read.") }
        var path = URL(fileURLWithPath: locator.sessionPath)
        if !FileManager.default.fileExists(atPath: path.path) {
            guard let moved = index.find(sessionID: locator.sessionID, workingDirectory: locator.workingDirectory)
            else { return .unavailable("The Claude Code session file no longer exists.") }
            path = moved
        }
        guard let transcript = try? source.read(path) else {
            return .unavailable("The Claude Code session file could not be read.")
        }
        var view = TranscriptView(
            title: transcript.title ?? locator.title ?? "Session",
            sessionID: locator.sessionID,
            workingDirectory: locator.workingDirectory ?? transcript.workingDirectory,
            livePID: index.livePID(sessionID: locator.sessionID), messages: [],
            resumeCommand: source.resumeCommand(sessionID: locator.sessionID))
        let sections = transcript.sections
        guard let anchor = locator.anchor else {
            view.messages = sections.suffix(6).map {
                .init(role: $0.role, timestamp: $0.timestamp, text: $0.text, highlight: nil)
            }
            return .transcript(view)
        }
        let texts = transcript.textSections
        let span = Anchors.committedRange(texts, anchor) ?? Anchors.reattachAnchor(texts, anchor)
        // Find which section the placement starts in, and the range inside it.
        var target = sections.firstIndex(where: { $0.id == anchor.sectionID })
        var local: TextSpan?
        if let span {
            var base = 0
            for (position, section) in sections.enumerated() {
                let length = (section.text as NSString).length
                if span.start < base + length {
                    target = position
                    local = TextSpan(span.start - base, min(span.end - base, length))
                    break
                }
                base += length
            }
        }
        guard let target else { return .unavailable("That message is no longer in the session file.") }
        let window = max(0, target - 2)...min(sections.count - 1, target + 2)
        view.messages = window.map { position in
            let section = sections[position]
            return .init(
                role: section.role, timestamp: section.timestamp, text: section.text,
                highlight: position == target ? local : nil)
        }
        return .transcript(view)
    }
}
