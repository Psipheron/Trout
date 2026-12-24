package conductor

import (
	"regexp"
	"strconv"
	"strings"
	"time"
)

var (
	// ISO 8601 timestamps such as 2025-12-24T08:30:00Z. These are matched
	// before plain clock times so date hyphens and UTC offsets are never
	// mistaken for a time or a range.
	isoStamp = regexp.MustCompile(`\b([0-9]{4})-([0-9]{2})-([0-9]{2})[T ]([0-9]{2}):([0-5][0-9])(?::[0-5][0-9])?(?:\.[0-9]+)?(?:Z|[+-][0-9]{2}:[0-9]{2})?`)

	// Time ranges keep their separator as the spoken word "to", otherwise
	// "8:30-9:00" becomes the confusing "eight thirty nine o'clock".
	timeRange = regexp.MustCompile(`(?i)([0-9]{1,2}:[0-5][0-9](?:\s*[ap]\.?\s*m\b\.?)?)\s*[-\x{2013}\x{2014}]\s*([0-9]{1,2}:[0-5][0-9])`)

	// A clock time, optionally preceded by a non-digit (kept so adjacent
	// numbers are not eaten) and followed by an am/pm marker. Hours are
	// validated in code so impossible values such as 99:30 stay untouched.
	clockTime = regexp.MustCompile(`(?i)(^|[^0-9])([0-9]{1,2}):([0-5][0-9])(?::[0-5][0-9])?(?:\s*([ap])\.?\s*m\b\.?)?`)
)

var (
	onesWords  = []string{"", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"}
	teensWords = []string{"ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"}
	tensWords  = []string{"", "", "twenty", "thirty", "forty", "fifty"}
)

// VerbalizeTimes rewrites numeric clock times as spoken English. The TTS
// backend does not reliably interpret colons, so "8:30", "08:05", "3:04 PM",
// and "17:45" become "eight thirty", "eight oh five", "three oh four p m",
// and "five forty five p m". ISO 8601 timestamps become a spoken date and
// time, and ranges are joined with "to".
func VerbalizeTimes(text string) string {
	if !strings.Contains(text, ":") {
		return text
	}
	text = isoStamp.ReplaceAllStringFunc(text, verbalizeISOStamp)
	text = timeRange.ReplaceAllString(text, "$1 to $2")
	return clockTime.ReplaceAllStringFunc(text, verbalizeClockTime)
}

func verbalizeISOStamp(stamp string) string {
	parts := isoStamp.FindStringSubmatch(stamp)
	if parts == nil {
		return stamp
	}
	year, _ := strconv.Atoi(parts[1])
	month, _ := strconv.Atoi(parts[2])
	day, _ := strconv.Atoi(parts[3])
	hour, _ := strconv.Atoi(parts[4])
	minute, _ := strconv.Atoi(parts[5])
	if month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59 {
		return stamp
	}
	date := time.Date(year, time.Month(month), day, 0, 0, 0, 0, time.UTC)
	if date.Year() != year || int(date.Month()) != month || date.Day() != day {
		return stamp
	}
	return date.Format("Monday 2 January 2006") + " at " + spokenClockTime(hour, minute, "")
}

func verbalizeClockTime(match string) string {
	parts := clockTime.FindStringSubmatchIndex(match)
	if parts == nil {
		return match
	}
	hour, _ := strconv.Atoi(match[parts[4]:parts[5]])
	minute, _ := strconv.Atoi(match[parts[6]:parts[7]])
	if hour > 23 {
		return match
	}
	marker := ""
	markerText := ""
	if parts[8] >= 0 {
		markerText = match[parts[8]:]
		marker = strings.ToLower(match[parts[8]:parts[9]])
	}
	// A trailing dot may belong to an am/pm abbreviation ("a.m.") or to
	// the sentence around it; either way it should survive verbalization.
	// Dotted abbreviations already carry their own dot between the letters.
	tail := ""
	if strings.HasSuffix(match, ".") && !strings.Contains(strings.TrimSuffix(markerText, "."), ".") {
		tail = "."
	}
	return match[parts[2]:parts[3]] + spokenClockTime(hour, minute, marker) + tail
}

// spokenClockTime renders a 24-hour clock value. Without an explicit am/pm
// marker, afternoon hours are expressed as 12-hour times with a "p m" suffix
// so the result cannot be mistaken for a morning time.
func spokenClockTime(hour, minute int, marker string) string {
	display := hour
	suffix := ""
	switch {
	case marker == "a" || marker == "p":
		display = hour % 12
		if display == 0 {
			display = 12
		}
		suffix = " " + marker + " m"
	case hour == 0:
		display = 12
		suffix = " a m"
	case hour > 12:
		display = hour - 12
		suffix = " p m"
	}
	if minute == 0 {
		return numberWord(display) + " o'clock" + suffix
	}
	return numberWord(display) + " " + minuteWords(minute) + suffix
}

func numberWord(n int) string {
	switch {
	case n >= 1 && n <= 9:
		return onesWords[n]
	case n >= 10 && n <= 19:
		return teensWords[n-10]
	}
	return strconv.Itoa(n)
}

func minuteWords(minute int) string {
	switch {
	case minute >= 1 && minute <= 9:
		return "oh " + onesWords[minute]
	case minute >= 10 && minute <= 19:
		return teensWords[minute-10]
	case minute%10 == 0:
		return tensWords[minute/10]
	default:
		return tensWords[minute/10] + " " + onesWords[minute%10]
	}
}
