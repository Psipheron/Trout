import AppKit

/// Native, opencode-inspired timeline for coding sessions. The heavy lifting is
/// done by the `opencode` CLI; its JSON event stream is translated into these
/// rounded, colour-coded cards with light visual touch-ups.
final class OpenCodeSessionCard: CardView {
    let task: Task
    let records: [OpenCodeRecord]
    let model: AppModel

    init(task: Task, records: [OpenCodeRecord], model: AppModel) {
        self.task = task
        self.records = records
        self.model = model
        super.init(radius: 14, fill: Theme.surface, border: Theme.border, shadow: true)

        var project = task.opencodeProject
        if project.isEmpty { project = task.projectPath }
        if project.isEmpty { project = model.config.effectiveWorkDir }

        // Header
        let iconBG = NSView()
        iconBG.translatesAutoresizingMaskIntoConstraints = false
        iconBG.wantsLayer = true
        iconBG.layer?.cornerRadius = 9
        iconBG.layer?.cornerCurve = .continuous
        iconBG.layer?.backgroundColor = Theme.accentDeep.cgColor
        let icon = makeSymbolView("chevron.left.forwardslash.chevron.right", size: 13, weight: .semibold, color: .white)
        iconBG.addSubview(icon)
        NSLayoutConstraint.activate([
            iconBG.widthAnchor.constraint(equalToConstant: 32),
            iconBG.heightAnchor.constraint(equalToConstant: 32),
            icon.centerXAnchor.constraint(equalTo: iconBG.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconBG.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 17),
            icon.heightAnchor.constraint(equalToConstant: 17),
        ])
        let isNative = task.opencodeSession == "native"
        let isPi = task.opencodeSession == "pi"
        let title = makeLabel(isNative ? "Native coding agent" : (isPi ? "Pi coding agent" : "OpenCode session"), font: Theme.font(13.5, .semibold), color: Theme.text)
        let shortSession = task.opencodeSession.count > 22 ? String(task.opencodeSession.prefix(22)) + "…" : task.opencodeSession
        let projectName = project.isEmpty ? "workspace" : URL(fileURLWithPath: project).lastPathComponent
        let subText: String
        if isNative {
            subText = task.worktreePath.isEmpty ? "\(projectName) · native Swift backend" : "\(projectName) · worktree · native Swift backend"
        } else if isPi {
            subText = task.worktreePath.isEmpty ? "\(projectName) · Pi CLI backend" : "\(projectName) · worktree · Pi CLI backend"
        } else {
            subText = task.worktreePath.isEmpty ? "\(projectName) · \(shortSession)" : "\(projectName) · worktree · \(shortSession)"
        }
        let sub = makeLabel(subText, font: Theme.font(11, .regular, mono: true), color: Theme.textMuted)
        sub.lineBreakMode = .byTruncatingMiddle
        let titleCol = makeVStack(spacing: 2, views: [title, sub])
        titleCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var headerViews: [NSView] = [iconBG, titleCol, spacer()]
        if task.processing {
            let plasma = RadialPlasmaView(seedString: task.id + "-oc", size: 18)
            let working = makeLabel("working", font: Theme.font(11, .semibold), color: Theme.accent)
            let live = makeHStack(spacing: 5, views: [plasma, working])
            let holder = NSView()
            holder.translatesAutoresizingMaskIntoConstraints = false
            holder.wantsLayer = true
            holder.layer?.backgroundColor = Theme.accentSoft.cgColor
            holder.layer?.cornerRadius = 11
            live.pin(to: holder, insets: NSEdgeInsets(top: 3, left: 5, bottom: 3, right: 9))
            headerViews.append(holder)
        }
        let terminalDir = task.worktreePath.isEmpty ? project : task.worktreePath
        let terminalTitle = task.worktreePath.isEmpty ? projectName : projectName + " · worktree"
        let terminalButton = ButtonView(title: "Terminal", icon: "terminal", style: .secondary) { [weak model] in
            model?.openTerminal(cwd: terminalDir, title: terminalTitle)
        }
        terminalButton.toolTip = terminalDir
        headerViews.append(terminalButton)

        let header = makeHStack(spacing: 10, views: headerViews)
        header.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)
        let line = separatorLine()
        addSubview(line)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            header.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            header.bottomAnchor.constraint(equalTo: line.topAnchor, constant: -12),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            line.heightAnchor.constraint(equalToConstant: 1),
        ])

        // Timeline body
        let body = NSStackView()
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 12
        body.translatesAutoresizingMaskIntoConstraints = false
        addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            body.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 14),
            body.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])

        var i = 0
        while i < records.count {
            let record = records[i]
            let view: NSView
            switch record.kind {
            case "user":
                view = OpenCodeUserView(text: record.text ?? "", at: record.at)
            case "text":
                var parts = [record.text ?? ""]
                var j = i + 1
                while j < records.count, records[j].kind == "text" {
                    parts.append(records[j].text ?? "")
                    j += 1
                }
                i = j - 1
                view = OpenCodeAssistantView(text: parts.joined(separator: "\n\n"))
            case "tool":
                view = OpenCodeToolCard(record: record)
            case "error":
                view = OpenCodeErrorView(message: record.text ?? "OpenCode error")
            default:
                i += 1
                continue
            }
            body.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
            i += 1
        }

        if task.processing && !isNative {
            let live = OpenCodeLiveRow(activity: task.currentActivity, seed: task.id)
            body.addArrangedSubview(live)
            live.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        } else if records.isEmpty {
            let empty = makeLabel((isNative || isPi) ? "No coding events yet." : "No OpenCode events yet.", font: Theme.font(12), color: Theme.textMuted)
            body.addArrangedSubview(empty)
        }
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class OpenCodeUserView: NSView {
    init(text: String, at: Date) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let bubble = NSView()
        bubble.translatesAutoresizingMaskIntoConstraints = false
        bubble.wantsLayer = true
        bubble.layer?.backgroundColor = Theme.accent.cgColor
        bubble.layer?.cornerRadius = 13
        bubble.layer?.cornerCurve = .continuous
        let label = makeLabel(text, font: Theme.font(13, .medium), color: .white, lines: 10, selectable: true)
        label.pin(to: bubble, insets: NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12))
        addSubview(bubble)
        NSLayoutConstraint.activate([
            bubble.trailingAnchor.constraint(equalTo: trailingAnchor),
            bubble.topAnchor.constraint(equalTo: topAnchor),
            bubble.bottomAnchor.constraint(equalTo: bottomAnchor),
            bubble.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 80),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.78),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class OpenCodeAssistantView: NSView {
    init(text: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let avatar = NSView()
        avatar.translatesAutoresizingMaskIntoConstraints = false
        avatar.wantsLayer = true
        avatar.layer?.cornerRadius = 11
        avatar.layer?.backgroundColor = Theme.accentDeep.cgColor
        let icon = makeSymbolView("sparkles", size: 10, weight: .semibold, color: .white)
        avatar.addSubview(icon)
        NSLayoutConstraint.activate([
            avatar.widthAnchor.constraint(equalToConstant: 22),
            avatar.heightAnchor.constraint(equalToConstant: 22),
            icon.centerXAnchor.constraint(equalTo: avatar.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: avatar.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 12),
            icon.heightAnchor.constraint(equalToConstant: 12),
        ])
        let body = MarkdownStack(text: text)
        let row = makeHStack(spacing: 9, alignment: .top, views: [avatar, body])
        row.pin(to: self)
        body.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -31).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class OpenCodeLiveRow: NSView {
    init(activity: String, seed: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = Theme.accentSoft.cgColor
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.borderColor = Theme.accent.withAlphaComponent(0.22).cgColor
        layer?.borderWidth = 1
        let plasma = RadialPlasmaView(seedString: seed + "-live", size: 26)
        let t1 = makeLabel("OpenCode is working", font: Theme.font(12.5, .semibold), color: Theme.accent)
        let t2 = makeLabel(activity.isEmpty ? "Thinking…" : activity, font: Theme.font(11.5), color: Theme.textSecondary)
        t2.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let col = makeVStack(spacing: 1, views: [t1, t2])
        let row = makeHStack(spacing: 10, views: [plasma, col])
        row.pin(to: self, insets: NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 12))
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class OpenCodeErrorView: NSView {
    init(message: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = Theme.dangerSoft.cgColor
        layer?.cornerRadius = 10
        layer?.borderColor = Theme.danger.withAlphaComponent(0.25).cgColor
        layer?.borderWidth = 1
        let icon = makeSymbolView("exclamationmark.triangle.fill", size: 12, weight: .semibold, color: Theme.danger)
        let label = makeLabel(message, font: Theme.font(12, .medium), color: Theme.danger, lines: 8, selectable: true)
        let row = makeHStack(spacing: 8, alignment: .top, views: [icon, label])
        row.pin(to: self, insets: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 14), icon.heightAnchor.constraint(equalToConstant: 14)])
        label.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -22).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Tool card

final class ClickableView: NSView {
    var onClick: (() -> Void)?
    init(onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

final class OpenCodeToolCard: NSView {
    private let record: OpenCodeRecord
    private let details = NSStackView()
    private let chevron = makeSymbolView("chevron.right", size: 9, weight: .semibold, color: Theme.textFaint)
    private var expanded = false

    init(record: OpenCodeRecord) {
        self.record = record
        let shellLike = ["bash", "shell", "exec", "run"].contains((record.tool ?? "").lowercased())
        let failed = ["error", "failed", "failure"].contains((record.status ?? "").lowercased())
        self.expanded = shellLike || failed
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = Theme.surfaceMuted.cgColor
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.borderColor = Theme.border.cgColor
        layer?.borderWidth = 1

        let tool = record.tool ?? "tool"
        let (label, symbol, tint) = Self.toolStyle(tool)
        let iconBG = NSView()
        iconBG.translatesAutoresizingMaskIntoConstraints = false
        iconBG.wantsLayer = true
        iconBG.layer?.cornerRadius = 7
        iconBG.layer?.backgroundColor = tint.withAlphaComponent(0.13).cgColor
        let icon = makeSymbolView(symbol, size: 11.5, weight: .semibold, color: tint)
        iconBG.addSubview(icon)
        NSLayoutConstraint.activate([
            iconBG.widthAnchor.constraint(equalToConstant: 26),
            iconBG.heightAnchor.constraint(equalToConstant: 26),
            icon.centerXAnchor.constraint(equalTo: iconBG.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconBG.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 14),
            icon.heightAnchor.constraint(equalToConstant: 14),
        ])

        let toolLabel = makeLabel(label.uppercased(), font: Theme.font(9.5, .semibold, mono: true), color: tint)
        let titleText = record.title?.isEmpty == false ? record.title! : tool
        let titleLabel = makeLabel(titleText, font: Theme.font(12.5, .semibold), color: Theme.text)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.toolTip = titleText
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let textCol = makeVStack(spacing: 2, views: [toolLabel, titleLabel])
        textCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let statusText = (record.status ?? "completed").lowercased()
        let statusTint: NSColor
        let statusBG: NSColor
        switch statusText {
        case "completed", "complete", "success", "done":
            statusTint = Theme.success; statusBG = Theme.successSoft
        case "error", "failed", "failure":
            statusTint = Theme.danger; statusBG = Theme.dangerSoft
        case "running", "pending", "in_progress":
            statusTint = Theme.accent; statusBG = Theme.accentSoft
        default:
            statusTint = Theme.textSecondary; statusBG = Theme.hover
        }
        let status = PillView(text: statusText.replacingOccurrences(of: "_", with: " "), tint: statusTint, background: statusBG, size: 10.5)

        let headerStack = makeHStack(spacing: 9, views: [iconBG, textCol, spacer(), status, chevron])
        headerStack.alignment = .centerY
        let hit = ClickableView { [weak self] in self?.toggle() }
        headerStack.pin(to: hit, insets: NSEdgeInsets(top: 9, left: 10, bottom: 9, right: 10))
        NSLayoutConstraint.activate([
            chevron.widthAnchor.constraint(equalToConstant: 8),
            chevron.heightAnchor.constraint(equalToConstant: 11),
        ])

        let outer = NSStackView()
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 0
        outer.translatesAutoresizingMaskIntoConstraints = false
        outer.addArrangedSubview(hit)
        hit.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true

        // Details
        details.orientation = .vertical
        details.alignment = .leading
        details.spacing = 8
        details.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 12, right: 12)
        details.translatesAutoresizingMaskIntoConstraints = false
        buildDetails()
        details.isHidden = !expanded
        chevron.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
        outer.addArrangedSubview(details)
        details.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true
        outer.pin(to: self)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func toggle() {
        expanded.toggle()
        details.isHidden = !expanded
        chevron.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
        needsLayout = true
        superview?.needsLayout = true
    }

    private func buildDetails() {
        let tool = (record.tool ?? "").lowercased()
        let isShell = ["bash", "shell", "sh", "exec", "run"].contains(tool)
        var inputObject: [String: Any]?
        if let raw = record.input, let data = raw.data(using: .utf8) {
            inputObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        if isShell {
            let command = (inputObject?["command"] as? String) ?? record.input ?? ""
            let description = inputObject?["description"] as? String
            if !command.isEmpty || (record.output ?? "").isEmpty == false {
                let block = OpenCodeTerminalBlock(command: command, output: stripANSI(record.output ?? ""), note: description)
                details.addArrangedSubview(block)
                block.widthAnchor.constraint(equalTo: details.widthAnchor, constant: -24).isActive = true
            }
            return
        }
        if let input = record.input, !input.isEmpty {
            details.addArrangedSubview(sectionTitle("INPUT"))
            let block = OpenCodeCodeBlock(text: String(input.prefix(6000)) + (input.count > 6000 ? "\n… (truncated)" : ""))
            details.addArrangedSubview(block)
            block.widthAnchor.constraint(equalTo: details.widthAnchor, constant: -24).isActive = true
        }
        if let output = record.output, !output.isEmpty {
            details.addArrangedSubview(sectionTitle("OUTPUT"))
            let text = stripANSI(output)
            let block = OpenCodeCodeBlock(text: String(text.prefix(6000)) + (text.count > 6000 ? "\n… (truncated)" : ""))
            details.addArrangedSubview(block)
            block.widthAnchor.constraint(equalTo: details.widthAnchor, constant: -24).isActive = true
        }
        if let diff = record.diff, !diff.isEmpty {
            details.addArrangedSubview(sectionTitle("DIFF"))
            let block = OpenCodeDiffBlock(diff: diff)
            details.addArrangedSubview(block)
            block.widthAnchor.constraint(equalTo: details.widthAnchor, constant: -24).isActive = true
        }
        if details.arrangedSubviews.isEmpty {
            let empty = makeLabel("No additional details.", font: Theme.font(11.5), color: Theme.textMuted)
            details.addArrangedSubview(empty)
        }
    }

    private func sectionTitle(_ text: String) -> NSView {
        makeLabel(text, font: Theme.font(9, .semibold, mono: true), color: Theme.textFaint)
    }

    private func stripANSI(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{001B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
    }

    private static func toolStyle(_ tool: String) -> (String, String, NSColor) {
        switch tool.lowercased() {
        case "write": return ("write", "square.and.pencil", Theme.accentDeep)
        case "edit", "patch", "multiedit", "apply_patch": return ("edit", "pencil", Theme.accent)
        case "read": return ("read", "doc.text", Theme.cyan)
        case "bash", "shell", "exec": return ("bash", "terminal", Theme.success)
        case "grep", "search": return ("grep", "magnifyingglass", Theme.warning)
        case "glob", "list", "ls", "find": return ("glob", "folder", Theme.accent)
        case "webfetch", "websearch", "web": return ("web", "globe", Theme.cyan)
        case "todowrite", "todoread", "todo": return ("todo", "checklist", Theme.accentDeep)
        case "task": return ("task", "sparkles", Theme.accentDeep)
        default: return (tool, "wrench.and.screwdriver", Theme.textSecondary)
        }
    }
}

final class OpenCodeCodeBlock: CardView {
    init(text: String) {
        super.init(radius: 8, fill: Theme.surface, border: Theme.border, shadow: false)
        let label = makeLabel(text, font: Theme.font(11, .regular, mono: true), color: Theme.text, lines: 40, selectable: true)
        label.cell?.lineBreakMode = .byCharWrapping
        label.cell?.wraps = true
        label.pin(to: self, insets: NSEdgeInsets(top: 8, left: 9, bottom: 8, right: 9))
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class OpenCodeTerminalBlock: NSView {
    init(command: String, output: String, note: String?) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = NSColor(hex: 0x0F141E).cgColor
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderColor = NSColor(hex: 0x263042).cgColor
        layer?.borderWidth = 1
        var views: [NSView] = []
        if let note, !note.isEmpty {
            views.append(makeLabel(note, font: Theme.font(10.5, .medium), color: NSColor(hex: 0x9FB0C8)))
        }
        if !command.isEmpty {
            let prompt = makeLabel("$", font: Theme.font(11.5, .bold, mono: true), color: NSColor(hex: 0x8AA7FF))
            let cmd = makeLabel(command, font: Theme.font(11.5, .medium, mono: true), color: NSColor(hex: 0xE8EEF9), lines: 20, selectable: true)
            cmd.cell?.lineBreakMode = .byCharWrapping
            let row = makeHStack(spacing: 8, alignment: .top, views: [prompt, cmd])
            cmd.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -16).isActive = true
            views.append(row)
        }
        if !output.isEmpty {
            let out = makeLabel(output, font: Theme.font(11.5, .regular, mono: true), color: NSColor(hex: 0xB7C4D8), lines: 30, selectable: true)
            out.cell?.lineBreakMode = .byCharWrapping
            views.append(out)
        }
        let stack = makeVStack(spacing: 6, views: views)
        stack.pin(to: self, insets: NSEdgeInsets(top: 9, left: 10, bottom: 9, right: 10))
        for v in views { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class OpenCodeDiffBlock: CardView {
    init(diff: String) {
        super.init(radius: 8, fill: Theme.surfaceMuted, border: Theme.border, shadow: false)
        let label = WrappingLabel(frame: .zero)
        label.isEditable = false
        label.isSelectable = true
        label.drawsBackground = false
        label.isBezeled = false
        label.maximumNumberOfLines = 0
        label.cell?.wraps = true
        label.cell?.isScrollable = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let attr = NSMutableAttributedString()
        let font = Theme.font(11, .regular, mono: true)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 2
        for line in diff.components(separatedBy: "\n") {
            var color = Theme.text
            if line.hasPrefix("+++") || line.hasPrefix("---") { color = Theme.textSecondary }
            else if line.hasPrefix("+") { color = Theme.success }
            else if line.hasPrefix("-") { color = Theme.danger }
            else if line.hasPrefix("@@") { color = Theme.accent }
            attr.append(NSAttributedString(string: line + "\n", attributes: [.font: font, .foregroundColor: color, .paragraphStyle: para]))
        }
        label.attributedStringValue = attr
        label.pin(to: self, insets: NSEdgeInsets(top: 8, left: 9, bottom: 8, right: 9))
    }
    required init?(coder: NSCoder) { fatalError() }
}
