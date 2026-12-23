// Package smelt manages background smelt sessions for trout.
package smelt

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

// ScreenName returns the screen session name for a task.
func ScreenName(taskID string) string {
	return "trout-" + taskID
}

// FindBinary locates the smelt executable.
func FindBinary() (string, error) {
	if p, err := exec.LookPath("smelt"); err == nil {
		return p, nil
	}
	home, _ := os.UserHomeDir()
	for _, p := range []string{
		filepath.Join(home, ".local", "bin", "smelt"),
		filepath.Join(home, ".cargo", "bin", "smelt"),
	} {
		if info, err := os.Stat(p); err == nil && !info.IsDir() {
			return p, nil
		}
	}
	return "", fmt.Errorf("smelt binary not found in PATH")
}

// FindScreen locates the screen multiplexer.
func FindScreen() (string, error) {
	p, err := exec.LookPath("screen")
	if err != nil {
		return "", fmt.Errorf("screen binary not found — install screen to run background smelt sessions")
	}
	return p, nil
}

// ScreenExists reports whether the named screen session is still alive.
func ScreenExists(name string) bool {
	if name == "" {
		return false
	}
	screen, err := FindScreen()
	if err != nil {
		return false
	}
	out, _ := exec.Command(screen, "-ls").CombinedOutput()
	needle := "." + name
	for _, line := range strings.Split(string(out), "\n") {
		idx := strings.Index(line, needle)
		if idx < 0 {
			continue
		}
		rest := line[idx+len(needle):]
		if rest == "" || rest[0] == ' ' || rest[0] == '\t' || rest[0] == '(' {
			return true
		}
	}
	return false
}

// StartScreen launches smelt inside a detached screen session. smelt gets a
// real PTY, so attaching later shows the live TUI and allows steering.
func StartScreen(screenBin, smeltBin, name, project, promptPath string) (string, error) {
	_ = exec.Command(screenBin, "-S", name, "-X", "quit").Run()
	cmd := exec.Command(screenBin, "-dmS", name, smeltBin, "-C", project, "--prompt-file", promptPath)
	cmd.Dir = project
	out, err := cmd.CombinedOutput()
	return strings.TrimSpace(string(out)), err
}

// AttachCommand returns the command that attaches to a screen session.
func AttachCommand(name string) (*exec.Cmd, error) {
	screen, err := FindScreen()
	if err != nil {
		return nil, err
	}
	return exec.Command(screen, "-r", name), nil
}

// ResumeCommand returns the command that opens a saved smelt session in the
// normal TUI. Used when the background screen session has ended.
func ResumeCommand(sessionID, project string) (*exec.Cmd, error) {
	bin, err := FindBinary()
	if err != nil {
		return nil, err
	}
	return exec.Command(bin, "-C", project, "-r", sessionID), nil
}

type runtimeStatus struct {
	PID     int `json:"pid"`
	Session struct {
		ID          string `json:"id"`
		CreatedAtMS int64  `json:"created_at_ms"`
	} `json:"session"`
	Workspace struct {
		CWD string `json:"cwd"`
	} `json:"workspace"`
}

// WaitForSession polls `smelt status --all --json` until a session in project
// created after start appears. Returns "" if none is found before timeout.
func WaitForSession(project string, start time.Time, timeout time.Duration) string {
	bin, err := FindBinary()
	if err != nil {
		return ""
	}
	wantCWD := resolvePath(project)
	deadline := time.Now().Add(timeout)
	for {
		out, err := exec.Command(bin, "status", "--all", "--json").Output()
		if err == nil {
			var statuses []runtimeStatus
			if json.Unmarshal(out, &statuses) == nil {
				best := ""
				var bestCreated int64
				for _, st := range statuses {
					if resolvePath(st.Workspace.CWD) != wantCWD || st.Session.ID == "" {
						continue
					}
					if st.Session.CreatedAtMS+1000 < start.UnixMilli() {
						continue
					}
					if st.Session.CreatedAtMS > bestCreated {
						bestCreated = st.Session.CreatedAtMS
						best = st.Session.ID
					}
				}
				if best != "" {
					return best
				}
			}
		}
		if time.Now().After(deadline) {
			return ""
		}
		time.Sleep(200 * time.Millisecond)
	}
}

func resolvePath(p string) string {
	abs, err := filepath.Abs(p)
	if err != nil {
		return p
	}
	if resolved, err := filepath.EvalSymlinks(abs); err == nil {
		return resolved
	}
	return abs
}
