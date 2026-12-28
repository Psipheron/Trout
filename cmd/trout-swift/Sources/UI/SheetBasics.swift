import AppKit

func makeSheetWindow(title: String, size: NSSize, content: NSView) -> NSWindow {
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                     styleMask: [.titled], backing: .buffered, defer: false)
    w.title = title
    w.isReleasedWhenClosed = false
    w.backgroundColor = Theme.surface
    w.contentView = content
    w.setContentSize(size)
    return w
}

private func sheetHeader(title: String, subtitle: String, icon: String? = nil) -> NSView {
    let holder = NSView()
    holder.translatesAutoresizingMaskIntoConstraints = false
    var views: [NSView] = []
    if let icon {
        let badge = NSView()
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.wantsLayer = true
        badge.layer?.backgroundColor = Theme.accentSoft.cgColor
        badge.layer?.cornerRadius = 9
        let img = makeSymbolView(icon, size: 14, weight: .semibold, color: Theme.accent)
        badge.addSubview(img)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 34),
            badge.heightAnchor.constraint(equalToConstant: 34),
            img.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            img.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            img.widthAnchor.constraint(equalToConstant: 18),
            img.heightAnchor.constraint(equalToConstant: 18),
        ])
        views.append(badge)
    }
    let t = makeLabel(title, font: Theme.font(16, .semibold), color: Theme.text)
    let s = makeLabel(subtitle, font: Theme.font(11.5), color: Theme.textMuted)
    views.append(makeVStack(spacing: 2, views: [t, s]))
    views.append(spacer())
    let stack = makeHStack(spacing: 10, views: views)
    stack.pin(to: holder, insets: NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18))
    return holder
}

private func sheetFooter(cancel: @escaping () -> Void, confirmTitle: String, confirmIcon: String, confirm: @escaping () -> Void) -> (NSView, ButtonView) {
    let holder = NSView()
    holder.translatesAutoresizingMaskIntoConstraints = false
    holder.wantsLayer = true
    holder.layer?.backgroundColor = Theme.surfaceMuted.cgColor
    let line = separatorLine()
    holder.addSubview(line)
    let confirmButton = ButtonView(title: confirmTitle, icon: confirmIcon, style: .primary, onClick: confirm)
    let cancelButton = ButtonView(title: "Cancel", style: .secondary, onClick: cancel)
    let stack = makeHStack(spacing: 10, views: [spacer(), cancelButton, confirmButton])
    stack.translatesAutoresizingMaskIntoConstraints = false
    holder.addSubview(stack)
    NSLayoutConstraint.activate([
        line.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
        line.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
        line.topAnchor.constraint(equalTo: holder.topAnchor),
        line.heightAnchor.constraint(equalToConstant: 1),
        stack.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -18),
        stack.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
        holder.heightAnchor.constraint(equalToConstant: 58),
    ])
    return (holder, confirmButton)
}

// MARK: - Add task

