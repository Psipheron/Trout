package main

import (
	"fmt"
	"strings"
	"time"

	"github.com/charmbracelet/bubbles/textinput"
	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"

	"task-agent/internal/conductor"
)

type conductorEntryKind int

const (
	conductorUser conductorEntryKind = iota
	conductorAssistant
	conductorSystem
)

type conductorEntry struct {
	kind    conductorEntryKind
	text    string
	actions []string
	at      time.Time
}

// conductorTab is the voice-first conversation view. It is stored behind a
// pointer on listModel so switching tabs does not drop the socket, dialogue, or
// an in-flight turn.
type conductorTab struct {
	input        textinput.Model
	inputFocused bool
	entries      []conductorEntry
	conversation *conductor.Conversation

	client *conductor.Client
	cfg    *Config
	socket string
	err    string

	state        string
	status       string
	partial      string
	level        float64
	listening    bool
	micReady     bool
	speaking     bool
	speakReplies bool
	ttsReady     bool
	running      bool
	connecting   bool
	turn         int

	width, height int
	autoStart     bool
	forceVoice    bool
	ticking       bool
	helperBackend string
	helperHotkey  string

	// Global-hotkey dictation. While dictating, the sidecar owns the
	// microphone and Trout must not pause the tab out from under it.
	dictating       bool
	listeningBefore bool
	hotkeyLabel     string
	hotkeyWarned    bool
	restartHelper   bool
}

func newConductorTab(autoStart bool) *conductorTab {
	input := textinput.New()
	input.Placeholder = "Type a message…"
	input.CharLimit = 2000
	return &conductorTab{
		input:        input,
		conversation: conductor.NewConversation(16),
		state:        "text only",
		autoStart:    autoStart,
		entries: []conductorEntry{{
			kind: conductorSystem,
			text: "Talk to Trout here. Press v or r to start the local voice helper, or i to type. " +
				"Ask about tasks, create one, check the calendar, or approve a pending change.",
			at: time.Now(),
		}},
	}
}

func (c *conductorTab) live() bool    { return c.client != nil && c.state != "offline" }
func (c *conductorTab) voiceOn() bool { return c.listening && c.live() }

// conductorTickMsg keeps the Conductor screen alive while the helper loads
// models or listens silently. Without it the TUI only repaints on socket
// events, key presses, or the 5 s store tick, which looks frozen.
type conductorTickMsg time.Time

func (c *conductorTab) tickCmd() tea.Cmd {
	if c == nil || c.ticking {
		return nil
	}
	c.ticking = true
	return tea.Tick(200*time.Millisecond, func(t time.Time) tea.Msg { return conductorTickMsg(t) })
}

func conductorSocket(cfg *Config) string {
	if cfg != nil && strings.TrimSpace(cfg.VoiceSocket) != "" {
		return conductor.ExpandPath(cfg.VoiceSocket)
	}
	return conductor.DefaultSocketPath()
}

func voiceAutoStart(cfg *Config) bool {
	return cfg != nil && cfg.VoiceEnabled
}

// effectiveHotkey is the shortcut passed to the helper. The sidecar has the
// same default, so an older config without the field keeps working.
func effectiveHotkey(cfg *Config) string {
	if cfg != nil {
		if h := strings.TrimSpace(cfg.VoiceHotkey); h != "" {
			return h
		}
	}
	return defaultDictationHotkey
}

// dictationDisplay returns the pretty shortcut the helper registered, or ""
// until it has told us. The raw spec ("ctrl+alt+space") is too wide for the UI.
func (c *conductorTab) dictationDisplay() string {
	if c == nil {
		return ""
	}
	return c.hotkeyLabel
}

