import Foundation

enum EmailMode: String, Codable, CaseIterable {
    case summaryOnly = "summary_only"
    case draftWait = "draft_wait"
    case autoSend = "auto_send"

    var label: String {
        switch self {
        case .summaryOnly: "Summary only"
        case .draftWait: "Draft + wait"
        case .autoSend: "Auto send"
        }
    }

    mutating func cycle(forward: Bool) {
        let all = Self.allCases
        guard let i = all.firstIndex(of: self) else { return self = .summaryOnly }
        let next = (i + (forward ? 1 : all.count - 1)) % all.count
        self = all[next]
    }
}

enum DaemonMode: String, Codable, CaseIterable {
    case nightly
    case responsive
    case instant

    var label: String {
        rawValue.capitalized
    }

    mutating func cycle(forward: Bool) {
        let all = Self.allCases
        guard let i = all.firstIndex(of: self) else { return self = .nightly }
        let next = (i + (forward ? 1 : all.count - 1)) % all.count
        self = all[next]
    }
}

let providerNames = ["claude", "gemini", "groq", "local"]

let defaultModels: [String: String] = [
    "claude": "claude-opus-4-7",
    "gemini": "gemini-2.5-pro",
    "groq": "llama-3.3-70b-versatile",
    "local": "llama3",
]

let defaultDictationHotkey = "f8"

let knownTools: [String] = [
    "read_file", "write_file", "run_command", "list_files", "create_directory",
    "search_files", "import_folder", "web_search", "fetch_page", "list_skills",
    "run_skill", "list_calendar_events", "create_calendar_event", "update_calendar_event",
]

let calendarTools: Set<String> = [
    "list_calendar_events", "create_calendar_event", "update_calendar_event",
]

let skillTools: Set<String> = ["list_skills", "run_skill"]

func toolAllowedForCategory(_ category: Category, _ tool: String) -> Bool {
    if skillTools.contains(tool) {
        return category == .coding || category == .other
    }
    switch category {
    case .pending: return false
    case .email: return calendarTools.contains(tool)
    case .calendar: return calendarTools.contains(tool)
    case .coding: return !calendarTools.contains(tool)
    case .other: return true
    }
}

struct TabConfig: Codable, Identifiable, Equatable {
    var id: String = ""
    var name: String = ""
    var category: Category?
    var model: String = ""
    var restrictTools: Bool = false
    var tools: [String] = []
    var builtin: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, name, category, model, tools, builtin
        case restrictTools = "restrict_tools"
    }

    init() {}

    init(id: String, name: String, category: Category? = nil, model: String = "",
         restrictTools: Bool = false, tools: [String] = [], builtin: Bool = false) {
        self.id = id
        self.name = name
        self.category = category
        self.model = model
        self.restrictTools = restrictTools
        self.tools = tools
        self.builtin = builtin
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeString(.id)
        name = c.decodeString(.name)
        if let raw = try? c.decodeIfPresent(String.self, forKey: .category), !raw.isEmpty {
            category = Category(raw: raw)
        }
        model = c.decodeString(.model)
        restrictTools = c.decodeBool(.restrictTools)
        tools = (try? c.decodeIfPresent([String].self, forKey: .tools)) ?? []
        builtin = c.decodeBool(.builtin)
    }

    var isConductor: Bool { id == "conductor" }

    var categoryLabel: String {
        if isConductor { return "assistant" }
        guard let category, category != .pending else { return "Auto" }
        return category.displayName
    }

    var iconName: String {
        switch id {
        case "email": return "envelope"
        case "coding": return "hammer"
        case "calendar": return "calendar"
        case "other": return "circle.grid.2x2"
        case "conductor": return "waveform"
        default: return category?.symbol ?? "square.stack"
        }
    }
}

func defaultTabs() -> [TabConfig] {
    [
        TabConfig(id: "email", name: "Email", category: .email, builtin: true),
        TabConfig(id: "coding", name: "Coding", category: .coding, builtin: true),
        TabConfig(id: "calendar", name: "Calendar", category: .calendar, builtin: true),
        TabConfig(id: "other", name: "Other", category: .other, builtin: true),
        TabConfig(id: "conductor", name: "Conductor", category: nil, builtin: true),
    ]
}

