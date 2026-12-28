package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
	"unicode"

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
	runCfg := configForTask(cfg, task)
	fail := func(comment, reason string) {
		store.addComment(task.ID, "agent", comment, nil, nil)
		queueTaskFinishNotice(store, task.ID, finishFailed, reason)
	}
	project, err := resolveCodingProject(cfg, task)
	if err != nil {
		fail(fmt.Sprintf("*Could not start smelt: %s*", err), err.Error())
		return
	}
	screen, err := smelt.FindScreen()
	if err != nil {
		fail(fmt.Sprintf("*Could not start smelt: %s*", err), err.Error())
		return
	}
	smeltBin, err := smelt.FindBinary()
	if err != nil {
		fail(fmt.Sprintf("*Could not start smelt: %s*", err), err.Error())
		return
	}

	promptPath, err := writeSmeltPrompt(task, project)
	if err != nil {
		fail(fmt.Sprintf("*Could not write smelt prompt: %s*", err), err.Error())
		return
	}

	name := smeltScreenName(task.ID)
	// Record the project and screen before starting. If smelt exits during
	// startup, Enter can retry from the saved prompt instead of reporting that
	// there is no session at all.
	store.setSmelt(task.ID, name, "", project)
	started := time.Now()
	if out, err := smelt.StartScreen(screen, smeltBin, name, project, promptPath, runCfg.Model); err != nil {
		fail(fmt.Sprintf("*Could not start smelt session: %s*\n\n```\n%s\n```", err, out), err.Error())
		return
	}
	// Capture the smelt session id so Enter can reopen the saved session even
	// after the screen server is gone. Large project roots can take longer
	// than five seconds to become visible in `smelt status`.
	sessionID := smelt.WaitForSession(project, started, 10*time.Second)
	if sessionID == "" && !smelt.ScreenExists(name) {
		fail(fmt.Sprintf("*Could not start smelt: the screen session exited before smelt became attachable.*\n\nProject: `%s`\n\nPress enter on the Coding tab to retry from the saved prompt.", project), "the coding agent could not start")
		return
	}

	store.setSmelt(task.ID, name, sessionID, project)
	store.addComment(task.ID, "agent",
		fmt.Sprintf("*Delegated to smelt.*\n\nProject: `%s`\nScreen session: `%s`\n\nOpen the Coding tab and press enter to attach to the live smelt window. Detach with `Ctrl-A D` to return to trout.", project, name),
		nil, nil)
	store.markInProgress(task.ID)
}

func writeSmeltPrompt(task *Task, project string) (string, error) {
	dir := filepath.Join(dataPath("smelt"), task.ID)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return "", err
	}
	prompt := fmt.Sprintf(
		"You are working autonomously on a coding task delegated by trout.\n\nProject: %s\n\nTask: %s\n\n%s\n\nMake the requested changes directly in this project, run the relevant tests/builds, and finish with a concise summary.\n",
		project, task.Title, task.Description,
	)
	path := filepath.Join(dir, "prompt.md")
	if err := os.WriteFile(path, []byte(prompt), 0600); err != nil {
		return "", err
	}
	return path, nil
}

// projectFromTaskHint recovers from a stale or missing ProjectPath by looking
// for a project name mentioned in the task title/description.
func projectFromTaskHint(task *Task) string {
	text := task.Title + " " + task.Description
	seen := map[string]bool{}
	for _, token := range strings.FieldsFunc(text, func(r rune) bool {
		return !(unicode.IsLetter(r) || unicode.IsDigit(r) || r == '-' || r == '_')
	}) {
		token = strings.Trim(token, "-_")
		key := strings.ToLower(token)
		if len(token) < 4 || seen[key] || taskHintStopwords[key] {
			continue
		}
		seen[key] = true
		if p := findProjectDirectory(token); p != "" {
			return p
		}
	}
	return ""
}

var taskHintStopwords = map[string]bool{
	"add": true, "build": true, "code": true, "create": true, "debug": true,
	"email": true, "file": true, "files": true, "fix": true, "from": true,
	"help": true, "into": true, "make": true, "names": true, "project": true,
	"same": true, "skills": true, "support": true, "test": true, "tests": true,
	"that": true, "this": true, "update": true, "using": true, "with": true,
}

func resolveCodingProject(cfg *Config, task *Task) (string, error) {
	if task.ProjectPath != "" {
		if abs, err := normalizeImportFolder(task.ProjectPath); err == nil {
			return abs, nil
		} else if hint := projectFromTaskHint(task); hint != "" {
			daemonLog("coding task %s: project %q is unavailable; using %s from task title", task.ID, task.ProjectPath, hint)
			return hint, nil
		} else {
			return "", fmt.Errorf("project directory %q is unavailable: %w", task.ProjectPath, err)
		}
	}
	if hint := projectFromTaskHint(task); hint != "" {
		return hint, nil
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
// screen session. A saved session that is no longer running is relaunched
// inside a fresh screen session first, so Ctrl-A D always detaches without
// quitting smelt.
func attachSmeltCmd(task *Task) tea.Cmd {
	name := task.SmeltScreen
	if name == "" {
		name = smeltScreenName(task.ID)
	}

	var cmd *exec.Cmd
	var err error
	switch {
	case screenSessionExists(name):
		cmd, err = smelt.AttachCommand(name)
	case task.SmeltSessionID != "":
		cmd, err = resumeSmeltScreen(task, name)
	case task.SmeltProject != "" || task.ProjectPath != "":
		cmd, err = relaunchSmeltScreen(task, name)
	default:
		err = fmt.Errorf("no smelt session available")
	}
	if err != nil {
		return func() tea.Msg { return smeltAttachedMsg{taskID: task.ID, err: err} }
	}
	return tea.ExecProcess(cmd, func(err error) tea.Msg {
		return smeltAttachedMsg{taskID: task.ID, err: err}
	})
}

func resumeSmeltScreen(task *Task, name string) (*exec.Cmd, error) {
	screen, err := smelt.FindScreen()
	if err != nil {
		return nil, err
	}
	smeltBin, err := smelt.FindBinary()
	if err != nil {
		return nil, err
	}
	if out, err := smelt.StartResumeScreen(screen, smeltBin, name, task.SmeltProject, task.SmeltSessionID); err != nil {
		return nil, fmt.Errorf("resume smelt: %w\n%s", err, out)
	}
	return smelt.AttachCommand(name)
}

// relaunchSmeltScreen recovers a coding task whose background screen exited
// before a resumable smelt session id was recorded. The prompt written at
// delegation time is still on disk, so start it again and attach.
func relaunchSmeltScreen(task *Task, name string) (*exec.Cmd, error) {
	cfg, _ := loadConfig()
	if cfg == nil {
		cfg = defaultConfig()
	}
	project := task.SmeltProject
	if project == "" || !existingDir(project) {
		var err error
		project, err = resolveCodingProject(cfg, task)
		if err != nil {
			return nil, err
		}
	}
	promptPath, err := writeSmeltPrompt(task, project)
	if err != nil {
		return nil, fmt.Errorf("write smelt prompt: %w", err)
	}
	screen, err := smelt.FindScreen()
	if err != nil {
		return nil, err
	}
	smeltBin, err := smelt.FindBinary()
	if err != nil {
		return nil, err
	}
	runCfg := configForTask(cfg, task)
	if out, err := smelt.StartScreen(screen, smeltBin, name, project, promptPath, runCfg.Model); err != nil {
		return nil, fmt.Errorf("restart smelt: %w\n%s", err, out)
	}
	return smelt.AttachCommand(name)
}
