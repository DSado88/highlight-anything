import AppKit
import ApplicationServices

/// Reads the current selection and its surroundings from the frontmost app.
public enum ScreenCapture {
    public enum Failure: Error, CustomStringConvertible {
        case needsAccessibilityPermission
        case noFrontmostApp
        case nothingSelected(app: String)

        public var description: String {
            switch self {
            case .needsAccessibilityPermission:
                return "Accessibility permission is needed to read selected text."
            case .noFrontmostApp: return "No app is in front."
            case .nothingSelected(let app): return "No text is selected in \(app)."
            }
        }
    }

    /// Applies a short reply timeout to every accessibility request this process makes. Timeouts set
    /// on an app's element do not carry over to elements obtained from it, which otherwise wait the
    /// system default of six seconds each when an app has frozen.
    public static let shortTimeouts: Void = {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
    }()

    public static func hasPermission(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    static func string(_ element: AXUIElement, _ name: String) -> String? {
        if let text = attribute(element, name) as? String { return text }
        if let url = attribute(element, name) as? URL { return url.absoluteString }
        return nil
    }

    static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// The element and its ancestors, nearest first.
    static func lineage(_ start: AXUIElement, limit: Int = 12) -> [AXUIElement] {
        var chain = [start]
        while chain.count < limit, let parent = element(chain[chain.count - 1], kAXParentAttribute as String) {
            chain.append(parent)
        }
        return chain
    }

    public static func capture(contextLength: Int = Tuning.savedContext, allowCopyFallback: Bool = true) throws -> CaptureContext {
        guard let app = NSWorkspace.shared.frontmostApplication else { throw Failure.noFrontmostApp }
        return try capture(app: app, contextLength: contextLength, allowCopyFallback: allowCopyFallback)
    }

    public static func capture(
        app: NSRunningApplication, contextLength: Int = Tuning.savedContext, allowCopyFallback: Bool = true
    ) throws -> CaptureContext {
        guard hasPermission() else { throw Failure.needsAccessibilityPermission }
        _ = shortTimeouts
        let name = app.localizedName ?? "the app"
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 1.0)
        var context = CaptureContext(
            quote: "", appBundleID: app.bundleIdentifier ?? "", appName: name)

        let window = element(appElement, kAXFocusedWindowAttribute as String)
        if let window {
            context.windowTitle = string(window, kAXTitleAttribute as String) ?? ""
            context.documentURL = string(window, kAXDocumentAttribute as String)
        }

        var focused = element(appElement, kAXFocusedUIElementAttribute as String)
        if focused == nil, app.bundleIdentifier?.hasPrefix("com.apple.") != true {
            // Chromium-based apps only build their accessibility tree once asked to. Only the
            // Chromium-specific switch is used: the general "assistive app" one stays on for good and
            // is known to break window animations and resizing.
            AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            usleep(150_000)
            focused = element(appElement, kAXFocusedUIElementAttribute as String)
        }

        var route = "none"
        var nearbyTexts: [String] = []
        // What the focused text says about its selection, when it says anything: a length of zero
        // means nothing is selected.
        var reportedSelectionLength: Int?
        if let focused {
            let chain = lineage(focused)
            nearbyTexts = chain.prefix(3).compactMap { string($0, kAXValueAttribute as String) }
            if let rangeValue = attribute(focused, kAXSelectedTextRangeAttribute as String), CFGetTypeID(rangeValue) == AXValueGetTypeID() {
                var range = CFRange()
                if AXValueGetValue(rangeValue as! AXValue, .cfRange, &range) { reportedSelectionLength = range.length }
            }
            for candidate in chain {
                guard let selected = string(candidate, kAXSelectedTextAttribute as String) ?? markedSelection(candidate),
                    !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { continue }
                context.quote = selected
                route = "selection"
                if let value = string(candidate, kAXValueAttribute as String) {
                    var reported: NSRange?
                    if let rangeValue = attribute(candidate, kAXSelectedTextRangeAttribute as String),
                        CFGetTypeID(rangeValue) == AXValueGetTypeID()
                    {
                        var range = CFRange()
                        AXValueGetValue(rangeValue as! AXValue, .cfRange, &range)
                        reported = NSRange(location: range.location, length: range.length)
                    }
                    if let found = Surroundings.find(
                        quote: selected, in: value, reportedRange: reported, contextLength: contextLength)
                    {
                        context.prefix = found.prefix
                        context.suffix = found.suffix
                    }
                }
                break
            }
            for candidate in chain where string(candidate, kAXRoleAttribute as String) == "AXWebArea" {
                if let url = string(candidate, kAXURLAttribute as String) {
                    context.webURL = url
                    break
                }
            }
        }

        if context.webURL == nil, let url = context.documentURL, url.hasPrefix("http") {
            context.webURL = url
        }
        if context.webURL == nil, BrowserAdapter.bundleIDs.contains(context.appBundleID) {
            context.webURL = browserURLByScript(bundleID: context.appBundleID)
        }
        if context.quote.isEmpty, allowCopyFallback,
            shouldCopy(
                bundleID: context.appBundleID, reportedSelectionLength: reportedSelectionLength,
                focusedHasText: !(focused.flatMap { string($0, kAXValueAttribute as String) } ?? "").isEmpty),
            let copied = selectionByCopying(app: app)
        {
            context.quote = copied
            route = "copy"
        }
        // Record the window's pieces of text: for chat bubbles, which one holds the selection;
        // for everything else, the runs around the selection, which are what identify the place.
        if !context.quote.isEmpty, WindowReader.canRead(bundleID: context.appBundleID),
            !TerminalAdapter.bundleIDs.contains(context.appBundleID), let reading = WindowReader.read(app: app)
        {
            context.fragments = reading.snapshot.fragments
            if context.webURL == nil { context.webURL = reading.snapshot.webURL }
            if WindowReader.readsAsRuns(bundleID: context.appBundleID) {
                let joined = reading.snapshot.joined().text
                if let found = Surroundings.find(quote: context.quote, in: joined, reportedRange: nil, contextLength: contextLength) {
                    context.prefix = found.prefix
                    context.suffix = found.suffix
                }
            } else {
                context.windowTitle = reading.snapshot.title
                if let focused {
                    let chain = lineage(focused, limit: 4)
                    context.fragmentIndex = reading.elements.firstIndex(where: { element in chain.contains(where: { CFEqual($0, element) }) })
                }
            }
        }
        if !context.quote.isEmpty, context.prefix.isEmpty, context.suffix.isEmpty {
            // However the quote was obtained, the window's own text can still say what surrounds it.
            if let window { nearbyTexts += textAreaValues(under: window) }
            fillContext(&context, from: nearbyTexts, contextLength: contextLength)
        }
        log(
            "capture app=\(context.appBundleID) route=\(route) quote=\((context.quote as NSString).length) "
                + "nearbyTexts=\(nearbyTexts.map { ($0 as NSString).length }) "
                + "context=\((context.prefix as NSString).length)+\((context.suffix as NSString).length)")
        guard !context.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.nothingSelected(app: name)
        }
        return context
    }

    /// Fills in the surrounding text from the candidate with the most context around one quote.
    static func fillContext(_ context: inout CaptureContext, from texts: [String], contextLength: Int = Tuning.savedContext) {
        guard context.prefix.isEmpty, context.suffix.isEmpty else { return }
        var best: (prefix: String, suffix: String)?
        var bestScore = -1
        var bestLength = -1
        for text in texts where !text.isEmpty {
            // Texts come nearest first. If a nearer one holds the quote more than once, the
            // selection is one of those, and a farther pane's single copy says nothing about which.
            if UTF16Search.occurrences(of: context.quote as NSString, in: text as NSString).count > 1 { break }
            if let found = Surroundings.find(
                quote: context.quote, in: text, reportedRange: nil, contextLength: contextLength)
            {
                guard !found.prefix.isEmpty || !found.suffix.isEmpty else { continue }
                let score =
                    min(RenderedTextLocator.contextUnits, Skeleton(found.prefix).units.count)
                    + min(RenderedTextLocator.contextUnits, Skeleton(found.suffix).units.count)
                let size = found.prefix.utf16.count + found.suffix.utf16.count
                if score > bestScore || score == bestScore && size > bestLength {
                    best = (found.prefix, found.suffix)
                    bestScore = score
                    bestLength = size
                }
            }
        }
        if let best {
            context.prefix = best.prefix
            context.suffix = best.suffix
        }
    }

    static func textAreaValues(under root: AXUIElement) -> [String] {
        var values: [String] = []
        var visited = 0
        func walk(_ element: AXUIElement, _ depth: Int) {
            // A budget on elements visited, not only on text areas found: a large window with no
            // text areas would otherwise be walked in full during a capture.
            visited += 1
            if depth > 12 || values.count >= 60 || visited > 1500 { return }
            if string(element, kAXRoleAttribute as String) == "AXTextArea",
                let value = string(element, kAXValueAttribute as String)
            {
                values.append(value)
            }
            for child in (attribute(element, kAXChildrenAttribute as String) as? [AXUIElement]) ?? [] {
                walk(child, depth + 1)
            }
        }
        walk(root, 0)
        return values
    }

    /// Records how each capture was made (sizes only, never the text) for troubleshooting.
    public static func log(_ line: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/HighlightAnything.log")
        let entry = Data("\(ISO8601DateFormatter().string(from: Date())) \(line)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: entry)
        } else {
            try? entry.write(to: url)
        }
    }

    /// Safari and other WebKit views report the selection as a pair of opaque text
    /// markers instead of as text; this asks the page to turn that pair into a string.
    static func markedSelection(_ element: AXUIElement) -> String? {
        guard let range = attribute(element, "AXSelectedTextMarkerRange") else { return nil }
        var text: AnyObject?
        let result = AXUIElementCopyParameterizedAttributeValue(
            element, "AXStringForTextMarkerRange" as CFString, range, &text)
        return result == .success ? text as? String : nil
    }

    /// For browsers that expose no page address through accessibility.
    static func browserURLByScript(bundleID: String) -> String? {
        let source: String
        if bundleID.hasPrefix("com.apple.Safari") {
            source = "tell application id \"\(bundleID)\" to get URL of current tab of front window"
        } else if bundleID == "org.mozilla.firefox" {
            return nil
        } else {
            source = "tell application id \"\(bundleID)\" to get URL of active tab of front window"
        }
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        return result?.stringValue
    }

    /// Whether pressing Copy can find a selection. Not when the app says nothing is selected: some
    /// editors then copy the whole line. Terminals always report an empty selection, so they are exempt.
    public static func shouldCopy(bundleID: String, reportedSelectionLength: Int?, focusedHasText: Bool) -> Bool {
        // An empty field (a chat's compose box) saying "nothing selected" says nothing about a
        // selection elsewhere in the window, so only a field with text in it is believed.
        TerminalAdapter.bundleIDs.contains(bundleID) || reportedSelectionLength != 0 || !focusedHasText
    }

    /// Last resort for apps that expose no selection: press Copy, read it, put the clipboard back.
    static func selectionByCopying(app: NSRunningApplication) -> String? {
        let pasteboard = NSPasteboard.general
        let saved: [[NSPasteboard.PasteboardType: Data]] = (pasteboard.pasteboardItems ?? []).map { item in
            var contents: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types { contents[type] = item.data(forType: type) }
            return contents
        }
        // Copy pressed while the hotkey's ⌃⇧ are still down is read as ⌃⇧⌘C by some apps.
        _ = ModifierRelease.wait()
        let before = pasteboard.changeCount
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyC: CGKeyCode = 8
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyC, keyDown: down)
            event?.flags = .maskCommand
            event?.postToPid(app.processIdentifier)
        }
        var copied: String?
        // A busy app can take well over half a second to copy. Wait up to 1.5 s.
        for _ in 0..<75 {
            usleep(20_000)
            if pasteboard.changeCount != before {
                copied = pasteboard.string(forType: .string)
                break
            }
        }
        func restore() {
            pasteboard.clearContents()
            let items = saved.map { contents -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in contents { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { pasteboard.writeObjects(items) }
        }
        // Only a copy seen to land is undone. A copy that lands after giving up cannot be told apart
        // from one made by the user or the next capture, so it is left alone.
        if pasteboard.changeCount != before { restore() }
        return copied
    }
}

