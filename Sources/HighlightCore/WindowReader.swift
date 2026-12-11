import AppKit
import ApplicationServices

/// Reads a window's separate pieces of text, keeping hold of the element behind each
/// so a range inside it can later be turned into rectangles on screen.
public struct WindowReading {
    public var snapshot: WindowSnapshot
    public var elements: [AXUIElement]
    public var window: AXUIElement
    /// The window's frame in accessibility coordinates (origin at the top-left of the main display).
    public var frame: CGRect
    public var processID: pid_t
    /// The window server's number for this window, used to stack an overlay directly above it.
    public var windowID: CGWindowID = 0
    /// True when this is the focused window of the app in front.
    public var isFocused = false
}

// The Accessibility API has no public way to say which window-server window an element is.
// This call is the long-standing way window managers get it.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ identifier: UnsafeMutablePointer<CGWindowID>) -> AXError

public enum WindowReader {
    /// How to find an app's text fragments.
    struct Recipe {
        /// `nil` means the general rule: every run of text in the window's content.
        var role: String?
        var identifier: String?
        /// An element whose text names the conversation or document, used in place of the window title.
        var titleIdentifier: String?
    }

    static let recipes: [String: Recipe] = {
        var recipes: [String: Recipe] = [
            MessagesAdapter.bundleID: Recipe(role: "AXTextArea", identifier: "CKBalloonTextView", titleIdentifier: "ConversationNameText")
        ]
        for terminal in TerminalAdapter.bundleIDs { recipes[terminal] = Recipe(role: "AXTextArea", identifier: nil, titleIdentifier: nil) }
        return recipes
    }()

    static let general = Recipe(role: nil, identifier: nil, titleIdentifier: nil)

    static func recipe(for bundleID: String) -> Recipe { recipes[bundleID] ?? general }

    /// Any app but this one can be read; what comes back depends on what the app exposes.
    public static func canRead(bundleID: String) -> Bool {
        bundleID != Bundle.main.bundleIdentifier && !bundleID.isEmpty
    }

    /// Apps read with the general rule, as runs of text.
    public static func readsAsRuns(bundleID: String) -> Bool { recipes[bundleID] == nil }

    private static let preparedLock = NSLock()
    nonisolated(unsafe) private static var prepared = Set<pid_t>()

    /// Chromium and Electron apps build their accessibility tree only when asked. Asking is
    /// harmless for apps that do not understand the request.
    static func prepare(_ app: NSRunningApplication, _ appElement: AXUIElement) {
        preparedLock.lock()
        let first = prepared.insert(app.processIdentifier).inserted
        preparedLock.unlock()
        guard first, app.bundleIdentifier?.hasPrefix("com.apple.") != true else { return }
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// Several attributes of one element in a single round trip to the app.
    static func attributes(_ element: AXUIElement, _ names: [String]) -> [AnyObject?] {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
            let list = values as? [AnyObject], list.count == names.count
        else { return Array(repeating: nil, count: names.count) }
        return list.map { value in
            // A missing attribute comes back as an error value, not as nil.
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { return nil }
            return value is NSNull ? nil : value
        }
    }

    /// Roles whose contents are lists and chrome, not the document: message lists, sidebars, menus.
    /// Inside a web page these same roles are page content, so they are only skipped outside one.
    static let skippedOutsideWebContent: Set<String> = ["AXTable", "AXOutline", "AXMenuBar", "AXToolbar", "AXTabGroup", "AXBrowser"]

    static func isReadableRun(role: String?, text: String?) -> Bool {
        guard let role, ["AXStaticText", "AXTextArea", "AXTextField"].contains(role), let text else { return false }
        return text.contains { !$0.isWhitespace }
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let value = ScreenCapture.attribute(element, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(value as! AXValue, .cgRect, &rect) ? rect : nil
    }

    /// Reads the app's focused window.
    public static func read(app: NSRunningApplication) -> WindowReading? {
        guard let bundleID = app.bundleIdentifier, canRead(bundleID: bundleID) else { return nil }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.5)
        prepare(app, appElement)
        guard let window = ScreenCapture.element(appElement, kAXFocusedWindowAttribute as String) else { return nil }
        return read(app: app, window: window)
    }

    public struct Scan {
        public var readings: [WindowReading] = []
        /// On-screen windows that could not be read this time. Not the same as "nothing there".
        public var unread: [CGWindowID] = []
        /// Terminal windows skipped because an agent in them is working: their text is moving.
        public var busy: [CGWindowID] = []
    }

    public static func windowID(of window: AXUIElement) -> CGWindowID {
        var identifier: CGWindowID = 0
        _ = _AXUIElementGetWindow(window, &identifier)
        return identifier
    }

    /// Reads every window of the app that is on screen now (not minimised, not on another Space).
    /// Windows are filtered before their text is read, so off-screen ones cost nothing.
    /// `wanted`, given a window's title and document, says whether its text is worth reading at all.
    public static func readAll(
        app: NSRunningApplication, onScreen: Set<CGWindowID>? = nil, skipBusy: Bool = false,
        wanted: ((String, String?) -> Bool)? = nil, windowDevices: ((String, String) -> Set<String>?)? = nil
    ) -> Scan {
        guard let bundleID = app.bundleIdentifier, canRead(bundleID: bundleID) else { return Scan() }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.5)
        prepare(app, appElement)
        let focused = ScreenCapture.element(appElement, kAXFocusedWindowAttribute as String)
        let visible = onScreen ?? Set(windowsOnScreen())
        var scan = Scan()
        for window in (ScreenCapture.attribute(appElement, kAXWindowsAttribute as String) as? [AXUIElement]) ?? [] {
            let identifier = windowID(of: window)
            guard identifier != 0, visible.contains(identifier) else { continue }
            // Reading a terminal whose agent is working is wasted: its highlights are stepped aside
            // until the text is still. The title alone says so, at the cost of one attribute.
            let title = ScreenCapture.string(window, kAXTitleAttribute as String) ?? ""
            if skipBusy, TerminalAdapter.bundleIDs.contains(bundleID), TerminalAdapter.showsAgentWork(title) {
                scan.busy.append(identifier)
                continue
            }
            // A window no saved highlight could be in is passed over without reading its text.
            if let wanted, !wanted(title, ScreenCapture.string(window, kAXDocumentAttribute as String)) { continue }
            guard var reading = read(app: app, window: window, windowDevices: windowDevices) else {
                scan.unread.append(identifier)
                continue
            }
            reading.isFocused = app.isActive && focused.map { CFEqual($0, window) } == true
            scan.readings.append(reading)
        }
        return scan
    }

