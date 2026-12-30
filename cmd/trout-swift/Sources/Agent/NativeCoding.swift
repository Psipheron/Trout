import Darwin
import Foundation

extension Notification.Name {
    static let troutNativeAgentLive = Notification.Name("trout.nativeAgent.live")
    static let troutNativeAgentStore = Notification.Name("trout.nativeAgent.store")
}

struct NativeAgentLiveSnapshot {
    var taskID: String
    var reasoning: String = ""
    var text: String = ""
    var toolName: String?
    var toolSummary: String?
    var active: Bool = false
    var updatedAt: Date = Date()
}

/// In-memory streamed deltas for the currently running native agent. Kept out
/// of tasks.json/OpenCodeStore so token streaming does not churn disk files.
enum NativeAgentLiveStore {
    private static let lock = NSLock()
    private static var states: [String: NativeAgentLiveSnapshot] = [:]
    private static var pendingNotify = Set<String>()

    static func start(_ taskID: String) {
        lock.lock()
        states[taskID] = NativeAgentLiveSnapshot(taskID: taskID, active: true)
        lock.unlock()
        scheduleNotify(taskID)
    }

    static func append(_ taskID: String, text: String? = nil, reasoning: String? = nil) {
        lock.lock()
        var snap = states[taskID] ?? NativeAgentLiveSnapshot(taskID: taskID, active: true)
        snap.active = true
        snap.updatedAt = Date()
        if let text, !text.isEmpty {
            snap.text += text
            if snap.text.count > 12000 { snap.text = String(snap.text.suffix(12000)) }
        }
        if let reasoning, !reasoning.isEmpty {
            snap.reasoning += reasoning
            if snap.reasoning.count > 12000 { snap.reasoning = String(snap.reasoning.suffix(12000)) }
        }
        states[taskID] = snap
        lock.unlock()
        scheduleNotify(taskID)
    }

    static func clearStream(_ taskID: String) {
        lock.lock()
        if var snap = states[taskID] {
            snap.text = ""
            snap.reasoning = ""
            snap.updatedAt = Date()
            states[taskID] = snap
        }
        lock.unlock()
        scheduleNotify(taskID)
    }

    static func setTool(_ taskID: String, name: String, summary: String) {
        lock.lock()
        var snap = states[taskID] ?? NativeAgentLiveSnapshot(taskID: taskID, active: true)
        snap.active = true
        snap.toolName = name
        snap.toolSummary = summary
        snap.text = ""
        snap.reasoning = ""
        snap.updatedAt = Date()
        states[taskID] = snap
        lock.unlock()
        scheduleNotify(taskID)
    }

    static func clearTool(_ taskID: String) {
        lock.lock()
        if var snap = states[taskID] {
            snap.toolName = nil
            snap.toolSummary = nil
            snap.text = ""
            snap.reasoning = ""
            snap.updatedAt = Date()
            states[taskID] = snap
        }
        lock.unlock()
        scheduleNotify(taskID)
    }

    static func end(_ taskID: String) {
        lock.lock()
        states.removeValue(forKey: taskID)
        lock.unlock()
        scheduleNotify(taskID)
    }

    static func snapshot(_ taskID: String) -> NativeAgentLiveSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return states[taskID]
    }

    private static func scheduleNotify(_ taskID: String) {
        lock.lock()
        if pendingNotify.contains(taskID) {
            lock.unlock()
            return
        }
        pendingNotify.insert(taskID)
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            lock.lock()
            pendingNotify.remove(taskID)
            lock.unlock()
            NotificationCenter.default.post(name: .troutNativeAgentLive, object: taskID)
        }
    }
}

/// Persists native agent tool/text events into the existing coding-session
/// timeline store so TaskDetailScreen can reuse its expandable tool cards.
enum NativeAgentTimeline {
    static func mappedTool(_ name: String) -> String {
        switch name {
        case "read_file": return "read"
        case "write_file": return "write"
        case "edit_file": return "edit"
        case "list_files": return "list"
        case "run_command": return "bash"
        default: return name
        }
    }

    private static func str(_ input: [String: Any], _ key: String) -> String {
        if let s = input[key] as? String { return s }
        if let n = input[key] as? NSNumber { return n.stringValue }
        return ""
    }

    static func summary(tool name: String, input: [String: Any]) -> String {
        switch name {
        case "read_file", "write_file", "edit_file", "list_files":
            let p = str(input, "path")
            return p.isEmpty ? "." : p
        case "glob":
            return str(input, "pattern")
        case "grep":
            let p = str(input, "pattern")
            let wherePath = str(input, "path")
            return wherePath.isEmpty || wherePath == "." ? p : "\(p) in \(wherePath)"
        case "run_command":
            let cmd = str(input, "command")
            return cmd.count > 90 ? String(cmd.prefix(90)) + "…" : cmd
        default:
            return name
        }
    }

