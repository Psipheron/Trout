import Foundation

// MARK: - Task status & category

enum TaskStatus: String, Codable, CaseIterable {
    case todo
    case inProgress = "in_progress"
    case done

    init(raw: String) {
        switch raw {
        case "in_progress": self = .inProgress
        case "done": self = .done
        default: self = .todo
        }
    }

    var label: String {
        switch self {
        case .todo: "todo"
        case .inProgress: "in progress"
        case .done: "done"
        }
    }

    var shortLabel: String {
        switch self {
        case .todo: "Todo"
        case .inProgress: "In progress"
        case .done: "Done"
        }
    }

    var next: TaskStatus {
        switch self {
        case .todo: .inProgress
        case .inProgress: .done
        case .done: .todo
        }
    }
}

enum Category: String, Codable, CaseIterable {
    case email
    case coding
    case calendar
    case other
    case pending

    init(raw: String) {
        switch raw.lowercased() {
        case "email": self = .email
        case "coding": self = .coding
        case "calendar": self = .calendar
        case "other": self = .other
        case "pending", "": self = .pending
        default: self = .other
        }
    }

    var label: String {
        switch self {
        case .email: "email"
        case .coding: "coding"
        case .calendar: "calendar"
        case .other: "other"
        case .pending: "classifying"
        }
    }

    var displayName: String {
        switch self {
        case .email: "Email"
        case .coding: "Coding"
        case .calendar: "Calendar"
        case .other: "Other"
        case .pending: "Auto"
        }
    }

    var symbol: String {
        switch self {
        case .email: "envelope"
        case .coding: "hammer"
        case .calendar: "calendar"
        case .other: "circle.grid.2x2"
        case .pending: "sparkle.magnifyingglass"
        }
    }
}

// MARK: - Models

struct EmailDraft: Codable, Equatable {
    var to: String = ""
    var subject: String = ""
    var body: String = ""
    var status: String = "pending" // pending | sent | rejected
    var inReplyTo: String?
    var references: String?
    var threadID: String?
    var sentAt: Date?

    enum CodingKeys: String, CodingKey {
        case to, subject, body, status
        case inReplyTo = "in_reply_to"
        case references
        case threadID = "thread_id"
        case sentAt = "sent_at"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        to = c.decodeString(.to)
        subject = c.decodeString(.subject)
        body = c.decodeString(.body)
        status = c.decodeString(.status)
        if status.isEmpty { status = "pending" }
        inReplyTo = try? c.decodeIfPresent(String.self, forKey: .inReplyTo)
        references = try? c.decodeIfPresent(String.self, forKey: .references)
        threadID = try? c.decodeIfPresent(String.self, forKey: .threadID)
        sentAt = c.decodeOptionalDate(.sentAt)
    }
}

struct FileChange: Codable, Equatable {
    var path: String = ""
    var status: String = "modified" // added | modified | deleted
    var baseHash: String?
    var newHash: String?
    var diff: String?
    var destRoot: String?
    var destPath: String?

    enum CodingKeys: String, CodingKey {
        case path, status, diff
        case baseHash = "base_hash"
        case newHash = "new_hash"
        case destRoot = "dest_root"
        case destPath = "dest_path"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = c.decodeString(.path)
        status = c.decodeString(.status)
        baseHash = try? c.decodeIfPresent(String.self, forKey: .baseHash)
        newHash = try? c.decodeIfPresent(String.self, forKey: .newHash)
        diff = try? c.decodeIfPresent(String.self, forKey: .diff)
        destRoot = try? c.decodeIfPresent(String.self, forKey: .destRoot)
        destPath = try? c.decodeIfPresent(String.self, forKey: .destPath)
    }
}

struct ChangeSet: Codable, Equatable {
    var id: String = ""
    var sourceDir: String = ""
    var sandboxDir: String = ""
    var status: String = "pending" // pending | approved | rejected
    var files: [FileChange] = []
    var createdAt: Date = Date()
    var appliedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, status, files
        case sourceDir = "source_dir"
        case sandboxDir = "sandbox_dir"
        case createdAt = "created_at"
        case appliedAt = "applied_at"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeString(.id)
        sourceDir = c.decodeString(.sourceDir)
        sandboxDir = c.decodeString(.sandboxDir)
        status = c.decodeString(.status)
        files = (try? c.decodeIfPresent([FileChange].self, forKey: .files)) ?? []
        createdAt = c.decodeDate(.createdAt)
        appliedAt = c.decodeOptionalDate(.appliedAt)
    }
}

struct EmailMeta: Codable, Equatable {
    var from: String?
    var messageID: String?
    var references: String?
    var threadID: String?

    enum CodingKeys: String, CodingKey {
        case from
        case messageID = "message_id"
        case references
        case threadID = "thread_id"
    }
}

