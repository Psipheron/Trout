import Foundation

/// Native Swift port of Trout's task agent loop: classification, lazy sandbox,
/// scoped tools, approval checkpoints, and comment threading.
final class AgentRunner {
    static let shared = AgentRunner()

    private let lock = NSLock()
    private var inFlight = Set<String>()
    private let client = LLMClient()

    private init() {}

    func isRunning(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return inFlight.contains(id)
    }

    private func claim(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if inFlight.contains(id) { return false }
        inFlight.insert(id)
        return true
    }

    private func release(_ id: String) {
        lock.lock()
        inFlight.remove(id)
        lock.unlock()
    }

    /// One full task run. Safe to call from any task; returns when the task's
    /// comment (and optional pending change set) has been written.
    func process(taskID: String, config: Config) async {
        guard claim(taskID) else { return }
        defer { release(taskID) }

        guard var task = TaskStore.load().tasks.first(where: { $0.id == taskID }) else { return }
        if task.status == .done { return }
        if task.status != .inProgress {
            task.status = .inProgress
            _ = TaskStore.setStatus(taskID, .inProgress)
        }

        if let pending = task.pendingChanges {
            _ = pending
            _ = TaskStore.addComment(taskID: taskID, author: "agent",
                                     body: "*Waiting for you to approve or reject the pending changes before the next run.*")
            TaskStore.queueFinishNotice(taskID: taskID, kind: "approval",
                                        message: "\(task.title) has changes waiting for approval.")
            return
        }

        if task.effectiveCategory == .pending {
            do {
                let result = try await classify(task: task, config: config.configForTab(config.tabForTask(task)))
                task = TaskStore.setCategory(taskID, category: result.category,
                                             projectPath: result.path, projectURL: result.url) ?? task
                task.category = result.category
                task.projectPath = result.path.isEmpty ? task.projectPath : result.path
                task.projectURL = result.url.isEmpty ? task.projectURL : result.url
            } catch {
                _ = TaskStore.addComment(taskID: taskID, author: "agent",
                                         body: "*Could not classify this request, so no tools were run. Reply to retry classification.*\n\n`\(error.localizedDescription)`")
                TaskStore.queueFinishNotice(taskID: taskID, kind: "failed",
                                            message: "I couldn't classify \(task.title): \(error.localizedDescription)")
                _ = TaskStore.setStatus(taskID, .todo)
                return
            }
        }

        let tab = config.tabForTask(task)
        let runConfig = config.configForTab(tab)

        // Coding tasks use the native Swift backend by default. OpenCode is
        // only used when explicitly selected in Settings.
        if task.effectiveCategory == .coding {
            if runConfig.codingBackend == "pi" {
                if let binary = PiRunner.findBinary(custom: runConfig.piBinary) {
                    await runPi(task: task, config: runConfig, binary: binary)
                    return
                }
                let msg = "pi binary not found. Install Pi or set the Pi binary path in Settings."
                _ = TaskStore.addComment(taskID: taskID, author: "agent", body: "*Pi coding error: \(msg)*")
                TaskStore.queueFinishNotice(taskID: taskID, kind: "failed",
                                            message: "I couldn't finish \(task.title): \(msg)")
                _ = TaskStore.setStatus(taskID, .todo)
                return
            }
            if runConfig.codingBackend != "opencode" {
                await runNativeCoding(task: task, config: runConfig)
                return
            }
            if let binary = OpenCodeRunner.findBinary(custom: runConfig.opencodeBinary) {
                await runOpenCode(task: task, config: runConfig, binary: binary)
                return
            }
        }

        let workspace = config.effectiveWorkDir

        let sandbox: Sandbox
        do {
            sandbox = try Sandbox(taskID: taskID, sourceDir: workspace)
        } catch {
            _ = TaskStore.addComment(taskID: taskID, author: "agent",
                                     body: "*Could not set up sandbox: \(error.localizedDescription)*")
            TaskStore.queueFinishNotice(taskID: taskID, kind: "failed",
                                        message: "I couldn't set up the sandbox for \(task.title).")
            _ = TaskStore.setStatus(taskID, .todo)
            return
        }

        let executor = WorkspaceExecutor(sandbox: sandbox, category: task.effectiveCategory, tab: tab)
        TaskStore.setProcessing(taskID, true)
        executor.onActivity = { activity in
            TaskStore.setActivity(taskID, activity)
        }
        defer { TaskStore.setProcessing(taskID, false) }

        do {
            let tools = executor.schemas()
            let system = buildAgentSystemPrompt(task: task, category: task.effectiveCategory,
                                                workspace: sandbox.dir, tab: tab, config: runConfig)
            let messages = buildMessages(task)
            let raw = try await client.runToolLoop(
                config: runConfig,
                system: system,
                messages: messages,
                tools: tools,
                dispatch: { name, input in
                    try await executor.dispatch(name, input)
                }
            )

            let stripped = stripThinkBlocks(raw)
            let (body, fileList) = parseAgentResponse(stripped)
            let (finalBody, draft) = parseEmailDraft(body)
            var files = fileList
            for f in executor.written where !files.contains(f) { files.append(f) }
            var draftToUse = draft
            if task.effectiveCategory == .email && draftToUse == nil {
                draftToUse = makeBasicDraft(for: task)
            }

            let changes: ChangeSet?
            if let valid = try? sandbox.diff() {
                changes = valid
            } else {
                changes = nil
            }
            if changes == nil { sandbox.discard() }

            var commentBody = finalBody.isEmpty ? "Done." : finalBody
            if let draft = draftToUse, draft.status == "pending", runConfig.emailMode == .summaryOnly {
                commentBody += ""
            }
            _ = TaskStore.addComment(taskID: taskID, author: "agent", body: commentBody,
                                     files: files, draft: draftToUse, changes: changes)
            _ = TaskStore.finalizeRun(taskID)
            let title = task.title
            if changes != nil {
                TaskStore.queueFinishNotice(taskID: taskID, kind: "approval",
                                            message: "\(title) has changes waiting for approval.")
            } else if draftToUse != nil {
                TaskStore.queueFinishNotice(taskID: taskID, kind: "approval",
                                            message: "\(title) has an email draft waiting for approval.")
            } else {
                TaskStore.queueFinishNotice(taskID: taskID, kind: "done",
                                            message: "Done: \(title).")
            }
        } catch {
            sandbox.discard()
            _ = TaskStore.addComment(taskID: taskID, author: "agent",
                                     body: "*Agent error: \(error.localizedDescription)*")
            TaskStore.queueFinishNotice(taskID: taskID, kind: "failed",
                                        message: "I couldn't finish \(task.title): \(error.localizedDescription)")
            _ = TaskStore.setStatus(taskID, .todo)
        }
    }

