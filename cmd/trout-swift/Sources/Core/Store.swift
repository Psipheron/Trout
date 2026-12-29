import Foundation

/// Process-safe access to `~/.task-agent/tasks.json`, compatible with the Go
/// Trout binary's locking and JSON layout.
enum TaskStore {
    static func load() -> StoreData {
        guard let data = try? Data(contentsOf: Paths.tasksFile) else { return StoreData() }
        if let decoded = try? makeJSONDecoder().decode(StoreData.self, from: data) {
            return decoded
        }
        return StoreData()
    }

    static func save(_ store: StoreData) {
        guard let data = try? makeJSONEncoder().encode(store) else { return }
        try? Paths.atomicWrite(data, to: Paths.tasksFile, permissions: 0o644)
    }

    @discardableResult
    static func mutate(_ body: (inout StoreData) -> Void) -> StoreData {
        let fresh: StoreData = Paths.withFileLock(Paths.tasksLockFile) {
            var data = load()
            body(&data)
            save(data)
            return data
        }
        return fresh
    }

    // MARK: - Task operations

    static func addTask(title: String, description: String, category: Category,
                        tabID: String = "", notifyOnFinish: Bool = false,
                        emailMeta: EmailMeta? = nil) -> Task {
        var created = Task()
        created.id = Paths.newID()
        created.title = title
        created.description = description
        created.status = .todo
        created.createdAt = Date()
        created.category = category
        created.tabID = tabID
        created.notifyOnFinish = notifyOnFinish
        created.emailMeta = emailMeta
        mutate { store in store.tasks.append(created) }
        return created
    }

    static func deleteTask(_ id: String) {
        mutate { store in store.tasks.removeAll { $0.id == id } }
    }