// ensureCmd connects to the sidecar, spawning it when allowed. force is used by
// the r key so a text-only conductor can still reach the helper even when the
// config toggle is off. When restartHelper is set the warm daemon is shut down
// first, because backend, voice, and hotkey are all fixed at process start.
func (c *conductorTab) ensureCmd(cfg *Config, force bool) tea.Cmd {
	if c == nil {
		return nil
	}
	restartRequested := c.restartHelper
	c.restartHelper = false
	if c.connecting || (c.client != nil && !force) {
		return nil
	}
	if cfg == nil {
		cfg = defaultConfig()
	}
	if !force && !voiceAutoStart(cfg) && !c.autoStart {
		c.state = "text only"
		c.status = "voice disabled — c config enables it"
		return nil
	}
	if force {
		c.forceVoice = true
	}
	if c.client != nil && force {
		_ = c.client.Close()
		c.client = nil
	}
	backend := strings.TrimSpace(cfg.VoiceBackend)
	if backend == "" {
		backend = "kokoro"
	}
	voice := strings.TrimSpace(cfg.VoiceName)
	if voice == "" {
		voice = defaultVoiceName(backend)
	}
	hotkey := effectiveHotkey(cfg)
	restart := needsHelperRestart(force, restartRequested, c.helperBackend, backend)
	c.helperBackend = ""
	c.helperHotkey = ""
	c.cfg = cfg
	c.socket = conductorSocket(cfg)
	c.connecting = true
	c.err = ""
	c.state = "starting"
	c.status = "starting local voice helper…"
	c.listening = false
	c.micReady = false
	c.ttsReady = false
	c.speakReplies = false
	c.speaking = false
	socket, binary := c.socket, conductor.ExpandPath(cfg.VoiceBinary)
	return func() tea.Msg {
		client, err := conductor.EnsureDaemonWithOptions(conductor.LaunchOptions{
			SocketPath: socket,
			BinaryPath: binary,
			Backend:    backend,
			Voice:      voice,
			Hotkey:     hotkey,
			Timeout:    10 * time.Second,
			Restart:    restart,
		})
		return conductorConnectedMsg{client: client, err: err, backend: backend}
	}
}

// needsHelperRestart decides whether the warm helper must be stopped before
// reconnecting. An explicit request (the r key or a changed hotkey) always
// restarts; otherwise only a changed TTS backend does, because backend, voice,
// and shortcut are all fixed when the process starts.
func needsHelperRestart(force, requested bool, helperBackend, backend string) bool {
	if requested {
		return true
	}
	return force && helperBackend != "" && helperBackend != backend
}

func waitConductorEventCmd(client *conductor.Client) tea.Cmd {
	return func() tea.Msg {
		ev, ok := <-client.Events()
		if !ok {
			return conductorEventMsg{client: client, event: conductor.Event{Type: conductor.EventError, Message: "voice helper disconnected"}}
		}
		return conductorEventMsg{client: client, event: ev}
	}
}

func (c *conductorTab) handleConnected(msg conductorConnectedMsg) tea.Cmd {
	c.connecting = false
	if msg.err != nil {
		c.err = msg.err.Error()
		c.state = "offline"
		c.status = "voice helper unavailable"
		c.client = nil
		c.entries = append(c.entries, conductorEntry{
			kind: conductorSystem,
			text: "Voice is unavailable: " + c.err + "\nYou can still type. Press r to retry, or c to check the voice settings.",
			at:   time.Now(),
		})
		return nil
	}
	c.client = msg.client
	client := c.client
	c.helperBackend = msg.backend
	c.err = ""
	c.state = "loading"
	c.status = "voice helper connected; loading models…"
	c.listening = true
	c.micReady = false
	c.ttsReady = false
	c.speakReplies = false
	_ = client.SetListening(true)
	return tea.Batch(waitConductorEventCmd(client), func() tea.Msg {
		if err := client.Ping(); err != nil {
			return conductorEventMsg{client: client, event: conductor.Event{Type: conductor.EventError, Message: err.Error()}}
		}
		return nil
	})
}

