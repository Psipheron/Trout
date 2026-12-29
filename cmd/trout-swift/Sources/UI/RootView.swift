import AppKit
import Combine
import QuartzCore

// MARK: - Root

final class RootView: NSView {
    let model: AppModel
    private let ambient = AmbientBackgroundView()
    private let headerBar = HeaderBarView()
    private let tabBar = TabBarView()
    private let footerBar = FooterBarView()
    private let bandDock = BandDockView(frame: .zero)
    private let toastView = ToastView()
    private let contentContainer = NSView()
    private var currentScreen: NSView?
    private var screenKey: String = ""
    private var cancellables = Set<AnyCancellable>()
    private var refreshScheduled = false
    private var keyMonitor: Any?
    private var lastFilterToken = 0
    private var lastReplyToken = 0
    private var lastConductorToken = 0
    private var bandVisible = false
    private var sheetWindow: NSWindow?
    private var activeSheet: SheetKind?
    private var terminalOverlay: TerminalOverlayView?
    private var terminalKey = ""
    private var lastToastMessage: String?

    enum SheetKind: Equatable {
        case addTask, settings, tabManager, skills, tags(String), fileBrowser(UUID)
    }

    override var isFlipped: Bool { true }

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.windowBg.cgColor

        ambient.translatesAutoresizingMaskIntoConstraints = true
        addSubview(ambient, positioned: .below, relativeTo: nil)

        contentContainer.wantsLayer = true
        contentContainer.layer?.backgroundColor = NSColor.clear.cgColor