    static func upsert(_ taskID: String, _ record: OpenCodeRecord) {
        OpenCodeStore.upsert(taskID: taskID, record: record)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .troutNativeAgentStore, object: taskID)
        }
    }

    static func appendText(_ taskID: String, _ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        upsert(taskID, OpenCodeRecord(kind: "text", text: trimmed))
    }
}

/// Native Swift coding-agent backend: one agent, direct workspace/worktree
/// access, and built-in glob / ripgrep / read / edit / shell tools. No Node,
/// no background daemon, no subagent spawning.
enum NativeCodingRunner {
    struct RunResult {
        var text: String = ""
        var files: [String] = []
        var error: String?
        var cancelled: Bool = false
    }

    private static let lock = NSLock()
    private static var activeProcs: [String: Process] = [:]
    private static var cancelledTasks = Set<String>()

    static func cancel(taskID: String) -> Bool {
        lock.lock()
        cancelledTasks.insert(taskID)
        let proc = activeProcs[taskID]
        let wasActive = proc != nil
        lock.unlock()
        if let proc, proc.isRunning {
            proc.terminate()
        }
        return wasActive
    }

    static func isCancelled(_ taskID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelledTasks.contains(taskID)
    }

    private static func clearCancel(_ taskID: String) {
        lock.lock()
        cancelledTasks.remove(taskID)
        lock.unlock()
    }

    fileprivate static func register(_ proc: Process, taskID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelledTasks.contains(taskID) { return false }
        activeProcs[taskID] = proc
        return true
    }

    fileprivate static func unregister(taskID: String, process: Process) {
        lock.lock()
        if activeProcs[taskID] === process { activeProcs.removeValue(forKey: taskID) }
        lock.unlock()
    }

    static func run(taskID: String, taskTitle: String, taskDescription: String,
                    messages: [LLMMessage], project: String, config: Config,
                    onActivity: @escaping (String) -> Void) async -> RunResult {
        clearCancel(taskID)
        let executor: NativeCodingExecutor
        do {
            executor = try NativeCodingExecutor(taskID: taskID, workspace: project, onActivity: onActivity)
        } catch {
            return RunResult(error: error.localizedDescription)
        }
        onActivity("Thinking…")
        NativeAgentLiveStore.start(taskID)
        OpenCodeStore.clear(taskID: taskID)
        if let lastUser = messages.last(where: { $0.role == "user" }) {
            NativeAgentTimeline.upsert(taskID, OpenCodeRecord(kind: "user", text: lastUser.content))
        }
        var llm = config
        llm.provider = "local"
        llm.model = config.codingModel.trimmingCharacters(in: .whitespaces).isEmpty
            ? "Laguna-XS-2.1-4bit" : config.codingModel
        llm.localURL = config.codingURL.trimmingCharacters(in: .whitespaces).isEmpty
            ? "http://127.0.0.1:8083/v1" : config.codingURL
        llm.apiKey = config.codingAPIKey
        let system = executor.systemPrompt(taskTitle: taskTitle, taskDescription: taskDescription)
        do {
            let reply = try await LLMClient().runToolLoop(
                config: llm,
                system: system,
                messages: messages,
                tools: executor.schemas(),
                dispatch: { [executor] name, input in
                    try await executor.dispatch(name, input)
                },
                reasoningEffort: config.codingReasoningEffort.isEmpty ? nil : config.codingReasoningEffort,
                shouldStop: { isCancelled(taskID) },
                contextBudget: max(2000, config.codingContextTokens),
                onCompact: {
                    onActivity("Compacting context…")
                    NativeAgentLiveStore.clearStream(taskID)
                    NativeAgentTimeline.appendText(taskID, "Context compacted to keep the session within the model window.")
                },
                onTextDelta: { chunk in NativeAgentLiveStore.append(taskID, text: chunk) },
                onReasoningDelta: { chunk in NativeAgentLiveStore.append(taskID, reasoning: chunk) }
            )
            NativeAgentLiveStore.end(taskID)
            if isCancelled(taskID) {
                NativeAgentTimeline.appendText(taskID, "Stopped.")
                return RunResult(text: reply, files: executor.written, cancelled: true)
            }
            let clean = stripThinkBlocks(reply)
            if !clean.isEmpty {
                NativeAgentTimeline.appendText(taskID, clean)
            } else if executor.written.isEmpty {
                return RunResult(text: "", files: executor.written, error: "model returned an empty response")
            }
            return RunResult(text: clean, files: executor.written)
        } catch {
            NativeAgentLiveStore.end(taskID)
            if isCancelled(taskID) {
                NativeAgentTimeline.appendText(taskID, "Stopped.")
                return RunResult(text: "", files: executor.written, cancelled: true)
            }
            NativeAgentTimeline.upsert(taskID, OpenCodeRecord(kind: "error", text: error.localizedDescription))
            return RunResult(text: "", files: executor.written, error: error.localizedDescription)
        }
    }

