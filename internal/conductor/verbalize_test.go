package conductor

import (
	"strings"
	"testing"
)

func TestVerbalizeTimes(t *testing.T) {
	cases := []struct{ in, want string }{
		{"Meet at 8:30.", "Meet at eight thirty."},
		{"Standup at 08:05.", "Standup at eight oh five."},
		{"Lunch at 12:00.", "Lunch at twelve o'clock."},
		{"Call at 3:04 PM.", "Call at three oh four p m."},
		{"Call at 3:04pm.", "Call at three oh four p m."},
		{"Call at 3:04 a.m. tomorrow.", "Call at three oh four a m tomorrow."},
		{"Late at 17:45.", "Late at five forty five p m."},
		{"Early at 00:30.", "Early at twelve thirty a m."},
		{"Window 8:30-9:00.", "Window eight thirty to nine o'clock."},
		{"Window 8:30 AM - 9:00 AM.", "Window eight thirty a m to nine o'clock a m."},
		{"Impossible 99:30 stays.", "Impossible 99:30 stays."},
		{"Version 1.2.3 stays.", "Version 1.2.3 stays."},
		{"No time here.", "No time here."},
	}
	for _, tc := range cases {
		if got := VerbalizeTimes(tc.in); got != tc.want {
			t.Errorf("VerbalizeTimes(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestVerbalizeTimesISO(t *testing.T) {
	got := VerbalizeTimes("Meeting 2025-12-24T08:30:00Z, then 2025-12-24T17:45:00-08:00.")
	want := "Meeting Wednesday 24 December 2025 at eight thirty, then Wednesday 24 December 2025 at five forty five p m."
	if got != want {
		t.Fatalf("VerbalizeTimes ISO = %q, want %q", got, want)
	}
}

func TestSpeakableVerbalizesTimes(t *testing.T) {
	got := Speakable("The meeting is at **8:30** in [the calendar](https://example.com).")
	if strings.Contains(got, "8:30") || !strings.Contains(got, "eight thirty") {
		t.Fatalf("Speakable did not verbalize the time: %q", got)
	}
}

func TestSpeechChunksVerbalizesTimes(t *testing.T) {
	chunks := SpeechChunks("The meeting starts at 8:30 and ends at 9:00.", 6)
	joined := strings.Join(chunks, " ")
	if strings.Contains(joined, "8:30") || strings.Contains(joined, "9:00") {
		t.Fatalf("SpeechChunks left numeric times: %q", chunks)
	}
	if !strings.Contains(joined, "eight thirty") || !strings.Contains(joined, "nine o'clock") {
		t.Fatalf("SpeechChunks = %q, want spoken times", chunks)
	}
}

func TestSpeechChunksDoesNotSplitClockTime(t *testing.T) {
	// Even an unrecognised/malformed time should not be cut at its colon.
	chunks := SpeechChunks("This is a long enough clause with an odd 99:30 value in it.", 4)
	for _, chunk := range chunks {
		if strings.HasSuffix(strings.TrimSpace(chunk), ":") {
			t.Fatalf("chunk split a colon time: %q", chunks)
		}
	}
}