@MainActor
enum AddTaskSheet {
    static func makeWindow(model: AppModel, onClose: @escaping () -> Void) -> NSWindow {
        let root = FlippedView()
        root.wantsLayer = true
        root.layer?.backgroundColor = Theme.surface.cgColor

        let tab = model.currentTab
        let header = sheetHeader(title: "New task", subtitle: "in \(tab.name)", icon: tab.iconName)
        let titleField = makeTextField(placeholder: "What needs doing?", font: Theme.font(14, .medium))
        let titleWell = FieldWell(field: titleField)

        var detailsText = ""
        let descView = NSTextView()
        descView.isRichText = false
        descView.font = Theme.font(12.5)
        descView.textColor = Theme.text
        descView.drawsBackground = false
        descView.isVerticallyResizable = true
        descView.textContainerInset = NSSize(width: 7, height: 7)
        descView.autoresizingMask = [.width]
        let descScroll = NSScrollView()
        descScroll.translatesAutoresizingMaskIntoConstraints = false
        descScroll.documentView = descView
        descScroll.drawsBackground = false
        descScroll.hasVerticalScroller = true
        descScroll.autohidesScrollers = true
        let descWell = NSView()
        descWell.translatesAutoresizingMaskIntoConstraints = false
        descWell.wantsLayer = true
        descWell.layer?.backgroundColor = Theme.surface.cgColor
        descWell.layer?.cornerRadius = 9
        descWell.layer?.borderColor = Theme.border.cgColor
        descWell.layer?.borderWidth = 1
        descWell.addSubview(descScroll)
        NSLayoutConstraint.activate([
            descScroll.leadingAnchor.constraint(equalTo: descWell.leadingAnchor, constant: 4),
            descScroll.trailingAnchor.constraint(equalTo: descWell.trailingAnchor, constant: -4),
            descScroll.topAnchor.constraint(equalTo: descWell.topAnchor, constant: 3),
            descScroll.bottomAnchor.constraint(equalTo: descWell.bottomAnchor, constant: -3),
            descWell.heightAnchor.constraint(equalToConstant: 112),
        ])
        let placeholder = makeLabel("Optional context, links, or acceptance criteria…", font: Theme.font(12.5), color: Theme.textFaint)
        let observer = TextObserver { text in
            detailsText = text
            placeholder.isHidden = !text.isEmpty
        }
        observer.attach(descView)
        descWell.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.leadingAnchor.constraint(equalTo: descWell.leadingAnchor, constant: 12),
            placeholder.topAnchor.constraint(equalTo: descWell.topAnchor, constant: 9),
        ])
        objc_setAssociatedObject(root, "textObserver", observer, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        let route: String
        switch tab.id {
        case "email": route = "Saved to Email — Trout's email agent will draft a reply."
        case "coding": route = "Saved to Coding — Trout's agent can edit files in a sandbox and propose changes."
        case "calendar": route = "Saved to Calendar — the calendar agent will handle it."
        case "other": route = "Queued for classification — it will move to the right tab when routed."
        default:
            if let c = tab.category, c != .pending { route = "Saved to \(tab.name) as a \(c.displayName) task." }
            else { route = "Auto tab — the classifier picks a category and keeps the task here." }
        }
        let routeRow = makeHStack(spacing: 7, views: [
            makeSymbolView("arrow.triangle.branch", size: 10.5, weight: .medium, color: Theme.textMuted),
            makeLabel(route, font: Theme.font(11.5), color: Theme.textMuted, lines: 2),
        ])

        let titleLabel = makeLabel("TITLE", font: Theme.font(9.5, .semibold), color: Theme.textFaint)
        let descLabel = makeLabel("DESCRIPTION", font: Theme.font(9.5, .semibold), color: Theme.textFaint)
        let form = makeVStack(spacing: 12, views: [
            makeVStack(spacing: 5, views: [titleLabel, titleWell]),
            makeVStack(spacing: 5, views: [descLabel, descWell]),
            routeRow,
        ])
        form.translatesAutoresizingMaskIntoConstraints = false
        form.wantsLayer = true
        form.layer?.backgroundColor = Theme.surfaceMuted.cgColor

        var confirmRef: ButtonView?
        let (footer, confirmButton) = sheetFooter(cancel: onClose, confirmTitle: "Add task", confirmIcon: "plus") {
            let title = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return }
            model.addTask(title: title, description: detailsText.trimmingCharacters(in: .whitespacesAndNewlines))
            onClose()
        }
        confirmRef = confirmButton
        confirmButton.isEnabled = false
        titleField.delegate = FieldObserver { text in
            confirmRef?.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let fieldObserver = FieldObserver { text in
            confirmRef?.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        titleField.delegate = fieldObserver
        objc_setAssociatedObject(root, "titleObserver", fieldObserver, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        let line = separatorLine()
        let body = FlippedView()
        body.translatesAutoresizingMaskIntoConstraints = false
        body.wantsLayer = true
        body.layer?.backgroundColor = Theme.surfaceMuted.cgColor
        body.addSubview(form)
        NSLayoutConstraint.activate([
            form.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 18),
            form.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -18),
            form.topAnchor.constraint(equalTo: body.topAnchor, constant: 16),
            form.bottomAnchor.constraint(lessThanOrEqualTo: body.bottomAnchor, constant: -16),
            titleWell.widthAnchor.constraint(equalTo: form.widthAnchor),
            descWell.widthAnchor.constraint(equalTo: form.widthAnchor),
        ])
        for sub in [header, line, body, footer] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.topAnchor.constraint(equalTo: header.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
            body.topAnchor.constraint(equalTo: line.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        let window = makeSheetWindow(title: "New task", size: NSSize(width: 540, height: 430), content: root)
        window.initialFirstResponder = titleField
        DispatchQueue.main.async { window.makeFirstResponder(titleField) }
        return window
    }
}

// MARK: - Observers

final class FieldObserver: NSObject, NSTextFieldDelegate {
    let onChange: (String) -> Void
    init(_ onChange: @escaping (String) -> Void) { self.onChange = onChange }
    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSTextField { onChange(field.stringValue) }
    }
}

