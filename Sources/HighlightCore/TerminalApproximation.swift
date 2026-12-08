import Foundation

/// Approximates how Claude Code draws a message in a terminal: markdown markers
/// removed, lines wrapped to the window width, and every line indented.
public enum TerminalApproximation {
    public static func render(_ markdown: String, width: Int = 100, marker: String = "⏺") -> String {
        var text = markdown
        for (pattern, template) in [
            (#"\[([^\]]+)\]\((?:[^()\s]|\([^()\s]*\))+\)"#, "$1"),
            (#"\*\*([^*]+)\*\*"#, "$1"),
            (#"`([^`]+)`"#, "$1"),
            (#"(?m)^#{1,6}\s+"#, ""),
            (#"(?m)^```.*$"#, ""),
        ] {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        var lines: [String] = []
        for paragraph in text.components(separatedBy: "\n") {
            var current = ""
            for word in paragraph.split(separator: " ", omittingEmptySubsequences: false) {
                if !current.isEmpty, current.count + 1 + word.count > width {
                    lines.append(current)
                    current = String(word)
                } else {
                    current += (current.isEmpty ? "" : " ") + word
                }
            }
            lines.append(current)
        }
        return marker + " " + lines.joined(separator: "\n  ")
    }
}