func (c *conductorTab) handleEvent(from *conductor.Client, ev conductor.Event) tea.Cmd {
	if from != nil && c.client != from {
		// A late event from a socket that was replaced by reconnect. Ignoring
		// it prevents an old "disconnected" message from closing the new one.
		return nil
	}
	var cmds []tea.Cmd
	switch ev.Type {
	case conductor.EventReady:
		if ev.Backend != "" {
			c.helperBackend = ev.Backend
			if c.cfg != nil && c.cfg.VoiceBackend != "" && c.cfg.VoiceBackend != ev.Backend {
				// The warm helper was started with the other TTS backend.
				// Restart it with the configured one instead of silently
				// speaking through the wrong engine.
				cfg := *c.cfg
				return c.ensureCmd(&cfg, true)
			}
		}
		c.state = "listening"
		if ev.State != "" {
			c.state = ev.State
		}
		c.status = ev.Message
		switch ev.State {
		case "input-only":
			// Parakeet is listening but PocketTTS failed to load.
			c.listening = true
			c.micReady = true
			c.ttsReady = false
		case "ready":
			// TTS is ready but microphone capture failed.
			c.listening = false
			c.micReady = false
			c.ttsReady = true
		case "paused":
			// Capture is available but intentionally paused until Trout asks
			// for it, usually right after this snapshot on connect.
			c.listening = false
			c.micReady = true
			c.ttsReady = true
		default:
			c.listening = true
			c.micReady = true
			c.ttsReady = true
		}
		c.speakReplies = c.ttsReady
	case conductor.EventStatus:
		c.state = ev.State
		c.status = ev.Message
		if ev.State == "listening" && c.micReady {
			c.listening = true
		}
		if ev.State == "paused" || ev.State == "muted" || ev.State == "offline" {
			c.listening = false
		}
	case conductor.EventLevel:
		c.level = ev.RMS
	case conductor.EventPartial:
		c.partial = strings.TrimSpace(ev.Text)
		if c.speaking || c.running {
			c.bargeIn()
		}
	case conductor.EventEOU:
		text := strings.TrimSpace(ev.Text)
		c.partial = ""
		c.level = 0
		if text == "" {
			break
		}
		if c.speaking || c.running {
			c.bargeIn()
		}
		c.entries = append(c.entries, conductorEntry{kind: conductorUser, text: text, at: time.Now()})
		c.conversation.Add("user", text)
		c.turn++
		c.running = true
		c.state = "thinking"
		c.status = "thinking…"
		cfg := c.cfg
		if fresh, err := loadConfig(); err == nil {
			cfg = fresh
			c.cfg = fresh
		}
		if cfg == nil {
			cfg = defaultConfig()
		}
		store, err := loadStore()
		if err != nil {
			store = &Store{}
		}
		cmds = append(cmds, runConductorTurnCmd(cfg, store, c.conversation.Messages(), c.turn))
	case conductor.EventDictate:
		switch ev.State {
		case "recording":
			// A fresh dictation interrupts whatever the conductor was saying or
			// still generating. The answer is spoken, so this is barge-in.
			if c.speaking || c.running {
				c.bargeIn()
			}
			c.dictating = true
			c.listeningBefore = c.listening
			c.partial = ""
			c.level = 0
			c.status = ""
			c.state = "dictating"
			c.listening = true
			c.speakReplies = c.ttsReady
		case "processing":
			c.dictating = false
			c.level = 0
			c.state = "thinking"
			c.status = "transcribing…"
		default: // idle: the hotkey was pressed twice without any speech
			c.dictating = false
			c.level = 0
			c.listening = c.listeningBefore
			c.status = ""
			switch {
			case c.listening && c.live():
				c.state = "listening"
			case c.micReady:
				c.state = "ready"
			case c.live():
				c.state = "ready"
			default:
				c.state = "text only"
			}
		}
	case conductor.EventHotkey:
		if ev.Text != "" {
			c.helperHotkey = ev.Text
		}
		if strings.EqualFold(ev.Text, "off") {
			// The helper was started with the shortcut disabled.
			c.hotkeyLabel = ""
		} else if ev.Message != "" {
			c.hotkeyLabel = ev.Message
		}
		if ev.State == "unavailable" && !c.hotkeyWarned {
			c.hotkeyWarned = true
			c.entries = append(c.entries, conductorEntry{
				kind: conductorSystem,
				text: "The dictation shortcut is unavailable: " + ev.Message +
					". Pick another under c → Dictation key.",
				at: time.Now(),
			})
		}
	case conductor.EventSpoken:
		c.speaking = false
		c.level = 0
		// When the microphone is paused the helper does not send a
		// "listening" status afterwards, so the view must leave "speaking"
		// itself.
		if !c.dictating && c.state == "speaking" {
			switch {
			case c.listening && c.micReady:
				c.state = "listening"
			case c.micReady:
				c.state = "ready"
			case c.live():
				c.state = "ready"
			default:
				c.state = "text only"
			}
		}
	case conductor.EventError:
		c.err = ev.Message
		c.state = "offline"
		c.status = "voice helper disconnected"
		c.listening = false
		c.micReady = false
		c.ttsReady = false
		c.speakReplies = false
		c.speaking = false
		c.dictating = false
		if c.client != nil {
			_ = c.client.Close()
			c.client = nil
		}
		c.entries = append(c.entries, conductorEntry{
			kind: conductorSystem,
			text: "Voice stopped: " + ev.Message + "\nPress r to reconnect.",
			at:   time.Now(),
		})
		return nil
	}
	if c.client != nil {
		cmds = append(cmds, waitConductorEventCmd(c.client))
	}
	return tea.Batch(cmds...)
}

