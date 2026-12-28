package main

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"task-agent/internal/conductor"
	"task-agent/internal/smelt"
)

func TestConductorToolsCreateListAndUpdateTask(t *testing.T) {
	withTempStore(t)
	store := &Store{}
	cfg := defaultConfig()
	tools := newConductorTools(cfg, store)

	out, err := tools.dispatch("create_task", map[string]any{
		"title":        "Fix auth redirect",
		"description":  "The login callback loses the return path.",
		"category":     "coding",
		"project_path": "/tmp/project",
	})
	if err != nil {
		t.Fatalf("create_task: %v", err)
	}
	if !strings.Contains(out, "Created task") {
		t.Fatalf("create output = %q", out)
	}
	fresh, err := loadStore()
	if err != nil {
		t.Fatal(err)
	}
	if len(fresh.Tasks) != 1 {
		t.Fatalf("tasks = %d, want 1", len(fresh.Tasks))
	}
	task := fresh.Tasks[0]
	if task.Category != CategoryCoding || task.ProjectPath != "/tmp/project" {
		t.Fatalf("task category/path = %s / %s", task.Category, task.ProjectPath)
	}

	tools = newConductorTools(cfg, fresh)
	out, err = tools.dispatch("list_tasks", map[string]any{"only_open": true})
	if err != nil {
		t.Fatalf("list_tasks: %v", err)
	}
	if !strings.Contains(out, task.ID) || !strings.Contains(out, "Fix auth redirect") {
		t.Fatalf("list output = %q", out)
	}

	out, err = tools.dispatch("set_task_status", map[string]any{"id": task.ID, "status": "done"})
	if err != nil {
		t.Fatalf("set_task_status: %v", err)
	}
	if !strings.Contains(out, "done") {
		t.Fatalf("status output = %q", out)
	}
	fresh, _ = loadStore()
	if fresh.Tasks[0].Status != StatusDone {
		t.Fatalf("status = %s, want done", fresh.Tasks[0].Status)
	}
}

func TestConductorToolsLookupAmbiguousTitle(t *testing.T) {
	withTempStore(t)
	store := &Store{}
	store.addTask("Fix login", "")
	store.addTask("Fix logout", "")
	tools := newConductorTools(defaultConfig(), store)
	_, err := tools.dispatch("read_task", map[string]any{"query": "Fix"})
	if err == nil || !strings.Contains(err.Error(), "ambiguous") {
		t.Fatalf("expected ambiguous error, got %v", err)
	}
}

func TestConductorPromptSummarisesStore(t *testing.T) {
	withTempStore(t)
	store := &Store{}
	store.addTask("One", "")
	prompt := buildConductorSystemPrompt(defaultConfig(), store)
	for _, want := range []string{"conductor", "Open tasks", "One", "plain spoken English", "as short as the question allows", "only the few details"} {
		if !strings.Contains(prompt, want) {
			t.Errorf("prompt missing %q:\n%s", want, prompt)
		}
	}
}

func TestConductorResumeWhileLoadingDoesNotClaimMicUnavailable(t *testing.T) {
	c := newConductorTab(false)
	c.client = &conductor.Client{} // non-nil: resumeCmd only needs a socket target
	c.state = "loading"
	c.micReady = false
	c.ttsReady = false

	cmd := c.resumeCmd()
	if cmd == nil {
		t.Fatal("resume during loading should re-enable capture for when models finish")
	}
	if !c.listening {
		t.Fatal("resume during loading should leave capture requested")
	}
	if strings.Contains(strings.ToLower(c.status), "unavailable") {
		t.Fatalf("resume during loading mislabelled the mic: %q", c.status)
	}
}

