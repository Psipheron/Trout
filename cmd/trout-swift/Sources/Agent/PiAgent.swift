import Darwin
import Foundation

/// Runs the Pi coding agent CLI (`pi --mode json`) inside a task's project or
/// worktree and translates its JSONL event stream into the shared coding
/// timeline (OpenCodeRecord / OpenCodeStore) used by the task detail UI.
///
/// Pi's own resources are deliberately left enabled: global `~/.pi/agent`
/// extensions, skills, prompt templates and `AGENTS.md`, plus project-local
/// `.pi/` resources when the project is trusted via `--approve`. A task prompt
/// beginning with `/` is passed straight through so Pi can execute custom
/// extension commands, `/skill:name` commands, and prompt templates.
enum PiRunner {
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
        if let env = ProcessInfo.processInfo.environment["TROUT_PI_BIN"]?.trimmingCharacters(in: .whitespaces),
           !env.isEmpty, let found = check(env) { return found }

        let home = fm.homeDirectoryForCurrentUser.path
        let direct = [
            "/opt/homebrew/bin/pi", "/usr/local/bin/pi", "/usr/bin/pi",
            home + "/.local/bin/pi", home + "/.npm-global/bin/pi", home + "/.npm/bin/pi",
            home + "/.volta/bin/pi", home + "/.bun/bin/pi", home + "/bin/pi",
            home + "/Library/pnpm/pi", home + "/.local/share/pnpm/pi",
            home + "/.nix-profile/bin/pi", "/run/current-system/sw/bin/pi",
        ]
        for candidate in direct {
            if let found = check(candidate) { return found }
        }

        // Node version managers install npm-global binaries under versioned
        // directories that are usually only on an interactive shell's PATH.
        let versionRoots: [(root: String, suffix: String)] = [
            (home + "/.nvm/versions/node", "bin/pi"),
            (home + "/.fnm/node-versions", "installation/bin/pi"),
            (home + "/Library/Application Support/fnm/node-versions", "installation/bin/pi"),
            (home + "/.local/share/mise/installs/node", "bin/pi"),
            (home + "/.asdf/installs/nodejs", "bin/pi"),
            (home + "/.local/share/asdf/installs/nodejs", "bin/pi"),
        ]
        for (root, suffix) in versionRoots {
            if let entries = try? fm.contentsOfDirectory(atPath: root) {
                for entry in entries.sorted(by: >) {
                    if let found = check(root + "/" + entry + "/" + suffix) { return found }
                }
            }
        }

        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in pathEnv.split(separator: ":") {
            let candidate = String(dir) + "/pi"
            if let found = check(candidate) { return found }
        }