        for v in [contentContainer, headerBar, tabBar, footerBar, bandDock, toastView] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = true
            addSubview(v)
        }
        bandDock.isHidden = true
        bandDock.alphaValue = 0
        toastView.isHidden = true

        model.objectWillChange
            .sink { [weak self] _ in self?.scheduleRefresh() }
            .store(in: &cancellables)

        installKeyMonitor()
        refreshNow()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshScheduled = false
            self?.refreshNow()
        }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let b = bounds
        ambient.frame = b
        let headerH: CGFloat = 50
        let tabsH: CGFloat = 46
        let bottomH: CGFloat = bandVisible ? 124 : 34
        headerBar.frame = NSRect(x: 0, y: 0, width: b.width, height: headerH)
        tabBar.frame = NSRect(x: 0, y: headerH, width: b.width, height: tabsH)
        let contentY = headerH + tabsH
        contentContainer.frame = NSRect(x: 0, y: contentY, width: b.width, height: max(0, b.height - contentY - bottomH))
        currentScreen?.frame = contentContainer.bounds
        footerBar.frame = NSRect(x: 0, y: b.height - 34, width: b.width, height: 34)
        bandDock.frame = NSRect(x: 0, y: b.height - 124, width: b.width, height: 124)
        terminalOverlay?.frame = NSRect(x: 0, y: headerH + tabsH, width: b.width, height: max(0, b.height - headerH - tabsH))
        terminalOverlay?.needsLayout = true
    }

    private func refreshNow() {
        headerBar.update(model: model)
        tabBar.update(model: model)
        footerBar.update(model: model)
        updateBand()
        updateContent()
        updateToast()
        updateTerminal()
        updateFocusTokens()
        presentSheetsIfNeeded()
    }

    func sendTerminalCommand(_ text: String) {
        terminalOverlay?.sendText(text)
    }

    func showChangesTabForSnapshot() {
        (currentScreen as? TaskDetailScreen)?.showChangesTabForSnapshot()
    }

    private func updateTerminal() {
        if model.showTerminal {
            let cwd = model.terminalCWD.isEmpty ? model.config.effectiveWorkDir : model.terminalCWD
            let key = cwd + "|" + model.terminalTitle
            if terminalOverlay == nil || terminalKey != key {
                terminalOverlay?.shutdown()
                terminalOverlay?.removeFromSuperview()
                let overlay = TerminalOverlayView(model: model, cwd: cwd, title: model.terminalTitle)
                addSubview(overlay, positioned: .above, relativeTo: bandDock)
                terminalOverlay = overlay
                terminalKey = key
                needsLayout = true
                layoutSubtreeIfNeeded()
                overlay.focus()
            }
        } else if let overlay = terminalOverlay {
            overlay.shutdown()
            overlay.removeFromSuperview()
            terminalOverlay = nil
            terminalKey = ""
            window?.makeFirstResponder(self)
        }
    }

    private func updateBand() {
        let active = model.voiceBandMode != nil
        if let mode = model.voiceBandMode {
            bandDock.mode = mode
        }
        if active != bandVisible {
            bandVisible = active
            if active {
                bandDock.isHidden = false
                footerBar.isHidden = true
                bandDock.alphaValue = 0
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.28
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    bandDock.animator().alphaValue = 1
                }
            } else {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.2
                    bandDock.animator().alphaValue = 0
                }, completionHandler: { [weak self] in
                    guard let self, !self.bandVisible else { return }
                    self.bandDock.isHidden = true
                    self.footerBar.isHidden = false
                })
            }
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
    }

    private func updateContent() {
        let key: String
        if let detail = model.detailTask {
            key = "detail:\(detail.id)"
        } else if model.isConductorTab {
            key = "conductor"
        } else {
            key = "list"
        }
        if key != screenKey || currentScreen == nil {
            currentScreen?.removeFromSuperview()
            screenKey = key
            let screen: NSView & RefreshableScreen
            if let detail = model.detailTask {
                screen = TaskDetailScreen(model: model, taskID: detail.id)
            } else if model.isConductorTab {
                screen = ConductorScreen(model: model)
            } else {
                screen = TaskListScreen(model: model)
            }
            screen.translatesAutoresizingMaskIntoConstraints = true
            contentContainer.addSubview(screen)
            screen.frame = contentContainer.bounds
            currentScreen = screen
            screen.refresh()
        } else if let screen = currentScreen as? RefreshableScreen {
            screen.refresh()
        }
    }

    private func updateToast() {
        let msg = model.statusMessage
        guard msg != lastToastMessage else { return }
        lastToastMessage = msg
        if let msg {
            toastView.setMessage(msg)
            toastView.isHidden = false
            toastView.alphaValue = 0
            layoutSubtreeIfNeeded()
            let size = toastView.fittingSize
            toastView.frame = NSRect(x: (bounds.width - size.width) / 2, y: 58, width: size.width, height: size.height)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                toastView.animator().alphaValue = 1
            }
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                toastView.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                if self?.model.statusMessage == nil { self?.toastView.isHidden = true }
            })
        }
    }

    private func updateFocusTokens() {
        if model.focusFilterToken != lastFilterToken {
            lastFilterToken = model.focusFilterToken
            (currentScreen as? TaskListScreen)?.focusFilter()
        }
        if model.focusReplyToken != lastReplyToken {
            lastReplyToken = model.focusReplyToken
            (currentScreen as? TaskDetailScreen)?.focusReply()
        }
        if model.focusConductorInputToken != lastConductorToken {
            lastConductorToken = model.focusConductorInputToken
            (currentScreen as? ConductorScreen)?.focusInput()
        }
    }

    // MARK: Sheets

    private func presentSheetsIfNeeded() {
        guard activeSheet == nil, sheetWindow == nil, let window else { return }
        if model.showAddTask {
            activeSheet = .addTask
            present(AddTaskSheet.makeWindow(model: model, onClose: { [weak self] in self?.closeSheet() }), on: window)
        } else if model.showConfig {
            activeSheet = .settings
            present(SettingsSheet.makeWindow(model: model, onClose: { [weak self] in self?.closeSheet() }), on: window)
        } else if model.showTabManager {
            activeSheet = .tabManager
            present(TabManagerSheet.makeWindow(model: model, onClose: { [weak self] in self?.closeSheet() }), on: window)
        } else if model.showSkills {
            activeSheet = .skills
            present(SkillsSheet.makeWindow(model: model, onClose: { [weak self] in self?.closeSheet() }), on: window)
        } else if let taskID = model.tagsTaskID {
            activeSheet = .tags(taskID)
            present(TagsSheet.makeWindow(model: model, taskID: taskID, onClose: { [weak self] in self?.closeSheet() }), on: window)
        } else if let request = model.fileBrowser {
            activeSheet = .fileBrowser(request.id)
            present(FileBrowserSheet.makeWindow(request: request, onClose: { [weak self] in self?.closeSheet() }), on: window)
        }
    }

    private func present(_ sheet: NSWindow, on parent: NSWindow) {
        sheetWindow = sheet
        parent.beginSheet(sheet) { _ in }
    }

    private func closeSheet() {
        guard let sheet = sheetWindow else { return }
        window?.endSheet(sheet)
        sheetWindow = nil
        let kind = activeSheet
        activeSheet = nil
        switch kind {
        case .addTask: model.showAddTask = false
        case .settings: model.showConfig = false
        case .tabManager: model.showTabManager = false
        case .skills: model.showSkills = false
        case .tags: model.tagsTaskID = nil
        case .fileBrowser: model.fileBrowser = nil
        case nil: break
        }
    }

    // MARK: Keyboard

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if self.activeSheet != nil {
                if event.keyCode == 53 {
                    self.closeSheet()
                    return nil
                }
                return event
            }
            if self.model.showTerminal {
                if event.modifierFlags.contains(.command), event.keyCode == 50 {
                    self.model.closeTerminal()
                    return nil
                }
                return event
            }
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            let editing = NSApp.keyWindow?.firstResponder is NSTextView
            if editing, mods.contains(.command), event.keyCode == 36,
               let detail = self.currentScreen as? TaskDetailScreen {
                detail.triggerSend()
                return nil
            }
            if self.model.handleKeyEvent(event) { return nil }
            return event
        }
    }
}

