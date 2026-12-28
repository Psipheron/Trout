package main

import (
	"encoding/json"
	"os"
	"strings"
)

var configFile = dataPath("config.json")

type DaemonMode string

const (
	DaemonModeNightly    DaemonMode = "nightly"
	DaemonModeResponsive DaemonMode = "responsive"
	DaemonModeInstant    DaemonMode = "instant"
)

var providers = []string{"claude", "gemini", "groq", "local"}

var defaultModels = map[string]string{
	"claude": "claude-opus-4-7",
	"gemini": "gemini-2.5-pro",
	"groq":   "llama-3.3-70b-versatile",
	"local":  "llama3",
}

type Config struct {
	DaemonMode  DaemonMode `json:"daemon_mode"`
	NightlyTime string     `json:"nightly_time"`
	Provider    string     `json:"provider"`
	Model       string     `json:"model"`
	APIKey      string     `json:"api_key"`
	WorkDir     string     `json:"work_dir"`
	LocalURL    string     `json:"local_url"`

	// Tabs are the task-list tabs, in display order. Built-in tabs are always
	// present; users can append custom tabs with their own tool/model scope.
	Tabs []TabConfig `json:"tabs,omitempty"`

	// Email
	EmailMode     EmailMode `json:"email_mode"`
	EmailProvider string    `json:"email_provider"` // "smtp" | "gmail"
	FromAddr      string    `json:"from_addr"`

	// Gmail OAuth
	GmailClientID     string `json:"gmail_client_id"`
	GmailClientSecret string `json:"gmail_client_secret"`
	GmailPollEnabled  bool   `json:"gmail_poll_enabled"`

	// SMTP
	SMTPHost     string `json:"smtp_host"`
	SMTPPort     int    `json:"smtp_port"`
	SMTPUser     string `json:"smtp_user"`
	SMTPPassword string `json:"smtp_password"`

	// Outbound notifications, fired when the agent posts a new comment.
	NotifyWebhookURL    string `json:"notify_webhook_url"`
	NotifyWebhookFormat string `json:"notify_webhook_format"` // "slack" | "discord" | "generic"

	// Voice conductor. The Swift trout-voice helper owns FluidAudio ASR/TTS;
	// Trout talks to it over a Unix socket. Empty paths mean auto-detect.
	VoiceEnabled bool   `json:"voice_enabled"`
	VoiceBackend string `json:"voice_backend"` // "pocket" | "kokoro"
	VoiceBinary  string `json:"voice_binary"`
	VoiceSocket  string `json:"voice_socket"`
	VoiceName    string `json:"voice_name"`
	// VoiceHotkey opens the floating dictation overlay from any app. "off"
	// disables it.
	VoiceHotkey string `json:"voice_hotkey"`
}

// defaultDictationHotkey is a bare function key: it does not collide with
// macOS input-source switching (Control+Space) or with typing. Users whose
// top row is set to media keys can change it (e.g. "f6") or enable "Use F1,
// F2, etc. keys as standard function keys".
const defaultDictationHotkey = "f8"

func defaultConfig() *Config {
	return &Config{
		DaemonMode:          DaemonModeNightly,
		NightlyTime:         "23:00",
		Provider:            "claude",
		Model:               defaultModels["claude"],
		WorkDir:             defaultWorkspace(),
		LocalURL:            "http://localhost:11434",
		EmailMode:           EmailModeSummaryOnly,
		EmailProvider:       "smtp",
		SMTPPort:            587,
		NotifyWebhookFormat: "generic",
		VoiceBackend:        "kokoro",
		VoiceName:           "am_puck",
		VoiceHotkey:         defaultDictationHotkey,
		Tabs:                defaultTabs(),
	}
}

func loadConfig() (*Config, error) {
	data, err := os.ReadFile(configFile)
	if err != nil {
		if os.IsNotExist(err) {
			return defaultConfig(), nil
		}
		return nil, err
	}
	cfg := defaultConfig()
	if err := json.Unmarshal(data, cfg); err != nil {
		return nil, err
	}
	// Migrate configs written before the backend became selectable. Existing
	// users who never chose a voice get the Kokoro default Trout now ships;
	// explicitly chosen PocketTTS voices are left alone.
	if cfg.VoiceBackend == "" {
		cfg.VoiceBackend = "kokoro"
	}
	if cfg.VoiceName == "" || (cfg.VoiceBackend == "kokoro" && cfg.VoiceName == "alba") {
		cfg.VoiceName = defaultVoiceName(cfg.VoiceBackend)
	}
	// An empty hotkey means the field predates dictation; keep the default
	// rather than silently disabling the global shortcut.
	if strings.TrimSpace(cfg.VoiceHotkey) == "" {
		cfg.VoiceHotkey = defaultDictationHotkey
	}
	cfg.Tabs = normalizeTabs(cfg.Tabs)
	return cfg, nil
}

func defaultVoiceName(backend string) string {
	if backend == "kokoro" {
		return "am_puck"
	}
	return "alba"
}

func saveConfig(cfg *Config) error {
	cfg.Tabs = normalizeTabs(cfg.Tabs)
	data, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return err
	}
	return atomicWriteFile(configFile, data, 0600)
}