final class TextObserver: NSObject, NSTextViewDelegate {
    let onChange: (String) -> Void
    init(_ onChange: @escaping (String) -> Void) { self.onChange = onChange }
    func attach(_ view: NSTextView) { view.delegate = self }
    func textDidChange(_ notification: Notification) {
        if let view = notification.object as? NSTextView { onChange(view.string) }
    }
}

// MARK: - Tags

@MainActor
enum TagsSheet {
    static func makeWindow(model: AppModel, taskID: String, onClose: @escaping () -> Void) -> NSWindow {
        let root = FlippedView()
        root.wantsLayer = true
        root.layer?.backgroundColor = Theme.surface.cgColor
        let task = model.tasks.first(where: { $0.id == taskID })
        let header = sheetHeader(title: "Edit tags", subtitle: task?.title ?? "")
        let field = makeTextField(placeholder: "tag-one, tag-two…", font: Theme.font(13))
        field.stringValue = (task?.tags ?? []).joined(separator: ", ")
        let well = FieldWell(field: field)
        let hint = makeLabel("Comma-separated. Tags are shown in the list and match the filter.",
                             font: Theme.font(11.5), color: Theme.textMuted, lines: 2)
        let body = FlippedView()
        body.translatesAutoresizingMaskIntoConstraints = false
        body.wantsLayer = true
        body.layer?.backgroundColor = Theme.surfaceMuted.cgColor
        let bodyStack = makeVStack(spacing: 8, views: [well, hint])
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(bodyStack)
        NSLayoutConstraint.activate([
            bodyStack.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 18),
            bodyStack.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -18),
            bodyStack.topAnchor.constraint(equalTo: body.topAnchor, constant: 16),
            bodyStack.bottomAnchor.constraint(lessThanOrEqualTo: body.bottomAnchor, constant: -16),
            well.widthAnchor.constraint(equalTo: bodyStack.widthAnchor),
        ])
        let (footer, _) = sheetFooter(cancel: onClose, confirmTitle: "Save tags", confirmIcon: "checkmark") {
            let tags = field.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            model.setTags(taskID: taskID, tags: Array(tags))
            onClose()
        }
        let line = separatorLine()
        for sub in [header, line, body, footer] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.topAnchor.constraint(equalTo: header.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
            body.topAnchor.constraint(equalTo: line.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            body.heightAnchor.constraint(equalToConstant: 118),
        ])
        let window = makeSheetWindow(title: "Edit tags", size: NSSize(width: 460, height: 250), content: root)
        window.initialFirstResponder = field
        DispatchQueue.main.async { window.makeFirstResponder(field) }
        return window
    }
}

// MARK: - File browser

final class FileBrowserContentView: FlippedView {
    let request: FileBrowserRequest
    let onClose: () -> Void
    var selectedIndex = 0
    let listStack = NSStackView()
    let textView = NSTextView()
    let pathLabel = makeLabel("", font: Theme.font(12, .semibold, mono: true), color: Theme.text)
    let statusPillHolder = NSView()
    var itemButtons: [FileItemButton] = []