protocol RefreshableScreen: AnyObject {
    func refresh()
}

// MARK: - Header

final class BrandMarkView: NSView {
    private let gradient = CAGradientLayer()
    private let icon: NSImageView

    override init(frame frameRect: NSRect) {
        icon = makeSymbolView("water.waves", size: 12, weight: .semibold, color: .white)
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        gradient.colors = [Theme.accent.cgColor, Theme.accentDeep.cgColor]
        gradient.startPoint = CGPoint(x: 0, y: 1)
        gradient.endPoint = CGPoint(x: 1, y: 0)
        layer?.addSublayer(gradient)
        layer?.shadowColor = Theme.accent.cgColor
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 5
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        let shift = CABasicAnimation(keyPath: "colors")
        shift.fromValue = [Theme.accent.cgColor, Theme.accentDeep.cgColor]
        shift.toValue = [Theme.accentMid.cgColor, Theme.accent.cgColor]
        shift.duration = 9
        shift.autoreverses = true
        shift.repeatCount = .infinity
        shift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        gradient.add(shift, forKey: "brand.shift")
        let halo = CABasicAnimation(keyPath: "shadowOpacity")
        halo.fromValue = 0.22
        halo.toValue = 0.42
        halo.duration = 4.5
        halo.autoreverses = true
        halo.repeatCount = .infinity
        halo.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer?.add(halo, forKey: "brand.halo")
        addSubview(icon)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 26),
            heightAnchor.constraint(equalToConstant: 26),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 15),
            icon.heightAnchor.constraint(equalToConstant: 15),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        gradient.frame = bounds
        gradient.cornerRadius = bounds.height / 2
    }
}

