import AppKit

final class SkillsContentView: FlippedView {
    let onClose: () -> Void
    var skills: [Skill]
    var selectedIndex = 0
    let listStack = NSStackView()
    let detailScroll = NSScrollView()
    let detailContainer = FlippedView()
    var choiceButtons: [SkillChoiceButton] = []

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        self.skills = SkillStore.load()
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.surface.cgColor

        let title = makeLabel("Skills", font: Theme.font(20, .semibold), color: Theme.text)
        let sub = makeLabel("Reusable procedures in ~/.task-agent/skills as Quarto .qmd files", font: Theme.font(11.5), color: Theme.textMuted)
        let reload = ButtonView(title: "Reload", icon: "arrow.clockwise", style: .secondary) { [weak self] in
            self?.skills = SkillStore.load()
            self?.selectedIndex = 0
            self?.rebuildList()
            self?.rebuildDetail()
        }
        let closeX = IconButtonView(symbol: "xmark", help: "Close", onClick: onClose)
        let header = makeHStack(spacing: 10, views: [makeVStack(spacing: 2, views: [title, sub]), spacer(), reload, closeX])
        let topLine = separatorLine()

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

        let divider = separatorLine()
        detailScroll.translatesAutoresizingMaskIntoConstraints = false
        detailScroll.drawsBackground = false
        detailScroll.hasVerticalScroller = true
        detailScroll.autohidesScrollers = true
        detailContainer.translatesAutoresizingMaskIntoConstraints = false
        detailScroll.documentView = detailContainer

        let body = FlippedView()
        body.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(sidebar)
        body.addSubview(divider)
        body.addSubview(detailScroll)
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: body.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 250),
            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.topAnchor.constraint(equalTo: body.topAnchor),
            divider.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            detailScroll.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            detailScroll.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            detailScroll.topAnchor.constraint(equalTo: body.topAnchor),
            detailScroll.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            detailContainer.leadingAnchor.constraint(equalTo: detailScroll.contentView.leadingAnchor),
            detailContainer.trailingAnchor.constraint(equalTo: detailScroll.contentView.trailingAnchor),
            detailContainer.topAnchor.constraint(equalTo: detailScroll.contentView.topAnchor),
            detailContainer.widthAnchor.constraint(equalTo: detailScroll.contentView.widthAnchor),
        ])

        for sub in [header, topLine, body] as [NSView] {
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
            body.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        rebuildList()
        rebuildDetail()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func rebuildList() {
        clearSubviews(listStack)
        choiceButtons = []
        if skills.isEmpty {
            let l = makeLabel("No skills installed yet.\nAdd a .qmd file to ~/.task-agent/skills.", font: Theme.font(12), color: Theme.textMuted, lines: 3, alignment: .center)
            listStack.addArrangedSubview(l)
            return
        }
        for (idx, skill) in skills.enumerated() {
            let b = SkillChoiceButton(skill: skill, selected: idx == selectedIndex) { [weak self] in
                self?.selectedIndex = idx
                self?.rebuildList()
                self?.rebuildDetail()
            }
            choiceButtons.append(b)
            listStack.addArrangedSubview(b)
            b.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }
    }

    private func rebuildDetail() {
        clearSubviews(detailContainer)
        guard selectedIndex >= 0, selectedIndex < skills.count else {
            let l = makeLabel("Select a skill", font: Theme.font(13), color: Theme.textMuted)
            l.translatesAutoresizingMaskIntoConstraints = false
            detailContainer.addSubview(l)
            NSLayoutConstraint.activate([
                l.centerXAnchor.constraint(equalTo: detailContainer.centerXAnchor),
                l.topAnchor.constraint(equalTo: detailContainer.topAnchor, constant: 120),
            ])
            return
        }
        let skill = skills[selectedIndex]
        var views: [NSView] = []
        let name = makeLabel(skill.name, font: Theme.font(19, .semibold), color: Theme.text)
        let pill = skill.chunks.isEmpty
            ? PillView(text: "prompt only", tint: Theme.textSecondary, background: Theme.hover)
            : PillView(text: "\(skill.chunks.count) shell chunk\(skill.chunks.count == 1 ? "" : "s")", tint: Theme.accent, background: Theme.accentSoft)
        views.append(makeHStack(spacing: 8, views: [name, pill, spacer()]))
        if !skill.description.isEmpty {
            views.append(makeLabel(skill.description, font: Theme.font(13), color: Theme.textSecondary, lines: 4))
        }
        if !skill.triggers.isEmpty {
            views.append(makeLabel("TRIGGERS", font: Theme.font(9.5, .semibold), color: Theme.textFaint))
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 6
            row.alignment = .centerY
            for trigger in skill.triggers {
                row.addArrangedSubview(PillView(text: trigger, tint: Theme.accent, background: Theme.accentSoft, size: 11))
            }
            views.append(row)
        }
        if let err = skill.parseError {
            let card = CardView(radius: 9, fill: Theme.warningSoft, border: Theme.warning.withAlphaComponent(0.3), shadow: false)
            let warn = makeLabel(err, font: Theme.font(12), color: Theme.text, lines: 4)
            warn.pin(to: card, insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10))
            views.append(card)
        }
        if !skill.body.isEmpty {
            views.append(makeLabel("PROSE", font: Theme.font(9.5, .semibold), color: Theme.textFaint))
            views.append(MarkdownStack(text: skill.body))
        }
        for (idx, chunk) in skill.chunks.enumerated() {
            views.append(makeLabel("CHUNK \(idx + 1) · {\(chunk.lang)}", font: Theme.font(9.5, .semibold), color: Theme.textFaint))
            views.append(CodeBlockView(code: chunk.source, lang: ""))
        }
        if !skill.path.isEmpty {
            views.append(makeLabel(skill.path, font: Theme.font(10.5, .regular, mono: true), color: Theme.textFaint, lines: 2, selectable: true))
        }
        let stack = makeVStack(spacing: 12, views: views)
        stack.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: detailContainer.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor, constant: -20),
        ])
        for (i, v) in views.enumerated() {
            if v is WrappingLabel || v is MarkdownStack || v is CodeBlockView || v is CardView || (v is NSStackView && i == 0) {
                v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
    }
}