extension ScreenCapture {
    public struct TerminalScreen: Sendable {
        public var appBundleID: String
        public var appName: String
        public var title: String
        public var documentURL: String?
        public var text: String
        /// Where the terminal's text area is on screen, in accessibility coordinates.
        public var frame: CGRect? = nil
        /// The window server's number for the terminal window.
        public var windowID: UInt32? = nil

        /// The capture a terminal diagnostic would make for a passage on this screen.
        public func captureContext(for quote: String) -> CaptureContext? {
            let screen = text as NSString
            let found = screen.range(of: quote)
            guard !quote.isEmpty, found.location != NSNotFound,
                screen.range(of: quote, options: .backwards).location == found.location
            else { return nil }
            return CaptureContext.selecting(
                TextSpan(found.location, NSMaxRange(found)), in: text, appBundleID: appBundleID, appName: appName,
                windowTitle: title, documentURL: documentURL)
        }

        public static func captureContext(
            in screens: [TerminalScreen], titleContaining title: String, quote: String
        ) -> CaptureContext? {
            // An empty title means any window: Foundation's contains("") is false, not true.
            let matches = screens.lazy.filter { (title.isEmpty || $0.title.contains(title)) && $0.text.contains(quote) }.prefix(2)
            guard matches.count == 1, let screen = matches.first else { return nil }
            return screen.captureContext(for: quote)
        }
    }

