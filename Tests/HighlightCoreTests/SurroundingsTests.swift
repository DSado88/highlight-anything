import Foundation
import Testing

@testable import HighlightCore

private let screen = """
    ⏺ The most useful next step is yours: select a sentence in this chat and in a Safari
      page, press ⌘⇧H on each, and click them in the list.

    ❯ worked for the terminal
    """

/// Ghostty reported a selection but no usable position for it, so the capture had no
/// surrounding text and a short selection could not be pinned to its message.
@Test func contextIsFoundWhenTheAppReportsNoUsablePosition() throws {
    let found = try #require(
        Surroundings.find(quote: "s chat and in a Safari", in: screen, reportedRange: NSRange(location: 0, length: 0)))
    #expect(found.prefix.hasSuffix("select a sentence in thi"))
    #expect(found.suffix.hasPrefix("\n  page, press"))
}

@Test func reportedPositionIsUsedWhenItReallyHoldsTheQuote() throws {
    let text = "alpha beta alpha beta" as NSString
    let second = NSRange(location: 11, length: 5)
    let found = try #require(Surroundings.find(quote: "alpha", in: text as String, reportedRange: second))
    #expect(found.prefix == "alpha beta ")
    #expect(found.suffix == " beta")
}

@Test func selectionCopiedWithoutTheScreensLineBreaksIsStillFound() throws {
    // The selection joins a wrapped line; the screen text has a newline and an indent there.
    let found = try #require(
        Surroundings.find(quote: "in a Safari page, press ⌘⇧H on each", in: screen, reportedRange: nil))
    #expect(found.prefix.hasSuffix("in this chat and "))
    #expect(found.suffix.hasPrefix(", and click them"))
}

@Test func repeatedTextWithNoPositionGivesNoContext() {
    #expect(Surroundings.find(quote: "alpha", in: "alpha beta alpha beta", reportedRange: nil) == nil)
    #expect(Surroundings.find(quote: "missing", in: "alpha beta", reportedRange: nil) == nil)
}

@Test func shortTerminalSelectionIsPinnedToItsMessageOnceContextIsFound() throws {
    let fake = try FakeClaudeHome()
    defer { fake.remove() }
    let message =
        "The most useful next step is yours: select a sentence in this chat and in a Safari page, press ⌘⇧H on each, and click them in the list."
    try fake.addSession(
        id: "sess-a", cwd: "/tmp/project-a", title: "Highlight anything app concept", messages: [("assistant", message)] as [(String, String)])
    let registry = AdapterRegistry.standard(claudeHome: fake.home, codexHome: noCodex)
    let quote = "s chat and in a Safari"
    let found = try #require(Surroundings.find(quote: quote, in: screen, reportedRange: NSRange(location: 0, length: 0)))
    let highlight = try #require(
        registry.capture(
            CaptureContext(
                quote: quote, prefix: found.prefix, suffix: found.suffix, appBundleID: "com.mitchellh.ghostty", appName: "Ghostty",
                windowTitle: "◑ Highlight anything app concept", documentURL: "file:///tmp/project-a/")))
    #expect(highlight.precision == .message)
}

/// A second real capture still had no context: the quote reached the app by a route
/// that carried no element text with it. The window's own text must then be searched.
@Test func contextComesFromTheWindowTextWhenTheSelectionCarriedNone() {
    var context = CaptureContext(quote: " in this chat and press ⌘⇧H:", appBundleID: "com.mitchellh.ghostty", appName: "Ghostty")
    let window = "⏺ Select another short phrase in this chat and press ⌘⇧H: the confirmation\n  should now say \"Message\"."
    ScreenCapture.fillContext(&context, from: ["", "unrelated pane text", window])
    #expect(context.prefix.hasSuffix("Select another short phrase"))
    #expect(context.suffix.hasPrefix(" the confirmation"))

    var already = CaptureContext(quote: "press", prefix: "kept", suffix: "kept", appBundleID: "x", appName: "x")
    ScreenCapture.fillContext(&already, from: [window])
    #expect(already.prefix == "kept")
}

@Test func aQuoteFoundOnceExactlyButTwiceIgnoringSpacesIsRefused() {
    // The selection was "draw into" at the end of the first line; the app reports the line
    // break as a space, which matches the second line's "draw into " exactly.
    let text = "the medium lets you draw into\nthe page. Later you draw into the margin."
    #expect(Surroundings.find(quote: "draw into ", in: text, reportedRange: nil) == nil)
}
