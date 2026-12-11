import Foundation

/// tmux: a program in a pane runs on the pane's own tty, while the terminal window shows the tty of
/// the tmux client attached to it. Star Command's shared terminal map ties one to the other, the same
/// mapping Nebula uses. When the map is missing or cannot verify a client, there is no tmux match.
public enum Tmux {
    /// Where Star Command installs the shared map.
    static let mapScript = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/StarCommand/runtime/terminal_map.py").path

    static func mapArguments(paneDevice: String) -> [String] {
        [mapScript, "clients", "--pane-tty", paneDevice, "--json"]
    }

    private struct Answer: Decodable {
        struct Client: Decodable { var tty: String }
        var version: Int
        var pane_tty: String
        var clients: [Client]
    }

    /// The client ttys the map verified as showing the pane on `paneDevice`, from its JSON answer.
    /// Anything unexpected is no match.
    public static func clientDevices(showingPaneOn paneDevice: String, mapOutput: String?) -> [String] {
        guard let data = mapOutput?.data(using: .utf8), let answer = try? JSONDecoder().decode(Answer.self, from: data),
            answer.version == 1, answer.pane_tty == paneDevice
        else { return [] }
        let devices = answer.clients.map(\.tty)
        return devices.allSatisfy({ $0.hasPrefix("tty") && !$0.contains("/") }) ? devices : []
    }

    /// The client ttys showing the pane on `paneDevice`, asking the shared map.
    public static func clientDevices(showingPaneOn paneDevice: String) -> [String] {
        guard FileManager.default.fileExists(atPath: mapScript) else { return [] }
        return clientDevices(
            showingPaneOn: paneDevice, mapOutput: TerminalProcess.output(of: "/usr/bin/python3", mapArguments(paneDevice: paneDevice)))
    }

    static func deviceName(_ path: String) -> String {
        path.hasPrefix("/dev/") ? String(path.dropFirst(5)) : path
    }
}

/// Ghostty lists each window's terminals and their ttys through its scripting dictionary, which
/// tells apart two windows whose size fits the same terminal grid.
public enum GhosttyTerminals {
    /// The ttys of the terminals in windows titled exactly `title`, from a listing of lines
    /// `<window title>\t<tty>`.
    public static func devices(inWindowsTitled title: String, listing: String?) -> Set<String> {
        guard let listing else { return [] }
        var found: Set<String> = []
        for line in listing.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            if parts.count == 2, String(parts[0]) == title { found.insert(Tmux.deviceName(String(parts[1]))) }
        }
        return found
    }

    private static let script = """
        set out to ""
        tell application id "com.mitchellh.ghostty"
            repeat with w in windows
                set n to name of w
                repeat with t in terminals of w
                    set out to out & n & tab & (tty of t) & linefeed
                end repeat
            end repeat
        end tell
        return out
        """

    private static let kept = Expiring<String, String?>(lifetime: 2)

    /// The live listing, asked of Ghostty at most every two seconds. Nil when Ghostty cannot be asked.
    static func listing() -> String? {
        kept.value(for: "listing") { TerminalProcess.output(of: "/usr/bin/osascript", ["-e", script]) }
    }

    /// The ttys of Ghostty windows titled `title`, or nil when Ghostty cannot say.
    public static func devices(inWindowsTitled title: String) -> Set<String>? {
        guard let listing = listing() else { return nil }
        return devices(inWindowsTitled: title, listing: listing)
    }
}

enum TerminalProcess {
    /// A helper's standard output, or nil when it fails or takes longer than a second.
    static func output(of binary: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(1)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if process.isRunning {
            process.terminate()
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return process.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
    }
}
