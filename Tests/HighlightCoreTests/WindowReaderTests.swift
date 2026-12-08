import Testing

@testable import HighlightCore

@Test func textFieldsAreReadableRuns() {
    #expect(WindowReader.isReadableRun(role: "AXTextField", text: "selected passage"))
    #expect(WindowReader.isReadableRun(role: "AXStaticText", text: "selected passage"))
    #expect(!WindowReader.isReadableRun(role: "AXButton", text: "selected passage"))
    #expect(!WindowReader.isReadableRun(role: "AXTextField", text: " \n "))
}
