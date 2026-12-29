import AppKit
import Combine
import AppKit
import Combine
import Foundation

enum ConductorEntryKind {
    case user, assistant, system
}

struct ConductorEntry: Identifiable {
    let id = UUID()
    var kind: ConductorEntryKind
    var text: String
    var actions: [String] = []
    var via: String = ""
    var at: Date = Date()
}

struct FileViewerItem: Identifiable, Equatable {
    var id: String { path + "|" + status }
    var path: String
    var content: String
    var status: String = "file"
}

struct FileBrowserRequest: Identifiable {
    let id = UUID()
    var taskID: String
    var title: String
    var items: [FileViewerItem]
    var initialIndex: Int = 0
}

@MainActor
final class AppModel: ObservableObject {
    // Tasks & navigation
    @Published var tasks: [Task] = []
    @Published var config: Config = Config()
    @Published var selectedTabID: String = "other"
    @Published var cursorTaskID: String?
    @Published var detailTaskID: String?
    @Published var filterQuery: String = ""
    @Published var statusMessage: String?

    // Sheets & modals
    @Published var showAddTask = false
    @Published var showConfig = false
    @Published var showTabManager = false
    @Published var showSkills = false
    @Published var tagsTaskID: String?
    @Published var fileBrowser: FileBrowserRequest?

    // Integrated terminal overlay
    @Published var showTerminal = false
    @Published var terminalCWD = ""
    @Published var terminalTitle = "Terminal"

    // Focus tokens
    @Published var focusFilterToken = 0
    @Published var focusReplyToken = 0
    @Published var focusConductorInputToken = 0

    // Agents / scheduler
    @Published var autoRunEnabled = false
    @Published var daemonRunning = false

    // Conductor
    @Published var conductorEntries: [ConductorEntry] = []
    @Published var conductorState: String = "text only"
    @Published var conductorStatus: String = ""
    @Published var conductorPartial: String = ""
    @Published var conductorRunning = false
    @Published var conductorSpeaking = false
    @Published var conductorDictating = false
    @Published var conductorListening = false
    @Published var voiceConnected = false
    @Published var voiceConnecting = false
    @Published var micReady = false
    @Published var ttsReady = false
    @Published var voiceError: String?
    @Published var hotkeyLabel: String = ""
    @Published var hotkeyAvailable = true
    @Published var voiceBandMode: PlasmaMode?

    var conversation: [LLMMessage] = []
    private let voiceClient = VoiceClient()
    private let conductorHotkey = GlobalHotkey()
    private let llmClient = LLMClient()
    private var timer: Timer?
    private var lastTasksDigest = ""
    private var conductorTurn = 0
    private var voiceThinking = false
    private var voiceUserSpeaking = false
    private var dictationListeningBefore = false
    private var supportsInAppDictate = true
    private var legacyDictation = false
    private var lastSchedulerCheck = Date.distantPast
    private var nightlyDoneDay = ""
    private var pendingHotkeyStart = false
    private var attemptedHelperUpgrade = false
    private var voiceForced = false
    private var started = false

    init() {
        let cfg = Config.load()
        config = cfg
        let args = CommandLine.arguments
        let startConductor = args.contains("--voice") || args.contains("--conductor")
        if startConductor, cfg.tabs.contains(where: { $0.id == "conductor" }) {
            selectedTabID = "conductor"
        } else if let other = cfg.tabs.first(where: { $0.id == "other" }) {
            selectedTabID = other.id
        } else if let first = cfg.tabs.first {
            selectedTabID = first.id
        }
        conductorState = "text only"
        conductorEntries = [ConductorEntry(
            kind: .system,
            text: "Talk to Trout here. Hold \(hotkeyDisplayName()) to dictate, press the microphone or v to listen, or type a message. Ask about tasks, create one, or approve a pending change."
        )]
        setupVoiceCallbacks()
        TaskStore.reconcileAutoStatusesOnLaunch()
        refresh(silent: true)
        registerHotkey()
        startTimer()
        if startConductor {
            voiceForced = true
            connectVoice(force: false)
        }
    }

    deinit {
        timer?.invalidate()
        conductorHotkey.unregister()
        voiceClient.disconnect()
    }

    // MARK: - Persisted state

    var tabs: [TabConfig] {
        config.tabs.isEmpty ? defaultTabs() : config.tabs
    }

    var currentTab: TabConfig {
        tabs.first(where: { $0.id == selectedTabID }) ?? tabs.first ?? defaultTabs()[3]
    }

    var isConductorTab: Bool { currentTab.id == "conductor" }

    var visibleTasks: [Task] {
        let q = filterQuery.trimmingCharacters(in: .whitespaces).lowercased()
        let filtered = tasks.filter { task in
            guard config.task(task, in: currentTab) else { return false }
            if q.isEmpty { return true }
            if task.title.lowercased().contains(q) || task.description.lowercased().contains(q) { return true }
            return task.tags.contains { $0.lowercased().contains(q) }
        }
        // Most recently active tasks first.
        return filtered.sorted {
            if $0.lastActivityAt != $1.lastActivityAt { return $0.lastActivityAt > $1.lastActivityAt }
            return $0.createdAt > $1.createdAt
        }
    }

    var detailTask: Task? {
        guard let id = detailTaskID else { return nil }
        return tasks.first(where: { $0.id == id })
    }