func (c *conductorTab) bargeIn() {
	c.turn++ // discard a reply that was still being generated
	c.running = false
	c.speaking = false
	c.level = 0
	c.status = ""
	switch {
	case c.micReady:
		c.state = "listening"
	case c.live():
		c.state = "ready"
	default:
		c.state = "text only"
	}
	if c.client != nil {
		_ = c.client.Stop()
	}
}

func (c *conductorTab) handleReply(msg conductorReplyMsg) tea.Cmd {
	if msg.turn != c.turn {
		return nil
	}
	c.running = false
	if msg.err != nil {
		c.status = ""
		if c.live() {
			if c.micReady {
				c.state = "listening"
			} else {
				c.state = "ready"
			}
		} else {
			c.state = "text only"
		}
		c.entries = append(c.entries, conductorEntry{
			kind: conductorSystem,
			text: "Conductor error: " + msg.err.Error(),
			at:   time.Now(),
		})
		return nil
	}
	reply := strings.TrimSpace(msg.text)
	if reply == "" {
		reply = "I didn't get a response."
	}
	c.entries = append(c.entries, conductorEntry{
		kind:    conductorAssistant,
		text:    reply,
		actions: msg.actions,
		at:      time.Now(),
	})
	c.status = ""
	switch {
	case c.speakReplies:
		c.state = "speaking"
	case c.micReady:
		c.state = "listening"
	case c.live():
		c.state = "ready"
	default:
		c.state = "text only"
	}
	spoken := conductor.Speakable(reply)
	if spoken == "" {
		spoken = reply
	}
	c.conversation.Add("assistant", spoken)

	if c.client == nil || !c.speakReplies {
		return nil
	}
	// Keep normal replies as one utterance so PocketTTS has the whole
	// sentence for prosody. Chunking at commas resets intonation and is the
	// main reason a short reply can sound choppy or robotic. Only very long
	// replies are split, and then at sentence boundaries.
	chunks := []string{spoken}
	if len(spoken) > 400 {
		chunks = conductor.SpeechChunks(spoken, 24)
	}
	if len(chunks) == 0 {
		return nil
	}
	c.speaking = true
	client := c.client
	voice := ""
	if c.cfg != nil {
		voice = strings.TrimSpace(c.cfg.VoiceName)
	}
	return func() tea.Msg {
		for _, chunk := range chunks {
			var err error
			if voice != "" {
				err = client.SpeakWithVoice(chunk, voice)
			} else {
				err = client.Speak(chunk)
			}
			if err != nil {
				_ = client.EndSpeech()
				return conductorSpeakMsg{err: err}
			}
		}
		if err := client.EndSpeech(); err != nil {
			return conductorSpeakMsg{err: err}
		}
		return conductorSpeakMsg{chunks: len(chunks)}
	}
}

func (c *conductorTab) handleSpeakResult(msg conductorSpeakMsg) {
	if msg.err != nil {
		c.speaking = false
		c.err = msg.err.Error()
		c.entries = append(c.entries, conductorEntry{
			kind: conductorSystem,
			text: "Could not speak the reply: " + msg.err.Error(),
			at:   time.Now(),
		})
	}
}

// canSpeakFinishNotice reports whether a queued completion notice can be read
// now. Notices wait while the conductor is thinking or already talking, and
// while the voice helper is missing, so nothing is silently dropped.
func (c *conductorTab) canSpeakFinishNotice() bool {
	return c != nil && c.live() && c.ttsReady && !c.running && !c.speaking
}

