import Foundation
import Testing

@testable import HighlightCore

/// The same language-neutral vectors the TypeScript and Rust implementations run.
struct VectorFile: Decodable {
    struct Case: Decodable {
        var id: String
        var before: [TextSection]
        var after: [TextSection]
        var selection: [Int]
        var exact: String
        var expected: [Int]?
        var same_revision: Bool?
        var prefix_override: String?
        var suffix_override: String?
    }
    var cases: [Case]
}

func loadVectors() throws -> [VectorFile.Case] {
    let url = Bundle.module.url(forResource: "Fixtures/reattach", withExtension: "json")!
    return try JSONDecoder().decode(VectorFile.self, from: Data(contentsOf: url)).cases
}

@Test func sharedAnchorVectors() throws {
    let cases = try loadVectors()
    #expect(cases.count == 11)
    for vector in cases {
        let made = Anchors.anchorFromOffsets(
            vector.before, start: vector.selection[0], end: vector.selection[1], id: vector.id)
        var anchor = try #require(made, "\(vector.id): anchor")
        if let prefix = vector.prefix_override { anchor.prefix = prefix }
        if let suffix = vector.suffix_override { anchor.suffix = suffix }
        #expect(anchor.exact == vector.exact, "\(vector.id): exact")
        let resolved =
            vector.same_revision == true
            ? Anchors.committedRange(vector.after, anchor)
            : Anchors.reattachReparsed(before: vector.before, after: vector.after, anchor)
        let expected = vector.expected.map { TextSpan($0[0], $0[1]) }
        #expect(resolved == expected, "\(vector.id): placement")
    }
}

@Test func anchorRoundTripsThroughSDKFieldNames() throws {
    let sections = [TextSection(id: "a", text: "one two three"), TextSection(id: "b", text: " four")]
    let anchor = try #require(Anchors.anchorFromOffsets(sections, start: 4, end: 16, id: "x"))
    let json = String(decoding: try JSONEncoder().encode(anchor), as: UTF8.self)
    #expect(json.contains("\"section_id\":\"a\""))
    #expect(json.contains("\"end_section_id\":\"b\""))
    #expect(Anchors.committedRange(sections, anchor) == TextSpan(4, 16))
}
