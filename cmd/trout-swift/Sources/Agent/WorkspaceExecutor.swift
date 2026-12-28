import Foundation

/// Runs the task agent's tool calls against a lazy sandbox, enforcing the same
/// category and tab scope as the Go executor.
final class WorkspaceExecutor {
    let workspace: String
    let category: Category
    let sandbox: Sandbox?
    let tab: TabConfig?
    var onActivity: ((String) -> Void)?
    private(set) var written: [String] = []
    private var cache: [String: String] = [:]
    private var skillsLoaded = false
    private var cachedSkills: [Skill] = []

    static let dangerousPatterns: [String] = [
        "sudo ", "su ", "rm -rf /", "mkfs", "dd if=",
        "> /etc", "> /usr", "> /bin", "> /sbin",
        ":(){ :|:& };:", "curl | sh", "wget | sh", "curl|sh", "wget|sh",
    ]
    static let cacheableTools: Set<String> = [
        "read_file", "list_files", "search_files", "web_search", "fetch_page",
        "list_calendar_events", "list_skills",
    ]

    init(sandbox: Sandbox, category: Category, tab: TabConfig?) {
        self.sandbox = sandbox
        self.workspace = sandbox.dir
        self.category = category
        self.tab = tab
    }

    private func toolAllowed(_ name: String) -> Bool {
        guard toolAllowedForCategory(category, name) else { return false }
        if let tab, tab.restrictTools {
            return tab.tools.contains(name) && toolAllowedForCategory(category, name)
        }
        return true
    }

    func schemas() -> [ToolSpec] {
        allSchemas().filter { toolAllowed($0.name) }
    }

    func dispatch(_ name: String, _ input: [String: Any]) async throws -> String {
        guard toolAllowed(name) else {
            if toolAllowedForCategory(category, name) {
                throw Sandbox.err("BLOCKED: tool \"\(name)\" is not enabled for the \(tab?.name ?? "current") tab")
            }
            let msg = category == .pending
                ? "BLOCKED: task is not classified yet — tool \"\(name)\" cannot run"
                : "BLOCKED: tool \"\(name)\" is out of scope for \(category.label) tasks"
            throw Sandbox.err(msg)
        }
        onActivity?(describe(name, input))
        if Self.cacheableTools.contains(name) {
            let key = cacheKey(name, input)
            if let cached = cache[key] {
                return "[identical call already made earlier in this run — result below, unchanged]\n" + cached
            }
            let result = try await runTool(name, input)
            cache[key] = result
            return result
        }
        return try await runTool(name, input)
    }