    /// Finds an explicit `~/...` or `/...` directory mentioned in a task and
    /// uses it when the classifier left projectPath empty. If the mention is a
    /// file path, its parent directory is used.
    static func explicitDirectory(in task: Task) -> String? {
        var texts = [task.title, task.description]
        if let lastUser = task.comments.last(where: { $0.author == "user" })?.body { texts.append(lastUser) }
        let fm = FileManager.default
        let pattern = "(?:~|/)[A-Za-z0-9._+@%/-]+"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        for text in texts {
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                var raw = ns.substring(with: m.range)
                while let last = raw.last, ".,:;)]}\"'".contains(last) { raw.removeLast() }
                guard !raw.isEmpty else { continue }
                let expanded = Paths.expandPath(raw)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: expanded, isDirectory: &isDir) {
                    if isDir.boolValue { return URL(fileURLWithPath: expanded).standardizedFileURL.path }
                    let parent = URL(fileURLWithPath: expanded).deletingLastPathComponent().path
                    var pDir: ObjCBool = false
                    if fm.fileExists(atPath: parent, isDirectory: &pDir), pDir.boolValue { return parent }
                }
            }
        }
        return nil
    }

    // MARK: - Native coding sessions

    private func runNativeCoding(task: Task, config: Config) async {
        let taskID = task.id
        let fm = FileManager.default
        var project = task.projectPath.trimmingCharacters(in: .whitespacesAndNewlines)
        var isDir: ObjCBool = false
        if project.isEmpty || !fm.fileExists(atPath: project, isDirectory: &isDir) || !isDir.boolValue {
            if let explicit = Self.explicitDirectory(in: task) {
                project = explicit
            } else {
                let configured = config.effectiveWorkDir
                if !configured.isEmpty { project = configured }
            }
        }
        if !project.isEmpty, !project.hasPrefix("/") {
            project = Paths.expandPath(project)
        }
        if project.isEmpty { project = Paths.defaultWorkspace.path }

        var worktree: WorktreeInfo?
        var runDirectory = project
        if config.worktreeEnabled, GitWorktreeManager.isGitRepo(project) {
            if let info = try? GitWorktreeManager.createOrReuse(project: project, taskID: taskID,
                                                                 existing: WorktreeInfo(task: task)) {
                worktree = info
                runDirectory = info.path
                TaskStore.setWorktree(taskID, repo: info.repo, path: info.path, branch: info.branch,
                                      baseBranch: info.baseBranch, baseHead: info.baseHead)
            }
        }

        let isFirst = task.comments.isEmpty
        let prompt: String
        if let last = task.comments.last, last.author == "user" {
            prompt = isFirst ? "Task: \(task.title)\n\n\(last.body)" : last.body
        } else if let lastUser = task.comments.last(where: { $0.author == "user" }) {
            prompt = lastUser.body
        } else {
            prompt = "Work autonomously on this task, make the requested changes directly, run relevant checks if useful, and finish with a concise summary."
        }
        var messages: [LLMMessage] = []
        for comment in task.comments.suffix(16) {
            let role = comment.author == "user" ? "user" : "assistant"
            let body = TextUtil.truncate(comment.body, 6000)
            if let last = messages.last, last.role == role {
                var merged = last
                merged.content += "\n\n" + body
                messages[messages.count - 1] = merged
            } else {
                messages.append(LLMMessage(role: role, content: body))
            }
        }
        if messages.isEmpty || messages.last?.role != "user" {
            messages.append(LLMMessage(role: "user", content: prompt))
        }

        TaskStore.setProcessing(taskID, true)
        TaskStore.setActivity(taskID, "Starting native coding agent…")
        defer {
            TaskStore.setProcessing(taskID, false)
            TaskStore.setActivity(taskID, "")
        }
        TaskStore.setOpenCode(taskID, session: "native", project: project)
        let result = await NativeCodingRunner.run(
            taskID: taskID,
            taskTitle: task.title,
            taskDescription: task.description,
            messages: messages,
            project: runDirectory,
            config: config,
            onActivity: { activity in TaskStore.setActivity(taskID, activity) }
        )

        var resultFiles = result.files
        if let worktree {
            let changed = GitWorktreeManager.changedPaths(worktree)
            if !changed.isEmpty {
                resultFiles = changed
            } else {
                GitWorktreeManager.discard(worktree, taskID: taskID)
                TaskStore.clearWorktree(taskID)
            }
        }
        let title = task.title
        if result.cancelled {
            _ = TaskStore.setStatus(taskID, .todo)
            _ = TaskStore.setNotifyOnFinish(taskID, false)
            return
        }
        if let error = result.error, result.text.isEmpty {
            _ = TaskStore.addComment(taskID: taskID, author: "agent", body: "*Native coding error: \(error)*")
            TaskStore.queueFinishNotice(taskID: taskID, kind: "failed",
                                        message: "I couldn't finish \(title): \(error)")
            _ = TaskStore.setStatus(taskID, .todo)
            return
        }
        var body = result.text.isEmpty ? "Done." : result.text
        if let error = result.error { body += "\n\n*Native coding note: \(error)*" }
        _ = TaskStore.addComment(taskID: taskID, author: "agent", body: body, files: resultFiles)
        _ = TaskStore.finalizeRun(taskID)
        TaskStore.queueFinishNotice(taskID: taskID, kind: "done", message: "Done: \(title).")
    }

    // MARK: - Pi coding sessions

    private func runPi(task: Task, config: Config, binary: String) async {
        let taskID = task.id
        let fm = FileManager.default
        var project = task.projectPath.trimmingCharacters(in: .whitespacesAndNewlines)
        var isDir: ObjCBool = false
        if project.isEmpty || !fm.fileExists(atPath: project, isDirectory: &isDir) || !isDir.boolValue {
            if let explicit = Self.explicitDirectory(in: task) {
                project = explicit
            } else {
                let configured = config.effectiveWorkDir
                if !configured.isEmpty { project = configured }
            }
        }
        if !project.isEmpty, !project.hasPrefix("/") {
            project = Paths.expandPath(project)
        }
        if project.isEmpty { project = Paths.defaultWorkspace.path }

        var worktree: WorktreeInfo?
        var runDirectory = project
        if config.worktreeEnabled, GitWorktreeManager.isGitRepo(project) {
            if let info = try? GitWorktreeManager.createOrReuse(project: project, taskID: taskID,
                                                                 existing: WorktreeInfo(task: task)) {
                worktree = info
                runDirectory = info.path
                TaskStore.setWorktree(taskID, repo: info.repo, path: info.path, branch: info.branch,
                                      baseBranch: info.baseBranch, baseHead: info.baseHead)
            }
        }

        let isFirst = task.comments.isEmpty
        let lastUser = task.comments.last(where: { $0.author == "user" })?.body
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prompt: String
        if lastUser.hasPrefix("/") {
            // Preserve Pi slash commands (extensions, /skill:name, prompt
            // templates) exactly as typed instead of wrapping them in task text.
            prompt = lastUser
        } else if lastUser.isEmpty && task.title.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") {
            prompt = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let last = task.comments.last, last.author == "user" {
            prompt = isFirst ? "Task: \(task.title)\n\n\(last.body)" : last.body
        } else if !lastUser.isEmpty {
            prompt = lastUser
        } else {
            prompt = "Task: \(task.title)\n\n\(task.description.isEmpty ? task.title : task.description)\n\nWork autonomously in this project, make the requested changes directly, run relevant checks if useful, and finish with a concise summary."
        }

        let sessionID = PiRunner.sessionID(for: taskID)
        _ = TaskStore.setOpenCode(taskID, session: "pi", project: project)
        OpenCodeStore.upsert(taskID: taskID, record: OpenCodeRecord(kind: "user", text: prompt))
        TaskStore.setProcessing(taskID, true)
        TaskStore.setActivity(taskID, "Starting Pi…")
        defer {
            TaskStore.setProcessing(taskID, false)
            TaskStore.setActivity(taskID, "")
        }

        let result = await PiRunner.run(
            binary: binary,
            taskID: taskID,
            taskTitle: task.title,
            prompt: prompt,
            project: runDirectory,
            worktree: worktree,
            sessionID: sessionID,
            config: config,
            onActivity: { activity in TaskStore.setActivity(taskID, activity) }
        )

        var resultFiles = result.files
        if let worktree {
            let changed = GitWorktreeManager.changedPaths(worktree)
            if !changed.isEmpty {
                resultFiles = changed
            } else {
                GitWorktreeManager.discard(worktree, taskID: taskID)
                TaskStore.clearWorktree(taskID)
            }
        }
        let title = task.title
        if result.cancelled {
            _ = TaskStore.setStatus(taskID, .todo)
            _ = TaskStore.setNotifyOnFinish(taskID, false)
            return
        }
        if let error = result.error {
            OpenCodeStore.upsert(taskID: taskID, record: OpenCodeRecord(kind: "error", text: error))
        }
        if let error = result.error, result.text.isEmpty {
            _ = TaskStore.addComment(taskID: taskID, author: "agent", body: "*Pi coding error: \(error)*")
            TaskStore.queueFinishNotice(taskID: taskID, kind: "failed",
                                        message: "I couldn't finish \(title): \(error)")
            _ = TaskStore.setStatus(taskID, .todo)
            return
        }
        var body = result.text.isEmpty ? "Done." : result.text
        if let error = result.error { body += "\n\n*Pi coding note: \(error)*" }
        _ = TaskStore.addComment(taskID: taskID, author: "agent", body: body, files: resultFiles)
        _ = TaskStore.finalizeRun(taskID)
        TaskStore.queueFinishNotice(taskID: taskID, kind: "done", message: "Done: \(title).")
    }

    // MARK: - OpenCode coding sessions

    private func runOpenCode(task: Task, config: Config, binary: String) async {
        let taskID = task.id
        let fm = FileManager.default
        var project = task.projectPath.trimmingCharacters(in: .whitespacesAndNewlines)
        var isDir: ObjCBool = false
        if project.isEmpty || !fm.fileExists(atPath: project, isDirectory: &isDir) || !isDir.boolValue {
            if let explicit = Self.explicitDirectory(in: task) {
                project = explicit
            } else {
                let configured = config.effectiveWorkDir
                if !configured.isEmpty { project = configured }
            }
        }
        if !project.isEmpty, !project.hasPrefix("/") {
            project = Paths.expandPath(project)
        }
        if project.isEmpty { project = Paths.defaultWorkspace.path }

        // Isolated git worktree per task (with MXC sandbox when available).
        var worktree: WorktreeInfo?
        var runDirectory = project
        if config.worktreeEnabled, GitWorktreeManager.isGitRepo(project) {
            if let info = try? GitWorktreeManager.createOrReuse(project: project, taskID: taskID,
                                                                 existing: WorktreeInfo(task: task)) {
                worktree = info
                runDirectory = info.path
                TaskStore.setWorktree(taskID, repo: info.repo, path: info.path, branch: info.branch,
                                      baseBranch: info.baseBranch, baseHead: info.baseHead)
            }
        }

        let sessionID = task.opencodeSession.isEmpty ? OpenCodeStore.sessionID(for: taskID) : task.opencodeSession
        _ = TaskStore.setOpenCode(taskID, session: sessionID, project: project)

        let isFirst = task.opencodeSession.isEmpty
        let prompt: String
        if let last = task.comments.last, last.author == "user" {
            prompt = isFirst ? "Task: \(task.title)\n\n\(last.body)" : last.body
        } else if let lastUser = task.comments.last(where: { $0.author == "user" }) {
            prompt = lastUser.body
        } else {
            prompt = "Task: \(task.title)\n\n\(task.description.isEmpty ? task.title : task.description)\n\nWork autonomously in this project, make the requested changes directly, run relevant checks if useful, and finish with a concise summary."
        }

        OpenCodeStore.upsert(taskID: taskID, record: OpenCodeRecord(kind: "user", text: prompt))
        TaskStore.setProcessing(taskID, true)
        TaskStore.setActivity(taskID, "Starting OpenCode…")
        defer {
            TaskStore.setProcessing(taskID, false)
            TaskStore.setActivity(taskID, "")
        }

        let result = await OpenCodeRunner.run(
            binary: binary,
            taskID: taskID,
            taskTitle: task.title,
            prompt: prompt,
            project: runDirectory,
            worktree: worktree,
            sessionID: sessionID,
            config: config,
            onActivity: { activity in TaskStore.setActivity(taskID, activity) }
        )

        var resultFiles = result.files
        if let worktree {
            let changed = GitWorktreeManager.changedPaths(worktree)
            if !changed.isEmpty {
                resultFiles = changed
            } else {
                // No changes to review: clean up the empty worktree so the
                // task can auto-complete.
                GitWorktreeManager.discard(worktree, taskID: taskID)
                TaskStore.clearWorktree(taskID)
            }
        }
        let title = task.title
        if result.cancelled {
            // Leave the last comment as the user's prompt so the task stays
            // todo/ready to rerun, and don't queue a failure notice.
            _ = TaskStore.setStatus(taskID, .todo)
            TaskStore.setNotifyOnFinish(taskID, false)
            return
        }
        if let error = result.error {
            OpenCodeStore.upsert(taskID: taskID, record: OpenCodeRecord(kind: "error", text: error))
        }
        if let error = result.error, result.text.isEmpty {
            _ = TaskStore.addComment(taskID: taskID, author: "agent", body: "*OpenCode error: \(error)*")
            TaskStore.queueFinishNotice(taskID: taskID, kind: "failed",
                                        message: "I couldn't finish \(title): \(error)")
            _ = TaskStore.setStatus(taskID, .todo)
            return
        }
        var body = result.text.isEmpty ? "Done." : result.text
        if let error = result.error {
            body += "\n\n*OpenCode note: \(error)*"
        }
        _ = TaskStore.addComment(taskID: taskID, author: "agent", body: body, files: resultFiles)
        _ = TaskStore.finalizeRun(taskID)
        TaskStore.queueFinishNotice(taskID: taskID, kind: "done", message: "Done: \(title).")
    }

    // MARK: - Classification

    private static let classifyPrompt = """
    You route tasks for a personal assistant.

    Classify the task into exactly one category:
    - "email": replying to, triaging, or handling an email.
    - "coding": writing, modifying, debugging, running, or explaining code in a project.
    - "calendar": scheduling, meetings, events, reminders, or a calendar overview.
    - "other": anything else.

    For a coding task:
    - Put an absolute directory path in "project_path" only when the task explicitly gives one.
    - Otherwise put the project or folder name in "project_name" (for example "qwen-metal-rs"). Trout will search the user's home directory for it.
    - If the task names a web page for the project (for example its GitHub repository), put that URL in "project_url".
    For every other category, leave all three fields empty.

    Reply with JSON only, no prose and no code fence:
    {"category":"email|coding|calendar|other","project_path":"","project_name":"","project_url":""}
    """

    private func classify(task: Task, config: Config) async throws -> (category: Category, path: String, url: String) {
        let desc = task.description.count > 6000 ? String(task.description.prefix(6000)) + "\n...(truncated)" : task.description
        let user = "Title: \(task.title)\n\nDescription:\n\(desc)"
        let raw = try await client.completeText(config: config, system: Self.classifyPrompt,
                                                messages: [LLMMessage(role: "user", content: user)])
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}"), start < end,
              let data = String(raw[start...end]).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError.parse("classifier returned no JSON")
        }
        let category = Category(raw: (obj["category"] as? String ?? "other"))
        var path = (obj["project_path"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (obj["project_name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var url = (obj["project_url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if category != .coding { return (.other, "", "") }
        if url.isEmpty { url = firstLink(in: path) ?? firstLink(in: name) ?? "" }
        if !path.isEmpty, !path.hasPrefix("/") {
            if let link = firstLink(in: path) { if url.isEmpty { url = link }; path = "" }
        }
        if path.isEmpty, !name.isEmpty, firstLink(in: name) == nil {
            path = findProjectDirectory(named: name) ?? ""
        }
        if !path.isEmpty {
            path = URL(fileURLWithPath: Paths.expandPath(path)).standardizedFileURL.path
            var isDir: ObjCBool = false
            if !FileManager.default.fileExists(atPath: path, isDirectory: &isDir) || !isDir.boolValue {
                path = ""
            }
        }
        return (category, path, url)
    }

    private func firstLink(in text: String) -> String? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = detector.firstMatch(in: text, options: [], range: range),
              let url = match.url else { return nil }
        return url.absoluteString
    }

    private func findProjectDirectory(named name: String) -> String? {
        let candidateRoots = [Paths.home.appendingPathComponent("Developer"), Paths.home]
        let fm = FileManager.default
        for root in candidateRoots {
            guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsHiddenFiles]) else { continue }
            for item in items {
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir && item.lastPathComponent.lowercased() == name.lowercased() {
                    return item.path
                }
            }
        }
        return nil
    }

    // MARK: - Prompting

    private func buildMessages(_ task: Task) -> [LLMMessage] {
        if task.comments.isEmpty {
            return [LLMMessage(role: "user", content: "Please analyze this task and give your initial response.")]
        }
        var msgs: [LLMMessage] = []
        for c in task.comments {
            let role = c.author == "user" ? "user" : "assistant"
            if let last = msgs.last, last.role == role {
                msgs[msgs.count - 1].content += "\n\n" + c.body
            } else {
                msgs.append(LLMMessage(role: role, content: c.body))
            }
        }
        if msgs.last?.role != "user" {
            msgs.append(LLMMessage(role: "user", content: "Please continue."))
        }
        return msgs
    }

    private func buildAgentSystemPrompt(task: Task, category: Category, workspace: String,
                                       tab: TabConfig, config: Config) -> String {
        var b = ""
        b += "You are a task agent. Sandbox workspace: \(workspace)\nTask category: \(category.label)\n\n"

        if tab.restrictTools {
            let allowed = tab.tools.filter { toolAllowedForCategory(category, $0) }
            if allowed.isEmpty {
                b += "No tools are enabled for this task's category; answer from the task and conversation without calling tools.\n\n"
            } else {
                b += "The only tools available are: \(allowed.sorted().joined(separator: ", ")). Do not attempt any other tool.\n\n"
            }
        }

        switch category {
        case .email:
            b += "You are the email agent. You may use only the calendar tools. Do not search or read files, run commands, or browse. Keep your written summary to one or two plain sentences (under 40 words).\n\n"
        case .calendar:
            b += "You are the calendar agent. You may use only the calendar tools. List events before changing them, and after a calendar action report the event title, time, Meet link, and invitees.\n\n"
        case .pending:
            b += "This task has not been classified. Do not call any tools until classification succeeds.\n\n"
        default:
            b += "You are isolated in a sandbox. You may edit files and run commands freely here; nothing you change reaches the real workspace until the user approves the diff. Gather info via tools before answering, don't guess. For code tasks, create_directory(\"projects/<name>\") then write files inside it. Paths outside the workspace are blocked. search_files locates files and folders on the real computer; import_folder stages a real folder under imported/<name>.\n\n"
        }

        let skills = SkillStore.load()
        if !skills.isEmpty && toolAllowedForCategory(category, "run_skill") {
            b += "**Skills** — reusable procedures installed in \(Paths.skillsDir.path):\n"
            for s in skills {
                b += "- \(s.name) — \(s.description)"
                if !s.triggers.isEmpty { b += " (triggers: \(s.triggers.joined(separator: ", ")))" }
                if s.chunks.isEmpty { b += " [prompt only]" }
                b += "\n"
            }
            b += "\nCall run_skill with the skill name and an optional query when a task matches.\n\n"
        }

        b += "**Current task:**\nTitle: \(task.title)\n"
        if !task.description.isEmpty { b += "Description: \(task.description)\n" }
        b += "Status: \(task.status.label)\n\n"
        if category == .email {
            b += "Write a one-sentence summary, then include the required reply draft block below.\n"
            b += "Append the draft in this exact block:\n<!-- task-agent-email\nto: recipient@example.com\nsubject: A clear subject\n---\nEmail body here.\n-->\n"
        } else {
            b += "Complete the task using tools, then write a clear summary. List any files you wrote at the end, in this exact block:\n<!-- task-agent-files\nprojects/my-project/main.swift\n-->\n"
        }
        return b
    }

    // MARK: - Response parsing

    private func stripThinkBlocks(_ input: String) -> String {
        var s = input
        s = s.replacingOccurrences(of: "(?is) thinking.*?</think>", with: "", options: .regularExpression)
        if let lower = s.range(of: " thinking", options: .caseInsensitive) {
            s = String(s[..<lower.lowerBound])
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func parseAgentResponse(_ raw: String) -> (body: String, files: [String]) {
        let start = "<!-- task-agent-files"
        let end = "-->"
        guard let range = raw.range(of: start, options: .backwards) else {
            return (raw.trimmingCharacters(in: .whitespacesAndNewlines), [])
        }
        let before = String(raw[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = String(raw[range.upperBound...])
        guard let close = rest.range(of: end) else { return (before, []) }
        let section = String(rest[..<close.lowerBound])
        let files = section.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let after = String(rest[close.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let body = after.isEmpty ? before : before + "\n\n" + after
        return (body, files)
    }

    private func parseEmailDraft(_ raw: String) -> (body: String, draft: EmailDraft?) {
        let start = "<!-- task-agent-email"
        let end = "-->"
        guard let range = raw.range(of: start, options: .backwards) else {
            return (raw.trimmingCharacters(in: .whitespacesAndNewlines), nil)
        }
        let body = String(raw[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = String(raw[range.upperBound...])
        guard let close = rest.range(of: end) else { return (body, nil) }
        let section = String(rest[..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = section.components(separatedBy: "\n")
        var draft = EmailDraft()
        draft.status = "pending"
        var bodyStart: Int?
        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" { bodyStart = i + 1; break }
            if let r = line.range(of: "to:", options: [.caseInsensitive, .anchored]) {
                draft.to = String(line[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            } else if let r = line.range(of: "subject:", options: [.caseInsensitive, .anchored]) {
                draft.subject = String(line[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
        }
        if let bodyStart, bodyStart < lines.count {
            draft.body = lines[bodyStart...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if draft.to.isEmpty && draft.subject.isEmpty && draft.body.isEmpty { return (body, nil) }
        return (body, draft)
    }

    private func makeBasicDraft(for task: Task) -> EmailDraft? {
        var draft = EmailDraft()
        draft.status = "pending"
        draft.subject = task.title.hasPrefix("Re:") ? task.title : "Re: \(task.title)"
        draft.to = task.emailMeta?.from ?? ""
        draft.body = "Thanks for your note. I'll follow up shortly."
        return draft
    }
}