struct Comment: Codable, Identifiable, Equatable {
    var id: String = ""
    var author: String = "agent" // user | agent
    var body: String = ""
    var files: [String] = []
    var emailDraft: EmailDraft?
    var changes: ChangeSet?
    var createdAt: Date = Date()

    enum CodingKeys: String, CodingKey {
        case id, author, body, files
        case emailDraft = "email_draft"
        case changes
        case createdAt = "created_at"
    }

    init() {}

    init(id: String = Paths.newID(), author: String, body: String, files: [String] = [],
         emailDraft: EmailDraft? = nil, changes: ChangeSet? = nil, createdAt: Date = Date()) {
        self.id = id
        self.author = author
        self.body = body
        self.files = files
        self.emailDraft = emailDraft
        self.changes = changes
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeString(.id)
        author = c.decodeString(.author)
        body = c.decodeString(.body)
        files = (try? c.decodeIfPresent([String].self, forKey: .files)) ?? []
        emailDraft = try? c.decodeIfPresent(EmailDraft.self, forKey: .emailDraft)
        changes = try? c.decodeIfPresent(ChangeSet.self, forKey: .changes)
        createdAt = c.decodeDate(.createdAt)
    }
}

struct Task: Codable, Identifiable, Equatable {
    var id: String = ""
    var title: String = ""
    var description: String = ""
    var status: TaskStatus = .todo
    var createdAt: Date = Date()
    var comments: [Comment] = []
    var hasUnread: Bool = false
    var tags: [String] = []
    var processing: Bool = false
    var currentActivity: String = ""
    var emailMeta: EmailMeta?
    var notifyOnFinish: Bool = false
    var category: Category?
    var projectPath: String = ""
    var projectURL: String = ""
    var tabID: String = ""
    var smeltScreen: String = ""
    var smeltSessionID: String = ""
    var smeltProject: String = ""
    var smeltStartedAt: Date?
    var opencodeSession: String = ""
    var opencodeProject: String = ""
    var worktreeRepo: String = ""
    var worktreePath: String = ""
    var worktreeBranch: String = ""
    var worktreeBaseBranch: String = ""
    var worktreeBaseHead: String = ""

    enum CodingKeys: String, CodingKey {
        case id, title, description, status, comments, tags, processing, category
        case createdAt = "created_at"
        case hasUnread = "has_unread"
        case currentActivity = "current_activity"
        case emailMeta = "email_meta"
        case notifyOnFinish = "notify_on_finish"
        case projectPath = "project_path"
        case projectURL = "project_url"
        case tabID = "tab_id"
        case smeltScreen = "smelt_screen"
        case smeltSessionID = "smelt_session_id"
        case smeltProject = "smelt_project"
        case smeltStartedAt = "smelt_started_at"
        case opencodeSession = "opencode_session"
        case opencodeProject = "opencode_project"
        case worktreeRepo = "worktree_repo"
        case worktreePath = "worktree_path"
        case worktreeBranch = "worktree_branch"
        case worktreeBaseBranch = "worktree_base_branch"
        case worktreeBaseHead = "worktree_base_head"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeString(.id)
        title = c.decodeString(.title)
        description = c.decodeString(.description)
        status = TaskStatus(raw: c.decodeString(.status))
        createdAt = c.decodeDate(.createdAt)
        comments = (try? c.decodeIfPresent([Comment].self, forKey: .comments)) ?? []
        hasUnread = c.decodeBool(.hasUnread)
        tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
        processing = c.decodeBool(.processing)
        currentActivity = c.decodeString(.currentActivity)
        emailMeta = try? c.decodeIfPresent(EmailMeta.self, forKey: .emailMeta)
        notifyOnFinish = c.decodeBool(.notifyOnFinish)
        if let raw = try? c.decodeIfPresent(String.self, forKey: .category), !raw.isEmpty {
            category = Category(raw: raw)
        }
        projectPath = c.decodeString(.projectPath)
        projectURL = c.decodeString(.projectURL)
        tabID = c.decodeString(.tabID)
        smeltScreen = c.decodeString(.smeltScreen)
        smeltSessionID = c.decodeString(.smeltSessionID)
        smeltProject = c.decodeString(.smeltProject)
        smeltStartedAt = c.decodeOptionalDate(.smeltStartedAt)
        opencodeSession = c.decodeString(.opencodeSession)
        opencodeProject = c.decodeString(.opencodeProject)
        worktreeRepo = c.decodeString(.worktreeRepo)
        worktreePath = c.decodeString(.worktreePath)
        worktreeBranch = c.decodeString(.worktreeBranch)
        worktreeBaseBranch = c.decodeString(.worktreeBaseBranch)
        worktreeBaseHead = c.decodeString(.worktreeBaseHead)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(description, forKey: .description)
        try c.encode(status.rawValue, forKey: .status)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(comments, forKey: .comments)
        try c.encode(hasUnread, forKey: .hasUnread)
        if !tags.isEmpty { try c.encode(tags, forKey: .tags) }
        if processing { try c.encode(processing, forKey: .processing) }
        if !currentActivity.isEmpty { try c.encode(currentActivity, forKey: .currentActivity) }
        if let emailMeta { try c.encode(emailMeta, forKey: .emailMeta) }
        if notifyOnFinish { try c.encode(notifyOnFinish, forKey: .notifyOnFinish) }
        if let category { try c.encode(category.rawValue, forKey: .category) }
        if !projectPath.isEmpty { try c.encode(projectPath, forKey: .projectPath) }
        if !projectURL.isEmpty { try c.encode(projectURL, forKey: .projectURL) }
        if !tabID.isEmpty { try c.encode(tabID, forKey: .tabID) }
        if !smeltScreen.isEmpty { try c.encode(smeltScreen, forKey: .smeltScreen) }
        if !smeltSessionID.isEmpty { try c.encode(smeltSessionID, forKey: .smeltSessionID) }
        if !smeltProject.isEmpty { try c.encode(smeltProject, forKey: .smeltProject) }
        if let smeltStartedAt { try c.encode(smeltStartedAt, forKey: .smeltStartedAt) }
        if !opencodeSession.isEmpty { try c.encode(opencodeSession, forKey: .opencodeSession) }
        if !opencodeProject.isEmpty { try c.encode(opencodeProject, forKey: .opencodeProject) }
        if !worktreeRepo.isEmpty { try c.encode(worktreeRepo, forKey: .worktreeRepo) }
        if !worktreePath.isEmpty { try c.encode(worktreePath, forKey: .worktreePath) }
        if !worktreeBranch.isEmpty { try c.encode(worktreeBranch, forKey: .worktreeBranch) }
        if !worktreeBaseBranch.isEmpty { try c.encode(worktreeBaseBranch, forKey: .worktreeBaseBranch) }
        if !worktreeBaseHead.isEmpty { try c.encode(worktreeBaseHead, forKey: .worktreeBaseHead) }
    }

