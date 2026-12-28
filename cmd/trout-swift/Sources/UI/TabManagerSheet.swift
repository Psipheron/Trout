import AppKit

final class TabManagerContentView: FlippedView {
    let model: AppModel
    let onClose: () -> Void
    var draft: [TabConfig]
    var selectedID: String
    let listStack = NSStackView()
    let editorContainer = FlippedView()
    let editorScroll = NSScrollView()
    var tabButtons: [TabChoiceButton] = []
    var deleteHolder = NSView()
    var observers: [AnyObject] = []

    init(model: AppModel, onClose: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
        self.draft = model.tabs
        self.selectedID = model.tabs.first(where: { $0.id == model.selectedTabID })?.id ?? model.tabs.first?.id ?? ""
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.surface.cgColor

        let title = makeLabel("Tabs", font: Theme.font(20, .semibold), color: Theme.text)
        let sub = makeLabel("Give each tab a name, model override, and a narrower tool set.", font: Theme.font(11.5), color: Theme.textMuted)
        let add = ButtonView(title: "Add tab", icon: "plus", style: .secondary) { [weak self] in self?.addTab() }
        let closeX = IconButtonView(symbol: "xmark", help: "Close", onClick: onClose)
        let header = makeHStack(spacing: 10, views: [makeVStack(spacing: 2, views: [title, sub]), spacer(), add, closeX])
        let topLine = separatorLine()

        // Sidebar
        let sidebar = FlippedView()
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        sidebar.wantsLayer = true
        sidebar.layer?.backgroundColor = Theme.surfaceMuted.cgColor
        let sideScroll = NSScrollView()
        sideScroll.translatesAutoresizingMaskIntoConstraints = false
        sideScroll.drawsBackground = false
        sideScroll.hasVerticalScroller = true
        sideScroll.autohidesScrollers = true
        let sideDoc = FlippedView()
        sideDoc.translatesAutoresizingMaskIntoConstraints = false
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 6
        listStack.translatesAutoresizingMaskIntoConstraints = false
        sideDoc.addSubview(listStack)
        sideScroll.documentView = sideDoc
        sidebar.addSubview(sideScroll)
        NSLayoutConstraint.activate([
            sideScroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            sideScroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sideScroll.topAnchor.constraint(equalTo: sidebar.topAnchor),
            sideScroll.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            sideDoc.leadingAnchor.constraint(equalTo: sideScroll.contentView.leadingAnchor),
            sideDoc.trailingAnchor.constraint(equalTo: sideScroll.contentView.trailingAnchor),
            sideDoc.topAnchor.constraint(equalTo: sideScroll.contentView.topAnchor),
            sideDoc.widthAnchor.constraint(equalTo: sideScroll.contentView.widthAnchor),
            listStack.leadingAnchor.constraint(equalTo: sideDoc.leadingAnchor, constant: 12),
            listStack.trailingAnchor.constraint(equalTo: sideDoc.trailingAnchor, constant: -12),
            listStack.topAnchor.constraint(equalTo: sideDoc.topAnchor, constant: 12),
            listStack.bottomAnchor.constraint(equalTo: sideDoc.bottomAnchor, constant: -12),
        ])

        // Editor
        editorContainer.translatesAutoresizingMaskIntoConstraints = false
        editorContainer.wantsLayer = true
        editorContainer.layer?.backgroundColor = Theme.surface.cgColor
        editorScroll.translatesAutoresizingMaskIntoConstraints = false
        editorScroll.drawsBackground = false
        editorScroll.hasVerticalScroller = true
        editorScroll.autohidesScrollers = true
        editorScroll.documentView = editorContainer
        let divider = separatorLine()

        let body = FlippedView()
        body.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(sidebar)
        body.addSubview(divider)
        body.addSubview(editorScroll)
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: body.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 235),
            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.topAnchor.constraint(equalTo: body.topAnchor),
            divider.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            editorScroll.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            editorScroll.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            editorScroll.topAnchor.constraint(equalTo: body.topAnchor),
            editorScroll.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            editorContainer.leadingAnchor.constraint(equalTo: editorScroll.contentView.leadingAnchor),
            editorContainer.trailingAnchor.constraint(equalTo: editorScroll.contentView.trailingAnchor),
            editorContainer.topAnchor.constraint(equalTo: editorScroll.contentView.topAnchor),
            editorContainer.widthAnchor.constraint(equalTo: editorScroll.contentView.widthAnchor),
        ])

        // Footer
        let footer = FlippedView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.wantsLayer = true
        footer.layer?.backgroundColor = Theme.surfaceMuted.cgColor
        let footLine = separatorLine()
        footer.addSubview(footLine)
        deleteHolder.translatesAutoresizingMaskIntoConstraints = false
        let cancel = ButtonView(title: "Cancel", style: .secondary, onClick: onClose)
        let done = ButtonView(title: "Done", icon: "checkmark", style: .primary) { [weak self] in
            guard let self else { return }
            self.model.updateTabs(self.draft)
            self.onClose()
        }
        let footRow = makeHStack(spacing: 10, views: [deleteHolder, spacer(), cancel, done])
        footRow.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(footRow)
        NSLayoutConstraint.activate([
            footLine.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            footLine.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            footLine.topAnchor.constraint(equalTo: footer.topAnchor),
            footLine.heightAnchor.constraint(equalToConstant: 1),
            footRow.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 18),
            footRow.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -18),
            footRow.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            footer.heightAnchor.constraint(equalToConstant: 58),
        ])

        for sub in [header, topLine, body, footer] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            addSubview(sub)
        }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            header.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            topLine.leadingAnchor.constraint(equalTo: leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: trailingAnchor),
            topLine.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            topLine.heightAnchor.constraint(equalToConstant: 1),
            body.leadingAnchor.constraint(equalTo: leadingAnchor),
            body.trailingAnchor.constraint(equalTo: trailingAnchor),
            body.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            body.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        rebuildList()
        rebuildEditor()
        rebuildDelete()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var selectedIndex: Int? { draft.firstIndex(where: { $0.id == selectedID }) }

    private func rebuildList() {
        clearSubviews(listStack)
        tabButtons = []
        for tab in draft {
            let b = TabChoiceButton(tab: tab, selected: tab.id == selectedID) { [weak self] in
                self?.selectedID = tab.id
                self?.rebuildList()
                self?.rebuildEditor()
                self?.rebuildDelete()
            }
            tabButtons.append(b)
            listStack.addArrangedSubview(b)
            b.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }
    }

    private func rebuildDelete() {
        clearSubviews(deleteHolder)
        guard let idx = selectedIndex, !draft[idx].builtin, draft[idx].id != "conductor" else { return }
        let id = draft[idx].id
        let del = ButtonView(title: "Delete tab", icon: "trash", style: .danger) { [weak self] in
            guard let self else { return }
            self.draft.removeAll { $0.id == id }
            self.selectedID = self.draft.first?.id ?? ""
            self.model.removeTab(id)
            self.rebuildList()
            self.rebuildEditor()
            self.rebuildDelete()
        }
        deleteHolder.addSubview(del)
    }

    private func addTab() {
        var n = 1
        while draft.contains(where: { $0.id == "tab-\(n)" }) { n += 1 }
        let tab = TabConfig(id: "tab-\(n)", name: "Custom tab \(n)", category: .pending, model: "",
                            restrictTools: false, tools: [], builtin: false)
        draft.append(tab)
        selectedID = tab.id
        rebuildList()
        rebuildEditor()
        rebuildDelete()
    }

    private func rebuildEditor() {
        clearSubviews(editorContainer)
        observers = []
        guard let idx = selectedIndex else {
            let l = makeLabel("Select a tab", font: Theme.font(13), color: Theme.textMuted)
            l.translatesAutoresizingMaskIntoConstraints = false
            editorContainer.addSubview(l)
            NSLayoutConstraint.activate([
                l.centerXAnchor.constraint(equalTo: editorContainer.centerXAnchor),
                l.topAnchor.constraint(equalTo: editorContainer.topAnchor, constant: 120),
            ])
            return
        }
        let tab = draft[idx]
        let id = tab.id

        func update(_ body: @escaping (inout TabConfig) -> Void) {
            guard let i = draft.firstIndex(where: { $0.id == id }) else { return }
            body(&draft[i])
        }

        let nameField = makeTextField(placeholder: "Tab name", font: Theme.font(13))
        nameField.stringValue = tab.name
        let nameWell = FieldWell(field: nameField)
        let nameObserver = FieldObserver { value in update { $0.name = value } }
        nameField.delegate = nameObserver
        observers.append(nameObserver)

        let modelField = makeTextField(placeholder: "Use global model", font: Theme.font(12, mono: true))
        modelField.stringValue = tab.model
        let modelWell = FieldWell(field: modelField)
        let modelObserver = FieldObserver { value in update { $0.model = value } }
        modelField.delegate = modelObserver
        observers.append(modelObserver)

        var identityRows: [NSView] = [formRow("Name", nameWell), formRow("Category", categoryControl(tab: tab, id: id)), formRow("Model", modelWell)]
        _ = identityRows
        let identity = settingsCard(
            "Identity",
            tab.builtin ? "Built-in tabs keep their category so tasks route here automatically." : "Custom tabs can fix a category, or stay Auto and let the classifier decide while keeping tasks in this tab.",
            rows: identityRows
        )

        var sections: [NSView] = [identity]

        if tab.id == "conductor" {
            let lock = makeHStack(spacing: 8, views: [
                makeSymbolView("lock.fill", size: 11, weight: .medium, color: Theme.textMuted),
                makeLabel("Fixed by the conductor", font: Theme.font(12.5), color: Theme.textSecondary),
            ])
            sections.append(settingsCard("Tools", "The conductor has a fixed action surface: it can inspect and change tasks, but never gets shell or file tools.", rows: [lock]))
        } else {
            let effective = tab.category ?? .pending
            let restrict = NSButton(checkboxWithTitle: "Use a custom tool set", target: self, action: #selector(toggleRestrict(_:)))
            restrict.state = tab.restrictTools ? .on : .off
            restrict.font = Theme.font(12.5, .medium)
            restrict.tag = idx
            var toolRows: [NSView] = [restrict]
            let available = knownTools.filter { effective == .pending || toolAllowedForCategory(effective, $0) }
            if tab.restrictTools {
                if effective == .pending {
                    toolRows.append(makeLabel("Classify a task first, or pick a fixed category to choose tools.", font: Theme.font(11.5), color: Theme.textMuted, lines: 2))
                } else {
                    let grid = NSStackView()
                    grid.orientation = .vertical
                    grid.alignment = .leading
                    grid.spacing = 6
                    for tool in available {
                        let cb = NSButton(checkboxWithTitle: tool, target: self, action: #selector(toggleTool(_:)))
                        cb.state = tab.tools.contains(tool) ? .on : .off
                        cb.font = Theme.font(11.5, .regular, mono: true)
                        cb.identifier = NSUserInterfaceItemIdentifier("\(id)|\(tool)")
                        cb.controlSize = .small
                        grid.addArrangedSubview(cb)
                    }
                    toolRows.append(grid)
                }
            } else {
                let defaultText = available.isEmpty ? "category scope on classification" : available.joined(separator: ", ")
                toolRows.append(makeLabel("Defaults to: \(defaultText)", font: Theme.font(11.5), color: Theme.textMuted, lines: 4))
            }
            let sub = effective == .pending
                ? "Auto tabs inherit the allowed tools of whatever category a task is classified into."
                : "A custom set can only narrow what \(effective.displayName) tasks may use, never widen it."
            sections.append(settingsCard("Tools", sub, rows: toolRows))
        }

        let stack = makeVStack(spacing: 16, views: sections)
        stack.translatesAutoresizingMaskIntoConstraints = false
        editorContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: editorContainer.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: editorContainer.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: editorContainer.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: editorContainer.bottomAnchor, constant: -20),
        ])
        for s in sections {
            s.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private func categoryControl(tab: TabConfig, id: String) -> NSView {
        if tab.builtin {
            return makeLabel(tab.categoryLabel, font: Theme.font(12.5, .medium), color: Theme.textSecondary)
        }
        let popup = NSPopUpButton()
        popup.addItems(withTitles: ["Auto", "Coding", "Email", "Calendar", "Other"])
        let options: [Category] = [.pending, .coding, .email, .calendar, .other]
        popup.selectItem(at: options.firstIndex(of: tab.category ?? .pending) ?? 0)
        popup.font = Theme.font(12.5)
        popup.identifier = NSUserInterfaceItemIdentifier(id)
        popup.target = self
        popup.action = #selector(categoryChanged(_:))
        popup.widthAnchor.constraint(equalToConstant: 160).isActive = true
        return popup
    }

    @objc private func categoryChanged(_ sender: NSPopUpButton) {
        guard let id = sender.identifier?.rawValue, let idx = draft.firstIndex(where: { $0.id == id }) else { return }
        let options: [Category] = [.pending, .coding, .email, .calendar, .other]
        let category = options[max(0, min(options.count - 1, sender.indexOfSelectedItem))]
        draft[idx].category = category
        let allowed = Set(knownTools.filter { toolAllowedForCategory(category, $0) })
        draft[idx].tools.removeAll { !allowed.contains($0) }
        rebuildEditor()
    }

    @objc private func toggleRestrict(_ sender: NSButton) {
        guard let idx = selectedIndex else { return }
        draft[idx].restrictTools = sender.state == .on
        rebuildEditor()
    }

    @objc private func toggleTool(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        let parts = raw.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, let idx = draft.firstIndex(where: { $0.id == parts[0] }) else { return }
        let tool = parts[1]
        if sender.state == .on {
            if !draft[idx].tools.contains(tool) { draft[idx].tools.append(tool) }
        } else {
            draft[idx].tools.removeAll { $0 == tool }
        }
    }

    private func formRow(_ label: String, _ control: NSView) -> NSView {
        let l = makeLabel(label, font: Theme.font(12, .medium), color: Theme.textSecondary)
        l.widthAnchor.constraint(equalToConstant: 100).isActive = true
        var views: [NSView] = [l, control]
        let fixedWidth = control.constraints.contains { $0.firstAttribute == .width && $0.isActive }
        if !(control is FieldWell) || fixedWidth { views.append(spacer()) }
        let stack = makeHStack(spacing: 10, views: views)
        stack.alignment = .centerY
        return stack
    }

    private func settingsCard(_ title: String, _ subtitle: String, rows: [NSView]) -> NSView {
        let card = CardView(radius: 12, fill: Theme.surfaceMuted, border: Theme.border, shadow: false)
        let t = makeLabel(title, font: Theme.font(13.5, .semibold), color: Theme.text)
        let s = makeLabel(subtitle, font: Theme.font(11.5), color: Theme.textMuted, lines: 3)
        let stack = makeVStack(spacing: 10, views: [t, s] + rows)
        stack.pin(to: card, insets: NSEdgeInsets(top: 15, left: 15, bottom: 15, right: 15))
        s.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        for row in rows {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return card
    }
}

final class TabChoiceButton: NSView {
    let tab: TabConfig
    let selected: Bool
    let onClick: () -> Void
    init(tab: TabConfig, selected: Bool, onClick: @escaping () -> Void) {
        self.tab = tab
        self.selected = selected
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.backgroundColor = (selected ? Theme.accentSoft : .clear).cgColor
        let icon = makeSymbolView(tab.iconName, size: 12.5, weight: .medium, color: selected ? Theme.accent : Theme.textMuted)
        let name = makeLabel(tab.name, font: Theme.font(13, selected ? .semibold : .medium), color: Theme.text)
        let sub = makeLabel("\(tab.categoryLabel) · \(tab.builtin ? "built-in" : "custom")", font: Theme.font(10.5), color: Theme.textMuted)
        let texts = makeVStack(spacing: 2, views: [name, sub])
        let stack = makeHStack(spacing: 10, views: [icon, texts, spacer()])
        stack.pin(to: self, insets: NSEdgeInsets(top: 9, left: 10, bottom: 9, right: 10))
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

@MainActor
enum TabManagerSheet {
    static func makeWindow(model: AppModel, onClose: @escaping () -> Void) -> NSWindow {
        let content = TabManagerContentView(model: model, onClose: onClose)
        return makeSheetWindow(title: "Tabs", size: NSSize(width: 820, height: 590), content: content)
    }
}
