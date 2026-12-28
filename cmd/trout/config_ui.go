package main

import (
	"fmt"
	"strconv"
	"strings"

	"github.com/charmbracelet/bubbles/textinput"
	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
)

type cfgField int

const (
	cfgDaemonMode cfgField = iota
	cfgNightlyTime
	cfgProvider
	cfgModel
	cfgAPIKey
	cfgWorkDir
	cfgLocalURL
	// email section
	cfgEmailMode
	cfgEmailProvider
	cfgFromAddr
	// gmail fields
	cfgGmailClientID
	cfgGmailClientSecret
	cfgGmailAuthBtn
	cfgGmailPollEnabled
	// smtp fields
	cfgSMTPHost
	cfgSMTPPort
	cfgSMTPUser
	cfgSMTPPass
	// notifications
	cfgNotifyWebhookURL
	cfgNotifyWebhookFormat
	// voice conductor
	cfgVoiceEnabled
	cfgVoiceBackend
	cfgVoiceName
	cfgVoiceBinary
	cfgVoiceSocket
	cfgVoiceHotkey
	// daemon button
	cfgDaemonBtn
	cfgFieldCount
)

type configModel struct {
	store         *Store
	cfg           *Config
	cursor        cfgField
	editing       bool
	input         textinput.Model
	daemonRunning bool
	daemonPID     int
	statusMsg     string
	width, height int
	returnTo      listModel
}

func newConfigModel(store *Store, cfg *Config, w, h int) configModel {
	ti := textinput.New()
	ti.CharLimit = 256
	styleTextInput(&ti)
	running, pid := isDaemonRunning()
	return configModel{
		store:         store,
		cfg:           cfg,
		input:         ti,
		daemonRunning: running,
		daemonPID:     pid,
		width:         w,
		height:        h,
	}
}

func (m configModel) Init() tea.Cmd { return nil }

func (m configModel) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := msg.(type) {
	case tea.WindowSizeMsg:
		m.width = msg.Width
		m.height = msg.Height
	case oauthDoneMsg:
		if msg.err != nil {
			m.statusMsg = "Auth failed: " + msg.err.Error()
		} else {
			m.statusMsg = "Gmail authenticated!"
			if msg.email != "" {
				m.cfg.FromAddr = msg.email
				_ = saveConfig(m.cfg)
			}
		}
		return m, nil
	case tea.KeyMsg:
		if m.editing {
			return m.updateEdit(msg)
		}
		return m.updateNav(msg)
	}
	if m.editing {
		var cmd tea.Cmd
		m.input, cmd = m.input.Update(msg)
		return m, cmd
	}
	return m, nil
}

func (m configModel) updateNav(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	max := int(cfgFieldCount) - 1
	switch msg.String() {
	case "esc", "q":
		lm := m.returnTo.restored(m.store, m.width, m.height)
		return lm, tea.Batch(storeTick(false), lm.enterTabCmd())
	case "ctrl+c":
		return m, tea.Quit
	case "up", "k":
		m.cursor--
		if m.cursor < 0 {
			m.cursor = cfgField(max)
		}
		m = m.skipHidden(-1)
	case "down", "j", "tab":
		m.cursor++
		if int(m.cursor) > max {
			m.cursor = 0
		}
		m = m.skipHidden(1)
	case "enter", " ":
		return m.activate()
	case "left", "right", "h", "l":
		fwd := msg.String() == "right" || msg.String() == "l"
		switch m.cursor {
		case cfgDaemonMode:
			if fwd {
				if m.cfg.DaemonMode == DaemonModeResponsive {
					m.cfg.DaemonMode = DaemonModeNightly
				} else if m.cfg.DaemonMode == DaemonModeNightly {
					m.cfg.DaemonMode = DaemonModeInstant
				} else {
					m.cfg.DaemonMode = DaemonModeResponsive
				}
			} else {
				if m.cfg.DaemonMode == DaemonModeResponsive {
					m.cfg.DaemonMode = DaemonModeInstant
				} else if m.cfg.DaemonMode == DaemonModeInstant {
					m.cfg.DaemonMode = DaemonModeNightly
				} else {
					m.cfg.DaemonMode = DaemonModeResponsive
				}
			}
			_ = saveConfig(m.cfg)
		case cfgProvider:
			m.cfg.Provider = cycleProvider(m.cfg.Provider, fwd)
			m.cfg.Model = defaultModels[m.cfg.Provider]
			_ = saveConfig(m.cfg)
		case cfgEmailMode:
			m.cfg.EmailMode = cycleEmailMode(m.cfg.EmailMode, fwd)
			_ = saveConfig(m.cfg)
		case cfgEmailProvider:
			m.cfg.EmailProvider = cycleEmailProvider(m.cfg.EmailProvider, fwd)
			_ = saveConfig(m.cfg)
			m = m.skipHidden(1)
		case cfgGmailPollEnabled:
			m.cfg.GmailPollEnabled = !m.cfg.GmailPollEnabled
			_ = saveConfig(m.cfg)
		case cfgNotifyWebhookFormat:
			m.cfg.NotifyWebhookFormat = cycleWebhookFormat(m.cfg.NotifyWebhookFormat, fwd)
			_ = saveConfig(m.cfg)
		case cfgVoiceEnabled:
			m.cfg.VoiceEnabled = !m.cfg.VoiceEnabled
			_ = saveConfig(m.cfg)
		case cfgVoiceBackend:
			m.cfg.VoiceBackend = cycleVoiceBackend(m.cfg.VoiceBackend, fwd)
			m.cfg.VoiceName = defaultVoiceName(m.cfg.VoiceBackend)
			_ = saveConfig(m.cfg)
		}
	}
	return m, nil
}

