package main

import (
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
