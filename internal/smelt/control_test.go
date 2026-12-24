package smelt

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func fakeSmelt(t *testing.T) {
	t.Helper()
	dir := t.TempDir()
	capture := filepath.Join(dir, "stdin.txt")
	script := `#!/bin/sh
case "$1 $2" in
  "session list")
    cat <<'JSON'
{"sessions":[{"pid":42,"state":"busy","activity":{"turn":3,"last_finished_turn":2,"queued":1,"history_count":8},"workspace":{"cwd":"/tmp/project","root":"/tmp/project"},"session":{"id":"abc123456789","created_at_ms":1000}}]}
JSON
    ;;
  "session last")
    printf '"Latest assistant text"'
    ;;
  "session get")
    cat <<'JSON'
{"rows":[{"role":"user","text":"do the thing"},{"role":"assistant","text":"I am doing the thing."}]}
JSON
    ;;
  "session send")
    cat > "$SMELT_CAPTURE"
    printf '{"submission":"sub_1","accepted":true}'
    ;;
  "session cancel")
    printf '{"accepted":true}'
    ;;
  "session watch")
    printf '%s\n' '{"event":"text","turn":3,"text":"Working on it."}' '{"event":"tool_started","turn":3,"tool":"bash"}'
    ;;
esac
`
	if err := os.WriteFile(filepath.Join(dir, "smelt"), []byte(script), 0700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("SMELT_CAPTURE", capture)
}

func TestSessionControlHelpers(t *testing.T) {
	fakeSmelt(t)

	sessions, err := ListSessions()
	if err != nil {
		t.Fatal(err)
	}
	if len(sessions) != 1 || sessions[0].Session.ID != "abc123456789" || sessions[0].State != "busy" {
		t.Fatalf("sessions = %+v", sessions)
	}
	session, err := FindSession("abc12345")
	if err != nil || session.PID != 42 {
		t.Fatalf("FindSession = %+v, %v", session, err)
	}
	if !WaitForLive("abc123456789", time.Second) {
		t.Fatal("WaitForLive = false")
	}
	last, err := SessionLast("abc123456789")
	if err != nil || last != "Latest assistant text" {
		t.Fatalf("SessionLast = %q, %v", last, err)
	}
	messages, err := SessionMessages("abc123456789", 5)
	if err != nil || len(messages) != 2 || messages[1].Text != "I am doing the thing." {
		t.Fatalf("SessionMessages = %+v, %v", messages, err)
	}
	if err := SendSessionPrompt("abc123456789", "new instruction"); err != nil {
		t.Fatal(err)
	}
	captured, err := os.ReadFile(os.Getenv("SMELT_CAPTURE"))
	if err != nil || string(captured) != "new instruction" {
		t.Fatalf("captured prompt = %q, %v", captured, err)
	}
	if _, err := CancelSessionTurn("abc123456789"); err != nil {
		t.Fatal(err)
	}
}

func TestTailSessionEventsKeepsTextAndToolNames(t *testing.T) {
	fakeSmelt(t)
	events, err := TailSessionEvents("abc123456789", time.Second)
	if err != nil {
		t.Fatal(err)
	}
	if len(events) != 2 {
		t.Fatalf("events = %+v", events)
	}
	if events[0].Event != "text" || !strings.Contains(events[0].Text, "Working") {
		t.Fatalf("text event = %+v", events[0])
	}
	if events[1].Event != "tool_started" || events[1].Tool != "bash" {
		t.Fatalf("tool event = %+v", events[1])
	}
}