    func tabCount(_ tab: TabConfig) -> Int {
        tasks.filter { config.task($0, in: tab) }.count
    }

    private func startTimer() {
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Swift.Task { @MainActor in
                self?.refresh()
                self?.schedulerTick()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func refresh(silent: Bool = false) {
        let store = TaskStore.load()
        if let data = try? makeJSONEncoder().encode(store) {
            var digestInput = String(decoding: data, as: UTF8.self)
            for task in store.tasks where !task.opencodeSession.isEmpty {
                if let ocData = try? Data(contentsOf: OpenCodeStore.file(for: task.id)) {
                    digestInput += "|oc:" + Paths.stringSHA256(String(decoding: ocData, as: UTF8.self))
                }
            }
            let digest = Paths.stringSHA256(digestInput)
            if digest != lastTasksDigest {
                lastTasksDigest = digest
                tasks = store.tasks
                validateSelection()
            }
        }
        if silent { validateSelection() }
        if isConductorTab && config.voiceEnabled && !voiceConnected && !voiceConnecting && !started {
            started = true
            connectVoice(force: false)
        }
        drainFinishNoticesIfPossible()
    }

    private func validateSelection() {
        let visible = visibleTasks
        if let cursor = cursorTaskID, !visible.contains(where: { $0.id == cursor }) {
            cursorTaskID = visible.first?.id
        } else if cursorTaskID == nil {
            cursorTaskID = visible.first?.id
        }
        if let detail = detailTaskID, !tasks.contains(where: { $0.id == detail }) {
            detailTaskID = nil
        }
    }

    func showStatus(_ message: String) {
        statusMessage = message
        let token = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [weak self] in
            if self?.statusMessage == token { self?.statusMessage = nil }
        }
    }

    // MARK: - Tab & task navigation

    func selectTab(_ id: String) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        selectedTabID = id
        detailTaskID = nil
        cursorTaskID = visibleTasks.first?.id
        if id == "conductor" {
            if !voiceConnected && !voiceConnecting {
                if config.voiceEnabled || voiceForced {
                    connectVoice(force: false)
                }
            } else if voiceConnected && config.voiceEnabled {
                resumeMicrophone()
            }
        } else if voiceConnected {
            pauseMicrophoneIfNeeded()
        }
    }

    func cycleTab(forward: Bool) {
        let list = tabs
        guard !list.isEmpty else { return }
        let idx = list.firstIndex(where: { $0.id == selectedTabID }) ?? 0
        let next = (idx + (forward ? 1 : list.count - 1)) % list.count
        selectTab(list[next].id)
    }

    func moveCursor(_ delta: Int) {
        let list = visibleTasks
        guard !list.isEmpty else {
            cursorTaskID = nil
            return
        }
        let current = list.firstIndex(where: { $0.id == cursorTaskID }) ?? 0
        let next = max(0, min(list.count - 1, current + delta))
        cursorTaskID = list[next].id
    }

    func openTask(_ id: String) {
        detailTaskID = id
        cursorTaskID = id
        _ = TaskStore.markRead(id)
        refresh()
    }

    func closeDetail() {
        detailTaskID = nil
        refresh()
    }

    func addTask(title: String, description: String) {
        let tab = currentTab
        var category: Category = .pending
        var tabID = ""
        switch tab.id {
        case "email": category = .email
        case "coding": category = .coding
        case "calendar": category = .calendar
        case "other", "conductor": category = .pending
        default:
            if let c = tab.category, c != .pending { category = c }
            tabID = tab.id
        }
        let task = TaskStore.addTask(title: title, description: description, category: category, tabID: tabID)
        refresh()
        if let idx = visibleTasks.firstIndex(where: { $0.id == task.id }) { cursorTaskID = visibleTasks[idx].id }
        showStatus(category == .pending ? "Task queued for classification" : "Task added")
        if autoRunEnabled || category == .pending {
            startProcessing(task.id)
        }
    }

    func cycleSelectedStatus() {
        guard let id = cursorTaskID else { return }
        _ = TaskStore.cycleStatus(id)
        refresh()
    }

    func deleteSelectedTask() {
        guard let id = cursorTaskID else { return }
        TaskStore.deleteTask(id)
        if detailTaskID == id { detailTaskID = nil }
        refresh()
        showStatus("Task deleted")
    }

    func setTags(taskID: String, tags: [String]) {
        _ = TaskStore.setTags(taskID, tags: tags)
        refresh()
        showStatus("Tags updated")
    }

    func sendReply(taskID: String, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = TaskStore.addComment(taskID: taskID, author: "user", body: trimmed)
        refresh()
        startProcessing(taskID)
    }

    func startProcessing(_ taskID: String) {
        guard !AgentRunner.shared.isRunning(taskID) else { return }
        _ = TaskStore.setStatus(taskID, .inProgress)
        refresh()
        let cfg = Config.load()
        Swift.Task.detached(priority: .userInitiated) {
            await AgentRunner.shared.process(taskID: taskID, config: cfg)
            await MainActor.run { [weak self] in self?.refresh() }
        }
    }

    func runNow(_ taskID: String) {
        startProcessing(taskID)
        showStatus("Agent started")
    }

