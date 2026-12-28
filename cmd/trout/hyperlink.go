package main

import (
	"bytes"
	"fmt"
	"net/url"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
)

// Agent output is rendered through glamour, which styles links but leaves
// them as plain text. Wrapping a URL in an OSC 8 sequence makes it clickable
// in terminals that support hyperlinks; terminals that don't simply ignore
// the escapes and display the same text.
const (
	osc8Prefix = "\x1b]8;;"
	osc8Suffix = "\x1b]8;;\x1b\\"
	osc8ST     = "\x1b\\"
)

// hyperlink wraps text in an OSC 8 hyperlink pointing at uri.
func hyperlink(uri, text string) string {
	uri = strings.TrimSpace(uri)
	if uri == "" || text == "" {
		return text
	}
	// Control bytes would terminate the OSC sequence early; drop them so agent
	// output can't break out of the link or the surrounding styling.
	uri = strings.Map(func(r rune) rune {
		if r < 0x20 || r == 0x7f {
			return -1
		}
		return r
	}, uri)
	return osc8Prefix + uri + osc8ST + text + osc8Suffix
}

// fileURI converts a filesystem path to an absolute file:// URI.
func fileURI(path string) string {
	path = strings.TrimSpace(path)
	if path == "" {
		return ""
	}
	if !filepath.IsAbs(path) {
		if abs, err := filepath.Abs(path); err == nil {
			path = abs
		}
	}
	return (&url.URL{Scheme: "file", Path: filepath.ToSlash(path)}).String()
}

// normalizeProjectURL accepts only http(s) links, adding https:// to
// www.-prefixed ones. Anything else is discarded so classifier output can't
// inject arbitrary link targets into the terminal.
func normalizeProjectURL(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	if strings.HasPrefix(strings.ToLower(raw), "www.") {
		raw = "https://" + raw
	}
	u, err := url.Parse(raw)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return ""
	}
	return u.String()
}

// firstLink returns the first normalized web link found in s, or "".
func firstLink(s string) string {
	m := urlPattern.FindString(s)
	if m == "" {
		return ""
	}
	text, _ := splitURLSuffix(m)
	return normalizeProjectURL(text)
}

// urlPattern matches bare URLs in rendered agent output. Escape bytes are
// excluded so a URL can't run into the ANSI styling around it. There is no
// leading word boundary: glamour styles the URL with an escape ending in "m",
// which would otherwise look like the tail of a word.
var urlPattern = regexp.MustCompile(`(?i)(?:https?://|www\.)[^\s<>"'\x1b]+`)

// linkifyHyperlinks turns bare URLs in already-rendered text into OSC 8
// hyperlinks. It works on rendered output and skips escape bytes, so existing
// ANSI styling is left untouched.
func linkifyHyperlinks(s string) string {
	if strings.Contains(s, osc8Prefix) {
		// The agent already supplied OSC 8 links; leave them alone rather than
		// nesting another sequence around their targets.
		return s
	}
	matches := urlPattern.FindAllStringIndex(s, -1)
	if len(matches) == 0 {
		return s
	}

	var b strings.Builder
	b.Grow(len(s) + len(matches)*24)
	last := 0
	for _, m := range matches {
		start, end := m[0], m[1]
		if start < last {
			continue
		}
		text, trailing := splitURLSuffix(s[start:end])
		if text == "" {
			continue
		}
		target := text
		if strings.HasPrefix(strings.ToLower(target), "www.") {
			target = "https://" + target
		}
		b.WriteString(s[last:start])
		b.WriteString(hyperlink(target, text))
		b.WriteString(trailing)
		last = end
	}
	if last < len(s) {
		b.WriteString(s[last:])
	}
	return b.String()
}

