import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit

/// A live feed of one window's pixels, sent only when they change.
///
/// Only the window itself is captured, never what covers it, so this app's own overlays are never
/// in the picture. Frames are luminance only (the first plane of a 4:2:0 frame), at the display's
/// own resolution, so a scroll of one device pixel is a whole row.
public final class WindowStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public struct Frame {
        public var luma: UnsafePointer<UInt8>
        public var width: Int
        public var height: Int
        public var bytesPerRow: Int
        /// Pixels per point.
        public var scale: CGFloat
        /// Seconds, on the same clock as `ProcessInfo.systemUptime`.
        public var time: TimeInterval

        public func rows(columns: Range<Int>, rows: Range<Int>) -> [StripShift.Row] {
            StripShift.rows(luma: luma, width: width, height: height, bytesPerRow: bytesPerRow, columns: columns, rows: rows)
        }
    }

    public let windowID: CGWindowID
    /// Called on the stream's own queue. The frame's pixels are only valid during the call.
    private let onFrame: (Frame) -> Void
    /// Called when the stream stops by itself (the window closed, the screen locked).
    public var onStop: ((Error?) -> Void)?
    private var stream: SCStream?
    private let queue: DispatchQueue
    private var size: CGSize = .zero
    private var scale: CGFloat = 2

    public init(windowID: CGWindowID, onFrame: @escaping (Frame) -> Void) {
        self.windowID = windowID
        self.onFrame = onFrame
        self.queue = DispatchQueue(label: "highlight-anything.stream.\(windowID)", qos: .userInteractive)
    }

    /// Whether this app may capture the screen at all. Never prompts.
    public static var permitted: Bool { CGPreflightScreenCaptureAccess() }

    /// The shareable windows, which take tens of milliseconds to list: kept for a second.
    private static let listing = NSLock()
    private static var listed: (at: Date, windows: [SCWindow])?

    private static func cached(_ windowID: CGWindowID) -> SCWindow? {
        listing.lock()
        defer { listing.unlock() }
        guard let listed, Date().timeIntervalSince(listed.at) < 1 else { return nil }
        return listed.windows.first { $0.windowID == windowID }
    }

    private static func remember(_ windows: [SCWindow]) {
        listing.lock()
        listed = (Date(), windows)
        listing.unlock()
    }

    static func shareableWindow(_ windowID: CGWindowID) async throws -> SCWindow? {
        if let window = cached(windowID) { return window }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        remember(content.windows)
        return content.windows.first { $0.windowID == windowID }
    }

    public func start() async throws {
        guard let window = try await Self.shareableWindow(windowID) else {
            throw NSError(domain: "WindowStream", code: 1, userInfo: [NSLocalizedDescriptionKey: "window not shareable"])
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        self.scale = scale
        size = window.frame.size
        configuration.width = max(1, Int(window.frame.width * scale))
        configuration.height = max(1, Int(window.frame.height * scale))
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        configuration.queueDepth = 3
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.scalesToFit = false
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    public func stop() {
        let stream = stream
        self.stream = nil
        Task { try? await stream?.stopCapture() }
    }

    /// The window's size in points when the stream was set up; a resize needs a new stream.
    public var capturedSize: CGSize { size }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
            let info = attachments.first,
            let raw = info[.status] as? Int, let status = SCFrameStatus(rawValue: raw), status == .complete,
            let pixels = sampleBuffer.imageBuffer
        else { return }
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard CVPixelBufferGetPlaneCount(pixels) >= 1, let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) else { return }
        let frame = Frame(
            luma: UnsafePointer(base.assumingMemoryBound(to: UInt8.self)),
            width: CVPixelBufferGetWidthOfPlane(pixels, 0),
            height: CVPixelBufferGetHeightOfPlane(pixels, 0),
            bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(pixels, 0),
            scale: (info[.scaleFactor] as? CGFloat) ?? scale,
            time: sampleBuffer.presentationTimeStamp.seconds)
        onFrame(frame)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        self.stream = nil
        onStop?(error)
    }
}
