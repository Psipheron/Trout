package conductor

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

const (
	// SocketEnv overrides the default voice daemon socket path.
	SocketEnv = "TROUT_VOICE_SOCKET"
	// BinaryEnv overrides the voice daemon executable path.
	BinaryEnv = "TROUT_VOICE_BIN"
)

// DefaultSocketPath returns the Unix socket the Swift sidecar listens on.
// Trout keeps all of its data in ~/.task-agent, so the socket lives there too
// rather than in a separate ~/.trout directory.
func DefaultSocketPath() string {
	if p := strings.TrimSpace(os.Getenv(SocketEnv)); p != "" {
		return ExpandPath(p)
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return filepath.Join(os.TempDir(), "trout-voice.sock")
	}
	return filepath.Join(home, ".task-agent", "voice.sock")
}

// DefaultBinaryPath locates the compiled Swift `trout-voice` helper. It checks
// the override env var, then next to the Trout binary, then a source checkout's
// SwiftPM build directory, then PATH.
func DefaultBinaryPath() string {
	if p := strings.TrimSpace(os.Getenv(BinaryEnv)); p != "" {
		if abs, err := filepath.Abs(ExpandPath(p)); err == nil {
			return abs
		}
		return ExpandPath(p)
	}

	var roots []string
	if exe, err := os.Executable(); err == nil {
		if resolved, err := filepath.EvalSymlinks(exe); err == nil {
			exe = resolved
		}
		roots = append(roots, filepath.Dir(exe))
	}
	if cwd, err := os.Getwd(); err == nil {
		roots = append(roots, cwd)
	}

	relatives := []string{
		"trout-voice",
		filepath.Join("voice", ".build", "release", "trout-voice"),
		filepath.Join("voice", ".build", "debug", "trout-voice"),
		filepath.Join(".build", "release", "trout-voice"),
		filepath.Join(".build", "debug", "trout-voice"),
	}
	for _, root := range roots {
		for _, rel := range relatives {
			p := filepath.Join(root, rel)
			if info, err := os.Stat(p); err == nil && !info.IsDir() {
				return p
			}
		}
	}
	if p, err := exec.LookPath("trout-voice"); err == nil {
		return p
	}
	return ""
}

// LaunchOptions configures the optional voice helper process.
type LaunchOptions struct {
	SocketPath string
	BinaryPath string
	Backend    string // "pocket" | "kokoro"
	Voice      string
	// Hotkey is the system-wide dictation shortcut, e.g. "ctrl+alt+space" or
	// "off". It is registered by the helper when it starts.
	Hotkey  string
	Timeout time.Duration
	// Restart shuts down an existing helper first. Used when the configured TTS
	// backend changed, because the backend is selected when the helper starts.
	Restart bool
}

// EnsureDaemon returns a live client, starting the Swift helper first if the
// socket is not accepting connections. The helper is detached so it keeps the
// FluidAudio models warm between Trout restarts.
func EnsureDaemon(socketPath, binaryPath string, timeout time.Duration) (*Client, error) {
	return EnsureDaemonWithOptions(LaunchOptions{
		SocketPath: socketPath,
		BinaryPath: binaryPath,
		Timeout:    timeout,
	})
}

// EnsureDaemonWithOptions is EnsureDaemon with backend/voice selection and an
// optional restart when the TTS backend changes.
func EnsureDaemonWithOptions(opts LaunchOptions) (*Client, error) {
	socketPath := ExpandPath(opts.SocketPath)
	if socketPath == "" {
		socketPath = DefaultSocketPath()
	}
	if opts.Restart {
		stopDaemon(socketPath)
	}
	if c, err := Dial(socketPath); err == nil {
		return c, nil
	}

	binaryPath := opts.BinaryPath
	if strings.TrimSpace(binaryPath) == "" {
		binaryPath = DefaultBinaryPath()
	}
	if binaryPath == "" {
		return nil, fmt.Errorf(
			"voice helper trout-voice not found — build it with `cd voice && swift build -c release`, "+
				"or set %s", BinaryEnv,
		)
	}

	if _, err := os.Stat(socketPath); err == nil {
		// Nothing is listening, so this is a stale socket from a crashed helper.
		_ = os.Remove(socketPath)
	}
	if err := os.MkdirAll(filepath.Dir(socketPath), 0700); err != nil {
		return nil, fmt.Errorf("voice socket dir: %w", err)
	}

	backend := strings.TrimSpace(opts.Backend)
	if backend == "" {
		backend = "kokoro"
	}
	voice := strings.TrimSpace(opts.Voice)
	if voice == "" {
		if backend == "kokoro" {
			voice = "am_puck"
		} else {
			voice = "alba"
		}
	}

	log, err := os.OpenFile(LogPath(socketPath), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600)
	if err != nil {
		return nil, fmt.Errorf("voice log: %w", err)
	}
	defer log.Close()

	cmd := exec.Command(binaryPath, launchArgs(socketPath, backend, voice, opts.Hotkey)...)
	cmd.Stdout = log
	cmd.Stderr = log
	cmd.Env = os.Environ()
	// New session: closing the TUI's terminal should not SIGHUP the audio
	// helper; its models stay warm for the next Conductor visit.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if err := cmd.Start(); err != nil {
		return nil, fmt.Errorf("start voice helper: %w", err)
	}
	// Detach: the helper is a long-lived local daemon, not a child TUI job.
	_ = cmd.Process.Release()

	timeout := opts.Timeout
	if timeout <= 0 {
		timeout = 8 * time.Second
	}
	deadline := time.Now().Add(timeout)
	var lastErr error
	for time.Now().Before(deadline) {
		if c, err := Dial(socketPath); err == nil {
			return c, nil
		} else {
			lastErr = err
		}
		time.Sleep(120 * time.Millisecond)
	}
	return nil, fmt.Errorf(
		"voice helper did not open %s within %s (%v); see %s",
		socketPath, timeout, lastErr, LogPath(socketPath),
	)
}

// launchArgs is the helper command line. The dictation hotkey is optional so
// older helpers keep working, and "off" is passed through to disable it.
func launchArgs(socketPath, backend, voice, hotkey string) []string {
	args := []string{"--socket", socketPath, "--backend", backend, "--voice", voice}
	if hotkey = strings.TrimSpace(hotkey); hotkey != "" {
		args = append(args, "--hotkey", hotkey)
	}
	return args
}

func stopDaemon(socketPath string) {
	if c, err := Dial(socketPath); err == nil {
		_ = c.Send(Command{Type: CommandShutdown})
		_ = c.Close()
	}
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if _, err := os.Stat(socketPath); os.IsNotExist(err) {
			return
		}
		time.Sleep(80 * time.Millisecond)
	}
	// A crashed helper can leave a stale socket behind.
	_ = os.Remove(socketPath)
}

// LogPath is where the detached helper's stdout/stderr are written.
func LogPath(socketPath string) string {
	if strings.TrimSpace(socketPath) == "" {
		socketPath = DefaultSocketPath()
	}
	return ExpandPath(socketPath) + ".log"
}

// ExpandPath expands a leading ~ and makes relative paths absolute.
func ExpandPath(path string) string {
	path = strings.TrimSpace(path)
	if path == "" {
		return ""
	}
	if path == "~" || strings.HasPrefix(path, "~/") {
		if home, err := os.UserHomeDir(); err == nil {
			if path == "~" {
				return home
			}
			return filepath.Join(home, path[2:])
		}
	}
	if abs, err := filepath.Abs(path); err == nil {
		return abs
	}
	return path
}
