// Package conductor bridges Trout's Go conductor to a local Swift audio
// sidecar. The sidecar owns the microphone, FluidAudio's Parakeet streaming
// ASR, and PocketTTS; this package speaks newline-delimited JSON with it over
// a Unix domain socket. No audio or model code lives in the Go process.
package conductor

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
)

// Event types emitted by the Swift sidecar.
const (
	EventReady   = "ready"
	EventPartial = "partial"
	EventEOU     = "eou"
	EventStatus  = "status"
	EventLevel   = "level"
	EventSpoken  = "spoken"
	EventError   = "error"
	EventDictate = "dictate" // global-hotkey dictation started/stopped
	EventHotkey  = "hotkey"  // registered shortcut (or why it is unavailable)
)

// Command types sent to the Swift sidecar.
const (
	CommandSpeak    = "speak"
	CommandSpeakEnd = "speak_end"
	CommandStop     = "stop"
	CommandListen   = "listen"
	CommandPing     = "ping"
	CommandShutdown = "shutdown"
)

// Event is one sidecar -> Go message.
type Event struct {
	Type    string  `json:"type"`
	Text    string  `json:"text,omitempty"`
	State   string  `json:"state,omitempty"`
	Message string  `json:"message,omitempty"`
	RMS     float64 `json:"rms,omitempty"`
	Backend string  `json:"backend,omitempty"`
}

// Command is one Go -> sidecar message.
type Command struct {
	Type    string `json:"type"`
	Text    string `json:"text,omitempty"`
	Enabled *bool  `json:"enabled,omitempty"`
	Voice   string `json:"voice,omitempty"`
}

// WriteEvent writes one JSON event followed by a newline.
func WriteEvent(w io.Writer, e Event) error {
	return writeLine(w, e)
}

// ReadEvent reads one newline-delimited JSON event.
func ReadEvent(r *bufio.Reader) (Event, error) {
	var e Event
	line, err := r.ReadBytes('\n')
	if err != nil && len(line) == 0 {
		return e, err
	}
	if err := json.Unmarshal(line, &e); err != nil {
		return e, fmt.Errorf("conductor event: %w", err)
	}
	return e, nil
}

// WriteCommand writes one JSON command followed by a newline.
func WriteCommand(w io.Writer, c Command) error {
	return writeLine(w, c)
}

// ReadCommand reads one newline-delimited JSON command.
func ReadCommand(r *bufio.Reader) (Command, error) {
	var c Command
	line, err := r.ReadBytes('\n')
	if err != nil && len(line) == 0 {
		return c, err
	}
	if err := json.Unmarshal(line, &c); err != nil {
		return c, fmt.Errorf("conductor command: %w", err)
	}
	return c, nil
}

func writeLine(w io.Writer, v any) error {
	data, err := json.Marshal(v)
	if err != nil {
		return err
	}
	data = append(data, '\n')
	_, err = w.Write(data)
	return err
}