    var effectiveCategory: Category {
        category ?? .pending
    }

    var isCodingTask: Bool {
        effectiveCategory == .coding || !smeltSessionID.isEmpty || !smeltScreen.isEmpty || !opencodeSession.isEmpty || !worktreePath.isEmpty
    }

    var pendingChanges: ChangeSet? {
        for c in comments.reversed() {
            if let cs = c.changes, cs.status == "pending" { return cs }
        }
        return nil
    }

    var pendingDraft: EmailDraft? {
        for c in comments.reversed() {
            if let d = c.emailDraft, d.status == "pending" { return d }
        }
        return nil
    }

    var latestFiles: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for c in comments {
            for f in c.files where !seen.contains(f) {
                seen.insert(f)
                out.append(f)
            }
        }
        return out
    }

    var needsAgentResponse: Bool {
        if status == .done { return false }
        guard let last = comments.last else { return true }
        return last.author == "user"
    }

    /// Most recent sign of activity: latest comment or creation time.
    var lastActivityAt: Date {
        max(createdAt, comments.map(\.createdAt).max() ?? createdAt)
    }

    /// True when the agent finished but something needs the user's decision:
    /// a pending change set, an email draft, or unapplied worktree changes.
    var hasPendingReview: Bool {
        pendingChanges != nil || pendingDraft != nil || !worktreePath.isEmpty
    }

    /// Automatically derived status shown in the UI:
    /// processing -> in progress; pending review -> in progress ("Waiting for review").
    var displayStatus: TaskStatus {
        if processing { return .inProgress }
        if status != .done && hasPendingReview { return .inProgress }
        return status
    }

    var displayStatusLabel: String {
        if processing { return "in progress" }
        if status != .done && hasPendingReview { return "waiting for review" }
        return status.label
    }

    var displayStatusShortLabel: String {
        if processing { return "In progress" }
        if status != .done && hasPendingReview { return "Waiting for review" }
        return status.shortLabel
    }
}

struct FinishNotice: Codable, Identifiable, Equatable {
    var id: String = ""
    var taskID: String = ""
    var title: String = ""
    var kind: String = "done"
    var message: String = ""
    var createdAt: Date = Date()

    enum CodingKeys: String, CodingKey {
        case id, title, kind, message
        case taskID = "task_id"
        case createdAt = "created_at"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeString(.id)
        taskID = c.decodeString(.taskID)
        title = c.decodeString(.title)
        kind = c.decodeString(.kind)
        message = c.decodeString(.message)
        createdAt = c.decodeDate(.createdAt)
    }
}

struct StoreData: Codable {
    var tasks: [Task] = []
    var notices: [FinishNotice] = []

    enum CodingKeys: String, CodingKey {
        case tasks, notices
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tasks = (try? c.decodeIfPresent([Task].self, forKey: .tasks)) ?? []
        notices = (try? c.decodeIfPresent([FinishNotice].self, forKey: .notices)) ?? []
    }
}