final class RunToggleView: NSView {
    var onClick: (() -> Void)?
    private let dot = NSView()
    private let label = makeLabel("Agents paused", font: Theme.font(11.5, .medium), color: Theme.textSecondary)
    private let modeLabel = makeLabel("nightly", font: Theme.font(10, .medium, mono: true), color: Theme.textMuted)
    private var hovering = false
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        dot.wantsLayer = true
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.layer?.cornerRadius = 3
        addSubview(dot)
        addSubview(label)
        addSubview(modeLabel)
        setContentHuggingPriority(.required, for: .horizontal)
        toolTip = "Run agents for queued tasks using the configured daemon mode"
    }

    required init?(coder: NSCoder) { fatalError() }

    var signature = ""

    func update(enabled: Bool, mode: String) {
        let sig = "\(enabled)-\(mode)"
        if sig == signature { return }
        signature = sig
        dot.layer?.backgroundColor = (enabled ? Theme.success : Theme.textFaint).cgColor
        if enabled {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 0.55
            pulse.toValue = 1.0
            pulse.duration = 2.1
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            dot.layer?.add(pulse, forKey: "run.pulse")
        } else {
            dot.layer?.removeAnimation(forKey: "run.pulse")
        }
        label.stringValue = enabled ? "Agents auto-run" : "Agents paused"
        label.textColor = enabled ? Theme.success : Theme.textSecondary
        modeLabel.stringValue = mode
        layer?.backgroundColor = (enabled ? Theme.successSoft : Theme.hover).cgColor
        layer?.borderColor = (enabled ? Theme.success.withAlphaComponent(0.25) : Theme.border).cgColor
        layer?.borderWidth = 0.8
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override var intrinsicContentSize: NSSize {
        let l = label.intrinsicContentSize
        let m = modeLabel.intrinsicContentSize
        return NSSize(width: 10 + 6 + 5 + ceil(l.width) + 6 + ceil(m.width) + 10, height: 26)
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        let l = label.intrinsicContentSize, m = modeLabel.intrinsicContentSize
        let total = 6 + 5 + l.width + 6 + m.width
        var x = (bounds.width - total) / 2
        dot.frame = NSRect(x: x, y: (bounds.height - 6) / 2, width: 6, height: 6)
        x += 6 + 5
        label.frame = NSRect(x: x, y: (bounds.height - l.height) / 2, width: ceil(l.width), height: ceil(l.height))
        x += l.width + 6
        modeLabel.frame = NSRect(x: x, y: (bounds.height - m.height) / 2, width: ceil(m.width), height: ceil(m.height))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; alphaValue = 0.85 }
    override func mouseExited(with event: NSEvent) { hovering = false; alphaValue = 1 }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

final class HeaderBarView: NSView {
    private var signature = ""
    private let healthPill = HealthPillView()
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = Theme.headerGlass.cgColor
        layer?.isOpaque = false
        let line = AuroraRuleView()
        addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    func update(model: AppModel) {
        healthPill.update(config: model.config)
        let section = model.detailTask != nil ? "Task" : model.currentTab.name
        let unread = model.tasks.filter { $0.hasUnread }.count
        let sig = "\(section)|\(unread)|\(model.autoRunEnabled)|\(model.config.daemonMode.rawValue)"
        guard sig != signature else { return }
        signature = sig
        clearSubviews(self)
        let line = AuroraRuleView()
        addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
        ])

        let brand = makeHStack(spacing: 9, views: [
            BrandMarkView(),
            makeLabel("Trout", font: Theme.font(15.5, .semibold), color: Theme.text),
        ])
        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = Theme.border.cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([divider.widthAnchor.constraint(equalToConstant: 1), divider.heightAnchor.constraint(equalToConstant: 16)])
        let sectionLabel = makeLabel(section, font: Theme.font(12.5, .medium), color: Theme.textSecondary)

        var rightViews: [NSView] = [healthPill]
        if unread > 0 {
            rightViews.append(PillView(text: "\(unread) unread", icon: "circle.fill", tint: Theme.warning, background: Theme.warningSoft))
        }
        let runToggle = RunToggleView()
        runToggle.update(enabled: model.autoRunEnabled, mode: model.config.daemonMode.rawValue)
        runToggle.onClick = { [weak model] in model?.toggleAutoRun() }
        rightViews.append(runToggle)
        rightViews.append(IconButtonView(symbol: "terminal", help: "Terminal", onClick: { [weak model] in model?.openTerminal() }))
        rightViews.append(IconButtonView(symbol: "slider.horizontal.3", help: "Settings (c)", onClick: { [weak model] in model?.showConfig = true }))

        let stack = makeHStack(spacing: 12, views: [brand, divider, sectionLabel, spacer()] + rightViews)
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 80),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            brand.heightAnchor.constraint(equalToConstant: 26),
            healthPill.heightAnchor.constraint(equalToConstant: 26),
            runToggle.heightAnchor.constraint(equalToConstant: 26),
        ])
    }
}

