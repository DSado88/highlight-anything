import Foundation
import Testing

// The architecture lint. Knowledge of particular apps belongs in an adapter
// (Sources/HighlightCore/Adapters/); the rest of the code asks the adapters instead of
// checking which app it is looking at. That is what lets someone add an app by adding one file.
//
// Older code still breaks this in places. Those places are counted in
// Tests/architecture-baseline.json, and the counts may only go down:
// - New app-specific code outside Adapters/ fails here. Move it into an adapter (or give the
//   adapter protocol a hook the rest of the code can ask).
// - Removing some lowers a count, which also fails until the baseline is lowered to match,
//   so the improvement is locked in. Never raise a number in the baseline.
// See ARCHITECTURE.md.

private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let adaptersFolder = "Sources/HighlightCore/Adapters/"
private let baselineFile = root.appendingPathComponent("Tests/architecture-baseline.json")

/// Every Swift source file, by its path from the repository root.
private func sources() throws -> [String: String] {
    var files: [String: String] = [:]
    let sourceRoot = root.appendingPathComponent("Sources")
    let walker = try #require(FileManager.default.enumerator(at: sourceRoot, includingPropertiesForKeys: nil))
    for case let url as URL in walker where url.pathExtension == "swift" {
        let path = String(url.path.dropFirst(root.path.count + 1))
        files[path] = try String(contentsOf: url, encoding: .utf8)
    }
    return files
}

private func matches(_ pattern: String, in text: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    let whole = text as NSString
    return regex.matches(in: text, range: NSRange(location: 0, length: whole.length)).map { whole.substring(with: $0.range) }
}

/// Lines that are code, not comments.
private func code(_ text: String) -> String {
    text.split(separator: "\n", omittingEmptySubsequences: false)
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
}

/// This project's own identifiers, which are not app knowledge.
private let ownIdentifiers = ["app.highlightanything"]

/// The rules, each counting offences per file outside Adapters/.
private func offences(in files: [String: String]) -> [String: [String: Int]] {
    let adapterSources = files.filter { $0.key.hasPrefix(adaptersFolder) }.values.joined(separator: "\n")
    // Adapter types, found by their declarations, so a new adapter is covered without editing this file.
    let adapterTypes = Set(
        matches(#"(?:struct|class|enum)\s+(\w+)\s*:\s*[^{]*\bHighlightAdapter\b"#, in: adapterSources).compactMap {
            matches(#"(?<=struct |class |enum )\w+"#, in: $0).first
        } + matches(#"(?<=typealias )\w+(?=\s*=\s*\w+Adapter\b)"#, in: adapterSources))
    let adapterIDs = Set(matches(#"(?<=let id = ")[\w-]+(?=")"#, in: adapterSources) + matches(#"(?<=id: ")[\w-]+(?=")"#, in: adapterSources))

    var result: [String: [String: Int]] = [:]
    func count(_ rule: String, _ file: String, _ n: Int) {
        if n > 0 { result[rule, default: [:]][file] = n }
    }
    for (file, text) in files where !file.hasPrefix(adaptersFolder) {
        let body = code(text)
        // 1. An app's bundle identifier written out: "com.apple.Safari", or a prefix like "com.apple.".
        let bundleIDs = matches(#""(?:com|org|net|io|dev|app|company|co|me)\.[A-Za-z0-9-]+\.[A-Za-z0-9.-]*""#, in: body)
            .filter { literal in !ownIdentifiers.contains { literal.contains($0) } }
        count("bundle-id-outside-adapters", file, bundleIDs.count)
        // 2. A particular adapter named: its type, a static member, or an instance.
        let named = adapterTypes.reduce(0) { total, type in total + matches(#"\b\#(type)\b"#, in: body).count }
        count("adapter-type-outside-adapters", file, named)
        // 3. Branching on which adapter owns a highlight, by its id.
        let branched = adapterIDs.reduce(0) { total, id in
            total + matches(#"adapterID\s*[!=]=\s*"\#(id)"|case\s+"\#(id)"\s*:"#, in: body).count
        }
        count("adapter-id-branch-outside-adapters", file, branched)
    }
    return result
}

private func baseline() throws -> [String: [String: Int]] {
    let data = try Data(contentsOf: baselineFile)
    return try JSONDecoder().decode([String: [String: Int]].self, from: data)
}

@Test func appKnowledgeOutsideAdaptersOnlyShrinks() throws {
    let now = offences(in: try sources())
    let allowed = try baseline()
    let rules = Set(now.keys).union(allowed.keys)
    for rule in rules.sorted() {
        let current = now[rule] ?? [:]
        let ceiling = allowed[rule] ?? [:]
        for file in Set(current.keys).union(ceiling.keys).sorted() {
            let have = current[file] ?? 0
            let may = ceiling[file] ?? 0
            if have > may {
                Issue.record(
                    "\(rule): \(file) has \(have), the baseline allows \(may). App-specific code belongs in an adapter (Sources/HighlightCore/Adapters/); see ARCHITECTURE.md."
                )
            } else if have < may {
                Issue.record(
                    "\(rule): \(file) is down to \(have) from \(may). Lower it in Tests/architecture-baseline.json to lock that in.")
            }
        }
    }
}

@Test func theLintSeesEveryAdapter() throws {
    // Guards the lint itself: if the declarations stop matching, every rule silently passes.
    let files = try sources()
    let adapterSources = files.filter { $0.key.hasPrefix(adaptersFolder) }.values.joined(separator: "\n")
    let declared = matches(#"(?:struct|class|enum)\s+\w+\s*:\s*[^{]*\bHighlightAdapter\b"#, in: adapterSources)
    #expect(declared.count >= 7, "found only \(declared.count) adapter declarations")
}
