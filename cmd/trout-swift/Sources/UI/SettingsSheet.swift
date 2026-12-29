import AppKit

final class SettingsContentView: FlippedView {
    let model: AppModel
    let onClose: () -> Void
    let cfg: Config

    let daemonMode = NSSegmentedControl(labels: ["Nightly", "Responsive", "Instant"], trackingMode: .selectOne, target: nil, action: nil)
    let nightlyField = makeTextField(placeholder: "23:00", font: Theme.font(12.5, mono: true))
    let workDirField = makeTextField(placeholder: "~/.task-agent/projects", font: Theme.font(12, mono: true))
    let localURLField = makeTextField(placeholder: "http://localhost:11434", font: Theme.font(12, mono: true))
    let appearanceControl = NSSegmentedControl(labels: ["System", "Light", "Dark"], trackingMode: .selectOne, target: nil, action: nil)
    let providerPopup = NSPopUpButton()
    let modelField = makeTextField(placeholder: "Model name", font: Theme.font(12, mono: true))
    let apiKeyField = NSSecureTextField()
    let emailModePopup = NSPopUpButton()
    let emailProviderPopup = NSPopUpButton()
    let fromField = makeTextField(placeholder: "you@example.com", font: Theme.font(12, mono: true))
    let gmailClientField = makeTextField(placeholder: "Google OAuth client ID", font: Theme.font(11.5, mono: true))
    let gmailSecretField = NSSecureTextField()
    let gmailPoll = NSButton(checkboxWithTitle: "Poll inbox for new email tasks", target: nil, action: nil)
    let smtpHostField = makeTextField(placeholder: "smtp.example.com", font: Theme.font(12, mono: true))
    let smtpPortField = makeTextField(placeholder: "587", font: Theme.font(12, mono: true))
    let smtpUserField = makeTextField(placeholder: "SMTP username", font: Theme.font(12, mono: true))
    let smtpPasswordField = NSSecureTextField()
    let voiceEnabled = NSButton(checkboxWithTitle: "Enable the local voice helper", target: nil, action: nil)
    let voiceBackend = NSSegmentedControl(labels: ["Kokoro", "PocketTTS"], trackingMode: .selectOne, target: nil, action: nil)
    let voiceNameField = makeTextField(placeholder: "am_puck", font: Theme.font(12, mono: true))
    let hotkeyField = makeTextField(placeholder: "f8", font: Theme.font(12, mono: true))
    let hotkeyRecordButton = ButtonView(title: "Record", icon: "keyboard", style: .ghost)
    private var hotkeyMonitor: Any?
    let voiceBinaryField = makeTextField(placeholder: "auto-detect", font: Theme.font(11.5, mono: true))
    let voiceSocketField = makeTextField(placeholder: "~/.task-agent/voice.sock", font: Theme.font(11.5, mono: true))
    let codingBackendPopup = NSPopUpButton()
    let codingModelField = makeTextField(placeholder: "Laguna-XS-2.1-4bit", font: Theme.font(11.5, mono: true))
    let codingURLField = makeTextField(placeholder: "http://127.0.0.1:8083/v1", font: Theme.font(11.5, mono: true))
    let codingKeyField = makeTextField(placeholder: "inferrax", font: Theme.font(11.5, mono: true))
    let codingContextField = makeTextField(placeholder: "22000", font: Theme.font(11.5, mono: true))
    let opencodeBinaryField = makeTextField(placeholder: "auto-detect (opencode on PATH)", font: Theme.font(11.5, mono: true))
    let opencodeModelField = makeTextField(placeholder: "opencode default (e.g. ollama-cloud/deepseek-v4.1-flash)", font: Theme.font(11.5, mono: true))
    let piBinaryField = makeTextField(placeholder: "auto-detect (PATH / login shell)", font: Theme.font(11.5, mono: true))
    let piModelField = makeTextField(placeholder: "Pi default (e.g. provider/model:high)", font: Theme.font(11.5, mono: true))
    let piArgsField = makeTextField(placeholder: "optional extra flags, e.g. -e ./extension.ts", font: Theme.font(11.5, mono: true))
    let worktreeEnabled = NSButton(checkboxWithTitle: "Sandbox coding in a git worktree (with MXC when available)", target: nil, action: nil)
    let mxcBinaryField = makeTextField(placeholder: "auto-detect (mxc-exec-mac)", font: Theme.font(11.5, mono: true))
    let escalationEnabled = NSButton(checkboxWithTitle: "Escalate to this tier when the primary model is stuck or fails", target: nil, action: nil)
    let escalationModelField = makeTextField(placeholder: "Escalation model name", font: Theme.font(11.5, mono: true))
    let escalationURLField = makeTextField(placeholder: "OpenAI-compatible URL", font: Theme.font(11.5, mono: true))
    let escalationKeyField = makeTextField(placeholder: "API key", font: Theme.font(11.5, mono: true))
    let deepseekEnabled = NSButton(checkboxWithTitle: "Final fallback: query this model for solutions", target: nil, action: nil)
    let deepseekModelField = makeTextField(placeholder: "deepseek-v4.1-flash", font: Theme.font(11.5, mono: true))
    let deepseekURLField = makeTextField(placeholder: "https://ollama.com/v1", font: Theme.font(11.5, mono: true))
    let deepseekKeyField = NSSecureTextField()

