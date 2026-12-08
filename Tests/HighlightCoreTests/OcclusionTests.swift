import CoreGraphics
import Foundation
import Testing

@testable import HighlightCore

// Paint drawn over a page's own floating parts. Seen in Chrome on claude.ai (2026-12-07): a highlight's
// first line, scrolled under the chat's header, was painted over the title; at rest at the bottom, its
// lines were painted over the reply box. Chrome reports where text is even when something covers it,
// and the reply box sits inside the same scrolling area as the conversation, so clipping to scrolling
// areas alone cannot catch it. Review (ASTRA-OCCLUSION.md) found three more ways paint escapes:
// a disjoint scrolling area kept the whole window, the quick follow path dropped the visible area,
// and following by pixels moved rectangles that had already been cut, so they never grew back.

private let window = CGRect(x: 0, y: 0, width: 400, height: 300)

@Suite struct ClipTests {
    @Test func aScrollingAreaOutsideTheWindowLeavesNothingVisible() {
        let area = PaintComputer.visibleArea(window: window, scrollingAncestors: [CGRect(x: 0, y: 500, width: 400, height: 200)])
        #expect(PaintComputer.clip([CGRect(x: 10, y: 100, width: 50, height: 17)], area: area, covers: []).isEmpty)
    }

    @Test func aLineUnderTheReplyBoxIsNotPainted() {
        let composer = CGRect(x: 20, y: 240, width: 360, height: 60)
        #expect(PaintComputer.clip([CGRect(x: 40, y: 250, width: 300, height: 17)], area: window, covers: [composer]).isEmpty)
    }

    @Test func aLinePartlyUnderTheHeaderKeepsItsVisiblePart() {
        let header = CGRect(x: 0, y: 0, width: 400, height: 45)
        let clipped = PaintComputer.clip([CGRect(x: 40, y: 35, width: 300, height: 20)], area: window, covers: [header])
        #expect(clipped == [CGRect(x: 40, y: 45, width: 300, height: 10)])
    }

    @Test func aSmallButtonOverTheMiddleOfALineSplitsItsPaint() {
        let button = CGRect(x: 180, y: 90, width: 40, height: 40)
        let clipped = PaintComputer.clip([CGRect(x: 40, y: 100, width: 300, height: 17)], area: window, covers: [button])
        #expect(
            clipped.sorted { $0.minX < $1.minX } == [
                CGRect(x: 40, y: 100, width: 140, height: 17), CGRect(x: 220, y: 100, width: 120, height: 17),
            ])
    }
}

@Suite struct FollowingClipTests {
    private func painting(raw: CGRect, area: CGRect, covers: [CGRect] = []) -> PaintComputer.Painting {
        var painting = PaintComputer.Painting(frame: window, rects: [], matches: [])
        var mark = PaintComputer.Mark(highlightID: "a", rects: [], range: TextSpan(0, 5))
        mark.raw = [raw]
        mark.visibleArea = area
        mark.covers = covers
        mark.rects = PaintComputer.clip(mark.raw, area: area, covers: covers)
        painting.marks = [mark]
        return painting
    }

    @Test func aLineComingBackOutFromUnderTheHeaderGrowsBackToFullHeight() {
        // Read with its top 5 points under the header; then the page scrolls it 20 points down.
        let read = painting(raw: CGRect(x: 10, y: 55, width: 50, height: 17), area: CGRect(x: 0, y: 60, width: 400, height: 180))
        #expect(read.marks[0].rects == [CGRect(x: 10, y: 60, width: 50, height: 12)])
        let moved = PaintComputer.followed(read, offsets: ["a": 20], hidden: [])
        #expect(moved.marks.first?.rects == [CGRect(x: 10, y: 75, width: 50, height: 17)])
    }

    @Test func aLineFollowedIntoTheReplyBoxDisappears() {
        let composer = CGRect(x: 20, y: 240, width: 360, height: 60)
        let read = painting(raw: CGRect(x: 40, y: 200, width: 300, height: 17), area: window, covers: [composer])
        #expect(PaintComputer.followed(read, offsets: ["a": 50], hidden: []).marks.isEmpty)
    }

    @Test func movingTheWindowMovesWhatCoversItsText() {
        let composer = CGRect(x: 20, y: 240, width: 360, height: 60)
        let read = painting(raw: CGRect(x: 40, y: 200, width: 300, height: 17), area: window, covers: [composer])
        let moved = PaintComputer.moved(read, by: 100, 50)
        #expect(moved.marks[0].covers == [composer.offsetBy(dx: 100, dy: 50)])
        #expect(moved.marks[0].raw == [CGRect(x: 140, y: 250, width: 300, height: 17)])
    }
}

/// What an accessibility hit test at a point on a painted line says covers it.
@Suite struct OccluderTests {
    private struct Node: Equatable { var id: String; var frame: CGRect }
    // page ▸ scroller ▸ { paragraph ▸ text, composer ▸ field }
    private let page = Node(id: "page", frame: window)
    private let scroller = Node(id: "scroller", frame: window)
    private let paragraph = Node(id: "p", frame: CGRect(x: 20, y: 200, width: 360, height: 60))
    private let text = Node(id: "text", frame: CGRect(x: 20, y: 200, width: 360, height: 17))
    private let composer = Node(id: "composer", frame: CGRect(x: 20, y: 240, width: 360, height: 60))
    private let field = Node(id: "field", frame: CGRect(x: 30, y: 250, width: 300, height: 30))
    private var textChain: [Node] { [text, paragraph, scroller, page] }

    private func occluder(_ hit: [Node]) -> CGRect? {
        PaintComputer.occluder(hit: hit.map { ($0.id, $0.frame) }, text: textChain.map { ($0.id, $0.frame) }, area: window)
    }

    @Test func hittingTheTextItselfOrItsParagraphIsNotCovered() {
        #expect(occluder([text, paragraph, scroller, page]) == nil)
        #expect(occluder([paragraph, scroller, page]) == nil)
    }

    @Test func hittingTheReplyBoxGivesTheWholeBoxAsTheCover() {
        #expect(occluder([field, composer, scroller, page]) == composer.frame)
    }

    @Test func hittingSomethingAsBigAsTheWholeViewSaysNothing() {
        // A transparent layer spanning the page: it cannot be told apart from a real cover, so it is ignored.
        let layer = Node(id: "layer", frame: window)
        #expect(occluder([layer, scroller, page]) == nil)
    }

    @Test func aLinkInTheSameParagraphIsNotACover() {
        // At a line's edge the hit can land on the next inline piece of the same paragraph.
        let link = Node(id: "link", frame: CGRect(x: 200, y: 200, width: 60, height: 17))
        #expect(occluder([link, paragraph, scroller, page]) == nil)
    }

    @Test func aFailedHitTestSaysNothing() {
        #expect(occluder([]) == nil)
    }
}
