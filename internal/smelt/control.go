package smelt

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os/exec"
	"strings"
	"time"
)

// SessionInfo is the subset of `smelt session list --json` that Trout needs
// to tell whether a delegated coding agent is still live.
type SessionInfo struct {
	PID      int    `json:"pid"`
	State    string `json:"state"`
	Reason   string `json:"reason"`
	Activity struct {
		Turn             *int `json:"turn"`
		LastFinishedTurn *int `json:"last_finished_turn"`
		Queued           int  `json:"queued"`
		HistoryCount     int  `json:"history_count"`
	} `json:"activity"`
	Workspace struct {
		CWD     string `json:"cwd"`
		Root    string `json:"root"`
		Project string `json:"project"`
	} `json:"workspace"`
	Session struct {
		ID          string `json:"id"`
		CreatedAtMS int64  `json:"created_at_ms"`
	} `json:"session"`
}

// Message is one semantic user or assistant row from `smelt session get
// <id> messages`. Tool calls and model reasoning are not included.
type Message struct {
	Role string `json:"role"`
	Text string `json:"text"`
}

// TailEvent is one line from `smelt session watch <id> --events --json`. The
// event name lets callers keep assistant text while dropping tool commands,
// approvals, usage counters, and any model reasoning.
type TailEvent struct {
	Event    string `json:"event"`
	Turn     int    `json:"turn"`
	Text     string `json:"text"`
	Tool     string `json:"tool"`
	Outcome  string `json:"outcome"`
	Rejected bool   `json:"rejected"`
}

// ListSessions returns the live smelt sessions on this machine.
func ListSessions() ([]SessionInfo, error) {
	out, err := runSmelt("session", "list", "--json")
	if err != nil {
		return nil, err
	}
	var payload struct {
		Sessions []SessionInfo `json:"sessions"`
	}
	if err := json.Unmarshal(out, &payload); err != nil {
		return nil, fmt.Errorf("parse smelt session list: %w", err)
	}
	return payload.Sessions, nil
}

// FindSession resolves a full session id or an 8+ character prefix.
func FindSession(id string) (*SessionInfo, error) {
	id = strings.TrimSpace(id)
	if id == "" {
		return nil, fmt.Errorf("session id is required")
	}
	sessions, err := ListSessions()
	if err != nil {
		return nil, err
	}
	var matches []SessionInfo
	for _, session := range sessions {
		switch {
		case session.Session.ID == id:
			return &session, nil
		case len(id) >= 8 && strings.HasPrefix(session.Session.ID, id):
			matches = append(matches, session)
		}
	}
	if len(matches) == 0 {
		return nil, fmt.Errorf("no live smelt session matches %q", id)
	}
	best := matches[0]
	for _, session := range matches[1:] {
		if session.Session.CreatedAtMS > best.Session.CreatedAtMS {
			best = session
		}
	}
	return &best, nil
}

// FindSessionForProject returns the most recent live session in project.
func FindSessionForProject(project string) (*SessionInfo, error) {
	want := resolvePath(project)
	sessions, err := ListSessions()
	if err != nil {
		return nil, err
	}
	var best *SessionInfo
	for i := range sessions {
		session := &sessions[i]
		cwd := resolvePath(session.Workspace.CWD)
		root := resolvePath(session.Workspace.Root)
		if cwd != want && root != want {
			continue
		}
		if best == nil || session.Session.CreatedAtMS > best.Session.CreatedAtMS {
			best = session
		}
	}
	if best == nil {
		return nil, fmt.Errorf("no live smelt session in %s", project)
	}
	return best, nil
}

// WaitForLive polls until the session appears in the live session list.
func WaitForLive(id string, timeout time.Duration) bool {
	if strings.TrimSpace(id) == "" {
		return false
	}
	deadline := time.Now().Add(timeout)
	for {
		if _, err := FindSession(id); err == nil {
			return true
		}
		if time.Now().After(deadline) {
			return false
		}
		time.Sleep(100 * time.Millisecond)
	}
}

// SessionLast returns the latest completed assistant text.
func SessionLast(id string) (string, error) {
	out, err := runSmelt("session", "last", strings.TrimSpace(id), "--json")
	if err != nil {
		return "", err
	}
	text := strings.TrimSpace(string(out))
	if text == "" || text == "null" {
		return "", nil
	}
	var spoken string
	if err := json.Unmarshal(out, &spoken); err == nil {
		return spoken, nil
	}
	return strings.Trim(text, "\""), nil
}

// SessionMessages returns up to limit recent semantic messages.
func SessionMessages(id string, limit int) ([]Message, error) {
	if limit <= 0 {
		limit = 8
	}
	if limit > 50 {
		limit = 50
	}
	out, err := runSmelt("session", "get", strings.TrimSpace(id), "messages",
		"--last", fmt.Sprint(limit), "--view", "display", "--json")
	if err != nil {
		return nil, err
	}
	var payload struct {
		Rows []Message `json:"rows"`
	}
	if err := json.Unmarshal(out, &payload); err != nil {
		return nil, fmt.Errorf("parse smelt messages: %w", err)
	}
	return payload.Rows, nil
}

