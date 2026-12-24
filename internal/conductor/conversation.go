package conductor

// Turn is one message in the conductor's short-term conversation history.
type Turn struct {
	Role string // "user" | "assistant"
	Text string
}

// Conversation keeps the spoken exchange small enough to stay fast and cheap.
// Tool traffic and task data are rebuilt per turn, so only the actual dialogue
// is retained.
type Conversation struct {
	MaxTurns int
	Turns    []Turn
}

// NewConversation returns a conversation retaining the last maxTurns turns.
func NewConversation(maxTurns int) *Conversation {
	if maxTurns <= 0 {
		maxTurns = 12
	}
	return &Conversation{MaxTurns: maxTurns}
}

// Add appends a turn and trims the oldest turns.
func (c *Conversation) Add(role, text string) {
	c.Turns = append(c.Turns, Turn{Role: role, Text: text})
	if n := len(c.Turns) - c.MaxTurns; n > 0 {
		c.Turns = append([]Turn(nil), c.Turns[n:]...)
	}
}

// Reset clears the dialogue.
func (c *Conversation) Reset() { c.Turns = nil }

// Messages returns a copy suitable for handing to another goroutine.
func (c *Conversation) Messages() []Turn {
	return append([]Turn(nil), c.Turns...)
}