// skipHidden advances the cursor past fields that are hidden based on current config.
func (m configModel) skipHidden(dir int) configModel {
	max := int(cfgFieldCount) - 1
	for {
		var skip bool
		switch m.cursor {
		case cfgLocalURL:
			skip = m.cfg.Provider != "local"
		case cfgGmailClientID, cfgGmailClientSecret, cfgGmailAuthBtn, cfgGmailPollEnabled:
			skip = m.cfg.EmailProvider != "gmail"
		case cfgSMTPHost, cfgSMTPPort, cfgSMTPUser, cfgSMTPPass:
			skip = m.cfg.EmailProvider != "smtp"
		}
		if !skip {
			break
		}
		m.cursor = cfgField(int(m.cursor) + dir)
		if int(m.cursor) > max {
			m.cursor = 0
		}
		if m.cursor < 0 {
			m.cursor = cfgField(max)
		}
	}
	return m
}

func (m configModel) activate() (tea.Model, tea.Cmd) {
	switch m.cursor {
	case cfgDaemonMode:
		if m.cfg.DaemonMode == DaemonModeNightly {
			m.cfg.DaemonMode = DaemonModeResponsive
		} else {
			m.cfg.DaemonMode = DaemonModeNightly
		}
		_ = saveConfig(m.cfg)
	case cfgProvider:
		m.cfg.Provider = cycleProvider(m.cfg.Provider, true)
		m.cfg.Model = defaultModels[m.cfg.Provider]
		_ = saveConfig(m.cfg)
	case cfgEmailMode:
		m.cfg.EmailMode = cycleEmailMode(m.cfg.EmailMode, true)
		_ = saveConfig(m.cfg)
	case cfgEmailProvider:
		m.cfg.EmailProvider = cycleEmailProvider(m.cfg.EmailProvider, true)
		_ = saveConfig(m.cfg)
	case cfgGmailPollEnabled:
		m.cfg.GmailPollEnabled = !m.cfg.GmailPollEnabled
		_ = saveConfig(m.cfg)
	case cfgNotifyWebhookFormat:
		m.cfg.NotifyWebhookFormat = cycleWebhookFormat(m.cfg.NotifyWebhookFormat, true)
		_ = saveConfig(m.cfg)
	case cfgVoiceEnabled:
		m.cfg.VoiceEnabled = !m.cfg.VoiceEnabled
		_ = saveConfig(m.cfg)
	case cfgVoiceBackend:
		m.cfg.VoiceBackend = cycleVoiceBackend(m.cfg.VoiceBackend, true)
		m.cfg.VoiceName = defaultVoiceName(m.cfg.VoiceBackend)
		_ = saveConfig(m.cfg)
	case cfgGmailAuthBtn:
		if m.cfg.GmailClientID == "" || m.cfg.GmailClientSecret == "" {
			m.statusMsg = "Set Client ID and Client Secret first."
			return m, nil
		}
		m.statusMsg = "Opening browser for Gmail sign-in…"
		return m, startOAuthFlowCmd(m.cfg.GmailClientID, m.cfg.GmailClientSecret)
	case cfgDaemonBtn:
		if m.daemonRunning {
			if err := stopDaemon(); err != nil {
				m.statusMsg = "stop failed: " + err.Error()
			} else {
				m.statusMsg = "Daemon stopped."
				m.daemonRunning, m.daemonPID = false, 0
			}
		} else {
			if err := startDaemon(); err != nil {
				m.statusMsg = "start failed: " + err.Error()
			} else {
				m.daemonRunning, m.daemonPID = isDaemonRunning()
				m.statusMsg = fmt.Sprintf("Daemon started (pid %d).", m.daemonPID)
			}
		}
	default:
		m.editing = true
		m.input.SetValue(m.textFieldValue())
		m.input.SetCursor(len(m.input.Value()))
		m.input.Focus()
		return m, textinput.Blink
	}
	return m, nil
}

