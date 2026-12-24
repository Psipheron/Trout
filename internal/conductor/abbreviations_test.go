package conductor

import (
	"strings"
	"testing"
)

func TestExpandAbbreviations(t *testing.T) {
	cases := []struct{ in, want string }{
		{"I met Mr. McDonald and Dr. Tatum.", "I met Mister McDonald and Doctor Tatum."},
		{"Mrs. Smith and Ms. Jones arrived.", "Missus Smith and Miz Jones arrived."},
		{"John F. Kennedy spoke.", "John F Kennedy spoke."},
		{"Use e.g. the first option, etc.", "Use for example the first option, etcetera"},
		{"No. 5 is ready.", "number 5 is ready."},
		{"The U.S. economy grew.", "The U S economy grew."},
		{"Prof. Rivera and Capt. Lee.", "Professor Rivera and Captain Lee."},
		{"No period here", "No period here"},
	}
	for _, tc := range cases {
		if got := ExpandAbbreviations(tc.in); got != tc.want {
			t.Errorf("ExpandAbbreviations(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestSpeakableExpandsTitlesBeforeSpeech(t *testing.T) {
	got := Speakable("Call Mr. McDonald and Dr. Tatum at 8:30.")
	want := "Call Mister McDonald and Doctor Tatum at eight thirty."
	if got != want {
		t.Fatalf("Speakable = %q, want %q", got, want)
	}
}

func TestSpeechChunksDoesNotSplitAfterTitle(t *testing.T) {
	chunks := SpeechChunks("I met Mr. McDonald and Dr. Tatum. They agreed on the plan.", 2)
	if len(chunks) == 0 {
		t.Fatal("no chunks")
	}
	if chunks[0] != "I met Mister McDonald and Doctor Tatum." {
		t.Fatalf("first chunk = %q", chunks[0])
	}
}

func TestChunkerKeepsTitleAbbreviationsTogether(t *testing.T) {
	chunker := NewChunker(2)
	chunks := chunker.Write("Mr. McDonald met Dr. Tatum. They agreed.")
	if len(chunks) == 0 {
		t.Fatal("no chunks")
	}
	if chunks[0] != "Mr. McDonald met Dr. Tatum." {
		t.Fatalf("first chunk = %q", chunks[0])
	}
	if strings.HasPrefix(chunks[0], "Mr.") && len(chunks[0]) < 5 {
		t.Fatalf("split after title: %q", chunks)
	}
}