final class SkillChoiceButton: NSView {
    let skill: Skill
    let selected: Bool
    let onClick: () -> Void
    init(skill: Skill, selected: Bool, onClick: @escaping () -> Void) {
        self.skill = skill
        self.selected = selected
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.backgroundColor = (selected ? Theme.accentSoft : .clear).cgColor
        let icon = makeSymbolView("sparkles", size: 11, weight: .medium, color: selected ? Theme.accent : Theme.textMuted)
        let name = makeLabel(skill.name, font: Theme.font(12, .semibold, mono: true), color: Theme.text)
        let desc = makeLabel(skill.description.isEmpty ? "No description" : skill.description,
                             font: Theme.font(11.5), color: Theme.textMuted, lines: 2)
        let textStack = makeVStack(spacing: 3, views: [
            makeHStack(spacing: 6, views: [icon, name]),
            desc,
        ])
        let stack = makeHStack(spacing: 8, alignment: .top, views: [textStack])
        stack.pin(to: self, insets: NSEdgeInsets(top: 9, left: 10, bottom: 9, right: 10))
        desc.widthAnchor.constraint(equalTo: textStack.widthAnchor).isActive = true
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 13),
            icon.heightAnchor.constraint(equalToConstant: 13),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

@MainActor
enum SkillsSheet {
    static func makeWindow(model: AppModel, onClose: @escaping () -> Void) -> NSWindow {
        let content = SkillsContentView(onClose: onClose)
        return makeSheetWindow(title: "Skills", size: NSSize(width: 860, height: 600), content: content)
    }
}
