import Foundation
import Testing

@testable import HighlightCore

@Test func textPresentationSymbolsTakeOneCell() {
    // East Asian Width N and no emoji presentation: terminals draw these in one cell unless VS16 follows.
    for symbol in ["\u{1F5A5}", "\u{1F5D1}", "\u{1F321}", "\u{1F900}"] {
        #expect(TerminalGrid.cellWidth(Character(symbol)) == 1, "\(symbol)")
    }
    #expect(TerminalGrid.cellWidth(Character("\u{1F5A5}\u{FE0F}")) == 2)
    #expect(TerminalGrid.cellWidth(Character("\u{1F600}")) == 2)
    #expect(TerminalGrid.cellWidth(Character("\u{1F90C}")) == 2)
    // The word after the symbol is painted from the column the terminal put it in.
    let grid = TerminalGrid(columns: 10, rows: 1, pixelWidth: 100, pixelHeight: 20)
    let screen = "\u{1F5A5} hello"
    let start = (screen as NSString).range(of: "hello").location
    let rects = grid.rectangles(
        for: TextSpan(start, start + 5), in: screen, frame: CGRect(x: 0, y: 0, width: 100, height: 20), scale: 1, padding: .zero)
    #expect(rects == [CGRect(x: 20, y: 0, width: 50, height: 20)])
}
