import AppKit
import Foundation
import HighlightCore

// Command-line front end to the same core the menu-bar app uses.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func option(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

/// A running app by bundle identifier or by name, ignoring case.
func runningApp(_ nameOrBundle: String) -> NSRunningApplication? {
    if let byBundle = NSRunningApplication.runningApplications(withBundleIdentifier: nameOrBundle).first { return byBundle }
    let wanted = nameOrBundle.lowercased()
    let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
    return apps.first { $0.localizedName?.lowercased() == wanted } ?? apps.first { $0.localizedName?.lowercased().contains(wanted) == true }
}

/// Brings an app forward with the window whose title contains `titled` on top.
func raise(app: NSRunningApplication, titled: String) {
    let element = AXUIElementCreateApplication(app.processIdentifier)
    var value: AnyObject?
    if AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success, let windows = value as? [AXUIElement] {
        for window in windows {
            var title: AnyObject?
            AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
            guard let text = title as? String, !titled.isEmpty, text.contains(titled) || titled.contains(text) else { continue }
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            break
        }
    }
    app.activate()
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
}

func describe(_ highlight: Highlight) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    let quote = highlight.quote.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let short = quote.count > 90 ? String(quote.prefix(90)) + "…" : quote
    let pointer =
        highlight.author == .agent
        ? "  {\(highlight.color.rawValue)\(highlight.label.map { " #\($0)" } ?? "")\(highlight.note.map { ": \($0)" } ?? "")}" : ""
    return
        "\(highlight.id.prefix(8))  \(formatter.string(from: highlight.createdAt))  \(highlight.appName) [\(highlight.adapterID), \(highlight.precision.rawValue)]  \(short)\(pointer)"
}

func describe(_ action: ResolveAction) -> String {
    switch action {
    case .openURL(let url, let bundleID): return "open-url \(url.absoluteString) in \(bundleID ?? "default browser")"
    case .openFile(let url, let bundleID): return "open-file \(url.path) in \(bundleID ?? "default app")"
    case .activate(let bundleID): return "activate \(bundleID)"
    case .unavailable(let reason): return "unavailable: \(reason)"
    case .transcript(let view):
        var lines = ["transcript \"\(view.title)\" session \(view.sessionID) \(view.livePID.map { "running as pid \($0)" } ?? "not running")"]
        for message in view.messages {
            guard let span = message.highlight else { continue }
            let marked = (message.text as NSString).substring(with: NSRange(location: span.start, length: span.end - span.start))
            lines.append("message from \(message.role) at \(message.timestamp ?? "?")")
            lines.append("marked: \(marked)")
        }
        lines.append("resume: \(view.resumeCommand)")
        return lines.joined(separator: "\n")
    }
}

func perform(_ action: ResolveAction) {
    switch action {
    case .openURL(let url, let bundleID): Returner.open([url], bundleID: bundleID)
    case .openFile(let url, let bundleID): Returner.open([url], bundleID: bundleID)
    case .activate(let bundleID): Returner.activate(bundleID: bundleID)
    case .transcript(let view):
        if view.livePID != nil { Returner.raiseTerminalWindow(titled: view.title) }
    case .unavailable: break
    }
    // Give the launch request time to leave this short-lived process.
    RunLoop.current.run(until: Date().addingTimeInterval(0.6))
}

var arguments = Array(CommandLine.arguments.dropFirst())
let storePath = option("--db", in: arguments).map { URL(fileURLWithPath: $0) } ?? HighlightStore.defaultURL
// Take --db out so the words after a command are only its own.
if let index = arguments.firstIndex(of: "--db") {
    arguments.removeSubrange(index...min(index + 1, arguments.count - 1))
}
// One-shot: it asks tmux at once rather than learning in the background between reads.
let registry = AdapterRegistry.standard(discoversInBackground: false)

