package conductor

import (
	"regexp"
	"strings"
)

// Titles and common prose abbreviations whose trailing period is part of the
// abbreviation, not the end of a sentence. Expanding them here keeps the TTS
// backend from inserting a full sentence pause after "Mr." or "Dr.".
var spokenAbbreviations = map[string]string{
	"mr":     "Mister",
	"mrs":    "Missus",
	"ms":     "Miz",
	"dr":     "Doctor",
	"prof":   "Professor",
	"rev":    "Reverend",
	"hon":    "Honorable",
	"gen":    "General",
	"col":    "Colonel",
	"capt":   "Captain",
	"lt":     "Lieutenant",
	"sgt":    "Sergeant",
	"gov":    "Governor",
	"sen":    "Senator",
	"rep":    "Representative",
	"pres":   "President",
	"sr":     "Senior",
	"jr":     "Junior",
	"mt":     "Mount",
	"ft":     "Fort",
	"vs":     "versus",
	"etc":    "etcetera",
	"approx": "approximately",
	"inc":    "Incorporated",
	"ltd":    "Limited",
	"corp":   "Corporation",
	"co":     "Company",
	"dept":   "Department",
	"assoc":  "Association",
	"bros":   "Brothers",
	"jan":    "January",
	"feb":    "February",
	"mar":    "March",
	"apr":    "April",
	"jun":    "June",
	"jul":    "July",
	"aug":    "August",
	"sep":    "September",
	"sept":   "September",
	"oct":    "October",
	"nov":    "November",
	"dec":    "December",
	"mon":    "Monday",
	"tue":    "Tuesday",
	"tues":   "Tuesday",
	"wed":    "Wednesday",
	"thu":    "Thursday",
	"thur":   "Thursday",
	"thurs":  "Thursday",
	"fri":    "Friday",
	"sat":    "Saturday",
	"sun":    "Sunday",
}

var (
	// Single-word abbreviations followed by a period.
	abbreviationWord = regexp.MustCompile(`(?i)\b(mrs|mr|ms|dr|prof|rev|hon|gen|col|capt|lt|sgt|gov|sen|rep|pres|sr|jr|mt|ft|vs|etc|approx|inc|ltd|corp|co|dept|assoc|bros|jan|feb|mar|apr|jun|jul|aug|sept|sep|oct|nov|dec|mon|tues|tue|wed|thur|thurs|thu|fri|sat|sun)\.`)

	// Dotted abbreviations need their internal periods handled before the
	// single-word pass so "e.g." does not become "e.g".
	dottedAbbreviation = regexp.MustCompile(`(?i)\b(e\.g|i\.e|a\.m|p\.m)\.?`)

	// Acronyms such as U.S. or U.K.
	dottedAcronym = regexp.MustCompile(`\b([A-Za-z])\.([A-Za-z])\.(?:([A-Za-z])\.)?`)

	// "No. 5" is "number five"; standalone "No." is left alone.
	numberAbbreviation = regexp.MustCompile(`(?i)\bNo\.\s*([0-9])`)

	// A single initial before a surname, as in "John F. Kennedy".
	initialBeforeName = regexp.MustCompile(`\b([A-Z])\.\s+([A-Z][a-z])`)
)

// ExpandAbbreviations replaces dotted titles and common abbreviations with
// their spoken forms so a TTS sentence splitter does not pause after them.
func ExpandAbbreviations(text string) string {
	if !strings.Contains(text, ".") {
		return text
	}
	text = dottedAbbreviation.ReplaceAllStringFunc(text, func(match string) string {
		switch strings.ToLower(strings.TrimSuffix(match, ".")) {
		case "e.g":
			return "for example"
		case "i.e":
			return "that is"
		case "a.m":
			return "a m"
		case "p.m":
			return "p m"
		}
		return match
	})
	text = dottedAcronym.ReplaceAllStringFunc(text, func(match string) string {
		letters := strings.ReplaceAll(match, ".", "")
		return strings.Join(strings.Split(letters, ""), " ")
	})
	text = abbreviationWord.ReplaceAllStringFunc(text, func(match string) string {
		word, ok := spokenAbbreviations[strings.ToLower(strings.TrimSuffix(match, "."))]
		if !ok {
			return match
		}
		return word
	})
	text = numberAbbreviation.ReplaceAllString(text, "number $1")
	text = initialBeforeName.ReplaceAllString(text, "$1 $2")
	return text
}

// abbreviationEndsWithPeriod reports whether the period at i belongs to a
// known abbreviation or a single-letter initial, so it should not be treated
// as a sentence boundary.
func abbreviationEndsWithPeriod(runes []rune, i int) bool {
	if i <= 0 || i >= len(runes) || runes[i] != '.' {
		return false
	}
	start := i
	for start > 0 && (isWordRune(runes[start-1]) || runes[start-1] == '.') {
		start--
	}
	token := strings.ToLower(string(runes[start:i]))
	if _, ok := spokenAbbreviations[token]; ok {
		return true
	}
	switch token {
	case "e.g", "i.e", "a.m", "p.m", "u.s", "u.k", "u.s.a":
		return true
	}
	// A middle initial such as "John F. Kennedy" is not a sentence end.
	if len([]rune(token)) == 1 && isUpperLetter(runes[i-1]) {
		for j := i + 1; j < len(runes); j++ {
			if runes[j] == ' ' || runes[j] == '\t' {
				continue
			}
			return isUpperLetter(runes[j])
		}
	}
	return false
}

func isWordRune(r rune) bool {
	return r == '\'' || r == '-' || (r >= '0' && r <= '9') || (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || r > 127
}

func isUpperLetter(r rune) bool {
	return r >= 'A' && r <= 'Z'
}
