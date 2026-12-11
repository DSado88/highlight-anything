import AppKit
import Testing

@testable import HighlightCore

/// The capture hotkey is ⌃⇧H. Pressing Copy while ⌃⇧ are still held makes Ghostty read the
/// keystroke as ⌃⇧⌘C, which is not Copy, so the capture found "no text selected".
/// Copy must wait until the hotkey's modifiers are let go.
@Test func copyWaitsUntilTheHotkeyModifiersAreReleased() {
    var reads: [NSEvent.ModifierFlags] = [[.control, .shift], [.control, .shift], [.shift], []]
    var polls = 0
    let released = ModifierRelease.wait(
        timeout: 1, interval: 0,
        current: {
            polls += 1
            return reads.count > 1 ? reads.removeFirst() : reads[0]
        })
    #expect(released)
    #expect(polls == 4)
}

@Test func capsLockAndFnDoNotCountAsHeld() {
    let released = ModifierRelease.wait(timeout: 1, interval: 0, current: { [.capsLock, .function] })
    #expect(released)
}

@Test func copyGivesUpWaitingWhenAModifierStaysDown() {
    let start = Date()
    let released = ModifierRelease.wait(timeout: 0.05, interval: 0.01, current: { [.control] })
    #expect(!released)
    #expect(Date().timeIntervalSince(start) < 0.5)
}
