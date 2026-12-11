import Foundation

/// One text block of one message in a Claude Code session file.
public struct ClaudeMessageSection: Sendable, Equatable {
    public var id: String
    public var uuid: String
    public var blockIndex: Int
    public var role: String
    public var timestamp: String?
    public var text: String
}

public struct ClaudeTranscript: Sendable {
    public var sessionID: String
    public var path: URL
    public var title: String?
    public var workingDirectory: String?
    public var sections: [ClaudeMessageSection]

    public var textSections: [TextSection] {
        sections.map { TextSection(id: $0.id, text: $0.text) }
    }

    /// Reads the user and assistant text out of a session's `.jsonl` file.
    public static func read(_ path: URL) throws -> ClaudeTranscript {
        let data = try Data(contentsOf: path, options: .mappedIfSafe)
        var transcript = ClaudeTranscript(
            sessionID: path.deletingPathExtension().lastPathComponent, path: path, title: nil,
            workingDirectory: nil, sections: [])
        var seen = Set<String>()
        // A name the user chose outranks a generated one, whichever was written last.
        var customTitle: String?
        var aiTitle: String?
        let wanted = [#""type":"user""#, #""type":"assistant""#, #""type":"ai-title""#, #""type":"custom-title""#]
            .map { Data($0.utf8) }
        for line in data.split(separator: 0x0A) {
            guard wanted.contains(where: { line.range(of: $0) != nil }),
                let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                let type = object["type"] as? String
            else { continue }
            if type == "ai-title" || type == "custom-title" {
                if let title = object["customTitle"] as? String {
                    customTitle = title
                } else if let title = object["aiTitle"] as? String {
                    aiTitle = title
                }
                continue
            }
            guard type == "user" || type == "assistant",
                object["isSidechain"] as? Bool != true, object["isMeta"] as? Bool != true,
                let uuid = object["uuid"] as? String, seen.insert(uuid).inserted,
                let message = object["message"] as? [String: Any]
            else { continue }
            if transcript.workingDirectory == nil { transcript.workingDirectory = object["cwd"] as? String }
            let timestamp = object["timestamp"] as? String
            var blocks: [(Int, String)] = []
            if let text = message["content"] as? String {
                blocks.append((0, text))
            } else if let content = message["content"] as? [[String: Any]] {
                for (index, block) in content.enumerated() where block["type"] as? String == "text" {
                    if let text = block["text"] as? String { blocks.append((index, text)) }
                }
            }
            for (index, text) in blocks where !text.isEmpty {
                transcript.sections.append(
                    ClaudeMessageSection(
                        id: "\(uuid):\(index)", uuid: uuid, blockIndex: index, role: type,
                        timestamp: timestamp, text: text))
            }
        }
        transcript.title = customTitle ?? aiTitle
        return transcript
    }

    /// The session's title, read from the end of the file without parsing all of it.
    private static let earlyNamesLock = NSLock()
    /// Per file: how far it has been scanned for names the user gave, and the last one found.
    nonisolated(unsafe) private static var earlyNames: [String: (scannedTo: UInt64, name: String?)] = [:]

    /// The last name the user gave the session anywhere in the file. The file is scanned once, then
    /// only what was added since, so a rename later pushed far back by output is still known.
    static func earlyCustomTitle(of path: URL) -> String? {
        earlyNamesLock.lock()
        var known = earlyNames[path.path] ?? (0, nil)
        earlyNamesLock.unlock()
        guard let handle = try? FileHandle(forReadingFrom: path) else { return known.name }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < known.scannedTo { known = (0, nil) }  // the file was replaced: start again
        if size > known.scannedTo {
            try? handle.seek(toOffset: known.scannedTo)
            let data = (try? handle.readToEnd()) ?? Data()
            // Only whole lines are scanned; a partly written last line waits for the next look.
            let complete = data.lastIndex(of: 0x0A).map { data[..<$0] } ?? Data()
            let marker = Data(#""type":"custom-title""#.utf8)
            for line in complete.split(separator: 0x0A) where line.range(of: marker) != nil {
                if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                    let title = object["customTitle"] as? String
                {
                    known.name = title
                }
            }
            known.scannedTo += UInt64(complete.count) + (complete.isEmpty ? 0 : 1)
        }
        earlyNamesLock.lock()
        earlyNames[path.path] = known
        if earlyNames.count > 512 { earlyNames = earlyNames.filter { $0.key == path.path } }
        earlyNamesLock.unlock()
        return known.name
    }

    public static func title(of path: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: path) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let window: UInt64 = 512 * 1024
        try? handle.seek(toOffset: size > window ? size - window : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        func last(_ marker: String) -> String? {
            for line in data.split(separator: 0x0A).reversed() where line.range(of: Data(marker.utf8)) != nil {
                if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                    let title = (object["customTitle"] ?? object["aiTitle"]) as? String
                {
                    return title
                }
            }
            return nil
        }
        // A name the user gave wins over a generated title, however far back it was given.
        if let named = last(#""type":"custom-title""#) { return named }
        if size > window, let named = earlyCustomTitle(of: path) { return named }
        return last(#""type":"ai-title""#)
    }
}

public struct ClaudeSessionCandidate: Sendable, Equatable {
    public var sessionID: String
    public var path: URL
    public var workingDirectory: String?
    public var livePID: Int32?
    public var title: String?
}

/// Finds the Claude Code sessions a terminal window could be showing.
public struct ClaudeSessionIndex: Sendable {
    public var home: URL

    public init(home: URL? = nil) {
        self.home = home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    }

    /// Claude Code's folder name for a project: every UTF-16 unit of the path that is not an ASCII
    /// letter or digit becomes "-", so a character outside the basic plane becomes "--".
    static func slug(_ directory: String) -> String {
        String(
            directory.utf16.map { unit -> Character in
                switch unit {
                case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return Character(Unicode.Scalar(unit)!)
                default: return "-"
                }
            })
    }

    static func samePath(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        func clean(_ path: String) -> String {
            var path = path
            if let url = URL(string: path), url.isFileURL { path = url.path }
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            return path.lowercased()
        }
        return clean(a) == clean(b)
    }

    private var projectDirectories: [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: home.appendingPathComponent("projects"), includingPropertiesForKeys: nil)) ?? []
    }

    private func sessionFile(_ sessionID: String, workingDirectory: String?) -> URL? {
        let name = "\(sessionID).jsonl"
        let projects = projectDirectories
        let preferred = workingDirectory.map { Self.slug($0).lowercased() }
        let ordered = projects.sorted { a, _ in a.lastPathComponent.lowercased() == preferred }
        for directory in ordered {
            let file = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: file.path) { return file }
        }
        return nil
    }

    /// Sessions running right now, as Claude Code registers them.
    public func liveSessions() -> [ClaudeSessionCandidate] {
        let directory = home.appendingPathComponent("sessions")
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var found: [ClaudeSessionCandidate] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let sessionID = object["sessionId"] as? String,
                let pid = (object["pid"] as? NSNumber)?.int32Value
            else { continue }
            guard kill(pid, 0) == 0 || errno == EPERM else { continue }
            // A chat resumed in a second terminal is registered by both processes: still one conversation.
            if found.contains(where: { $0.sessionID == sessionID }) { continue }
            let cwd = object["cwd"] as? String
            guard let path = sessionFile(sessionID, workingDirectory: cwd) else { continue }
            found.append(
                ClaudeSessionCandidate(
                    sessionID: sessionID, path: path, workingDirectory: cwd, livePID: pid,
                    title: ClaudeTranscript.title(of: path)))
        }
        return found
    }