    /// Stop a running task. For OpenCode tasks this terminates the CLI process
    /// (and its child server), which aborts the in-flight model turn.
    func stopTask(_ taskID: String) {
        let killedOpenCode = OpenCodeRunner.cancel(taskID: taskID)
        let killedPi = PiRunner.cancel(taskID: taskID)
        let killedNative = NativeCodingRunner.cancel(taskID: taskID)
        let killed = killedOpenCode || killedPi || killedNative
        if killed {
            TaskStore.setActivity(taskID, "Stopping agent…")
        }
        TaskStore.setStatus(taskID, .todo)
        TaskStore.setNotifyOnFinish(taskID, false)
        refresh()
        showStatus(killed ? "Stopping agent…" : "Stop requested")
    }

    func approveChanges(taskID: String) {
        guard let task = tasks.first(where: { $0.id == taskID }), let cs = task.pendingChanges else { return }
        do {
            try Sandbox.apply(cs)
            _ = TaskStore.updateChangeSet(taskID: taskID, changeID: cs.id, status: "approved")
            try? FileManager.default.removeItem(atPath: cs.sandboxDir)
            _ = TaskStore.resolveReview(taskID)
            refresh()
            showStatus("Approved \(cs.files.count) change(s)")
        } catch {
            showStatus("Approval failed: \(error.localizedDescription)")
        }
    }

    func rejectChanges(taskID: String) {
        guard let task = tasks.first(where: { $0.id == taskID }), let cs = task.pendingChanges else { return }
        _ = TaskStore.updateChangeSet(taskID: taskID, changeID: cs.id, status: "rejected")
        try? FileManager.default.removeItem(atPath: cs.sandboxDir)
        _ = TaskStore.resolveReview(taskID)
        refresh()
        showStatus("Changes rejected")
    }

    func openFiles(for task: Task) {
        var items: [FileViewerItem] = []
        var seen = Set<String>()
        let workDir = config.effectiveWorkDir
        for c in task.comments {
            if let cs = c.changes {
                for change in cs.files {
                    guard !seen.contains(change.path) else { continue }
                    seen.insert(change.path)
                    let sandboxPath = cs.sandboxDir + "/" + change.path
                    var content = change.diff ?? ""
                    if change.status != "deleted", let text = try? String(contentsOfFile: sandboxPath, encoding: .utf8) {
                        content = text
                    }
                    items.append(FileViewerItem(path: change.path, content: content.isEmpty ? "(no diff available)" : content,
                                                status: change.status))
                }
            }
            for f in c.files where !seen.contains(f) {
                seen.insert(f)
                let path = f.hasPrefix("/") ? f : workDir + "/" + f
                let content = (try? String(contentsOfFile: path, encoding: .utf8)) ?? "(file not readable at \(path))"
                items.append(FileViewerItem(path: f, content: content, status: "file"))
            }
        }
        guard !items.isEmpty else { return }
        fileBrowser = FileBrowserRequest(taskID: task.id, title: task.title, items: items)
    }

    // MARK: - Worktree review

    func worktreeInfo(for taskID: String) -> WorktreeInfo? {
        guard let task = tasks.first(where: { $0.id == taskID }) else { return nil }
        return WorktreeInfo(task: task)
    }

    func openWorktreeDiff(taskID: String) {
        guard let info = worktreeInfo(for: taskID) else { return }
        do {
            let files = try GitWorktreeManager.changedFiles(info)
            guard !files.isEmpty else {
                showStatus("No changes in the worktree yet")
                return
            }
            let items = files.map { file in
                FileViewerItem(path: file.path,
                                content: file.diff.isEmpty ? "(no diff available)" : file.diff,
                                status: file.status)
            }
            fileBrowser = FileBrowserRequest(taskID: taskID,
                                             title: "Worktree · \(info.branch)",
                                             items: items)
        } catch {
            showStatus("Worktree diff failed: \(error.localizedDescription)")
        }
    }