func normalizeToolList(_ tools: [String]) -> [String] {
    var seen = Set<String>()
    var out: [String] = []
    for raw in tools {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !seen.contains(name), knownTools.contains(name) else { continue }
        seen.insert(name)
        out.append(name)
    }
    return out
}

func normalizeTabs(_ tabs: [TabConfig]) -> [TabConfig] {
    var byID: [String: TabConfig] = [:]
    for t in tabs where !t.id.isEmpty { byID[t.id] = t }
    var out: [TabConfig] = []
    var used = Set<String>()

    for var builtin in defaultTabs() {
        if let existing = byID[builtin.id] {
            builtin.name = existing.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if builtin.name.isEmpty { builtin.name = TabConfig().name }
            builtin.model = existing.model.trimmingCharacters(in: .whitespacesAndNewlines)
            builtin.restrictTools = existing.restrictTools
            builtin.tools = normalizeToolList(existing.tools).filter {
                toolAllowedForCategory(builtin.category ?? .other, $0)
            }
        }
        if builtin.name.isEmpty {
            builtin.name = defaultTabs().first { $0.id == builtin.id }?.name ?? builtin.id
        }
        out.append(builtin)
        used.insert(builtin.id)
    }

    for var t in tabs where !t.builtin {
        guard !t.id.isEmpty, !used.contains(t.id) else { continue }
        // Never let a custom tab masquerade as a builtin one.
        if defaultTabs().contains(where: { $0.id == t.id }) { continue }
        t.name = t.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.name.isEmpty { t.name = "Custom tab" }
        t.category = t.category ?? .pending
        t.model = t.model.trimmingCharacters(in: .whitespacesAndNewlines)
        t.tools = normalizeToolList(t.tools)
        out.append(t)
        used.insert(t.id)
    }
    return out
}

struct Config: Codable, Equatable {
    var daemonMode: DaemonMode = .nightly
    var nightlyTime: String = "23:00"
    var provider: String = "claude"
    var model: String = "claude-opus-4-7"
    var apiKey: String = ""
    var workDir: String = Paths.defaultWorkspace.path
    var localURL: String = "http://localhost:11434"
    var appearance: String = "system" // system | light | dark
    var tabs: [TabConfig] = defaultTabs()

    var emailMode: EmailMode = .summaryOnly
    var emailProvider: String = "smtp"
    var fromAddr: String = ""

    var gmailClientID: String = ""
    var gmailClientSecret: String = ""
    var gmailPollEnabled: Bool = false

    var smtpHost: String = ""
    var smtpPort: Int = 587
    var smtpUser: String = ""
    var smtpPassword: String = ""

    var notifyWebhookURL: String = ""
    var notifyWebhookFormat: String = "generic"

    var voiceEnabled: Bool = false
    var voiceBackend: String = "kokoro"
    var voiceBinary: String = ""
    var voiceSocket: String = ""
    var voiceName: String = "am_puck"
    var voiceHotkey: String = defaultDictationHotkey

    var opencodeBinary: String = ""
    var opencodeModel: String = ""
    var piBinary: String = ""
    var piModel: String = ""
    var piArgs: String = ""
    var codingBackend: String = "native"
    var codingModel: String = "Laguna-XS-2.1-4bit"
    var codingURL: String = "http://127.0.0.1:8083/v1"
    var codingAPIKey: String = "inferrax"
    var codingReasoningEffort: String = "low"
    var codingContextTokens: Int = 26000
    var worktreeEnabled: Bool = true
    var mxcBinary: String = ""

    // Model chain: conductor -> optional escalation tier -> optional final fallback.
    var escalationEnabled: Bool = false
    var escalationModel: String = ""
    var escalationURL: String = ""
    var escalationAPIKey: String = "inferrax"
    var deepseekEnabled: Bool = true
    var deepseekModel: String = "deepseek-v4.1-flash"
    var deepseekURL: String = "https://ollama.com/v1"
    var deepseekAPIKey: String = ""

