package conductor

import (
	"bufio"
	"errors"
	"fmt"
	"net"
	"sync"
	"time"
)

// Client is a connection to the local Swift voice sidecar.
type Client struct {
	conn net.Conn
	read *bufio.Reader

	writeMu sync.Mutex
	events  chan Event

	closeOnce sync.Once
	closed    chan struct{}
}

// Dial connects to the sidecar's Unix domain socket.
func Dial(socketPath string) (*Client, error) {
	conn, err := net.DialTimeout("unix", socketPath, 2*time.Second)
	if err != nil {
		return nil, fmt.Errorf("voice daemon at %s: %w", socketPath, err)
	}
	return newClient(conn), nil
}

func newClient(conn net.Conn) *Client {
	c := &Client{
		conn:   conn,
		read:   bufio.NewReader(conn),
		events: make(chan Event, 64),
		closed: make(chan struct{}),
	}
	go c.readLoop()
	return c
}

func (c *Client) readLoop() {
	for {
		ev, err := ReadEvent(c.read)
		if err != nil {
			select {
			case <-c.closed:
				return
			default:
			}
			select {
			case c.events <- Event{Type: EventError, Message: "voice daemon disconnected: " + err.Error()}:
			case <-c.closed:
			}
			return
		}
		select {
		case c.events <- ev:
		case <-c.closed:
			return
		}
	}
}

// Events streams messages from the sidecar. The channel is never closed; a
// disconnect is reported as a final EventError so the TUI can stop waiting.
func (c *Client) Events() <-chan Event { return c.events }

// Send writes one command to the sidecar.
func (c *Client) Send(cmd Command) error {
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	if err := WriteCommand(c.conn, cmd); err != nil {
		return fmt.Errorf("write voice command: %w", err)
	}
	return nil
}

// Speak queues a phrase for text-to-speech.
func (c *Client) Speak(text string) error {
	return c.Send(Command{Type: CommandSpeak, Text: text})
}

// SpeakWithVoice queues a phrase using a named PocketTTS voice.
func (c *Client) SpeakWithVoice(text, voice string) error {
	return c.Send(Command{Type: CommandSpeak, Text: text, Voice: voice})
}

// EndSpeech tells the sidecar that the current reply has been fully queued, so
// it can emit "spoken" once playback drains instead of waiting for another
// clause that will never arrive.
func (c *Client) EndSpeech() error {
	return c.Send(Command{Type: CommandSpeakEnd})
}

// Stop flushes playback immediately (barge-in).
func (c *Client) Stop() error {
	return c.Send(Command{Type: CommandStop})
}

// SetListening enables or pauses microphone capture.
func (c *Client) SetListening(enabled bool) error {
	return c.Send(Command{Type: CommandListen, Enabled: &enabled})
}

// Ping checks that the sidecar is still responsive.
func (c *Client) Ping() error {
	return c.Send(Command{Type: CommandPing})
}

// Close releases the socket. It is safe to call more than once.
func (c *Client) Close() error {
	var err error
	c.closeOnce.Do(func() {
		close(c.closed)
		err = c.conn.Close()
	})
	if err != nil && !errors.Is(err, net.ErrClosed) {
		return err
	}
	return nil
}
