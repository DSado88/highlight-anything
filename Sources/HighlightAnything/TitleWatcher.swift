import AppKit
import ApplicationServices
import HighlightCore

/// Tells the painter when a window's title changes, using the app's own notification, so
/// nothing is polled. Coding agents animate a spinner in the terminal's title while they
/// work, which makes a title change the earliest available sign that text is about to move.
@MainActor
final class TitleWatcher {
    var changed: ((CGWindowID, String) -> Void)?

    static func showsWork(_ title: String) -> Bool { TerminalAdapter.showsAgentWork(title) }

    private var observers: [pid_t: AXObserver] = [:]
    /// Apps whose title could not be listened to, and when to try again.
    private var retryAfter: [pid_t: Date] = [:]

    /// Starts listening to one app's windows. Safe to call repeatedly.
    func watch(processID: pid_t) {
        guard observers[processID] == nil, processID > 0, Date() >= (retryAfter[processID] ?? .distantPast) else { return }
        retryAfter[processID] = Date().addingTimeInterval(30)  // cleared below if it works
        // An app that has quit leaves a dead observer behind; drop those as new ones are added.
        for (pid, observer) in observers where kill(pid, 0) != 0 {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            observers[pid] = nil
        }
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, _, context in
            guard let context else { return }
            let watcher = Unmanaged<TitleWatcher>.fromOpaque(context).takeUnretainedValue()
            let windowID = WindowReader.windowID(of: element)
            var value: AnyObject?
            AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &value)
            let title = value as? String ?? ""
            // The observer's source is on the main run loop, so this is already the main thread.
            MainActor.assumeIsolated {
                if windowID != 0 { watcher.changed?(windowID, title) }
            }
        }
        guard AXObserverCreate(processID, callback, &observer) == .success, let observer else { return }
        let app = AXUIElementCreateApplication(processID)
        // Registered on the app, so it covers every window, including ones opened later.
        guard AXObserverAddNotification(observer, app, kAXTitleChangedNotification as CFString, Unmanaged.passUnretained(self).toOpaque()) == .success
        else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[processID] = observer
        retryAfter[processID] = nil
    }
}