// speakFinishNotices drains the completion queue into one short utterance.
// It does not require the Conductor tab to be focused: a flag on the task is
// an explicit request to hear the result, even while the user is elsewhere.
func (c *conductorTab) speakFinishNotices(notices []FinishNotice) tea.Cmd {
	if !c.canSpeakFinishNotice() || len(notices) == 0 {
		return nil
	}
	var chunks []string
	for _, notice := range notices {
		text := strings.TrimSpace(notice.Message)
		if text == "" {
			continue
		}
		if spoken := conductor.Speakable(text); spoken != "" {
			text = spoken
		}
		chunks = append(chunks, text)
		c.entries = append(c.entries, conductorEntry{kind: conductorSystem, text: text, at: time.Now()})
		c.conversation.Add("assistant", text)
	}
	if len(chunks) == 0 {
		return nil
	}

	c.speaking = true
	c.state = "speaking"
	c.status = ""
	client := c.client
	voice := ""
	if c.cfg != nil {
		voice = strings.TrimSpace(c.cfg.VoiceName)
	}
	return func() tea.Msg {
		for _, chunk := range chunks {
			var err error
			if voice != "" {
				err = client.SpeakWithVoice(chunk, voice)
			} else {
				err = client.Speak(chunk)
			}
			if err != nil {
				_ = client.EndSpeech()
				return conductorSpeakMsg{err: err}
			}
		}
		if err := client.EndSpeech(); err != nil {
			return conductorSpeakMsg{err: err}
		}
		return conductorSpeakMsg{chunks: len(chunks)}
	}
}

func (c *conductorTab) send(text string) tea.Cmd {
	text = strings.TrimSpace(text)
	if text == "" {
		return nil
	}
	c.input.SetValue("")
	c.entries = append(c.entries, conductorEntry{kind: conductorUser, text: text, at: time.Now()})
	c.conversation.Add("user", text)
	c.turn++
	c.running = true
	c.state = "thinking"
	c.status = "thinking…"
	cfg := c.cfg
	if fresh, err := loadConfig(); err == nil {
		cfg = fresh
		c.cfg = fresh
	}
	if cfg == nil {
		cfg = defaultConfig()
	}
	store, err := loadStore()
	if err != nil {
		store = &Store{}
	}
	return runConductorTurnCmd(cfg, store, c.conversation.Messages(), c.turn)
}

func (c *conductorTab) toggleListening() tea.Cmd {
	if c == nil {
		return nil
	}
	if c.dictating {
		// The hotkey is the microphone toggle while a dictation is running.
		return nil
	}
	if c.client == nil {
		return c.ensureCmd(c.cfg, true)
	}
	if !c.micReady && !c.listening {
		if c.state == "loading" || c.state == "starting" || c.connecting {
			c.listening = true
			c.status = "microphone will start when the models finish loading"
			client := c.client
			return func() tea.Msg {
				_ = client.SetListening(true)
				return nil
			}
		}
		c.status = "microphone is unavailable; typed messages still work"
		return nil
	}
	c.listening = !c.listening
	enabled := c.listening
	client := c.client
	return func() tea.Msg {
		if err := client.SetListening(enabled); err != nil {
			return conductorEventMsg{client: client, event: conductor.Event{Type: conductor.EventError, Message: err.Error()}}
		}
		if !enabled {
			return conductorEventMsg{client: client, event: conductor.Event{Type: conductor.EventStatus, State: "paused", Message: "microphone paused"}}
		}
		return conductorEventMsg{client: client, event: conductor.Event{Type: conductor.EventStatus, State: "listening", Message: "microphone live"}}
	}
}

func (c *conductorTab) stopSpeaking() tea.Cmd {
	c.speaking = false
	if c.client == nil {
		return nil
	}
	client := c.client
	return func() tea.Msg {
		_ = client.Stop()
		return nil
	}
}

// pauseCmd mutes the microphone when the user leaves the Conductor tab so a
// background conversation cannot talk over another screen.
func (c *conductorTab) pauseCmd() tea.Cmd {
	if c.client == nil {
		return nil
	}
	if c.dictating {
		// A hotkey dictation started in another app outranks the tab switch:
		// keep capture and speaking alive until the answer is done.
		return nil
	}
	c.listening = false
	c.speaking = false
	c.speakReplies = false
	client := c.client
	return func() tea.Msg {
		_ = client.Stop()
		_ = client.SetListening(false)
		return nil
	}
}

