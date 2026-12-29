import AppKit

final class TaskDetailScreen: NSView, RefreshableScreen, NSTextViewDelegate {
    let model: AppModel
    let taskID: String

    private let headerContainer = NSView()
    private let scrollView = NSScrollView()
    private let docView = FlippedView()
    private let threadStack = NSStackView()
    private let composerView = NSView()
    private let replyWell = NSView()
    private let replyScroll = NSScrollView()
    let replyTextView = NSTextView()
    private let placeholderLabel = makeLabel("Write a reply to Trout…", font: Theme.font(13), color: Theme.textFaint)
    private let sendButton: ButtonView
    private var lastTaskSig = ""
    private var lastCommentsCount = -1
    private var liveAgentView: NativeAgentLiveView?
    private var observers: [NSObjectProtocol] = []
    private var selectedDetailTab = 0

    override var isFlipped: Bool { true }

    var task: Task? { model.tasks.first(where: { $0.id == taskID }) }

    init(model: AppModel, taskID: String) {
        self.model = model
        self.taskID = taskID
        self.sendButton = ButtonView(title: "Send", icon: "paperplane.fill", style: .primary, onClick: nil)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        observers.append(NotificationCenter.default.addObserver(forName: .troutNativeAgentLive, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            if let id = note.object as? String, id != self.taskID { return }
            self.updateLiveAgent()
        })
        observers.append(NotificationCenter.default.addObserver(forName: .troutNativeAgentStore, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            if let id = note.object as? String, id != self.taskID { return }
            self.refresh()
        })

        headerContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerContainer)

        // Thread scroll view
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = docView
        addSubview(scrollView)