    private static func stripThinkBlocks(_ input: String) -> String {
        var s = input
        s = s.replacingOccurrences(of: "(?is) thinking.*?</think>", with: "", options: .regularExpression)
        if let lower = s.range(of: " thinking", options: .caseInsensitive) {
            s = String(s[..<lower.lowerBound])
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

final class NativeCodingExecutor {
    let taskID: String
    let workspace: String
    let onActivity: (String) -> Void
    private(set) var written: [String] = []
    private static let maxGlobResults = 300
    private static let maxGrepResults = 300
    private static let maxReadLines = 600

    private static let sensitiveBlocks: [String] = [
        "/.ssh/", "/.aws/", "/.gnupg/", "/.netrc", "/.kube/",
        "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa", ".env",
        "credentials.json", "private_key", "keychain", ".config/gcloud",
        ".config/gh", "oauth_token", "gmail_seen", ".task-agent",
    ]

    init(taskID: String, workspace: String, onActivity: @escaping (String) -> Void) throws {
        self.taskID = taskID
        self.onActivity = onActivity
        let url = URL(fileURLWithPath: Paths.expandPath(workspace)).standardizedFileURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            throw Sandbox.err("coding workspace \"\(url.path)\" is not a directory")
        }
        self.workspace = url.path
    }

    // MARK: - Prompt

    func systemPrompt(taskTitle: String, taskDescription: String) -> String {
        var s = ""
        s += "You are Trout's native coding agent, a single autonomous agent written in Swift. Do not spawn subagents or delegate to other agents. Work directly in the task workspace shown below.\n"
        s += "Workspace root: \(workspace)\n"
        s += "Task title: \(taskTitle)\n"
        if !taskDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            s += "Task details: \(taskDescription)\n"
        }
        s += "\n"
        s += "Tools: glob finds files, grep searches file contents (ripgrep when available, native fallback), read_file reads numbered line ranges, edit_file replaces exact text, write_file writes a full file, list_files lists a directory, and run_command runs a bounded shell command in the workspace (default 120s, max 300s).\n"
        s += "Workflow: inspect first with glob/grep/read_file; prefer edit_file for targeted changes and write_file for new or fully rewritten files; run tests/builds with run_command when useful; inspect failures and fix them. read_file output has line-number prefixes for navigation — do not include those prefixes in edit_file old_string/new_string.\n"
        s += "Stay inside the workspace root; paths and symlinks outside it are blocked. Never read or modify secrets, credentials, .env files, SSH/AWS keys, or task-agent data. Make the requested changes directly and autonomously; do not ask the user questions. When finished, give a concise summary of what changed and what checks you ran.\n"
        s += "Be efficient with context: read only relevant ranges, avoid dumping whole trees or huge files, and never repeat an identical tool call.\n"
        return s
    }

    // MARK: - Schemas

    func schemas() -> [ToolSpec] {
        func p(_ type: String, _ description: String) -> [String: Any] {
            ["type": type, "description": description]
        }
        return [
            ToolSpec(
                name: "glob",
                description: "Find files by glob pattern relative to the workspace (supports **, *, ?, [..], {a,b}). Returns paths newest-first.",
                properties: [
                    "pattern": p("string", "Glob pattern, e.g. **/*.swift or Sources/**/*.ts."),
                    "path": p("string", "Optional subdirectory to search under, default workspace root."),
                    "limit": p("integer", "Maximum matches, default 80, cap 300."),
                ],
                required: ["pattern"]
            ),
            ToolSpec(
                name: "grep",
                description: "Search file contents with a regular expression. Uses ripgrep when installed, otherwise native Swift scanning. Returns path:line: text.",
                properties: [
                    "pattern": p("string", "Regular expression to search for."),
                    "path": p("string", "Optional file or directory under the workspace root, default root."),
                    "include": p("string", "Optional glob filter for files, e.g. *.swift."),
                    "case_sensitive": p("boolean", "Case-sensitive match; default false."),
                    "max_results": p("integer", "Maximum matching lines, default 80, cap 300."),
                ],
                required: ["pattern"]
            ),
            ToolSpec(
                name: "read_file",
                description: "Read a text file or a line range. Output lines are prefixed with their 1-based line number.",
                properties: [
                    "path": p("string", "File path relative to workspace root."),
                    "start_line": p("integer", "First line to read, 1-based, default 1."),
                    "limit": p("integer", "Maximum lines to read, default 250, cap 600."),
                ],
                required: ["path"]
            ),
            ToolSpec(
                name: "edit_file",
                description: "Replace exact text in an existing file. Fails if old_string is missing or ambiguous unless replace_all is true.",
                properties: [
                    "path": p("string", "File path relative to workspace root."),
                    "old_string": p("string", "Exact existing text to replace (without line-number prefixes)."),
                    "new_string": p("string", "Replacement text."),
                    "replace_all": p("boolean", "Replace every occurrence; default false."),
                ],
                required: ["path", "old_string", "new_string"]
            ),
            ToolSpec(
                name: "write_file",
                description: "Write full file content, creating parent directories as needed. Use edit_file for small changes.",
                properties: [
                    "path": p("string", "File path relative to workspace root."),
                    "content": p("string", "Full file content."),
                ],
                required: ["path", "content"]
            ),
            ToolSpec(
                name: "list_files",
                description: "List entries in a directory (default workspace root).",
                properties: [
                    "path": p("string", "Directory path relative to workspace root, default root."),
                    "limit": p("integer", "Maximum entries, default 200, cap 500."),
                ],
                required: []
            ),
            ToolSpec(
                name: "run_command",
                description: "Run a shell command in the workspace root with a timeout. Returns stdout/stderr; non-zero exits are errors.",
                properties: [
                    "command": p("string", "Shell command to execute."),
                    "timeout": p("integer", "Timeout in seconds, default 120, max 300."),
                ],
                required: ["command"]
            ),
        ]
    }

    // MARK: - Dispatch

    private func str(_ input: [String: Any], _ key: String) -> String {
        if let s = input[key] as? String { return s }
        if let n = input[key] as? NSNumber { return n.stringValue }
        return ""
    }

    private func int(_ input: [String: Any], _ key: String, _ def: Int) -> Int {
        if let n = input[key] as? NSNumber { return n.intValue }
        if let s = input[key] as? String, let n = Int(s.trimmingCharacters(in: .whitespaces)) { return n }
        return def
    }

    private func bool(_ input: [String: Any], _ key: String) -> Bool {
        if let b = input[key] as? Bool { return b }
        if let n = input[key] as? NSNumber { return n.boolValue }
        return false
    }

    private func describe(_ name: String, _ input: [String: Any]) -> String {
        switch name {
        case "glob": return "Finding " + str(input, "pattern")
        case "grep": return "Searching for " + TextUtil.truncate(str(input, "pattern"), 40)
        case "read_file": return "Reading " + str(input, "path")
        case "edit_file": return "Editing " + str(input, "path")
        case "write_file": return "Writing " + str(input, "path")
        case "list_files": return "Listing " + (str(input, "path").isEmpty ? "." : str(input, "path"))
        case "run_command": return "Running: " + TextUtil.truncate(str(input, "command"), 60)
        default: return "Running " + name
        }
    }

    func dispatch(_ name: String, _ input: [String: Any]) async throws -> String {
        if NativeCodingRunner.isCancelled(taskID) { throw Sandbox.err("Cancelled.") }
        onActivity(describe(name, input))
        // Streamed assistant commentary becomes a settled timeline note before
        // the tool call card replaces the live row.
        if let live = NativeAgentLiveStore.snapshot(taskID) {
            let text = live.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { NativeAgentTimeline.appendText(taskID, text) }
        }
        NativeAgentLiveStore.clearStream(taskID)
        let summary = NativeAgentTimeline.summary(tool: name, input: input)
        let inputJSON: String = {
            if let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
               let s = String(data: data, encoding: .utf8) {
                return s.count > 6000 ? String(s.prefix(6000)) + "…" : s
            }
            return "{}"
        }()
        let rec = OpenCodeRecord(kind: "tool", tool: NativeAgentTimeline.mappedTool(name),
                                 title: summary, status: "running", input: inputJSON, output: nil)
        NativeAgentTimeline.upsert(taskID, rec)
        NativeAgentLiveStore.setTool(taskID, name: name, summary: summary)
        do {
            let result: String
            switch name {
            case "glob": result = try glob(pattern: str(input, "pattern"), path: str(input, "path"), limit: int(input, "limit", 80))
            case "grep": result = try grep(pattern: str(input, "pattern"), path: str(input, "path"), include: str(input, "include"),
                                           caseSensitive: bool(input, "case_sensitive"), maxResults: int(input, "max_results", 80))
            case "read_file": result = try readFile(str(input, "path"), startLine: int(input, "start_line", 1), limit: int(input, "limit", 250))
            case "edit_file": result = try editFile(str(input, "path"), oldString: str(input, "old_string"),
                                                    newString: str(input, "new_string"), replaceAll: bool(input, "replace_all"))
            case "write_file": result = try writeFile(str(input, "path"), content: str(input, "content"))
            case "list_files": result = try listFiles(str(input, "path"), limit: int(input, "limit", 200))
            case "run_command": result = try runCommand(str(input, "command"), timeout: int(input, "timeout", 120))
            default: throw Sandbox.err("unknown tool: \"\(name)\"")
            }
            if NativeCodingRunner.isCancelled(taskID) { throw Sandbox.err("Cancelled.") }
            var done = rec
            done.status = "completed"
            done.output = result.count > 9000 ? String(result.prefix(9000)) + "\n… (truncated)" : result
            NativeAgentTimeline.upsert(taskID, done)
            NativeAgentLiveStore.clearTool(taskID)
            onActivity("Thinking…")
            return result
        } catch {
            var failed = rec
            failed.status = "error"
            failed.output = error.localizedDescription
            NativeAgentTimeline.upsert(taskID, failed)
            NativeAgentLiveStore.clearTool(taskID)
            onActivity("Thinking…")
            throw error
        }
    }

    // MARK: - Paths

    private func resolveSafe(_ path: String) throws -> String {
        let ws = workspace
        let raw = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let abs: String
        if raw.isEmpty || raw == "." {
            abs = ws
        } else if raw.hasPrefix("/") {
            abs = URL(fileURLWithPath: raw).standardizedFileURL.path
        } else {
            abs = URL(fileURLWithPath: ws).appendingPathComponent(raw).standardizedFileURL.path
        }
        guard abs == ws || abs.hasPrefix(ws + "/") else {
            throw Sandbox.err("BLOCKED: path \"\(path)\" is outside the workspace — access denied")
        }
        let resolved = URL(fileURLWithPath: abs).resolvingSymlinksInPath().path
        guard resolved == ws || resolved.hasPrefix(ws + "/") else {
            throw Sandbox.err("BLOCKED: path \"\(path)\" resolves outside the workspace — access denied")
        }
        let lower = "/" + resolved.dropFirst(ws.count) + "/"
        if Self.sensitiveBlocks.contains(where: { lower.contains($0) }) {
            throw Sandbox.err("BLOCKED: \"\(path)\" is a sensitive path — access denied")
        }
        return resolved
    }

    private func relative(_ abs: String) -> String {
        guard abs.hasPrefix(workspace + "/") else { return abs }
        return String(abs.dropFirst(workspace.count + 1))
    }

    private func recordWritten(_ abs: String) {
        let rel = relative(abs)
        if !written.contains(rel) { written.append(rel) }
    }

    private func shouldSkipDir(_ name: String) -> Bool {
        Sandbox.ignoreDirs.contains(name)
    }

    private func isSensitiveRel(_ rel: String) -> Bool {
        let lower = "/" + rel.lowercased() + "/"
        return Self.sensitiveBlocks.contains(where: { lower.contains($0) })
    }

    // MARK: - Glob

    private func globRegex(_ pattern: String) -> NSRegularExpression? {
        var p = pattern.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
        while p.hasPrefix("./") { p.removeFirst(2) }
        if !p.contains("/") { p = "**/" + p }
        var out = "^"
        var i = p.startIndex
        while i < p.endIndex {
            let ch = p[i]
            if ch == "*" {
                let next = p.index(after: i)
                if next < p.endIndex, p[next] == "*" {
                    var j = next
                    while j < p.endIndex, p[j] == "*" { j = p.index(after: j) }
                    if j < p.endIndex, p[j] == "/" {
                        out += "(?:.*/)?"
                        i = p.index(after: j)
                    } else {
                        out += ".*"
                        i = j
                    }
                } else {
                    out += "[^/]*"
                    i = next
                }
            } else if ch == "?" {
                out += "[^/]"
                i = p.index(after: i)
            } else if ch == "[" {
                if let close = p[i...].firstIndex(of: "]") {
                    var cls = String(p[p.index(after: i)..<close])
                    if cls.hasPrefix("!") { cls = "^" + cls.dropFirst() }
                    out += "[" + cls + "]"
                    i = p.index(after: close)
                } else {
                    out += "\\["
                    i = p.index(after: i)
                }
            } else if ch == "{" {
                if let close = p[i...].firstIndex(of: "}") {
                    let body = String(p[p.index(after: i)..<close])
                    let parts = body.split(separator: ",", omittingEmptySubsequences: false).map { part in
                        NSRegularExpression.escapedPattern(for: String(part)).replacingOccurrences(of: ";", with: ";")
                    }
                    out += "(?:" + parts.joined(separator: "|") + ")"
                    i = p.index(after: close)
                } else {
                    out += "\\{"
                    i = p.index(after: i)
                }
            } else {
                out += NSRegularExpression.escapedPattern(for: String(ch))
                i = p.index(after: i)
            }
        }
        out += "$"
        return try? NSRegularExpression(pattern: out, options: [.caseInsensitive])
    }

    private func glob(pattern: String, path: String, limit: Int) throws -> String {
        let pat = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pat.isEmpty else { throw Sandbox.err("pattern is required") }
        let root = try resolveSafe(path.isEmpty ? "." : path)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
            throw Sandbox.err("glob path is not a directory: \(path)")
        }
        guard let regex = globRegex(pat) else { throw Sandbox.err("invalid glob pattern: \(pat)") }
        let cap = max(1, min(limit <= 0 ? 80 : limit, Self.maxGlobResults))
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: keys, options: []) else {
            return "No files match \(pat)."
        }
        struct Match { let rel: String; let date: Date }
        var matches: [Match] = []
        var visited = 0
        for case let url as URL in enumerator {
            visited += 1
            if visited > 100_000 { break }
            let name = url.lastPathComponent
            let vals = try? url.resourceValues(forKeys: Set(keys))
            let isDirectory = vals?.isDirectory ?? false
            if vals?.isSymbolicLink == true {
                if isDirectory { enumerator.skipDescendants() }
                continue
            }
            if isDirectory {
                if shouldSkipDir(name) || isSensitiveRel(relative(url.standardizedFileURL.path)) {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard vals?.isRegularFile == true else { continue }
            let rel = relative(url.standardizedFileURL.path)
            if isSensitiveRel(rel) { continue }
            let target: String
            if root == workspace {
                target = rel
            } else {
                let rootRel = relative(root)
                if rel.hasPrefix(rootRel + "/") { target = String(rel.dropFirst(rootRel.count + 1)) }
                else { target = rel }
            }
            let ns = target as NSString
            if regex.firstMatch(in: target, range: NSRange(location: 0, length: ns.length)) != nil {
                matches.append(Match(rel: rel, date: vals?.contentModificationDate ?? .distantPast))
                if matches.count >= cap * 3 { break }
            }
        }
        if matches.isEmpty { return "No files match \(pat)." }
        matches.sort { $0.date > $1.date }
        let shown = matches.prefix(cap).map { $0.rel }
        var out = shown.joined(separator: "\n")
        if matches.count > cap { out += "\n… (\(matches.count - cap) more matches)" }
        return out
    }

    // MARK: - Grep

    private func findRG() -> String? {
        let candidates = ["/opt/homebrew/bin/rg", "/usr/local/bin/rg", "/usr/bin/rg", "/bin/rg"]
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) { return c }
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            for dir in path.split(separator: ":") {
                let c = String(dir) + "/rg"
                if FileManager.default.isExecutableFile(atPath: c) { return c }
            }
        }
        return nil
    }

    private func grep(pattern: String, path: String, include: String, caseSensitive: Bool, maxResults: Int) throws -> String {
        let pat = pattern
        guard !pat.isEmpty else { throw Sandbox.err("pattern is required") }
        let search = try resolveSafe(path.isEmpty ? "." : path)
        let cap = max(1, min(maxResults <= 0 ? 80 : maxResults, Self.maxGrepResults))
        let relSearch = search == workspace ? "." : relative(search)
        if let rg = findRG() {
            var args = ["--line-number", "--no-heading", "--color", "never", "--max-columns", "400",
                        "--max-columns-preview", "--max-filesize", "2M", "--max-count", "30"]
            if !caseSensitive { args.append("--ignore-case") }
            let inc = include.trimmingCharacters(in: .whitespacesAndNewlines)
            if !inc.isEmpty { args += ["--glob", inc] }
            args += ["--", pat, relSearch]
            let (status, output, timedOut) = try runProcess(executable: rg, arguments: args, timeout: 25, maxCapture: 400_000, allowNonZero: true)
            if timedOut { throw Sandbox.err("grep timed out") }
            if status == 2 {
                let msg = output.trimmingCharacters(in: .whitespacesAndNewlines)
                throw Sandbox.err(msg.isEmpty ? "invalid grep pattern" : msg)
            }
            let lines = output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            var results: [String] = []
            for line in lines {
                // path:line:content
                guard let c1 = line.range(of: ":"), let rest = Optional(line[c1.upperBound...]),
                      let c2 = rest.range(of: ":"), let num = Int(rest[..<c2.lowerBound]) else { continue }
                var p = String(line[..<c1.lowerBound])
                if p.hasPrefix("./") { p.removeFirst(2) }
                if p.hasPrefix(workspace + "/") { p = String(p.dropFirst(workspace.count + 1)) }
                let text = String(rest[c2.upperBound...])
                results.append("\(p):\(num): \(text)")
                if results.count >= cap { break }
            }
            if results.isEmpty { return "No matches for \(pat)\(path.isEmpty ? "" : " in \(path)")." }
            var out = results.joined(separator: "\n")
            if lines.count > results.count || results.count >= cap { out += "\n… (results truncated)" }
            return out
        }
        return try nativeGrep(pattern: pat, root: search, include: include, caseSensitive: caseSensitive, cap: cap)
    }

    private func nativeGrep(pattern: String, root: String, include: String, caseSensitive: Bool, cap: Int) throws -> String {
        let opts: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        guard let regex = try? NSRegularExpression(pattern: pattern, options: opts) else {
            throw Sandbox.err("invalid regular expression: \(pattern)")
        }
        let inc = include.trimmingCharacters(in: .whitespacesAndNewlines)
        let incRegex = inc.isEmpty ? nil : globRegex(inc)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        fm.fileExists(atPath: root, isDirectory: &isDir)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var files: [String] = []
        if !isDir.boolValue {
            files = [root]
        } else if let enumerator = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: keys, options: []) {
            var visited = 0
            for case let url as URL in enumerator {
                visited += 1
                if visited > 60_000 { break }
                let name = url.lastPathComponent
                let vals = try? url.resourceValues(forKeys: Set(keys))
                if vals?.isSymbolicLink == true {
                    if vals?.isDirectory == true { enumerator.skipDescendants() }
                    continue
                }
                if vals?.isDirectory == true {
                    if shouldSkipDir(name) || isSensitiveRel(relative(url.standardizedFileURL.path)) { enumerator.skipDescendants() }
                    continue
                }
                guard vals?.isRegularFile == true else { continue }
                let rel = relative(url.standardizedFileURL.path)
                if isSensitiveRel(rel) { continue }
                if let incRegex {
                    let ns = rel as NSString
                    if incRegex.firstMatch(in: rel, range: NSRange(location: 0, length: ns.length)) == nil { continue }
                }
                files.append(url.path)
            }
        }
        var results: [String] = []
        for file in files {
            if NativeCodingRunner.isCancelled(taskID) { throw Sandbox.err("Cancelled.") }
            let attrs = try? fm.attributesOfItem(atPath: file)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            if size <= 0 || size > 2_000_000 { continue }
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)) else { continue }
            if data.contains(0) { continue }
            let text = String(decoding: data, as: UTF8.self)
            let rel = relative(file)
            for (idx, line) in text.components(separatedBy: "\n").enumerated() {
                let ns = line as NSString
                if regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) != nil {
                    let shown = line.count > 400 ? String(line.prefix(400)) + "…" : line
                    results.append("\(rel):\(idx + 1): \(shown)")
                    if results.count >= cap { break }
                }
            }
            if results.count >= cap { break }
        }
        if results.isEmpty { return "No matches for \(pattern)." }
        var out = results.joined(separator: "\n")
        if results.count >= cap { out += "\n… (results truncated)" }
        return out
    }

    // MARK: - Read / write / edit

    private func readFile(_ path: String, startLine: Int, limit: Int) throws -> String {
        let abs = try resolveSafe(path)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: abs, isDirectory: &isDir) else {
            throw Sandbox.err("file not found: \(path)")
        }
        if isDir.boolValue { throw Sandbox.err("\(path) is a directory; use list_files or glob") }
        let data = try Data(contentsOf: URL(fileURLWithPath: abs))
        if data.contains(0) { throw Sandbox.err("\(path) looks like a binary file") }
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.components(separatedBy: "\n")
        let total = lines.count
        let start = max(1, min(startLine, max(1, total)))
        let maxLines = max(1, min(limit <= 0 ? 250 : limit, Self.maxReadLines))
        let end = min(total, start + maxLines - 1)
        var out = "\(relative(abs)) (lines \(start)-\(end) of \(total))\n"
        var chars = 0
        for idx in start...end {
            let raw = lines[idx - 1]
            var line = raw
            if line.count > 1200 { line = String(line.prefix(1200)) + "…" }
            let numbered = "\(idx): \(line)" + (idx < end ? "\n" : "")
            if chars + numbered.count > 12_000 {
                out += "… (output truncated at \(idx - 1); read again with start_line=\(idx))"
                return out
            }
            out += numbered
            chars += numbered.count
        }
        if end < total { out += "\n… (\(total - end) more lines; use start_line=\(end + 1))" }
        return out
    }

    private func writeFile(_ path: String, content: String) throws -> String {
        let abs = try resolveSafe(path)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: abs, isDirectory: &isDir), isDir.boolValue {
            throw Sandbox.err("\(path) is a directory")
        }
        let perms = (try? fm.attributesOfItem(atPath: abs)[.posixPermissions] as? NSNumber)?.intValue
        try fm.createDirectory(atPath: (abs as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: URL(fileURLWithPath: abs), options: .atomic)
        if let perms { try? fm.setAttributes([.posixPermissions: perms], ofItemAtPath: abs) }
        recordWritten(abs)
        return "wrote \(content.utf8.count) bytes → \(relative(abs))"
    }

    private func editFile(_ path: String, oldString: String, newString: String, replaceAll: Bool) throws -> String {
        let abs = try resolveSafe(path)
        guard !oldString.isEmpty else { throw Sandbox.err("old_string must not be empty") }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: abs, isDirectory: &isDir), !isDir.boolValue else {
            throw Sandbox.err("file not found: \(path)")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: abs))
        if data.contains(0) { throw Sandbox.err("\(path) looks like a binary file") }
        let text = String(decoding: data, as: UTF8.self)
        let ns = text as NSString
        let ranges: [NSRange] = {
            var found: [NSRange] = []
            var search = NSRange(location: 0, length: ns.length)
            while search.length > 0 {
                let r = ns.range(of: oldString, options: .literal, range: search)
                if r.location == NSNotFound { break }
                found.append(r)
                let next = r.location + max(r.length, 1)
                if next >= ns.length { break }
                search = NSRange(location: next, length: ns.length - next)
            }
            return found
        }()
        if ranges.isEmpty {
            throw Sandbox.err("old_string not found in \(path). Read the file again and use exact text without line-number prefixes.")
        }
        if ranges.count > 1 && !replaceAll {
            throw Sandbox.err("old_string matched \(ranges.count) times in \(path); include more context or set replace_all=true")
        }
        let mutable = NSMutableString(string: text)
        let targets = replaceAll ? ranges.reversed() : [ranges[0]]
        for r in targets {
            mutable.replaceCharacters(in: r, with: newString)
        }
        let out = mutable as String
        let perms = (try? fm.attributesOfItem(atPath: abs)[.posixPermissions] as? NSNumber)?.intValue
        try Data(out.utf8).write(to: URL(fileURLWithPath: abs), options: .atomic)
        if let perms { try? fm.setAttributes([.posixPermissions: perms], ofItemAtPath: abs) }
        recordWritten(abs)
        return "replaced \(ranges.count == 1 ? 1 : (replaceAll ? ranges.count : 1)) occurrence(s) in \(relative(abs))"
    }

    private func listFiles(_ path: String, limit: Int) throws -> String {
        let abs = try resolveSafe(path.isEmpty ? "." : path)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: abs, isDirectory: &isDir) else {
            throw Sandbox.err("directory not found: \(path)")
        }
        if !isDir.boolValue { return relative(abs) }
        let entries = ((try? FileManager.default.contentsOfDirectory(atPath: abs)) ?? []).sorted()
        let cap = max(1, min(limit <= 0 ? 200 : limit, 500))
        var lines: [String] = []
        for name in entries {
            if shouldSkipDir(name) { continue }
            let child = abs + "/" + name
            let rel = relative(child)
            if isSensitiveRel(rel) { continue }
            var childDir: ObjCBool = false
            FileManager.default.fileExists(atPath: child, isDirectory: &childDir)
            lines.append((childDir.boolValue ? "d  " : "f  ") + name)
            if lines.count >= cap { break }
        }
        if lines.isEmpty { return "(empty directory)" }
        var out = lines.joined(separator: "\n")
        if entries.count > lines.count { out += "\n… (truncated)" }
        return out
    }

    // MARK: - Commands

    private func runCommand(_ command: String, timeout: Int) throws -> String {
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { throw Sandbox.err("command is required") }
        let lower = cmd.lowercased()
        for blocked in WorkspaceExecutor.dangerousPatterns where lower.contains(blocked.lowercased()) {
            throw Sandbox.err("BLOCKED: command contains dangerous pattern \"\(blocked)\" — denied")
        }
        let secs = max(1, min(timeout <= 0 ? 120 : timeout, 300))
        let (status, raw, timedOut) = try runProcess(executable: "/bin/sh", arguments: ["-c", cmd],
                                                     timeout: TimeInterval(secs), maxCapture: 60_000, allowNonZero: true)
        if NativeCodingRunner.isCancelled(taskID) { throw Sandbox.err("Cancelled.") }
        var output = raw
        if output.count > 20_000 { output = String(output.prefix(20_000)) + "\n… (truncated)" }
        while output.hasSuffix("\n") { output.removeLast() }
        if timedOut {
            let msg = output.isEmpty ? "" : output + "\n"
            throw Sandbox.err(msg + "command timed out after \(secs)s")
        }
        if status != 0 {
            let msg = output.isEmpty ? "command failed: exit status \(status)" : output + "\ncommand failed: exit status \(status)"
            throw Sandbox.err(msg)
        }
        return output.isEmpty ? "(no output)" : output
    }

    private func runProcess(executable: String, arguments: [String], timeout: TimeInterval,
                            maxCapture: Int, allowNonZero: Bool) throws -> (Int32, String, Bool) {
        let outURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("trout-native-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        var handle: FileHandle? = try FileHandle(forWritingTo: outURL)
        var closed = false
        func closeHandle() {
            if !closed { try? handle?.close(); closed = true; handle = nil }
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.currentDirectoryURL = URL(fileURLWithPath: workspace)
        var env = ProcessInfo.processInfo.environment
        env["PAGER"] = "cat"
        env["GIT_PAGER"] = "cat"
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        proc.environment = env
        proc.standardOutput = handle
        proc.standardError = handle
        proc.standardInput = FileHandle.nullDevice
        let sem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in sem.signal() }
        guard NativeCodingRunner.register(proc, taskID: taskID) else {
            closeHandle()
            try? FileManager.default.removeItem(at: outURL)
            throw Sandbox.err("Cancelled.")
        }
        defer {
            NativeCodingRunner.unregister(taskID: taskID, process: proc)
            closeHandle()
            try? FileManager.default.removeItem(at: outURL)
        }
        do {
            try proc.run()
        } catch {
            throw Sandbox.err("could not run \(executable): \(error.localizedDescription)")
        }
        let wait = sem.wait(timeout: .now() + timeout)
        var timedOut = false
        if wait == .timedOut && proc.isRunning {
            timedOut = true
            proc.terminate()
            if sem.wait(timeout: .now() + 1) == .timedOut && proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
                _ = sem.wait(timeout: .now() + 1)
            }
        }
        closeHandle()
        var output = ""
        if let fh = try? FileHandle(forReadingFrom: outURL) {
            let data = (try? fh.read(upToCount: maxCapture)) ?? Data()
            try? fh.close()
            output = String(decoding: data, as: UTF8.self)
            if data.count >= maxCapture { output += "\n… (output truncated)" }
        }
        let status = proc.terminationStatus
        if status != 0 && !allowNonZero && !timedOut {
            throw Sandbox.err(output.isEmpty ? "command failed: exit status \(status)" : output)
        }
        return (status, output, timedOut)
    }
}
