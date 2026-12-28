import AppKit

final class ConductorScreen: NSView, RefreshableScreen, NSTextFieldDelegate {
    private let model: AppModel
    private let headerContainer = NSView()
    private let scrollView = NSScrollView()
    private let docView = FlippedView()
    private let convoStack = NSStackView()
    private let partialBanner = NSView()
    private let partialLabel = makeLabel("", font: Theme.font(13, .medium), color: Theme.text)
    private let partialHeight: NSLayoutConstraint
    private let composerWell = NSView()
    private let inputIcon = NSImageView()
    private let inputField = makeTextField(placeholder: "Type a message…", font: Theme.font(13.5))
    private let sendButton = ButtonView(title: "Send", icon: "arrow.up", style: .primary, onClick: nil)
    private var headerSig = ""
    private var convoSig = ""
    private var lastProvider = ""
    private var lastHotkey = ""

    override var isFlipped: Bool { true }

    init(model: AppModel) {
        self.model = model
        partialHeight = partialBanner.heightAnchor.constraint(equalToConstant: 0)
        partialLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.windowBg.cgColor

        headerContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerContainer)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = docView
        addSubview(scrollView)

        docView.translatesAutoresizingMaskIntoConstraints = false
        convoStack.orientation = .vertical
        convoStack.alignment = .leading
        convoStack.spacing = 14
        convoStack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(convoStack)
        NSLayoutConstraint.activate([
            docView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            docView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            docView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            convoStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 20),
            convoStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -20),
            convoStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 8),
            convoStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -16),
        ])

        // Partial transcript banner
        partialBanner.translatesAutoresizingMaskIntoConstraints = false
        partialBanner.wantsLayer = true
        partialBanner.layer?.backgroundColor = Theme.accentSoft.withAlphaComponent(0.85).cgColor
        partialBanner.layer?.cornerRadius = 11
        partialBanner.layer?.borderColor = Theme.accent.withAlphaComponent(0.22).cgColor
        partialBanner.layer?.borderWidth = 1
        partialBanner.isHidden = true
        addSubview(partialBanner)
        let waveIcon = makeSymbolView("waveform", size: 12, weight: .semibold, color: Theme.accent)
        let live = makeLabel("live transcript", font: Theme.font(10.5, .medium), color: Theme.textMuted)
        let bannerRow = makeHStack(spacing: 9, views: [waveIcon, partialLabel, spacer(), live])
        bannerRow.pin(to: partialBanner, insets: NSEdgeInsets(top: 9, left: 14, bottom: 9, right: 14))
        NSLayoutConstraint.activate([
            waveIcon.widthAnchor.constraint(equalToConstant: 14),
            waveIcon.heightAnchor.constraint(equalToConstant: 14),
        ])

        // Composer
        composerWell.translatesAutoresizingMaskIntoConstraints = false
        composerWell.wantsLayer = true
        composerWell.layer?.backgroundColor = Theme.surface.cgColor
        composerWell.layer?.cornerRadius = 11
        composerWell.layer?.cornerCurve = .continuous
        composerWell.layer?.borderColor = Theme.border.cgColor
        composerWell.layer?.borderWidth = 1
        addSubview(composerWell)
        inputIcon.image = NSImage(systemSymbolName: "text.cursor", accessibilityDescription: nil)
        inputIcon.contentTintColor = Theme.textMuted
        inputIcon.imageScaling = .scaleProportionallyUpOrDown
        inputIcon.translatesAutoresizingMaskIntoConstraints = false
        inputField.delegate = self
        inputField.target = self
        inputField.action = #selector(sendFromField)
        let inputRow = makeHStack(spacing: 9, views: [inputIcon, inputField])
        inputRow.pin(to: composerWell, insets: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
        NSLayoutConstraint.activate([
            inputIcon.widthAnchor.constraint(equalToConstant: 15),
            inputIcon.heightAnchor.constraint(equalToConstant: 15),
            inputRow.heightAnchor.constraint(equalToConstant: 20),
        ])
        sendButton.onClick = { [weak self] in self?.sendCurrent() }
        sendButton.isEnabled = false
        addSubview(sendButton)

        NSLayoutConstraint.activate([
            headerContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerContainer.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: headerContainer.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: partialBanner.topAnchor),
            partialBanner.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            partialBanner.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            partialBanner.bottomAnchor.constraint(equalTo: composerWell.topAnchor, constant: -8),
            partialHeight,
            composerWell.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            composerWell.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -10),
            composerWell.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            composerWell.heightAnchor.constraint(equalToConstant: 40),
            sendButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            sendButton.centerYAnchor.constraint(equalTo: composerWell.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Input

    func controlTextDidChange(_ obj: Notification) {
        sendButton.isEnabled = !inputField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        sendButton.invalidateIntrinsicContentSize()
        sendButton.needsLayout = true
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        composerWell.layer?.borderColor = Theme.accent.withAlphaComponent(0.55).cgColor
        composerWell.layer?.borderWidth = 1.4
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        composerWell.layer?.borderColor = Theme.border.cgColor
        composerWell.layer?.borderWidth = 1
    }

    func focusInput() {
        window?.makeFirstResponder(inputField)
    }

    @objc private func sendFromField() {
        sendCurrent()
    }

    private func sendCurrent() {
        let text = inputField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.sendConductorText(text)
        inputField.stringValue = ""
        sendButton.isEnabled = false
        sendButton.invalidateIntrinsicContentSize()
        sendButton.needsLayout = true
        window?.makeFirstResponder(nil)
    }

    // MARK: - Refresh

    func refresh() {
        let stateColor: NSColor
        let stateLabel: String
        if model.conductorDictating {
            stateColor = Theme.accent; stateLabel = "Dictating"
        } else if model.conductorSpeaking {
            stateColor = Theme.accent; stateLabel = "Speaking"
        } else {
            switch model.conductorState {
            case "listening", "ready": stateColor = Theme.success; stateLabel = model.conductorState == "listening" ? "Listening" : "Ready"
            case "thinking", "loading", "starting", "transcribing": stateColor = Theme.accent; stateLabel = labelFor(model.conductorState)
            case "paused": stateColor = Theme.warning; stateLabel = "Paused"
            case "offline": stateColor = Theme.danger; stateLabel = "Offline"
            default: stateColor = Theme.textFaint; stateLabel = model.conductorState.capitalized
            }
        }
        let subtitle: String
        if let err = model.voiceError { subtitle = err }
        else if !model.conductorStatus.isEmpty { subtitle = model.conductorStatus }
        else if model.voiceConnecting { subtitle = "connecting to the local voice helper…" }
        else if model.voiceConnected { subtitle = model.ttsReady ? "On-device speech, private to this Mac." : "Input only — TTS is unavailable." }
        else if model.config.voiceEnabled { subtitle = "Voice is enabled. Press Mic or hold \(model.hotkeyLabel.isEmpty ? "the dictation key" : model.hotkeyLabel) to start." }
        else { subtitle = "Type below, or press Mic to start the local voice helper." }

        let headerSignature = "\(stateLabel)|\(stateColor.hashValue)|\(subtitle)|\(model.config.provider)|\(model.config.model)|\(model.hotkeyLabel)|\(model.hotkeyAvailable)|\(model.conductorListening)|\(model.conductorSpeaking)|\(model.voiceConnecting)|\(model.voiceConnected)"
        if headerSignature != headerSig {
            headerSig = headerSignature
            rebuildHeader(stateLabel: stateLabel, stateColor: stateColor, subtitle: subtitle)
        }
        updatePlaceholder()
        updatePartial()

        let entriesSig = model.conductorEntries.map { "\($0.id.uuidString):\($0.actions.count)" }.joined(separator: "|")
        if entriesSig != convoSig {
            convoSig = entriesSig
            rebuildConversation()
        }
    }

    private func labelFor(_ state: String) -> String {
        switch state {
        case "thinking": return "Thinking"
        case "loading": return "Loading voice"
        case "starting": return "Starting voice"
        case "transcribing": return "Transcribing"
        default: return state.capitalized
        }
    }

    private func updatePlaceholder() {
        let p: String
        if model.conductorDictating {
            p = "Listening… release \(model.hotkeyLabel.isEmpty ? "the key" : model.hotkeyLabel) to send"
        } else if model.conductorSpeaking {
            p = "Speaking — start talking to interrupt, or type…"
        } else if model.conductorListening && model.voiceConnected {
            p = model.hotkeyLabel.isEmpty ? "Speak, or type a message…" : "Speak, hold \(model.hotkeyLabel) to dictate, or type…"
        } else {
            p = "Type a message…"
        }
        inputField.placeholderString = p
        inputIcon.image = NSImage(systemSymbolName: model.conductorDictating ? "waveform" : "text.cursor", accessibilityDescription: nil)
        inputIcon.contentTintColor = model.conductorDictating ? Theme.accent : Theme.textMuted
    }

    private func updatePartial() {
        let text = model.conductorPartial
        let show = !text.isEmpty
        if partialLabel.stringValue != text { partialLabel.stringValue = text }
        if show != !partialBanner.isHidden {
            partialBanner.isHidden = !show
            partialHeight.constant = show ? 42 : 0
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
    }

    private func rebuildHeader(stateLabel: String, stateColor: NSColor, subtitle: String) {
        clearSubviews(headerContainer)
        let title = makeLabel("Conductor", font: Theme.font(25, .semibold), color: Theme.text)

        let dot = NSView()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.layer?.backgroundColor = stateColor.cgColor
        NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 6), dot.heightAnchor.constraint(equalToConstant: 6)])
        let stateText = makeLabel(stateLabel, font: Theme.font(11.5, .semibold), color: stateColor)
        let stateRow = makeHStack(spacing: 6, views: [dot, stateText])

        let stateBG = NSView()
        stateBG.translatesAutoresizingMaskIntoConstraints = false
        stateBG.wantsLayer = true
        stateBG.layer?.cornerRadius = 11
        stateBG.layer?.backgroundColor = stateColor.withAlphaComponent(0.09).cgColor
        stateRow.pin(to: stateBG, insets: NSEdgeInsets(top: 4, left: 9, bottom: 4, right: 9))

        let titleRow = makeHStack(spacing: 9, views: [title, stateBG])
        let subtitleLabel = makeLabel(subtitle, font: Theme.font(12.5), color: Theme.textMuted)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let left = makeVStack(spacing: 4, views: [titleRow, subtitleLabel])

        let providerPill = PillView(text: "\(model.config.provider) / \(model.config.model)",
                                    icon: "cpu", tint: Theme.textSecondary, background: Theme.hover)
        let hotkeyPill: PillView
        if model.hotkeyLabel.isEmpty {
            hotkeyPill = PillView(text: "Dictation key off", icon: "keyboard", tint: Theme.textMuted, background: Theme.hover)
        } else {
            hotkeyPill = PillView(text: "Hold \(model.hotkeyLabel) to dictate", icon: "hand.tap",
                                  tint: model.hotkeyAvailable ? Theme.accent : Theme.danger,
                                  background: model.hotkeyAvailable ? Theme.accentSoft : Theme.dangerSoft)
        }
        let pills = makeHStack(spacing: 8, views: [providerPill, hotkeyPill])

        let mic = ButtonView(title: model.conductorListening ? "Mute" : "Mic",
                             icon: model.conductorListening ? "mic.fill" : "mic.slash.fill",
                             style: model.conductorListening ? .soft : .secondary) { [weak model] in
            model?.toggleMicrophone()
        }
        mic.toolTip = "Toggle microphone (v)"
        let stop = IconButtonView(symbol: "stop.fill",
                                  tint: model.conductorSpeaking ? Theme.danger : Theme.textMuted,
                                  active: model.conductorSpeaking, help: "Stop speaking (s)") { [weak model] in model?.stopSpeaking() }
        let reconnect = IconButtonView(symbol: "arrow.clockwise", help: "Restart voice helper (r)") { [weak model] in
            model?.reconnectVoice()
        }
        let controls = makeHStack(spacing: 6, views: [mic, stop, reconnect])

        let right = makeHStack(spacing: 14, views: [pills, controls])
        right.setContentHuggingPriority(.required, for: .horizontal)

        let row = makeHStack(spacing: 12, views: [left, spacer(), right])
        row.translatesAutoresizingMaskIntoConstraints = false
        headerContainer.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 20),
            row.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -20),
            row.topAnchor.constraint(equalTo: headerContainer.topAnchor, constant: 18),
            row.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: -12),
        ])
    }

    private func rebuildConversation() {
        clearSubviews(convoStack)
        let hasConversation = model.conductorEntries.contains { $0.kind != .system }
        if !hasConversation {
            let welcome = makeWelcomeCard()
            convoStack.addArrangedSubview(welcome)
            welcome.widthAnchor.constraint(equalTo: convoStack.widthAnchor).isActive = true
        }
        for entry in model.conductorEntries {
            let view: NSView
            switch entry.kind {
            case .system: view = makeSystemEntry(entry)
            case .user: view = makeUserEntry(entry)
            case .assistant: view = makeAssistantEntry(entry)
            }
            convoStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: convoStack.widthAnchor).isActive = true
        }
        DispatchQueue.main.async { [weak self] in self?.scrollToBottom() }
    }

    private func makeWelcomeCard() -> NSView {
        let card = CardView(radius: 16, fill: Theme.surface.withAlphaComponent(0.8), border: Theme.border, shadow: true)
        let plasma = RadialPlasmaView(seedString: "conductor-welcome", size: 86)
        let title = makeLabel("Talk to Trout", font: Theme.font(17, .semibold), color: Theme.text, alignment: .center)
        let msg = makeLabel("Ask about your tasks, create one, check what an agent is doing, or approve a set of changes — by voice or text.",
                            font: Theme.font(12.5), color: Theme.textSecondary, lines: 3, alignment: .center)
        let chips = makeHStack(spacing: 8, views: [
            PillView(text: "What's on my plate today?", icon: "list.bullet", tint: Theme.textSecondary, background: Theme.hover),
            PillView(text: "Create a task", icon: "plus.circle", tint: Theme.textSecondary, background: Theme.hover),
            PillView(text: "Approve pending changes", icon: "checkmark.circle", tint: Theme.textSecondary, background: Theme.hover),
        ])
        let stack = makeVStack(spacing: 12, alignment: .centerX, views: [plasma, title, msg, chips])
        stack.pin(to: card, insets: NSEdgeInsets(top: 30, left: 20, bottom: 30, right: 20))
        msg.widthAnchor.constraint(lessThanOrEqualToConstant: 430).isActive = true
        return card
    }

    private func makeSystemEntry(_ entry: ConductorEntry) -> NSView {
        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.wantsLayer = true
        box.layer?.backgroundColor = Theme.hover.withAlphaComponent(0.7).cgColor
        box.layer?.cornerRadius = 10
        let icon = makeSymbolView("info.circle", size: 11, weight: .medium, color: Theme.textMuted)
        let label = makeLabel(entry.text, font: Theme.font(12), color: Theme.textMuted, lines: 8, selectable: true)
        let row = makeHStack(spacing: 7, alignment: .top, views: [icon, label])
        row.pin(to: box, insets: NSEdgeInsets(top: 9, left: 12, bottom: 9, right: 12))
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 13),
            icon.heightAnchor.constraint(equalToConstant: 13),
        ])
        return box
    }

    private func makeUserEntry(_ entry: ConductorEntry) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let bubble = NSView()
        bubble.translatesAutoresizingMaskIntoConstraints = false
        bubble.wantsLayer = true
        bubble.layer?.backgroundColor = Theme.accent.cgColor
        bubble.layer?.cornerRadius = 14
        bubble.layer?.cornerCurve = .continuous
        bubble.layer?.shadowColor = Theme.accent.cgColor
        bubble.layer?.shadowOpacity = 0.18
        bubble.layer?.shadowRadius = 6
        bubble.layer?.shadowOffset = CGSize(width: 0, height: -2)
        let label = makeLabel(entry.text, font: Theme.font(13.5, .medium), color: .white, lines: 12, selectable: true)
        label.pin(to: bubble, insets: NSEdgeInsets(top: 9, left: 13, bottom: 9, right: 13))
        let time = makeLabel(TextUtil.relativeTime(entry.at), font: Theme.font(10.5), color: Theme.textFaint, alignment: .right)
        row.addSubview(bubble)
        row.addSubview(time)
        time.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bubble.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            bubble.topAnchor.constraint(equalTo: row.topAnchor),
            bubble.leadingAnchor.constraint(greaterThanOrEqualTo: row.leadingAnchor, constant: 100),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor, multiplier: 0.72),
            time.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -3),
            time.topAnchor.constraint(equalTo: bubble.bottomAnchor, constant: 4),
            time.bottomAnchor.constraint(equalTo: row.bottomAnchor),
        ])
        return row
    }

    private func makeAssistantEntry(_ entry: ConductorEntry) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let avatar = NSView()
        avatar.translatesAutoresizingMaskIntoConstraints = false
        avatar.wantsLayer = true
        avatar.layer?.cornerRadius = 13
        avatar.layer?.backgroundColor = Theme.accentDeep.cgColor
        let avatarIcon = makeSymbolView("water.waves", size: 10.5, weight: .semibold, color: .white)
        avatar.addSubview(avatarIcon)
        NSLayoutConstraint.activate([
            avatar.widthAnchor.constraint(equalToConstant: 26),
            avatar.heightAnchor.constraint(equalToConstant: 26),
            avatarIcon.centerXAnchor.constraint(equalTo: avatar.centerXAnchor),
            avatarIcon.centerYAnchor.constraint(equalTo: avatar.centerYAnchor),
            avatarIcon.widthAnchor.constraint(equalToConstant: 14),
            avatarIcon.heightAnchor.constraint(equalToConstant: 14),
        ])

        let card = CardView(radius: 14, fill: Theme.surface, border: Theme.border, shadow: true)
        let name = makeLabel("Trout", font: Theme.font(11.5, .semibold), color: Theme.accentDeep)
        var nameViews: [NSView] = [name]
        if !entry.via.isEmpty {
            nameViews.append(PillView(text: entry.via, tint: Theme.accentDeep,
                                      background: Theme.accentSoft.withAlphaComponent(0.75), size: 10))
        }
        let nameRow = makeHStack(spacing: 6, views: nameViews)
        let body = makeLabel(entry.text, font: Theme.font(13.5), color: Theme.text, lines: 20, selectable: true)
        var cardViews: [NSView] = [nameRow, body]
        if !entry.actions.isEmpty {
            let actionRow = NSStackView()
            actionRow.orientation = .horizontal
            actionRow.spacing = 6
            actionRow.alignment = .centerY
            actionRow.translatesAutoresizingMaskIntoConstraints = false
            for action in entry.actions {
                actionRow.addArrangedSubview(PillView(text: action, icon: "checkmark",
                                                      tint: Theme.accent, background: Theme.accentSoft, size: 10.5))
            }
            cardViews.append(actionRow)
        }
        cardViews.append(makeLabel(TextUtil.relativeTime(entry.at), font: Theme.font(10.5), color: Theme.textFaint))
        let stack = makeVStack(spacing: 5, views: cardViews)
        stack.pin(to: card, insets: NSEdgeInsets(top: 13, left: 13, bottom: 13, right: 13))
        body.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        row.addSubview(avatar)
        row.addSubview(card)
        NSLayoutConstraint.activate([
            avatar.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            avatar.topAnchor.constraint(equalTo: row.topAnchor),
            card.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 10),
            card.topAnchor.constraint(equalTo: row.topAnchor),
            card.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            card.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -46),
        ])
        return row
    }

    private func scrollToBottom() {
        layoutSubtreeIfNeeded()
        docView.layoutSubtreeIfNeeded()
        let y = max(0, docView.bounds.height - scrollView.contentView.bounds.height)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}