        docView.translatesAutoresizingMaskIntoConstraints = false
        threadStack.orientation = .vertical
        threadStack.alignment = .leading
        threadStack.spacing = 12
        threadStack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(threadStack)
        NSLayoutConstraint.activate([
            docView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            docView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            docView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            threadStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 20),
            threadStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -20),
            threadStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 16),
            threadStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -18),
        ])

        // Composer
        composerView.translatesAutoresizingMaskIntoConstraints = false
        composerView.wantsLayer = true
        composerView.layer?.backgroundColor = Theme.glassMuted.cgColor
        addSubview(composerView)
        let compLine = AuroraRuleView()
        composerView.addSubview(compLine)
        NSLayoutConstraint.activate([
            compLine.leadingAnchor.constraint(equalTo: composerView.leadingAnchor),
            compLine.trailingAnchor.constraint(equalTo: composerView.trailingAnchor),
            compLine.topAnchor.constraint(equalTo: composerView.topAnchor),
            compLine.heightAnchor.constraint(equalToConstant: 1),
        ])

        replyWell.translatesAutoresizingMaskIntoConstraints = false
        replyWell.wantsLayer = true
        replyWell.layer?.backgroundColor = Theme.glassStrong.cgColor
        replyWell.layer?.cornerRadius = 10
        replyWell.layer?.cornerCurve = .continuous
        replyWell.layer?.borderColor = Theme.border.cgColor
        replyWell.layer?.borderWidth = 1
        composerView.addSubview(replyWell)

        replyTextView.isRichText = false
        replyTextView.allowsUndo = true
        replyTextView.font = Theme.font(13)
        replyTextView.textColor = Theme.text
        replyTextView.insertionPointColor = Theme.accent
        replyTextView.drawsBackground = false
        replyTextView.isVerticallyResizable = true
        replyTextView.isHorizontallyResizable = false
        replyTextView.textContainerInset = NSSize(width: 6, height: 8)
        replyTextView.textContainer?.widthTracksTextView = true
        replyTextView.autoresizingMask = [.width]
        replyTextView.delegate = self
        replyScroll.translatesAutoresizingMaskIntoConstraints = false
        replyScroll.documentView = replyTextView
        replyScroll.drawsBackground = false
        replyScroll.hasVerticalScroller = true
        replyScroll.autohidesScrollers = true
        replyScroll.scrollerStyle = .overlay
        replyWell.addSubview(replyScroll)
        replyWell.addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            replyScroll.leadingAnchor.constraint(equalTo: replyWell.leadingAnchor, constant: 4),
            replyScroll.trailingAnchor.constraint(equalTo: replyWell.trailingAnchor, constant: -4),
            replyScroll.topAnchor.constraint(equalTo: replyWell.topAnchor, constant: 3),
            replyScroll.bottomAnchor.constraint(equalTo: replyWell.bottomAnchor, constant: -3),
            placeholderLabel.leadingAnchor.constraint(equalTo: replyWell.leadingAnchor, constant: 13),
            placeholderLabel.topAnchor.constraint(equalTo: replyWell.topAnchor, constant: 10),
        ])

        let hint = makeLabel("⌘↩ to send", font: Theme.font(10, .medium, mono: true), color: Theme.textFaint)
        let rightCol = makeVStack(spacing: 6, alignment: .trailing, views: [sendButton, hint])
        rightCol.translatesAutoresizingMaskIntoConstraints = false
        composerView.addSubview(rightCol)
        sendButton.onClick = { [weak self] in self?.triggerSend() }

        NSLayoutConstraint.activate([
            replyWell.leadingAnchor.constraint(equalTo: composerView.leadingAnchor, constant: 20),
            replyWell.topAnchor.constraint(equalTo: composerView.topAnchor, constant: 12),
            replyWell.bottomAnchor.constraint(equalTo: composerView.bottomAnchor, constant: -12),
            replyWell.heightAnchor.constraint(equalToConstant: 62),
            rightCol.leadingAnchor.constraint(equalTo: replyWell.trailingAnchor, constant: 10),
            rightCol.trailingAnchor.constraint(equalTo: composerView.trailingAnchor, constant: -20),
            rightCol.centerYAnchor.constraint(equalTo: replyWell.centerYAnchor),
        ])

        NSLayoutConstraint.activate([
            headerContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerContainer.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: headerContainer.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: composerView.topAnchor),
            composerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            composerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            composerView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    // MARK: - Composer

    func textDidChange(_ notification: Notification) {
        placeholderLabel.isHidden = !replyTextView.string.isEmpty
        sendButton.isEnabled = !replyTextView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        sendButton.invalidateIntrinsicContentSize()
        sendButton.needsLayout = true
    }

    func textDidBeginEditing(_ notification: Notification) {
        replyWell.layer?.borderColor = Theme.accent.withAlphaComponent(0.55).cgColor
        replyWell.layer?.borderWidth = 1.4
    }

    func textDidEndEditing(_ notification: Notification) {
        replyWell.layer?.borderColor = Theme.border.cgColor
        replyWell.layer?.borderWidth = 1
    }

    func focusReply() {
        window?.makeFirstResponder(replyTextView)
    }

    func triggerSend() {
        let text = replyTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.sendReply(taskID: taskID, text: text)
        replyTextView.string = ""
        placeholderLabel.isHidden = false
        sendButton.isEnabled = false
        sendButton.invalidateIntrinsicContentSize()
        sendButton.needsLayout = true
        DispatchQueue.main.async { [weak self] in
            self?.scrollToBottom(animated: true)
            self?.focusReply()
        }
    }

    // MARK: - Refresh

    func refresh() {
        guard let task else { return }
        sendButton.isEnabled = !replyTextView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        sendButton.invalidateIntrinsicContentSize()
        sendButton.needsLayout = true
        var sig = (try? makeJSONEncoder().encode(task)).map { Paths.stringSHA256(String(decoding: $0, as: UTF8.self)) } ?? ""
        if let data = try? Data(contentsOf: OpenCodeStore.file(for: taskID)) {
            sig += "|oc:" + Paths.stringSHA256(String(decoding: data, as: UTF8.self))
        }
        guard sig != lastTaskSig else { return }
        lastTaskSig = sig
        // Avoid clobbering a draft reply when the store updates.
        rebuildHeader(task: task)
        rebuildThread(task: task)
    }

    private func rebuildHeader(task: Task) {
        clearSubviews(headerContainer)
        var headerViews: [NSView] = []

        let backTitle = model.config.tabForTask(task).name
        let back = ButtonView(title: backTitle, icon: "chevron.left", style: .secondary) { [weak self] in self?.model.closeDetail() }
        let idLabel = makeLabel(task.id, font: Theme.font(11, .medium, mono: true), color: Theme.textFaint)
        var topViews: [NSView] = [back, idLabel, spacer()]
        if task.pendingChanges != nil {
            topViews.append(ButtonView(title: "Reject", icon: "xmark", style: .danger) { [weak self] in self?.model.rejectChanges(taskID: task.id) })
            topViews.append(ButtonView(title: "Approve", icon: "checkmark", style: .soft) { [weak self] in self?.model.approveChanges(taskID: task.id) })
        }
        if task.isCodingTask {
            let showChanges = selectedDetailTab == 1
            let toggle = ButtonView(title: showChanges ? "Conversation" : "Changes",
                                    icon: showChanges ? "text.bubble" : "doc.text.magnifyingglass",
                                    style: .ghost) { [weak self] in
                self?.selectDetailTab(showChanges ? 0 : 1)
            }
            toggle.toolTip = showChanges ? "Back to the conversation timeline" : "Show files changed in the worktree / sandbox"
            topViews.append(toggle)
            let project = Self.projectDir(for: task, config: model.config)
            let dir = task.worktreePath.isEmpty ? project : task.worktreePath
            let name = URL(fileURLWithPath: project).lastPathComponent + (task.worktreePath.isEmpty ? "" : " · worktree")
            topViews.append(ButtonView(title: "Terminal", icon: "terminal", style: .secondary) { [weak self] in
                self?.model.openTerminal(cwd: dir, title: name)
            })
        }
        if task.processing {
            topViews.append(ButtonView(title: "Stop", icon: "stop.fill", style: .danger) { [weak self] in
                self?.model.stopTask(task.id)
            })
        } else {
            topViews.append(ButtonView(title: "Run now", icon: "play.fill", style: .soft) { [weak self] in self?.model.runNow(task.id) })
        }
        let shownStatus = task.displayStatus
        let statusStyle: ButtonView.Style
        switch shownStatus {
        case .todo: statusStyle = .secondary
        case .inProgress: statusStyle = .soft
        case .done: statusStyle = .success
        }
        let statusIcon: String
        switch shownStatus {
        case .todo: statusIcon = "circle"
        case .inProgress: statusIcon = "circle.lefthalf.filled"
        case .done: statusIcon = "checkmark.circle.fill"
        }
        topViews.append(ButtonView(title: task.displayStatusShortLabel, icon: statusIcon, style: statusStyle) { [weak self] in
            self?.model.cycleSelectedStatusForDetail(task.id)
        })
        headerViews.append(makeHStack(spacing: 8, views: topViews))

        let title = makeLabel(task.title, font: Theme.font(23, .semibold), color: Theme.text, lines: 2, selectable: true)
        headerViews.append(title)
        if !task.description.isEmpty {
            let desc = makeLabel(task.description, font: Theme.font(13.5), color: Theme.textSecondary, lines: 8, selectable: true)
            headerViews.append(desc)
        }

        // Meta row
        let meta = NSStackView()
        meta.orientation = .horizontal
        meta.alignment = .centerY
        meta.spacing = 8
        meta.translatesAutoresizingMaskIntoConstraints = false
        meta.addArrangedSubview(PillView(text: task.effectiveCategory.displayName, icon: task.effectiveCategory.symbol,
                                         tint: Theme.accent, background: Theme.accentSoft))
        let projectPath = task.projectPath.isEmpty ? task.opencodeProject : task.projectPath
        if !projectPath.isEmpty {
            let name = URL(fileURLWithPath: projectPath).lastPathComponent
            let b = ButtonView(title: name, icon: "folder", style: .secondary) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: projectPath)])
            }
            b.toolTip = projectPath
            meta.addArrangedSubview(b)
        }
        if !task.projectURL.isEmpty, let url = URL(string: task.projectURL) {
            let b = ButtonView(title: url.host ?? task.projectURL, icon: "link", style: .soft) {
                NSWorkspace.shared.open(url)
            }
            meta.addArrangedSubview(b)
        }
        for tag in task.tags {
            meta.addArrangedSubview(PillView(text: "#\(tag)", tint: Theme.accent,
                                             background: Theme.accentSoft.withAlphaComponent(0.8)))
        }
        meta.addArrangedSubview(IconButtonView(symbol: "tag", side: 24, help: "Edit tags (t)") { [weak self] in
            self?.model.tagsTaskID = task.id
        })
        meta.addArrangedSubview(spacer())
        meta.addArrangedSubview(makeLabel("created \(TextUtil.relativeTime(task.createdAt))", font: Theme.font(11.5), color: Theme.textFaint))
        headerViews.append(meta)

        if !task.worktreePath.isEmpty {
            headerViews.append(makeWorktreeBanner(task: task))
        }

        if task.processing {
            headerViews.append(makeActivityBanner(task: task))
        }

        let stack = makeVStack(spacing: 12, views: headerViews)
        stack.translatesAutoresizingMaskIntoConstraints = false
        headerContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: headerContainer.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: -14),
        ])
        // Make full-width children stretch.
        for view in stack.arrangedSubviews where !(view is NSStackView) {
            if view is WrappingLabel || view === title || view is CardView {
                view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
        if let firstRow = stack.arrangedSubviews.first as? NSStackView {
            firstRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if let metaStack = headerViews.compactMap({ $0 as? NSStackView }).last {
            metaStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private func makeWorktreeBanner(task: Task) -> NSView {
        let card = CardView(radius: 12, fill: Theme.surfaceMuted, border: Theme.border, shadow: false)
        let iconBG = NSView()
        iconBG.translatesAutoresizingMaskIntoConstraints = false
        iconBG.wantsLayer = true
        iconBG.layer?.cornerRadius = 8
        iconBG.layer?.backgroundColor = Theme.accentSoft.cgColor
        let icon = makeSymbolView("arrow.triangle.branch", size: 12, weight: .semibold, color: Theme.accentDeep)
        iconBG.addSubview(icon)
        NSLayoutConstraint.activate([
            iconBG.widthAnchor.constraint(equalToConstant: 28),
            iconBG.heightAnchor.constraint(equalToConstant: 28),
            icon.centerXAnchor.constraint(equalTo: iconBG.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconBG.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 15),
            icon.heightAnchor.constraint(equalToConstant: 15),
        ])
        let title = makeLabel("Sandboxed git worktree", font: Theme.font(12.5, .semibold), color: Theme.text)
        let isNative = task.opencodeSession == "native"
        let isPi = task.opencodeSession == "pi"
        let sandboxLabel = isNative ? "native worktree isolation" : (isPi ? "Pi CLI" : (GitWorktreeManager.mxcPath(custom: model.config.mxcBinary) != nil ? "MXC sandbox" : "worktree isolation"))
        var changeNote = ""
        if !task.processing, let info = WorktreeInfo(task: task), let changed = try? GitWorktreeManager.changedPaths(info), !changed.isEmpty {
            changeNote = " · \(changed.count) changed"
        }
        let sub = makeLabel("\(task.worktreeBranch) · from \(task.worktreeBaseBranch.isEmpty ? "HEAD" : task.worktreeBaseBranch) · \(sandboxLabel)\(changeNote)",
                            font: Theme.font(11, .regular, mono: true), color: Theme.textMuted)
        sub.lineBreakMode = .byTruncatingMiddle
        sub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let col = makeVStack(spacing: 2, views: [title, sub])
        col.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var trailing: [NSView] = []
        // Live git diff is useful during a run as well as after it finishes.
        trailing.append(ButtonView(title: "Git diff", icon: "doc.text.magnifyingglass", style: .secondary) { [weak self] in
            self?.model.openWorktreeDiff(taskID: task.id)
        })
        if task.processing {
            trailing.append(PillView(text: "running", icon: "circle.lefthalf.filled", tint: Theme.accent,
                                     background: Theme.accentSoft, bold: true))
        } else {
            trailing.append(ButtonView(title: "Apply", icon: "checkmark", style: .soft) { [weak self] in
                self?.confirmApplyWorktree(taskID: task.id)
            })
            trailing.append(ButtonView(title: "Discard", icon: "xmark", style: .danger) { [weak self] in
                self?.confirmDiscardWorktree(taskID: task.id)
            })
        }
        let row = makeHStack(spacing: 10, views: [iconBG, col, spacer()] + trailing)
        row.pin(to: card, insets: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
        return card
    }

    private func confirmApplyWorktree(taskID: String) {
        guard let task else { return }
        let alert = NSAlert()
        alert.messageText = "Apply worktree changes?"
        alert.informativeText = "This commits the worktree changes on \(task.worktreeBranch.isEmpty ? "the task branch" : task.worktreeBranch) and merges them into the base branch."
        alert.addButton(withTitle: "Apply & Merge")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            model.applyWorktree(taskID: taskID)
        }
    }

    private func confirmDiscardWorktree(taskID: String) {
        guard let task else { return }
        let alert = NSAlert()
        alert.messageText = "Discard worktree changes?"
        alert.informativeText = "All uncommitted changes for \(task.title) and its task branch will be permanently removed."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            model.discardWorktree(taskID: taskID)
        }
    }

    private func makeActivityBanner(task: Task) -> NSView {
        let card = CardView(radius: 13, fill: Theme.accentSoft, border: Theme.accent.withAlphaComponent(0.24), shadow: false)
        let plasma = RadialPlasmaView(seedString: task.id, size: 58)
        let native = task.opencodeSession == "native"
        let isPi = task.opencodeSession == "pi"
        let workingTitle = native ? "Native agent is working" : (isPi ? "Pi is working" : (task.opencodeSession.isEmpty ? "Agent running" : "OpenCode is working"))
        let t1 = makeLabel(workingTitle,
                           font: Theme.font(13.5, .semibold), color: Theme.accent)
        let t2 = makeLabel(task.currentActivity.isEmpty ? "Working through the task…" : task.currentActivity,
                           font: Theme.font(12.5), color: Theme.textSecondary)
        let col = makeVStack(spacing: 3, views: [t1, t2])
        let live = PillView(text: "live", tint: Theme.accent, background: Theme.surface.withAlphaComponent(0.85), bold: true)
        let row = makeHStack(spacing: 14, views: [plasma, col, spacer(), live])
        row.pin(to: card, insets: NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14))
        return card
    }

    static func projectDir(for task: Task, config: Config) -> String {
        for candidate in [task.opencodeProject, task.projectPath] {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return Paths.expandPath(trimmed) }
        }
        return config.effectiveWorkDir
    }

    private func rebuildThread(task: Task) {
        clearSubviews(threadStack)
        let ocRecords = task.isCodingTask ? OpenCodeStore.load(taskID: task.id) : []
        liveAgentView = nil
        if task.isCodingTask && selectedDetailTab == 1 {
            rebuildChangesTab(task: task)
            return
        }
        if !ocRecords.isEmpty || task.opencodeSession == "native" || task.opencodeSession == "pi" {
            let card = OpenCodeSessionCard(task: task, records: ocRecords, model: model)
            threadStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: threadStack.widthAnchor).isActive = true
            if task.processing && task.opencodeSession == "native" {
                let live = NativeAgentLiveView(taskID: task.id)
                live.update(NativeAgentLiveStore.snapshot(task.id))
                threadStack.addArrangedSubview(live)
                live.widthAnchor.constraint(equalTo: threadStack.widthAnchor).isActive = true
                liveAgentView = live
            }
        } else if task.comments.isEmpty {
            let icon = makeSymbolView("text.bubble", size: 24, weight: .light, color: Theme.textFaint)
            let t1 = makeLabel("No comments yet", font: Theme.font(13.5, .medium), color: Theme.textSecondary, alignment: .center)
            let t2 = makeLabel("Write a reply below and Trout's agent will pick up the task.",
                               font: Theme.font(12), color: Theme.textMuted, lines: 2, alignment: .center)
            let stack = makeVStack(spacing: 8, alignment: .centerX, views: [icon, t1, t2])
            let holder = NSView()
            holder.translatesAutoresizingMaskIntoConstraints = false
            stack.pin(to: holder, insets: NSEdgeInsets(top: 40, left: 0, bottom: 40, right: 0))
            threadStack.addArrangedSubview(holder)
            holder.widthAnchor.constraint(equalTo: threadStack.widthAnchor).isActive = true
        } else {
            for comment in task.comments {
                let card = CommentCardView(task: task, comment: comment, model: model)
                threadStack.addArrangedSubview(card)
                card.widthAnchor.constraint(equalTo: threadStack.widthAnchor).isActive = true
            }
        }
        let count = task.comments.count
        if count != lastCommentsCount {
            lastCommentsCount = count
            DispatchQueue.main.async { [weak self] in self?.scrollToBottom(animated: true) }
        } else {
            DispatchQueue.main.async { [weak self] in self?.scrollToBottom(animated: false) }
        }
    }

    private func reloadDetail() {
        lastTaskSig = ""
        refresh()
    }

    func showChangesTabForSnapshot() {
        selectDetailTab(1)
    }

    private func selectDetailTab(_ index: Int) {
        let next = index == 1 ? 1 : 0
        guard next != selectedDetailTab else { return }
        selectedDetailTab = next
        reloadDetail()
        guard next == 1 else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scrollView.contentView.scroll(to: .zero)
            self.scrollView.reflectScrolledClipView(self.scrollView.contentView)
        }
    }

    private func rebuildChangesTab(task: Task) {
        clearSubviews(threadStack)
        let loaded = TaskDiffLoader.load(task: task, config: model.config)
        if loaded.files.isEmpty {
            let card = CardView(radius: 14, fill: Theme.glassStrong, border: Theme.border, shadow: true)
            let icon = makeSymbolView("doc.text.magnifyingglass", size: 24, weight: .light, color: Theme.textFaint)
            let title = makeLabel("No file differences yet", font: Theme.font(14, .semibold), color: Theme.textSecondary, alignment: .center)
            let msg = makeLabel(loaded.source.isEmpty
                ? "Run the coding agent to create changes in its worktree or sandbox."
                : "\(loaded.source) has no changed files yet.",
                font: Theme.font(12), color: Theme.textMuted, lines: 3, alignment: .center)
            let refreshButton = ButtonView(title: "Refresh", icon: "arrow.clockwise", style: .soft) { [weak self] in self?.reloadDetail() }
            let stack = makeVStack(spacing: 10, alignment: .centerX, views: [icon, title, msg, refreshButton])
            stack.pin(to: card, insets: NSEdgeInsets(top: 30, left: 20, bottom: 30, right: 20))
            threadStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: threadStack.widthAnchor).isActive = true
            return
        }
        // Summary header
        let header = CardView(radius: 13, fill: Theme.glassStrong, border: Theme.border, shadow: true)
        let title = makeLabel("\(loaded.files.count) changed file\(loaded.files.count == 1 ? "" : "s")",
                              font: Theme.font(13.5, .semibold), color: Theme.text)
        let subtitle = makeLabel(loaded.source, font: Theme.font(11, .regular, mono: true), color: Theme.textMuted)
        subtitle.lineBreakMode = .byTruncatingMiddle
        let titleCol = makeVStack(spacing: 2, views: [title, subtitle])
        titleCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var actions: [NSView] = [
            ButtonView(title: "Refresh", icon: "arrow.clockwise", style: .ghost) { [weak self] in self?.reloadDetail() },
        ]
        if loaded.hasWorktree {
            actions.append(ButtonView(title: "Open full diff", icon: "arrow.up.left.and.arrow.down.right", style: .secondary) { [weak self, weak model] in
                model?.openWorktreeDiff(taskID: task.id)
            })
        }
        if task.processing {
            actions.append(PillView(text: "live", icon: "circle.lefthalf.filled", tint: Theme.accent, background: Theme.accentSoft, bold: true))
        } else if loaded.hasWorktree {
            actions.append(ButtonView(title: "Apply", icon: "checkmark", style: .soft) { [weak self] in
                self?.confirmApplyWorktree(taskID: task.id)
            })
            actions.append(ButtonView(title: "Discard", icon: "xmark", style: .danger) { [weak self] in
                self?.confirmDiscardWorktree(taskID: task.id)
            })
        }
        let headerRow = makeHStack(spacing: 8, views: [makeSymbolView("doc.text.magnifyingglass", size: 14, weight: .semibold, color: Theme.accent), titleCol, spacer()] + actions)
        headerRow.pin(to: header, insets: NSEdgeInsets(top: 12, left: 13, bottom: 12, right: 13))
        threadStack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: threadStack.widthAnchor).isActive = true

        for file in loaded.files {
            let card = TaskDiffFileCard(file: file)
            threadStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: threadStack.widthAnchor).isActive = true
        }
    }

    private func updateLiveAgent() {
        guard let task else { return }
        if liveAgentView == nil && task.processing && task.opencodeSession == "native" && NativeAgentLiveStore.snapshot(task.id) != nil {
            refresh()
            return
        }
        guard let live = liveAgentView else { return }
        let clip = scrollView.contentView.bounds
        let nearBottom = clip.maxY >= docView.bounds.height - 100
        live.update(NativeAgentLiveStore.snapshot(task.id))
        if nearBottom {
            DispatchQueue.main.async { [weak self] in self?.scrollToBottom(animated: false) }
        }
    }

    private func scrollToBottom(animated: Bool) {
        layoutSubtreeIfNeeded()
        docView.layoutSubtreeIfNeeded()
        let height = docView.bounds.height
        let clipHeight = scrollView.contentView.bounds.height
        let y = max(0, height - clipHeight)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

// MARK: - Comment card

final class CommentCardView: CardView {
    let task: Task
    let comment: Comment
    let model: AppModel

    init(task: Task, comment: Comment, model: AppModel) {
        self.task = task
        self.comment = comment
        self.model = model
        let isUser = comment.author == "user"
        super.init(radius: 13, fill: Theme.surface,
                   border: isUser ? Theme.border : Theme.accent.withAlphaComponent(0.16), shadow: false)

        let avatar = NSView()
        avatar.translatesAutoresizingMaskIntoConstraints = false
        avatar.wantsLayer = true
        avatar.layer?.cornerRadius = 12
        avatar.layer?.backgroundColor = (isUser ? Theme.accentSoft : Theme.accentDeep).cgColor
        let avatarIcon = makeSymbolView(isUser ? "person.fill" : "water.waves", size: 10, weight: .semibold,
                                        color: isUser ? Theme.accent : .white)
        avatar.addSubview(avatarIcon)
        NSLayoutConstraint.activate([
            avatar.widthAnchor.constraint(equalToConstant: 24),
            avatar.heightAnchor.constraint(equalToConstant: 24),
            avatarIcon.centerXAnchor.constraint(equalTo: avatar.centerXAnchor),
            avatarIcon.centerYAnchor.constraint(equalTo: avatar.centerYAnchor),
            avatarIcon.widthAnchor.constraint(equalToConstant: 13),
            avatarIcon.heightAnchor.constraint(equalToConstant: 13),
        ])
        let name = makeLabel(isUser ? "You" : "Trout", font: Theme.font(12.5, .semibold),
                             color: isUser ? Theme.text : Theme.accentDeep)
        let time = makeLabel(TextUtil.relativeTime(comment.createdAt), font: Theme.font(11), color: Theme.textFaint)
        let header = makeHStack(spacing: 8, views: [avatar, name, time, spacer()])

        var views: [NSView] = [header]
        if !comment.body.isEmpty {
            let body = MarkdownStack(text: comment.body)
            views.append(body)
        }
        if !comment.files.isEmpty {
            let label = makeLabel("FILES WRITTEN", font: Theme.font(9.5, .semibold), color: Theme.textFaint)
            let chipRow = NSStackView()
            chipRow.orientation = .horizontal
            chipRow.alignment = .centerY
            chipRow.spacing = 6
            chipRow.translatesAutoresizingMaskIntoConstraints = false
            for file in comment.files.prefix(6) {
                let chip = ButtonView(title: TextUtil.truncate(file, 42), icon: "doc.text", style: .soft) { [weak model] in
                    if let task = model?.tasks.first(where: { $0.id == task.id }) { model?.openFiles(for: task) }
                }
                chip.toolTip = file
                chipRow.addArrangedSubview(chip)
            }
            let fileStack = makeVStack(spacing: 6, views: [label, chipRow])
            views.append(fileStack)
        }
        if let changes = comment.changes {
            views.append(ChangeSetCardView(task: task, changes: changes, model: model))
        }
        if let draft = comment.emailDraft {
            views.append(DraftCardView(taskID: task.id, draft: draft, model: model))
        }

        let stack = makeVStack(spacing: 10, views: views)
        stack.pin(to: self, insets: NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14))
        for v in views {
            if v is MarkdownStack || v is NSStackView || v is ChangeSetCardView || v is DraftCardView || v is NSView {
                v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Markdown rendering

final class MarkdownStack: NSView {
    init(text: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let blocks = Self.parse(text)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        stack.pin(to: self)
        for block in blocks {
            switch block {
            case .prose(let s):
                let label = MarkdownLabel()
                label.setMarkdown(s)
                stack.addArrangedSubview(label)
                label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            case .code(let s, let lang):
                stack.addArrangedSubview(CodeBlockView(code: s, lang: lang))
                stack.arrangedSubviews.last?.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    enum Block {
        case prose(String)
        case code(String, String)
    }

    static func parse(_ raw: String) -> [Block] {
        var blocks: [Block] = []
        var prose: [String] = []
        let lines = raw.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if !prose.isEmpty {
                    let s = prose.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !s.isEmpty { blocks.append(.prose(s)) }
                    prose = []
                }
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                i += 1
                var code: [String] = []
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[i])
                    i += 1
                }
                blocks.append(.code(code.joined(separator: "\n"), lang))
            } else {
                prose.append(line)
            }
            i += 1
        }
        if !prose.isEmpty {
            let s = prose.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { blocks.append(.prose(s)) }
        }
        return blocks
    }
}

final class MarkdownLabel: WrappingLabel {
    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        isBezeled = false
        isBordered = false
        maximumNumberOfLines = 0
        cell?.wraps = true
        lineBreakMode = .byWordWrapping
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setMarkdown(_ source: String) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3.5
        paragraph.paragraphSpacing = 4
        let attr = NSMutableAttributedString()
        let baseFont = Theme.font(13.5)
        let monoFont = Theme.font(12.5, .regular, mono: true)
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: baseFont, .foregroundColor: Theme.text, .paragraphStyle: paragraph,
        ]
        let boldFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)
        let italicFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
        let boldItalic = NSFontManager.shared.convert(italicFont, toHaveTrait: .boldFontMask)

        let chars = Array(source)
        var i = 0
        var plain = ""
        func flushPlain() {
            if !plain.isEmpty {
                attr.append(NSAttributedString(string: plain, attributes: baseAttrs))
                plain = ""
            }
        }
        while i < chars.count {
            let ch = chars[i]
            // Inline code
            if ch == "`" {
                if let close = chars[(i + 1)...].firstIndex(of: "`") {
                    flushPlain()
                    let code = String(chars[(i + 1)..<close])
                    attr.append(NSAttributedString(string: code, attributes: [
                        .font: monoFont, .foregroundColor: Theme.accentDeep, .paragraphStyle: paragraph,
                    ]))
                    i = close + 1
                    continue
                }
            }
            // Bold + italic ***text***
            if ch == "*", i + 2 < chars.count, chars[i + 1] == "*", chars[i + 2] == "*" {
                if let close = findClosing(chars, from: i + 3, marker: "***") {
                    flushPlain()
                    let text = String(chars[(i + 3)..<close])
                    attr.append(NSAttributedString(string: text, attributes: [
                        .font: boldItalic, .foregroundColor: Theme.text, .paragraphStyle: paragraph,
                    ]))
                    i = close + 3
                    continue
                }
            }
            // Bold **text**
            if ch == "*", i + 1 < chars.count, chars[i + 1] == "*" {
                if let close = findClosing(chars, from: i + 2, marker: "**") {
                    flushPlain()
                    let text = String(chars[(i + 2)..<close])
                    attr.append(NSAttributedString(string: text, attributes: [
                        .font: boldFont, .foregroundColor: Theme.text, .paragraphStyle: paragraph,
                    ]))
                    i = close + 2
                    continue
                }
            }
            // Italic *text* or _text_
            if ch == "*" || ch == "_" {
                if let close = findClosing(chars, from: i + 1, marker: String(ch)) {
                    flushPlain()
                    let text = String(chars[(i + 1)..<close])
                    attr.append(NSAttributedString(string: text, attributes: [
                        .font: italicFont, .foregroundColor: Theme.textSecondary, .paragraphStyle: paragraph,
                    ]))
                    i = close + 1
                    continue
                }
            }
            plain.append(ch)
            i += 1
        }
        flushPlain()
        attributedStringValue = attr
        invalidateIntrinsicContentSize()
    }

    private func findClosing(_ chars: [Character], from start: Int, marker: String) -> Int? {
        let target = Array(marker)
        guard start < chars.count, !target.isEmpty else { return nil }
        var i = start
        while i + target.count <= chars.count {
            if Array(chars[i..<(i + target.count)]) == target { return i }
            i += 1
        }
        return nil
    }
}