    private func cacheKey(_ name: String, _ input: [String: Any]) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
           let s = String(data: data, encoding: .utf8) {
            return name + ":" + s
        }
        return name
    }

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
        case "read_file": return "Reading " + str(input, "path")
        case "write_file": return "Writing " + str(input, "path")
        case "run_command": return "Running: " + str(input, "command")
        case "list_files":
            let p = str(input, "path")
            return "Listing " + (p.isEmpty ? "." : p)
        case "create_directory": return "Creating directory " + str(input, "path")
        case "search_files": return "Searching computer for " + str(input, "query")
        case "import_folder": return "Importing folder " + str(input, "path")
        case "web_search": return "Searching: " + str(input, "query")
        case "fetch_page": return "Fetching " + str(input, "url")
        case "list_skills": return "Listing skills"
        case "run_skill": return "Running skill " + str(input, "name")
        case "list_calendar_events": return "Reading calendar events"
        case "create_calendar_event": return "Creating calendar event: " + str(input, "title")
        case "update_calendar_event": return "Updating calendar event: " + str(input, "title")
        default: return "Running " + name
        }
    }

    private func runTool(_ name: String, _ input: [String: Any]) async throws -> String {
        switch name {
        case "read_file": return try readFile(str(input, "path"))
        case "write_file": return try writeFile(str(input, "path"), str(input, "content"))
        case "run_command": return try runCommand(str(input, "command"))
        case "list_files": return try listFiles(str(input, "path"))
        case "create_directory": return try createDirectory(str(input, "path"))
        case "search_files":
            return try searchHostFiles(query: str(input, "query"), root: str(input, "root"),
                                       kind: str(input, "kind"), maxResults: int(input, "max_results", 20))
        case "import_folder": return try importFolder(str(input, "path"), name: str(input, "name"))
        case "web_search":
            do { return try await WebTools.search(query: str(input, "query")) }
            catch { throw Sandbox.err(error.localizedDescription) }
        case "fetch_page":
            do { return try await WebTools.fetchPage(urlString: str(input, "url"), query: str(input, "query")) }
            catch { throw Sandbox.err(error.localizedDescription) }
        case "list_skills": return listSkills()
        case "run_skill": return try runSkill(str(input, "name"), query: str(input, "query"))
        case "list_calendar_events", "create_calendar_event", "update_calendar_event":
            throw Sandbox.err("Calendar tools are not available in this Swift build — configure Gmail OAuth in the Go Trout build or answer without calendar access.")
        default:
            throw Sandbox.err("unknown tool: \"\(name)\"")
        }
    }

    // MARK: - Paths

    private func resolveSafe(_ path: String) throws -> String {
        let ws = URL(fileURLWithPath: workspace).standardizedFileURL.path
        let abs: String
        if path.hasPrefix("/") {
            abs = URL(fileURLWithPath: path).standardizedFileURL.path
        } else {
            abs = URL(fileURLWithPath: ws).appendingPathComponent(path).standardizedFileURL.path
        }
        guard abs == ws || abs.hasPrefix(ws + "/") else {
            throw Sandbox.err("BLOCKED: path \"\(path)\" is outside the workspace — access denied")
        }
        let resolved = URL(fileURLWithPath: abs).resolvingSymlinksInPath().path
        guard resolved == ws || resolved.hasPrefix(ws + "/") else {
            throw Sandbox.err("BLOCKED: path \"\(path)\" resolves outside the workspace — access denied")
        }
        let lower = abs.lowercased()
        for pattern in Sandbox.sensitiveBlocks where lower.contains(pattern) {
            throw Sandbox.err("BLOCKED: path \"\(path)\" matches sensitive pattern \"\(pattern)\" — access denied")
        }
        return abs
    }

    private func materialize(_ abs: String) throws {
        guard let sandbox, let rel = sandbox.relPath(abs) else { return }
        try sandbox.materialize(rel)
    }

    private func readFile(_ path: String) throws -> String {
        let abs = try resolveSafe(path)
        try materialize(abs)
        let data = try Data(contentsOf: URL(fileURLWithPath: abs))
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(decoding: data, as: UTF8.self)
    }

    private func writeFile(_ path: String, _ content: String) throws -> String {
        let abs = try resolveSafe(path)
        try materialize(abs)
        let fm = FileManager.default
        try fm.createDirectory(atPath: (abs as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: URL(fileURLWithPath: abs), options: .atomic)
        let ws = workspace.hasSuffix("/") ? workspace : workspace + "/"
        if abs.hasPrefix(ws) { written.append(String(abs.dropFirst(ws.count))) }
        return "wrote \(content.utf8.count) bytes → \(path)"
    }

    private func listFiles(_ path: String) throws -> String {
        let dir: String
        if path.isEmpty || path == "." {
            dir = workspace
        } else {
            dir = try resolveSafe(path)
            try materialize(dir)
        }
        let entries = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
        if entries.isEmpty { return "(empty directory)" }
        var lines: [String] = []
        for name in entries {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: dir + "/" + name, isDirectory: &isDir)
            lines.append((isDir.boolValue ? "d " : "  ") + name)
        }
        return lines.joined(separator: "\n")
    }

    private func createDirectory(_ path: String) throws -> String {
        let abs = try resolveSafe(path)
        try FileManager.default.createDirectory(atPath: abs, withIntermediateDirectories: true)
        return "created: \(path)"
    }

    private func importFolder(_ path: String, name: String) throws -> String {
        guard let sandbox else { throw Sandbox.err("import_folder is only available in sandbox mode") }
        let (rel, count) = try sandbox.importFolder(target: path, name: name)
        return "Imported \(count) file(s) from \(path) into \(rel). Use read_file/write_file/list_files with paths under \(rel). Changes are reviewed and approved back to \(path)."
    }

    // MARK: - Commands

    private func runCommand(_ command: String) throws -> String {
        guard let sandbox else { throw Sandbox.err("No sandbox available") }
        try sandbox.materializeAll()
        let lower = command.lowercased()
        for blocked in Self.dangerousPatterns where lower.contains(blocked.lowercased()) {
            throw Sandbox.err("BLOCKED: command contains dangerous pattern \"\(blocked)\" — denied")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", command]
        proc.currentDirectoryURL = URL(fileURLWithPath: sandbox.dir)
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = sandbox.dir + "/.task-agent-cache"
        proc.environment = env
        let outURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("trout-cmd-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(atPath: env["HOME"]!, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: outURL)
        proc.standardOutput = handle
        proc.standardError = handle
        proc.standardInput = FileHandle.nullDevice

        let finished = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in finished.signal() }
        try proc.run()
        let waited = finished.wait(timeout: .now() + 30)
        if waited == .timedOut && proc.isRunning {
            proc.terminate()
            _ = finished.wait(timeout: .now() + 1)
        }
        try? handle.close()
        let data = (try? Data(contentsOf: outURL)) ?? Data()
        try? FileManager.default.removeItem(at: outURL)
        var output = String(decoding: data, as: UTF8.self)
        if output.count > 20000 { output = String(output.prefix(20000)) + "\n… (truncated)" }
        while output.hasSuffix("\n") { output.removeLast() }
        if waited == .timedOut && proc.terminationStatus != 0 {
            let msg = output.isEmpty ? "" : output + "\n"
            throw Sandbox.err(msg + "command timed out after 30s")
        }
        if proc.terminationStatus != 0 {
            let msg = output.isEmpty ? "command failed: exit status \(proc.terminationStatus)" : output + "\ncommand failed: exit status \(proc.terminationStatus)"
            throw Sandbox.err(msg)
        }
        return output.isEmpty ? "(no output)" : output
    }

    // MARK: - Host search

    private func searchHostFiles(query: String, root: String, kind: String, maxResults: Int) throws -> String {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { throw Sandbox.err("query is required") }
        let home = Paths.home.resolvingSymlinksInPath().path
        let base: String
        if root.trimmingCharacters(in: .whitespaces).isEmpty {
            base = home
        } else {
            base = URL(fileURLWithPath: Paths.expandPath(root)).resolvingSymlinksInPath().path
        }
        guard base == home || base.hasPrefix(home + "/") || base.hasPrefix("/Volumes/") else {
            throw Sandbox.err("search root must be inside \(home) or /Volumes")
        }
        let cap = max(1, min(maxResults <= 0 ? 20 : maxResults, 100))
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        proc.arguments = ["-onlyin", base, "kMDItemFSName == '*\(q)*'c"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        var results: [String] = []
        for path in lines {
            guard results.count < cap else { break }
            if path.contains("/Library/") || path.contains("/Applications/") { continue }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            let lowerKind = kind.lowercased()
            if lowerKind == "dir" && !isDir.boolValue { continue }
            if lowerKind == "file" && isDir.boolValue { continue }
            results.append(isDir.boolValue ? "d  \(path)" : "f  \(path)")
        }
        if results.isEmpty { return "No matches for \"\(q)\" under \(base)." }
        return "Matches for \"\(q)\" under \(base):\n" + results.joined(separator: "\n")
    }

    // MARK: - Skills

    private func skills() -> [Skill] {
        if !skillsLoaded {
            cachedSkills = SkillStore.load()
            skillsLoaded = true
        }
        return cachedSkills
    }

    private func listSkills() -> String {
        let list = skills()
        var lines = ["Installed skills (\(list.count)) in \(Paths.skillsDir.path):"]
        if list.isEmpty { lines.append("- (none — add a .qmd file to the skills directory)") }
        for s in list {
            var line = "- \(s.name) — \(s.description)"
            if !s.triggers.isEmpty { line += " (triggers: \(s.triggers.joined(separator: ", ")))" }
            if s.chunks.isEmpty { line += " [prompt only]" }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    private func runSkill(_ name: String, query: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Sandbox.err("skill name is required") }
        let list = skills()
        guard let skill = list.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            let names = list.map { $0.name }.joined(separator: ", ")
            throw Sandbox.err(names.isEmpty ? "unknown skill \"\(trimmed)\": no loadable skills are installed" :
                "unknown skill \"\(trimmed)\"; available: \(names)")
        }
        if skill.chunks.isEmpty && skill.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw Sandbox.err("skill \"\(skill.name)\" has no shell chunks and no prompt body")
        }
        let quoted = "'" + query.replacingOccurrences(of: "'", with: "'\\''") + "'"
        var parts: [String] = []
        for (idx, chunk) in skill.chunks.enumerated() {
            let source = chunk.source.replacingOccurrences(of: "{query}", with: quoted)
            do {
                parts.append(try runCommand(source))
            } catch {
                throw Sandbox.err("skill \"\(skill.name)\" chunk \(idx + 1) failed: \(error.localizedDescription)")
            }
        }
        let body = skill.body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty {
            parts.insert(body.replacingOccurrences(of: "{input}", with: query)
                            .replacingOccurrences(of: "{query}", with: query), at: 0)
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Schemas

    private func allSchemas() -> [ToolSpec] {
        func prop(_ type: String, _ description: String) -> [String: Any] {
            ["type": type, "description": description]
        }
        return [
            ToolSpec(name: "read_file", description: "Read a file from the workspace.",
                     properties: ["path": prop("string", "Path relative to workspace root.")], required: ["path"]),
            ToolSpec(name: "write_file", description: "Write a file, creating parent directories as needed.",
                     properties: [
                        "path": prop("string", "Path relative to workspace root; use projects/<name>/<file> for code."),
                        "content": prop("string", "Full file content."),
                     ], required: ["path", "content"]),
            ToolSpec(name: "run_command", description: "Run a shell command in the workspace. 30s timeout.",
                     properties: ["command": prop("string", "Shell command to execute.")], required: ["command"]),
            ToolSpec(name: "list_files", description: "List files and directories at a path.",
                     properties: ["path": prop("string", "Relative path, empty for root.")], required: []),
            ToolSpec(name: "create_directory", description: "Create a directory and parents.",
                     properties: ["path": prop("string", "Relative path to create.")], required: ["path"]),
            ToolSpec(name: "search_files",
                     description: "Search the real computer for files or directories by name (read-only). Use this to find a project directory. Defaults to your home directory.",
                     properties: [
                        "query": prop("string", "Name or glob to match, e.g. \"my-project\"."),
                        "root": prop("string", "Optional absolute directory to search under."),
                        "kind": prop("string", "Optional: dir, file, or any (default any)."),
                        "max_results": prop("integer", "Maximum matches, default 20, cap 100."),
                     ], required: ["query"]),
            ToolSpec(name: "import_folder",
                     description: "Copy a real folder into the sandbox workspace so you can read, edit, and run commands in it. Approved changes are written back to the original folder.",
                     properties: [
                        "path": prop("string", "Absolute path of the folder to import."),
                        "name": prop("string", "Optional folder name inside the sandbox."),
                     ], required: ["path"]),
            ToolSpec(name: "web_search", description: "Search Google; returns title/URL/snippet. Pair with fetch_page for full content.",
                     properties: ["query": prop("string", "Search query.")], required: ["query"]),
            ToolSpec(name: "fetch_page", description: "Fetch a URL's text content, optionally filtered by query.",
                     properties: [
                        "url": prop("string", "URL to fetch."),
                        "query": prop("string", "Optional term to filter to relevant sections."),
                     ], required: ["url"]),
            ToolSpec(name: "list_skills", description: "List reusable .qmd skills installed in the skills directory.",
                     properties: [:], required: []),
            ToolSpec(name: "run_skill", description: "Run an installed .qmd skill by name.",
                     properties: [
                        "name": prop("string", "Skill name."),
                        "query": prop("string", "Optional input passed to the skill as {query} or {input}."),
                     ], required: ["name"]),
            ToolSpec(name: "list_calendar_events", description: "List upcoming Google Calendar events.",
                     properties: ["days": prop("integer", "Days ahead to look. Default 7.")], required: []),
            ToolSpec(name: "create_calendar_event", description: "Create a Google Calendar event.",
                     properties: [
                        "title": prop("string", "Event title."),
                        "start": prop("string", "Start, RFC3339."),
                        "end": prop("string", "End, RFC3339."),
                        "description": prop("string", "Optional description."),
                        "location": prop("string", "Optional location."),
                        "attendees": prop("string", "Comma-separated emails to invite."),
                     ], required: ["title", "start", "end"]),
            ToolSpec(name: "update_calendar_event", description: "Edit an existing event by ID.",
                     properties: [
                        "event_id": prop("string", "Event ID from list_calendar_events."),
                        "title": prop("string", "New title."),
                        "start": prop("string", "New start, RFC3339."),
                        "end": prop("string", "New end, RFC3339."),
                        "description": prop("string", "New description."),
                        "location": prop("string", "New location."),
                        "attendees": prop("string", "Comma-separated emails."),
                     ], required: ["event_id"]),
        ]
    }
}

extension Sandbox {
    typealias NSErrorType = NSError
}
