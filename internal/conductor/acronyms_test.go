package conductor

import (
	"strings"
	"testing"
)

func TestSpellOutAcronyms(t *testing.T) {
	cases := []struct{ in, want string }{
		{"Enable TTS for the API.", "Enable T T S for the A P I."},
		{"OmLex is ready.", "O M Lex is ready."},
		{"The HTTPServer responded.", "The H T T P Server responded."},
		{"The BBCNews report aired.", "The B B C News report aired."},
		{"Call the APIs now.", "Call the A P I s now."},
		{"NASA and UNESCO stay words.", "NASA and UNESCO stay words."},
		{"YouTube and iPhone stay put.", "YouTube and iPhone stay put."},
		{"I met McDonald and DiCaprio.", "I met McDonald and DiCaprio."},
		{"Go home and wash up.", "Go home and wash up."},
		{"Plain prose has no acronyms.", "Plain prose has no acronyms."},
		{"A and I are words.", "A and I are words."},
		{"Lowercase only stays lower case.", "Lowercase only stays lower case."},
	}
	for _, tc := range cases {
		if got := SpellOutAcronyms(tc.in); got != tc.want {
			t.Errorf("SpellOutAcronyms(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestSpellOutAcronymsIsIdempotent(t *testing.T) {
	once := SpellOutAcronyms("Enable TTS and OmLex now.")
	twice := SpellOutAcronyms(once)
	if once != twice {
		t.Fatalf("not idempotent: %q then %q", once, twice)
	}
}

func TestSpeakableSpellsOutAcronyms(t *testing.T) {
	got := Speakable("Turn on **TTS** so OmLex can reply.")
	want := "Turn on T T S so O M Lex can reply."
	if got != want {
		t.Fatalf("Speakable = %q, want %q", got, want)
	}
}

func TestSpeechChunksSpellsOutAcronyms(t *testing.T) {
	chunks := SpeechChunks("The API is down and TTS will retry.", 6)
	joined := strings.Join(chunks, " ")
	want := "The A P I is down and T T S will retry."
	if joined != want {
		t.Fatalf("SpeechChunks joined = %q, want %q", joined, want)
	}
}

func TestSpeakableKeepsVerbalizedTimes(t *testing.T) {
	// Spell-out runs after verbalization, so "PM" must already be spoken
	// as "p m" and never become a spelled-out token.
	got := Speakable("The demo is at 3:04 PM.")
	want := "The demo is at three oh four p m."
	if got != want {
		t.Fatalf("Speakable = %q, want %q", got, want)
	}
}