func TestConductorDictationBargesInAndRestoresState(t *testing.T) {
	c := newConductorTab(false)
	// No socket: bargeIn skips Stop, and handleEvent skips the follow-up wait.
	c.client = nil
	c.micReady = true
	c.ttsReady = true
	c.speaking = true
	c.running = true
	c.turn = 3
	c.listening = false

	if cmd := c.handleEvent(nil, conductor.Event{Type: conductor.EventDictate, State: "recording"}); cmd != nil {
		t.Fatal("without a client there is no event loop to wait on")
	}
	if !c.dictating || c.state != "dictating" {
		t.Fatalf("state = %q dictating=%v, want dictating", c.state, c.dictating)
	}
	if c.speaking || c.running {
		t.Fatal("a new dictation should interrupt the answer that was playing")
	}
	if c.turn != 4 {
		t.Fatalf("turn = %d, want 4 so the old reply is discarded", c.turn)
	}
	if !c.speakReplies || !c.listening {
		t.Fatalf("dictation should speak and capture: speakReplies=%v listening=%v", c.speakReplies, c.listening)
	}

	c.handleEvent(nil, conductor.Event{Type: conductor.EventDictate, State: "processing"})
	if c.dictating || c.state != "thinking" {
		t.Fatalf("state = %q dictating=%v, want thinking", c.state, c.dictating)
	}

	c.handleEvent(nil, conductor.Event{Type: conductor.EventDictate, State: "idle"})
	if c.dictating {
		t.Fatal("an empty dictation should clear the dictating flag")
	}
	if c.listening {
		t.Fatal("an empty dictation should restore the paused microphone")
	}
	if c.state != "ready" {
		t.Fatalf("state = %q, want ready", c.state)
	}
}

func TestConductorDictationPauseIsIgnored(t *testing.T) {
	c := newConductorTab(false)
	c.client = &conductor.Client{}
	c.dictating = true
	c.listening = true

	if cmd := c.pauseCmd(); cmd != nil {
		t.Fatal("leaving the tab must not pause capture in the middle of a dictation")
	}
	if !c.listening {
		t.Fatal("pause should leave the dictation listening state alone")
	}
}

func TestConductorHotkeyUnavailableIsReportedOnce(t *testing.T) {
	c := newConductorTab(false)
	before := len(c.entries)
	ev := conductor.Event{
		Type:    conductor.EventHotkey,
		State:   "unavailable",
		Text:    "ctrl+alt+space",
		Message: "⌃⌥Space is already used by another app",
	}
	c.handleEvent(nil, ev)
	c.handleEvent(nil, ev)

	if c.hotkeyLabel == "" || c.helperHotkey != "ctrl+alt+space" {
		t.Fatalf("hotkey label/spec = %q / %q", c.hotkeyLabel, c.helperHotkey)
	}
	if got := len(c.entries) - before; got != 1 {
		t.Fatalf("warnings appended = %d, want 1", got)
	}
}

func TestConductorHotkeyOffClearsLabel(t *testing.T) {
	c := newConductorTab(false)
	c.hotkeyLabel = "⌃⌥Space"
	c.handleEvent(nil, conductor.Event{Type: conductor.EventHotkey, State: "ready", Text: "off"})

	if c.helperHotkey != "off" {
		t.Fatalf("helperHotkey = %q, want off", c.helperHotkey)
	}
	if c.hotkeyLabel != "" {
		t.Fatalf("label = %q, want cleared so the UI stops advertising a disabled key", c.hotkeyLabel)
	}
}

func TestConductorSpokenLeavesSpeakingWhenMicPaused(t *testing.T) {
	c := newConductorTab(false)
	c.micReady = true
	c.listening = false
	c.state = "speaking"
	c.speaking = true

	c.handleEvent(nil, conductor.Event{Type: conductor.EventSpoken})

	if c.speaking {
		t.Fatal("spoken should clear the speaking flag")
	}
	if c.state != "ready" {
		t.Fatalf("state = %q, want ready after the reply drained with the mic paused", c.state)
	}
}

