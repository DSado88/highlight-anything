import Darwin
import Foundation

/// Which running processes have a file open under a folder. This is how a running agent
/// is tied to its session file when the agent keeps no registry of its own.
enum ProcessFiles {
    struct Holder: Equatable {
        var pid: pid_t
        var path: String
    }

    static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbsi_ppid)
    }

    static func holders(ofFilesUnder folder: String) -> [Holder] {
        // The kernel reports real paths, so a folder reached through a symlink must be resolved first.
        let directory =
            realpath(folder, nil).map { pointer -> String in
                defer { free(pointer) }
                return String(cString: pointer)
            } ?? folder
        // Match whole folder names: "sessions" must not take in "sessions-old".
        let under = directory.hasSuffix("/") ? directory : directory + "/"
        var count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard count > 0 else { return [] }
        let me = getuid()
        var found: [Holder] = []
        for pid in pids.prefix(Int(count)) where pid > 0 {
            // Only this user's processes can be inspected, and only those are of interest.
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.stride)
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size, info.pbsi_uid == me else { continue }
            let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard needed > 0 else { continue }
            var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / MemoryLayout<proc_fdinfo>.stride + 8)
            let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(descriptors.count * MemoryLayout<proc_fdinfo>.stride))
            guard used > 0 else { continue }
            for descriptor in descriptors.prefix(Int(used) / MemoryLayout<proc_fdinfo>.stride)
            where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                var vnode = vnode_fdinfowithpath()
                let vnodeSize = Int32(MemoryLayout<vnode_fdinfowithpath>.stride)
                guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDVNODEPATHINFO, &vnode, vnodeSize) == vnodeSize else { continue }
                let path = withUnsafePointer(to: &vnode.pvip.vip_path) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
                }
                if path.hasPrefix(under) { found.append(Holder(pid: pid, path: path)) }
            }
        }
        return found
    }
}

/// Finds Codex sessions (`~/.codex/sessions/…/rollout-*.jsonl`) and reads their messages.
public struct CodexSessionIndex: AgentSessionSource {
    public var home: URL

