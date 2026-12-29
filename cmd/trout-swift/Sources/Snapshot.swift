import AppKit
import Foundation

/// Development helper: renders the main screens to PNG files without needing
/// screen-recording permission. Usage: `Trout --snapshot /tmp/trout-shots`.
@MainActor
enum SnapshotTool {
    static func run(outputDir: String) {
        let dir = URL(fileURLWithPath: outputDir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = AppModel()
        if let env = ProcessInfo.processInfo.environment["TROUT_APPEARANCE"], !env.isEmpty {
            model.config.appearance = env
        }
        Theme.apply(model.config.appearance)
        model.config.voiceEnabled = false
        model.autoRunEnabled = false

        let size = NSSize(width: 1180, height: 780)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -3000, y: -3000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.backgroundColor = Theme.windowBg
        let root = RootView(model: model)
        root.frame = NSRect(origin: .zero, size: size)
        window.contentView = root
        window.orderFront(nil)

        func settle(_ seconds: TimeInterval = 0.35) {
            let until = Date().addingTimeInterval(seconds)
            while Date() < until {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            root.layoutSubtreeIfNeeded()
            root.refreshForSnapshot()
        }

        func capture(_ name: String, _ view: NSView? = nil) {
            let target = view ?? root
            target.layoutSubtreeIfNeeded()
            target.displayIfNeeded()
            guard let rep = target.bitmapImageRepForCachingDisplay(in: target.bounds) else { return }
            target.cacheDisplay(in: target.bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: dir.appendingPathComponent("\(name).png"))
            }
        }

        // 1. Task list (Other + Coding)
        model.selectedTabID = "coding"
        settle()
        capture("01-list-coding")
        if let other = model.tabs.first(where: { $0.id == "other" }) { model.selectTab(other.id); settle(); capture("02-list-other") }

        // 2. Detail of the first task in coding/other with comments
        if let task = model.tasks.first(where: { !$0.comments.isEmpty }) {
            model.openTask(task.id)
            settle()
            capture("03-detail")
            if ProcessInfo.processInfo.environment["TROUT_SNAPSHOT_CHANGES"] == "1" {
                root.showChangesTabForSnapshot()
                settle()
                capture("03b-changes")
            }
            model.closeDetail()
            settle()
        }

        // 2b. Running agent states (in-memory only)
        model.selectedTabID = "coding"
        if !model.tasks.isEmpty {
            model.tasks[0].processing = true
            model.tasks[0].currentActivity = "Writing src/theme.ts"
            model.cursorTaskID = model.tasks[0].id
            model.selectedTabID = model.config.tabs.first(where: { $0.id == "coding" })?.id ?? "coding"
            model.tasks[0].category = .coding
            model.tasks[0].tabID = ""
            settle(0.4)
            capture("13-list-running")
            model.detailTaskID = model.tasks[0].id
            settle(0.4)
            capture("14-detail-running")
            model.detailTaskID = nil
            model.tasks[0].processing = false
            model.tasks[0].currentActivity = ""
        }

        // 3. Conductor welcome
        model.selectedTabID = "conductor"
        settle()
        capture("04-conductor-welcome")

        // 4. Conductor conversation + bottom band
        model.conductorEntries = [
            ConductorEntry(kind: .system, text: "Talk to Trout here. Hold F8 to dictate, press the microphone or v to listen, or type a message."),
            ConductorEntry(kind: .user, text: "What's on my plate today?"),
            ConductorEntry(kind: .assistant, text: "You have two open tasks: fix the Google login bug and finish the dark mode toggle. Both have unread replies from the agent.",
                           actions: ["listed 2 task(s)"]),
            ConductorEntry(kind: .user, text: "Approve the pending changes for the dark mode task."),
            ConductorEntry(kind: .assistant, text: "Done — I applied the two file changes to your project. The task is still in progress.",
                           actions: ["approved 2 change(s) for Add dark mode"]),
        ]
        model.conductorState = "speaking"
        model.conductorSpeaking = true
        model.voiceConnected = true
        model.micReady = true
        model.ttsReady = true
        model.voiceBandMode = .speaking
        settle(0.5)
        capture("05-conductor-speaking")

        model.conductorSpeaking = false
        model.conductorDictating = true
        model.conductorState = "dictating"
        model.voiceBandMode = .listening
        model.conductorPartial = "remind me to review the pull request"
        settle(0.5)
        capture("06-conductor-dictating")
        model.conductorDictating = false
        model.conductorPartial = ""
        model.voiceBandMode = nil
        model.voiceConnected = false
        model.conductorSpeaking = false

        // 5. Sheets
        let addSheet = AddTaskSheet.makeWindow(model: model, onClose: {})
        if let view = addSheet.contentView {
            view.layoutSubtreeIfNeeded()
            capture("07-add-task", view)
        }
        let settings = SettingsSheet.makeWindow(model: model, onClose: {})
        if let view = settings.contentView {
            view.layoutSubtreeIfNeeded()
            capture("08-settings", view)
        }
        let tabsSheet = TabManagerSheet.makeWindow(model: model, onClose: {})
        if let view = tabsSheet.contentView {
            view.layoutSubtreeIfNeeded()
            capture("09-tabs", view)
        }
        let skills = SkillsSheet.makeWindow(model: model, onClose: {})
        if let view = skills.contentView {
            view.layoutSubtreeIfNeeded()
            capture("10-skills", view)
        }
        let sampleReq = FileBrowserRequest(taskID: "demo", title: "Add dark mode", items: [
            FileViewerItem(path: "src/theme.ts",
                           content: "--- a/src/theme.ts\n+++ b/src/theme.ts\n@@ -1,4 +1,7 @@\n export type Theme = 'light' | 'dark'\n-export const defaultTheme: Theme = 'light'\n+export const defaultTheme: Theme = 'dark'\n+export function toggleTheme(theme: Theme): Theme {\n+  return theme === 'light' ? 'dark' : 'light'\n+}\n", status: "modified"),
            FileViewerItem(path: "src/App.tsx", content: "export function App() {\n  return <div>Hello</div>\n}\n", status: "added"),
        ])
        let fb = FileBrowserSheet.makeWindow(request: sampleReq, onClose: {})
        if let view = fb.contentView {
            view.layoutSubtreeIfNeeded()
            capture("11-file-browser", view)
        }
        // Integrated terminal overlay
        model.openTerminal(cwd: "/tmp/opencode-test", title: "opencode-test")
        settle(1.2)
        root.sendTerminalCommand("echo hello")
        settle(0.35)
        capture("16-terminal-typed")
        root.sendTerminalCommand("\r")
        settle(0.6)
        root.sendTerminalCommand("ls --color=always\r")
        settle(0.6)
        capture("15-terminal")
        model.closeTerminal()
        settle(0.2)

        let tagsWindow = TagsSheet.makeWindow(model: model, taskID: model.tasks.first?.id ?? "", onClose: {})
        if let view = tagsWindow.contentView {
            view.layoutSubtreeIfNeeded()
            capture("12-tags", view)
        }
        print("snapshots written to \(dir.path)")
    }
}

extension RootView {
    func refreshForSnapshot() {
        needsLayout = true
        layoutSubtreeIfNeeded()
    }
}
