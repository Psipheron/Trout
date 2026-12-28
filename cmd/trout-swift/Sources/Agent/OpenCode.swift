import Darwin
import Foundation

// MARK: - Records

struct OpenCodeRecord: Codable, Identifiable, Equatable {
    var id: String
    var kind: String          // user | text | tool | error
    var at: Date = Date()
    var text: String?
    var tool: String?
    var title: String?
    var status: String?
    var input: String?
    var output: String?
    var diff: String?

    enum CodingKeys: String, CodingKey {
        case id, kind, at, text, tool, title, status, input, output, diff
    }

    init(id: String = UUID().uuidString, kind: String, at: Date = Date(), text: String? = nil,
         tool: String? = nil, title: String? = nil, status: String? = nil,
         input: String? = nil, output: String? = nil, diff: String? = nil) {
        self.id = id
        self.kind = kind
        self.at = at
        self.text = text
        self.tool = tool
        self.title = title
        self.status = status
        self.input = input
        self.output = output
        self.diff = diff
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeString(.id)
        kind = c.decodeString(.kind)
        at = c.decodeDate(.at)
        text = try? c.decodeIfPresent(String.self, forKey: .text)
        tool = try? c.decodeIfPresent(String.self, forKey: .tool)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        status = try? c.decodeIfPresent(String.self, forKey: .status)
        input = try? c.decodeIfPresent(String.self, forKey: .input)
        output = try? c.decodeIfPresent(String.self, forKey: .output)
        diff = try? c.decodeIfPresent(String.self, forKey: .diff)
    }
}

/// Structured timeline for an OpenCode coding session, stored per task so the
/// native GUI can render opencode's JSON event stream as polished cards.
enum OpenCodeStore {
    static var dir: URL {
        let d = Paths.dataPath("opencode")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func file(for taskID: String) -> URL {
        let safe = taskID.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? String($0) : "_" }.joined()
        return dir.appendingPathComponent(safe + ".json")
    }

    static func sessionID(for taskID: String) -> String {
        let safe = taskID.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
        return "ses_trout_" + safe
    }

    static func load(taskID: String) -> [OpenCodeRecord] {
        guard let data = try? Data(contentsOf: file(for: taskID)) else { return [] }
        return (try? makeJSONDecoder().decode([OpenCodeRecord].self, from: data)) ?? []
    }

    static func upsert(taskID: String, record: OpenCodeRecord) {
        Paths.withFileLock(Paths.dataPath("opencode.lock")) {
            var list = load(taskID: taskID)
            if let idx = list.firstIndex(where: { $0.id == record.id }) {
                list[idx] = record
            } else {
                list.append(record)
            }
            if list.count > 800 { list = Array(list.suffix(800)) }
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            enc.dateEncodingStrategy = .custom { date, encoder in
                var c = encoder.singleValueContainer()
                try c.encode(TroutDate.string(date))
            }
            guard let data = try? enc.encode(list) else { return }
            try? Paths.atomicWrite(data, to: file(for: taskID), permissions: 0o600)
        }
    }

    static func clear(taskID: String) {
        try? FileManager.default.removeItem(at: file(for: taskID))
    }

    static func modificationDate(taskID: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file(for: taskID).path))?[.modificationDate] as? Date
    }
}

// MARK: - Runner

enum OpenCodeRunner {
    struct RunResult {
        var text: String = ""
        var files: [String] = []
        var error: String?
        var sessionID: String
        var cancelled: Bool = false
    }

    // MARK: Active process registry (for Ctrl-C / Stop)

    private static let procLock = NSLock()
    private static var activeProcs: [String: Process] = [:]
    private static var cancelledTasks = Set<String>()

    static func isActive(_ taskID: String) -> Bool {
        procLock.lock()
        defer { procLock.unlock() }
        return activeProcs[taskID] != nil
    }