// resumeCmd re-enables the microphone when the Conductor tab is reopened.
func (c *conductorTab) resumeCmd() tea.Cmd {
	if c.client == nil {
		return nil
	}
	if c.dictating {
		return nil
	}
	c.speakReplies = c.ttsReady
	if !c.micReady {
		// While the helper is still loading, "micReady == false" means "not
		// started yet", not "unavailable". Re-enable capture so it comes up as
		// soon as Parakeet finishes loading.
		if c.state == "loading" || c.state == "starting" || c.connecting {
			c.listening = true
			client := c.client
			return func() tea.Msg {
				_ = client.SetListening(true)
				return nil
			}
		}
		c.state = "ready"
		c.status = "microphone unavailable; typed messages still work"
		return nil
	}
	if c.listening {
		return nil
	}
	c.listening = true
	client := c.client
	return func() tea.Msg {
		if err := client.SetListening(true); err != nil {
			return conductorEventMsg{client: client, event: conductor.Event{Type: conductor.EventError, Message: err.Error()}}
		}
		return nil
	}
}

func (c *conductorTab) updateInput(msg tea.KeyMsg) (tea.Cmd, bool) {
	switch msg.String() {
	case "esc":
		c.inputFocused = false
		c.input.Blur()
		return nil, true
	case "enter":
		cmd := c.send(c.input.Value())
		c.inputFocused = false
		c.input.Blur()
		return cmd, true
	case "ctrl+c":
		return tea.Quit, true
	}
	var cmd tea.Cmd
	c.input, cmd = c.input.Update(msg)
	return cmd, true
}

// ── conductor turn ────────────────────────────────────────────────────────────

type conductorConnectedMsg struct {
	client  *conductor.Client
	backend string
	err     error
}

type conductorEventMsg struct {
	client *conductor.Client
	event  conductor.Event
}

type conductorReplyMsg struct {
	turn    int
	text    string
	actions []string
	err     error
}

type conductorSpeakMsg struct {
	chunks int
	err    error
}

func runConductorTurnCmd(cfg *Config, store *Store, turns []conductor.Turn, turn int) tea.Cmd {
	return func() tea.Msg {
		if cfg == nil {
			cfg, _ = loadConfig()
		}
		if cfg == nil {
			cfg = defaultConfig()
		}
		if fresh, err := loadStore(); err == nil {
			store = fresh
		}
		// The Conductor tab can override the global model like any other tab.
		cfg = configForTab(cfg, cfg.conductorTab())
		tools := newConductorTools(cfg, store)
		var messages []llmMessage
		for _, t := range turns {
			role := t.Role
			if role != "assistant" {
				role = "user"
			}
			if n := len(messages); n > 0 && messages[n-1].Role == role {
				messages[n-1].Content += "\n\n" + t.Text
				continue
			}
			messages = append(messages, llmMessage{Role: role, Content: t.Text})
		}
		if len(messages) == 0 || messages[len(messages)-1].Role != "user" {
			return conductorReplyMsg{turn: turn, err: fmt.Errorf("conductor turn has no user message")}
		}
		started := time.Now()
		reply, err := callConductorLoop(cfg, buildConductorSystemPrompt(cfg, store), messages, tools.schemas(), tools.dispatch)
		daemonLog("conductor turn %d: LLM and tools took %d ms", turn, time.Since(started).Milliseconds())
		return conductorReplyMsg{turn: turn, text: reply, actions: tools.Actions(), err: err}
	}
}

