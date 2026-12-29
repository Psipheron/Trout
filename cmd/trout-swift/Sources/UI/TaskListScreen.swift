import AppKit

final class TaskListScreen: NSView, RefreshableScreen, NSTextFieldDelegate {
    private let model: AppModel
    private let headerView = NSView()
    private let titleLabel = makeLabel("", font: Theme.font(25, .semibold), color: Theme.text)
    private let subtitleLabel = makeLabel("", font: Theme.font(12.5), color: Theme.textMuted)
    private let statsStack = NSStackView()
    private let searchWell: NSView
    private let searchField: NSTextField
    private let clearFilterButton: IconButtonView
    private let scrollView = NSScrollView()
    private let docView = FlippedView()
    private let rowsStack = NSStackView()
    private var lastRowsSignature = ""
    private var lastStatsSignature = ""
    private var lastExternalFilter = ""

    override var isFlipped: Bool { true }

    init(model: AppModel) {
        self.model = model
        self.searchField = makeTextField(placeholder: "Filter tasks…", font: Theme.font(12.5))
        let well = NSView()
        well.translatesAutoresizingMaskIntoConstraints = false
        well.wantsLayer = true
        well.layer?.backgroundColor = Theme.surface.cgColor
        well.layer?.cornerRadius = 9
        well.layer?.cornerCurve = .continuous
        well.layer?.borderColor = Theme.border.cgColor
        well.layer?.borderWidth = 1
        self.searchWell = well
        self.clearFilterButton = IconButtonView(symbol: "xmark.circle.fill", side: 26, tint: Theme.textFaint, help: "Clear filter")
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        searchField.delegate = self
        clearFilterButton.onClick = { [weak self] in
            self?.model.filterQuery = ""
            self?.searchField.stringValue = ""
        }

        headerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerView)

        let titleStack = makeVStack(spacing: 4, views: [titleLabel, subtitleLabel])
        titleStack.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(titleStack)

        statsStack.orientation = .horizontal
        statsStack.spacing = 8
        statsStack.alignment = .centerY
        statsStack.translatesAutoresizingMaskIntoConstraints = false

        let searchIcon = makeSymbolView("magnifyingglass", size: 11.5, weight: .medium, color: Theme.textMuted)
        let searchRow = makeHStack(spacing: 6, views: [searchIcon, searchField])
        searchRow.translatesAutoresizingMaskIntoConstraints = false
        searchWell.addSubview(searchRow)
        NSLayoutConstraint.activate([
            searchIcon.widthAnchor.constraint(equalToConstant: 13),
            searchIcon.heightAnchor.constraint(equalToConstant: 13),
            searchRow.leadingAnchor.constraint(equalTo: searchWell.leadingAnchor, constant: 9),
            searchRow.trailingAnchor.constraint(equalTo: searchWell.trailingAnchor, constant: -9),
            searchRow.centerYAnchor.constraint(equalTo: searchWell.centerYAnchor),
            searchRow.heightAnchor.constraint(equalToConstant: 20),
            searchWell.widthAnchor.constraint(equalToConstant: 205),
            searchWell.heightAnchor.constraint(equalToConstant: 32),
        ])