        // GUI apps launched from Finder get a minimal PATH. Ask the user's
        // login/interactive shell (which loads nvm, volta, mise, etc.) where
        // `pi` lives, mirroring `which pi`.
        for shell in ["/bin/zsh", "/bin/bash"] {
            if let found = lookupInShell(shell) { return found }
        }
        return nil
    }

    private static func lookupInShell(_ shell: String) -> String? {
        guard FileManager.default.isExecutableFile(atPath: shell) else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: shell)
        proc.arguments = ["-ilc", "command -v pi"]
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "dumb"
        env["DISABLE_AUTO_UPDATE"] = "true"
        proc.environment = env
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice
        do { try proc.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(2.5)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if proc.isRunning {
            proc.terminate()
            return nil
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let text = String(decoding: data, as: UTF8.self)
        let fm = FileManager.default
        for raw in text.split(separator: "\n").reversed() {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasSuffix("/pi"), line.hasPrefix("/") else { continue }
            if fm.isExecutableFile(atPath: line) { return line }
        }
        return nil
    }

    static func sessionID(for taskID: String) -> String {
        let safe = taskID.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
        return "trout-" + (safe.isEmpty ? "task" : safe)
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

    /// Quote-aware splitting for optional extra CLI args configured in Settings.
    static func splitArgs(_ raw: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var quote: Character?
        var escaping = false
        var hasToken = false
        for ch in raw {
            if escaping {
                cur.append(ch)
                escaping = false
                hasToken = true
                continue
            }
            if ch == "\\", quote != "'" {
                escaping = true
                hasToken = true
                continue
            }
            if let q = quote {
                if ch == q { quote = nil } else { cur.append(ch) }
                hasToken = true
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                hasToken = true
                continue
            }
            if ch.isWhitespace {
                if hasToken {
                    out.append(cur)
                    cur = ""
                    hasToken = false
                }
            } else {
                cur.append(ch)
                hasToken = true
            }
        }
        if hasToken { out.append(cur) }
        return out
    }

    private static func findDiff(in dict: [String: Any]) -> String? {
        for (k, v) in dict {
            let lower = k.lowercased()
            if (lower.contains("diff") || lower.contains("patch")),
               let s = v as? String, !s.isEmpty {
                return s
            }
            if let nested = v as? [String: Any], let found = findDiff(in: nested) { return found }
        }
        return nil
    }

    private static func resultText(_ value: Any?) -> String {
        guard let value else { return "" }
        if let s = value as? String { return s }
        if let dict = value as? [String: Any] {
            if let content = dict["content"] as? [[String: Any]] {
                var parts: [String] = []
                for item in content {
                    if let t = item["text"] as? String, !t.isEmpty { parts.append(t) }
                    else if let t = item["content"] as? String, !t.isEmpty { parts.append(t) }
                }
                if !parts.isEmpty { return parts.joined(separator: "\n") }
            }
            if let text = dict["text"] as? String { return text }
            if let output = dict["output"] as? String { return output }
            return prettyJSON(dict)
        }
        if let arr = value as? [Any] {
            var parts: [String] = []
            for item in arr {
                let t = resultText(item)
                if !t.isEmpty { parts.append(t) }
            }
            if !parts.isEmpty { return parts.joined(separator: "\n") }
        }
        return prettyJSON(value)
    }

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

        var args = ["--mode", "json", "--approve", "--session-id", sessionID,
                    "--name", truncate(taskTitle, 80)]
        let modelOverride = config.piModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !modelOverride.isEmpty {
            args.append(contentsOf: ["--model", modelOverride])
        }
        let extra = splitArgs(config.piArgs)
        if !extra.isEmpty { args.append(contentsOf: extra) }
        // `--` stops option parsing so prompts beginning with `-` or `/` are
        // treated as the initial prompt (slash commands are expanded by Pi).
        args.append(contentsOf: ["--", prompt])

        let proc = Process()
        let runCwd = (worktree != nil && config.worktreeEnabled) ? worktree!.path : project
        proc.executableURL = URL(fileURLWithPath: binary)
        proc.arguments = args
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
            let parseQueue = DispatchQueue(label: "trout.pi.parse.\(taskID)")
            var stdoutBuffer = ""
            var stderrText = ""
            var files: [String] = []
            var errors: [String] = []
            var lastAssistantText = ""
            var lastStopReason = ""
            var toolCount = 0
            var messageSeq = 0
            var textRecordedForMessage = false
            var toolRecords: [String: OpenCodeRecord] = [:]
            var lastPartialWrite: [String: Date] = [:]
            var compactionSeq = 0
            let resolvedProject = URL(fileURLWithPath: project).resolvingSymlinksInPath().path
            let resolvedCwd = URL(fileURLWithPath: runCwd).resolvingSymlinksInPath().path

            func relativize(_ raw: String) -> String {
                guard raw.hasPrefix("/") else { return raw }
                let resolved = URL(fileURLWithPath: raw).resolvingSymlinksInPath().path
                for base in [resolvedProject, resolvedCwd, project, runCwd] where resolved.hasPrefix(base + "/") {
                    return String(resolved.dropFirst(base.count + 1))
                }
                return raw
            }

            func titleFor(tool: String, args: [String: Any]) -> String? {
                for key in ["path", "file_path", "filePath", "file", "command", "pattern", "query", "url"] {
                    if let s = args[key] as? String, !s.isEmpty {
                        return relativize(s)
                    }
                }
                return nil
            }

            func extractFiles(toolName: String, args: [String: Any]) {
                let lower = toolName.lowercased()
                guard ["write", "edit", "multi_edit", "multiedit", "patch", "apply_patch", "write_file", "edit_file"].contains(lower) else { return }
                for key in ["path", "file_path", "filePath", "file"] {
                    if let p = args[key] as? String, !p.isEmpty {
                        let normalized = relativize(p)
                        if !files.contains(normalized) { files.append(normalized) }
                    }
                }
            }

            func extractAssistantText(_ message: [String: Any]) -> String {
                guard let content = message["content"] as? [Any] else {
                    if let text = message["content"] as? String { return text }
                    return ""
                }
                var parts: [String] = []
                for item in content {
                    guard let block = item as? [String: Any] else {
                        if let s = item as? String, !s.isEmpty { parts.append(s) }
                        continue
                    }
                    let type = block["type"] as? String ?? ""
                    if type == "text", let t = block["text"] as? String,
                       !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        parts.append(t)
                    }
                }
                return parts.joined(separator: "\n\n")
            }

            func parseLine(_ rawLine: String) {
                var line = rawLine
                if line.hasSuffix("\r") { line.removeLast() }
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.hasPrefix("{") else { return }
                guard let data = trimmed.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                let type = obj["type"] as? String ?? ""
                switch type {
                case "session":
                    onActivity("Pi session ready")
                case "agent_start":
                    onActivity("Pi is working…")
                case "turn_start":
                    onActivity("Pi is thinking…")
                case "message_start":
                    if let message = obj["message"] as? [String: Any],
                       (message["role"] as? String) == "assistant" {
                        messageSeq += 1
                        textRecordedForMessage = false
                    }
                case "message_update":
                    let ev = obj["assistantMessageEvent"] as? [String: Any] ?? [:]
                    let evType = ev["type"] as? String ?? ""
                    switch evType {
                    case "text_delta", "text_start":
                        onActivity("Pi is replying…")
                    case "thinking_delta", "thinking_start":
                        onActivity("Pi is thinking…")
                    case "text_end":
                        let idx = (ev["contentIndex"] as? NSNumber)?.intValue ?? 0
                        if let text = ev["content"] as? String,
                           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            let id = "pi-\(messageSeq)-text-\(idx)"
                            textRecordedForMessage = true
                            OpenCodeStore.upsert(taskID: taskID, record: OpenCodeRecord(
                                id: id, kind: "text", text: text))
                        }
                    case "error":
                        if let err = ev["error"] as? String, !err.isEmpty { errors.append(err) }
                        else if let reason = ev["reason"] as? String, !reason.isEmpty { errors.append(reason) }
                    default:
                        break
                    }
                case "message_end":
                    guard let message = obj["message"] as? [String: Any],
                          (message["role"] as? String) == "assistant" else { break }
                    let combined = extractAssistantText(message)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let stop = message["stopReason"] as? String ?? ""
                    if !stop.isEmpty { lastStopReason = stop }
                    if !combined.isEmpty {
                        lastAssistantText = combined
                        if !textRecordedForMessage {
                            let id = "pi-\(messageSeq)-final"
                            textRecordedForMessage = true
                            OpenCodeStore.upsert(taskID: taskID, record: OpenCodeRecord(
                                id: id, kind: "text", text: combined))
                        }
                        onActivity("Pi is replying…")
                    }
                    if stop == "error" || stop == "aborted" {
                        if let msg = message["errorMessage"] as? String, !msg.isEmpty {
                            errors.append(msg)
                        }
                    }
                case "tool_execution_start":
                    let id = obj["toolCallId"] as? String ?? UUID().uuidString
                    let tool = obj["toolName"] as? String ?? "tool"
                    let inputObj = obj["args"] as? [String: Any] ?? [:]
                    let inputString = inputObj.isEmpty ? nil : prettyJSON(inputObj)
                    let title = titleFor(tool: tool, args: inputObj)
                    extractFiles(toolName: tool, args: inputObj)
                    let record = OpenCodeRecord(id: id, kind: "tool", tool: tool, title: title,
                                                status: "running", input: inputString, output: nil)
                    toolRecords[id] = record
                    OpenCodeStore.upsert(taskID: taskID, record: record)
                    let hint = title ?? tool
                    onActivity("Pi · \(tool) \(truncate(hint, 42))")
                case "tool_execution_update":
                    let id = obj["toolCallId"] as? String ?? ""
                    let partial = resultText(obj["partialResult"])
                    if var rec = toolRecords[id], !partial.isEmpty {
                        let now = Date()
                        if let last = lastPartialWrite[id], now.timeIntervalSince(last) < 0.5 { break }
                        lastPartialWrite[id] = now
                        rec.output = truncate(partial, 24000)
                        toolRecords[id] = rec
                        OpenCodeStore.upsert(taskID: taskID, record: rec)
                    }
                case "tool_execution_end":
                    let id = obj["toolCallId"] as? String ?? UUID().uuidString
                    let tool = obj["toolName"] as? String ?? toolRecords[id]?.tool ?? "tool"
                    let isError = (obj["isError"] as? Bool) ?? false
                    var rec = toolRecords[id] ?? OpenCodeRecord(id: id, kind: "tool", tool: tool,
                                                                title: titleFor(tool: tool, args: obj["args"] as? [String: Any] ?? [:]))
                    let result = obj["result"]
                    var output = resultText(result)
                    if let dict = result as? [String: Any],
                       let details = dict["details"] as? [String: Any],
                       let diff = findDiff(in: details), !diff.isEmpty {
                        rec.diff = diff
                    } else if let dict = result as? [String: Any],
                              let diff = findDiff(in: dict), !diff.isEmpty {
                        rec.diff = diff
                    }
                    if output.count > 24000 {
                        output = truncate(output, 24000)
                    }
                    rec.output = output
                    rec.status = isError ? "error" : "completed"
                    toolRecords[id] = rec
                    OpenCodeStore.upsert(taskID: taskID, record: rec)
                    toolCount += 1
                    let hint = rec.title ?? tool
                    onActivity("Pi · \(tool) \(truncate(hint, 42))")
                case "compaction_start":
                    onActivity("Pi is compacting context…")
                case "compaction_end":
                    if let result = obj["result"] as? [String: Any] {
                        compactionSeq += 1
                        let before = (result["tokensBefore"] as? NSNumber)?.intValue ?? 0
                        let after = (result["estimatedTokensAfter"] as? NSNumber)?.intValue ?? 0
                        let detail = before > 0 ? " (\(before) → \(after) tokens)" : ""
                        OpenCodeStore.upsert(taskID: taskID, record: OpenCodeRecord(
                            id: "pi-compact-\(compactionSeq)", kind: "text",
                            text: "Context compacted to keep the session within the model context window." + detail))
                    } else if let err = obj["errorMessage"] as? String, !err.isEmpty {
                        errors.append("compaction: \(err)")
                    }
                case "auto_retry_start":
                    let attempt = (obj["attempt"] as? NSNumber)?.intValue ?? 0
                    let maxAttempts = (obj["maxAttempts"] as? NSNumber)?.intValue ?? 0
                    let msg = obj["errorMessage"] as? String ?? ""
                    onActivity("Pi retrying (\(attempt)/\(maxAttempts))…")
                    if !msg.isEmpty { errors.append(msg) }
                case "auto_retry_end":
                    if (obj["success"] as? Bool) == false,
                       let err = obj["finalError"] as? String, !err.isEmpty {
                        errors.append(err)
                    }
                case "extension_error":
                    let path = obj["extensionPath"] as? String ?? "extension"
                    let event = obj["event"] as? String ?? ""
                    let msg = obj["error"] as? String ?? "extension error"
                    let text = "Extension error in \(path)\(event.isEmpty ? "" : " (\(event))"): \(msg)"
                    errors.append(text)
                    OpenCodeStore.upsert(taskID: taskID, record: OpenCodeRecord(
                        id: "pi-ext-error-\(UUID().uuidString.prefix(8))", kind: "error", text: text))
                case "agent_settled":
                    onActivity("Pi is finishing…")
                default:
                    break
                }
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
                continuation.resume(returning: RunResult(
                    error: "Could not run pi: \(error.localizedDescription)", sessionID: sessionID))
                return
            }
            _ = setpgid(proc.processIdentifier, proc.processIdentifier)
            if PiRunner.register(taskID: taskID, process: proc) {
                PiRunner.terminate(proc)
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
                    var finalError: String? = nil
                    if (lastStopReason == "error" || lastStopReason == "aborted"), let last = errors.last {
                        finalError = last
                    }
                    if status != 0 && finalError == nil {
                        let tail = stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
                        finalError = errors.last ?? (tail.isEmpty ? "pi exited with status \(status)" : String(tail.suffix(600)))
                    }
                    if finalError == nil && lastAssistantText.isEmpty && toolCount == 0 {
                        let tail = stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
                        finalError = errors.last ?? (tail.isEmpty ? nil : String(tail.suffix(600)))
                    }
                    let wasCancelled = PiRunner.finish(taskID: taskID)
                    continuation.resume(returning: RunResult(
                        text: lastAssistantText, files: files,
                        error: wasCancelled ? nil : finalError,
                        sessionID: sessionID, cancelled: wasCancelled))
                }
            }
        }
    }
}