    init(model: AppModel, onClose: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
        self.cfg = model.config
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.surface.cgColor

        providerPopup.addItems(withTitles: providerNames.map { $0.capitalized })
        providerPopup.font = Theme.font(12.5)
        providerPopup.target = self
        providerPopup.action = #selector(providerChanged)

        emailModePopup.addItems(withTitles: EmailMode.allCases.map { $0.label })
        emailModePopup.font = Theme.font(12.5)
        emailProviderPopup.addItems(withTitles: ["SMTP", "Gmail"])
        emailProviderPopup.font = Theme.font(12.5)
        for c in [daemonMode, voiceBackend, appearanceControl] {
            c.segmentStyle = .rounded
            c.controlSize = .regular
        }
        daemonMode.selectedSegment = DaemonMode.allCases.firstIndex(of: cfg.daemonMode) ?? 0
        appearanceControl.selectedSegment = ["system": 0, "light": 1, "dark": 2][cfg.appearance] ?? 0
        voiceBackend.selectedSegment = cfg.voiceBackend == "pocket" ? 1 : 0

        nightlyField.stringValue = cfg.nightlyTime
        workDirField.stringValue = cfg.workDir
        localURLField.stringValue = cfg.localURL
        providerPopup.selectItem(at: providerNames.firstIndex(of: cfg.provider) ?? 0)
        modelField.stringValue = cfg.model
        apiKeyField.stringValue = cfg.apiKey
        emailModePopup.selectItem(at: EmailMode.allCases.firstIndex(of: cfg.emailMode) ?? 0)
        emailProviderPopup.selectItem(at: cfg.emailProvider == "gmail" ? 1 : 0)
        fromField.stringValue = cfg.fromAddr
        gmailClientField.stringValue = cfg.gmailClientID
        gmailSecretField.stringValue = cfg.gmailClientSecret
        gmailPoll.state = cfg.gmailPollEnabled ? .on : .off
        smtpHostField.stringValue = cfg.smtpHost
        smtpPortField.stringValue = "\(cfg.smtpPort)"
        smtpUserField.stringValue = cfg.smtpUser
        smtpPasswordField.stringValue = cfg.smtpPassword
        voiceEnabled.state = cfg.voiceEnabled ? .on : .off
        voiceNameField.stringValue = cfg.voiceName
        hotkeyField.stringValue = cfg.voiceHotkey
        hotkeyRecordButton.onClick = { [weak self] in self?.toggleHotkeyRecording() }
        voiceBinaryField.stringValue = cfg.voiceBinary
        voiceSocketField.stringValue = cfg.voiceSocket
        codingBackendPopup.addItems(withTitles: ["Native (Swift)", "OpenCode CLI", "Pi CLI"])
        codingBackendPopup.font = Theme.font(12.5)
        switch cfg.codingBackend {
        case "opencode": codingBackendPopup.selectItem(at: 1)
        case "pi": codingBackendPopup.selectItem(at: 2)
        default: codingBackendPopup.selectItem(at: 0)
        }
        codingModelField.stringValue = cfg.codingModel
        codingURLField.stringValue = cfg.codingURL
        codingKeyField.stringValue = cfg.codingAPIKey
        codingContextField.stringValue = "\(cfg.codingContextTokens)"
        opencodeBinaryField.stringValue = cfg.opencodeBinary
        opencodeModelField.stringValue = cfg.opencodeModel
        piBinaryField.stringValue = cfg.piBinary
        piModelField.stringValue = cfg.piModel
        piArgsField.stringValue = cfg.piArgs
        worktreeEnabled.state = cfg.worktreeEnabled ? .on : .off
        mxcBinaryField.stringValue = cfg.mxcBinary
        escalationEnabled.state = cfg.escalationEnabled ? .on : .off
        escalationModelField.stringValue = cfg.escalationModel
        escalationURLField.stringValue = cfg.escalationURL
        escalationKeyField.stringValue = cfg.escalationAPIKey
        deepseekEnabled.state = cfg.deepseekEnabled ? .on : .off
        deepseekModelField.stringValue = cfg.deepseekModel
        deepseekURLField.stringValue = cfg.deepseekURL
        deepseekKeyField.stringValue = cfg.deepseekAPIKey
        deepseekKeyField.placeholderString = "OLLAMA_API_KEY / DEEPSEEK_API_KEY fallback"
        deepseekKeyField.translatesAutoresizingMaskIntoConstraints = false
        deepseekKeyField.font = Theme.font(11.5, mono: true)
        deepseekKeyField.textColor = Theme.text
        deepseekKeyField.isBordered = false
        deepseekKeyField.drawsBackground = false
        deepseekKeyField.focusRingType = .none
        apiKeyField.placeholderString = "Provider API key"
        gmailSecretField.placeholderString = "Google OAuth client secret"
        smtpPasswordField.placeholderString = "SMTP password"
        for c in [apiKeyField, gmailSecretField, smtpPasswordField] {
            c.translatesAutoresizingMaskIntoConstraints = false
            c.font = Theme.font(12, mono: true)
            c.textColor = Theme.text
            c.isBordered = false
            c.drawsBackground = false
            c.focusRingType = .none
        }

        // Header
        let title = makeLabel("Settings", font: Theme.font(20, .semibold), color: Theme.text)
        let sub = makeLabel("Stored in ~/.task-agent/config.json, shared with the original Trout build.",
                            font: Theme.font(11.5), color: Theme.textMuted)
        let closeX = IconButtonView(symbol: "xmark", help: "Close", onClick: onClose)
        let header = makeHStack(spacing: 10, views: [makeVStack(spacing: 2, views: [title, sub]), spacer(), closeX])

        // Scroll body
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc
        let cards = [generalCard(), providerCard(), modelChainCard(), codingCard(), emailCard(), voiceCard()]
        let bodyStack = makeVStack(spacing: 16, views: cards)
        for card in cards { card.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true }
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(bodyStack)
        NSLayoutConstraint.activate([
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            bodyStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 20),
            bodyStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -20),
            bodyStack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 12),
            bodyStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -20),
        ])

        // Footer
        let footer = FlippedView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.wantsLayer = true
        footer.layer?.backgroundColor = Theme.surfaceMuted.cgColor
        let footLine = separatorLine()
        footer.addSubview(footLine)
        let cancel = ButtonView(title: "Cancel", style: .secondary, onClick: onClose)
        let save = ButtonView(title: "Save settings", icon: "checkmark", style: .primary) { [weak self] in self?.save() }
        let footRow = makeHStack(spacing: 10, views: [spacer(), cancel, save])
        footRow.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(footRow)
        NSLayoutConstraint.activate([
            footLine.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            footLine.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            footLine.topAnchor.constraint(equalTo: footer.topAnchor),
            footLine.heightAnchor.constraint(equalToConstant: 1),
            footRow.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -20),
            footRow.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            footer.heightAnchor.constraint(equalToConstant: 58),
        ])

        for sub in [header, scroll, footer] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            addSubview(sub)
        }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            header.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // header needs a bit of bottom breathing room
        header.setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let monitor = hotkeyMonitor { NSEvent.removeMonitor(monitor) }
    }

    private func toggleHotkeyRecording() {
        if hotkeyMonitor != nil {
            stopHotkeyRecording()
            return
        }
        hotkeyRecordButton.setTitle("Press keys…")
        hotkeyField.placeholderString = "Press shortcut (Esc cancels)"
        hotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.keyCode == 53, mods.isEmpty {
                self.stopHotkeyRecording()
                return nil
            }
            if let spec = HotkeySpec.configString(for: event) {
                self.hotkeyField.stringValue = spec
                self.stopHotkeyRecording()
                return nil
            }
            NSSound.beep()
            return nil
        }
    }

    private func stopHotkeyRecording() {
        if let monitor = hotkeyMonitor {
            NSEvent.removeMonitor(monitor)
            hotkeyMonitor = nil
        }
        hotkeyRecordButton.setTitle("Record")
        hotkeyField.placeholderString = "f8"
    }

    @objc private func providerChanged() {
        let provider = providerNames[max(0, providerPopup.indexOfSelectedItem)]
        if let def = defaultModels[provider] { modelField.stringValue = def }
    }

    // MARK: - Cards

    private func card(_ title: String, _ subtitle: String, rows: [NSView]) -> NSView {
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

    private func row(_ label: String, _ control: NSView, extra: NSView? = nil) -> NSView {
        let l = makeLabel(label, font: Theme.font(12, .medium), color: Theme.textSecondary)
        l.widthAnchor.constraint(equalToConstant: 120).isActive = true
        var views: [NSView] = [l, control]
        if let extra { views.append(extra) }
        let fixedWidth = control.constraints.contains { $0.firstAttribute == .width && $0.isActive }
        let flexibleField = (control is FieldWell) && !fixedWidth
        if !flexibleField { views.append(spacer()) }
        let stack = makeHStack(spacing: 10, views: views)
        stack.alignment = .centerY
        return stack
    }

    private func well(_ field: NSTextField, width: CGFloat? = nil) -> FieldWell {
        let w = FieldWell(field: field)
        if let width { w.widthAnchor.constraint(equalToConstant: width).isActive = true }
        return w
    }

    private func generalCard() -> NSView {
        card("General", "Controls the built-in scheduler and window appearance. Theme changes apply when you save.", rows: [
            row("Appearance", appearanceControl),
            row("Mode", daemonMode),
            row("Run at", well(nightlyField, width: 110), extra: makeLabel("Only used in nightly mode", font: Theme.font(11), color: Theme.textMuted)),
            row("Work dir", well(workDirField)),
            row("Local URL", well(localURLField)),
        ])
    }

    private func providerCard() -> NSView {
        card("Conductor / primary model", "Used first by the conductor and for task classification/agents. The rest of the model chain is configured below.", rows: [
            row("Provider", providerPopup),
            row("Model", well(modelField)),
            row("API key", well(apiKeyField)),
        ])
    }

    private func emailCard() -> NSView {
        card("Email", "Email tasks always produce a reviewable draft. Gmail reuses ~/.task-agent/oauth_token.json.", rows: [
            row("Mode", emailModePopup),
            row("Provider", emailProviderPopup),
            row("From address", well(fromField)),
            row("Gmail client", well(gmailClientField)),
            row("Gmail secret", well(gmailSecretField)),
            row("Gmail polling", gmailPoll),
            row("SMTP host", well(smtpHostField)),
            row("SMTP port", well(smtpPortField, width: 90), extra: makeLabel("465 = TLS, otherwise STARTTLS", font: Theme.font(11), color: Theme.textMuted)),
            row("SMTP user", well(smtpUserField)),
            row("SMTP password", well(smtpPasswordField)),
        ])
    }

    private func modelChainCard() -> NSView {
        var stages: [String] = []
        let primary = cfg.model.trimmingCharacters(in: .whitespaces)
        stages.append(primary.isEmpty ? "primary" : primary)
        if cfg.escalationEnabled {
            let m = cfg.escalationModel.trimmingCharacters(in: .whitespaces)
            if !m.isEmpty { stages.append(m) }
        }
        if cfg.deepseekEnabled {
            let m = cfg.deepseekModel.trimmingCharacters(in: .whitespaces)
            if !m.isEmpty { stages.append(m) }
        }
        let chainLine = stages.joined(separator: "  →  ")
        let chainLabel = makeLabel(chainLine, font: Theme.font(11.5, .semibold, mono: true),
                                   color: Theme.textSecondary, lines: 2)
        let schemaRow = makeHStack(spacing: 7, views: [
            makeSymbolView("checkmark.shield.fill", size: 11, weight: .semibold, color: Theme.success),
            makeLabel("Rigid schema always enforced: trout.stage.v1 + trout.handoff.v1 (strict JSON, validated, one repair then automatic escalation).",
                      font: Theme.font(11.5, .medium), color: Theme.textSecondary, lines: 3),
        ])
        return card("Model chain",
                    "Tiers are tried in order: the primary model above, then the escalation tier, then the final fallback. Each stage is skipped when disabled, and failures, invalid schema, or structured handoffs advance to the next stage.", rows: [
            row("Chain", chainLabel),
            row("Escalation", escalationEnabled),
            row("Model", well(escalationModelField)),
            row("OpenAI URL", well(escalationURLField)),
            row("API key", well(escalationKeyField)),
            row("Final fallback", deepseekEnabled),
            row("Model", well(deepseekModelField)),
            row("OpenAI URL", well(deepseekURLField)),
            row("API key", well(deepseekKeyField)),
            schemaRow,
        ])
    }

    private func codingCard() -> NSView {
        card("Coding agent · native Swift backend + worktree", "The native backend runs a single built-in agent in Swift with glob, ripgrep/grep, ranged read, exact edit, write, and bounded shell tools — no Node or background daemon. OpenCode CLI and Pi CLI are selectable fallbacks. Pi runs with project trust so its extensions, skills, prompt templates, custom slash commands, and AGENTS.md resources are available; with worktrees enabled, changes are reviewed, applied, or discarded from the task header.", rows: [
            row("Backend", codingBackendPopup),
            row("Native model", well(codingModelField)),
            row("Native URL", well(codingURLField)),
            row("Native API key", well(codingKeyField)),
            row("Context budget", well(codingContextField, width: 110), extra: makeLabel("Tokens before auto-compaction", font: Theme.font(11), color: Theme.textMuted)),
            row("Worktree sandbox", worktreeEnabled),
            row("opencode binary", well(opencodeBinaryField)),
            row("OpenCode model", well(opencodeModelField)),
            row("Pi binary", well(piBinaryField)),
            row("Pi model", well(piModelField)),
            row("Pi extra args", well(piArgsField)),
            row("MXC binary", well(mxcBinaryField)),
        ])
    }

    private func voiceCard() -> NSView {
        card("Voice conductor", "Audio runs on-device through the trout-voice sidecar. In this Swift app the dictation animation fills the bottom of the window instead of a floating pill.", rows: [
            row("Enabled", voiceEnabled),
            row("TTS backend", voiceBackend),
            row("Voice name", well(voiceNameField, width: 180)),
            row("Dictation key", well(hotkeyField, width: 160), extra: makeHStack(spacing: 6, views: [
                hotkeyRecordButton,
                makeLabel("Click Record and press keys, or type e.g. f8 / ctrl+alt+space / off", font: Theme.font(11), color: Theme.textMuted),
            ])),
            row("Helper binary", well(voiceBinaryField)),
            row("Socket path", well(voiceSocketField)),
        ])
    }

    // MARK: - Save

    private func save() {
        stopHotkeyRecording()
        var new = cfg
        new.daemonMode = DaemonMode.allCases[max(0, min(DaemonMode.allCases.count - 1, daemonMode.selectedSegment))]
        new.nightlyTime = nightlyField.stringValue.trimmingCharacters(in: .whitespaces)
        new.workDir = workDirField.stringValue.trimmingCharacters(in: .whitespaces)
        new.localURL = localURLField.stringValue.trimmingCharacters(in: .whitespaces)
        new.appearance = ["system", "light", "dark"][max(0, min(2, appearanceControl.selectedSegment))]
        new.provider = providerNames[max(0, min(providerNames.count - 1, providerPopup.indexOfSelectedItem))]
        new.model = modelField.stringValue.trimmingCharacters(in: .whitespaces)
        new.apiKey = apiKeyField.stringValue
        new.emailMode = EmailMode.allCases[max(0, min(EmailMode.allCases.count - 1, emailModePopup.indexOfSelectedItem))]
        new.emailProvider = emailProviderPopup.indexOfSelectedItem == 1 ? "gmail" : "smtp"
        new.fromAddr = fromField.stringValue.trimmingCharacters(in: .whitespaces)
        new.gmailClientID = gmailClientField.stringValue.trimmingCharacters(in: .whitespaces)
        new.gmailClientSecret = gmailSecretField.stringValue
        new.gmailPollEnabled = gmailPoll.state == .on
        new.smtpHost = smtpHostField.stringValue.trimmingCharacters(in: .whitespaces)
        new.smtpPort = Int(smtpPortField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 587
        new.smtpUser = smtpUserField.stringValue.trimmingCharacters(in: .whitespaces)
        new.smtpPassword = smtpPasswordField.stringValue
        new.voiceEnabled = voiceEnabled.state == .on
        new.voiceBackend = voiceBackend.selectedSegment == 1 ? "pocket" : "kokoro"
        new.voiceName = voiceNameField.stringValue.trimmingCharacters(in: .whitespaces)
        if new.voiceName.isEmpty { new.voiceName = new.voiceBackend == "kokoro" ? "am_puck" : "alba" }
        let hk = hotkeyField.stringValue.trimmingCharacters(in: .whitespaces)
        new.voiceHotkey = hk.isEmpty ? defaultDictationHotkey : hk
        new.voiceBinary = voiceBinaryField.stringValue.trimmingCharacters(in: .whitespaces)
        new.voiceSocket = voiceSocketField.stringValue.trimmingCharacters(in: .whitespaces)
        switch codingBackendPopup.indexOfSelectedItem {
        case 1: new.codingBackend = "opencode"
        case 2: new.codingBackend = "pi"
        default: new.codingBackend = "native"
        }
        new.codingModel = codingModelField.stringValue.trimmingCharacters(in: .whitespaces)
        if new.codingModel.isEmpty { new.codingModel = "Laguna-XS-2.1-4bit" }
        new.codingURL = codingURLField.stringValue.trimmingCharacters(in: .whitespaces)
        if new.codingURL.isEmpty { new.codingURL = "http://127.0.0.1:8083/v1" }
        new.codingAPIKey = codingKeyField.stringValue.trimmingCharacters(in: .whitespaces)
        if new.codingAPIKey.isEmpty { new.codingAPIKey = "inferrax" }
        new.codingContextTokens = max(2000, min(Int(codingContextField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 22000, 120000))
        new.opencodeBinary = opencodeBinaryField.stringValue.trimmingCharacters(in: .whitespaces)
        new.opencodeModel = opencodeModelField.stringValue.trimmingCharacters(in: .whitespaces)
        new.piBinary = piBinaryField.stringValue.trimmingCharacters(in: .whitespaces)
        new.piModel = piModelField.stringValue.trimmingCharacters(in: .whitespaces)
        new.piArgs = piArgsField.stringValue.trimmingCharacters(in: .whitespaces)
        new.worktreeEnabled = worktreeEnabled.state == .on
        new.mxcBinary = mxcBinaryField.stringValue.trimmingCharacters(in: .whitespaces)
        new.escalationEnabled = escalationEnabled.state == .on
        new.escalationModel = escalationModelField.stringValue.trimmingCharacters(in: .whitespaces)
        new.escalationURL = escalationURLField.stringValue.trimmingCharacters(in: .whitespaces)
        new.escalationAPIKey = escalationKeyField.stringValue.trimmingCharacters(in: .whitespaces)
        new.deepseekEnabled = deepseekEnabled.state == .on
        new.deepseekModel = deepseekModelField.stringValue.trimmingCharacters(in: .whitespaces)
        new.deepseekURL = deepseekURLField.stringValue.trimmingCharacters(in: .whitespaces)
        new.deepseekAPIKey = deepseekKeyField.stringValue.trimmingCharacters(in: .whitespaces)
        model.saveConfig(new)
        onClose()
    }
}

@MainActor
enum SettingsSheet {
    static func makeWindow(model: AppModel, onClose: @escaping () -> Void) -> NSWindow {
        let content = SettingsContentView(model: model, onClose: onClose)
        return makeSheetWindow(title: "Settings", size: NSSize(width: 760, height: 640), content: content)
    }
}
