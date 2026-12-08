import Foundation
import Testing

@testable import HighlightCore

// The browser extension paints web highlights inside the page, where the browser itself keeps them
// under a page's header and reply box (the overlay cannot: Chrome's hit test reports text under
// claude.ai's header as on top). Chrome starts `hl` as a native messaging host: four-byte length,
// then JSON, each way. It asks for a page's highlights, says which it painted, and is told when
// the library changes. The overlay leaves alone only what the extension says it painted.

private let chat = "https://claude.ai/chat/abc"

private func bridge(_ name: String = UUID().uuidString) throws -> (BrowserBridge, HighlightStore, URL) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-\(name)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let store = try HighlightStore(path: folder.appendingPathComponent("h.sqlite"))
    let report = folder.appendingPathComponent("extension-paint.json")
    return (BrowserBridge(store: store, browserBundleID: "com.google.Chrome", reportURL: report), store, report)
}

private func save(_ quote: String, url: String = chat, app: String = "com.google.Chrome", in store: HighlightStore) throws -> Highlight {
    let registry = AdapterRegistry.standard(
        claudeHome: FileManager.default.temporaryDirectory.appendingPathComponent("none"), codexHome: noCodex)
    let context = CaptureContext(
        quote: quote, prefix: "before ", suffix: " after", appBundleID: app, appName: "Browser", windowTitle: "Claude",
        documentURL: app == "com.google.Chrome" ? nil : "file:///tmp/x.txt", webURL: app == "com.google.Chrome" ? url : nil)
    let highlight = try #require(registry.capture(context))
    try store.insert(highlight)
    return highlight
}

@Test func nativeMessagesAreLengthPrefixedJSON() throws {
    let framed = BrowserBridge.frame(["type": "ping"])
    #expect(framed.prefix(4) == Data([UInt8(framed.count - 4), 0, 0, 0]))
    var buffer = framed + framed.prefix(3)
    let first = try #require(BrowserBridge.unframe(&buffer))
    #expect(first["type"] as? String == "ping")
    #expect(BrowserBridge.unframe(&buffer) == nil)  // only part of the next message has arrived
    #expect(buffer.count == 3)
}

@Test func aPageGetsItsOwnHighlightsWhateverItsFragment() throws {
    let (bridge, store, _) = try bridge()
    let here = try save("pure functions", in: store)
    _ = try save("another chat", url: "https://claude.ai/chat/other", in: store)
    _ = try save("pure functions", app: "com.apple.TextEdit", in: store)
    let reply = bridge.respond(to: ["type": "highlights", "url": chat + "#:~:text=pure"])
    let items = try #require(reply?["items"] as? [[String: Any]])
    #expect(items.count == 1)
    #expect(items.first?["id"] as? String == here.id)
    #expect(items.first?["quote"] as? String == "pure functions")
    #expect(items.first?["prefix"] as? String == "before ")
    #expect(items.first?["suffix"] as? String == " after")
    #expect(items.first?["color"] as? String == "yellow")
    #expect(reply?["url"] as? String == chat + "#:~:text=pure")
}

@Test func theOverlayLeavesAloneOnlyWhatTheExtensionPaintedLately() throws {
    let (bridge, store, report) = try bridge()
    let painted = try save("pure functions", in: store)
    let missed = try save("not found on the page", in: store)
    let now = Date()
    _ = bridge.respond(to: ["type": "painted", "url": chat, "ids": [painted.id]], now: now)
    let seen = ExtensionPaint.read(report)
    #expect(ExtensionPaint.paints(painted, in: "com.google.Chrome", report: seen, now: now.addingTimeInterval(5)))
    #expect(!ExtensionPaint.paints(missed, in: "com.google.Chrome", report: seen, now: now.addingTimeInterval(5)))
    // Another browser, without the extension, is still painted by the overlay.
    #expect(!ExtensionPaint.paints(painted, in: "com.apple.Safari", report: seen, now: now.addingTimeInterval(5)))
    // An extension that has stopped reporting (closed tab, browser quit, extension removed) is not trusted.
    #expect(!ExtensionPaint.paints(painted, in: "com.google.Chrome", report: seen, now: now.addingTimeInterval(60)))
}

@Test func anEmptyReportClearsAPage() throws {
    let (bridge, store, report) = try bridge()
    let painted = try save("pure functions", in: store)
    let now = Date()
    _ = bridge.respond(to: ["type": "painted", "url": chat, "ids": [painted.id]], now: now)
    _ = bridge.respond(to: ["type": "painted", "url": chat, "ids": [String]()], now: now.addingTimeInterval(1))
    #expect(!ExtensionPaint.paints(painted, in: "com.google.Chrome", report: ExtensionPaint.read(report), now: now.addingTimeInterval(2)))
}

@Test func theLibrarysFingerprintChangesWhenAWebHighlightIsAddedOrChanged() throws {
    let (bridge, store, _) = try bridge()
    let before = bridge.fingerprint()
    let highlight = try save("pure functions", in: store)
    let added = bridge.fingerprint()
    #expect(added != before)
    var recoloured = highlight
    recoloured.color = .blue
    _ = try store.update(recoloured)
    #expect(bridge.fingerprint() != added)
}
