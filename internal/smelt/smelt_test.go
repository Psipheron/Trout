package smelt

import "testing"

func TestScreenName(t *testing.T) {
	if got := ScreenName("abc123"); got != "trout-abc123" {
		t.Fatalf("ScreenName = %q", got)
	}
}

func TestFindScreenOrSkip(t *testing.T) {
	if _, err := FindScreen(); err != nil {
		t.Skipf("screen not installed: %v", err)
	}
}