    public init(home: URL? = nil) {
        self.home = home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    public var titleIdentifiesWindow: Bool { false }
    public func resumeCommand(sessionID: String) -> String { "codex resume \(sessionID)" }
    private var sessionsDirectory: URL { home.appendingPathComponent("sessions") }

    /// The session's ID and folder, from the first line of its file.
    static func meta(of path: URL) -> (id: String, workingDirectory: String?)? {
        guard let handle = try? FileHandle(forReadingFrom: path) else { return nil }
        defer { try? handle.close() }
        // The first line can be long (it carries the base instructions), so read generously.
        var data = Data()
        while data.count < 4_000_000, let chunk = try? handle.read(upToCount: 262_144), !chunk.isEmpty {
            data.append(chunk)
            if chunk.contains(0x0A) { break }
        }
        let line = data.prefix(while: { $0 != 0x0A })
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
            let payload = object["payload"] as? [String: Any],
            let id = (payload["id"] ?? payload["session_id"]) as? String
        else { return nil }
        return (id, payload["cwd"] as? String)
    }

    private func title(for sessionID: String) -> String? {
        guard let data = try? Data(contentsOf: home.appendingPathComponent("session_index.jsonl")) else { return nil }
        for line in data.split(separator: 0x0A).reversed() {
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                object["id"] as? String == sessionID
            else { continue }
            return object["thread_name"] as? String
        }
        return nil
    }

    private static let liveLock = NSLock()
    nonisolated(unsafe) private static var liveCache: [String: (at: Date, holders: [ProcessFiles.Holder])] = [:]

    /// Running Codex processes and the session file each has open. Cached briefly, because
    /// painting asks several times a second.
    private func live() -> [ProcessFiles.Holder] {
        let key = sessionsDirectory.path
        Self.liveLock.lock()
        defer { Self.liveLock.unlock() }
        if let cached = Self.liveCache[key], Date().timeIntervalSince(cached.at) < 3 { return cached.holders }
        let holders = ProcessFiles.holders(ofFilesUnder: key).filter { $0.path.hasSuffix(".jsonl") }
        Self.liveCache[key] = (Date(), holders)
        return holders
    }

    public func livePID(sessionID: String) -> Int32? {
        // Several processes of one Codex can hold the file; the one attached to a terminal is wanted.
        let holders = live().filter { $0.path.contains(sessionID) }
        // The file may be held by a helper with no terminal of its own; the terminal belongs
        // to the process that started it, so look up the family tree.
        for holder in holders {
            var pid = holder.pid
            for _ in 0..<6 {
                if TerminalGrid.read(processID: pid) != nil { return pid }
                guard let parent = ProcessFiles.parent(of: pid), parent > 1 else { break }
                pid = parent
            }
        }
        return holders.first?.pid
    }

    public func candidates(workingDirectory: String?, recentDays: Double, recentLimit: Int) -> [ClaudeSessionCandidate] {
        var all: [ClaudeSessionCandidate] = []
        func add(_ path: URL, livePID: Int32?) {
            guard let meta = Self.meta(of: path), !all.contains(where: { $0.sessionID == meta.id }) else { return }
            all.append(
                ClaudeSessionCandidate(
                    sessionID: meta.id, path: path, workingDirectory: meta.workingDirectory, livePID: livePID,
                    title: title(for: meta.id)))
        }
        for holder in live() { add(URL(fileURLWithPath: holder.path), livePID: holder.pid) }
        guard let workingDirectory else { return all }
        // Recently used sessions for the same folder, in case the window shows one that has ended.
        let cutoff = Date().addingTimeInterval(-recentDays * 86_400)
        var recent: [(URL, Date)] = []
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        if let walker = FileManager.default.enumerator(at: sessionsDirectory, includingPropertiesForKeys: keys) {
            for case let file as URL in walker where file.pathExtension == "jsonl" {
                if let modified = (try? file.resourceValues(forKeys: Set(keys)))?.contentModificationDate, modified >= cutoff {
                    recent.append((file, modified))
                }
            }
        }
        var added = 0
        for (file, _) in recent.sorted(by: { $0.1 > $1.1 }) where added < recentLimit {
            guard let meta = Self.meta(of: file), ClaudeSessionIndex.samePath(meta.workingDirectory, workingDirectory) else { continue }
            let before = all.count
            add(file, livePID: nil)
            if all.count > before { added += 1 }
        }
        return all
    }

    public func candidates(workingDirectory: String?) -> [ClaudeSessionCandidate] {
        candidates(workingDirectory: workingDirectory, recentDays: 14, recentLimit: 8)
    }

    public func find(sessionID: String, workingDirectory: String?) -> URL? {
        guard let walker = FileManager.default.enumerator(at: sessionsDirectory, includingPropertiesForKeys: nil) else { return nil }
        for case let file as URL in walker where file.pathExtension == "jsonl" && file.lastPathComponent.contains(sessionID) {
            return file
        }
        return nil
    }

    /// Reads the user and assistant messages out of a Codex session file.
    public func read(_ path: URL) throws -> ClaudeTranscript {
        let data = try Data(contentsOf: path, options: .mappedIfSafe)
        let meta = Self.meta(of: path)
        var transcript = ClaudeTranscript(
            sessionID: meta?.id ?? path.deletingPathExtension().lastPathComponent, path: path,
            title: meta.flatMap { title(for: $0.id) }, workingDirectory: meta?.workingDirectory, sections: [])
        let wanted = Data(#""type":"message""#.utf8)
        var ordinal = 0
        for line in data.split(separator: 0x0A) {
            guard line.range(of: wanted) != nil,
                let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                object["type"] as? String == "response_item",
                let payload = object["payload"] as? [String: Any], payload["type"] as? String == "message",
                let role = payload["role"] as? String, role == "assistant" || role == "user",
                let content = payload["content"] as? [[String: Any]]
            else { continue }
            ordinal += 1
            let identifier = payload["id"] as? String ?? "message-\(ordinal)"
            for (index, block) in content.enumerated() {
                guard let kind = block["type"] as? String, kind == "output_text" || kind == "input_text",
                    let text = block["text"] as? String, !text.isEmpty
                else { continue }
                transcript.sections.append(
                    ClaudeMessageSection(
                        id: "\(identifier):\(index)", uuid: identifier, blockIndex: index, role: role,
                        timestamp: object["timestamp"] as? String, text: text))
            }
        }
        return transcript
    }
}
