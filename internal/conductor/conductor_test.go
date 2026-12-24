package conductor

import (
	"bufio"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestClientSpeaksAndReceivesEOU(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	accepted := make(chan net.Conn, 1)
	go func() {
		conn, err := ln.Accept()
		if err == nil {
			accepted <- conn
		}
	}()
	conn, err := net.Dial("tcp", ln.Addr().String())
	if err != nil {
		t.Fatalf("Dial: %v", err)
	}
	client := newClient(conn)
	defer client.Close()
	daemonConn := <-accepted
	defer daemonConn.Close()
	reader := bufio.NewReader(daemonConn)

	if err := client.Speak("Hello there"); err != nil {
		t.Fatalf("Speak: %v", err)
	}

	cmd, err := ReadCommand(reader)
	if err != nil {
		t.Fatalf("ReadCommand: %v", err)
	}
	if cmd.Type != CommandSpeak || cmd.Text != "Hello there" {
		t.Fatalf("command = %+v", cmd)
	}

	enabled := true
	if err := client.SetListening(enabled); err != nil {
		t.Fatalf("SetListening: %v", err)
	}
	cmd, err = ReadCommand(reader)
	if err != nil {
		t.Fatalf("ReadCommand listen: %v", err)
	}
	if cmd.Type != CommandListen || cmd.Enabled == nil || !*cmd.Enabled {
		t.Fatalf("listen command = %+v", cmd)
	}

	if err := client.SpeakWithVoice("A reply.", "alba"); err != nil {
		t.Fatalf("SpeakWithVoice: %v", err)
	}
	cmd, err = ReadCommand(reader)
	if err != nil {
		t.Fatalf("ReadCommand voice: %v", err)
	}
	if cmd.Type != CommandSpeak || cmd.Voice != "alba" || cmd.Text != "A reply." {
		t.Fatalf("voice command = %+v", cmd)
	}

	if err := client.EndSpeech(); err != nil {
		t.Fatalf("EndSpeech: %v", err)
	}
	cmd, err = ReadCommand(reader)
	if err != nil {
		t.Fatalf("ReadCommand end: %v", err)
	}
	if cmd.Type != CommandSpeakEnd {
		t.Fatalf("end command = %+v", cmd)
	}

	if err := WriteEvent(daemonConn, Event{Type: EventEOU, Text: "what is on my calendar"}); err != nil {
		t.Fatalf("WriteEvent: %v", err)
	}
	select {
	case ev := <-client.Events():
		if ev.Type != EventEOU || ev.Text != "what is on my calendar" {
			t.Fatalf("event = %+v", ev)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for event")
	}
}

func TestEnsureDaemonUsesExistingSocket(t *testing.T) {
	dir := t.TempDir()
	socket := filepath.Join(dir, "voice.sock")
	ln, err := net.Listen("unix", socket)
	if err != nil {
		t.Skipf("unix sockets unavailable: %v", err)
	}
	defer ln.Close()

	accepted := make(chan net.Conn, 1)
	go func() {
		conn, err := ln.Accept()
		if err == nil {
			accepted <- conn
		}
	}()

	client, err := EnsureDaemon(socket, "/nonexistent/trout-voice", time.Second)
	if err != nil {
		t.Fatalf("EnsureDaemon: %v", err)
	}
	defer client.Close()
	select {
	case conn := <-accepted:
		conn.Close()
	case <-time.After(2 * time.Second):
		t.Fatal("helper connection was not accepted")
	}
}

func TestProtocolRoundTrip(t *testing.T) {
	var buf strings.Builder
	if err := WriteCommand(&buf, Command{Type: CommandStop}); err != nil {
		t.Fatal(err)
	}
	cmd, err := ReadCommand(bufio.NewReader(strings.NewReader(buf.String())))
	if err != nil {
		t.Fatal(err)
	}
	if cmd.Type != CommandStop {
		t.Fatalf("type = %q", cmd.Type)
	}
}

func TestChunkerFlushesSentencesAndClauses(t *testing.T) {
	c := NewChunker(5)
	got := c.Write("Sure, I can check that. The calendar is clear tomorrow, ")
	want := []string{"Sure, I can check that.", "The calendar is clear tomorrow,"}
	if len(got) != len(want) {
		t.Fatalf("chunks = %q, want %q", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("chunk %d = %q, want %q", i, got[i], want[i])
		}
	}
	if tail := c.Flush(); tail != "" {
		t.Fatalf("tail = %q, want empty", tail)
	}
}

func TestSpeechChunksAndSpeakable(t *testing.T) {
	text := Speakable("## Done\n\nI created **three** tasks in [Trout](https://example.com).\n\n```go\nfmt.Println(\"not spoken\")\n```\n\nAnything else?")
	if strings.Contains(text, "not spoken") || strings.Contains(text, "**") || strings.Contains(text, "https://") {
		t.Fatalf("Speakable left markdown/code: %q", text)
	}
	chunks := SpeechChunks(text, 6)
	if len(chunks) < 2 {
		t.Fatalf("SpeechChunks = %q, want at least two clauses", chunks)
	}
	for _, chunk := range chunks {
		if strings.TrimSpace(chunk) == "" {
			t.Fatalf("empty chunk in %q", chunks)
		}
	}
}

func TestConversationTrimsOldest(t *testing.T) {
	c := NewConversation(2)
	c.Add("user", "one")
	c.Add("assistant", "two")
	c.Add("user", "three")
	msgs := c.Messages()
	if len(msgs) != 2 || msgs[0].Text != "two" || msgs[1].Text != "three" {
		t.Fatalf("messages = %+v", msgs)
	}
	c.Reset()
	if len(c.Messages()) != 0 {
		t.Fatal("Reset did not clear history")
	}
}

func TestDefaultSocketPathUsesTaskAgentDir(t *testing.T) {
	t.Setenv(SocketEnv, "")
	home, err := os.UserHomeDir()
	if err != nil {
		t.Skip("no home dir")
	}
	want := filepath.Join(home, ".task-agent", "voice.sock")
	if got := DefaultSocketPath(); got != want {
		t.Fatalf("socket = %q, want %q", got, want)
	}
	t.Setenv(SocketEnv, "~/custom.sock")
	if got := DefaultSocketPath(); got != filepath.Join(home, "custom.sock") {
		t.Fatalf("override = %q", got)
	}
	if got := ExpandPath("~"); got != home {
		t.Fatalf("ExpandPath(~) = %q, want %q", got, home)
	}
}