func (m configModel) updateEdit(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch msg.String() {
	case "esc":
		m.editing = false
		m.input.Blur()
		return m, nil
	case "enter":
		m.applyEdit(m.input.Value())
		_ = saveConfig(m.cfg)
		m.editing = false
		m.input.Blur()
		return m, nil
	case "ctrl+c":
		return m, tea.Quit
	}
	var cmd tea.Cmd
	m.input, cmd = m.input.Update(msg)
	return m, cmd
}

func (m *configModel) textFieldValue() string {
	switch m.cursor {
	case cfgNightlyTime:
		return m.cfg.NightlyTime
	case cfgModel:
		return m.cfg.Model
	case cfgAPIKey:
		return m.cfg.APIKey
	case cfgWorkDir:
		return m.cfg.WorkDir
	case cfgLocalURL:
		return m.cfg.LocalURL
	case cfgFromAddr:
		return m.cfg.FromAddr
	case cfgGmailClientID:
		return m.cfg.GmailClientID
	case cfgGmailClientSecret:
		return m.cfg.GmailClientSecret
	case cfgSMTPHost:
		return m.cfg.SMTPHost
	case cfgSMTPPort:
		if m.cfg.SMTPPort == 0 {
			return ""
		}
		return strconv.Itoa(m.cfg.SMTPPort)
	case cfgSMTPUser:
		return m.cfg.SMTPUser
	case cfgSMTPPass:
		return m.cfg.SMTPPassword
	case cfgNotifyWebhookURL:
		return m.cfg.NotifyWebhookURL
	case cfgVoiceBinary:
		return m.cfg.VoiceBinary
	case cfgVoiceSocket:
		return m.cfg.VoiceSocket
	case cfgVoiceName:
		return m.cfg.VoiceName
	case cfgVoiceHotkey:
		return m.cfg.VoiceHotkey
	}
	return ""
}

func (m *configModel) applyEdit(val string) {
	switch m.cursor {
	case cfgNightlyTime:
		m.cfg.NightlyTime = val
	case cfgModel:
		m.cfg.Model = val
	case cfgAPIKey:
		m.cfg.APIKey = val
	case cfgWorkDir:
		m.cfg.WorkDir = val
	case cfgLocalURL:
		m.cfg.LocalURL = val
	case cfgFromAddr:
		m.cfg.FromAddr = val
	case cfgGmailClientID:
		m.cfg.GmailClientID = val
	case cfgGmailClientSecret:
		m.cfg.GmailClientSecret = val
	case cfgSMTPHost:
		m.cfg.SMTPHost = val
	case cfgSMTPPort:
		if p, err := strconv.Atoi(val); err == nil {
			m.cfg.SMTPPort = p
		}
	case cfgSMTPUser:
		m.cfg.SMTPUser = val
	case cfgSMTPPass:
		m.cfg.SMTPPassword = val
	case cfgNotifyWebhookURL:
		m.cfg.NotifyWebhookURL = val
	case cfgVoiceBinary:
		m.cfg.VoiceBinary = val
	case cfgVoiceSocket:
		m.cfg.VoiceSocket = val
	case cfgVoiceName:
		m.cfg.VoiceName = val
	case cfgVoiceHotkey:
		m.cfg.VoiceHotkey = strings.TrimSpace(val)
	}
}

func cycleVoiceBackend(current string, forward bool) string {
	if forward {
		if current == "pocket" {
			return "kokoro"
		}
		return "pocket"
	}
	if current == "kokoro" {
		return "pocket"
	}
	return "kokoro"
}

func cycleProvider(current string, forward bool) string {
	for i, p := range providers {
		if p == current {
			if forward {
				return providers[(i+1)%len(providers)]
			}
			return providers[(i+len(providers)-1)%len(providers)]
		}
	}
	return providers[0]
}

func cycleEmailProvider(current string, forward bool) string {
	opts := []string{"smtp", "gmail"}
	for i, v := range opts {
		if v == current {
			if forward {
				return opts[(i+1)%len(opts)]
			}
			return opts[(i+len(opts)-1)%len(opts)]
		}
	}
	return "smtp"
}