// MARK: - Tabs

final class TabItemView: NSView {
    let tab: TabConfig
    let onClick: () -> Void
    private var hovering = false
    private var tracking: NSTrackingArea?
    private let selected: Bool
    private let label: NSTextField
    private let iconView: NSImageView
    private let indexLabel: NSTextField
    private let countLabel: NSTextField
    private let badgeBG = NSView()
    private let liveDot = NSView()
    private let count: Int
    private let conductorLive: Bool

    init(tab: TabConfig, index: Int, selected: Bool, count: Int, conductorLive: Bool, onClick: @escaping () -> Void) {
        self.tab = tab
        self.selected = selected
        self.count = count
        self.conductorLive = conductorLive
        self.onClick = onClick
        self.indexLabel = makeLabel("\(index + 1)", font: Theme.font(9.5, .semibold, mono: true),
                                    color: selected ? Theme.accent.withAlphaComponent(0.75) : Theme.textFaint)
        self.iconView = makeSymbolView(tab.iconName, size: 11.5, weight: .medium,
                                       color: selected ? Theme.accent : Theme.textMuted)
        self.label = makeLabel(tab.name, font: Theme.font(12.5, selected ? .semibold : .medium),
                               color: selected ? Theme.text : Theme.textSecondary)
        self.countLabel = makeLabel("\(count)", font: Theme.font(10.5, .semibold), color: selected ? Theme.accent : Theme.textMuted)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        indexLabel.lineBreakMode = .byClipping
        label.lineBreakMode = .byClipping
        countLabel.lineBreakMode = .byClipping
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = 9
        layer?.backgroundColor = (selected ? Theme.glassStrong : .clear).cgColor
        layer?.borderWidth = selected ? 1 : 0
        layer?.borderColor = selected ? Theme.accent.withAlphaComponent(0.18).cgColor : nil
        if selected {
            layer?.shadowColor = Theme.accent.cgColor
            layer?.shadowOpacity = 0.12
            layer?.shadowRadius = 7
            layer?.shadowOffset = CGSize(width: 0, height: -2)
        }
        addSubview(indexLabel)
        addSubview(iconView)
        addSubview(label)
        badgeBG.wantsLayer = true
        badgeBG.translatesAutoresizingMaskIntoConstraints = false
        badgeBG.layer?.cornerRadius = 8
        badgeBG.layer?.backgroundColor = (selected ? Theme.accentSoft : Theme.hover).cgColor
        addSubview(badgeBG)
        badgeBG.addSubview(countLabel)
        liveDot.wantsLayer = true
        liveDot.translatesAutoresizingMaskIntoConstraints = false
        liveDot.layer?.cornerRadius = 3
        liveDot.layer?.backgroundColor = (conductorLive ? Theme.success : Theme.textFaint.withAlphaComponent(0.7)).cgColor
        addSubview(liveDot)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let l = labelTextSize(label)
        let idx = labelTextSize(indexLabel)
        var width: CGFloat = 11 + idx.width + 6 + 14 + 6 + ceil(l.width) + 11
        if tab.id == "conductor" {
            width += 6 + 6
        } else if count > 0 {
            let c = labelTextSize(countLabel)
            width += 6 + ceil(c.width) + 12
        }
        return NSSize(width: width, height: 32)
    }