    init(request: FileBrowserRequest, onClose: @escaping () -> Void) {
        self.request = request
        self.onClose = onClose
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.surface.cgColor

        let title = makeLabel("Files", font: Theme.font(17, .semibold), color: Theme.text)
        let sub = makeLabel(request.title, font: Theme.font(11.5), color: Theme.textMuted)
        let copy = ButtonView(title: "Copy", icon: "doc.on.doc", style: .secondary)
        copy.onClick = { [weak self, weak copy] in
            guard let self, let copy else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(self.request.items[self.selectedIndex].content, forType: .string)
            copy.setTitle("Copied")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copy.setTitle("Copy") }
        }
        let close = ButtonView(title: "Close", style: .secondary, onClick: onClose)
        let top = makeHStack(spacing: 8, views: [makeVStack(spacing: 2, views: [title, sub]), spacer(), copy, close])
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
        listStack.spacing = 4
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
            listStack.leadingAnchor.constraint(equalTo: sideDoc.leadingAnchor, constant: 10),
            listStack.trailingAnchor.constraint(equalTo: sideDoc.trailingAnchor, constant: -10),
            listStack.topAnchor.constraint(equalTo: sideDoc.topAnchor, constant: 10),
            listStack.bottomAnchor.constraint(equalTo: sideDoc.bottomAnchor, constant: -10),
        ])

        for (idx, item) in request.items.enumerated() {
            let b = FileItemButton(item: item, selected: idx == selectedIndex) { [weak self] in self?.select(idx) }
            itemButtons.append(b)
            listStack.addArrangedSubview(b)
            b.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }

        let divider = separatorLine()
        let right = FlippedView()
        right.translatesAutoresizingMaskIntoConstraints = false
        let pathHeader = NSView()
        pathHeader.translatesAutoresizingMaskIntoConstraints = false
        pathHeader.wantsLayer = true
        pathHeader.layer?.backgroundColor = Theme.surface.cgColor
        let docIcon = makeSymbolView("doc.text", size: 11.5, weight: .medium, color: Theme.textMuted)
        pathLabel.lineBreakMode = .byTruncatingMiddle
        let pathRow = makeHStack(spacing: 8, views: [docIcon, pathLabel, spacer(), statusPillHolder])
        pathRow.pin(to: pathHeader, insets: NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14))
        let pathLine = separatorLine()
        pathHeader.addSubview(pathLine)
        NSLayoutConstraint.activate([
            pathLine.leadingAnchor.constraint(equalTo: pathHeader.leadingAnchor),
            pathLine.trailingAnchor.constraint(equalTo: pathHeader.trailingAnchor),
            pathLine.bottomAnchor.constraint(equalTo: pathHeader.bottomAnchor),
            pathLine.heightAnchor.constraint(equalToConstant: 1),
        ])

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.surfaceMuted
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = Theme.font(11.5, .regular, mono: true)
        textView.textContainerInset = NSSize(width: 12, height: 10)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = []
        scroll.documentView = textView

        right.addSubview(pathHeader)
        right.addSubview(scroll)
        NSLayoutConstraint.activate([
            pathHeader.topAnchor.constraint(equalTo: right.topAnchor),
            pathHeader.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            pathHeader.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: pathHeader.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: right.bottomAnchor),
        ])

        let body = FlippedView()
        body.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(sidebar)
        body.addSubview(divider)
        body.addSubview(right)
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: body.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 260),
            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.topAnchor.constraint(equalTo: body.topAnchor),
            divider.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            right.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            right.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            right.topAnchor.constraint(equalTo: body.topAnchor),
            right.bottomAnchor.constraint(equalTo: body.bottomAnchor),
        ])

        let topLine2 = separatorLine()
        for sub in [top, topLine, body, topLine2] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            addSubview(sub)
        }
        // topLine2 is unused visual; hide to avoid extra line
        topLine2.isHidden = true
        NSLayoutConstraint.activate([
            top.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            top.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            top.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            top.bottomAnchor.constraint(equalTo: topLine.topAnchor, constant: -12),
            topLine.leadingAnchor.constraint(equalTo: leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: trailingAnchor),
            topLine.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 12),
            topLine.heightAnchor.constraint(equalToConstant: 1),
            body.leadingAnchor.constraint(equalTo: leadingAnchor),
            body.trailingAnchor.constraint(equalTo: trailingAnchor),
            body.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            body.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        if !request.items.isEmpty { select(min(max(0, request.initialIndex), request.items.count - 1)) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func select(_ index: Int) {
        guard index >= 0, index < request.items.count else { return }
        selectedIndex = index
        for (i, b) in itemButtons.enumerated() { b.setSelected(i == index) }
        let item = request.items[index]
        pathLabel.stringValue = item.path
        clearSubviews(statusPillHolder)
        let color: NSColor
        switch item.status {
        case "added": color = Theme.success
        case "deleted": color = Theme.danger
        case "modified": color = Theme.warning
        default: color = Theme.textMuted
        }
        let pill = PillView(text: item.status, tint: color, background: color.withAlphaComponent(0.1))
        statusPillHolder.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.leadingAnchor.constraint(equalTo: statusPillHolder.leadingAnchor),
            pill.trailingAnchor.constraint(equalTo: statusPillHolder.trailingAnchor),
            pill.topAnchor.constraint(equalTo: statusPillHolder.topAnchor),
            pill.bottomAnchor.constraint(equalTo: statusPillHolder.bottomAnchor),
        ])

        let lines = item.content.components(separatedBy: "\n")
        let limited = Array(lines.prefix(2500))
        let attr = NSMutableAttributedString()
        let mono = Theme.font(11.5, .regular, mono: true)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 1.5
        for (idx, line) in limited.enumerated() {
            let num = String(format: "%4d  ", idx + 1)
            attr.append(NSAttributedString(string: num, attributes: [
                .font: mono, .foregroundColor: Theme.textFaint, .paragraphStyle: paragraph,
            ]))
            var color = Theme.text
            if item.status == "modified" {
                if line.hasPrefix("+++") || line.hasPrefix("---") { color = Theme.textSecondary }
                else if line.hasPrefix("+") { color = Theme.success }
                else if line.hasPrefix("-") { color = Theme.danger }
                else if line.hasPrefix("@@") { color = Theme.accent }
            } else if line.hasPrefix("//") || line.hasPrefix("#") {
                color = Theme.textSecondary
            }
            attr.append(NSAttributedString(string: line + "\n", attributes: [
                .font: mono, .foregroundColor: color, .paragraphStyle: paragraph,
            ]))
        }
        if lines.count > 2500 {
            attr.append(NSAttributedString(string: "… (file truncated at 2,500 lines)\n", attributes: [.font: mono, .foregroundColor: Theme.textMuted]))
        }
        textView.textStorage?.setAttributedString(attr)
        textView.scroll(.zero)
    }
}

