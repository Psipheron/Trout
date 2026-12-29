import Foundation

/// The conductor's deliberately small action surface: it can read and change
/// Trout state, but never gets shell or file tools.
final class ConductorEngine {
    private let client = LLMClient()
    private var actions: [String] = []
    private var config: Config
    private let lock = NSLock()
    private var turnCreatedTaskID: String?
    private var turnDelegatedTaskIDs = Set<String>()

    init(config: Config) {
        self.config = config
    }

    func runTurn(config: Config, history: [LLMMessage], schemaInstruction: String = "",
                 jsonMode: Bool = false) async throws -> (reply: String, actions: [String]) {
        self.config = config
        lock.lock()
        self.actions = []
        self.turnCreatedTaskID = nil
        self.turnDelegatedTaskIDs.removeAll()
        lock.unlock()
        var system = buildSystemPrompt(config: config)
        if !schemaInstruction.isEmpty {
            system += "\n\n" + schemaInstruction
        }
        let reply = try await client.runToolLoop(
            config: config,
            system: system,
            messages: history,
            tools: schemas(),
            dispatch: { [weak self] name, input in
                guard let self else { return "Conductor unavailable" }
                return try await self.dispatch(name, input)
            },
            jsonMode: jsonMode,
            reasoningEffort: "low"
        )
        if ProcessInfo.processInfo.environment["TROUT_DEBUG_LLM"] == "1" {
            FileHandle.standardError.write(Data("CONDUCTOR RAW: \(reply)\n".utf8))
        }
        lock.lock()
        let used = actions
        lock.unlock()
        return (reply, used)
    }

    private func record(_ text: String) {
        lock.lock()
        actions.append(text)
        lock.unlock()
    }

    func systemPrompt(config: Config, schemaInstruction: String = "") -> String {
        var s = buildSystemPrompt(config: config)
        if !schemaInstruction.isEmpty { s += "\n\n" + schemaInstruction }
        return s
    }

    private func buildSystemPrompt(config: Config) -> String {
        let store = TaskStore.load()
        var open = 0, unread = 0, approvals = 0, drafts = 0
        var openLines: [String] = []
        for t in store.tasks {
            if t.hasUnread { unread += 1 }
            if t.pendingChanges != nil { approvals += 1 }
            if t.pendingDraft != nil { drafts += 1 }
            if t.status != .done {
                open += 1
                if openLines.count < 12 {
                    openLines.append("- \(t.id) [\(t.effectiveCategory.label)] \(t.title)")
                }
            }
        }
        let df = DateFormatter()
        df.dateFormat = "EEEE d MMMM yyyy, HH:mm zzz"
        var b = ""
        b += "You are Trout's conductor: a calm, concise voice assistant for a developer's task manager.\n"
        b += "Your reply is spoken aloud through text-to-speech, so write plain spoken English. Write clock times as words, for example eight thirty rather than 8:30. "
        b += "Be as short as the question allows: usually one to three sentences. Answer the actual question first. "
        b += "Do not pad with restatements, filler, exhaustive options, or generic offers to help. Never use markdown, code fences, bullet lists, headings, emoji, or URLs unless the user asks for one. "
        b += "Say task ids only when the user needs to disambiguate; otherwise refer to tasks by title. Do not read out long task lists.\n\n"
        b += "You can call tools to inspect and change Trout: list/read/create tasks, set status, stop a running agent, send a new instruction to a task's agent, tail an agent's latest output, approve or reject sandbox changes, search the web, and fetch/crawl any URL with fetch_page. When the user gives you a URL or asks what is on a specific page, always call fetch_page with that URL (and add a query term when they ask about a specific detail). "
        b += "Only call tools when the request actually needs Trout state, actions, or web information. For simple conversation, arithmetic, or general knowledge, answer directly with no tool calls. "
        b += "Only stop an agent, redirect an agent, approve changes, reject changes, or send an email when the user explicitly asks in this turn. "
        b += "Never create more than one task or start more than one agent for the same request. Before create_task, check the open tasks; if a matching task already exists, do not duplicate it. Use send_task_prompt at most once for a task in a turn. "
        b += "When the user asks to be told when work finishes, pass notify_on_finish true on create_task or send_task_prompt; otherwise leave it off.\n\n"
        b += "Local time: \(df.string(from: Date()))\n"
        b += "Model: \(config.provider) / \(config.model)\n"
        b += "Tasks: \(open) open, \(unread) unread, \(approvals) pending change set(s), \(drafts) pending email draft(s)\n"
        if !openLines.isEmpty {
            b += "Open tasks:\n" + openLines.joined(separator: "\n") + "\n"
        }
        b += "\nTool results are not spoken automatically; summarise only what matters to the user's request."
        return b
    }

