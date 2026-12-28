package conductor

import (
	"reflect"
	"testing"
)

func TestLaunchArgsIncludesDictationHotkey(t *testing.T) {
	got := launchArgs("/tmp/voice.sock", "kokoro", "am_puck", "ctrl+alt+space")
	want := []string{
		"--socket", "/tmp/voice.sock",
		"--backend", "kokoro",
		"--voice", "am_puck",
		"--hotkey", "ctrl+alt+space",
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("launchArgs = %v, want %v", got, want)
	}
}

func TestLaunchArgsOmitsEmptyHotkey(t *testing.T) {
	got := launchArgs("/tmp/voice.sock", "pocket", "alba", "   ")
	want := []string{"--socket", "/tmp/voice.sock", "--backend", "pocket", "--voice", "alba"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("launchArgs = %v, want %v", got, want)
	}
}