        let newButton = ButtonView(title: "New task", icon: "plus", style: .primary) { [weak self] in
            self?.model.showAddTask = true
        }
        let rightStack = makeHStack(spacing: 8, views: [statsStack, searchWell, clearFilterButton, newButton])
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(rightStack)

        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 20),
            titleStack.topAnchor.constraint(equalTo: headerView.topAnchor, constant: 18),
            titleStack.bottomAnchor.constraint(equalTo: headerView.bottomAnchor, constant: -14),
            titleStack.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -12),
            rightStack.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -20),
            rightStack.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
        ])

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = docView
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            headerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        docView.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 8
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(rowsStack)
        NSLayoutConstraint.activate([
            docView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            docView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            docView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            rowsStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 20),
            rowsStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -20),
            rowsStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 4),
            rowsStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -24),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func controlTextDidChange(_ obj: Notification) {
        model.filterQuery = searchField.stringValue
    }

    func focusFilter() {
        window?.makeFirstResponder(searchField)
    }

    func refresh() {
        let tab = model.currentTab
        let visible = model.visibleTasks
        titleLabel.stringValue = tab.name

        let unread = visible.filter { $0.hasUnread }.count
        let active = visible.filter { $0.status == .inProgress }.count
        let running = visible.filter { $0.processing }.count
        if model.filterQuery.isEmpty {
            subtitleLabel.stringValue = tab.id == "other" && visible.isEmpty
                ? "New tasks wait here until the classifier routes them"
                : "\(visible.count) \(visible.count == 1 ? "task" : "tasks") in \(tab.name)"
        } else {
            subtitleLabel.stringValue = "\(visible.count) \(visible.count == 1 ? "task" : "tasks") matching “\(model.filterQuery)”"
        }

        if model.filterQuery != lastExternalFilter {
            lastExternalFilter = model.filterQuery
            if searchField.stringValue != model.filterQuery { searchField.stringValue = model.filterQuery }
        }
        clearFilterButton.isHidden = model.filterQuery.isEmpty

        let statsSig = "\(unread)|\(active)|\(running)|\(model.filterQuery)"
        if statsSig != lastStatsSignature {
            lastStatsSignature = statsSig
            statsStack.removeAllArranged()
            if unread > 0 {
                statsStack.addArrangedSubview(PillView(text: "\(unread) unread", icon: "circle.fill",
                                                       tint: Theme.warning, background: Theme.warningSoft, bold: true))
            }
            if active > 0 {
                statsStack.addArrangedSubview(PillView(text: "\(active) active", icon: "circle.lefthalf.filled",
                                                       tint: Theme.accent, background: Theme.accentSoft, bold: true))
            }
            if running > 0 {
                statsStack.addArrangedSubview(RunningBadge(count: running))
            }
            if !model.filterQuery.isEmpty {
                statsStack.addArrangedSubview(PillView(text: "filter: \(TextUtil.truncate(model.filterQuery, 18))",
                                                       icon: "line.3.horizontal.decrease", tint: Theme.textSecondary,
                                                       background: Theme.hover))
            }
        }

        let rowsSig = "\(tab.id)|\(model.cursorTaskID ?? "")|\(model.filterQuery)|" +
            visible.map { "\($0.id):\($0.modifiedSignature)" }.joined(separator: ",")
        guard rowsSig != lastRowsSignature else { return }
        lastRowsSignature = rowsSig
        rowsStack.removeAllArranged()
        if visible.isEmpty {
            let empty = EmptyStateView(tab: tab, filterQuery: model.filterQuery) { [weak self] in
                self?.model.showAddTask = true
            }
            empty.translatesAutoresizingMaskIntoConstraints = false
            rowsStack.addArrangedSubview(empty)
            empty.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        } else {
            for task in visible {
                let row = TaskRowView(task: task, selected: model.cursorTaskID == task.id) { [weak self] open in
                    guard let self else { return }
                    if open {
                        self.model.openTask(task.id)
                    } else if self.model.cursorTaskID == task.id {
                        self.model.openTask(task.id)
                    } else {
                        self.model.cursorTaskID = task.id
                    }
                }
                rowsStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            }
        }
        layoutSubtreeIfNeeded()
    }
}

private extension Task {
    var modifiedSignature: String {
        let last = comments.last
        return "\(status.rawValue)|\(processing)|\(currentActivity)|\(hasUnread)|\(tags.joined(separator: ","))|\(pendingChanges?.id ?? "")|\(pendingDraft != nil)|\(worktreePath)|\(worktreeBranch)|\(smeltScreen)|\(comments.count)|\(last?.id ?? "")|\(displayStatusLabel)"
    }
}

final class RunningBadge: NSView {
    init(count: Int) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = Theme.accentSoft.cgColor
        layer?.cornerRadius = 12
        let plasma = RadialPlasmaView(seedString: "header", size: 18)
        let label = makeLabel("\(count) running", font: Theme.font(11.5, .semibold), color: Theme.accent)
        let stack = makeHStack(spacing: 5, views: [plasma, label])
        stack.pin(to: self, insets: NSEdgeInsets(top: 3, left: 6, bottom: 3, right: 9))
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class TaskRowView: NSView {
    private let onClick: (Bool) -> Void
    private let selected: Bool
    private var hovering = false
    private var tracking: NSTrackingArea?

    init(task: Task, selected: Bool, onClick: @escaping (Bool) -> Void) {
        self.onClick = onClick
        self.selected = selected
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = (selected ? Theme.surfaceSelected.withAlphaComponent(0.92) : Theme.glass).cgColor
        layer?.borderColor = (selected ? Theme.accent.withAlphaComponent(0.42) : Theme.border.withAlphaComponent(0.85)).cgColor
        layer?.borderWidth = selected ? 1.3 : 1
        layer?.shadowColor = (selected ? Theme.accent : NSColor.black).cgColor
        layer?.shadowOpacity = selected ? 0.11 : 0.035
        layer?.shadowRadius = selected ? 10 : 8
        layer?.shadowOffset = CGSize(width: 0, height: -2)

        let content = NSStackView()
        content.orientation = .horizontal
        content.alignment = .centerY
        content.spacing = 13
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])