final class CodeBlockView: CardView {
    init(code: String, lang: String) {
        super.init(radius: 9, fill: Theme.surfaceMuted, border: Theme.border, shadow: false)
        var views: [NSView] = []
        if !lang.isEmpty {
            views.append(makeLabel(lang, font: Theme.font(9.5, .semibold, mono: true), color: Theme.textMuted))
        }
        let field = makeLabel(code, font: Theme.font(11.5, .regular, mono: true), color: Theme.text, lines: 60, selectable: true)
        field.cell?.lineBreakMode = .byCharWrapping
        field.cell?.wraps = true
        views.append(field)
        let stack = makeVStack(spacing: 5, views: views)
        stack.pin(to: self, insets: NSEdgeInsets(top: 9, left: 10, bottom: 9, right: 10))
        field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Change set card

final class ChangeSetCardView: CardView {
    init(task: Task, changes: ChangeSet, model: AppModel) {
        let pending = changes.status == "pending"
        super.init(radius: 11, fill: pending ? Theme.accentSoft.withAlphaComponent(0.6) : Theme.surfaceMuted,
                   border: pending ? Theme.accent.withAlphaComponent(0.25) : Theme.border, shadow: false)

        let icon = makeSymbolView("arrow.triangle.branch", size: 12, weight: .semibold, color: Theme.accentDeep)
        let title = makeLabel(pending ? "Changes waiting for approval" : "Changes \(changes.status)",
                              font: Theme.font(12.5, .semibold), color: Theme.text)
        let sub = makeLabel("\(changes.files.count) file\(changes.files.count == 1 ? "" : "s") · \(URL(fileURLWithPath: changes.sourceDir).lastPathComponent)",
                            font: Theme.font(11), color: Theme.textMuted)
        let titleCol = makeVStack(spacing: 1, views: [title, sub])
        var headerViews: [NSView] = [icon, titleCol, spacer()]
        if pending {
            headerViews.append(ButtonView(title: "Reject", icon: "xmark", style: .danger) { [weak model] in model?.rejectChanges(taskID: task.id) })
            headerViews.append(ButtonView(title: "Approve", icon: "checkmark", style: .soft) { [weak model] in model?.approveChanges(taskID: task.id) })
        } else {
            headerViews.append(PillView(text: changes.status.capitalized,
                                        icon: changes.status == "approved" ? "checkmark.circle.fill" : "xmark.circle",
                                        tint: changes.status == "approved" ? Theme.success : Theme.danger,
                                        background: changes.status == "approved" ? Theme.successSoft : Theme.dangerSoft))
        }
        let header = makeHStack(spacing: 8, views: headerViews)

        let fileCard = CardView(radius: 9, fill: Theme.surfaceMuted, border: Theme.border, shadow: false)
        let fileStack = NSStackView()
        fileStack.orientation = .vertical
        fileStack.alignment = .leading
        fileStack.spacing = 0
        fileStack.translatesAutoresizingMaskIntoConstraints = false
        fileCard.addSubview(fileStack)
        fileStack.pin(to: fileCard)
        for (i, file) in changes.files.enumerated() {
            let glyph: String
            let color: NSColor
            switch file.status {
            case "added": glyph = "+"; color = Theme.success
            case "deleted": glyph = "−"; color = Theme.danger
            default: glyph = "~"; color = Theme.warning
            }
            let rowView = FileRowButton(path: file.path, status: file.status, glyph: glyph, color: color) { [weak model] in
                if let task = model?.tasks.first(where: { $0.id == task.id }) { model?.openFiles(for: task) }
            }
            fileStack.addArrangedSubview(rowView)
            rowView.widthAnchor.constraint(equalTo: fileStack.widthAnchor).isActive = true
            if i < changes.files.count - 1 {
                let line = separatorLine()
                fileStack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: fileStack.widthAnchor).isActive = true
                line.heightAnchor.constraint(equalToConstant: 1).isActive = true
            }
        }

        let stack = makeVStack(spacing: 10, views: [header, fileCard])
        stack.pin(to: self, insets: NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        fileCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class FileRowButton: NSView {
    private let onClick: () -> Void
    private var tracking: NSTrackingArea?
    init(path: String, status: String, glyph: String, color: NSColor, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let glyphLabel = makeLabel(glyph, font: Theme.font(12, .bold, mono: true), color: color)
        glyphLabel.alignment = .center
        let pathLabel = makeLabel(path, font: Theme.font(11.5, .medium, mono: true), color: Theme.text)
        pathLabel.lineBreakMode = .byTruncatingMiddle
        let statusLabel = makeLabel(status, font: Theme.font(10.5, .medium), color: color)
        let chevron = makeSymbolView("chevron.right", size: 9, weight: .semibold, color: Theme.textFaint)
        let stack = makeHStack(spacing: 8, views: [glyphLabel, pathLabel, spacer(), statusLabel, chevron])
        stack.pin(to: self, insets: NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10))
        NSLayoutConstraint.activate([
            glyphLabel.widthAnchor.constraint(equalToConstant: 16),
            pathLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            chevron.widthAnchor.constraint(equalToConstant: 8),
            chevron.heightAnchor.constraint(equalToConstant: 11),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { alphaValue = 0.75 }
    override func mouseExited(with event: NSEvent) { alphaValue = 1 }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

// MARK: - Draft card

final class DraftCardView: CardView {
    init(taskID: String, draft: EmailDraft, model: AppModel) {
        super.init(radius: 11, fill: Theme.surfaceMuted, border: Theme.border, shadow: false)
        let icon = makeSymbolView("envelope", size: 12, weight: .semibold, color: Theme.accentDeep)
        let title = makeLabel("Email draft", font: Theme.font(12.5, .semibold), color: Theme.text)
        let statusText: String
        let statusColor: NSColor
        let statusBG: NSColor
        switch draft.status {
        case "sent": statusText = "Sent"; statusColor = Theme.success; statusBG = Theme.successSoft
        case "rejected": statusText = "Rejected"; statusColor = Theme.danger; statusBG = Theme.dangerSoft
        default: statusText = "Pending review"; statusColor = Theme.accent; statusBG = Theme.accentSoft
        }
        let status = PillView(text: statusText, tint: statusColor, background: statusBG, bold: true)
        let header = makeHStack(spacing: 8, views: [icon, title, spacer(), status])

        var rows: [NSView] = [header]
        if !draft.to.isEmpty { rows.append(metaRow("To", draft.to)) }
        if !draft.subject.isEmpty { rows.append(metaRow("Subject", draft.subject)) }
        if !draft.body.isEmpty {
            let bodyCard = CardView(radius: 9, fill: Theme.surface, border: Theme.border, shadow: false)
            let body = makeLabel(draft.body, font: Theme.font(12.5), color: Theme.text, lines: 20, selectable: true)
            body.pin(to: bodyCard, insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10))
            rows.append(bodyCard)
        }
        var actions: [NSView] = []
        actions.append(ButtonView(title: "Copy draft", icon: "doc.on.doc", style: .secondary) {
            let text = "To: \(draft.to)\nSubject: \(draft.subject)\n\n\(draft.body)"
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        })
        if draft.status == "pending" {
            actions.append(ButtonView(title: "Send", icon: "paperplane.fill", style: .soft) { [weak model] in
                model?.sendDraft(taskID: taskID)
            })
        }
        actions.append(spacer())
        rows.append(makeHStack(spacing: 8, views: actions))

        let stack = makeVStack(spacing: 10, views: rows)
        stack.pin(to: self, insets: NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        for row in rows.dropFirst() {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func metaRow(_ label: String, _ value: String) -> NSView {
        let l = makeLabel(label, font: Theme.font(11, .semibold), color: Theme.textMuted)
        l.widthAnchor.constraint(equalToConstant: 48).isActive = true
        let v = makeLabel(value, font: Theme.font(12), color: Theme.text)
        return makeHStack(spacing: 6, views: [l, v, spacer()])
    }
}

// MARK: - Native agent live stream

final class NativeAgentLiveView: CardView {
    private let reasoningLabel = makeLabel("", font: Theme.font(11.5), color: Theme.textSecondary, lines: 0)
    private let streamLabel = makeLabel("", font: Theme.font(11.5, .regular, mono: true), color: Theme.text, lines: 0)
    private let statusLabel = makeLabel("Waiting for model…", font: Theme.font(11.5, .medium), color: Theme.accent)
    private let streamBox = CardView(radius: 9, fill: Theme.surface, border: Theme.border, shadow: false)
    private let reasoningBox = CardView(radius: 9, fill: Theme.surfaceMuted, border: Theme.border, shadow: false)
    private let plasma: RadialPlasmaView

    init(taskID: String) {
        plasma = RadialPlasmaView(seedString: taskID + "-native-live", size: 20)
        super.init(radius: 13, fill: Theme.glassStrong, border: Theme.accent.withAlphaComponent(0.24), shadow: true)
        let title = makeLabel("Live output", font: Theme.font(12.5, .semibold), color: Theme.accent)
        let livePill = PillView(text: "streaming", icon: "waveform", tint: Theme.accent, background: Theme.accentSoft, size: 10)
        let header = makeHStack(spacing: 8, views: [plasma, title, spacer(), livePill])
        reasoningLabel.cell?.lineBreakMode = .byCharWrapping
        reasoningLabel.cell?.wraps = true
        streamLabel.cell?.lineBreakMode = .byCharWrapping
        streamLabel.cell?.wraps = true
        reasoningLabel.isSelectable = true
        streamLabel.isSelectable = true
        reasoningLabel.pin(to: reasoningBox, insets: NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10))
        streamLabel.pin(to: streamBox, insets: NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10))
        let stack = makeVStack(spacing: 8, views: [header, statusLabel, reasoningBox, streamBox])
        stack.pin(to: self, insets: NSEdgeInsets(top: 11, left: 12, bottom: 12, right: 12))
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        reasoningBox.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        streamBox.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        reasoningBox.isHidden = true
        streamBox.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private func tail(_ s: String, _ max: Int) -> String {
        if s.count <= max { return s }
        return "…" + String(s.suffix(max))
    }

    func update(_ snap: NativeAgentLiveSnapshot?) {
        guard let snap else {
            statusLabel.stringValue = "Waiting for model…"
            reasoningBox.isHidden = true
            streamBox.isHidden = true
            return
        }
        if let tool = snap.toolName, !tool.isEmpty {
            let summary = snap.toolSummary ?? ""
            statusLabel.stringValue = "Running \(tool)\(summary.isEmpty ? "" : " · \(summary)")…"
            streamLabel.stringValue = "Preparing tool call and waiting for result…"
            streamBox.isHidden = false
            reasoningBox.isHidden = true
            return
        }
        let reasoning = tail(snap.reasoning.trimmingCharacters(in: .whitespacesAndNewlines), 900)
        let text = tail(snap.text.trimmingCharacters(in: .whitespacesAndNewlines), 1800)
        if !reasoning.isEmpty {
            reasoningLabel.stringValue = "Thinking\n" + reasoning
            reasoningBox.isHidden = false
        } else {
            reasoningBox.isHidden = true
        }
        if !text.isEmpty {
            streamLabel.stringValue = text
            streamBox.isHidden = false
        } else {
            streamLabel.stringValue = reasoning.isEmpty ? "Waiting for model tokens…" : ""
            streamBox.isHidden = reasoning.isEmpty ? false : true
        }
        statusLabel.stringValue = reasoning.isEmpty && text.isEmpty ? "Waiting for model…" : "Receiving tokens…"
        needsLayout = true
        superview?.needsLayout = true
    }
}

// MARK: - Task differences tab

struct TaskDiffFile {
    var path: String
    var status: String
    var diff: String
}

struct TaskDiffLoadResult {
    var files: [TaskDiffFile] = []
    var source: String = ""
    var hasWorktree: Bool = false
}

enum TaskDiffLoader {
    static func load(task: Task, config: Config) -> TaskDiffLoadResult {
        var result = TaskDiffLoadResult()
        if let info = WorktreeInfo(task: task) {
            result.hasWorktree = true
            if let files = try? GitWorktreeManager.changedFiles(info) {
                result.files = files.map { TaskDiffFile(path: $0.path, status: $0.status, diff: $0.diff) }
                result.source = "git worktree · \(info.branch)"
                return result
            }
            result.source = "git worktree · \(info.branch)"
        }
        if let changes = task.comments.reversed().compactMap({ $0.changes }).first {
            result.files = changes.files.map {
                TaskDiffFile(path: $0.path, status: $0.status, diff: $0.diff ?? "(no diff available)")
            }
            result.source = "sandbox change set · \(changes.status) · \(URL(fileURLWithPath: changes.sourceDir).lastPathComponent)"
            return result
        }
        if let pending = task.pendingChanges {
            result.files = pending.files.map {
                TaskDiffFile(path: $0.path, status: $0.status, diff: $0.diff ?? "(no diff available)")
            }
            result.source = "sandbox change set · pending · \(URL(fileURLWithPath: pending.sourceDir).lastPathComponent)"
            return result
        }
        // Fallback for direct (non-worktree) edits in a git project.
        let project = TaskDetailScreen.projectDir(for: task, config: config)
        if GitWorktreeManager.isGitRepo(project) {
            let info = WorktreeInfo(repo: project, path: project, branch: "working tree", baseBranch: "", baseHead: "")
            if let files = try? GitWorktreeManager.changedFiles(info) {
                result.files = files.map { TaskDiffFile(path: $0.path, status: $0.status, diff: $0.diff) }
                result.source = "git working tree · \(URL(fileURLWithPath: project).lastPathComponent)"
                if !result.files.isEmpty { return result }
            }
        }
        // Fallback for non-git workspaces: reconstruct changes from the coding
        // timeline's write/edit tool records and the files listed on comments.
        let agentFiles = loadAgentFiles(task: task, projectDir: project)
        if !agentFiles.isEmpty {
            result.files = agentFiles
            let dirName = project.isEmpty ? "workspace" : project
            result.source = "agent-written files · \(dirName)"
            return result
        }
        if result.source.isEmpty, !task.projectPath.isEmpty {
            result.source = URL(fileURLWithPath: task.projectPath).lastPathComponent
        }
        return result
    }

    private static func loadAgentFiles(task: Task, projectDir: String) -> [TaskDiffFile] {
        let baseDir = projectDir.isEmpty ? Paths.defaultWorkspace.path : projectDir
        func resolve(_ raw: String) -> String {
            let p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if p.hasPrefix("~") { return URL(fileURLWithPath: Paths.expandPath(p)).standardizedFileURL.path }
            if p.hasPrefix("/") { return URL(fileURLWithPath: p).standardizedFileURL.path }
            return URL(fileURLWithPath: baseDir).appendingPathComponent(p).standardizedFileURL.path
        }
        func displayPath(_ abs: String) -> String {
            let base = URL(fileURLWithPath: baseDir).standardizedFileURL.path
            if abs.hasPrefix(base + "/") { return String(abs.dropFirst(base.count + 1)) }
            return abs
        }
        var order: [String] = []
        var infos: [String: (status: String, diff: String?, content: String?, old: String?, new: String?)] = [:]

        func note(_ rawPath: String, status: String, diff: String?, content: String?, old: String?, new: String?) {
            let p = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !p.isEmpty else { return }
            let abs = resolve(p)
            if infos[abs] == nil { order.append(abs) }
            var cur = infos[abs] ?? (status, nil, nil, nil, nil)
            if cur.status != "modified" || status == "modified" { cur.status = status }
            if let diff, !diff.isEmpty { cur.diff = diff }
            if let content, !content.isEmpty { cur.content = content }
            if let old, !old.isEmpty { cur.old = old }
            if let new, !new.isEmpty { cur.new = new }
            infos[abs] = cur
        }

        let records = OpenCodeStore.load(taskID: task.id)
        for rec in records where rec.kind == "tool" {
            let tool = (rec.tool ?? "").lowercased()
            let isWrite = ["write", "write_file", "writefile", "create_file"].contains(tool)
            let isEdit = ["edit", "edit_file", "editfile", "patch", "apply_patch", "multi_edit", "multiedit"].contains(tool)
            guard isWrite || isEdit else { continue }
            guard let raw = rec.input, let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            var path = ""
            for key in ["path", "file_path", "filePath", "file"] {
                if let s = obj[key] as? String, !s.isEmpty { path = s; break }
            }
            guard !path.isEmpty else { continue }
            let content = obj["content"] as? String
            let old = (obj["old_string"] as? String) ?? (obj["oldText"] as? String) ?? (obj["oldString"] as? String)
            let new = (obj["new_string"] as? String) ?? (obj["newText"] as? String) ?? (obj["newString"] as? String)
            note(path, status: isEdit ? "modified" : "added", diff: rec.diff, content: content, old: old, new: new)
        }
        for comment in task.comments {
            for f in comment.files {
                note(f, status: "added", diff: nil, content: nil, old: nil, new: nil)
            }
        }
        guard !order.isEmpty else { return [] }

        func unified(path: String, lines: [String], added: Bool) -> String {
            let shown = lines.prefix(500)
            var out = added ? "--- /dev/null\n+++ b/\(path)\n" : "--- a/\(path)\n+++ b/\(path)\n"
            out += "@@ -0,0 +\(min(shown.count, 9999)) @@\n"
            for line in shown { out += "+" + line + "\n" }
            if lines.count > shown.count { out += "… (\(lines.count - shown.count) more lines)\n" }
            return out
        }
        func editDiff(path: String, old: String, new: String) -> String {
            var out = "--- a/\(path)\n+++ b/\(path)\n@@\n"
            for line in old.components(separatedBy: "\n").prefix(200) { out += "-" + line + "\n" }
            for line in new.components(separatedBy: "\n").prefix(200) { out += "+" + line + "\n" }
            return out
        }

        var files: [TaskDiffFile] = []
        for abs in order {
            let shown = displayPath(abs)
            let info = infos[abs]!
            var diff = info.diff
            var status = info.status
            if diff == nil {
                if let content = info.content {
                    diff = unified(path: shown, lines: content.components(separatedBy: "\n"), added: true)
                    status = "added"
                } else if let old = info.old, let new = info.new {
                    diff = editDiff(path: shown, old: old, new: new)
                    status = "modified"
                } else if let content = try? String(contentsOfFile: abs, encoding: .utf8) {
                    diff = unified(path: shown, lines: content.components(separatedBy: "\n"), added: true)
                    status = "added"
                } else {
                    diff = "(file not found at \(abs))"
                }
            }
            files.append(TaskDiffFile(path: shown, status: status, diff: diff ?? ""))
        }
        return files
    }
}

final class TaskDiffFileCard: NSView {
    init(file: TaskDiffFile) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = Theme.glass.cgColor
        layer?.borderColor = Theme.border.withAlphaComponent(0.85).cgColor
        layer?.borderWidth = 1
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.035
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -2)

        let glyph: String
        let color: NSColor
        switch file.status {
        case "added": glyph = "+"; color = Theme.success
        case "deleted": glyph = "−"; color = Theme.danger
        default: glyph = "~"; color = Theme.warning
        }
        let glyphLabel = makeLabel(glyph, font: Theme.font(12, .bold, mono: true), color: color)
        glyphLabel.alignment = .center
        let pathLabel = makeLabel(file.path, font: Theme.font(12, .medium, mono: true), color: Theme.text)
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.toolTip = file.path
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let lines = file.diff.components(separatedBy: "\n")
        let adds = lines.filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }.count
        let dels = lines.filter { $0.hasPrefix("-") && !$0.hasPrefix("---") }.count
        var metaViews: [NSView] = [PillView(text: file.status, tint: color, background: color.withAlphaComponent(0.1), size: 10)]
        if adds > 0 { metaViews.append(makeLabel("+\(adds)", font: Theme.font(10.5, .semibold, mono: true), color: Theme.success)) }
        if dels > 0 { metaViews.append(makeLabel("-\(dels)", font: Theme.font(10.5, .semibold, mono: true), color: Theme.danger)) }
        let header = makeHStack(spacing: 8, views: [glyphLabel, pathLabel, spacer()] + metaViews)
        NSLayoutConstraint.activate([
            glyphLabel.widthAnchor.constraint(equalToConstant: 14),
        ])

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.surfaceMuted
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 9
        scroll.layer?.cornerCurve = .continuous
        scroll.layer?.borderColor = Theme.border.cgColor
        scroll.layer?.borderWidth = 1
        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 10, height: 8)
        textView.font = Theme.font(11.2, .regular, mono: true)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = []
        let diffLines = Array(lines.prefix(800))
        let attr = NSMutableAttributedString()
        let mono = Theme.font(11.2, .regular, mono: true)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 1.2
        for line in diffLines {
            var textColor = Theme.text
            var bg: NSColor? = nil
            if line.hasPrefix("+++") || line.hasPrefix("---") { textColor = Theme.textSecondary }
            else if line.hasPrefix("+") { textColor = Theme.success; bg = Theme.success.withAlphaComponent(0.08) }
            else if line.hasPrefix("-") { textColor = Theme.danger; bg = Theme.danger.withAlphaComponent(0.07) }
            else if line.hasPrefix("@@") { textColor = Theme.accent; bg = Theme.accent.withAlphaComponent(0.06) }
            var attrs: [NSAttributedString.Key: Any] = [.font: mono, .foregroundColor: textColor, .paragraphStyle: para]
            if let bg { attrs[.backgroundColor] = bg }
            attr.append(NSAttributedString(string: line + "\n", attributes: attrs))
        }
        if lines.count > diffLines.count {
            attr.append(NSAttributedString(string: "… (diff truncated at 800 lines)\n",
                                           attributes: [.font: mono, .foregroundColor: Theme.textMuted]))
        }
        textView.textStorage?.setAttributedString(attr)
        scroll.documentView = textView
        let maxLines = min(max(lines.count, 3), 28)
        let h = CGFloat(maxLines) * 15.5 + 18

        let stack = makeVStack(spacing: 9, views: [header, scroll])
        stack.pin(to: self, insets: NSEdgeInsets(top: 10, left: 11, bottom: 11, right: 11))
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: min(max(h, 70), 470)).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
}
