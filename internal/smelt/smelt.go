// Package smelt manages background smelt sessions for trout.
package smelt

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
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

// FindScreen locates the screen multiplexer. Prefer screen 5+ when present:
// macOS ships screen 4.00.03, which collapses truecolor and 256-color output
// to 16 colors.
func FindScreen() (string, error) {
	var candidates []string
	seen := map[string]bool{}
	add := func(p string) {
		if p == "" || seen[p] {
			return
		}
		seen[p] = true
		candidates = append(candidates, p)
	}
	for _, p := range []string{"/opt/homebrew/bin/screen", "/usr/local/bin/screen"} {
		if info, err := os.Stat(p); err == nil && !info.IsDir() {
			add(p)
		}
	}
	if p, err := exec.LookPath("screen"); err == nil {
		add(p)
	}
	if len(candidates) == 0 {
		return "", fmt.Errorf("screen binary not found — install GNU screen 5+ to run background smelt sessions")
	}
	for _, p := range candidates {
		if screenMajorVersion(p) >= 5 {
			return p, nil
		}
	}
	return candidates[0], nil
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

const screenTerm = "screen-256color"

// StartScreen launches smelt inside a detached screen session. smelt gets a
// real PTY, so attaching later shows the live TUI and allows steering. The
// control server lets the conductor cancel, re-prompt, and tail the session.
func StartScreen(screenBin, smeltBin, name, project, promptPath, model string) (string, error) {
	_ = exec.Command(screenBin, "-S", name, "-X", "quit").Run()
	args := []string{"-C", project, "--control", "--prompt-file", promptPath}
	if model = strings.TrimSpace(model); model != "" {
		args = append(args, "-m", model)
	}
	cmd, cleanup := newScreenCommand(screenBin, name, project, smeltBin, args...)
	defer cleanup()
	out, err := cmd.CombinedOutput()
	return strings.TrimSpace(string(out)), err
}

// StartResumeScreen reopens a saved smelt session inside a detached screen
// session. Running resumes through screen too keeps Ctrl-A D available; the
// TUI can be detached without quitting smelt.
func StartResumeScreen(screenBin, smeltBin, name, project, sessionID string) (string, error) {
	_ = exec.Command(screenBin, "-S", name, "-X", "quit").Run()
	cmd, cleanup := newScreenCommand(screenBin, name, project, smeltBin, "-C", project, "--control", "-r", sessionID)
	defer cleanup()
	out, err := cmd.CombinedOutput()
	return strings.TrimSpace(string(out)), err
}

// newScreenCommand starts a detached screen window. Screen 5 gets an explicit
// `truecolor on` config and SMELT_COLOR=truecolor; older screens fall back to a
// 256-color request (macOS's screen 4.00.03 still reduces that to 16 colors).
func newScreenCommand(screenBin, name, project, smeltBin string, smeltArgs ...string) (*exec.Cmd, func()) {
	args := []string{}
	cleanup := func() {}
	truecolor := screenMajorVersion(screenBin) >= 5
	if truecolor {
		if rc, rcCleanup, ok := truecolorScreenConfig(); ok {
			args = append(args, "-c", rc)
			cleanup = rcCleanup
		} else {
			truecolor = false
		}
	}
	args = append(args, "-T", screenTerm, "-dmS", name, smeltBin)
	args = append(args, smeltArgs...)
	cmd := exec.Command(screenBin, args...)
	cmd.Dir = project
	cmd.Env = os.Environ()
	if os.Getenv("SMELT_COLOR") == "" {
		if truecolor {
			cmd.Env = append(cmd.Env, "SMELT_COLOR=truecolor")
		} else {
			cmd.Env = append(cmd.Env, "SMELT_COLOR=256")
		}
	}
	return cmd, cleanup
}

// truecolorScreenConfig returns a stable screenrc enabling truecolor. It must
// outlive the screen command: screen forks before reading the file, so deleting
// it immediately after CombinedOutput can make the child exit.
func truecolorScreenConfig() (string, func(), bool) {
	path := filepath.Join(os.TempDir(), "trout-screenrc")
	const content = "truecolor on\n"
	if data, err := os.ReadFile(path); err == nil && string(data) == content {
		return path, func() {}, true
	}
	if err := os.WriteFile(path, []byte(content), 0600); err != nil {
		return "", func() {}, false
	}
	return path, func() {}, true
}

// screenMajorVersion returns the major version reported by `screen
// --version`, or 0 when it cannot be determined.
func screenMajorVersion(screenBin string) int {
	out, err := exec.Command(screenBin, "--version").Output()
	if err != nil {
		return 0
	}
	return parseScreenMajorVersion(string(out))
}

func parseScreenMajorVersion(output string) int {
	fields := strings.Fields(output)
	for i, field := range fields {
		if field != "version" || i+1 >= len(fields) {
			continue
		}
		major := strings.SplitN(fields[i+1], ".", 2)[0]
		n, _ := strconv.Atoi(major)
		return n
	}
	return 0
}

// AttachCommand returns the command that attaches to a screen session.
func AttachCommand(name string) (*exec.Cmd, error) {
	screen, err := FindScreen()
	if err != nil {
		return nil, err
	}
	return exec.Command(screen, "-r", name), nil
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