// SendSessionPrompt queues a literal prompt for the session.
func SendSessionPrompt(id, prompt string) error {
	out, err := runSmeltStdin(prompt, "session", "send", strings.TrimSpace(id), "-", "--json")
	if err != nil {
		return err
	}
	var payload struct {
		Submission string `json:"submission"`
		Accepted   bool   `json:"accepted"`
	}
	if json.Unmarshal(out, &payload) == nil && !payload.Accepted {
		return fmt.Errorf("smelt did not accept the prompt: %s", strings.TrimSpace(string(out)))
	}
	return nil
}

// SteerSessionPrompt steers the currently active turn without cancelling it.
func SteerSessionPrompt(id, prompt string) error {
	_, err := runSmeltStdin(prompt, "session", "steer", strings.TrimSpace(id), "-", "--json")
	return err
}

// CancelSessionTurn cancels the session's active turn. An idle session is a
// no-op, not an error.
func CancelSessionTurn(id string) (string, error) {
	out, err := runSmelt("session", "cancel", strings.TrimSpace(id), "--json")
	text := strings.TrimSpace(string(out))
	if err != nil {
		if strings.Contains(strings.ToLower(text), "no active turn") {
			return text, nil
		}
		return text, err
	}
	return text, nil
}

// SessionAcceptsControl reports whether a live session is running with
// --control. Older Trout sessions were started without it, so they can be
// read from storage but not cancelled or prompted until they are resumed.
func SessionAcceptsControl(id string) bool {
	_, err := TailSessionEvents(id, 150*time.Millisecond)
	return err == nil
}

// TailSessionEvents listens to live turn events for a short window and
// returns them. A deadline with no events is not an error.
func TailSessionEvents(id string, window time.Duration) ([]TailEvent, error) {
	id = strings.TrimSpace(id)
	if id == "" {
		return nil, fmt.Errorf("session id is required")
	}
	if window <= 0 {
		window = 800 * time.Millisecond
	}
	bin, err := FindBinary()
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), window)
	defer cancel()
	cmd := exec.CommandContext(ctx, bin, "session", "watch", id, "--events", "--json")
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	runErr := cmd.Run()
	if ctx.Err() == context.DeadlineExceeded {
		runErr = nil
	}
	if runErr != nil && stdout.Len() == 0 {
		msg := strings.TrimSpace(stderr.String())
		if msg == "" {
			msg = runErr.Error()
		}
		return nil, fmt.Errorf("watch smelt session: %s", msg)
	}
	var events []TailEvent
	scanner := bufio.NewScanner(&stdout)
	scanner.Buffer(make([]byte, 0, 4096), 256*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		var event TailEvent
		if json.Unmarshal([]byte(line), &event) == nil {
			events = append(events, event)
		}
	}
	return events, nil
}

// StopScreen closes a detached screen session. A missing session is a no-op.
func StopScreen(name string) error {
	name = strings.TrimSpace(name)
	if name == "" {
		return nil
	}
	screen, err := FindScreen()
	if err != nil {
		return err
	}
	out, err := exec.Command(screen, "-S", name, "-X", "quit").CombinedOutput()
	if err != nil && !strings.Contains(strings.ToLower(string(out)), "no screen session") {
		msg := strings.TrimSpace(string(out))
		if msg == "" {
			msg = err.Error()
		}
		return fmt.Errorf("stop screen %s: %s", name, msg)
	}
	return nil
}

func runSmelt(args ...string) ([]byte, error) {
	bin, err := FindBinary()
	if err != nil {
		return nil, err
	}
	out, err := exec.Command(bin, args...).CombinedOutput()
	if err != nil {
		return out, smeltCommandError(args, out, err)
	}
	return out, nil
}

func runSmeltStdin(stdin string, args ...string) ([]byte, error) {
	bin, err := FindBinary()
	if err != nil {
		return nil, err
	}
	cmd := exec.Command(bin, args...)
	cmd.Stdin = strings.NewReader(stdin)
	out, err := cmd.CombinedOutput()
	if err != nil {
		return out, smeltCommandError(args, out, err)
	}
	return out, nil
}

func smeltCommandError(args []string, out []byte, err error) error {
	msg := strings.TrimSpace(string(out))
	if msg == "" {
		msg = err.Error()
	}
	label := "smelt"
	if len(args) > 0 {
		label += " " + args[0]
	}
	if len(args) > 1 {
		label += " " + args[1]
	}
	return fmt.Errorf("%s: %s", label, msg)
}