        if selected {
            let bar = GradientStripView(colors: [Theme.accent, Theme.accentMid, Theme.accentDeep], glow: Theme.accent)
            addSubview(bar)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
                bar.widthAnchor.constraint(equalToConstant: 3),
                bar.heightAnchor.constraint(equalToConstant: 30),
                bar.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }

        // Unread dot
        let dotContainer = NSView()
        dotContainer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dotContainer.widthAnchor.constraint(equalToConstant: 13),
                                     dotContainer.heightAnchor.constraint(equalToConstant: 13)])
        let dot = NSView()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.layer?.backgroundColor = (task.hasUnread ? Theme.warning : NSColor.clear).cgColor
        dotContainer.addSubview(dot)
        NSLayoutConstraint.activate([
            dot.centerXAnchor.constraint(equalTo: dotContainer.centerXAnchor),
            dot.centerYAnchor.constraint(equalTo: dotContainer.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
        ])
        if task.hasUnread {
            let ring = NSView()
            ring.translatesAutoresizingMaskIntoConstraints = false
            ring.wantsLayer = true
            ring.layer?.cornerRadius = 6.5
            ring.layer?.borderColor = Theme.warning.withAlphaComponent(0.28).cgColor
            ring.layer?.borderWidth = 2
            dotContainer.addSubview(ring)
            NSLayoutConstraint.activate([
                ring.centerXAnchor.constraint(equalTo: dotContainer.centerXAnchor),
                ring.centerYAnchor.constraint(equalTo: dotContainer.centerYAnchor),
                ring.widthAnchor.constraint(equalToConstant: 13),
                ring.heightAnchor.constraint(equalToConstant: 13),
            ])
        }
        content.addArrangedSubview(dotContainer)

        // Status indicator
        if task.processing {
            let plasma = RadialPlasmaView(seedString: task.id, size: 30)
            content.addArrangedSubview(plasma)
        } else {
            let holder = NSView()
            holder.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([holder.widthAnchor.constraint(equalToConstant: 30),
                                         holder.heightAnchor.constraint(equalToConstant: 30)])
            let symbol = makeSymbolView(statusSymbol(task.displayStatus), size: 18, weight: .medium, color: statusColor(task.displayStatus))
            holder.addSubview(symbol)
            NSLayoutConstraint.activate([
                symbol.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
                symbol.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                symbol.widthAnchor.constraint(equalToConstant: 20),
                symbol.heightAnchor.constraint(equalToConstant: 20),
            ])
            content.addArrangedSubview(holder)
        }

        // Main text
        let title = makeLabel(task.title, font: Theme.font(14, .semibold), color: Theme.text)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var textViews: [NSView] = [title]
        if !task.description.isEmpty {
            let desc = makeLabel(task.description, font: Theme.font(12), color: Theme.textSecondary)
            desc.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            textViews.append(desc)
        }
        let meta = makeMetaRow(task)
        textViews.append(meta)
        let textStack = makeVStack(spacing: 4, views: textViews)
        textStack.setHuggingPriority(.init(1), for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        content.addArrangedSubview(textStack)

        // Right side
        let badge = makeStatusBadge(task.displayStatus,
                                    title: task.displayStatusShortLabel)
        var rightViews: [NSView] = [badge]
        if let changes = task.pendingChanges {
            rightViews.append(PillView(text: "\(changes.files.count) change\(changes.files.count == 1 ? "" : "s")",
                                       icon: "arrow.triangle.branch", tint: Theme.accentDeep, background: Theme.accentSoft))
        } else if task.pendingDraft != nil {
            rightViews.append(PillView(text: "Draft", icon: "envelope", tint: Theme.accentDeep, background: Theme.accentSoft))
        }
        let rightStack = makeVStack(spacing: 6, alignment: .trailing, views: rightViews)
        rightStack.setHuggingPriority(.required, for: .horizontal)
        rightStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        let chevron = makeSymbolView("chevron.right", size: 10, weight: .semibold, color: selected ? Theme.accent : Theme.textFaint)
        content.addArrangedSubview(rightStack)
        content.addArrangedSubview(chevron)
        NSLayoutConstraint.activate([
            chevron.widthAnchor.constraint(equalToConstant: 10),
            chevron.heightAnchor.constraint(equalToConstant: 12),
            textStack.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func statusSymbol(_ s: TaskStatus) -> String {
        switch s {
        case .todo: return "circle"
        case .inProgress: return "circle.lefthalf.filled"
        case .done: return "checkmark.circle.fill"
        }
    }

    private func statusColor(_ s: TaskStatus) -> NSColor {
        switch s {
        case .todo: return Theme.textFaint
        case .inProgress: return Theme.accent
        case .done: return Theme.success
        }
    }

    private func makeMetaRow(_ task: Task) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false
        if task.effectiveCategory == .pending {
            let l = makeLabel("classifying", font: Theme.font(11.5), color: Theme.textMuted)
            row.addArrangedSubview(l)
        } else if task.processing {
            let l = makeLabel(task.currentActivity.isEmpty ? "Working…" : task.currentActivity,
                              font: Theme.font(11.5, .medium), color: Theme.accent)
            l.lineBreakMode = .byTruncatingTail
            l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(l)
        } else if !task.opencodeSession.isEmpty {
            let isNative = task.opencodeSession == "native"
            let isPi = task.opencodeSession == "pi"
            row.addArrangedSubview(PillView(text: isNative ? "native" : (isPi ? "pi" : "opencode"),
                                            icon: isNative ? "hammer.fill" : "terminal",
                                            tint: Theme.accentDeep, background: Theme.accentSoft))
        } else if !task.smeltScreen.isEmpty {
            row.addArrangedSubview(PillView(text: "smelt", icon: "terminal", tint: Theme.textSecondary, background: Theme.hover))
        } else {
            let l = makeLabel(task.effectiveCategory.label.uppercased(), font: Theme.font(9.5, .semibold), color: Theme.textFaint)
            row.addArrangedSubview(l)
        }
        if !task.worktreePath.isEmpty {
            row.addArrangedSubview(PillView(text: "worktree", icon: "arrow.triangle.branch",
                                            tint: Theme.textSecondary, background: Theme.hover, size: 11))
        }
        if !task.tags.isEmpty {
            for tag in task.tags.prefix(4) {
                row.addArrangedSubview(PillView(text: "#\(tag)", tint: Theme.accent.withAlphaComponent(0.9),
                                                background: Theme.accentSoft.withAlphaComponent(0.8), size: 11))
            }
            if task.tags.count > 4 {
                row.addArrangedSubview(makeLabel("+\(task.tags.count - 4)", font: Theme.font(11), color: Theme.textMuted))
            }
        }
        if let last = task.comments.last {
            row.addArrangedSubview(makeLabel(TextUtil.relativeTime(last.createdAt), font: Theme.font(11), color: Theme.textFaint))
        }
        return row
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
        if !selected {
            layer?.backgroundColor = Theme.glassStrong.cgColor
            layer?.borderColor = Theme.accent.withAlphaComponent(0.24).cgColor
            layer?.shadowColor = Theme.accent.cgColor
            layer?.shadowOpacity = 0.09
            layer?.shadowRadius = 11
        }
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        if !selected {
            layer?.backgroundColor = Theme.glass.cgColor
            layer?.borderColor = Theme.border.withAlphaComponent(0.85).cgColor
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.035
            layer?.shadowRadius = 8
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick(event.clickCount >= 2)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

final class EmptyStateView: NSView {
    init(tab: TabConfig, filterQuery: String, onAdd: @escaping () -> Void) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = Theme.glassStrong.cgColor
        layer?.cornerRadius = 18
        layer?.cornerCurve = .continuous
        layer?.borderColor = Theme.border.cgColor
        layer?.borderWidth = 1

        let circle = NSView()
        circle.translatesAutoresizingMaskIntoConstraints = false
        circle.wantsLayer = true
        circle.layer?.backgroundColor = Theme.accentSoft.cgColor
        circle.layer?.cornerRadius = 39
        let icon = makeSymbolView(tab.iconName, size: 28, weight: .medium, color: Theme.accent)
        circle.addSubview(icon)
        NSLayoutConstraint.activate([
            circle.widthAnchor.constraint(equalToConstant: 78),
            circle.heightAnchor.constraint(equalToConstant: 78),
            icon.centerXAnchor.constraint(equalTo: circle.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: circle.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 32),
            icon.heightAnchor.constraint(equalToConstant: 32),
        ])

        let titleText: String
        let messageText: String
        if !filterQuery.isEmpty {
            titleText = "No matching tasks"
            messageText = "Try a different search, or clear the filter to see everything in this tab."
        } else if tab.id == "other" {
            titleText = "No tasks in \(tab.name) yet"
            messageText = "New tasks without a fixed category wait here until the classifier routes them."
        } else {
            titleText = "No tasks in \(tab.name) yet"
            messageText = "Press n to create your first task in this tab. Trout's agent can edit files, run commands, and report back."
        }
        let title = makeLabel(titleText, font: Theme.font(16, .semibold), color: Theme.text, alignment: .center)
        let msg = makeLabel(messageText, font: Theme.font(12.5), color: Theme.textMuted, lines: 3, alignment: .center)
        let button = ButtonView(title: "Add a task", icon: "plus", style: .soft, onClick: onAdd)
        let stack = makeVStack(spacing: 12, alignment: .centerX, views: [circle, title, msg, button])
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 34),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -34),
            msg.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
