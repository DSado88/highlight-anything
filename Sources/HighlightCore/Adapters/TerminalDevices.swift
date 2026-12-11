import Foundation

/// tmux: a program in a pane runs on the pane's own tty, while the terminal window shows the tty of
/// the tmux client attached to it. These tie one to the other.
public enum Tmux {
    /// The client ttys showing the pane whose tty is `paneDevice`, from a listing of
    /// `tmux list-clients -F '#{client_tty} #{pane_tty}'`.
    public static func clientDevices(showingPaneOn paneDevice: String, listing: String?) -> [String] {
        guard let listing else { return [] }
        return listing.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ").map { deviceName(String($0)) }
            return parts.count == 2 && parts[1] == paneDevice ? parts[0] : nil
        }
    }

    /// The client ttys showing the pane on `paneDevice`, asking the running tmux server, if any.
    public static func clientDevices(showingPaneOn paneDevice: String) -> [String] {
        clientDevices(showingPaneOn: paneDevice, listing: run(["list-clients", "-F", "#{client_tty} #{pane_tty}"]))
    }

    static func deviceName(_ path: String) -> String {
        path.hasPrefix("/dev/") ? String(path.dropFirst(5)) : path
    }

    private static let candidates = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]

    static func run(_ arguments: [String]) -> String? {
        guard let binary = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        return TerminalProcess.output(of: binary, arguments)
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