    /// The window number of the front app's focused window. One quick call, for restacking.
    public static func focusedWindowID() -> CGWindowID? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.15)
        guard let window = ScreenCapture.element(appElement, kAXFocusedWindowAttribute as String) else { return nil }
        let identifier = windowID(of: window)
        return identifier == 0 ? nil : identifier
    }

    /// Window numbers of everything on screen, frontmost first.
    public static func windowsOnScreen() -> [CGWindowID] {
        windowOwnersOnScreen().map(\.window)
    }

    /// Every on-screen window with the process that owns it and where it is (top-left origin,
    /// the same space as accessibility frames), frontmost first.
    public static func windowOwnersOnScreen() -> [(window: CGWindowID, owner: pid_t, bounds: CGRect, layer: Int)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let window = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { return nil }
            let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .null
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            return (window, (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0, bounds, layer)
        }
    }

    static func read(
        app: NSRunningApplication, window: AXUIElement, windowDevices: ((String, String) -> Set<String>?)? = nil
    ) -> WindowReading? {
        _ = ScreenCapture.shortTimeouts
        guard let bundleID = app.bundleIdentifier, canRead(bundleID: bundleID), let windowFrame = frame(window) else { return nil }
        let recipe = recipe(for: bundleID)
        var elements: [AXUIElement] = []
        var texts: [String] = []
        var title = ScreenCapture.string(window, kAXTitleAttribute as String) ?? ""
        var webURL: String?
        var visited = 0
        let started = Date()
        let names = [
            kAXRoleAttribute as String, kAXValueAttribute as String, kAXChildrenAttribute as String, kAXIdentifierAttribute as String,
            kAXURLAttribute as String,
        ]
        // A budget, so an enormous window costs a bounded amount and is simply read in part.
        let limit = recipe.role == nil ? 3500 : 4000
        func walk(_ element: AXUIElement, _ depth: Int, inWebContent: Bool) {
            if depth > 60 || visited > limit || Date().timeIntervalSince(started) > 0.45 { return }
            visited += 1
            let values = attributes(element, names)
            let role = values[0] as? String
            let identifier = values[3] as? String
            var inWeb = inWebContent
            if role == "AXWebArea" {
                inWeb = true
                if webURL == nil, let url = (values[4] as? URL)?.absoluteString ?? values[4] as? String, url.hasPrefix("http") { webURL = url }
            }
            if let wanted = recipe.titleIdentifier, identifier == wanted {
                for name in [kAXValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute] {
                    if let text = ScreenCapture.string(element, name as String), !text.isEmpty {
                        title = text
                        break
                    }
                }
            }
            if let wantedRole = recipe.role {
                if role == wantedRole, recipe.identifier == nil || identifier == recipe.identifier,
                    let text = values[1] as? String, !text.isEmpty
                {
                    elements.append(element)
                    texts.append(text)
                    return
                }
            } else {
                if !inWeb, let role, skippedOutsideWebContent.contains(role) { return }
                if let text = values[1] as? String, isReadableRun(role: role, text: text) {
                    elements.append(element)
                    texts.append(text)
                    return
                }
            }
            for child in (values[2] as? [AXUIElement]) ?? [] { walk(child, depth + 1, inWebContent: inWeb) }
        }
        walk(window, 0, inWebContent: false)
        var snapshot = WindowSnapshot(
            appBundleID: bundleID, title: title,
            documentURL: ScreenCapture.string(window, kAXDocumentAttribute as String), fragments: texts)
        snapshot.webURL = webURL ?? snapshot.documentURL.flatMap { $0.hasPrefix("http") ? $0 : nil }
        let windowID = windowID(of: window)
        snapshot.windowID = windowID == 0 ? nil : windowID
        // A terminal window's device, from its size: what ties a window to the session running in it
        // when its title does not say.
        // When windows of the same size leave it open, the app's own list of its window's ttys decides.
        if TerminalAdapter.bundleIDs.contains(bundleID), elements.count == 1, let area = frame(elements[0]) {
            let device = { (within: Set<String>?) in
                TerminalGrid.device(
                    lines: texts[0].components(separatedBy: "\n").count, frame: area, scale: PaintComputer.scale(at: area),
                    padding: PaintComputer.padding(for: bundleID, ghosttyPadding: PaintComputer.terminalPadding),
                    among: TerminalGrid.allOpenRecently(), within: within)
            }
            snapshot.terminalDevice = device(nil) ?? windowDevices?(bundleID, title).flatMap(device)
        }
        return WindowReading(
            snapshot: snapshot, elements: elements, window: window, frame: windowFrame, processID: app.processIdentifier,
            windowID: windowID)
    }

    static func wordRows(range: TextSpan, text: NSString, bounds: (Int, Int) -> CGRect?) -> [CGRect] {
        guard range.start >= 0, range.end > range.start, range.end <= text.length,
            range.end - range.start <= 1200
        else { return [] }
        var rows: [CGRect] = []
        var position = range.start
        var words = 0
        let space = CharacterSet.whitespacesAndNewlines
        let newlines = CharacterSet.newlines
        while position < range.end {
            // Skip blanks, then take one word.
            var crossedHardBreak = false
            while position < range.end, let scalar = Unicode.Scalar(text.character(at: position)), space.contains(scalar) {
                if newlines.contains(scalar) { crossedHardBreak = true }
                position += 1
            }
            var end = position
            while end < range.end, Unicode.Scalar(text.character(at: end)).map(space.contains) != true { end += 1 }
            guard position < range.end else { break }
            words += 1
            guard words <= 200 else { return [] }
            guard let word = bounds(position, end - position), usable(word) else { return [] }
            let firstLength = min(end - position, text.rangeOfComposedCharacterSequence(at: position).length)
            let first = firstLength == end - position ? word : bounds(position, firstLength)
            guard let first, usable(first), word.height <= first.height * 1.5,
                firstLength == end - position || word != first
            else { return [] }
            if let last = rows.last, abs(last.midY - word.midY) < max(last.height, word.height) * 0.5 {
                if crossedHardBreak { return [] }
                rows[rows.count - 1] = last.union(word)
            } else {
                rows.append(word)
            }
            position = end
        }
        return rows
    }

    static func usable(_ rect: CGRect) -> Bool {
        rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
            && rect.width.isFinite && rect.height.isFinite
            && rect.width > 0 && rect.height > 0
    }

    static func hasInteriorLineBreak(_ text: NSString, from: Int, to: Int) -> Bool {
        guard to > from else { return false }
        var contentEnd = to
        while contentEnd > from,
            Unicode.Scalar(text.character(at: contentEnd - 1)).map(CharacterSet.newlines.contains) == true
        {
            contentEnd -= 1
        }
        guard contentEnd > from else { return false }
        return text.rangeOfCharacter(
            from: .newlines, options: [], range: NSRange(location: from, length: contentEnd - from)
        ).location != NSNotFound
    }

    /// Nil means the whole range could not be placed, including when it exceeds the line budget.
    static func lineRectangles(
        for range: TextSpan, text: NSString? = nil, lineRange: (Int) -> NSRange?, bounds: (Int, Int) -> CGRect?
    ) -> [CGRect]? {
        guard range.start >= 0, range.end > range.start, text.map({ range.end <= $0.length }) ?? true else { return nil }
        var rects: [CGRect] = []
        var position = range.start
        var count = 0
        while position < range.end, count < 200 {
            count += 1
            guard let line = lineRange(position), line.location >= 0, line.location <= position,
                NSMaxRange(line) > position
            else { return nil }
            let end = min(range.end, NSMaxRange(line))
            if let text, hasInteriorLineBreak(text, from: position, to: end) { return nil }
            guard let rect = bounds(position, end - position), usable(rect) else { return nil }
            let firstLength = text.map { min(end - position, $0.rangeOfComposedCharacterSequence(at: position).length) } ?? 1
            let first = end - position == firstLength ? rect : bounds(position, firstLength)
            guard let first, usable(first), rect.height <= first.height * 1.5,
                end - position == firstLength || rect != first
            else { return nil }
            rects.append(rect)
            position = end
        }
        return position == range.end ? rects : nil
    }

    static func singleLineRectangle(
        for range: TextSpan, text: NSString? = nil, bounds: (Int, Int) -> CGRect?
    ) -> CGRect? {
        guard range.start >= 0, range.end > range.start,
            text.map({ range.end <= $0.length }) ?? true
        else { return nil }
        if let text, hasInteriorLineBreak(text, from: range.start, to: range.end) { return nil }
        guard let whole = bounds(range.start, range.end - range.start), usable(whole) else { return nil }
        let firstLength = text.map { min(range.end - range.start, $0.rangeOfComposedCharacterSequence(at: range.start).length) } ?? 1
        let first = firstLength == range.end - range.start ? whole : bounds(range.start, firstLength)
        guard let first, usable(first), whole.height <= first.height * 1.5,
            firstLength == range.end - range.start || whole != first
        else { return nil }
        return whole
    }

    /// Where a text range inside one element sits on screen, one rectangle per visual line,
    /// clipped to whatever the element's containers leave visible. Empty when the app cannot say.
    public static func rectangles(for range: TextSpan, in element: AXUIElement, text: String? = nil) -> [CGRect] {
        func bounds(_ location: Int, _ length: Int) -> CGRect? {
            var cfRange = CFRange(location: location, length: length)
            guard let parameter = AXValueCreate(.cfRange, &cfRange) else { return nil }
            var value: AnyObject?
            guard AXUIElementCopyParameterizedAttributeValue(element, "AXBoundsForRange" as CFString, parameter, &value) == .success,
                let value, CFGetTypeID(value) == AXValueGetTypeID()
            else { return nil }
            var rect = CGRect.zero
            guard AXValueGetValue(value as! AXValue, .cgRect, &rect), usable(rect) else { return nil }
            return rect
        }
        func lineRange(containing index: Int) -> NSRange? {
            var line: AnyObject?
            guard AXUIElementCopyParameterizedAttributeValue(element, "AXLineForIndex" as CFString, index as CFNumber, &line) == .success,
                let lineNumber = line as? NSNumber
            else { return nil }
            var value: AnyObject?
            guard AXUIElementCopyParameterizedAttributeValue(element, "AXRangeForLine" as CFString, lineNumber, &value) == .success,
                let value, CFGetTypeID(value) == AXValueGetTypeID()
            else { return nil }
            var cfRange = CFRange()
            guard AXValueGetValue(value as! AXValue, .cfRange, &cfRange), cfRange.length > 0 else { return nil }
            return NSRange(location: cfRange.location, length: cfRange.length)
        }

        // A range over several lines gets one rectangle per line, not one box around them all.
        var rects = lineRectangles(for: range, text: text.map { $0 as NSString }, lineRange: lineRange(containing:), bounds: bounds) ?? []
        if rects.isEmpty {
            // Without per-line answers only a range that sits on one line can be drawn honestly.
            // Anything else is left unpainted this time and tried again, not boxed approximately.
            rects = []
            if let whole = singleLineRectangle(for: range, text: text.map { $0 as NSString }, bounds: bounds) {
                rects = [whole]
            } else if let text {
                // No line lookup, and the range wraps: ask where each word is and join the words
                // that share a row. Slower, so it is only for apps that offer nothing better.
                rects = wordRows(range: range, text: text as NSString, bounds: bounds)
            }
        }

        // Anything scrolled under a toolbar or out of its container must not be painted.
        var clip = CGRect.infinite
        for ancestor in ScreenCapture.lineage(element, limit: 25).dropFirst() {
            if let ancestorFrame = frame(ancestor), ancestorFrame.width > 0, ancestorFrame.height > 0 {
                clip = clip.intersection(ancestorFrame)
            }
        }
        return rects.map { $0.intersection(clip) }.filter { !$0.isNull && $0.width > 1 && $0.height > 1 }
    }
}
