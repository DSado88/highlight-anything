import AppKit

/// Waits for the person to let go of the hotkey's modifier keys. Apps such as Ghostty read the
/// keys held at the moment, so a Copy pressed while ⌃⇧ are down arrives as ⌃⇧⌘C and copies nothing.
public enum ModifierRelease {
    static let held: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    /// Returns true once no modifier is held, false if one is still down after `timeout` seconds.
    public static func wait(
        timeout: TimeInterval = 1, interval: TimeInterval = 0.01,
        current: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if current().intersection(held).isEmpty { return true }
            if Date() >= deadline { return false }
            if interval > 0 { Thread.sleep(forTimeInterval: interval) }
        }
    }
}
