package conductor

import (
	"regexp"
	"strings"
	"unicode"
)

// Chunker accumulates generated text and releases it in speakable clauses.
// Short replies go out as one clause; longer replies start speaking after the
// first sentence or comma instead of waiting for the whole response.
type Chunker struct {
	buf      strings.Builder
	MinWords int
}

// NewChunker returns a chunker that flushes a comma-separated clause once it
// holds at least minWords words. minWords <= 0 defaults to six.
func NewChunker(minWords int) *Chunker {
	if minWords <= 0 {
		minWords = 6
	}
	return &Chunker{MinWords: minWords}
}

// Write appends text and returns any complete clauses.
func (c *Chunker) Write(text string) []string {
	c.buf.WriteString(text)
	return c.take(false)
}

// Flush returns whatever remains in the buffer.
func (c *Chunker) Flush() string {
	chunks := c.take(true)
	return strings.Join(chunks, " ")
}

func (c *Chunker) take(final bool) []string {
	var chunks []string
	for {
		s := c.buf.String()
		cut := nextSpeechBoundary(s, c.MinWords, final)
		if cut <= 0 {
			break
		}
		chunk := strings.TrimSpace(s[:cut])
		rest := strings.TrimSpace(s[cut:])
		if chunk != "" {
			chunks = append(chunks, chunk)
		}
		c.buf.Reset()
		c.buf.WriteString(rest)
		if rest == "" {
			break
		}
	}
	return chunks
}

// nextSpeechBoundary returns the byte offset just past a sentence end, or past
// a comma/semicolon/colon when the clause has enough words. final permits a
// trailing unterminated clause.
func nextSpeechBoundary(s string, minWords int, final bool) int {
	runes := []rune(s)
	for i, r := range runes {
		if r != '.' && r != '?' && r != '!' && r != ';' && r != ',' && r != ':' {
			continue
		}
		// Decimal numbers, clock times, and abbreviations such as "3.5",
		// "8:30", or "e.g." should not split speech into nonsense fragments.
		if (r == '.' || r == ':') && i > 0 && i+1 < len(runes) && unicode.IsDigit(runes[i-1]) && unicode.IsDigit(runes[i+1]) {
			continue
		}
		// Periods in titles and initials ("Mr. McDonald", "John F. Kennedy")
		// are not sentence ends, so the voice must not take a full pause there.
		if r == '.' && abbreviationEndsWithPeriod(runes, i) {
			continue
		}
		next := i + 1
		if next < len(runes) && runes[next] != ' ' && runes[next] != '\n' && runes[next] != '"' && runes[next] != '\'' {
			continue
		}
		// Include trailing closing punctuation.
		for next < len(runes) && (runes[next] == '"' || runes[next] == '\'' || runes[next] == ')') {
			next++
		}
		clauseWords := len(strings.Fields(string(runes[:next])))
		sentenceEnd := r == '.' || r == '?' || r == '!'
		if !sentenceEnd && clauseWords < minWords {
			continue
		}
		return len(string(runes[:next]))
	}
	if final && strings.TrimSpace(s) != "" {
		return len(s)
	}
	return 0
}

// SpeechChunks turns a complete reply into clauses suitable for the TTS queue.
func SpeechChunks(text string, minWords int) []string {
	text = ExpandAbbreviations(text)
	text = VerbalizeTimes(text)
	text = SpellOutAcronyms(text)
	chunker := NewChunker(minWords)
	chunks := chunker.Write(text)
	if tail := chunker.Flush(); tail != "" {
		chunks = append(chunks, tail)
	}
	return chunks
}

var markdownLink = regexp.MustCompile(`\[([^\]]+)\]\([^)]+\)`)
var inlineCode = regexp.MustCompile("`([^`]*)`")
var repeatedSpace = regexp.MustCompile(`\s+`)

// Speakable strips markdown and code blocks so the voice reads prose, not
// formatting symbols, verbalizes clock times, and spells out acronyms for the
// TTS backend. Code blocks are dropped entirely.
func Speakable(markdown string) string {
	var b strings.Builder
	inFence := false
	for _, line := range strings.Split(markdown, "\n") {
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, "```") {
			inFence = !inFence
			continue
		}
		if inFence || strings.HasPrefix(trimmed, "<!--") {
			continue
		}
		b.WriteString(line)
		b.WriteString("\n")
	}
	text := b.String()
	text = markdownLink.ReplaceAllString(text, "$1")
	text = inlineCode.ReplaceAllString(text, "$1")
	text = strings.NewReplacer(
		"**", "", "__", "", "*", "", "_", "", ">", "",
		"#", "", "|", " ", "`", "",
	).Replace(text)
	text = ExpandAbbreviations(text)
	text = VerbalizeTimes(text)
	text = SpellOutAcronyms(text)
	text = repeatedSpace.ReplaceAllString(text, " ")
	return strings.TrimSpace(text)
}