func buildConductorSystemPrompt(cfg *Config, store *Store) string {
	if cfg == nil {
		cfg = defaultConfig()
	}
	if store == nil {
		store = &Store{}
	}
	open, unread, approvals, drafts := 0, 0, 0, 0
	var openLines []string
	for _, task := range store.Tasks {
		if task.HasUnread {
			unread++
		}
		if store.pendingChanges(task.ID) != nil {
			approvals++
		}
		if store.pendingDraft(task.ID) != nil {
			drafts++
		}
		if task.Status != StatusDone {
			open++
			if len(openLines) < 12 {
				openLines = append(openLines, fmt.Sprintf("- %s [%s] %s", task.ID, effectiveCategory(task), task.Title))
			}
		}
	}

	var b strings.Builder
	b.WriteString("You are Trout's conductor: a calm, concise voice assistant for a developer's terminal task manager.\n")
	b.WriteString("Your reply is spoken aloud through text-to-speech, so write plain spoken English. ")
	b.WriteString("Write clock times as words, for example eight thirty rather than 8:30. ")
	b.WriteString("Be as short as the question allows: usually one to three sentences. Answer the actual question first. ")
	b.WriteString("For a genuinely complex request, include only the few details, caveats, or steps the user needs, then stop. ")
	b.WriteString("Do not pad with restatements, filler, exhaustive options, or generic offers to help. Never use markdown, code fences, bullet lists, headings, emoji, or URLs unless the user asks for one. ")
	b.WriteString("Say task ids only when the user needs to disambiguate; otherwise refer to tasks by title. ")
	b.WriteString("Do not read out long task lists. Summarise and, when there is one, state the concrete next action.\n\n")
	b.WriteString("You can call tools to inspect and change Trout: list/read/create tasks, set status, stop a running agent, send a new instruction to a task's agent, tail an agent's latest output, approve or reject sandbox changes, send a pending email draft, check/create calendar events, and search the web. ")
	b.WriteString("Only stop an agent, redirect an agent, approve changes, reject changes, or send an email when the user explicitly asks in this turn. ")
	b.WriteString("When the user asks to be told when work finishes, pass notify_on_finish true on create_task or send_task_prompt; otherwise leave it off so routine completions stay silent. ")
	b.WriteString("When the user asks what a coding agent is doing, use tail_task_output and summarise it; never read out shell commands or model reasoning. ")
	b.WriteString("A coding request should become a coding task; do not claim you wrote code yourself.\n\n")
	fmt.Fprintf(&b, "Local time: %s\n", time.Now().Format("Monday 2 January 2006, 15:04 MST"))
	provider := cfg.Provider
	if cfg.Model != "" {
		provider += " / " + cfg.Model
	}
	fmt.Fprintf(&b, "Model: %s\n", provider)
	if running, _ := isDaemonRunning(); running {
		b.WriteString("Background daemon: running\n")
	} else {
		b.WriteString("Background daemon: stopped (new tasks will wait until it runs)\n")
	}
	fmt.Fprintf(&b, "Tasks: %d open, %d unread, %d pending change set(s), %d pending email draft(s)\n", open, unread, approvals, drafts)
	if len(openLines) > 0 {
		b.WriteString("Open tasks:\n")
		b.WriteString(strings.Join(openLines, "\n"))
		b.WriteString("\n")
	}
	b.WriteString("\nTool results and the whole task store are not spoken automatically; summarise only what matters to the user's request.")
	return b.String()
}

// ── rendering ─────────────────────────────────────────────────────────────────

func (c *conductorTab) layout(w, h int) {
	c.width, c.height = w, h
	c.input.Width = max(10, screenWidth(w)-8)
}

func (c *conductorTab) render(width, height int) string {
	width, height = screenWidth(width), screenHeight(height)
	inner := height - 3
	if inner < 1 {
		inner = 1
	}
	bodyW := max(12, width-4)

	statusLine := c.renderStatus(bodyW)
	partialLine := ""
	if c.partial != "" {
		partialLine = styleSubtext.Render("◉ " + truncate(c.partial, bodyW-4))
	}
	inputLine := c.renderInput(bodyW)

	reserved := 1 + 1 + 1 // status, separator, input
	if partialLine != "" {
		reserved++
	}
	if c.status != "" {
		reserved++
	}
	historyAvail := inner - reserved
	if historyAvail < 1 {
		historyAvail = 1
	}
	history := c.renderHistory(bodyW)
	if len(history) > historyAvail {
		history = history[len(history)-historyAvail:]
	}

	lines := []string{statusLine}
	if c.status != "" {
		lines = append(lines, styleMuted.Render("  "+truncate(c.status, bodyW-2)))
	}
	lines = append(lines, history...)
	if len(lines) < inner-reserved+1 {
		lines = append(lines, make([]string, inner-reserved+1-len(lines))...)
	}
	if partialLine != "" {
		lines = append(lines, partialLine)
	}
	lines = append(lines, styleBorderRule.Render(strings.Repeat("─", bodyW)))
	lines = append(lines, inputLine)

	right := "voice off"
	switch {
	case c.connecting:
		right = "voice starting"
	case c.live():
		right = "voice · live"
	}
	body := lipgloss.NewStyle().MaxWidth(width).Render(strings.Join(lines, "\n"))
	return renderScreen(width, height, "Conductor", right, body, c.footerHints())
}

