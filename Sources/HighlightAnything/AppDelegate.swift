import AppKit
import Carbon.HIToolbox
import HighlightCore
import ServiceManagement
import SwiftUI

extension Precision {
    var label: String {
        switch self {
        case .exact: return "Exact passage"
        case .message: return "Message"
        case .document: return "Document"
        case .app: return "App only"
        }
    }

    var explanation: String {
        switch self {
        case .exact: return "Reopens the page scrolled to this passage."
        case .message: return "Shows the message this came from."
        case .document: return "Reopens the document or session, but not the position inside it."
        case .app: return "Brings the app forward. The saved quote is all there is."
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var highlights: [Highlight] = []
    @Published var query = "" { didSet { reload() } }
    @Published var hasPermission = ScreenCapture.hasPermission()
    @Published var problem: String?
    @Published var hotkeyTaken = false

    let registry = AdapterRegistry.standard()
    private(set) var store: HighlightStore?
    /// Every saved highlight, whatever the search box says. The painter works from this.
    private(set) var allHighlights: [Highlight] = []
    private var allHighlightsReadAt = Date.distantPast
    /// Saved highlights for the painter, re-read every couple of seconds so that highlights
    /// added or removed outside this app (the command-line tool, say) are picked up.
    func highlightsForPainting() -> [Highlight] {
        if Date().timeIntervalSince(allHighlightsReadAt) > 2, let store {
            // Pointers the agent made remove themselves when their time is up.
            if (try? store.purgeExpired()) ?? 0 > 0 { reload() }
            if let fresh = try? Self.forPainting(store) {
                allHighlights = fresh
                allHighlightsReadAt = Date()
                agentMarkCount = fresh.filter { $0.author == .agent }.count
            }
        }
        let now = Date()
        return allHighlights.filter { $0.expiresAt.map { $0 > now } ?? true }
    }

    /// Yours and the agent's, each limited on its own, so many of one cannot crowd out the other.
    static func forPainting(_ store: HighlightStore) throws -> [Highlight] {
        try store.recent(limit: 5000, author: .you) + store.recent(limit: 1000, author: .agent)
    }

    /// How many pointers the agent has on screen or saved, for the menu's clear button.
    @Published var agentMarkCount = 0

    /// The colour new highlights get from the hotkey.
    @Published var defaultColor = MarkColor(rawValue: UserDefaults.standard.string(forKey: "defaultColor") ?? "") ?? .yellow {
        didSet { UserDefaults.standard.set(defaultColor.rawValue, forKey: "defaultColor") }
    }

    func setColor(_ color: MarkColor, of highlight: Highlight) {
        var changed = highlight
        changed.color = color
        _ = try? store?.update(changed)
        allHighlightsReadAt = .distantPast
        reload()
    }

    func clearAgentMarks() {
        _ = try? store?.deleteAll(by: .agent)
        allHighlightsReadAt = .distantPast
        reload()
    }
    /// Told after every reload, so the library shows the same highlights as everything else.
    var reloaded: (() -> Void)?
    var paintingChanged: ((Bool) -> Void)?
    var highlightsChanged: (() -> Void)?
    @Published var paintingEnabled = UserDefaults.standard.object(forKey: "paintingEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(paintingEnabled, forKey: "paintingEnabled")
            paintingChanged?(paintingEnabled)
        }
    }
    @Published var opensAtLogin = SMAppService.mainApp.status == .enabled {
        didSet {
            guard opensAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if opensAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                problem = "Could not change the open-at-login setting: \(error.localizedDescription)"
            }
        }
    }
    /// Messages highlights can only be tied to a permanent message when its database is readable.
    var canReadMessagesDatabase: Bool {
        FileManager.default.isReadableFile(atPath: MessagesDatabase.defaultURL.path)
            && (try? FileHandle(forReadingFrom: MessagesDatabase.defaultURL)) != nil
    }

    init() {
        do { store = try HighlightStore() } catch { problem = "The highlight database could not be opened: \(error)" }
        reload()
    }

    func reload() {
        guard let store else { return }
        do {
            // The list is your own highlights; the agent's pointers are shown on screen, not saved for you.
            highlights = try store.search(query, author: .you)
            let before = allHighlights
            allHighlights = try Self.forPainting(store)
            agentMarkCount = allHighlights.filter { $0.author == .agent }.count
            allHighlightsReadAt = Date()
            // Typing in the search box reloads the list but changes nothing to paint.
            if allHighlights != before { highlightsChanged?() }
            reloaded?()
        } catch { problem = "\(error)" }
    }

