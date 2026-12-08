import Foundation

/// The other end of the browser extension. Chrome starts `hl` as a native messaging host and talks to
/// it in messages of a four-byte little-endian length followed by JSON. The extension asks for the
/// highlights saved on a page and paints them inside the page, where the browser keeps them under the
/// page's own header and reply box; it says which it painted, and the overlay then leaves those alone.
///
/// Messages from the extension:
///   {type: "highlights", url}        → {type: "highlights", url, items: [{id, quote, prefix, suffix, color}]}
///   {type: "painted", url, ids: [..]} → nothing; recorded for the overlay (ids may be empty)
/// From the host, unasked: {type: "changed"} when the library's web highlights change.
public struct BrowserBridge {
    let store: HighlightStore
    let browserBundleID: String
    let reportURL: URL

    public init(store: HighlightStore, browserBundleID: String, reportURL: URL = ExtensionPaint.defaultURL) {
        self.store = store
        self.browserBundleID = browserBundleID
        self.reportURL = reportURL
    }

    public static func frame(_ message: [String: Any]) -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: message)) ?? Data("{}".utf8)
        var length = UInt32(body.count).littleEndian
        return Data(bytes: &length, count: 4) + body
    }

    /// Takes the first whole message off the front of `buffer`, or nil until one has fully arrived.
    public static func unframe(_ buffer: inout Data) -> [String: Any]? {
        guard buffer.count >= 4 else { return nil }
        let bytes = [UInt8](buffer.prefix(4))
        let length = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16 | Int(bytes[3]) << 24
        guard buffer.count >= 4 + length else { return nil }
        let body = buffer.subdata(in: buffer.startIndex + 4..<buffer.startIndex + 4 + length)
        buffer = buffer.subdata(in: buffer.startIndex + 4 + length..<buffer.endIndex)
        return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    }

    public func respond(to message: [String: Any], now: Date = Date()) -> [String: Any]? {
        switch message["type"] as? String {
        case "highlights":
            guard let url = message["url"] as? String else { return nil }
            let items = webHighlights().filter { $0.page == BrowserAdapter.page(url) }.map { entry -> [String: Any] in
                let h = entry.highlight
                return ["id": h.id, "quote": h.quote, "prefix": h.prefix, "suffix": h.suffix, "color": h.color.rawValue]
            }
            return ["type": "highlights", "url": url, "items": items]
        case "painted":
            guard let url = message["url"] as? String else { return nil }
            let ids = message["ids"] as? [String] ?? []
            ExtensionPaint.record(ids, page: BrowserAdapter.page(url), browser: browserBundleID, at: now, in: reportURL)
            return nil
        default:
            return nil
        }
    }

    /// Changes whenever a web highlight in this browser is added, removed or changed.
    public func fingerprint() -> Int {
        var hasher = Hasher()
        for entry in webHighlights() {
            let h = entry.highlight
            hasher.combine(h.id)
            hasher.combine(h.quote)
            hasher.combine(h.prefix)
            hasher.combine(h.suffix)
            hasher.combine(h.color.rawValue)
            hasher.combine(entry.page)
        }
        return hasher.finalize()
    }

    private func webHighlights() -> [(highlight: Highlight, page: String)] {
        let all = (try? store.recent(limit: 20000)) ?? []
        return all.compactMap { highlight in
            guard highlight.adapterID == BrowserAdapter().id, highlight.appBundleID == browserBundleID,
                let locator = try? JSONDecoder().decode(BrowserLocator.self, from: Data(highlight.locator.utf8))
            else { return nil }
            return (highlight, BrowserAdapter.page(locator.url))
        }
    }
}

/// Which web highlights the browser extension is painting itself, per browser and page, so the overlay
/// does not paint them twice. Kept in a small file the host rewrites; trusted only while fresh, since
/// the extension reports again every few seconds while a page is showing.
public enum ExtensionPaint {
    public typealias Report = [String: [String: (ids: [String], at: Date)]]
    static let freshFor: TimeInterval = 15
    public static let defaultURL = HighlightStore.defaultURL.deletingLastPathComponent().appendingPathComponent("extension-paint.json")

    public static func read(_ url: URL = defaultURL) -> Report {
        guard let data = try? Data(contentsOf: url),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: [String: [String: Any]]]
        else { return [:] }
        return object.mapValues { pages in
            pages.compactMapValues { entry in
                guard let ids = entry["ids"] as? [String], let at = entry["at"] as? Double else { return nil }
                return (ids, Date(timeIntervalSince1970: at))
            }
        }
    }

    static func record(_ ids: [String], page: String, browser: String, at now: Date, in url: URL) {
        var report = read(url)
        var pages = report[browser] ?? [:]
        pages[page] = (ids, now)
        // Pages not reported for a while are dropped, so the file stays small.
        pages = pages.filter { now.timeIntervalSince($0.value.at) < freshFor * 4 }
        report[browser] = pages
        let object = report.mapValues { pages in pages.mapValues { ["ids": $0.ids, "at": $0.at.timeIntervalSince1970] as [String: Any] } }
        if let data = try? JSONSerialization.data(withJSONObject: object) { try? data.write(to: url, options: .atomic) }
    }

    public static func paints(_ highlight: Highlight, in bundleID: String, report: Report, now: Date) -> Bool {
        guard highlight.appBundleID == bundleID,
            let locator = try? JSONDecoder().decode(BrowserLocator.self, from: Data(highlight.locator.utf8)),
            let entry = report[bundleID]?[BrowserAdapter.page(locator.url)]
        else { return false }
        return now.timeIntervalSince(entry.at) < freshFor && entry.ids.contains(highlight.id)
    }
}

/// Runs a bridge on stdin and stdout until the browser closes the connection, and tells the
/// extension when the library's web highlights change (checked once a second).
public final class BrowserHost: @unchecked Sendable {
    private let bridge: BrowserBridge
    private let lock = NSLock()

    public init(bridge: BrowserBridge) { self.bridge = bridge }

    private func send(_ message: [String: Any]) {
        lock.lock()
        defer { lock.unlock() }
        FileHandle.standardOutput.write(BrowserBridge.frame(message))
    }

    public func run() {
        let watcher = Thread { [self] in
            var last = bridge.fingerprint()
            while true {
                Thread.sleep(forTimeInterval: 1)
                let now = bridge.fingerprint()
                if now != last {
                    last = now
                    send(["type": "changed"])
                }
            }
        }
        watcher.start()
        var buffer = Data()
        let input = FileHandle.standardInput
        while true {
            let chunk = input.availableData
            if chunk.isEmpty { return }  // the browser closed the connection
            buffer.append(chunk)
            while let message = BrowserBridge.unframe(&buffer) {
                if let reply = bridge.respond(to: message) { send(reply) }
            }
        }
    }
}