final class FileItemButton: NSView {
    let item: FileViewerItem
    let onClick: () -> Void
    let pathLabel: NSTextField
    let glyphLabel: NSTextField
    var selected: Bool

    init(item: FileViewerItem, selected: Bool, onClick: @escaping () -> Void) {
        self.item = item
        self.selected = selected
        self.onClick = onClick
        let glyph: String
        let color: NSColor
        switch item.status {
        case "added": glyph = "+"; color = Theme.success
        case "deleted": glyph = "−"; color = Theme.danger
        case "modified": glyph = "~"; color = Theme.warning
        default: glyph = "•"; color = Theme.textMuted
        }
        self.glyphLabel = makeLabel(glyph, font: Theme.font(11, .bold, mono: true), color: color)
        self.pathLabel = makeLabel(item.path, font: Theme.font(11.5, .medium, mono: true), color: Theme.text)
        pathLabel.lineBreakMode = .byTruncatingMiddle
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.backgroundColor = (selected ? Theme.accentSoft : .clear).cgColor
        let stack = makeHStack(spacing: 7, views: [glyphLabel, pathLabel])
        stack.pin(to: self, insets: NSEdgeInsets(top: 8, left: 9, bottom: 8, right: 9))
        glyphLabel.widthAnchor.constraint(equalToConstant: 14).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func setSelected(_ value: Bool) {
        selected = value
        layer?.backgroundColor = (value ? Theme.accentSoft : .clear).cgColor
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

@MainActor
enum FileBrowserSheet {
    static func makeWindow(request: FileBrowserRequest, onClose: @escaping () -> Void) -> NSWindow {
        let content = FileBrowserContentView(request: request, onClose: onClose)
        return makeSheetWindow(title: "Files", size: NSSize(width: 900, height: 620), content: content)
    }
}