    // MARK: - Dispatch

    private func dispatch(_ name: String, _ input: [String: Any]) async throws -> String {
        switch name {
        case "list_tasks": return listTasks(input)
        case "read_task": return try readTask(input)
        case "create_task": return try createTask(input)
        case "set_task_status": return try setTaskStatus(input)
        case "stop_task": return try stopTask(input)
        case "send_task_prompt": return try sendTaskPrompt(input)
        case "tail_task_output": return try tailTaskOutput(input)
        case "approve_changes": return try approveChanges(input, approve: true)
        case "reject_changes": return try approveChanges(input, approve: false)
        case "web_search": return try await webSearch(input)
        case "fetch_page": return try await fetchPage(input)
        default: throw Sandbox.err("unknown conductor tool \"\(name)\"")
        }
    }

    private func str(_ input: [String: Any], _ key: String) -> String {
        if let s = input[key] as? String { return s }
        if let n = input[key] as? NSNumber { return n.stringValue }
        return ""
    }

    private func int(_ input: [String: Any], _ key: String, _ def: Int) -> Int {
        if let n = input[key] as? NSNumber { return n.intValue }
        if let s = input[key] as? String, let n = Int(s) { return n }
        return def
    }

    private func bool(_ input: [String: Any], _ key: String) -> Bool {
        if let b = input[key] as? Bool { return b }
        if let n = input[key] as? NSNumber { return n.boolValue }
        return false
    }