    @discardableResult
    static func cycleStatus(_ id: String) -> Task? {
        var target: Task?
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == id }) else { return }
            store.tasks[i].status = store.tasks[i].status.next
            target = store.tasks[i]
        }
        return target
    }

    @discardableResult
    static func setStatus(_ id: String, _ status: TaskStatus) -> Task? {
        var target: Task?
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == id }) else { return }
            store.tasks[i].status = status
            target = store.tasks[i]
        }
        return target
    }

    @discardableResult
    static func markInProgress(_ id: String) -> Task? {
        var target: Task?
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == id }) else { return }
            if store.tasks[i].status == .todo { store.tasks[i].status = .inProgress }
            target = store.tasks[i]
        }
        return target
    }

    @discardableResult
    static func markDone(_ id: String) -> Task? {
        setStatus(id, .done)
    }

    /// Auto-status after an agent run finishes: done unless review is pending,
    /// in which case it stays in progress ("Waiting for review").
    @discardableResult
    static func finalizeRun(_ id: String) -> Task? {
        var target: Task?
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == id }) else { return }
            let t = store.tasks[i]
            if t.hasPendingReview {
                store.tasks[i].status = .inProgress
            } else {
                store.tasks[i].status = .done
                store.tasks[i].hasUnread = false
            }
            target = store.tasks[i]
        }
        return target
    }

    /// One-time auto-status cleanup at app launch: clear stale processing flags
    /// and derive todo / in progress / waiting-for-review / done from state.
    static func reconcileAutoStatusesOnLaunch() {
        mutate { store in
            for i in store.tasks.indices {
                var t = store.tasks[i]
                if t.processing {
                    // No runner is active in a fresh process.
                    store.tasks[i].processing = false
                    store.tasks[i].currentActivity = ""
                    t = store.tasks[i]
                }
                if t.status != .done && t.hasPendingReview {
                    if t.status == .todo { store.tasks[i].status = .inProgress }
                } else if t.status == .inProgress {
                    if t.needsAgentResponse {
                        store.tasks[i].status = .todo
                    } else {
                        store.tasks[i].status = .done
                        store.tasks[i].hasUnread = false
                    }
                }
            }
        }
    }

    /// After approve/reject/apply/discard/send: once nothing is waiting for
    /// review and the user has no unanswered reply, mark the task done.
    @discardableResult
    static func resolveReview(_ id: String) -> Task? {
        var target: Task?
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == id }) else { return }
            let t = store.tasks[i]
            if !t.processing && !t.needsAgentResponse && !t.hasPendingReview {
                store.tasks[i].status = .done
                store.tasks[i].hasUnread = false
            }
            target = store.tasks[i]
        }
        return target
    }

    @discardableResult
    static func setTags(_ id: String, tags: [String]) -> Task? {
        var target: Task?
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == id }) else { return }
            store.tasks[i].tags = tags
            target = store.tasks[i]
        }
        return target
    }

    @discardableResult
    static func setCategory(_ id: String, category: Category, projectPath: String, projectURL: String) -> Task? {
        var target: Task?
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == id }) else { return }
            store.tasks[i].category = category
            if !projectPath.isEmpty { store.tasks[i].projectPath = projectPath }
            if !projectURL.isEmpty { store.tasks[i].projectURL = projectURL }
            target = store.tasks[i]
        }
        return target
    }

    @discardableResult
    static func setNotifyOnFinish(_ id: String, _ on: Bool) -> Task? {
        var target: Task?
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == id }) else { return }
            store.tasks[i].notifyOnFinish = on
            target = store.tasks[i]
        }
        return target
    }

    static func setOpenCode(_ id: String, session: String, project: String) {
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == id }) else { return }
            store.tasks[i].opencodeSession = session
            if !project.isEmpty { store.tasks[i].opencodeProject = project }
        }
    }

    static func clearOpenCode(_ id: String) {
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == id }) else { return }
            store.tasks[i].opencodeSession = ""
        }
    }

    static func setWorktree(_ id: String, repo: String, path: String, branch: String,
                            baseBranch: String, baseHead: String) {
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == id }) else { return }
            store.tasks[i].worktreeRepo = repo
            store.tasks[i].worktreePath = path
            store.tasks[i].worktreeBranch = branch
            store.tasks[i].worktreeBaseBranch = baseBranch
            store.tasks[i].worktreeBaseHead = baseHead
        }
    }

    static func clearWorktree(_ id: String) {
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == id }) else { return }
            store.tasks[i].worktreeRepo = ""
            store.tasks[i].worktreePath = ""
            store.tasks[i].worktreeBranch = ""
            store.tasks[i].worktreeBaseBranch = ""
            store.tasks[i].worktreeBaseHead = ""
        }
    }

    static func setProcessing(_ id: String, _ on: Bool) {
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == id }) else { return }
            store.tasks[i].processing = on
            if !on { store.tasks[i].currentActivity = "" }
        }
    }

    static func setActivity(_ id: String, _ activity: String) {
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == id }) else { return }
            store.tasks[i].currentActivity = activity
        }
    }

    @discardableResult
    static func markRead(_ id: String) -> Task? {
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == id }) else { return }
            store.tasks[i].hasUnread = false
        }.tasks.first { $0.id == id }
    }

    @discardableResult
    static func addComment(taskID: String, author: String, body: String, files: [String] = [],
                           draft: EmailDraft? = nil, changes: ChangeSet? = nil) -> Task? {
        var comment = Comment(author: author, body: body, files: files,
                              emailDraft: draft, changes: changes)
        comment.id = Paths.newID()
        var target: Task?
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == taskID }) else { return }
            store.tasks[i].comments.append(comment)
            if author == "agent" { store.tasks[i].hasUnread = true }
            target = store.tasks[i]
        }
        return target
    }

    static func updateChangeSet(taskID: String, changeID: String, status: String) -> Task? {
        var target: Task?
        mutate { store in
            guard let ti = store.tasks.firstIndex(where: { $0.id == taskID }) else { return }
            for ci in store.tasks[ti].comments.indices {
                if store.tasks[ti].comments[ci].changes?.id == changeID {
                    store.tasks[ti].comments[ci].changes?.status = status
                    if status != "pending" {
                        store.tasks[ti].comments[ci].changes?.appliedAt = Date()
                    }
                    target = store.tasks[ti]
                    return
                }
            }
        }
        return target
    }

    static func updateEmailDraft(taskID: String, status: String) {
        mutate { store in
            guard let ti = store.tasks.firstIndex(where: { $0.id == taskID }) else { return }
            for ci in store.tasks[ti].comments.indices {
                guard var draft = store.tasks[ti].comments[ci].emailDraft, draft.status == "pending" else { continue }
                draft.status = status
                if status == "sent" { draft.sentAt = Date() }
                store.tasks[ti].comments[ci].emailDraft = draft
                return
            }
        }
    }

    /// A task's pending changes, read from a fresh store snapshot.
    static func pendingChanges(taskID: String) -> ChangeSet? {
        load().tasks.first { $0.id == taskID }?.pendingChanges
    }

    /// Queues a spoken completion notice when the task's one-shot flag is armed.
    static func queueFinishNotice(taskID: String, kind: String, message: String) {
        mutate { store in
            guard let i = store.tasks.firstIndex(where: { $0.id == taskID }),
                  store.tasks[i].notifyOnFinish else { return }
            var notice = FinishNotice()
            notice.id = Paths.newID()
            notice.taskID = taskID
            notice.title = store.tasks[i].title
            notice.kind = kind
            notice.message = message
            notice.createdAt = Date()
            store.tasks[i].notifyOnFinish = false
            store.notices.append(notice)
            if store.notices.count > 20 {
                store.notices = Array(store.notices.suffix(20))
            }
        }
    }

    static func takeFinishNotices() -> [FinishNotice] {
        guard !load().notices.isEmpty else { return [] }
        var taken: [FinishNotice] = []
        mutate { store in
            taken = store.notices
            store.notices = []
        }
        return taken
    }
}

// MARK: - Formatting helpers

enum TextUtil {
    static func truncate(_ s: String, _ max: Int) -> String {
        guard max > 0 else { return s }
        if s.count <= max { return s }
        if max <= 1 { return String(s.prefix(max)) }
        return String(s.prefix(max - 1)) + "…"
    }

    static func relativeTime(_ date: Date) -> String {
        let seconds = max(0, Date().timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if seconds < 86400 { return "\(Int(seconds / 3600))h ago" }
        if seconds < 86400 * 7 { return "\(Int(seconds / 86400))d ago" }
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        return f.string(from: date)
    }
}

/// Strips markdown/formatting so a reply can be spoken naturally.
enum SpeechText {
    static func speakable(_ raw: String) -> String {
        var text = raw
        // Drop fenced code blocks, inline code markers, links and emphasis.
        text = text.replacingOccurrences(of: "```[\\s\\S]*?```", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "`([^`]*)`", with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]+\\)", with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "[*_>#]+", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func chunks(_ text: String, maxWords: Int = 24) -> [String] {
        guard text.count > 400 else { return [text] }
        let sentences = text.split(whereSeparator: { ".!?".contains($0) }).map { String($0) }
        var chunks: [String] = []
        var current = ""
        for sentence in sentences {
            let piece = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            if current.isEmpty {
                current = piece + "."
            } else if current.split(separator: " ").count + piece.split(separator: " ").count > maxWords {
                chunks.append(current)
                current = piece + "."
            } else {
                current += " " + piece + "."
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks.isEmpty ? [text] : chunks
    }
}