func TestNeedsHelperRestart(t *testing.T) {
	cases := []struct {
		name                   string
		force, requested       bool
		helperBackend, backend string
		want                   bool
	}{
		{"explicit r restarts", true, true, "kokoro", "kokoro", true},
		{"explicit r restarts even without a known helper", true, true, "", "kokoro", true},
		{"backend change restarts", true, false, "kokoro", "pocket", true},
		{"plain reconnect keeps the helper", true, false, "kokoro", "kokoro", false},
		{"non-forced never restarts", false, false, "kokoro", "pocket", false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := needsHelperRestart(tc.force, tc.requested, tc.helperBackend, tc.backend); got != tc.want {
				t.Fatalf("needsHelperRestart(%v, %v, %q, %q) = %v, want %v",
					tc.force, tc.requested, tc.helperBackend, tc.backend, got, tc.want)
			}
		})
	}
}

func TestConductorTickRunsOneLoop(t *testing.T) {
	c := newConductorTab(false)
	if c.tickCmd() == nil {
		t.Fatal("expected first tick command")
	}
	if c.tickCmd() != nil {
		t.Fatal("tick loop should not be started twice")
	}
	c.ticking = false
	if c.tickCmd() == nil {
		t.Fatal("expected tick command after loop reset")
	}
}

func TestConductorPromptAndStopNonCodingTask(t *testing.T) {
	withTempStore(t)
	store := &Store{}
	task := store.addTaskWithCategory("Draft release note", "Keep it short.", CategoryOther, nil)
	tools := newConductorTools(defaultConfig(), store)

	out, err := tools.dispatch("send_task_prompt", map[string]any{
		"id":     task.ID,
		"prompt": "Mention the breaking change.",
	})
	if err != nil {
		t.Fatalf("send_task_prompt: %v", err)
	}
	if !strings.Contains(out, "Queued") {
		t.Fatalf("prompt output = %q", out)
	}
	fresh, err := loadStore()
	if err != nil {
		t.Fatal(err)
	}
	updated := fresh.findTask(task.ID)
	if updated == nil || updated.Status != StatusTodo {
		t.Fatalf("task after prompt = %+v", updated)
	}
	if len(updated.Comments) == 0 || updated.Comments[len(updated.Comments)-1].Author != "user" {
		t.Fatalf("prompt was not queued as a user reply: %+v", updated.Comments)
	}

	tools = newConductorTools(defaultConfig(), fresh)
	out, err = tools.dispatch("stop_task", map[string]any{"id": task.ID})
	if err != nil {
		t.Fatalf("stop_task: %v", err)
	}
	if !strings.Contains(out, "not running") {
		t.Fatalf("stop output = %q", out)
	}
	fresh, _ = loadStore()
	if got := fresh.findTask(task.ID); got == nil || got.Status != StatusTodo {
		t.Fatalf("task after stop = %+v", got)
	}
}

func TestConductorTailTaskOutputUsesLatestAgentComments(t *testing.T) {
	withTempStore(t)
	store := &Store{}
	task := store.addTaskWithCategory("Draft release note", "", CategoryOther, nil)
	store.addComment(task.ID, "agent", "first draft", nil, nil)
	store.addComment(task.ID, "agent", "second draft", nil, nil)
	tools := newConductorTools(defaultConfig(), store)

	out, err := tools.dispatch("tail_task_output", map[string]any{"id": task.ID, "lines": 1})
	if err != nil {
		t.Fatalf("tail_task_output: %v", err)
	}
	if !strings.Contains(out, "second draft") || strings.Contains(out, "first draft") {
		t.Fatalf("tail output = %q", out)
	}
}

