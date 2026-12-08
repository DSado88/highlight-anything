import Testing

@testable import HighlightCore

@Test func terminalScreenCaptureKeepsItsAppIdentity() throws {
    let screen = ScreenCapture.TerminalScreen(
        appBundleID: "com.apple.Terminal", appName: "Terminal", title: "Project",
        documentURL: "file:///tmp/project", text: "before selected text after")
    let context = try #require(screen.captureContext(for: "selected text"))
    #expect(context.appBundleID == "com.apple.Terminal")
    #expect(context.appName == "Terminal")
    #expect(context.prefix == "before ")
    #expect(context.suffix == " after")
}

@Test func repeatedVisibleTextIsRefused() {
    let screen = ScreenCapture.TerminalScreen(
        appBundleID: "com.apple.Terminal", appName: "Terminal", title: "Project",
        documentURL: nil, text: "same passage, then same passage again")
    #expect(screen.captureContext(for: "same passage") == nil)
}

@Test func terminalCaptureFindsTheScreenWithThePassage() {
    let screens = [
        ScreenCapture.TerminalScreen(
            appBundleID: "com.apple.Terminal", appName: "Terminal",
            title: "Project", documentURL: nil, text: "other output"),
        ScreenCapture.TerminalScreen(
            appBundleID: "com.mitchellh.ghostty", appName: "Ghostty",
            title: "Project", documentURL: nil, text: "the requested passage"),
    ]
    let context = ScreenCapture.TerminalScreen.captureContext(
        in: screens, titleContaining: "Project", quote: "requested passage")
    #expect(context?.appBundleID == "com.mitchellh.ghostty")
}

@Test func terminalCaptureRefusesTwoMatchingWindows() {
    let screens = [
        ScreenCapture.TerminalScreen(
            appBundleID: "com.apple.Terminal", appName: "Terminal",
            title: "Project", documentURL: nil, text: "selected passage"),
        ScreenCapture.TerminalScreen(
            appBundleID: "com.mitchellh.ghostty", appName: "Ghostty",
            title: "Project", documentURL: nil, text: "selected passage"),
    ]
    #expect(
        ScreenCapture.TerminalScreen.captureContext(
            in: screens, titleContaining: "Project", quote: "selected passage") == nil)
}

@Test func contextFillerUsesRichestNearbyValue() {
    var context = CaptureContext(quote: "selected", appBundleID: "example.app", appName: "Example")
    ScreenCapture.fillContext(&context, from: ["selected", "before selected after"])
    #expect(context.prefix == "before ")
    #expect(context.suffix == " after")
}

@Test func contextFillerPrefersFullerNearbyValue() {
    var context = CaptureContext(quote: "selected", appBundleID: "example.app", appName: "Example")
    ScreenCapture.fillContext(&context, from: ["xselected", "before selected after"])
    #expect(context.prefix == "before ")
    #expect(context.suffix == " after")
}

@Test func contextFillerKeepsBothSidesOfRepeatedPassage() {
    let repeatedPrefix = String(repeating: "a", count: 300)
    let document = repeatedPrefix + "selected after one " + repeatedPrefix + "selected after two"
    var context = CaptureContext(quote: "selected", appBundleID: "example.app", appName: "Example")
    ScreenCapture.fillContext(
        &context,
        from: [
            repeatedPrefix + "selected",
            String(repeating: "a", count: 64) + "selected after one",
        ])
    let locator = RenderedTextLocator(sections: [TextSection(id: "document", text: document)])
    if case .found = locator.locate(quote: context.quote, prefix: context.prefix, suffix: context.suffix) {
        #expect(context.suffix == " after one")
    } else {
        Issue.record("the chosen context did not distinguish the two passages")
    }
}

@Test func terminalCaptureCountsRepeatedQuoteInAnotherWindow() {
    let screens = [
        ScreenCapture.TerminalScreen(
            appBundleID: "com.apple.Terminal", appName: "Terminal",
            title: "Project", documentURL: nil, text: "selected passage"),
        ScreenCapture.TerminalScreen(
            appBundleID: "com.mitchellh.ghostty", appName: "Ghostty",
            title: "Project", documentURL: nil, text: "selected passage and selected passage"),
    ]
    #expect(
        ScreenCapture.TerminalScreen.captureContext(
            in: screens, titleContaining: "Project", quote: "selected passage") == nil)
}

/// QA (review): when the focused pane held the quote twice, the surrounding text was taken from
/// another pane that held it once, and that wrong context then chose the session.
@Test func surroundingTextIsNotBorrowedFromAnotherPaneWhenTheFocusedOneIsAmbiguous() {
    var context = CaptureContext(quote: "build ok", appBundleID: "com.mitchellh.ghostty", appName: "Ghostty")
    let focused = "$ make\nbuild ok\n$ make\nbuild ok\n"
    let otherPane = "deploying to staging, build ok, done"
    ScreenCapture.fillContext(&context, from: [focused, otherPane])
    #expect(context.prefix.isEmpty && context.suffix.isEmpty)
    // A pane that does not hold the quote at all is passed over as before.
    var second = CaptureContext(quote: "build ok", appBundleID: "com.mitchellh.ghostty", appName: "Ghostty")
    ScreenCapture.fillContext(&second, from: ["nothing relevant here", otherPane])
    #expect(second.prefix.hasSuffix("staging, "))
}

/// QA (review): editors such as VS Code copy the whole current line when nothing is selected, so
/// pressing Copy there saved a line the user never chose. Copy is skipped when the focused text
/// itself reports an empty selection, except in terminals, which always report one.
@Test func copyIsNotPressedWhenTheAppSaysNothingIsSelected() {
    #expect(!ScreenCapture.shouldCopy(bundleID: "com.microsoft.VSCode", reportedSelectionLength: 0, focusedHasText: true))
    #expect(ScreenCapture.shouldCopy(bundleID: "com.microsoft.VSCode", reportedSelectionLength: nil, focusedHasText: true))
    #expect(ScreenCapture.shouldCopy(bundleID: "com.microsoft.VSCode", reportedSelectionLength: 12, focusedHasText: true))
    #expect(ScreenCapture.shouldCopy(bundleID: "com.mitchellh.ghostty", reportedSelectionLength: 0, focusedHasText: true))
    // An empty compose box keeping focus while message text is selected with the mouse: still copies.
    #expect(ScreenCapture.shouldCopy(bundleID: "com.microsoft.teams2", reportedSelectionLength: 0, focusedHasText: false))
}
