import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var window: NSWindow?
    private var rootView: RootView?
    private var appearanceObserver: NSObjectProtocol?
    private var systemThemeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        buildMenu()
        Theme.apply(model.config.appearance)

        appearanceObserver = NotificationCenter.default.addObserver(forName: .troutAppearanceChanged, object: nil, queue: .main) { [weak self] _ in
            self?.rebuildRootView()
        }
        systemThemeObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.model.config.appearance == "system" else { return }
            Theme.apply("system")
            self.rebuildRootView()
        }

        let rect = NSRect(x: 0, y: 0, width: 1180, height: 780)
        let w = NSWindow(contentRect: rect,
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "Trout"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.backgroundColor = Theme.windowBg
        w.minSize = NSSize(width: 980, height: 660)
        w.isReleasedWhenClosed = false
        w.setFrameAutosaveName("TroutMainWindow")
        w.collectionBehavior = [.fullScreenPrimary]
        w.center()

        let root = RootView(model: model)
        w.contentView = root
        rootView = root
        window = w
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(root)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func rebuildRootView() {
        guard let w = window else { return }
        let root = RootView(model: model)
        w.backgroundColor = Theme.windowBg
        w.contentView = root
        rootView = root
        w.makeFirstResponder(root)
        w.displayIfNeeded()
    }

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Trout", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Trout", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Trout", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        let newTask = NSMenuItem(title: "New Task", action: #selector(newTask), keyEquivalent: "n")
        newTask.target = self
        fileMenu.addItem(newTask)
        let closeItem = NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenu.addItem(closeItem)
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        let conductor = NSMenuItem(title: "Conductor", action: #selector(openConductor), keyEquivalent: "0")
        conductor.target = self
        viewMenu.addItem(conductor)
        let tabManager = NSMenuItem(title: "Manage Tabs", action: #selector(openTabManager), keyEquivalent: "t")
        tabManager.keyEquivalentModifierMask = [.command, .shift]
        tabManager.target = self
        viewMenu.addItem(tabManager)
        let skills = NSMenuItem(title: "Skills", action: #selector(openSkills), keyEquivalent: "k")
        skills.keyEquivalentModifierMask = [.command, .shift]
        skills.target = self
        viewMenu.addItem(skills)
        viewItem.submenu = viewMenu
        main.addItem(viewItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }

    @objc private func openSettings() { model.showConfig = true }
    @objc private func openConductor() { model.selectTab("conductor") }
    @objc private func openTabManager() { model.showTabManager = true }
    @objc private func openSkills() { model.showSkills = true }
    @objc private func newTask() {
        if !model.isConductorTab { model.showAddTask = true }
    }
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let args = CommandLine.arguments
    if let idx = args.firstIndex(of: "--snapshot") {
        application.setActivationPolicy(.accessory)
        let out = idx + 1 < args.count ? args[idx + 1] : "/tmp/trout-shots"
        SnapshotTool.run(outputDir: out)
        exit(0)
    }
    if let idx = args.firstIndex(of: "--run-task"), idx + 1 < args.count {
        let id = args[idx + 1]
        let cfg = Config.load()
        let store = TaskStore.load()
        guard store.tasks.contains(where: { $0.id == id }) else {
            FileHandle.standardError.write(Data("task \(id) not found\n".utf8))
            exit(1)
        }
        let sem = DispatchSemaphore(value: 0)
        Swift.Task.detached {
            await AgentRunner.shared.process(taskID: id, config: cfg)
            sem.signal()
        }
        sem.wait()
        print("done")
        exit(0)
    }
    if args.contains("--voice-check") {
        let cfg = Config.load()
        let client = VoiceClient()
        var ready = false
        client.onEvent = { ev in
            print("event:\(ev.type) state:\(ev.state ?? "-") caps:\(ev.capabilities?.joined(separator: ",") ?? "-") msg:\(ev.message ?? "")")
            if ev.type == "ready" { ready = true }
        }
        client.onDisconnect = { msg in print("disconnected: \(msg)") }
        do { try client.connectOrLaunch(config: cfg, force: false) }
        catch { print("connect error: \(error.localizedDescription)"); exit(1) }
        let deadline = Date().addingTimeInterval(45)
        while !ready && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        client.disconnect()
        print(ready ? "voice ready" : "timeout waiting for ready")
        exit(ready ? 0 : 1)
    }
    if let idx = args.firstIndex(of: "--ask"), idx + 1 < args.count {
        let text = args[(idx + 1)...].joined(separator: " ")
        let cfg = Config.load()
        let runCfg = cfg.configForTab(cfg.conductorTab())
        let sem = DispatchSemaphore(value: 0)
        Swift.Task.detached {
            let router = ModelRouter()
            do {
                let result = try await router.runTurn(config: runCfg, history: [LLMMessage(role: "user", content: text)])
                print(result.reply)
                print("[stage] " + result.stage)
                for note in result.notes { print("[chain] " + note) }
                if !result.actions.isEmpty { print("[actions] " + result.actions.joined(separator: "; ")) }
            } catch {
                FileHandle.standardError.write(Data("conductor error: \(error.localizedDescription)\n".utf8))
            }
            sem.signal()
        }
        sem.wait()
        exit(0)
    }
    if let idx = args.firstIndex(of: "--apply-worktree"), idx + 1 < args.count {
        let id = args[idx + 1]
        guard let task = TaskStore.load().tasks.first(where: { $0.id == id }), let info = WorktreeInfo(task: task) else {
            FileHandle.standardError.write(Data("task \(id) has no worktree\n".utf8))
            exit(1)
        }
        do {
            let msg = try GitWorktreeManager.apply(info, title: task.title, taskID: id)
            TaskStore.clearWorktree(id)
            print(msg)
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("apply worktree failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
    if let idx = args.firstIndex(of: "--discard-worktree"), idx + 1 < args.count {
        let id = args[idx + 1]
        guard let task = TaskStore.load().tasks.first(where: { $0.id == id }), let info = WorktreeInfo(task: task) else {
            FileHandle.standardError.write(Data("task \(id) has no worktree\n".utf8))
            exit(1)
        }
        GitWorktreeManager.discard(info, taskID: id)
        TaskStore.clearWorktree(id)
        print("discarded")
        exit(0)
    }
    if let idx = args.firstIndex(of: "--approve-task"), idx + 1 < args.count {
        let id = args[idx + 1]
        guard let task = TaskStore.load().tasks.first(where: { $0.id == id }), let cs = task.pendingChanges else {
            FileHandle.standardError.write(Data("task \(id) has no pending changes\n".utf8))
            exit(1)
        }
        do {
            try Sandbox.apply(cs)
            _ = TaskStore.updateChangeSet(taskID: id, changeID: cs.id, status: "approved")
            try? FileManager.default.removeItem(atPath: cs.sandboxDir)
            print("approved \(cs.files.count) change(s)")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("approve failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
    if let idx = args.firstIndex(of: "--reject-task"), idx + 1 < args.count {
        let id = args[idx + 1]
        guard let task = TaskStore.load().tasks.first(where: { $0.id == id }), let cs = task.pendingChanges else {
            FileHandle.standardError.write(Data("task \(id) has no pending changes\n".utf8))
            exit(1)
        }
        _ = TaskStore.updateChangeSet(taskID: id, changeID: cs.id, status: "rejected")
        try? FileManager.default.removeItem(atPath: cs.sandboxDir)
        print("rejected")
        exit(0)
    }
    let delegate = AppDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.regular)
    application.run()
}