// splitURLSuffix separates punctuation that belongs to the surrounding
// sentence rather than the URL, e.g. "https://example.com)." keeps the ")."
// outside the link.
func splitURLSuffix(raw string) (string, string) {
	end := len(raw)
	for end > 0 && strings.ContainsRune(".,;:!?", rune(raw[end-1])) {
		end--
	}
	for end > 0 {
		switch raw[end-1] {
		case ')':
			if strings.Count(raw[:end], "(") < strings.Count(raw[:end], ")") {
				end--
				continue
			}
		case ']':
			if strings.Count(raw[:end], "[") < strings.Count(raw[:end], "]") {
				end--
				continue
			}
		case '}':
			if strings.Count(raw[:end], "{") < strings.Count(raw[:end], "}") {
				end--
				continue
			}
		}
		break
	}
	return raw[:end], raw[end:]
}

// markdownLinkPattern matches inline Markdown links. Only http(s) destinations
// are considered; the link text is kept so the prose still reads naturally.
var markdownLinkPattern = regexp.MustCompile(`\[([^\]]+)\]\((https?://[^)\s]+)\)`)

// shortenLongURLs rewrites URLs that glamour would split across lines into
// short, breakpoint-free labels; expandLinkLabels turns them back into OSC 8
// links after rendering. Fenced code blocks and inline code spans are left
// untouched.
func shortenLongURLs(markdown string, limit int) (string, map[string]string) {
	if limit < 12 {
		limit = 12
	}
	links := map[string]string{}
	used := map[string]bool{}
	// Avoid generating a label that already appears in the text.
	for _, word := range strings.Fields(markdown) {
		used[word] = true
	}

	var out []string
	inFence := false
	for _, line := range strings.Split(markdown, "\n") {
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, "```") {
			inFence = !inFence
			out = append(out, line)
			continue
		}
		if inFence {
			out = append(out, line)
			continue
		}
		// Link reference definitions and indented code blocks are not prose.
		if strings.HasPrefix(line, "    ") || strings.HasPrefix(line, "\t") {
			out = append(out, line)
			continue
		}
		if strings.HasPrefix(trimmed, "[") {
			if end := strings.Index(trimmed, "]:"); end > 0 {
				used[trimmed[:end+1]] = true
				out = append(out, line)
				continue
			}
		}
		// Split on backticks so inline code spans are not rewritten.
		parts := strings.Split(line, "`")
		for i := 0; i < len(parts); i += 2 {
			parts[i] = shortenURLsInText(parts[i], limit, links, used)
		}
		out = append(out, strings.Join(parts, "`"))
	}
	return strings.Join(out, "\n"), links
}

func shortenURLsInText(s string, limit int, links map[string]string, used map[string]bool) string {
	s = markdownLinkPattern.ReplaceAllStringFunc(s, func(match string) string {
		parts := markdownLinkPattern.FindStringSubmatch(match)
		if len(parts) != 3 || len(parts[2]) <= limit {
			return match
		}
		label := uniqueLinkLabel(parts[2], used)
		links[label] = parts[2]
		return parts[1] + " " + label
	})

	matches := urlPattern.FindAllStringIndex(s, -1)
	if len(matches) == 0 {
		return s
	}
	var b strings.Builder
	b.Grow(len(s))
	last := 0
	changed := false
	for _, m := range matches {
		start, end := m[0], m[1]
		if start < last {
			continue
		}
		text, trailing := splitURLSuffix(s[start:end])
		if text == "" || len(text) <= limit {
			continue
		}
		// A Markdown link destination was already handled above; skip any that
		// the regex could not match (for example a URL containing a paren).
		if start >= 2 && s[start-2:start] == "](" {
			continue
		}
		label := uniqueLinkLabel(text, used)
		links[label] = text
		b.WriteString(s[last:start])
		b.WriteString(label)
		b.WriteString(trailing)
		last = end
		changed = true
	}
	if !changed {
		return s
	}
	b.WriteString(s[last:])
	return b.String()
}

var linkLabelCleaner = strings.NewReplacer(
	" ", "=", ",", "=", ".", "=", ";", "=", "-", "=", "+", "=", "|", "=",
	"[", "=", "]", "=", "(", "=", ")", "=", "_", "=", "*", "=", "~", "=",
)