    /// Live sessions plus recently used session files for the given folder.
    public func candidates(workingDirectory: String?, recentDays: Double = 14, recentLimit: Int = 8)
        -> [ClaudeSessionCandidate]
    {
        var all = liveSessions()
        guard let workingDirectory else { return all }
        var directoryPath = workingDirectory
        if let url = URL(string: workingDirectory), url.isFileURL { directoryPath = url.path }
        while directoryPath.count > 1, directoryPath.hasSuffix("/") { directoryPath.removeLast() }
        let slug = Self.slug(directoryPath).lowercased()
        let cutoff = Date().addingTimeInterval(-recentDays * 86_400)
        var recent: [(URL, Date)] = []
        for directory in projectDirectories where directory.lastPathComponent.lowercased() == slug {
            let files =
                (try? FileManager.default.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files where file.pathExtension == "jsonl" {
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, modified >= cutoff { recent.append((file, modified)) }
            }
        }
        for (file, _) in recent.sorted(by: { $0.1 > $1.1 }).prefix(recentLimit) {
            let sessionID = file.deletingPathExtension().lastPathComponent
            if all.contains(where: { $0.sessionID == sessionID }) { continue }
            // The folder name is lossy ("my.app" and "my-app" share it), so the file's own folder decides.
            let recorded = Self.workingDirectory(of: file)
            if let recorded, !Self.samePath(recorded, directoryPath) { continue }
            all.append(
                ClaudeSessionCandidate(
                    sessionID: sessionID, path: file, workingDirectory: recorded ?? directoryPath, livePID: nil,
                    title: ClaudeTranscript.title(of: file)))
        }
        return all
    }

    /// The folder a session ran in, from the first of its early lines that records one.
    static func workingDirectory(of path: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 1_048_576) else { return nil }
        let marker = Data(#""cwd":"#.utf8)
        for line in data.split(separator: 0x0A) where line.range(of: marker) != nil {
            if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                let cwd = object["cwd"] as? String
            {
                return cwd
            }
        }
        return nil
    }

    public func find(sessionID: String, workingDirectory: String?) -> URL? {
        sessionFile(sessionID, workingDirectory: workingDirectory)
    }

    /// The process running a session, read from the small registry files only.
    public func livePID(sessionID: String) -> Int32? {
        let directory = home.appendingPathComponent("sessions")
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                object["sessionId"] as? String == sessionID,
                let pid = (object["pid"] as? NSNumber)?.int32Value,
                kill(pid, 0) == 0 || errno == EPERM
            else { continue }
            return pid
        }
        return nil
    }
}
