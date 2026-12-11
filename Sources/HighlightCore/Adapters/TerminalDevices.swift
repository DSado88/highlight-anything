import AppKit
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
        struct Client: Decodable {
            var tty: String
            /// True only when the pane is the sole pane of the client's window, or is zoomed: the client's
            /// screen then shows nothing but this pane. Anything but a strict true is no proof.
            var fullWindow: Bool
            enum CodingKeys: String, CodingKey { case tty, fullWindow = "full_window" }
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                tty = try container.decode(String.self, forKey: .tty)
                fullWindow = (try? container.decode(Bool.self, forKey: .fullWindow)) ?? false
            }
        }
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
        let devices = answer.clients.filter(\.fullWindow).map(\.tty)
        return devices.allSatisfy({ $0.hasPrefix("tty") && !$0.contains("/") }) ? devices : []
    }

    /// The client ttys showing the pane on `paneDevice`, asking the shared map.
    public static func clientDevices(showingPaneOn paneDevice: String) -> [String] {
        guard FileManager.default.fileExists(atPath: mapScript) else { return [] }
        return clientDevices(
            showingPaneOn: paneDevice,
            mapOutput: TerminalProcess.output(of: "/usr/bin/python3", mapArguments(paneDevice: paneDevice), timeout: 0.4))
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
                set out to out & (name of w) & tab & (tty of focused terminal of selected tab of w) & linefeed
            end repeat
        end tell
        return out
        """

    /// The live listing, asked of Ghostty at most every two seconds. Nil when Ghostty cannot be asked,
    /// including before the person has allowed it: painting never waits on a permission prompt.
    static func listing() -> String? {
        guard Automation.allowed(bundleID: "com.mitchellh.ghostty") else { return nil }
        // Never kept: which tab a window has selected changes at any moment.
        return TerminalProcess.output(of: "/usr/bin/osascript", ["-e", script], timeout: 0.4)
    }

    /// The ttys of Ghostty windows titled `title`, or nil when Ghostty cannot say.
    public static func devices(inWindowsTitled title: String) -> Set<String>? {
        guard let listing = listing() else { return nil }
        return devices(inWindowsTitled: title, listing: listing)
    }
}

enum TerminalProcess {
    /// A helper's standard output, or nil when it fails, writes more than `limit` bytes, or has not
    /// finished, output closed, within `timeout` seconds. Output is read while the helper runs.
    static func output(of binary: String, _ arguments: [String], timeout: TimeInterval = 1, limit: Int = 4 << 20) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let collected = Collected()
        let closed = DispatchSemaphore(value: 0)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                closed.signal()
            } else {
                collected.append(chunk, limit: limit)
            }
        }
        do { try process.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        let deadline = DispatchTime.now() + timeout
        // Both the output closing and the helper exiting must happen by the one deadline.
        var finished = closed.wait(timeout: deadline) == .success
        while finished && process.isRunning {
            if DispatchTime.now() >= deadline { finished = false } else { Thread.sleep(forTimeInterval: 0.005) }
        }
        if !finished || process.isRunning {
            pipe.fileHandleForReading.readabilityHandler = nil
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { if process.isRunning { kill(pid, SIGKILL) } }
            return nil
        }
        guard process.terminationStatus == 0, let data = collected.data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        private var overflowed = false
        func append(_ chunk: Data, limit: Int) {
            lock.lock()
            defer { lock.unlock() }
            if buffer.count + chunk.count > limit { overflowed = true } else { buffer.append(chunk) }
        }
        var data: Data? { lock.lock(); defer { lock.unlock() }; return overflowed ? nil : buffer }
    }
}

/// Whether this app may send Apple Events to another, asked without ever showing a prompt.
enum Automation {
    static func allowed(bundleID: String) -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let descriptor = target.aeDesc else { return false }
        return AEDeterminePermissionToAutomateTarget(descriptor, typeWildCard, typeWildCard, false) == noErr
    }
}

/// Answers worked out in the background: asking returns what was last learned at once, and starts
/// learning it again when that is older than `lifetime`. Nil until something has been learned.
final class BackgroundAnswers: @unchecked Sendable {
    let lifetime: TimeInterval
    private let lock = NSLock()
    private var learned: [String: (at: Date, value: [String])] = [:]
    private var asking: Set<String> = []
    private let queue = DispatchQueue(label: "HighlightCore.BackgroundAnswers", qos: .utility)

    init(lifetime: TimeInterval) { self.lifetime = lifetime }

    func value(for key: String, make: @escaping @Sendable () -> [String]) -> [String]? {
        lock.lock()
        let known = learned[key]
        let due = (known.map { Date().timeIntervalSince($0.at) >= lifetime } ?? true) && !asking.contains(key)
        if due { asking.insert(key) }
        lock.unlock()
        if due {
            queue.async { [self] in
                let value = make()
                lock.lock()
                learned[key] = (Date(), value)
                asking.remove(key)
                if learned.count > 64 { learned = learned.filter { $0.key == key } }
                lock.unlock()
            }
        }
        return known?.value
    }
}