func (m configModel) View() string {
	width, height := screenWidth(m.width), screenHeight(m.height)
	rows, index := m.buildRows()

	// Keep the focused field in view; the settings list is taller than most
	// terminals once every section is expanded.
	visible := max(1, height-5) // chrome, heading, and its blank line
	if m.statusMsg != "" {
		visible = max(1, visible-2)
	}
	scroll := 0
	if line, ok := index[m.cursor]; ok && line >= visible {
		scroll = line - visible + 1
	}
	scroll = min(scroll, max(0, len(rows)-visible))
	end := min(len(rows), scroll+visible)

	heading := styleTitle.Render("Settings")
	if scroll > 0 || end < len(rows) {
		heading += "  " + styleMuted.Render(fmt.Sprintf("%d–%d of %d", scroll+1, end, len(rows)))
	}
	body := heading + "\n\n" + strings.Join(rows[scroll:end], "\n")
	if m.statusMsg != "" {
		body += "\n\n" + styleSuccess.Render("✓ "+m.statusMsg)
	}

	right := "daemon off"
	if m.daemonRunning {
		right = fmt.Sprintf("daemon pid %d", m.daemonPID)
	}
	return renderScreen(width, height, "Config", right, paddedBody(body), []keyHint{
		{key: "↑↓", label: "navigate"},
		{key: "enter", label: "select/edit"},
		{key: "←→", label: "cycle"},
		{key: "esc", label: "back"},
	})
}