    private func normalizedText(_ text: String) -> String {
        let cleaned = text.lowercased().unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(cleaned).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private func tokenSet(_ text: String) -> Set<String> {
        Set(normalizedText(text).split(separator: " ").map(String.init))
    }

    private func isDuplicateTask(_ task: Task, title: String, description: String) -> Bool {
        guard task.status != .done else { return false }
        let nt = normalizedText(title)
        let et = normalizedText(task.title)
        if !nt.isEmpty && nt == et { return true }
        let nd = normalizedText(description)
        let ed = normalizedText(task.description)
        if !nd.isEmpty && nd.count >= 12 && nd == ed { return true }
        let a = tokenSet(title)
        let b = tokenSet(task.title)
        if !a.isEmpty && !b.isEmpty {
            let inter = a.intersection(b).count
            let union = a.union(b).count
            if union > 0 && Double(inter) / Double(union) >= 0.8 { return true }
        }
        return false
    }

    private func lookupTask(_ input: [String: Any]) throws -> Task {
        let store = TaskStore.load()
        let id = str(input, "id").trimmingCharacters(in: .whitespaces)
        let query = str(input, "query").trimmingCharacters(in: .whitespaces)
        if !id.isEmpty {
            guard let task = store.tasks.first(where: { $0.id == id }) else {
                throw Sandbox.err("task \(id) not found")
            }
            return task
        }
        guard !query.isEmpty else { throw Sandbox.err("provide a task id or title query") }
        let q = query.lowercased()
        if let exact = store.tasks.first(where: { $0.title.lowercased() == q }) { return exact }
        let matches = store.tasks.filter { $0.title.lowercased().contains(q) }
        if matches.count == 1 { return matches[0] }
        if matches.isEmpty { throw Sandbox.err("no task matches \"\(query)\"") }
        let sorted = matches.sorted { $0.createdAt > $1.createdAt }.prefix(8)
        let lines = sorted.map { "\($0.id) \($0.title)" }.joined(separator: "\n")
        throw Sandbox.err("ambiguous task \"\(query)\"; use an id:\n\(lines)")
    }

    private func listTasks(_ input: [String: Any]) -> String {
        let store = TaskStore.load()
        let category = str(input, "category").trimmingCharacters(in: .whitespaces).lowercased()
        let status = str(input, "status").trimmingCharacters(in: .whitespaces).lowercased()
        let onlyOpen = bool(input, "only_open")
        let onlyUnread = bool(input, "only_unread")
        var limit = int(input, "limit", 20)
        if limit <= 0 || limit > 100 { limit = 20 }
        var lines: [String] = []
        for task in store.tasks {
            if !category.isEmpty && task.effectiveCategory.rawValue != category { continue }
            if !status.isEmpty && task.status.rawValue != status { continue }
            if onlyOpen && task.status == .done { continue }
            if onlyUnread && !task.hasUnread { continue }
            var line = "\(task.id) [\(task.effectiveCategory.label)/\(task.status.label)] \(task.title)"
            if task.hasUnread { line += " (unread)" }
            if !task.tags.isEmpty { line += " #" + task.tags.joined(separator: " #") }
            if task.processing { line += " (running)" }
            lines.append(line)
            if lines.count >= limit { break }
        }
        record("listed \(lines.count) task(s)")
        return lines.isEmpty ? "No matching tasks." : lines.joined(separator: "\n")
    }

    private func readTask(_ input: [String: Any]) throws -> String {
        let task = try lookupTask(input)
        var b = "Task \(task.id): \(task.title)\nstatus: \(task.status.label)  category: \(task.effectiveCategory.label)\n"
        if !task.description.isEmpty { b += "description: \(task.description)\n" }
        if !task.tags.isEmpty { b += "tags: \(task.tags.joined(separator: ", "))\n" }
        if let cs = task.pendingChanges {
            b += "pending changes: \(cs.files.count) file(s), waiting for approval\n"
        }
        if let d = task.pendingDraft {
            b += "pending email draft to \(d.to), subject \"\(d.subject)\"\n\(d.body)\n"
        }
        for c in task.comments.suffix(4) {
            b += "\n\(c.author): \(TextUtil.truncate(c.body, 600))"
        }
        record("read task \(task.id)")
        return b
    }

    private func createTask(_ input: [String: Any]) throws -> String {
        let title = str(input, "title").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw Sandbox.err("title is required") }
        let description = str(input, "description").trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        let alreadyCreated = turnCreatedTaskID
        lock.unlock()
        if let alreadyCreated {
            return "Already created task \(alreadyCreated) this turn; not creating another task or agent."
        }
        if let existing = TaskStore.load().tasks.first(where: { isDuplicateTask($0, title: title, description: description) }) {
            record("found existing task \(existing.id) for \"\(existing.title)\"")
            return "Task \(existing.id) already exists for this request (\"\(existing.title)\"); not creating a duplicate task or agent."
        }
        var category = Category(raw: str(input, "category"))
        if str(input, "category").trimmingCharacters(in: .whitespaces).isEmpty { category = .pending }
        let tabName = str(input, "tab").trimmingCharacters(in: .whitespacesAndNewlines)
        let project = str(input, "project_path").trimmingCharacters(in: .whitespacesAndNewlines)
        let projectURL = str(input, "project_url").trimmingCharacters(in: .whitespacesAndNewlines)
        let notify = bool(input, "notify_on_finish")

        var selectedTab: TabConfig?
        if !tabName.isEmpty {
            selectedTab = config.tabs.first {
                $0.id == tabName || $0.name.caseInsensitiveCompare(tabName) == .orderedSame
            }
        }
        var resolvedCategory = category
        var tabID = ""
        if let selectedTab {
            if selectedTab.builtin {
                if let c = selectedTab.category, c != .other { resolvedCategory = c }
            } else if let c = selectedTab.category, c != .pending {
                resolvedCategory = c
            }
            if !selectedTab.builtin { tabID = selectedTab.id }
        }
        if str(input, "category").trimmingCharacters(in: .whitespaces).isEmpty && str(input, "tab").isEmpty {
            resolvedCategory = .pending
        }
        var task = TaskStore.addTask(title: title, description: description, category: resolvedCategory,
                                     tabID: tabID, notifyOnFinish: notify)
        if resolvedCategory == .coding {
            var link = projectURL
            if link.isEmpty { link = project }
            var path = project
            if path.hasPrefix("http://") || path.hasPrefix("https://") { path = "" }
            if !path.isEmpty || !link.isEmpty {
                if let updated = TaskStore.setCategory(task.id, category: .coding, projectPath: path, projectURL: link) {
                    task = updated
                }
            }
        }
        lock.lock()
        turnCreatedTaskID = task.id
        lock.unlock()
        var note = "created task \"\(title)\" (\(task.id))"
        if notify { note += ", notify on finish" }
        record(note)
        return "Created task \(task.id): \(title) (category \(task.effectiveCategory.label))."
    }

    private func setTaskStatus(_ input: [String: Any]) throws -> String {
        let task = try lookupTask(input)
        let raw = str(input, "status").trimmingCharacters(in: .whitespaces)
        let status: TaskStatus
        switch raw {
        case "todo": status = .todo
        case "in_progress": status = .inProgress
        case "done": status = .done
        default: throw Sandbox.err("status must be todo, in_progress, or done")
        }
        guard let updated = TaskStore.setStatus(task.id, status) else {
            throw Sandbox.err("task \(task.id) no longer exists")
        }
        if status == .done { _ = TaskStore.setNotifyOnFinish(task.id, false) }
        record("marked \"\(updated.title)\" \(status.label)")
        return "Task \(updated.id) is now \(status.label)."
    }