func (c *conductorTab) renderStatus(width int) string {
	dot := "○"
	state := c.state
	style := styleMuted
	switch {
	case c.state == "listening" || c.state == "ready":
		dot = "●"
		style = styleStatusDone
	case c.dictating:
		// Recording from the global hotkey: the TUI may not even be visible,
		// but the tab should still read the same as the floating overlay.
		dot = "◉"
		style = styleStatusInProg
	case c.state == "speaking":
		dot = "◉"
		style = styleStatusInProg
	case c.state == "starting" || c.state == "loading" || c.state == "thinking":
		dot = spinnerChar(int(time.Now().UnixNano() / 1e8))
		style = styleStatusInProg
	case c.state == "paused":
		dot = "◌"
		style = styleUnreadDot
	case c.voiceOn():
		dot = "●"
		style = styleStatusDone
	}
	stateLabel := state
	if c.voiceOn() && c.state != "thinking" && c.state != "speaking" {
		stateLabel = "listening"
	}
	left := style.Render(dot+" "+stateLabel) + styleMuted.Render("  ·  ")
	cfg := c.cfg
	if cfg == nil {
		cfg, _ = loadConfig()
	}
	if cfg != nil {
		left += styleSubtext.Render(truncate(cfg.Provider+" / "+cfg.Model, 30))
	}
	if c.speaking {
		left += styleMuted.Render("  ·  speaking")
	}
	if c.level > 0 {
		bars := int(c.level * 8)
		if bars > 8 {
			bars = 8
		}
		if bars < 0 {
			bars = 0
		}
		left += styleMuted.Render("  " + strings.Repeat("▮", bars) + strings.Repeat("▯", 8-bars))
	}
	return truncateStyled(left, width)
}

func (c *conductorTab) renderInput(width int) string {
	if c.inputFocused {
		return "  " + styleSelectedBar.Render("› ") + c.input.View()
	}
	hint := "type a message"
	if c.client != nil && c.listening {
		hint = "speak, or press i to type"
		if key := c.dictationDisplay(); key != "" {
			hint = "hold " + key + " to dictate, or i to type"
		}
	}
	return "  " + styleMuted.Render("› "+hint)
}

func (c *conductorTab) renderHistory(width int) []string {
	var lines []string
	wrap := lipgloss.NewStyle().Width(max(12, width-11))
	for _, entry := range c.entries {
		var prefix string
		switch entry.kind {
		case conductorUser:
			prefix = styleUserName.Render("you")
		case conductorAssistant:
			prefix = styleAgentName.Render("trout")
		default:
			prefix = styleMuted.Render("·")
		}
		textStyle := styleTaskTitle
		if entry.kind == conductorSystem {
			textStyle = styleMuted
		}
		body := wrap.Render(textStyle.Render(entry.text))
		bodyLines := strings.Split(body, "\n")
		lines = append(lines, "  "+prefix+"  "+bodyLines[0])
		for _, line := range bodyLines[1:] {
			lines = append(lines, "       "+line)
		}
		if len(entry.actions) > 0 {
			actionBody := wrap.Render(styleMuted.Render("✓ " + strings.Join(entry.actions, " · ")))
			for _, line := range strings.Split(actionBody, "\n") {
				lines = append(lines, "       "+line)
			}
		}
		lines = append(lines, "")
	}
	return lines
}

func (c *conductorTab) footerHints() []keyHint {
	if c.inputFocused {
		return []keyHint{
			{key: "enter", label: "send", hot: true},
			{key: "esc", label: "cancel"},
			{key: "ctrl+c", label: "quit"},
		}
	}
	hints := []keyHint{
		{key: "i", label: "type"},
		{key: "v", label: "voice"},
	}
	if key := c.dictationDisplay(); key != "" {
		hints = append(hints, keyHint{key: key, label: "dictate", hot: true})
	}
	hints = append(hints,
		keyHint{key: "s", label: "stop"},
		keyHint{key: "r", label: "reconnect"},
		keyHint{key: "tab", label: "tabs"},
		keyHint{key: "T", label: "manage tabs"},
		keyHint{key: "c", label: "config"},
		keyHint{key: "q", label: "quit"},
	)
	return hints
}

func truncateStyled(s string, width int) string {
	if lipgloss.Width(s) <= width {
		return s
	}
	// Styled strings are awkward to slice; render a plain fallback rather than
	// emitting broken ANSI sequences.
	return truncate(stripANSI(s), width)
}

func stripANSI(s string) string {
	var b strings.Builder
	inEscape := false
	for _, r := range s {
		if inEscape {
			if r == 'm' {
				inEscape = false
			}
			continue
		}
		if r == 0x1b {
			inEscape = true
			continue
		}
		b.WriteRune(r)
	}
	return b.String()
}