func (m configModel) buildRows() ([]string, map[cfgField]int) {
	lbl := func(s string) string {
		return lipgloss.NewStyle().Foreground(colorSubtext).Width(18).Render(s)
	}
	tog := func(val string) string {
		return styleMuted.Render("‹ ") + styleValuePill.Render(val) + styleMuted.Render(" ›")
	}
	tv := func(val string) string {
		if val == "" {
			return styleMuted.Render("(not set)")
		}
		return lipgloss.NewStyle().Foreground(colorText).Render(val)
	}
	auto := func(val string) string {
		if val == "" {
			return styleMuted.Render("auto")
		}
		return lipgloss.NewStyle().Foreground(colorText).Render(val)
	}

	type row struct {
		field cfgField
		label string
		value string
	}

	var lines []string
	index := map[cfgField]int{}
	add := func(line string) {
		lines = append(lines, line)
	}
	addRow := func(field cfgField, line string) {
		index[field] = len(lines)
		lines = append(lines, line)
	}
	section := func(title string) {
		lines = append(lines, "")
		lines = append(lines, "  "+styleSectionTitle.Render(strings.ToUpper(title)))
		lines = append(lines, "  "+styleBorderRule.Render(strings.Repeat("─", max(2, 34-len(title)))))
	}

	// Core settings
	coreRows := []row{
		{cfgDaemonMode, "Daemon mode", tog(string(m.cfg.DaemonMode))},
		{cfgNightlyTime, "Run at", tv(m.cfg.NightlyTime)},
		{cfgProvider, "Provider", tog(m.cfg.Provider)},
		{cfgModel, "Model", tv(m.cfg.Model)},
		{cfgAPIKey, "API key", tv(maskKey(m.cfg.APIKey))},
		{cfgWorkDir, "Work dir", tv(m.cfg.WorkDir)},
	}
	for _, r := range coreRows {
		addRow(r.field, m.renderRow(r.field, r.label, r.value, lbl))
	}
	if m.cfg.Provider == "local" {
		val := tv(m.cfg.LocalURL)
		if m.editing && m.cursor == cfgLocalURL {
			val = m.input.View()
		}
		addRow(cfgLocalURL, m.renderRowRaw(cfgLocalURL, "Local URL", val, lbl))
	}

	// Email section
	section("Email")
	addRow(cfgEmailMode, m.renderRow(cfgEmailMode, "Email mode", tog(emailModeLabel(m.cfg.EmailMode)), lbl))
	addRow(cfgEmailProvider, m.renderRow(cfgEmailProvider, "Provider", tog(m.cfg.EmailProvider), lbl))
	addRow(cfgFromAddr, m.renderRow(cfgFromAddr, "From address", tv(m.cfg.FromAddr), lbl))

	if m.cfg.EmailProvider == "gmail" {
		section("Gmail OAuth")
		addRow(cfgGmailClientID, m.renderRow(cfgGmailClientID, "Client ID", tv(maskKey(m.cfg.GmailClientID)), lbl))
		addRow(cfgGmailClientSecret, m.renderRow(cfgGmailClientSecret, "Client secret", tv(maskKey(m.cfg.GmailClientSecret)), lbl))

		pollVal := "off"
		if m.cfg.GmailPollEnabled {
			pollVal = "on"
		}
		addRow(cfgGmailPollEnabled, m.renderRow(cfgGmailPollEnabled, "Inbox polling", tog(pollVal), lbl))

		// Auth button row
		authStatus := styleMuted.Render("not authenticated")
		if isOAuthAuthenticated() {
			authStatus = lipgloss.NewStyle().Foreground(colorDone).Render("✓ authenticated")
		}
		btnLabel := styleButton.Render("Authenticate Gmail")
		addRow(cfgGmailAuthBtn, m.renderRowRaw(cfgGmailAuthBtn, "Sign in", authStatus+"  "+btnLabel, lbl))
	} else {
		section("SMTP")
		smtpRows := []row{
			{cfgSMTPHost, "SMTP host", tv(m.cfg.SMTPHost)},
			{cfgSMTPPort, "SMTP port", tv(strconv.Itoa(m.cfg.SMTPPort))},
			{cfgSMTPUser, "SMTP user", tv(m.cfg.SMTPUser)},
			{cfgSMTPPass, "SMTP password", tv(maskKey(m.cfg.SMTPPassword))},
		}
		for _, r := range smtpRows {
			addRow(r.field, m.renderRow(r.field, r.label, r.value, lbl))
		}
	}

	// Notifications section
	section("Notifications")
	addRow(cfgNotifyWebhookURL, m.renderRow(cfgNotifyWebhookURL, "Webhook URL", tv(m.cfg.NotifyWebhookURL), lbl))
	addRow(cfgNotifyWebhookFormat, m.renderRow(cfgNotifyWebhookFormat, "Webhook format", tog(m.cfg.NotifyWebhookFormat), lbl))

	// Voice conductor section
	section("Voice conductor")
	voiceOn := "off"
	if m.cfg.VoiceEnabled {
		voiceOn = "on"
	}
	addRow(cfgVoiceEnabled, m.renderRow(cfgVoiceEnabled, "Voice", tog(voiceOn), lbl))
	addRow(cfgVoiceBackend, m.renderRow(cfgVoiceBackend, "TTS backend", tog(m.cfg.VoiceBackend), lbl))
	addRow(cfgVoiceName, m.renderRow(cfgVoiceName, "Voice name", tv(m.cfg.VoiceName), lbl))
	addRow(cfgVoiceBinary, m.renderRow(cfgVoiceBinary, "Helper binary", auto(m.cfg.VoiceBinary), lbl))
	addRow(cfgVoiceSocket, m.renderRow(cfgVoiceSocket, "Socket", auto(m.cfg.VoiceSocket), lbl))
	addRow(cfgVoiceHotkey, m.renderRow(cfgVoiceHotkey, "Dictation key", tv(m.cfg.VoiceHotkey), lbl))

	// Daemon button
	add("")
	statusStr, btnStr := m.daemonStatusRow()
	addRow(cfgDaemonBtn, m.renderRowRaw(cfgDaemonBtn, "Daemon", statusStr+"  "+btnStr, lbl))
	return lines, index
}

func (m configModel) renderRow(field cfgField, label, value string, lbl func(string) string) string {
	val := value
	if m.editing && m.cursor == field {
		val = m.input.View()
	}
	return m.renderRowRaw(field, label, val, lbl)
}

func (m configModel) renderRowRaw(field cfgField, label, val string, lbl func(string) string) string {
	if m.cursor == field && !m.editing {
		shown := styleTaskTitleSelected.Render(label)
		gap := max(0, 18-lipgloss.Width(shown))
		inner := " " + shown + strings.Repeat(" ", gap) + val
		return styleSelectedBar.Render("▌") + styleSelectedRow.Render(inner)
	}
	return "  " + lbl(label) + val
}

func (m configModel) daemonStatusRow() (status, btn string) {
	if m.daemonRunning {
		status = styleUnreadDot.Render("● ") +
			lipgloss.NewStyle().Foreground(colorDone).Render(fmt.Sprintf("running (pid %d)", m.daemonPID))
		btn = styleButtonDanger.Render("Stop")
	} else {
		status = styleMuted.Render("○ stopped")
		btn = styleButton.Render("Start")
	}
	return
}

func maskKey(k string) string {
	if k == "" {
		return ""
	}
	if len(k) <= 8 {
		return strings.Repeat("*", len(k))
	}
	return k[:4] + strings.Repeat("*", len(k)-8) + k[len(k)-4:]
}
