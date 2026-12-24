package smelt

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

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

func fakeScreen(t *testing.T, version string) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), "screen")
	script := "#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo 'Screen version " + version + " (test)'; exit 0; fi\nexit 0\n"
	if err := os.WriteFile(p, []byte(script), 0755); err != nil {
		t.Fatalf("write fake screen: %v", err)
	}
	return p
}

func envHas(env []string, want string) bool {
	for _, value := range env {
		if value == want {
			return true
		}
	}
	return false
}

func TestNewScreenCommandEnablesTruecolorOnScreen5(t *testing.T) {
	t.Setenv("SMELT_COLOR", "")
	bin := fakeScreen(t, "5.0.4")
	cmd, cleanup := newScreenCommand(bin, "trout-test", "/tmp/project", "smelt",
		"-C", "/tmp/project", "--prompt-file", "/tmp/prompt.md")
	defer cleanup()

	got := strings.Join(cmd.Args, " ")
	for _, want := range []string{
		"-T screen-256color -dmS trout-test smelt",
		"-C /tmp/project",
		"--prompt-file /tmp/prompt.md",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("command %q missing %q", got, want)
		}
	}
	if cmd.Dir != "/tmp/project" {
		t.Errorf("Dir = %q, want /tmp/project", cmd.Dir)
	}
	if !envHas(cmd.Env, "SMELT_COLOR=truecolor") {
		t.Errorf("SMELT_COLOR=truecolor missing from environment: %v", cmd.Env)
	}

	config := ""
	for i, arg := range cmd.Args {
		if arg == "-c" && i+1 < len(cmd.Args) {
			config = cmd.Args[i+1]
			break
		}
	}
	if config == "" {
		t.Fatalf("screen 5 command has no -c config: %v", cmd.Args)
	}
	data, err := os.ReadFile(config)
	if err != nil {
		t.Fatalf("read screen config: %v", err)
	}
	if !strings.Contains(string(data), "truecolor on") {
		t.Fatalf("screen config = %q, want truecolor on", data)
	}
}

func TestNewScreenCommandFallsBackTo256OnOldScreen(t *testing.T) {
	t.Setenv("SMELT_COLOR", "")
	bin := fakeScreen(t, "4.00.03")
	cmd, cleanup := newScreenCommand(bin, "trout-test", "/tmp/project", "smelt")
	defer cleanup()

	if strings.Contains(strings.Join(cmd.Args, " "), " -c ") {
		t.Fatalf("old screen should not receive a truecolor config: %v", cmd.Args)
	}
	if !envHas(cmd.Env, "SMELT_COLOR=256") {
		t.Errorf("SMELT_COLOR=256 missing from environment: %v", cmd.Env)
	}
}

func TestNewScreenCommandRespectsExplicitColorOverride(t *testing.T) {
	t.Setenv("SMELT_COLOR", "256")
	bin := fakeScreen(t, "5.0.4")
	cmd, cleanup := newScreenCommand(bin, "trout-test", "/tmp/project", "smelt")
	defer cleanup()
	if envHas(cmd.Env, "SMELT_COLOR=truecolor") {
		t.Fatal("explicit SMELT_COLOR override was replaced")
	}
}

func TestParseScreenMajorVersion(t *testing.T) {
	cases := map[string]int{
		"Screen version 5.0.4 (build on 2026-12-21)": 5,
		"Screen version 4.00.03 (FAU) 23-Oct-06":     4,
		"garbage":                                    0,
	}
	for input, want := range cases {
		if got := parseScreenMajorVersion(input); got != want {
			t.Errorf("parseScreenMajorVersion(%q) = %d, want %d", input, got, want)
		}
	}
}