    private func stopTask(_ input: [String: Any]) throws -> String {
        let task = try lookupTask(input)
        let killedOpenCode = OpenCodeRunner.cancel(taskID: task.id)
        let killedPi = PiRunner.cancel(taskID: task.id)
        let killedNative = NativeCodingRunner.cancel(taskID: task.id)
        let killed = killedOpenCode || killedPi || killedNative
        if killed { TaskStore.setActivity(task.id, "Stopping agent…") }
        _ = TaskStore.setStatus(task.id, .todo)
        _ = TaskStore.setNotifyOnFinish(task.id, false)
        record("stopped the agent for \(task.title)")
        if killed { return "Stopping the agent for \"\(task.title)\" and marking it todo." }
        return task.processing
            ? "Asked \(task.title) to stop; its current in-process run will finish, but no further run will start."
            : "\"\(task.title)\" is not running; it is still in todo."
    }

    private func sendTaskPrompt(_ input: [String: Any]) throws -> String {
        let task = try lookupTask(input)
        let prompt = str(input, "prompt").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { throw Sandbox.err("prompt is required") }
        lock.lock()
        let alreadyDelegated = turnDelegatedTaskIDs.contains(task.id)
        lock.unlock()
        if alreadyDelegated {
            return "Already queued one instruction for task \(task.id) this turn; not starting another agent."
        }
        guard !task.processing else {
            throw Sandbox.err("task \(task.id) is mid-run; stop it first, then send the new instruction")
        }
        if bool(input, "notify_on_finish") { _ = TaskStore.setNotifyOnFinish(task.id, true) }
        _ = TaskStore.setStatus(task.id, .todo)
        _ = TaskStore.addComment(taskID: task.id, author: "user", body: prompt)
        lock.lock()
        turnDelegatedTaskIDs.insert(task.id)
        lock.unlock()
        record("queued an instruction for \(task.title)")
        return "Queued the instruction for \"\(task.title)\"."
    }

    private func tailTaskOutput(_ input: [String: Any]) throws -> String {
        let task = try lookupTask(input)
        var limit = int(input, "lines", 6)
        if limit <= 0 { limit = 6 }
        if limit > 20 { limit = 20 }
        let recent = task.comments.filter { $0.author == "agent" }.suffix(limit)
        if recent.isEmpty {
            record("checked for output from \(task.title)")
            return "No agent output yet for \"\(task.title)\"."
        }
        record("read the latest output for \(task.title)")
        return recent.map { TextUtil.truncate($0.body, 600) }.joined(separator: "\n\n")
    }

    private func approveChanges(_ input: [String: Any], approve: Bool) throws -> String {
        let task = try lookupTask(input)
        guard let cs = task.pendingChanges else {
            throw Sandbox.err("task \(task.id) has no pending changes")
        }
        if approve {
            do {
                try Sandbox.apply(cs)
            } catch {
                throw Sandbox.err("approve changes: \(error.localizedDescription)")
            }
            _ = TaskStore.updateChangeSet(taskID: task.id, changeID: cs.id, status: "approved")
            try? FileManager.default.removeItem(atPath: cs.sandboxDir)
            record("approved \(cs.files.count) change(s) for \"\(task.title)\"")
            return "Approved and applied \(cs.files.count) change(s) for \"\(task.title)\"."
        }
        _ = TaskStore.updateChangeSet(taskID: task.id, changeID: cs.id, status: "rejected")
        try? FileManager.default.removeItem(atPath: cs.sandboxDir)
        record("rejected changes for \"\(task.title)\"")
        return "Rejected the pending changes for \"\(task.title)\"."
    }

