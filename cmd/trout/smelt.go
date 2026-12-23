package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"time"

	tea "github.com/charmbracelet/bubbletea"

	"task-agent/internal/smelt"
)

// Coding tasks are delegated to a smelt session running inside a detached
// screen server. screen gives smelt a real TTY, so entering the Coding tab can
// attach to the live TUI (including while a turn is still running), unlike
// `smelt --headless`, whose session lock blocks a second smelt process.

type smeltAttachedMsg struct {
	taskID string
	err    error
}

func smeltScreenName(taskID string) string {
	return smelt.ScreenName(taskID)
}

func screenSessionExists(name string) bool {
	return smelt.ScreenExists(name)
}

// delegateCodingTask starts a detached smelt session and records it on the task.
func delegateCodingTask(cfg *Config, task *Task, store *Store) {
	project, err := resolveCodingProject(cfg, task)
	if err != nil {
		store.addComment(task.ID, "agent", fmt.Sprintf("*Could not start smelt: %s*", err), nil, nil)
		return
	}
	screen, err := smelt.FindScreen()
	if err != nil {
		store.addComment(task.ID, "agent", fmt.Sprintf("*Could not start smelt: %s*", err), nil, nil)
		return
	}
	smeltBin, err := smelt.FindBinary()
	if err != nil {
		store.addComment(task.ID, "agent", fmt.Sprintf("*Could not start smelt: %s*", err), nil, nil)
		return
	}

	dir := filepath.Join(dataPath("smelt"), task.ID)
	if err := os.MkdirAll(dir, 0700); err != nil {
		store.addComment(task.ID, "agent", fmt.Sprintf("*Could not prepare smelt session: %s*", err), nil, nil)
		return
	}
	promptPath := filepath.Join(dir, "prompt.md")
	prompt := fmt.Sprintf(
		"You are working autonomously on a coding task delegated by trout.\n\nProject: %s\n\nTask: %s\n\n%s\n\nMake the requested changes directly in this project, run the relevant tests/builds, and finish with a concise summary.\n",
		project, task.Title, task.Description,
	)
	if err := os.WriteFile(promptPath, []byte(prompt), 0600); err != nil {
		store.addComment(task.ID, "agent", fmt.Sprintf("*Could not write smelt prompt: %s*", err), nil, nil)
		return
	}

	name := smeltScreenName(task.ID)
	started := time.Now()
	if out, err := smelt.StartScreen(screen, smeltBin, name, project, promptPath); err != nil {
		store.addComment(task.ID, "agent",
			fmt.Sprintf("*Could not start smelt session: %s*\n\n```\n%s\n```", err, out),
			nil, nil)
		return
	}
	// Capture the smelt session id so Enter can reopen the saved session even
	// after the screen server is gone.
	sessionID := smelt.WaitForSession(project, started, 5*time.Second)

	store.setSmelt(task.ID, name, sessionID, project)
	store.addComment(task.ID, "agent",
		fmt.Sprintf("*Delegated to smelt.*\n\nProject: `%s`\nScreen session: `%s`\n\nOpen the Coding tab and press enter to attach to the live smelt window. Detach with `Ctrl-A D` to return to trout.", project, name),
		nil, nil)
	store.markInProgress(task.ID)
}

func resolveCodingProject(cfg *Config, task *Task) (string, error) {
	if task.ProjectPath != "" {
		if abs, err := normalizeImportFolder(task.ProjectPath); err == nil {
			return abs, nil
		}
	}
	workspace := cfg.WorkDir
	if workspace == "" {
		workspace = defaultWorkspace()
	}
	abs, err := filepath.Abs(workspace)
	if err != nil {
		return "", err
	}
	if resolved, err := filepath.EvalSymlinks(abs); err == nil {
		abs = resolved
	}
	info, err := os.Stat(abs)
	if err != nil {
		return "", fmt.Errorf("project directory %s: %w", abs, err)
	}
	if !info.IsDir() {
		return "", fmt.Errorf("project path %s is not a directory", abs)
	}
	return abs, nil
}

// attachSmeltCmd suspends the trout TUI and attaches to the background smelt
// screen session. Detaching with Ctrl-A D returns to trout.
func attachSmeltCmd(task *Task) tea.Cmd {
	var cmd *exec.Cmd
	var err error
	if task.SmeltScreen != "" && screenSessionExists(task.SmeltScreen) {
		cmd, err = smelt.AttachCommand(task.SmeltScreen)
	} else if task.SmeltSessionID != "" {
		// The screen server ended (or smelt quit); reopen the saved session.
		cmd, err = smelt.ResumeCommand(task.SmeltSessionID, task.SmeltProject)
	} else {
		return func() tea.Msg {
			return smeltAttachedMsg{taskID: task.ID, err: fmt.Errorf("no smelt session available")}
		}
	}
	if err != nil {
		return func() tea.Msg { return smeltAttachedMsg{taskID: task.ID, err: err} }
	}
	return tea.ExecProcess(cmd, func(err error) tea.Msg {
		return smeltAttachedMsg{taskID: task.ID, err: err}
	})
}