    /// Returns true if an OpenCode process was running and termination began.
    @discardableResult
    static func cancel(taskID: String) -> Bool {
        procLock.lock()
        let proc = activeProcs[taskID]
        if proc != nil { cancelledTasks.insert(taskID) }
        procLock.unlock()
        guard let proc else { return false }
        terminate(proc)
        return true
    }

    private static func register(taskID: String, process: Process) -> Bool {
        procLock.lock()
        activeProcs[taskID] = process
        let alreadyCancelled = cancelledTasks.contains(taskID)
        procLock.unlock()
        return alreadyCancelled
    }

    private static func finish(taskID: String) -> Bool {
        procLock.lock()
        activeProcs.removeValue(forKey: taskID)
        let wasCancelled = cancelledTasks.remove(taskID) != nil
        procLock.unlock()
        return wasCancelled
    }

    private static func terminate(_ proc: Process) {
        let pid = proc.processIdentifier
        guard pid > 0 else { return }
        // We put the child in its own process group after launch, so signal
        // both the process group (opencode + its serve child) and the pid.
        _ = kill(-pid, SIGINT)
        _ = kill(pid, SIGINT)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1.2) {
            if kill(pid, 0) == 0 {
                _ = kill(-pid, SIGTERM)
                _ = kill(pid, SIGTERM)
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1.0) {
                if kill(pid, 0) == 0 {
                    _ = kill(-pid, SIGKILL)
                    _ = kill(pid, SIGKILL)
                }
            }
        }
    }

    static func findBinary(custom: String = "") -> String? {
        let fm = FileManager.default
        func check(_ path: String) -> String? {
            let p = (path as NSString).expandingTildeInPath
            return fm.isExecutableFile(atPath: p) ? p : nil
        }
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let found = check(trimmed) { return found }
        if let env = ProcessInfo.processInfo.environment["TROUT_OPENCODE_BIN"]?.trimmingCharacters(in: .whitespaces),
           !env.isEmpty, let found = check(env) { return found }
        for candidate in ["/opt/homebrew/bin/opencode", "/usr/local/bin/opencode",
                          "~/.opencode/bin/opencode", "~/bin/opencode", "~/.local/bin/opencode"] {
            if let found = check(candidate) { return found }
        }
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in pathEnv.split(separator: ":") {
            let candidate = String(dir) + "/opencode"
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    private static func prettyJSON(_ value: Any) -> String {
        if let s = value as? String { return s }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "\(value)"
    }

    private static func truncate(_ s: String, _ max: Int) -> String {
        if s.count <= max { return s }
        return String(s.prefix(max - 1)) + "…"
    }

    /// Runs `opencode run --format json ...` in the project directory, translating
    /// each JSON event into a persisted OpenCodeRecord and live activity text.
    static func run(binary: String, taskID: String, taskTitle: String, prompt: String,
                    project: String, worktree: WorktreeInfo? = nil, sessionID: String, config: Config,
                    onActivity: @escaping (String) -> Void) async -> RunResult {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: project, isDirectory: &isDir) || !isDir.boolValue {
            try? fm.createDirectory(atPath: project, withIntermediateDirectories: true)
        }
        guard fm.fileExists(atPath: project, isDirectory: &isDir), isDir.boolValue else {
            return RunResult(error: "project directory not found: \(project)", sessionID: sessionID)
        }

        var args = ["run", "--standalone", "--format", "json", "--auto", "--session", sessionID,
                    "--title", truncate(taskTitle, 80)]
        let modelOverride = config.opencodeModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !modelOverride.isEmpty {
            args.append(contentsOf: ["--model", modelOverride])
        }
        args.append(prompt)

        var mxcConfigURL: URL?
        let proc = Process()
        var runCwd = project
        if let worktree, config.worktreeEnabled,
           let mxc = GitWorktreeManager.mxcPath(custom: config.mxcBinary),
           let cfgURL = GitWorktreeManager.writeMXCConfig(taskID: taskID, command: [binary] + args, worktree: worktree) {
            mxcConfigURL = cfgURL
            proc.executableURL = URL(fileURLWithPath: mxc)
            proc.arguments = [cfgURL.path]
            runCwd = worktree.path
        } else {
            proc.executableURL = URL(fileURLWithPath: binary)
            proc.arguments = args
        }
        proc.currentDirectoryURL = URL(fileURLWithPath: runCwd)
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = env["TERM"] ?? "xterm-256color"
        env["NO_COLOR"] = "1"
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        proc.standardInput = FileHandle.nullDevice

        return await withCheckedContinuation { continuation in
            let parseQueue = DispatchQueue(label: "trout.opencode.parse.\(taskID)")
            let lock = NSLock()
            var stdoutBuffer = ""
            var stderrText = ""
            var textOrder: [String] = []
            var textMap: [String: String] = [:]
            var files: [String] = []
            var errors: [String] = []
            var toolCount = 0
            var lastDiff: String?
            let resolvedProject = URL(fileURLWithPath: project).resolvingSymlinksInPath().path

            func relativize(_ raw: String) -> String {
                guard raw.hasPrefix("/") else { return raw }
                let resolved = URL(fileURLWithPath: raw).resolvingSymlinksInPath().path
                for base in [resolvedProject, project] where resolved.hasPrefix(base + "/") {
                    return String(resolved.dropFirst(base.count + 1))
                }
                return raw
            }

            func extractFiles(toolName: String, input: [String: Any]) {
                let lower = toolName.lowercased()
                guard ["write", "edit", "patch", "apply_patch", "write_file", "edit_file", "multiedit"].contains(lower) else { return }
                let keys = ["path", "filePath", "file_path", "file"]
                for key in keys {
                    if let p = input[key] as? String, !p.isEmpty {
                        let normalized = relativize(p)
                        if !files.contains(normalized) { files.append(normalized) }
                    }
                }
            }

            func parseLine(_ line: String) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.hasPrefix("{") else { return }
                guard let data = trimmed.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                let type = obj["type"] as? String ?? ""
                let part = obj["part"] as? [String: Any] ?? [:]
                switch type {
                case "text":
                    if let text = part["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let id = (part["id"] as? String) ?? UUID().uuidString
                        if textMap[id] == nil { textOrder.append(id) }
                        textMap[id] = text
                        OpenCodeStore.upsert(taskID: taskID, record: OpenCodeRecord(
                            id: id, kind: "text", text: text))
                        onActivity("OpenCode is replying…")
                    }
                case "tool", "tool_use", "tool_use_start", "tool_use_done":
                    let state = part["state"] as? [String: Any] ?? [:]
                    let tool = (part["tool"] as? String) ?? (state["tool"] as? String) ?? "tool"
                    let id = (part["id"] as? String) ?? (part["callID"] as? String) ?? UUID().uuidString
                    let status = (state["status"] as? String) ?? "completed"
                    let inputObj = state["input"] as? [String: Any] ?? [:]
                    let inputString = inputObj.isEmpty ? nil : prettyJSON(inputObj)
                    let output: String?
                    if let s = state["output"] as? String {
                        output = s
                    } else if let v = state["output"] {
                        output = prettyJSON(v)
                    } else {
                        output = nil
                    }
                    var title = state["title"] as? String
                    if title == nil || title == tool {
                        if let p = inputObj["path"] as? String { title = p }
                        else if let c = inputObj["command"] as? String { title = c }
                        else if let pat = inputObj["pattern"] as? String { title = pat }
                    }
                    if let t = title, t.hasPrefix("/") { title = relativize(t) }
                    let metadata = state["metadata"] as? [String: Any] ?? [:]
                    var diff = metadata["diff"] as? String
                    if diff == nil { diff = findDiff(in: metadata) }
                    if let diff, !diff.isEmpty { lastDiff = diff } else if status == "completed" { /* keep per tool */ }
                    extractFiles(toolName: tool, input: inputObj)
                    toolCount += 1
                    let inputForRecord = inputString
                    let record = OpenCodeRecord(id: id, kind: "tool", tool: tool, title: title,
                                                status: status, input: inputForRecord, output: output, diff: diff)
                    OpenCodeStore.upsert(taskID: taskID, record: record)
                    let hint = title ?? tool
                    onActivity("OpenCode · \(tool) \(truncate(hint, 42))")
                case "error":
                    var msg = "OpenCode returned an error"
                    if let err = obj["error"] as? [String: Any], let m = err["message"] as? String {
                        msg = m
                    } else if let m = obj["message"] as? String {
                        msg = m
                    }
                    errors.append(msg)
                    OpenCodeStore.upsert(taskID: taskID, record: OpenCodeRecord(
                        id: "error-\(errors.count)", kind: "error", text: msg))
                    onActivity("OpenCode error")
                case "step_start":
                    onActivity("OpenCode is thinking…")
                case "step_finish":
                    onActivity("OpenCode is finishing…")
                default:
                    break
                }
            }

            func findDiff(in dict: [String: Any]) -> String? {
                for (k, v) in dict {
                    let lower = k.lowercased()
                    if lower.contains("diff") || lower.contains("patch"), let s = v as? String, !s.isEmpty {
                        return s
                    }
                    if let nested = v as? [String: Any], let found = findDiff(in: nested) { return found }
                }
                return nil
            }

            func processStdoutChunk(_ data: Data) {
                guard !data.isEmpty else { return }
                stdoutBuffer += String(decoding: data, as: UTF8.self)
                while let idx = stdoutBuffer.firstIndex(of: "\n") {
                    let line = String(stdoutBuffer[..<idx])
                    stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...idx)
                    parseLine(line)
                }
            }

            do {
                try proc.run()
            } catch {
                if let mxcConfigURL { try? FileManager.default.removeItem(at: mxcConfigURL) }
                continuation.resume(returning: RunResult(error: "Could not run opencode: \(error.localizedDescription)",
                                                          sessionID: sessionID))
                return
            }
            // Isolate opencode (and the `serve --stdio` child it spawns) in its
            // own process group so Stop/Ctrl-C can signal the whole tree.
            _ = setpgid(proc.processIdentifier, proc.processIdentifier)
            if OpenCodeRunner.register(taskID: taskID, process: proc) {
                OpenCodeRunner.terminate(proc)
            }

            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                while true {
                    let data = outPipe.fileHandleForReading.availableData
                    if data.isEmpty { break }
                    parseQueue.async { processStdoutChunk(data) }
                }
                group.leave()
            }
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                while true {
                    let data = errPipe.fileHandleForReading.availableData
                    if data.isEmpty { break }
                    let chunk = String(decoding: data, as: UTF8.self)
                    parseQueue.async { stderrText += chunk }
                }
                group.leave()
            }

            group.notify(queue: .global(qos: .userInitiated)) {
                proc.waitUntilExit()
                parseQueue.sync {
                    if !stdoutBuffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        parseLine(stdoutBuffer)
                    }
                    let status = proc.terminationStatus
                    let combinedText = textOrder.compactMap { textMap[$0] }
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n\n")
                    var finalError: String? = errors.last
                    if status != 0 && finalError == nil {
                        let tail = stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
                        finalError = tail.isEmpty ? "opencode exited with status \(status)" : String(tail.suffix(600))
                    }
                    if finalError == nil && combinedText.isEmpty && toolCount == 0 {
                        let tail = stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !tail.isEmpty { finalError = String(tail.suffix(600)) }
                    }
                    _ = lastDiff
                    let wasCancelled = OpenCodeRunner.finish(taskID: taskID)
                    if let mxcConfigURL { try? FileManager.default.removeItem(at: mxcConfigURL) }
                    continuation.resume(returning: RunResult(text: combinedText, files: files,
                                                              error: wasCancelled ? nil : finalError,
                                                              sessionID: sessionID,
                                                              cancelled: wasCancelled))
                }
            }
        }
    }
}
