import Testing

@testable import HighlightCore

@Test func touchingSelectionsDoNotOverlap() {
    #expect(Combination.relate(saved: TextSpan(4, 10), new: TextSpan(10, 14)) == .apart)
    #expect(Combination.relate(saved: TextSpan(4, 10), new: TextSpan(0, 4)) == .apart)
    #expect(Combination.relate(saved: TextSpan(4, 10), new: TextSpan(9, 14)) == .union(TextSpan(4, 14)))
}

@Test func snapshotPiecesRefuseOutOfBoundsSpan() {
    let snapshot = WindowSnapshot(appBundleID: "example.app", title: "", fragments: ["abc", "def"])
    let joined = snapshot.joined()
    #expect(snapshot.pieces(of: TextSpan(-1, 2), starts: joined.starts, highlightID: "h").isEmpty)
    #expect(snapshot.pieces(of: TextSpan(1, 8), starts: joined.starts, highlightID: "h").isEmpty)
    #expect(snapshot.pieces(of: TextSpan(1, 5), starts: joined.starts, highlightID: "h").count == 2)
}
