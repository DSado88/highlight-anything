import AppKit

// Top-level code runs on the main thread; say so, so the app's main-actor types can be made here.
MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    application.run()
}