func TestConductorCodingTaskControlTools(t *testing.T) {
	withTempStore(t)
	dir := t.TempDir()
	capture := filepath.Join(dir, "stdin.txt")
	script := `#!/bin/sh
case "$1 $2" in
  "session list")
    printf '%s\n' '{"sessions":[{"pid":42,"state":"busy","activity":{"turn":3},"workspace":{"cwd":"/tmp/project"},"session":{"id":"abc123456789","created_at_ms":1000}}]}'
    ;;
  "session get")
    printf '%s\n' '{"rows":[{"role":"assistant","text":"I am editing the parser."}]}'
    ;;
  "session send")
    cat > "$SMELT_CAPTURE"
    printf '{"submission":"sub_1","accepted":true}'
    ;;
  "session cancel")
    printf '{"accepted":true}'
    ;;
  "session watch")
    printf '%s\n' '{"event":"text","turn":3,"text":"Adding the test now."}' '{"event":"tool_started","turn":3,"tool":"bash"}'
    ;;
esac
`
	if err := os.WriteFile(filepath.Join(dir, "smelt"), []byte(script), 0700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("SMELT_CAPTURE", capture)

	store := &Store{}
	task := store.addTaskWithCategory("Fix parser", "", CategoryCoding, nil)
	store.setSmelt(task.ID, smelt.ScreenName(task.ID), "abc123456789", "/tmp/project")
	tools := newConductorTools(defaultConfig(), store)

	out, err := tools.dispatch("send_task_prompt", map[string]any{
		"id":     task.ID,
		"prompt": "also update the tests",
	})
	if err != nil {
		t.Fatalf("send_task_prompt: %v", err)
	}
	if !strings.Contains(out, "coding agent") {
		t.Fatalf("prompt output = %q", out)
	}
	captured, err := os.ReadFile(capture)
	if err != nil || string(captured) != "also update the tests" {
		t.Fatalf("captured prompt = %q, %v", captured, err)
	}

	out, err = tools.dispatch("tail_task_output", map[string]any{"id": task.ID, "lines": 4})
	if err != nil {
		t.Fatalf("tail_task_output: %v", err)
	}
	if !strings.Contains(out, "I am editing the parser.") || !strings.Contains(out, "Adding the test now.") {
		t.Fatalf("tail missing assistant text: %q", out)
	}
	if !strings.Contains(out, "Tool activity: bash") {
		t.Fatalf("tail missing tool activity: %q", out)
	}
	if strings.Contains(out, "ls -la") || strings.Contains(out, "thinking") {
		t.Fatalf("tail leaked commands or reasoning: %q", out)
	}

	out, err = tools.dispatch("stop_task", map[string]any{"id": task.ID})
	if err != nil {
		t.Fatalf("stop_task: %v", err)
	}
	if !strings.Contains(out, "Stopped") {
		t.Fatalf("stop output = %q", out)
	}
	fresh, _ := loadStore()
	if got := fresh.findTask(task.ID); got == nil || got.Status != StatusTodo {
		t.Fatalf("task after stop = %+v", got)
	}
}

func TestConductorCreateTaskArmsFinishNotice(t *testing.T) {
	withTempStore(t)
	store := &Store{}
	tools := newConductorTools(defaultConfig(), store)

	if _, err := tools.dispatch("create_task", map[string]any{
		"title":            "Fix parser",
		"description":      "Keep the grammar intact.",
		"category":         "coding",
		"project_path":     "/tmp/project",
		"notify_on_finish": true,
	}); err != nil {
		t.Fatalf("create_task: %v", err)
	}
	fresh, err := loadStore()
	if err != nil {
		t.Fatal(err)
	}
	task := fresh.Tasks[0]
	if !task.NotifyOnFinish {
		t.Fatal("create_task did not arm notify_on_finish")
	}
	if !strings.Contains(tools.Actions()[0], "notify on finish") {
		t.Fatalf("action did not mention the opt-in notice: %q", tools.Actions())
	}

	queueTaskFinishNotice(fresh, task.ID, finishDone, "")
	fresh, err = loadStore()
	if err != nil {
		t.Fatal(err)
	}
	if len(fresh.Notices) != 1 || fresh.Notices[0].Message != "Done: Fix parser." {
		t.Fatalf("queued notice = %+v", fresh.Notices)
	}
	if fresh.findTask(task.ID).NotifyOnFinish {
		t.Fatal("finish notice should consume the one-shot flag")
	}
}

func TestConductorSendPromptCanRearmFinishNotice(t *testing.T) {
	withTempStore(t)
	store := &Store{}
	task := store.addTaskWithCategory("Draft release note", "", CategoryOther, nil)
	tools := newConductorTools(defaultConfig(), store)

	if _, err := tools.dispatch("send_task_prompt", map[string]any{
		"id":               task.ID,
		"prompt":           "Mention the breaking change.",
		"notify_on_finish": true,
	}); err != nil {
		t.Fatalf("send_task_prompt: %v", err)
	}
	fresh, err := loadStore()
	if err != nil {
		t.Fatal(err)
	}
	if !fresh.findTask(task.ID).NotifyOnFinish {
		t.Fatal("send_task_prompt did not re-arm notify_on_finish")
	}
}

func TestConductorFinishNoticesWaitForVoice(t *testing.T) {
	withTempStore(t)
	c := newConductorTab(false)
	if c.canSpeakFinishNotice() {
		t.Fatal("a conductor without a live voice helper must not drain notices")
	}
	if cmd := c.speakFinishNotices([]FinishNotice{{Message: "Done: one."}}); cmd != nil {
		t.Fatal("speakFinishNotices returned a command without a client")
	}

	store := &Store{}
	task := store.addTask("One", "")
	store.setNotifyOnFinish(task.ID, true)
	queueTaskFinishNotice(store, task.ID, finishDone, "")
	fresh, err := loadStore()
	if err != nil {
		t.Fatal(err)
	}
	if len(fresh.Notices) != 1 {
		t.Fatalf("queued notices = %+v, want one left for the conductor", fresh.Notices)
	}
}

func TestConductorSchemasExposeNotifyOnFinish(t *testing.T) {
	tools := newConductorTools(defaultConfig(), &Store{})
	for _, name := range []string{"create_task", "send_task_prompt"} {
		found := false
		for _, schema := range tools.schemas() {
			if schema.Name != name {
				continue
			}
			_, found = schema.Properties["notify_on_finish"]
		}
		if !found {
			t.Errorf("%s does not expose notify_on_finish", name)
		}
	}
}

func TestConductorSpeaksFinishNotice(t *testing.T) {
	socket := filepath.Join(os.TempDir(), fmt.Sprintf("trout-voice-test-%d.sock", os.Getpid()))
	_ = os.Remove(socket)
	t.Cleanup(func() { _ = os.Remove(socket) })
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	defer listener.Close()

	commands := make(chan []conductor.Command, 1)
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			commands <- nil
			return
		}
		defer conn.Close()
		reader := bufio.NewReader(conn)
		var got []conductor.Command
		for {
			cmd, err := conductor.ReadCommand(reader)
			if err != nil {
				break
			}
			got = append(got, cmd)
			if cmd.Type == conductor.CommandSpeakEnd {
				break
			}
		}
		commands <- got
	}()

	client, err := conductor.Dial(socket)
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	defer client.Close()

	c := newConductorTab(false)
	c.client = client
	c.cfg = defaultConfig()
	c.state = "ready"
	c.ttsReady = true
	before := len(c.entries)

	cmd := c.speakFinishNotices([]FinishNotice{{Message: "Done: Build the thing."}})
	if cmd == nil {
		t.Fatal("expected a speak command")
	}
	msg, ok := cmd().(conductorSpeakMsg)
	if !ok || msg.err != nil {
		t.Fatalf("speak result = %#v", msg)
	}
	if len(c.entries) != before+1 || !strings.Contains(c.entries[len(c.entries)-1].text, "Done: Build the thing.") {
		t.Fatalf("conductor entries = %+v", c.entries)
	}

	got := <-commands
	if len(got) < 2 {
		t.Fatalf("voice commands = %+v", got)
	}
	if got[0].Type != conductor.CommandSpeak || !strings.Contains(got[0].Text, "Done: Build the thing.") {
		t.Fatalf("first command = %+v", got[0])
	}
	if got[len(got)-1].Type != conductor.CommandSpeakEnd {
		t.Fatalf("last command = %+v", got[len(got)-1])
	}
}