// Chrome starts a native messaging host with the extension's origin as its argument.
if let origin = arguments.first, origin.hasPrefix("chrome-extension://") {
    let environment = ProcessInfo.processInfo.environment
    let browser =
        environment["HL_BROWSER"]
        ?? NSRunningApplication(processIdentifier: getppid())?.bundleIdentifier ?? "com.google.Chrome"
    let store = try HighlightStore(path: environment["HL_DB"].map { URL(fileURLWithPath: $0) } ?? storePath)
    let report = environment["HL_EXTENSION_REPORT"].map { URL(fileURLWithPath: $0) } ?? ExtensionPaint.defaultURL
    BrowserHost(bridge: BrowserBridge(store: store, browserBundleID: browser, reportURL: report)).run()
    exit(0)
}

do {
    switch arguments.first {
    case "mcp":
        // An MCP server on stdin and stdout, for agents to read the library. Runs until stdin closes.
        let server = LibraryServer(store: try HighlightStore(path: storePath))
        setvbuf(stdout, nil, _IOLBF, 0)
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if let reply = server.respond(to: line) { print(reply) }
        }
    case "capture":
        // Captures whatever is selected in the frontmost app (or --app <bundle id>).
        if let delay = option("--delay", in: arguments).flatMap(Double.init) { Thread.sleep(forTimeInterval: delay) }
        let context: CaptureContext
        if let bundleID = option("--app", in: arguments) {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
                fail("\(bundleID) is not running.")
            }
            context = try ScreenCapture.capture(app: app, allowCopyFallback: false)
        } else {
            context = try ScreenCapture.capture()
        }
        guard let highlight = registry.capture(context) else { fail("Nothing to save.") }
        if arguments.contains("--dry-run") {
            print(describe(highlight))
        } else {
            switch try HighlightStore(path: storePath).record(highlight, using: registry) {
            case .added(let saved): print(describe(saved))
            case .extended(let saved, _): print("extended  " + describe(saved))
            case .removed(let saved): print("removed   " + describe(saved))
            }
        }
        if arguments.contains("--verbose") { print(highlight.locator) }
    case "screens":
        // Lists open terminal windows, or prints the visible text of the one whose title matches.
        let wanted = option("--title", in: arguments)
        for screen in ScreenCapture.terminalScreens() {
            if let wanted {
                if screen.title.contains(wanted) { print(screen.text) }
            } else {
                print("\(screen.text.count) characters  \(screen.title)")
            }
        }
    case "runs":
        // Diagnostic: the text an app's front window exposes, as the general reader sees it.
        guard let bundleID = option("--app", in: arguments),
            let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        else { fail("usage: hl runs --app BUNDLE_ID [--text | --json]") }
        let started = Date()
        guard let reading = WindowReader.read(app: app) else { fail("That app's front window could not be read.") }
        let seconds = Date().timeIntervalSince(started)
        if arguments.contains("--json") {
            // Each run exactly as read, so positions inside runs can be checked by a script.
            let data = try JSONSerialization.data(withJSONObject: ["windowID": Int(reading.windowID), "fragments": reading.snapshot.fragments])
            print(String(decoding: data, as: UTF8.self))
        } else if arguments.contains("--text") {
            print(reading.snapshot.joined().text)
        } else {
            let lengths = reading.snapshot.fragments.map { $0.utf16.count }
            print(
                "\(lengths.count) runs, \(lengths.reduce(0, +)) characters, read in \(String(format: "%.2f", seconds))s, web address \(reading.snapshot.webURL == nil ? "no" : "yes")"
            )
        }
    case "show":
        // Puts a coloured pointer on text that is on screen, to show the user something.
        // --pending sets it up before the text exists: it is painted once the words appear.
        // --text-b64 passes the words encoded, so a command line shown on screen cannot match them.
        let encoded = option("--text-b64", in: arguments).flatMap { Data(base64Encoded: $0) }.map { String(decoding: $0, as: UTF8.self) }
        guard let text = encoded ?? option("--text", in: arguments), !text.isEmpty else {
            fail(
                """
                usage: hl show --text TEXT [--app NAME_OR_BUNDLE_ID] [--title WINDOW_TITLE_PART]
                               [--color yellow|blue|green|orange|red|purple] [--note NOTE] [--label L]
                               [--minutes N | --keep] [--raise] [--pending] [--text-b64 BASE64]
                """)
        }
        let colorName = option("--color", in: arguments) ?? "blue"
        guard let color = MarkColor(name: colorName) else {
            fail("Unknown colour \(colorName). Use one of: \(MarkColor.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        let title = option("--title", in: arguments)
        let appArgument = option("--app", in: arguments) ?? "Ghostty"
        guard let app = runningApp(appArgument) else { fail("No running app is called \(appArgument).") }
        let bundleID = app.bundleIdentifier ?? ""
        let pending = arguments.contains("--pending")
        var context: CaptureContext?
        var shownIn: UInt32?
        if pending {
            guard let title, !title.isEmpty else { fail("--pending needs --title, naming the window the text will appear in.") }
            guard ScreenTextAdapter.isDistinctive(text) else {
                fail(
                    "Pointing at text before it exists needs at least \(ScreenTextAdapter.minimumLength) letters and digits, so it cannot match by chance."
                )
            }
            context = CaptureContext(quote: text, appBundleID: bundleID, appName: app.localizedName ?? bundleID, windowTitle: title)
        } else if TerminalAdapter.bundleIDs.contains(bundleID) {
            let screens = ScreenCapture.terminalScreens().filter { $0.appBundleID == bundleID }
            context = ScreenCapture.TerminalScreen.captureContext(in: screens, titleContaining: title ?? "", quote: text)
            shownIn = screens.first { $0.title == context?.windowTitle && $0.text.contains(text) }?.windowID
        } else {
            // Every on-screen window of the app; the text must be in exactly one of them, once.
            var found: [CaptureContext] = []
            for reading in WindowReader.readAll(app: app).readings where title.map({ $0.isEmpty || reading.snapshot.title.contains($0) }) ?? true {
                let joined = reading.snapshot.joined().text
                guard let around = Surroundings.find(quote: text, in: joined, reportedRange: nil) else { continue }
                var candidate = CaptureContext(
                    quote: text, prefix: around.prefix, suffix: around.suffix, appBundleID: bundleID,
                    appName: app.localizedName ?? bundleID, windowTitle: reading.snapshot.title,
                    documentURL: reading.snapshot.documentURL, webURL: reading.snapshot.webURL)
                candidate.fragments = reading.snapshot.fragments
                found.append(candidate)
            }
            context = found.count == 1 ? found[0] : nil
        }
        guard let context else {
            fail("That text is not on screen exactly once in \(app.localizedName ?? appArgument)\(title.map { " (window titled \"\($0)\")" } ?? "").")
        }
        let made: Highlight?
        if pending {
            let terminal = TerminalAdapter.bundleIDs.contains(bundleID) ? TerminalGrid.terminalAncestor(of: getpid()) : nil
            made = ScreenTextAdapter.pointer(
                quote: text, bundleID: bundleID, appName: context.appName, windowTitle: context.windowTitle, processID: terminal)
        } else {
            made = registry.capture(context)
        }
        // In a terminal, text that is not a chat message (command output, a plain shell) has no
        // message to anchor to, so it is pointed at by its words in that window instead.
        var chosen = made
        let anchored =
            made.map { $0.precision == .message || ($0.precision == .document && !["claude-code", "codex"].contains($0.adapterID)) } ?? false
        if !pending, !anchored, TerminalAdapter.bundleIDs.contains(bundleID) {
            guard ScreenTextAdapter.isDistinctive(text) else {
                fail(
                    "That terminal text is not part of a chat message, so it is pointed at by its words, which needs at least \(ScreenTextAdapter.minimumLength) letters and digits."
                )
            }
            chosen = ScreenTextAdapter.pointer(
                quote: text, bundleID: bundleID, appName: context.appName,
                windowTitle: TerminalAdapter.cleanTitle(context.windowTitle), processID: nil, windowID: shownIn)
        }
        guard var pointer = chosen, pointer.precision != .app else {
            fail("The text was found, but this app gives nothing to find it by again, so it cannot be painted.")
        }
        let store = try HighlightStore(path: storePath)
        try store.purgeExpired()
        let mine = try store.recent(limit: 5000, author: .agent)
        // Showing the same passage again replaces the earlier pointer, once the new one is known to
        // work: removing the old one first would lose it if the new one cannot be drawn.
        let replaced = mine.filter { $0.appBundleID == pointer.appBundleID && $0.quote == pointer.quote }
        pointer.author = .agent
        pointer.color = color
        pointer.note = option("--note", in: arguments)
        pointer.label = option("--label", in: arguments)
        if !arguments.contains("--keep") {
            let minutes = option("--minutes", in: arguments).flatMap(Double.init) ?? 30
            pointer.expiresAt = Date().addingTimeInterval(minutes * 60)
        }
        try store.insert(pointer)
        if arguments.contains("--raise") { raise(app: app, titled: context.windowTitle) }
        print(describe(pointer))
        // Report whether it can actually be drawn right now, so a pointer is never silently invisible.
        let pass = PaintComputer.compute(app: app, highlights: [pointer], registry: registry, sessions: ClaudeSessionIndex())
        let drawn = pass.paintings.flatMap(\.marks).filter { $0.highlightID == pointer.id }
        if !drawn.isEmpty || pending {
            for old in replaced { try store.delete(old.id) }
        }
        if drawn.isEmpty, pending {
            print("waiting: it will be painted once those words are on screen in that window")
        } else if drawn.isEmpty {
            // A pointer is for showing something now. Text the app holds but does not show
            // (cut off, scrolled away, behind a collapsed panel) is not pointed at, and no mark
            // is left behind to pop up later.
            try store.delete(pointer.id)
            let reasons = pass.paintings.flatMap(\.notes).filter { $0.hasPrefix(String(pointer.id.prefix(8))) }
            fail("Found, but not visible on screen, so nothing was marked\(reasons.isEmpty ? "." : ": " + reasons.joined(separator: "; "))")
        } else {
            print("on screen: \(drawn.flatMap(\.rects).count) rectangle(s)")
        }
    case "marks":
        // The pointers an agent has put up, newest first.
        let store = try HighlightStore(path: storePath)
        try store.purgeExpired()
        for mark in try store.recent(limit: 5000, author: .agent) { print(describe(mark)) }
    case "clear":
        // Removes the agent's pointers: all of them, or the one with a given label.
        let store = try HighlightStore(path: storePath)
        if let label = option("--label", in: arguments) {
            let gone = try store.recent(limit: 5000, author: .agent).filter { $0.label == label }
            for mark in gone { try store.delete(mark.id) }
            print("removed \(gone.count)")
        } else {
            print("removed \(try store.deleteAll(by: .agent))")
        }
    case "capture-shown":
        // Captures a passage shown in an app's front window, as if it had been selected there.
        guard let bundleID = option("--app", in: arguments), let text = option("--text", in: arguments),
            let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        else { fail("usage: hl capture-shown --app BUNDLE_ID --text SHOWN_TEXT") }
        guard let reading = WindowReader.read(app: app) else { fail("That app's front window could not be read.") }
        let joined = reading.snapshot.joined().text
        guard let found = Surroundings.find(quote: text, in: joined, reportedRange: nil) else {
            fail("That text is not shown exactly once in the window.")
        }
        var context = CaptureContext(
            quote: text, prefix: found.prefix, suffix: found.suffix, appBundleID: bundleID, appName: app.localizedName ?? bundleID,
            windowTitle: reading.snapshot.title, documentURL: reading.snapshot.documentURL, webURL: reading.snapshot.webURL)
        context.fragments = reading.snapshot.fragments
        guard let highlight = registry.capture(context) else { fail("Nothing to save.") }
        switch try HighlightStore(path: storePath).record(highlight, using: registry) {
        case .added(let saved): print(describe(saved))
        case .extended(let saved, _): print("extended  " + describe(saved))
        case .removed(let saved): print("removed   " + describe(saved))
        }
    case "capture-visible":
        // Captures a passage that is visible in a terminal window, as if it had been selected
        // there. Terminals do not let other programs set the selection, so scripted checks
        // use this; everything after reading the selection is the same code path.
        guard let title = option("--title", in: arguments), let text = option("--text", in: arguments) else {
            fail("usage: hl capture-visible --title WINDOW_TITLE_PART --text VISIBLE_TEXT")
        }
        let screens = ScreenCapture.terminalScreens()
        guard screens.contains(where: { $0.title.contains(title) }) else {
            fail("No terminal window has a title containing \"\(title)\".")
        }
        guard let context = ScreenCapture.TerminalScreen.captureContext(in: screens, titleContaining: title, quote: text) else {
            fail("That text is not visible exactly once in a matching window.")
        }
        guard let highlight = registry.capture(context) else { fail("Nothing to save.") }
        if arguments.contains("--dry-run") {
            print(describe(highlight))
        } else {
            switch try HighlightStore(path: storePath).record(highlight, using: registry) {
            case .added(let saved): print(describe(saved))
            case .extended(let saved, _): print("extended  " + describe(saved))
            case .removed(let saved): print("removed   " + describe(saved))
            }
        }
    case "add":
        // Saves a highlight from values given on the command line, for scripted tests.
        guard let quote = option("--quote", in: arguments), let bundleID = option("--app", in: arguments) else {
            fail("usage: hl add --quote TEXT --app BUNDLE_ID [--title T] [--doc URL] [--url URL] [--prefix P] [--suffix S]")
        }
        let context = CaptureContext(
            quote: quote, prefix: option("--prefix", in: arguments) ?? "", suffix: option("--suffix", in: arguments) ?? "",
            appBundleID: bundleID, appName: option("--name", in: arguments) ?? bundleID,
            windowTitle: option("--title", in: arguments) ?? "", documentURL: option("--doc", in: arguments),
            webURL: option("--url", in: arguments))
        guard let highlight = registry.capture(context) else { fail("Nothing to save.") }
        if arguments.contains("--dry-run") {
            print(describe(highlight))
        } else {
            switch try HighlightStore(path: storePath).record(highlight, using: registry) {
            case .added(let saved): print(describe(saved))
            case .extended(let saved, _): print("extended  " + describe(saved))
            case .removed(let saved): print("removed   " + describe(saved))
            }
        }
    case "list":
        try HighlightStore(path: storePath).recent().forEach { print(describe($0)) }
    case "search":
        try HighlightStore(path: storePath).search(arguments.dropFirst().filter { !$0.hasPrefix("--") }.joined(separator: " "))
            .forEach { print(describe($0)) }
    case "inspect", "open":
        guard arguments.count > 1, let highlight = try HighlightStore(path: storePath).get(arguments[1]) else {
            fail("No highlight with that ID.")
        }
        let action = registry.resolve(highlight)
        print(describe(highlight))
        print(describe(action))
        if arguments[0] == "open" {
            perform(action)
            if case .openURL(_, let bundleID?) = action, PassageReveal.applies(to: highlight) {
                print(Returner.reveal(highlight, bundleID: bundleID))
            }
        }
    case "delete":
        guard arguments.count > 1, let highlight = try HighlightStore(path: storePath).get(arguments[1]) else {
            fail("No highlight with that ID.")
        }
        try HighlightStore(path: storePath).delete(highlight.id)
    case "paint-check":
        // Diagnostic: where the saved highlights would be painted in each of an app's windows. Draws nothing.
        guard let bundleID = option("--app", in: arguments),
            let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        else { fail("usage: hl paint-check --app BUNDLE_ID (the app must be running)") }
        let saved = try HighlightStore(path: storePath).recent(limit: 5000).filter { $0.appBundleID == bundleID }
        let pass = PaintComputer.compute(app: app, highlights: saved, registry: registry, sessions: ClaudeSessionIndex())
        let paintings = pass.paintings
        print("\(saved.count) saved highlights for this app, \(paintings.count) windows read, \(pass.unread.count) unreadable")
        for painting in paintings {
            print(
                "window \(painting.windowID)\(painting.isFocused ? " (focused)" : "") \"\(painting.windowTitle)\" \(Int(painting.frame.width))x\(Int(painting.frame.height)) at \(Int(painting.frame.minX)),\(Int(painting.frame.minY)), text pieces \(painting.fragmentLengths)"
            )
            for match in painting.matches {
                print("  match \(match.highlightID.prefix(8)) fragment \(match.fragmentIndex) range \(match.range.start)..<\(match.range.end)")
            }
            for note in painting.notes { print("  not drawn: \(note)") }
            if arguments.contains("--follow"), PaintComputer.followedCount(windowID: painting.windowID) > 0 {
                // Times the quick position lookup used while a window scrolls.
                let began = Date()
                var last: PaintComputer.Painting?
                for _ in 0..<20 { last = PaintComputer.follow(windowID: painting.windowID, highlights: saved, registry: registry) }
                let each = Date().timeIntervalSince(began) / 20
                print(
                    "  follow: \(String(format: "%.1f", each * 1000)) ms each, \(last?.rects.count ?? 0) rectangles, same as full read: \(last?.rects == painting.rects)"
                )
            }
            for rect in painting.rects { print("  rect x \(rect.minX) y \(rect.minY) w \(rect.width) h \(rect.height)") }
        }
    case "track":
        // Diagnostic: follows five bands of an app's front window through its live pixels and
        // counts what the tracker would have done. Counts only, no content.
        guard let bundleID = option("--app", in: arguments),
            let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        else { fail("usage: hl track --app BUNDLE_ID [--seconds N]") }
        guard WindowStream.permitted else { fail("Screen Recording is not allowed for this process.") }
        let seconds = Double(option("--seconds", in: arguments) ?? "") ?? 10
        guard let owned = WindowReader.windowOwnersOnScreen().first(where: { $0.owner == app.processIdentifier }) else {
            fail("That app has no window on screen.")
        }
        final class Tally: @unchecked Sendable {
            let lock = NSLock()
            var tracker = MarkTracker()
            var placed = false
            var frames = 0, moved = 0, lost = 0, fast = 0, maxShift = 0, latency: [Double] = [], work: [Double] = []
        }
        let tally = Tally()
        let bounds = owned.bounds
        let stream = WindowStream(windowID: owned.window) { frame in
            let began = ProcessInfo.processInfo.systemUptime
            tally.lock.lock()
            defer { tally.lock.unlock() }
            if !tally.placed {
                tally.placed = true
                let columns = (frame.width / 5)..<(frame.width * 4 / 5)
                tally.tracker.place(
                    [0.2, 0.35, 0.5, 0.65, 0.8].enumerated().map { index, at in
                        let top = Int(Double(frame.height) * at)
                        return MarkTracker.Mark(id: "band\(index)", rows: top..<(top + Int(17 * frame.scale)), columns: columns)
                    })
            }
            let before = tally.tracker.marks
            let update = tally.tracker.frame(now: frame.time, height: frame.height) { frame.rows(columns: $0, rows: $1) }
            tally.frames += 1
            for (old, new) in zip(before, tally.tracker.marks) where old.rows != new.rows {
                tally.moved += 1
                tally.maxShift = max(tally.maxShift, abs(new.rows.lowerBound - old.rows.lowerBound))
            }
            tally.lost += update.hidden.values.filter { $0 == .lost }.count
            tally.fast += update.hidden.values.filter { $0 == .fast }.count
            tally.latency.append(began - frame.time)
            tally.work.append(ProcessInfo.processInfo.systemUptime - began)
        }
        let started = DispatchSemaphore(value: 0)
        Task {
            do { try await stream.start() } catch { print("stream failed: \(error.localizedDescription)") }
            started.signal()
        }
        started.wait()
        print("window \(owned.window) \(Int(bounds.width))x\(Int(bounds.height)) pt; watching \(Int(seconds))s")
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        stream.stop()
        tally.lock.lock()
        func median(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.sorted()[values.count / 2] * 1000 }
        func p95(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.sorted()[min(values.count - 1, values.count * 95 / 100)] * 1000 }
        print(
            String(
                format: "frames %d (%.1f/s); band moves %d (largest %d px); lost band-frames %d; fast band-frames %d",
                tally.frames, Double(tally.frames) / seconds, tally.moved, tally.maxShift, tally.lost, tally.fast))
        print(
            String(
                format: "capture-to-us median %.1f ms p95 %.1f ms; tracking work median %.2f ms p95 %.2f ms",
                median(tally.latency), p95(tally.latency), median(tally.work), p95(tally.work)))
        tally.lock.unlock()
    case "check-grids":
        // Diagnostic: for terminal windows whose session process is known, compares the real grid
        // with one worked out from the window's size and another terminal's cell size.
        let sessions = ClaudeSessionIndex().liveSessions()
        let known = sessions.compactMap { session -> (ClaudeSessionCandidate, TerminalGrid)? in
            session.livePID.flatMap(TerminalGrid.read).map { (session, $0) }
        }
        guard !known.isEmpty else { fail("No running session with a terminal grid.") }
        var agree = 0, differ = 0, refused = 0
        for screen in ScreenCapture.terminalScreens() {
            guard let (_, real) = known.first(where: { pair in pair.0.title.map { $0.count > 3 && screen.title.contains($0) } ?? false }),
                let frame = screen.frame
            else { continue }
            let lines = screen.text.components(separatedBy: "\n").count
            let mainHeight = NSScreen.screens.first?.frame.height ?? 0
            let centre = NSPoint(x: frame.midX, y: mainHeight - frame.midY)
            let scale = NSScreen.screens.first(where: { $0.frame.contains(centre) })?.backingScaleFactor ?? 2
            let derived = TerminalGrid.fitting(lines: lines, frame: frame, scale: scale, padding: CGPoint(x: 2, y: 2), among: TerminalGrid.allOpen())
            let same = derived.map { $0.columns == real.columns && $0.rows == real.rows } ?? false
            if derived == nil { refused += 1 } else if same { agree += 1 } else { differ += 1 }
            print(
                "\(screen.title.prefix(30)): real \(real.columns)x\(real.rows), derived \(derived.map { "\($0.columns)x\($0.rows)" } ?? "refused"), lines \(lines), frame \(Int(frame.width))x\(Int(frame.height))"
            )
        }
        print("agree \(agree), differ \(differ), refused \(refused)")
    case "check-sessions":
        // Diagnostic with known answers: renders random passages from this Mac's real session
        // files the way a terminal would, then checks each maps back to the message it came from.
        let samples = option("--samples", in: arguments).flatMap(Int.init) ?? 50
        // --codex checks Codex's session files instead of Claude Code's.
        let codex = arguments.contains("--codex")
        let codexIndex = CodexSessionIndex()
        let projects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(codex ? ".codex/sessions" : ".claude/projects")
        var files: [(URL, Date)] = []
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        if let walker = FileManager.default.enumerator(at: projects, includingPropertiesForKeys: keys) {
            for case let file as URL in walker where file.pathExtension == "jsonl" {
                let values = try? file.resourceValues(forKeys: Set(keys))
                if let date = values?.contentModificationDate, (values?.fileSize ?? 0) < 40_000_000 { files.append((file, date)) }
            }
        }
        let recent = files.sorted { $0.1 > $1.1 }.prefix(40).map(\.0)
        var generator = SystemRandomNumberGenerator()
        var loaded: [URL: (ClaudeTranscript, RenderedTextLocator)] = [:]
        var right = 0, wrong = 0, refused = 0, tried = 0, draws = 0
        // Every draw counts toward a limit, so session files with nothing usable cannot loop forever.
        while tried < samples, !recent.isEmpty, draws < samples * 50 {
            draws += 1
            let file = recent.randomElement(using: &generator)!
            if loaded[file] == nil, let transcript = try? (codex ? codexIndex.read(file) : ClaudeTranscript.read(file)) {
                loaded[file] = (transcript, RenderedTextLocator(sections: transcript.textSections))
            }
            guard let (transcript, locator) = loaded[file] else { continue }
            let long = transcript.sections.filter { $0.text.count >= 200 }
            guard let section = long.randomElement(using: &generator) else { continue }
            let screen = Array(
                TerminalApproximation.render(
                    section.text, width: Int.random(in: 70...160, using: &generator), marker: section.role == "user" ? "❯" : "⏺"))
            let length = min(screen.count - 2, Int.random(in: 30...160, using: &generator))
            let start = Int.random(in: 2...(screen.count - length), using: &generator)
            let quote = String(screen[start..<start + length])
            guard quote.filter({ $0.isLetter || $0.isNumber }).count >= 12 else { continue }
            tried += 1
            let result = locator.locate(
                quote: quote, prefix: String(screen[max(0, start - Tuning.savedContext)..<start]),
                suffix: String(screen[(start + length)..<min(screen.count, start + length + Tuning.savedContext)]))
            guard case .found(let span, _) = result,
                let anchor = Anchors.anchorFromOffsets(transcript.textSections, start: span.start, end: span.end, id: "check")
            else {
                refused += 1
                if arguments.contains("--verbose") {
                    print("refused (\(result)): \(quote.split(whereSeparator: \.isWhitespace).joined(separator: " "))")
                }
                continue
            }
            if anchor.sectionID == section.id {
                right += 1
            } else {
                wrong += 1
                print("WRONG: \(quote.split(whereSeparator: \.isWhitespace).joined(separator: " "))")
            }
        }
        print("\(tried) selections from \(loaded.count) session files: \(right) right, \(wrong) wrong, \(refused) refused")
    case "check-terminals":
        // Diagnostic: samples text from every open terminal and reports how it maps to sessions.
        let perWindow = option("--samples", in: arguments).flatMap(Int.init) ?? 10
        let adapter = ClaudeCodeAdapter()
        var generator = SystemRandomNumberGenerator()
        var totals: [String: Int] = [:]
        for screen in ScreenCapture.terminalScreens() {
            let characters = Array(screen.text)
            guard characters.count > 400 else { continue }
            print("WINDOW \(screen.title)")
            for _ in 0..<perWindow {
                let length = Int.random(in: 40...150, using: &generator)
                let start = Int.random(in: 0..<(characters.count - length), using: &generator)
                let quote = String(characters[start..<start + length])
                guard quote.contains(where: \.isLetter) else { continue }
                let context = CaptureContext(
                    quote: quote, prefix: String(characters[max(0, start - Tuning.savedContext)..<start]),
                    suffix: String(characters[(start + length)..<min(characters.count, start + length + Tuning.savedContext)]),
                    appBundleID: screen.appBundleID, appName: screen.appName, windowTitle: screen.title,
                    documentURL: screen.documentURL)
                let flat = quote.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                guard let claim = adapter.claim(context),
                    let locator = try? JSONDecoder().decode(ClaudeLocator.self, from: Data(claim.locator.utf8))
                else {
                    totals["none", default: 0] += 1
                    print("  none     | \(flat)")
                    continue
                }
                totals[claim.precision.rawValue, default: 0] += 1
                let titleAgrees = locator.title.map { screen.title.contains($0) } ?? false
                if claim.precision == .message, !titleAgrees {
                    totals["message in a session the title does not name", default: 0] += 1
                    if arguments.contains("--why") {
                        print(
                            "  title check: window \"\(screen.title.prefix(40))\" vs session \"\((locator.title ?? "none").prefix(40))\" (\(claim.locator.contains("\"anchor\"") ? "anchored" : "no anchor"))"
                        )
                    }
                }
                print("  \(claim.precision.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0)) | \(flat)")
                if let exact = locator.anchor?.exact {
                    print("        raw | \(exact.split(whereSeparator: \.isWhitespace).joined(separator: " "))")
                }
            }
        }
        print("TOTALS \(totals.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
    default:
        print(
            """
            hl capture [--delay SECONDS] [--app BUNDLE_ID] [--dry-run] [--verbose]
            hl add --quote TEXT --app BUNDLE_ID [--title T] [--doc URL] [--url URL]
            hl list | search WORDS | inspect ID | open ID | delete ID
            hl show --text TEXT | --text-b64 B64 [--app APP] [--title PART] [--color C] [--note N] [--label L]
                    [--minutes N | --keep] [--raise] [--pending]
            hl marks | clear [--label L]
            hl screens [--title PART] | capture-visible --title PART --text TEXT
            hl runs --app BUNDLE_ID [--text | --json] | capture-shown --app BUNDLE_ID --text TEXT
            hl check-terminals | check-sessions [--samples N] [--verbose] [--codex] | check-grids | paint-check --app BUNDLE_ID
            All commands accept --db PATH.
            """)
    }
} catch {
    fail("\(error)")
}