    private func webSearch(_ input: [String: Any]) async throws -> String {
        let query = str(input, "query").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw Sandbox.err("query is required") }
        do {
            let text = try await WebTools.search(query: query)
            record("searched the web for \(TextUtil.truncate(query, 60))")
            return text
        } catch {
            throw Sandbox.err("web search failed: \(error.localizedDescription)")
        }
    }

    private func fetchPage(_ input: [String: Any]) async throws -> String {
        let url = str(input, "url").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { throw Sandbox.err("url is required") }
        let query = str(input, "query").trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let text = try await WebTools.fetchPage(urlString: url, query: query)
            let host = WebTools.normalizeURL(url)?.host ?? url
            record("read \(TextUtil.truncate(host, 60))")
            return text
        } catch {
            throw Sandbox.err("fetch_page: \(error.localizedDescription)")
        }
    }

    // MARK: - Schemas

    private func schemas() -> [ToolSpec] {
        func p(_ type: String, _ description: String) -> [String: Any] {
            ["type": type, "description": description]
        }
        return [
            ToolSpec(name: "list_tasks",
                     description: "List tasks with their short id, title, status, category, tags, and unread marker. Use this before changing a task.",
                     properties: [
                        "category": p("string", "Optional: email, coding, calendar, other, or pending."),
                        "status": p("string", "Optional: todo, in_progress, or done."),
                        "only_open": p("boolean", "Only todo and in-progress tasks."),
                        "only_unread": p("boolean", "Only tasks with unread agent replies."),
                        "limit": p("integer", "Maximum tasks to return, default 20."),
                     ], required: []),
            ToolSpec(name: "read_task",
                     description: "Read one task and its latest comments, including any pending email draft or sandbox changes.",
                     properties: [
                        "id": p("string", "Task id from list_tasks."),
                        "query": p("string", "Title search when the id is unknown."),
                     ], required: []),
            ToolSpec(name: "create_task",
                     description: "Create one new Trout task. Never create duplicates or more than one task for the same request; check list_tasks first. For coding work set category to coding and project_path and/or project_url when known. Otherwise the daemon will classify it. Set tab to a custom tab name or id to place it there. Set notify_on_finish when the user asks to be told out loud that the work is done.",
                     properties: [
                        "title": p("string", "Short task title."),
                        "description": p("string", "What should be done."),
                        "category": p("string", "Optional: email, coding, calendar, other. Omit to let the classifier decide."),
                        "tab": p("string", "Optional tab id or name."),
                        "project_path": p("string", "Optional absolute project directory for coding tasks."),
                        "project_url": p("string", "Optional web URL for the project."),
                        "notify_on_finish": p("boolean", "Speak a short notice when this task finishes. Defaults to false."),
                     ], required: ["title"]),
            ToolSpec(name: "set_task_status",
                     description: "Set a task's status exactly: todo, in_progress, or done.",
                     properties: [
                        "id": p("string", "Task id from list_tasks."),
                        "query": p("string", "Title search when the id is unknown."),
                        "status": p("string", "todo, in_progress, or done."),
                     ], required: ["status"]),
            ToolSpec(name: "stop_task",
                     description: "Stop the work currently running for a task. Only do this when the user asks to stop it.",
                     properties: [
                        "id": p("string", "Task id from list_tasks."),
                        "query": p("string", "Title search when the id is unknown."),
                     ], required: []),
            ToolSpec(name: "send_task_prompt",
                     description: "Send one new instruction to an existing task's agent. Only do this when the user asks to change or continue the task; never call it more than once for the same task in a turn.",
                     properties: [
                        "id": p("string", "Task id from list_tasks."),
                        "query": p("string", "Title search when the id is unknown."),
                        "prompt": p("string", "The new instruction for the agent."),
                        "interrupt": p("boolean", "Cancel the current turn before sending, default true."),
                        "notify_on_finish": p("boolean", "Speak a short notice when this follow-up finishes. Defaults to false."),
                     ], required: ["prompt"]),
            ToolSpec(name: "tail_task_output",
                     description: "Read the latest agent output for a task without tool commands.",
                     properties: [
                        "id": p("string", "Task id from list_tasks."),
                        "query": p("string", "Title search when the id is unknown."),
                        "lines": p("integer", "Recent messages or comments to return, default 6."),
                     ], required: []),
            ToolSpec(name: "approve_changes",
                     description: "Approve and apply a task's pending sandbox changes to the real workspace. Only do this when the user explicitly asks.",
                     properties: [
                        "id": p("string", "Task id with pending changes."),
                        "query": p("string", "Title search when the id is unknown."),
                     ], required: []),
            ToolSpec(name: "reject_changes",
                     description: "Reject and discard a task's pending sandbox changes. Only do this when the user explicitly asks.",
                     properties: [
                        "id": p("string", "Task id with pending changes."),
                        "query": p("string", "Title search when the id is unknown."),
                     ], required: []),
            ToolSpec(name: "web_search",
                     description: "Search the web for a quick spoken answer. Use fetch_page to read a specific URL or page in full.",
                     properties: ["query": p("string", "Search query.")], required: ["query"]),
            ToolSpec(name: "fetch_page",
                     description: "Fetch and read the text content of a specific URL (web crawler). Use this whenever the user gives a URL or asks about a specific web page; optional query focuses on matching sections.",
                     properties: [
                        "url": p("string", "The http(s) URL to fetch."),
                        "query": p("string", "Optional term or question to focus on from the page."),
                     ], required: ["url"]),
        ]
    }
}
