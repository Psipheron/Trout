package main

import (
	"os"
	"path/filepath"
	"testing"
)

func withTempConfig(t *testing.T) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "config.json")
	orig := configFile
	configFile = path
	t.Cleanup(func() { configFile = orig })
	return path
}

func TestLoadConfigMigratesOldVoiceToKokoro(t *testing.T) {
	path := withTempConfig(t)
	if err := os.WriteFile(path, []byte(`{"voice_enabled":true,"voice_name":"alba"}`), 0600); err != nil {
		t.Fatal(err)
	}
	cfg, err := loadConfig()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.VoiceBackend != "kokoro" {
		t.Fatalf("backend = %q, want kokoro", cfg.VoiceBackend)
	}
	if cfg.VoiceName != "am_puck" {
		t.Fatalf("voice = %q, want am_puck", cfg.VoiceName)
	}
}

func TestLoadConfigKeepsExplicitPocketVoice(t *testing.T) {
	path := withTempConfig(t)
	if err := os.WriteFile(path, []byte(`{"voice_backend":"pocket","voice_name":"jane"}`), 0600); err != nil {
		t.Fatal(err)
	}
	cfg, err := loadConfig()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.VoiceBackend != "pocket" || cfg.VoiceName != "jane" {
		t.Fatalf("voice = %q/%q, want pocket/jane", cfg.VoiceBackend, cfg.VoiceName)
	}
}

func TestDictationHotkeyDefaultsAndRoundTrips(t *testing.T) {
	path := withTempConfig(t)
	if err := os.WriteFile(path, []byte(`{}`), 0600); err != nil {
		t.Fatal(err)
	}
	cfg, err := loadConfig()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.VoiceHotkey != defaultDictationHotkey {
		t.Fatalf("default hotkey = %q, want %q", cfg.VoiceHotkey, defaultDictationHotkey)
	}
	if cfg.VoiceHotkey != "f8" {
		t.Fatalf("unexpected default dictation key %q", cfg.VoiceHotkey)
	}

	if err := os.WriteFile(path, []byte(`{"voice_hotkey":"off"}`), 0600); err != nil {
		t.Fatal(err)
	}
	cfg, err = loadConfig()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.VoiceHotkey != "off" {
		t.Fatalf("explicit hotkey = %q, want off", cfg.VoiceHotkey)
	}
}

func TestEffectiveHotkeyFallsBackToDefault(t *testing.T) {
	if got := effectiveHotkey(nil); got != defaultDictationHotkey {
		t.Fatalf("nil cfg = %q, want %q", got, defaultDictationHotkey)
	}
	if got := effectiveHotkey(&Config{}); got != defaultDictationHotkey {
		t.Fatalf("empty cfg = %q, want %q", got, defaultDictationHotkey)
	}
	if got := effectiveHotkey(&Config{VoiceHotkey: "  cmd+shift+d  "}); got != "cmd+shift+d" {
		t.Fatalf("configured = %q, want cmd+shift+d", got)
	}
}

func TestCycleVoiceBackendResetsVoice(t *testing.T) {
	if got := cycleVoiceBackend("kokoro", true); got != "pocket" {
		t.Fatalf("forward = %q, want pocket", got)
	}
	if got := defaultVoiceName("pocket"); got != "alba" {
		t.Fatalf("pocket default = %q", got)
	}
	if got := defaultVoiceName("kokoro"); got != "am_puck" {
		t.Fatalf("kokoro default = %q", got)
	}
}