    /// The visible text of every open terminal window, for diagnostics.
    public static func terminalScreens() -> [TerminalScreen] {
        func textAreas(_ element: AXUIElement, depth: Int, into found: inout [AXUIElement]) {
            if depth > 8 { return }
            if string(element, kAXRoleAttribute as String) == "AXTextArea" { found.append(element) }
            for child in (attribute(element, kAXChildrenAttribute as String) as? [AXUIElement]) ?? [] {
                textAreas(child, depth: depth + 1, into: &found)
            }
        }
        var screens: [TerminalScreen] = []
        for bundleID in TerminalAdapter.bundleIDs {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
                let element = AXUIElementCreateApplication(app.processIdentifier)
                for window in (attribute(element, kAXWindowsAttribute as String) as? [AXUIElement]) ?? [] {
                    var areas: [AXUIElement] = []
                    textAreas(window, depth: 0, into: &areas)
                    for area in areas {
                        var screen = TerminalScreen(
                            appBundleID: app.bundleIdentifier ?? bundleID,
                            appName: app.localizedName ?? bundleID,
                            title: string(window, kAXTitleAttribute as String) ?? "",
                            documentURL: string(window, kAXDocumentAttribute as String),
                            text: string(area, kAXValueAttribute as String) ?? "")
                        screen.frame = WindowReader.frame(area)
                        let number = WindowReader.windowID(of: window)
                        screen.windowID = number == 0 ? nil : number
                        screens.append(screen)
                    }
                }
            }
        }
        return screens
    }
}