    func applyWorktree(taskID: String) {
        guard let task = tasks.first(where: { $0.id == taskID }), let info = WorktreeInfo(task: task) else { return }
        let title = task.title
        showStatus("Applying worktree changes…")
        Swift.Task.detached(priority: .userInitiated) {
            do {
                let message = try GitWorktreeManager.apply(info, title: title, taskID: taskID)
                await MainActor.run { [weak self] in
                    TaskStore.clearWorktree(taskID)
                    _ = TaskStore.resolveReview(taskID)
                    self?.refresh()
                    self?.showStatus(message)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.showStatus("Apply failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func discardWorktree(taskID: String) {
        guard let task = tasks.first(where: { $0.id == taskID }), let info = WorktreeInfo(task: task) else { return }
        showStatus("Discarding worktree…")
        Swift.Task.detached(priority: .userInitiated) {
            GitWorktreeManager.discard(info, taskID: taskID)
            await MainActor.run { [weak self] in
                TaskStore.clearWorktree(taskID)
                _ = TaskStore.resolveReview(taskID)
                self?.refresh()
                self?.showStatus("Worktree discarded")
            }
        }
    }

    // MARK: - Integrated terminal

    func openTerminal(cwd: String? = nil, title: String? = nil) {
        let candidate = (cwd ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !candidate.isEmpty {
            terminalCWD = Paths.expandPath(candidate)
        } else {
            terminalCWD = config.effectiveWorkDir
        }
        if let title, !title.isEmpty {
            terminalTitle = title
        } else {
            terminalTitle = URL(fileURLWithPath: terminalCWD).lastPathComponent
        }
        showTerminal = true
    }

    func closeTerminal() {
        showTerminal = false
    }

    // MARK: - Config & tabs

    func saveConfig(_ newConfig: Config) {
        var cfg = newConfig
        cfg.tabs = normalizeTabs(cfg.tabs)
        cfg.save()
        let old = config
        config = cfg
        if old.appearance != cfg.appearance {
            Theme.apply(cfg.appearance)
            // Let the Settings sheet finish its close handler before rebuilding
            // the root view with the new palette.
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .troutAppearanceChanged, object: nil)
            }
        }
        registerHotkey()
        if old.voiceBackend != cfg.voiceBackend || old.voiceName != cfg.voiceName || old.voiceSocket != cfg.voiceSocket || old.voiceBinary != cfg.voiceBinary {
            if voiceConnected || cfg.voiceEnabled { connectVoice(force: true) }
        }
        if old.voiceEnabled && !cfg.voiceEnabled && voiceConnected {
            pauseMicrophoneIfNeeded()
        }
        objectWillChange.send()
        refresh()
    }

    func updateTabs(_ newTabs: [TabConfig]) {
        var cfg = config
        cfg.tabs = normalizeTabs(newTabs)
        cfg.save()
        config = cfg
        if !cfg.tabs.contains(where: { $0.id == selectedTabID }) {
            selectedTabID = cfg.tabs.first?.id ?? "other"
        }
        validateSelection()
        refresh()
    }

    func removeTab(_ id: String) {
        var cfg = config
        guard cfg.removeTab(id) else { return }
        cfg.save()
        config = cfg
        let fresh = TaskStore.load()
        var store = fresh
        for i in store.tasks.indices where store.tasks[i].tabID == id {
            store.tasks[i].tabID = ""
        }
        Paths.withFileLock(Paths.tasksLockFile) { TaskStore.save(store) }
        if selectedTabID == id { selectedTabID = cfg.tabs.first?.id ?? "other" }
        refresh()
    }

    // MARK: - Scheduler (native in-app daemon)

    func toggleAutoRun() {
        autoRunEnabled.toggle()
        lastSchedulerCheck = .distantPast
        showStatus(autoRunEnabled ? "Background agents enabled" : "Background agents paused")
        schedulerTick()
    }

    private func schedulerTick() {
        guard autoRunEnabled else { return }
        let now = Date()
        let mode = config.daemonMode
        let due: Bool
        switch mode {
        case .instant:
            due = now.timeIntervalSince(lastSchedulerCheck) >= 5
        case .responsive:
            due = now.timeIntervalSince(lastSchedulerCheck) >= 300
        case .nightly:
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd HH:mm"
            let stamp = df.string(from: now)
            let dayKey = String(stamp.prefix(10))
            let timeKey = String(stamp.suffix(5))
            due = timeKey == config.nightlyTime && nightlyDoneDay != dayKey
            if due { nightlyDoneDay = dayKey }
        }
        guard due else { return }
        lastSchedulerCheck = now
        let candidates = tasks.filter { t in
            t.needsAgentResponse && !t.processing && !AgentRunner.shared.isRunning(t.id) && t.pendingChanges == nil
        }
        for task in candidates.prefix(2) {
            startProcessing(task.id)
        }
    }

    // MARK: - Finish notices

    private func drainFinishNoticesIfPossible() {
        guard voiceOutputReady, !conductorSpeaking, !conductorRunning,
              !conductorDictating, voiceError == nil else { return }
        let notices = TaskStore.takeFinishNotices()
        guard !notices.isEmpty else { return }
        var chunks: [String] = []
        for notice in notices {
            let text = notice.message.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            conductorEntries.append(ConductorEntry(kind: .system, text: text))
            conversation.append(LLMMessage(role: "assistant", content: text))
            chunks.append(text)
        }
        guard !chunks.isEmpty else { return }
        speak(chunks: chunks)
    }

    // MARK: - Hotkey

    func hotkeyDisplayName() -> String {
        let raw = config.voiceHotkey.trimmingCharacters(in: .whitespaces).lowercased()
        if raw.isEmpty || raw == "off" { return "off" }
        if let spec = HotkeySpec.parse(raw) { return spec.label }
        return raw
    }

    func registerHotkey() {
        conductorHotkey.unregister()
        let raw = config.voiceHotkey.trimmingCharacters(in: .whitespaces)
        if raw.isEmpty || raw.lowercased() == "off" {
            hotkeyLabel = ""
            hotkeyAvailable = true
            return
        }
        guard let spec = HotkeySpec.parse(raw) else {
            hotkeyLabel = ""
            hotkeyAvailable = false
            return
        }
        hotkeyLabel = spec.label
        let ok = conductorHotkey.register(spec, onPress: { [weak self] in
            Swift.Task { @MainActor in self?.hotkeyDown() }
        }, onRelease: { [weak self] in
            Swift.Task { @MainActor in self?.hotkeyUp() }
        })
        let wasAvailable = hotkeyAvailable
        hotkeyAvailable = ok
        if ok {
            conductorEntries.removeAll { $0.kind == .system && $0.text.contains("already used by another app") }
        } else if wasAvailable && !conductorEntries.contains(where: { $0.text.contains("already used by another app") }) {
            conductorEntries.append(ConductorEntry(
                kind: .system,
                text: "The dictation shortcut \(spec.label) is already used by another app. Pick another in Settings."
            ))
        }
    }

    private func hotkeyDown() {
        guard hotkeyAvailable else { return }
        if !voiceConnected {
            guard config.voiceEnabled || voiceForced else {
                showStatus("Voice is disabled — enable it in Settings")
                return
            }
            pendingHotkeyStart = true
            voiceForced = true
            connectVoice(force: false)
            return
        }
        guard !conductorDictating else { return }
        guard micReady || legacyDictation else {
            showStatus("Voice models are still loading — try again in a moment")
            return
        }
        if conductorSpeaking || conductorRunning { bargeIn() }
        conductorPartial = ""
        conductorStatus = ""
        conductorDictating = true
        conductorState = "dictating"
        updateVoiceBand()
        if supportsInAppDictate && !legacyDictation {
            do {
                try voiceClient.dictateStart()
                return
            } catch {
                legacyDictation = true
            }
        }
        do {
            try voiceClient.listen(true)
            conductorListening = true
        } catch {
            conductorDictating = false
            showVoiceError(error.localizedDescription)
        }
    }

    private func hotkeyUp() {
        guard conductorDictating else { return }
        if legacyDictation {
            conductorDictating = false
            conductorState = micReady ? "thinking" : "ready"
            voiceThinking = true
            conductorStatus = "transcribing…"
            updateVoiceBand()
            try? voiceClient.listen(false)
            return
        }
        do {
            try voiceClient.dictateEnd()
            conductorDictating = false
            conductorState = "thinking"
            conductorStatus = "transcribing…"
            voiceThinking = true
            updateVoiceBand()
        } catch {
            conductorDictating = false
            updateVoiceBand()
        }
    }

    // MARK: - Voice client

    private func setupVoiceCallbacks() {
        voiceClient.onEvent = { [weak self] event in
            self?.handleVoiceEvent(event)
        }
        voiceClient.onDisconnect = { [weak self] message in
            guard let self else { return }
            self.voiceConnected = false
            self.voiceConnecting = false
            self.conductorSpeaking = false
            self.conductorDictating = false
            self.micReady = false
            self.ttsReady = false
            self.conductorState = "offline"
            self.conductorStatus = "voice helper disconnected"
            self.voiceThinking = false
            self.voiceUserSpeaking = false
            self.updateVoiceBand()
            self.conductorEntries.append(ConductorEntry(kind: .system, text: "Voice stopped: \(message). Press r to reconnect."))
        }
    }

    func connectVoice(force: Bool) {
        guard !voiceConnecting else { return }
        voiceConnecting = true
        voiceError = nil
        conductorState = "starting"
        conductorStatus = "starting local voice helper…"
        let cfg = Config.load()
        let client = voiceClient
        Swift.Task.detached(priority: .userInitiated) {
            do {
                try client.connectOrLaunch(config: cfg, force: force)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.voiceConnecting = false
                    self.voiceConnected = true
                    self.voiceError = nil
                    self.registerHotkey()
                    self.conductorState = "loading"
                    self.conductorStatus = "voice helper connected; loading models…"
                    try? client.listen(true)
                    self.conductorListening = true
                    self.micReady = false
                    try? client.ping()
                    if self.pendingHotkeyStart {
                        self.pendingHotkeyStart = false
                        self.hotkeyDown()
                    }
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.voiceConnecting = false
                    self.voiceConnected = false
                    self.voiceError = error.localizedDescription
                    self.conductorState = "offline"
                    self.conductorStatus = "voice helper unavailable"
                    self.conductorEntries.append(ConductorEntry(
                        kind: .system,
                        text: "Voice is unavailable: \(error.localizedDescription)\nYou can still type. Press r to retry, or open Settings to check voice settings."
                    ))
                }
            }
        }
    }

    private func showVoiceError(_ message: String) {
        voiceError = message
        conductorEntries.append(ConductorEntry(kind: .system, text: "Voice error: \(message)"))
    }

    private func handleVoiceEvent(_ event: VoiceEvent) {
        switch event.type {
        case "ready":
            if let caps = event.capabilities {
                supportsInAppDictate = caps.contains("dictate")
                if !caps.contains("unified") && !attemptedHelperUpgrade {
                    // Older helper build (Parakeet EOU 120M). Restart once so
                    // the app launches the bundled Parakeet Unified sidecar.
                    attemptedHelperUpgrade = true
                    connectVoice(force: true)
                    return
                }
                if !caps.contains("prewarm") && !attemptedHelperUpgrade {
                    // Older helper build: restart once so it uses the new
                    // `--hotkey off` launch options and prewarms all TTS buckets.
                    attemptedHelperUpgrade = true
                    connectVoice(force: true)
                    return
                }
            } else if !attemptedHelperUpgrade {
                // A warm helper from an older build may still own the global
                // hotkey and draw its floating pill. Restart it once with the
                // app's `--hotkey off` launch options.
                attemptedHelperUpgrade = true
                connectVoice(force: true)
                return
            }
            conductorState = event.state ?? "listening"
            if let msg = event.message { conductorStatus = msg }
            switch event.state {
            case "input-only":
                conductorListening = true; micReady = true; ttsReady = false
            case "ready":
                conductorListening = false; micReady = false; ttsReady = true
            case "paused":
                conductorListening = false; micReady = true; ttsReady = true
            default:
                conductorListening = true; micReady = true; ttsReady = true
            }
            if conductorState == "listening" { conductorListening = true }
            updateVoiceBand()
        case "status":
            if let state = event.state { conductorState = state }
            if let msg = event.message { conductorStatus = msg }
            if event.state == "listening" && micReady { conductorListening = true }
            if event.state == "paused" || event.state == "muted" || event.state == "offline" {
                conductorListening = false
            }
            if event.state == "speaking" { conductorSpeaking = true }
            updateVoiceBand()
        case "level":
            let levels = VoiceLevels(rms: event.rms ?? 0, low: event.low ?? 0,
                                     mid: event.mid ?? 0, high: event.high ?? 0)
            NotificationCenter.default.post(name: .troutVoiceLevels, object: levels)
        case "partial":
            let text = (event.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            conductorPartial = text
            if conductorSpeaking || conductorRunning { bargeIn() }
            if !text.isEmpty { voiceUserSpeaking = true }
            updateVoiceBand()
        case "eou":
            let text = (event.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            conductorPartial = ""
            conductorDictating = false
            legacyDictation = false
            voiceUserSpeaking = false
            guard !text.isEmpty else {
                updateVoiceBand()
                return
            }
            if conductorSpeaking || conductorRunning { bargeIn() }
            conductorEntries.append(ConductorEntry(kind: .user, text: text))
            appendConversation(role: "user", text: text)
            voiceThinking = true
            runConductorTurn(text: text, voiceInitiated: true)
        case "dictate":
            switch event.state {
            case "recording":
                if conductorSpeaking || conductorRunning { bargeIn() }
                conductorDictating = true
                dictationListeningBefore = conductorListening
                conductorPartial = ""
                conductorStatus = ""
                conductorState = "dictating"
                conductorListening = true
                updateVoiceBand()
            case "processing":
                conductorDictating = false
                voiceUserSpeaking = false
                conductorState = "thinking"
                conductorStatus = "transcribing…"
                voiceThinking = true
                updateVoiceBand()
            default:
                conductorDictating = false
                legacyDictation = false
                voiceUserSpeaking = false
                conductorListening = dictationListeningBefore
                conductorStatus = ""
                voiceThinking = false
                switch conductorState {
                case "dictating", "thinking", "loading", "starting":
                    conductorState = conductorListening ? "listening" : (micReady ? "ready" : "text only")
                default: break
                }
                updateVoiceBand()
            }
        case "hotkey":
            if let text = event.text?.lowercased(), text != "off", let msg = event.message {
                // Only informational; the app owns the hotkey.
                _ = msg
            }
            if event.state == "unavailable", let msg = event.message {
                conductorEntries.append(ConductorEntry(kind: .system, text: "Dictation shortcut unavailable: \(msg)"))
            }
        case "spoken":
            conductorSpeaking = false
            conductorStatus = ""
            voiceThinking = false
            conductorState = conductorListening ? "listening" : (micReady ? "ready" : (voiceConnected ? "ready" : "text only"))
            updateVoiceBand()
            drainFinishNoticesIfPossible()
        case "error":
            let msg = event.message ?? "voice error"
            if msg.contains("unknown command") && (msg.contains("dictate_start") || msg.contains("dictate_end")) {
                supportsInAppDictate = false
                legacyDictation = true
                if conductorDictating {
                    try? voiceClient.listen(true)
                    conductorListening = true
                }
            } else {
                showVoiceError(msg)
                if msg.lowercased().contains("disconnected") || msg.contains("voice unavailable") {
                    voiceConnected = false
                    conductorState = "offline"
                    conductorSpeaking = false
                    conductorDictating = false
                    voiceThinking = false
                    voiceUserSpeaking = false
                    updateVoiceBand()
                }
            }
        default:
            break
        }
    }

    var voiceOutputReady: Bool {
        voiceConnected && ttsReady && (config.voiceEnabled || voiceForced)
    }

    var canSpeakReplies: Bool {
        voiceOutputReady && isConductorTab
    }

    private func updateVoiceBand() {
        let newMode: PlasmaMode?
        if conductorDictating || voiceUserSpeaking {
            newMode = .listening
        } else if conductorSpeaking {
            newMode = .speaking
        } else if voiceThinking {
            newMode = .idle
        } else {
            newMode = nil
        }
        if voiceBandMode != newMode {
            voiceBandMode = newMode
        }
    }

    func toggleMicrophone() {
        if !voiceConnected {
            voiceForced = true
            connectVoice(force: true)
            return
        }
        if conductorDictating { return }
        if !micReady && !conductorListening {
            if conductorState == "loading" || conductorState == "starting" {
                conductorListening = true
                conductorStatus = "microphone will start when the models finish loading"
                try? voiceClient.listen(true)
            } else {
                conductorStatus = "microphone is unavailable; typed messages still work"
            }
            return
        }
        conductorListening.toggle()
        try? voiceClient.listen(conductorListening)
        if !conductorListening {
            conductorState = "paused"
            conductorStatus = "microphone paused"
        } else {
            conductorState = "listening"
            conductorStatus = "microphone live"
        }
    }

    private func resumeMicrophone() {
        guard voiceConnected, !conductorDictating else { return }
        if !micReady {
            if conductorState == "loading" || conductorState == "starting" {
                conductorListening = true
                try? voiceClient.listen(true)
            }
            return
        }
        if !conductorListening {
            conductorListening = true
            try? voiceClient.listen(true)
        }
    }

    private func pauseMicrophoneIfNeeded() {
        guard voiceConnected, !conductorDictating else { return }
        conductorListening = false
        conductorSpeaking = false
        voiceThinking = false
        voiceUserSpeaking = false
        try? voiceClient.stop()
        try? voiceClient.listen(false)
        updateVoiceBand()
    }

    func stopSpeaking() {
        conductorSpeaking = false
        voiceThinking = false
        voiceUserSpeaking = false
        try? voiceClient.stop()
        conductorState = conductorListening ? "listening" : (micReady ? "ready" : (voiceConnected ? "ready" : "text only"))
        updateVoiceBand()
    }

    func reconnectVoice() {
        voiceForced = true
        connectVoice(force: true)
    }

    private func bargeIn() {
        conductorTurn += 1
        conductorRunning = false
        conductorSpeaking = false
        conductorStatus = ""
        voiceThinking = false
        voiceUserSpeaking = false
        try? voiceClient.stop()
        conductorState = conductorListening ? "listening" : (micReady ? "ready" : (voiceConnected ? "ready" : "text only"))
        updateVoiceBand()
    }

    // MARK: - Conductor turns

    func sendConductorText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if conductorSpeaking || conductorRunning { bargeIn() }
        conductorEntries.append(ConductorEntry(kind: .user, text: trimmed))
        appendConversation(role: "user", text: trimmed)
        runConductorTurn(text: trimmed, voiceInitiated: false)
    }

    private func appendConversation(role: String, text: String) {
        if let last = conversation.last, last.role == role {
            conversation[conversation.count - 1].content += "\n\n" + text
        } else {
            conversation.append(LLMMessage(role: role, content: text))
        }
        if conversation.count > 20 {
            conversation = Array(conversation.suffix(20))
        }
    }

    private func runConductorTurn(text: String, voiceInitiated: Bool) {
        conductorTurn += 1
        let turn = conductorTurn
        conductorRunning = true
        conductorState = "thinking"
        conductorStatus = "thinking…"
        voiceThinking = voiceInitiated
        updateVoiceBand()

        var history: [LLMMessage] = []
        for msg in conversation {
            if let last = history.last, last.role == msg.role {
                history[history.count - 1].content += "\n\n" + msg.content
            } else {
                history.append(msg)
            }
        }
        let cfgSeed = Config.load()
        let runCfg = cfgSeed.configForTab(cfgSeed.conductorTab())

        Swift.Task.detached(priority: .userInitiated) {
            let router = ModelRouter()
            do {
                let result = try await router.runTurn(config: runCfg, history: history)
                await MainActor.run { [weak self] in
                    self?.handleConductorReply(turn: turn, result: result)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.handleConductorError(turn: turn, error: error)
                }
            }
        }
    }

    private func handleConductorReply(turn: Int, result: RouterResult) {
        guard turn == conductorTurn else { return }
        conductorRunning = false
        let text = result.reply
        let reply = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "I didn't get a response." : text.trimmingCharacters(in: .whitespacesAndNewlines)
        for note in result.notes {
            conductorEntries.append(ConductorEntry(kind: .system, text: "Model chain: \(note)"))
        }
        conductorEntries.append(ConductorEntry(kind: .assistant, text: reply, actions: result.actions,
                                               via: "via \(result.stage)"))
        conductorStatus = ""
        let spoken = SpeechText.speakable(reply)
        appendConversation(role: "assistant", text: spoken.isEmpty ? reply : spoken)
        refresh()

        if canSpeakReplies {
            speak(chunks: [spoken.isEmpty ? reply : spoken])
        } else {
            voiceThinking = false
            conductorState = conductorListening ? "listening" : (micReady ? "ready" : (voiceConnected ? "ready" : "text only"))
            updateVoiceBand()
        }
    }

    private func handleConductorError(turn: Int, error: Error) {
        guard turn == conductorTurn else { return }
        conductorRunning = false
        voiceThinking = false
        conductorStatus = ""
        conductorState = conductorListening ? "listening" : (voiceConnected ? (micReady ? "ready" : "ready") : "text only")
        conductorEntries.append(ConductorEntry(kind: .system, text: "Conductor error: \(error.localizedDescription)"))
        updateVoiceBand()
    }

    private func speak(chunks: [String]) {
        guard voiceConnected, ttsReady, !chunks.isEmpty else {
            voiceThinking = false
            updateVoiceBand()
            return
        }
        conductorSpeaking = true
        conductorState = "speaking"
        updateVoiceBand()
        let voice = config.voiceName.trimmingCharacters(in: .whitespaces)
        do {
            for chunk in chunks {
                try voiceClient.speak(chunk, voice: voice.isEmpty ? nil : voice)
            }
            try voiceClient.speakEnd()
        } catch {
            conductorSpeaking = false
            conductorState = conductorListening ? "listening" : (voiceConnected ? "ready" : "text only")
            showVoiceError(error.localizedDescription)
            updateVoiceBand()
        }
    }


    func cycleSelectedStatusForDetail(_ taskID: String) {
        _ = TaskStore.cycleStatus(taskID)
        refresh()
    }

    func sendDraft(taskID: String) {
        guard let task = tasks.first(where: { $0.id == taskID }), let draft = task.pendingDraft else { return }
        let cfg = Config.load()
        showStatus("Sending email to \(draft.to)…")
        Swift.Task.detached(priority: .userInitiated) {
            do {
                try await EmailSender.send(config: cfg, draft: draft)
                await MainActor.run { [weak self] in
                    TaskStore.updateEmailDraft(taskID: taskID, status: "sent")
                    _ = TaskStore.resolveReview(taskID)
                    self?.refresh()
                    self?.showStatus("Email sent to \(draft.to)")
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.showStatus("Email failed: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Keyboard shortcuts

    /// Returns true when the event was consumed.
    func handleKeyEvent(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.contains(.command) {
            if event.keyCode == 36 { // cmd+return sends focused reply/conductor handled in views
                return false
            }
            return false
        }
        // If the responder is a text editor, let it type. Escape is allowed to
        // bubble to the view that owns focus.
        let editing = NSApp.keyWindow?.firstResponder is NSTextView
        // Ctrl-C stops the focused/selected running task (OpenCode process).
        if mods.contains(.control), event.keyCode == 8, !editing {
            if let id = detailTaskID ?? cursorTaskID,
               tasks.first(where: { $0.id == id })?.processing == true {
                stopTask(id)
                return true
            }
            return false
        }
        if mods.contains(.control) || mods.contains(.option) { return false }

        if editing {
            if event.keyCode == 53 { // esc: resign focus
                NSApp.keyWindow?.makeFirstResponder(nil)
                return true
            }
            return false
        }

        if showAddTask || showConfig || showTabManager || showSkills || tagsTaskID != nil || fileBrowser != nil {
            if event.keyCode == 53 {
                showAddTask = false; showConfig = false; showTabManager = false; showSkills = false
                tagsTaskID = nil; fileBrowser = nil
                return true
            }
            return false
        }

        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let shift = mods.contains(.shift)

        if let detailID = detailTaskID {
            switch event.keyCode {
            case 53: closeDetail(); return true
            case 36: return false
            default: break
            }
            switch chars {
            case "r": focusReplyToken += 1; return true
            case "f":
                if let task = tasks.first(where: { $0.id == detailID }) { openFiles(for: task) }
                return true
            case "a":
                approveChanges(taskID: detailID); return true
            case "x":
                rejectChanges(taskID: detailID); return true
            case "q": NSApp.terminate(nil); return true
            case "c": showConfig = true; return true
            default: return false
            }
        }

        if isConductorTab {
            switch event.keyCode {
            case 48:
                cycleTab(forward: !shift); return true
            default: break
            }
            if let num = Int(chars), num >= 1 && num <= tabs.count {
                selectTab(tabs[num - 1].id); return true
            }
            switch chars {
            case "i": focusConductorInputToken += 1; return true
            case "v": toggleMicrophone(); return true
            case "s": stopSpeaking(); return true
            case "r": reconnectVoice(); return true
            case "T": showTabManager = true; return true
            case "c": showConfig = true; return true
            case "K": showSkills = true; return true
            case "q": NSApp.terminate(nil); return true
            default: break
            }
            if event.keyCode == 53 {
                conductorStatus = ""
                conductorPartial = ""
                return true
            }
            return false
        }

        // Task list
        switch event.keyCode {
        case 48: cycleTab(forward: !shift); return true
        case 125: moveCursor(1); return true
        case 126: moveCursor(-1); return true
        case 36:
            if let id = cursorTaskID { openTask(id) }
            return true
        case 53:
            detailTaskID = nil
            return true
        case 51, 117:
            deleteSelectedTask(); return true
        default: break
        }
        if let num = Int(chars), num >= 1 && num <= tabs.count {
            selectTab(tabs[num - 1].id); return true
        }
        switch chars {
        case "j": moveCursor(1); return true
        case "k": moveCursor(-1); return true
        case "n": showAddTask = true; return true
        case "s": cycleSelectedStatus(); return true
        case "t":
            if let id = cursorTaskID { tagsTaskID = id }
            return true
        case "/": focusFilterToken += 1; return true
        case "d": deleteSelectedTask(); return true
        case "R": refresh(); showStatus("Reloaded tasks"); return true
        case "T": showTabManager = true; return true
        case "K": showSkills = true; return true
        case "c": showConfig = true; return true
        case "q": NSApp.terminate(nil); return true
        default: break
        }
        return false
    }

    // MARK: - Footer hints

    var footerHints: [(String, String, Bool)] {
        if detailTaskID != nil {
            return [("r", "reply", false), ("f", "files", false), ("a", "approve", false),
                    ("x", "reject", false), ("⌃C", "stop", false), ("esc", "back", false), ("⌘↩", "send", true)]
        }
        if isConductorTab {
            var hints: [(String, String, Bool)] = [("i", "type", false), ("v", "voice", false)]
            if !hotkeyLabel.isEmpty {
                hints.append((hotkeyLabel, "dictate", true))
            }
            hints.append(contentsOf: [("s", "stop", false), ("r", "reconnect", false),
                                      ("T", "tabs", false), ("c", "settings", false),
                                      ("tab", "next tab", false), ("q", "quit", false)])
            return hints
        }
        return [("n", "new", true), ("↵", "open", false), ("s", "status", false),
                ("/", "filter", false), ("t", "tags", false), ("d", "delete", false),
                ("T", "tabs", false), ("K", "skills", false), ("c", "settings", false),
                ("tab", "next tab", false), ("q", "quit", false)]
    }
}
