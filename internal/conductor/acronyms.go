package conductor

import (
	"regexp"
	"strings"
	"unicode"
)

// acronymToken matches a standalone run of letters long enough to be an
// acronym or a coined name. Single letters ("A", "I") are already spoken as
// letters and are left alone.
var acronymToken = regexp.MustCompile(`[A-Za-z]{2,}`)

// pronounceableAcronyms are all-caps tokens the TTS backend already reads as
// words. Every other capitalized token is spelled out letter by letter.
var pronounceableAcronyms = map[string]bool{
	"nasa":   true,
	"unesco": true,
	"ajax":   true,
}

// wordLikePrefixes are two-letter starts of ordinary names and short prose
// words ("McDonald", "DiCaprio", "GoHome") that must not be read letter by
// letter when they open a camelCase token.
var wordLikePrefixes = map[string]bool{
	"mc": true, "mac": true, "st": true, "van": true, "von": true,
	"de": true, "di": true, "da": true, "la": true, "le": true,
	"go": true, "no": true, "so": true, "to": true, "in": true,
	"is": true, "it": true, "as": true, "be": true, "by": true,
	"on": true, "or": true, "we": true, "he": true, "my": true,
	"do": true, "up": true, "us": true, "of": true, "at": true,
	"an": true,
}

// SpellOutAcronyms rewrites acronyms and acronym-like names as their
// individual letters so the TTS backend pronounces each letter instead of
// reading the token as a word: "TTS" becomes "T T S", "API" becomes "A P I",
// and a coined name such as "OmLex" becomes "O M Lex" rather than sounding
// like "omelet". Ordinary words, established camelCase names ("YouTube",
// "iPhone", "McDonald"), and short prose words are left untouched.
func SpellOutAcronyms(text string) string {
	if !strings.ContainsAny(text, "ABCDEFGHIJKLMNOPQRSTUVWXYZ") {
		return text
	}
	return acronymToken.ReplaceAllStringFunc(text, spellOutWord)
}

// spellOutWord expands one token. A short capitalized first syllable of a
// coined name ("OmLex") is read as letters while the rest stays a word;
// otherwise each camelCase segment is expanded on its own.
func spellOutWord(word string) string {
	segments := splitCamel(word)
	expanded := false
	parts := make([]string, len(segments))
	for i, seg := range segments {
		if i == 0 && len(segments) > 1 && len(seg) == 2 &&
			unicode.IsUpper(rune(seg[0])) && !wordLikePrefixes[strings.ToLower(seg)] {
			parts[i] = spellOutLetters(seg)
			expanded = true
			continue
		}
		expandedSeg := spellOutSegment(seg)
		if expandedSeg != seg {
			expanded = true
		}
		parts[i] = expandedSeg
	}
	if !expanded {
		return word
	}
	return strings.Join(parts, " ")
}

// spellOutSegment expands a single camelCase segment. An all-caps segment
// ("TTS") expands entirely. A run of caps followed by lowercase expands as
// the run plus the rest: the final capital opens the following word
// ("HTTPServer" -> "H T T P Server", "BBCNews" -> "B B C News"), while a
// plural suffix stays attached to the spelled-out run ("APIs" -> "A P I s").
func spellOutSegment(seg string) string {
	run := leadingCapsRun(seg)
	if run < 2 {
		if isAllCaps(seg) && expandableAcronym(seg) {
			return spellOutLetters(seg)
		}
		return seg
	}
	if run == len(seg) {
		if expandableAcronym(seg) {
			return spellOutLetters(seg)
		}
		return seg
	}
	rest := seg[run:]
	if rest == "s" || rest == "es" {
		// Plural of an acronym: spell the letters, then the "s".
		if expandableAcronym(seg[:run]) {
			return spellOutLetters(seg[:run]) + " " + rest
		}
		return seg
	}
	if expandableAcronym(seg[:run-1]) {
		return spellOutLetters(seg[:run-1]) + " " + seg[run-1:]
	}
	return seg
}

// splitCamel divides a token at each lower-to-upper boundary, the usual
// camelCase seam: "OmLex" becomes ["Om", "Lex"]. Runs of capitals stay
// together so "TTSApi" remains one segment.
func splitCamel(word string) []string {
	runes := []rune(word)
	var segments []string
	start := 0
	for i := 1; i < len(runes); i++ {
		if unicode.IsUpper(runes[i]) && unicode.IsLower(runes[i-1]) {
			segments = append(segments, string(runes[start:i]))
			start = i
		}
	}
	return append(segments, string(runes[start:]))
}

// leadingCapsRun returns the length of the token's opening run of capitals.
func leadingCapsRun(seg string) int {
	n := 0
	for _, r := range seg {
		if !unicode.IsUpper(r) {
			break
		}
		n++
	}
	return n
}

func isAllCaps(seg string) bool {
	for _, r := range seg {
		if !unicode.IsUpper(r) {
			return false
		}
	}
	return true
}

// expandableAcronym reports whether an all-caps run should be spelled out:
// two to eight letters and not a word the TTS backend already reads aloud.
func expandableAcronym(word string) bool {
	if len(word) < 2 || len(word) > 8 {
		return false
	}
	return !pronounceableAcronyms[strings.ToLower(word)]
}

// spellOutLetters renders each letter of word as an uppercase letter, so
// "Om" becomes "O M".
func spellOutLetters(word string) string {
	return strings.Join(strings.Split(strings.ToUpper(word), ""), " ")
}