    func delete(_ highlight: Highlight) {
        try? store?.delete(highlight.id)
        reload()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private let toast = Toast()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var hotkey: Hotkey?
    private var transcriptWindows: [NSWindow] = []
    private var permissionTimer: Timer?
    private var painter: Painter?
    private var library: LibraryModel?
    private var libraryWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "highlighter", accessibilityDescription: "Highlight Anything")
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)

        popover.behavior = .transient
        popover.contentSize = NSSize(width: 420, height: 520)
        popover.contentViewController = NSHostingController(
            rootView: HighlightListView(
                model: model, open: { [weak self] in self?.open($0) }, openLibrary: { [weak self] in self?.showLibrary() },
                quit: { NSApp.terminate(nil) }))

        hotkey = Hotkey(keyCode: kVK_ANSI_H, modifiers: controlKey | shiftKey) { [weak self] in
            Task { @MainActor in self?.captureSelection() }
        }
        model.hotkeyTaken = hotkey == nil

        let painter = Painter(registry: model.registry, highlights: { [weak model] in model?.highlightsForPainting() ?? [] })
        painter.enabled = model.paintingEnabled
        painter.save = { [weak self] highlight in
            _ = try? self?.model.store?.update(highlight)
            self?.model.reload()
        }
        // A capture, an edit or a delete changes what should be painted: repaint at once.
        model.highlightsChanged = { [weak painter] in painter?.highlightsChanged() }
        painter.delete = { [weak self] id in
            try? self?.model.store?.delete(id)
            self?.model.reload()
            self?.toast.show(title: "Highlight removed", detail: "", symbol: "eraser", tint: .secondary)
        }
        painter.report = { [weak self] title, detail in
            self?.toast.show(title: title, detail: detail, symbol: "exclamationmark.triangle", tint: .orange)
        }
        painter.start()
        self.painter = painter
        model.paintingChanged = { [weak painter] in painter?.enabled = $0 }

        // Asks once, with the system's own prompt, then notices when the user grants it.
        if !ScreenCapture.hasPermission(prompt: true) {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
                Task { @MainActor in
                    guard ScreenCapture.hasPermission() else { return }
                    self?.model.hasPermission = true
                    timer.invalidate()
                }
            }
        }
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            model.hasPermission = ScreenCapture.hasPermission()
            model.reload()
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func captureSelection() {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let registry = model.registry
        let store = model.store
        let color = model.defaultColor
        // Reading another app's screen can block briefly, so it stays off the main thread.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome: Result<CaptureOutcome, Error> = Result {
                let context = try ScreenCapture.capture(app: app)
                guard var highlight = registry.capture(context) else {
                    throw ScreenCapture.Failure.nothingSelected(app: context.appName)
                }
                highlight.color = color
                guard let store else { return .added(highlight) }
                return try store.record(highlight, using: registry)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                switch outcome {
                case .success(let result):
                    func flat(_ highlight: Highlight) -> String {
                        highlight.quote.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    }
                    switch result {
                    case .added(let highlight):
                        self.toast.show(
                            title: "Highlighted in \(highlight.appName) · \(highlight.precision.label)", detail: flat(highlight),
                            symbol: "highlighter", tint: .yellow)
                    case .extended(let highlight, _):
                        self.toast.show(
                            title: "Highlight extended", detail: flat(highlight),
                            symbol: "arrow.left.and.right", tint: .yellow)
                    case .removed(let highlight):
                        self.toast.show(
                            title: "Highlight removed", detail: flat(highlight), symbol: "eraser", tint: .secondary)
                    }
                    self.model.reload()
                case .failure(let error):
                    if case ScreenCapture.Failure.needsAccessibilityPermission = error { self.model.hasPermission = false }
                    self.toast.show(
                        title: "Nothing highlighted", detail: "\(error)", symbol: "exclamationmark.triangle", tint: .orange)
                }
            }
        }
    }

    private func open(_ highlight: Highlight) {
        popover.performClose(nil)
        switch model.registry.resolve(highlight) {
        case .openURL(let url, let bundleID):
            Returner.open([url], bundleID: bundleID)
            // Chat sites load their messages after the browser looks for the passage: scroll to it ourselves.
            if let bundleID, PassageReveal.applies(to: highlight) {
                DispatchQueue.global(qos: .userInitiated).async {
                    ScreenCapture.log("going back to \(highlight.id): " + Returner.reveal(highlight, bundleID: bundleID))
                }
            }
        case .openFile(let url, let bundleID): Returner.open([url], bundleID: bundleID)
        case .activate(let bundleID):
            if !Returner.activate(bundleID: bundleID) {
                toast.show(
                    title: "Could not open \(highlight.appName)", detail: "The app was not found on this Mac.",
                    symbol: "exclamationmark.triangle", tint: .orange)
            }
        case .transcript(let view): showTranscript(view, highlight: highlight)
        case .unavailable(let reason):
            toast.show(title: "Could not go back", detail: reason, symbol: "exclamationmark.triangle", tint: .orange)
        }
    }

    /// The library window. While it is open the app has a Dock icon and a place in ⌘Tab, like any
    /// app with a window; closing it returns the app to the menu bar.
    func showLibrary() {
        popover.performClose(nil)
        if libraryWindow == nil {
            let library = LibraryModel(app: model)
            library.goBack = { [weak self] in self?.open($0) }
            model.reloaded = { [weak library] in library?.reload() }
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1040, height: 760),
                styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Highlights"
            window.isReleasedWhenClosed = false
            window.toolbarStyle = .unified
            window.contentViewController = NSHostingController(rootView: LibraryView(model: library))
            window.setFrameAutosaveName("Library")
            if !window.setFrameUsingName("Library") { window.center() }
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                Task { @MainActor [weak self] in
                    self?.model.reloaded = nil
                    self?.library = nil
                    self?.libraryWindow = nil
                    NSApp.setActivationPolicy(.accessory)
                }
            }
            self.library = library
            libraryWindow = window
        }
        library?.reload()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        libraryWindow?.makeKeyAndOrderFront(nil)
    }

    private func showTranscript(_ view: TranscriptView, highlight: Highlight) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 640),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = view.title
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: TranscriptWindowView(view: view, terminalBundleID: highlight.appBundleID))
        window.center()
        transcriptWindows.removeAll { !$0.isVisible }
        transcriptWindows.append(window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