/// Carries out an adapter's answer. Shared by the app and the command-line tool.
public enum Returner {
    @discardableResult
    public static func activate(bundleID: String) -> Bool {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return false }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return true
        }
        return app.activate()
    }

    public static func open(_ urls: [URL], bundleID: String?) {
        if let bundleID, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            urls.forEach { NSWorkspace.shared.open($0) }
        }
    }

    /// Brings forward the terminal window showing a running session, matched by its title.
    @discardableResult
    public static func raiseTerminalWindow(titled title: String, preferring preferred: String? = nil) -> Bool {
        guard !title.isEmpty else { return false }
        // The terminal the highlight came from is tried first, so a same-titled window in another
        // terminal app is not raised instead.
        let order =
            [preferred].compactMap { $0 }.filter(TerminalAdapter.bundleIDs.contains)
            + TerminalAdapter.bundleIDs.sorted().filter { $0 != preferred }
        for bundleID in order {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
                let element = AXUIElementCreateApplication(app.processIdentifier)
                let windows = (ScreenCapture.attribute(element, kAXWindowsAttribute as String) as? [AXUIElement]) ?? []
                for window in windows {
                    guard let windowTitle = ScreenCapture.string(window, kAXTitleAttribute as String),
                        windowTitle.contains(title)
                    else { continue }
                    AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                    AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
                    app.activate()
                    return true
                }
            }
        }
        return false
    }
}