// uniqueLinkLabel builds a short label from a URL. It deliberately removes
// glamour's breakpoints (space, comma, period, semicolon, hyphen, plus, pipe)
// so the label is never split across lines.
func uniqueLinkLabel(raw string, used map[string]bool) string {
	base := raw
	if u, err := url.Parse(raw); err == nil && u.Host != "" {
		base = strings.TrimPrefix(strings.ToLower(u.Host), "www.")
		if path := u.EscapedPath(); path != "" && path != "/" {
			base += path
		}
		if u.RawQuery != "" {
			base += "?" + u.RawQuery
		}
	} else {
		base = strings.TrimPrefix(base, "https://")
		base = strings.TrimPrefix(base, "http://")
	}
	base = linkLabelCleaner.Replace(base)
	base = strings.Trim(base, "_")
	base = truncate(base, 24)
	if base == "" {
		base = "link"
	}
	label := "[" + base + "]"
	if used[label] {
		for n := 2; ; n++ {
			candidate := fmt.Sprintf("[%s~%d]", truncate(base, 20), n)
			if !used[candidate] {
				label = candidate
				break
			}
		}
	}
	used[label] = true
	return label
}

// expandLinkLabels replaces labels produced by shortenLongURLs with OSC 8
// hyperlinks after rendering. Labels are processed longest-first so a label
// that is a prefix of another cannot be replaced first.
func expandLinkLabels(rendered string, links map[string]string) string {
	if len(links) == 0 {
		return rendered
	}
	labels := make([]string, 0, len(links))
	for label := range links {
		labels = append(labels, label)
	}
	sort.Slice(labels, func(i, j int) bool {
		if len(labels[i]) != len(labels[j]) {
			return len(labels[i]) > len(labels[j])
		}
		return labels[i] < labels[j]
	})
	for _, label := range labels {
		rendered = replaceVisibleText(rendered, label, hyperlink(links[label], label))
	}
	return rendered
}

// replaceVisibleText replaces every occurrence of target in the visible text
// of s (ignoring ANSI/OSC sequences) with replacement. Escape sequences inside
// the matched span are dropped with it, so a label split by styling still
// matches as one word.
func replaceVisibleText(s, target, replacement string) string {
	if target == "" {
		return s
	}
	visible, offsets := visibleBytes(s)
	var b strings.Builder
	last := 0
	changed := false
	for search := 0; search <= len(visible)-len(target); {
		idx := bytes.Index(visible[search:], []byte(target))
		if idx < 0 {
			break
		}
		idx += search
		start := offsets[idx]
		end := offsets[idx+len(target)-1] + 1
		b.WriteString(s[last:start])
		b.WriteString(replacement)
		last = end
		search = idx + len(target)
		changed = true
	}
	if !changed {
		return s
	}
	b.WriteString(s[last:])
	return b.String()
}

// visibleBytes returns the printable bytes of s and, for each, its byte offset
// in s. ANSI CSI and OSC sequences are skipped.
func visibleBytes(s string) ([]byte, []int) {
	visible := make([]byte, 0, len(s))
	offsets := make([]int, 0, len(s))
	for i := 0; i < len(s); {
		if s[i] == 0x1b {
			i = skipEscape(s, i)
			continue
		}
		visible = append(visible, s[i])
		offsets = append(offsets, i)
		i++
	}
	return visible, offsets
}

func skipEscape(s string, i int) int {
	if i+1 >= len(s) {
		return len(s)
	}
	switch s[i+1] {
	case ']':
		// OSC: terminated by BEL or ST (ESC \).
		for j := i + 2; j < len(s); j++ {
			if s[j] == 0x07 {
				return j + 1
			}
			if s[j] == 0x1b && j+1 < len(s) && s[j+1] == '\\' {
				return j + 2
			}
		}
		return len(s)
	case '[':
		// CSI: ends with a byte in 0x40..0x7e.
		for j := i + 2; j < len(s); j++ {
			if s[j] >= 0x40 && s[j] <= 0x7e {
				return j + 1
			}
		}
		return len(s)
	default:
		return i + 2
	}
}