    override func layout() {
        super.layout()
        let idx = labelTextSize(indexLabel)
        let l = labelTextSize(label)
        var x: CGFloat = 11
        indexLabel.frame = NSRect(x: x, y: (bounds.height - idx.height) / 2, width: ceil(idx.width), height: ceil(idx.height))
        x += idx.width + 6
        iconView.frame = NSRect(x: x, y: (bounds.height - 14) / 2, width: 14, height: 14)
        x += 14 + 6
        label.frame = NSRect(x: x, y: (bounds.height - l.height) / 2, width: ceil(l.width), height: ceil(l.height))
        x += l.width + 8
        if tab.id == "conductor" {
            badgeBG.isHidden = true
            countLabel.isHidden = true
            liveDot.isHidden = false
            liveDot.frame = NSRect(x: x, y: (bounds.height - 6) / 2, width: 6, height: 6)
        } else if count > 0 {
            liveDot.isHidden = true
            badgeBG.isHidden = false
            countLabel.isHidden = false
            let c = labelTextSize(countLabel)
            let w = ceil(c.width) + 12
            badgeBG.frame = NSRect(x: x, y: (bounds.height - 17) / 2, width: w, height: 17)
            countLabel.frame = NSRect(x: 6, y: (17 - c.height) / 2, width: ceil(c.width), height: ceil(c.height))
        } else {
            badgeBG.isHidden = true
            countLabel.isHidden = true
            liveDot.isHidden = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        if !selected { layer?.backgroundColor = Theme.glass.withAlphaComponent(0.78).cgColor }
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        if !selected { layer?.backgroundColor = NSColor.clear.cgColor }
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

final class TabBarView: NSView {
    private var signature = ""
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = Theme.tabGlass.cgColor
        layer?.isOpaque = false
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(model: AppModel) {
        let tabs = model.tabs
        let counts = tabs.map { model.tabCount($0) }
        let sig = "\(model.selectedTabID)|\(model.voiceConnected)|" + tabs.map { $0.id + $0.name }.joined(separator: ",") + "|" + counts.map(String.init).joined(separator: ",")
        guard sig != signature else { return }
        signature = sig
        clearSubviews(self)
        let line = AuroraRuleView()
        addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
        ])
        var views: [NSView] = []
        for (i, tab) in tabs.enumerated() {
            let item = TabItemView(tab: tab, index: i, selected: tab.id == model.selectedTabID,
                                   count: counts[i], conductorLive: model.voiceConnected) { [weak model] in
                model?.selectTab(tab.id)
            }
            views.append(item)
        }
        let manage = ButtonView(title: "Manage tabs", icon: "square.grid.2x2", style: .ghost, onClick: { [weak model] in
            model?.showTabManager = true
        })
        views.append(spacer())
        views.append(manage)
        let stack = makeHStack(spacing: 5, views: views)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
}

// MARK: - Footer & toast

final class FooterBarView: NSView {
    private var signature = ""
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = Theme.footerGlass.cgColor
        layer?.isOpaque = false
        let line = AuroraRuleView()
        addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.topAnchor.constraint(equalTo: topAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(model: AppModel) {
        let hints = model.footerHints
        let sig = hints.map { $0.0 + ":" + $0.1 + ":" + String($0.2) }.joined(separator: "|")
        guard sig != signature else { return }
        signature = sig
        clearSubviews(self)
        let line = AuroraRuleView()
        addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.topAnchor.constraint(equalTo: topAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
        ])
        let views: [NSView] = hints.map { KeyHintView(key: $0.0, label: $0.1, hot: $0.2) }
        let stack = makeHStack(spacing: 14, views: views)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
}

final class ToastView: CardView {
    private let icon = makeSymbolView("checkmark.circle.fill", size: 12, weight: .semibold, color: Theme.success)
    private let label = makeLabel("", font: Theme.font(12.5, .medium), color: Theme.text)

    init() {
        super.init(radius: 11, fill: Theme.surface, border: Theme.border, shadow: true)
        layer?.shadowOpacity = 0.1
        layer?.shadowRadius = 16
        let stack = makeHStack(spacing: 7, views: [icon, label])
        stack.pin(to: self, insets: NSEdgeInsets(top: 9, left: 14, bottom: 9, right: 14))
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 14),
            icon.heightAnchor.constraint(equalToConstant: 14),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setMessage(_ text: String) {
        label.stringValue = text
        invalidateIntrinsicContentSize()
        needsLayout = true
    }
}
