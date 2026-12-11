import Foundation

public struct GenericLocator: Codable, Equatable, Sendable {
    public var bundleID: String
    public var fileURL: String?
}

/// The fallback every capture can rely on: reopen the document if there is one, else the app.
public struct GenericAdapter: HighlightAdapter {
    public let id = "generic"
    public let version = 1

    public init() {}

    public func claim(_ context: CaptureContext) -> Claim? {
        var file: String?
        if let document = context.documentURL, let url = URL(string: document), url.isFileURL,
            !url.hasDirectoryPath
        {
            file = document
        }
        return Claim(
            precision: file == nil ? .app : .document,
            encoding: GenericLocator(bundleID: context.appBundleID, fileURL: file), url: file)
    }

    /// Never painted (there is no `locate`), so no window need be read for it.
    public func couldAppear(_ highlight: Highlight, inWindowTitled title: String, documentURL: String?) -> Bool { false }

    public func resolve(_ highlight: Highlight) -> ResolveAction {
        let locator = try? JSONDecoder().decode(GenericLocator.self, from: Data(highlight.locator.utf8))
        if let file = locator?.fileURL, let url = URL(string: file),
            FileManager.default.fileExists(atPath: url.path)
        {
            return .openFile(url, bundleID: highlight.appBundleID)
        }
        return .activate(bundleID: highlight.appBundleID)
    }
}