    enum CodingKeys: String, CodingKey {
        case tabs, provider, model
        case daemonMode = "daemon_mode"
        case nightlyTime = "nightly_time"
        case apiKey = "api_key"
        case workDir = "work_dir"
        case localURL = "local_url"
        case appearance
        case emailMode = "email_mode"
        case emailProvider = "email_provider"
        case fromAddr = "from_addr"
        case gmailClientID = "gmail_client_id"
        case gmailClientSecret = "gmail_client_secret"
        case gmailPollEnabled = "gmail_poll_enabled"
        case smtpHost = "smtp_host"
        case smtpPort = "smtp_port"
        case smtpUser = "smtp_user"
        case smtpPassword = "smtp_password"
        case notifyWebhookURL = "notify_webhook_url"
        case notifyWebhookFormat = "notify_webhook_format"
        case voiceEnabled = "voice_enabled"
        case voiceBackend = "voice_backend"
        case voiceBinary = "voice_binary"
        case voiceSocket = "voice_socket"
        case voiceName = "voice_name"
        case voiceHotkey = "voice_hotkey"
        case opencodeBinary = "opencode_binary"
        case opencodeModel = "opencode_model"
        case piBinary = "pi_binary"
        case piModel = "pi_model"
        case piArgs = "pi_args"
        case codingBackend = "coding_backend"
        case codingModel = "coding_model"
        case codingURL = "coding_url"
        case codingAPIKey = "coding_api_key"
        case codingReasoningEffort = "coding_reasoning_effort"
        case codingContextTokens = "coding_context_tokens"
        case worktreeEnabled = "worktree_enabled"
        case mxcBinary = "mxc_binary"
        case escalationEnabled = "escalation_enabled"
        case escalationModel = "escalation_model"
        case escalationURL = "escalation_url"
        case escalationAPIKey = "escalation_api_key"
        case deepseekEnabled = "deepseek_enabled"
        case deepseekModel = "deepseek_model"
        case deepseekURL = "deepseek_url"
        case deepseekAPIKey = "deepseek_api_key"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        if let raw = try? c.decodeIfPresent(String.self, forKey: .daemonMode),
           let mode = DaemonMode(rawValue: raw) { daemonMode = mode } else { daemonMode = d.daemonMode }
        nightlyTime = (try? c.decodeIfPresent(String.self, forKey: .nightlyTime)) ?? d.nightlyTime
        provider = (try? c.decodeIfPresent(String.self, forKey: .provider)) ?? d.provider
        model = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? d.model
        apiKey = c.decodeString(.apiKey)
        workDir = (try? c.decodeIfPresent(String.self, forKey: .workDir)) ?? d.workDir
        localURL = (try? c.decodeIfPresent(String.self, forKey: .localURL)) ?? d.localURL
        let appearanceRaw = ((try? c.decodeIfPresent(String.self, forKey: .appearance)) ?? d.appearance).lowercased()
        appearance = ["light", "dark"].contains(appearanceRaw) ? appearanceRaw : "system"
        if let tabs = try? c.decodeIfPresent([TabConfig].self, forKey: .tabs), !tabs.isEmpty {
            self.tabs = normalizeTabs(tabs)
        } else {
            tabs = d.tabs
        }
        if let raw = try? c.decodeIfPresent(String.self, forKey: .emailMode),
           let mode = EmailMode(rawValue: raw) { emailMode = mode }
        emailProvider = (try? c.decodeIfPresent(String.self, forKey: .emailProvider)) ?? d.emailProvider
        fromAddr = c.decodeString(.fromAddr)
        gmailClientID = c.decodeString(.gmailClientID)
        gmailClientSecret = c.decodeString(.gmailClientSecret)
        gmailPollEnabled = c.decodeBool(.gmailPollEnabled)
        smtpHost = c.decodeString(.smtpHost)
        smtpPort = (try? c.decodeIfPresent(Int.self, forKey: .smtpPort)) ?? d.smtpPort
        smtpUser = c.decodeString(.smtpUser)
        smtpPassword = c.decodeString(.smtpPassword)
        notifyWebhookURL = c.decodeString(.notifyWebhookURL)
        notifyWebhookFormat = (try? c.decodeIfPresent(String.self, forKey: .notifyWebhookFormat)) ?? d.notifyWebhookFormat
        voiceEnabled = c.decodeBool(.voiceEnabled)
        voiceBackend = (try? c.decodeIfPresent(String.self, forKey: .voiceBackend)) ?? "kokoro"
        if voiceBackend.isEmpty { voiceBackend = "kokoro" }
        voiceBinary = c.decodeString(.voiceBinary)
        voiceSocket = c.decodeString(.voiceSocket)
        voiceName = (try? c.decodeIfPresent(String.self, forKey: .voiceName)) ?? ""
        if voiceName.isEmpty || (voiceBackend == "kokoro" && voiceName == "alba") {
            voiceName = voiceBackend == "kokoro" ? "am_puck" : "alba"
        }
        let hotkey = c.decodeString(.voiceHotkey).trimmingCharacters(in: .whitespaces)
        voiceHotkey = hotkey.isEmpty ? defaultDictationHotkey : hotkey
        opencodeBinary = c.decodeString(.opencodeBinary)
        opencodeModel = c.decodeString(.opencodeModel)
        piBinary = c.decodeString(.piBinary)
        piModel = c.decodeString(.piModel)
        piArgs = c.decodeString(.piArgs)
        let backend = ((try? c.decodeIfPresent(String.self, forKey: .codingBackend)) ?? d.codingBackend).lowercased()
        codingBackend = ["opencode", "pi"].contains(backend) ? backend : "native"
        codingModel = (try? c.decodeIfPresent(String.self, forKey: .codingModel)) ?? d.codingModel
        if codingModel.trimmingCharacters(in: .whitespaces).isEmpty { codingModel = d.codingModel }
        codingURL = (try? c.decodeIfPresent(String.self, forKey: .codingURL)) ?? d.codingURL
        if codingURL.trimmingCharacters(in: .whitespaces).isEmpty { codingURL = d.codingURL }
        codingAPIKey = (try? c.decodeIfPresent(String.self, forKey: .codingAPIKey)) ?? d.codingAPIKey
        codingReasoningEffort = (try? c.decodeIfPresent(String.self, forKey: .codingReasoningEffort)) ?? d.codingReasoningEffort
        let ctxTokens = (try? c.decodeIfPresent(Int.self, forKey: .codingContextTokens)) ?? d.codingContextTokens
        // Bump old defaults (18k/22k); they caused read/compact churn against
        // the 32k local model window once read_file returned larger blocks.
        if ctxTokens == 18000 || ctxTokens == 22000 {
            codingContextTokens = d.codingContextTokens
        } else {
            codingContextTokens = max(2000, min(ctxTokens, 120000))
        }
        worktreeEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .worktreeEnabled)) ?? true
        mxcBinary = c.decodeString(.mxcBinary)
        escalationEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .escalationEnabled)) ?? d.escalationEnabled
        escalationModel = (try? c.decodeIfPresent(String.self, forKey: .escalationModel)) ?? d.escalationModel
        escalationURL = (try? c.decodeIfPresent(String.self, forKey: .escalationURL)) ?? d.escalationURL
        escalationAPIKey = (try? c.decodeIfPresent(String.self, forKey: .escalationAPIKey)) ?? d.escalationAPIKey
        // The old default Glimmer 30B tier is retired; keep its fields intact
        // so it can be re-enabled manually, but don't route to the stopped service.
        if escalationModel == "Muse-Glimmer-1.5-30B-MLX-4bit",
           escalationURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "http://127.0.0.1:8081/v1" {
            escalationEnabled = false
        }
        deepseekEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .deepseekEnabled)) ?? d.deepseekEnabled
        deepseekModel = (try? c.decodeIfPresent(String.self, forKey: .deepseekModel)) ?? d.deepseekModel
        deepseekURL = (try? c.decodeIfPresent(String.self, forKey: .deepseekURL)) ?? d.deepseekURL
        deepseekAPIKey = c.decodeString(.deepseekAPIKey)
    }

    static func load() -> Config {
        guard let data = try? Data(contentsOf: Paths.configFile),
              let cfg = try? makeJSONDecoder().decode(Config.self, from: data) else {
            return Config()
        }
        return cfg
    }

    func save() {
        var copy = self
        copy.tabs = normalizeTabs(tabs)
        guard let data = try? makeJSONEncoder().encode(copy) else { return }
        try? Paths.atomicWrite(data, to: Paths.configFile, permissions: 0o600)
    }

    var socketPath: String {
        let raw = voiceSocket.trimmingCharacters(in: .whitespaces)
        if raw.isEmpty { return Paths.voiceSocket.path }
        return Paths.expandPath(raw)
    }

    var effectiveWorkDir: String {
        let dir = workDir.trimmingCharacters(in: .whitespaces)
        if dir.isEmpty { return Paths.defaultWorkspace.path }
        return Paths.expandPath(dir)
    }

    func tabByID(_ id: String) -> TabConfig? {
        tabs.first { $0.id == id }
    }

    func tabForCategory(_ category: Category) -> TabConfig {
        if let found = tabs.first(where: { $0.builtin && $0.category == category }) {
            return found
        }
        if category == .pending, let other = tabByID("other") { return other }
        return defaultTabs().first { $0.category == category } ?? defaultTabs()[3]
    }

    func tabForTask(_ task: Task) -> TabConfig {
        if !task.tabID.isEmpty, let tab = tabByID(task.tabID) { return tab }
        return tabForCategory(task.effectiveCategory)
    }

    func conductorTab() -> TabConfig {
        tabByID("conductor") ?? defaultTabs()[4]
    }

    func tabIndex(for task: Task) -> Int? {
        let tabs = self.tabs.isEmpty ? defaultTabs() : self.tabs
        if !task.tabID.isEmpty, let idx = tabs.firstIndex(where: { $0.id == task.tabID }) {
            return idx
        }
        let category = task.effectiveCategory
        return tabs.firstIndex { tab in
            guard tab.builtin, tab.id != "conductor", let c = tab.category else { return false }
            if c == .other { return category == .other || category == .pending }
            return c == category
        }
    }

    func task(_ task: Task, in tab: TabConfig) -> Bool {
        if tab.id == "conductor" { return false }
        let tabs = self.tabs.isEmpty ? defaultTabs() : self.tabs
        if !task.tabID.isEmpty {
            if tabs.contains(where: { $0.id == task.tabID }) {
                return task.tabID == tab.id
            }
            guard tab.builtin, let c = tab.category else { return false }
            return categoryMatches(c, task.effectiveCategory)
        }
        if !tab.builtin { return false }
        guard let c = tab.category else { return false }
        return categoryMatches(c, task.effectiveCategory)
    }

    private func categoryMatches(_ tabCategory: Category, _ taskCategory: Category) -> Bool {
        if tabCategory == .other { return taskCategory == .other || taskCategory == .pending }
        return tabCategory == taskCategory
    }

    mutating func upsertTab(_ tab: TabConfig) {
        var t = tab
        t.name = t.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.id.isEmpty {
            var n = 1
            while tabs.contains(where: { $0.id == "tab-\(n)" }) { n += 1 }
            t.id = "tab-\(n)"
        }
        if let idx = tabs.firstIndex(where: { $0.id == t.id }) {
            if tabs[idx].builtin {
                t.builtin = true
                t.category = tabs[idx].category
            }
            tabs[idx] = t
        } else {
            t.builtin = false
            tabs.append(t)
        }
        tabs = normalizeTabs(tabs)
    }

    @discardableResult
    mutating func removeTab(_ id: String) -> Bool {
        guard let tab = tabs.first(where: { $0.id == id }), !tab.builtin else { return false }
        tabs.removeAll { $0.id == id }
        tabs = normalizeTabs(tabs)
        return true
    }

    func configForTab(_ tab: TabConfig) -> Config {
        let override = tab.model.trimmingCharacters(in: .whitespaces)
        guard !override.isEmpty else { return self }
        var copy = self
        copy.model = override
        return copy
    }
}
