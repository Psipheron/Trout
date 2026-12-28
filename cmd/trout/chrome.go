package main

import (
	"strings"

	"github.com/charmbracelet/lipgloss"
)

// Shared screen chrome. Every view renders through renderScreen so the top bar
// and footer occupy exactly the same rows and the same full terminal width,
// which keeps tabs from jumping around as screens change.

const (
	minScreenWidth  = 40
	minScreenHeight = 10
)

func screenWidth(w int) int {
	if w < minScreenWidth {
		return defaultScreenWidth
	}
	return w
}

func screenHeight(h int) int {
	if h < minScreenHeight {
		return defaultScreenHeight
	}
	return h
}

const defaultScreenWidth = 80
const defaultScreenHeight = 24

// keyHint is one "key description" pair in the footer.
type keyHint struct {
	key   string
	label string
	hot   bool
}

// padVisible right-pads s with spaces to width using its visible width.
func padVisible(s string, width int) string {
	if n := width - lipgloss.Width(s); n > 0 {
		return s + strings.Repeat(" ", n)
	}
	return s
}

// padStyled is padVisible but paints the padding with st, so filled bars run
// edge to edge instead of trailing off into the terminal background.
func padStyled(s string, width int, st lipgloss.Style) string {
	if n := width - lipgloss.Width(s); n > 0 {
		return s + st.Render(strings.Repeat(" ", n))
	}
	return s
}

// renderTopBar draws the full-width, high-contrast bar at the top of every
// screen: brand, current section, and view-specific status on the right.
func renderTopBar(width int, section, right string) string {
	width = screenWidth(width)

	// Reserve room for the brand chip before truncating the section label.
	brand := styleBarBrand.Render("◆ TROUT")
	brandBudget := lipgloss.Width(brand) + 5
	if maxSection := width - brandBudget - 2; len(section) > maxSection && maxSection >= 0 {
		section = truncate(section, maxSection)
	}
	if maxRight := width / 2; len(right) > maxRight {
		right = truncate(right, maxRight)
	}

	left := brand +
		styleBar.Render("  ") +
		styleBarSep.Render("▸") +
		styleBar.Render(" ") +
		styleBarSection.Render(section)

	rightText := ""
	if right != "" {
		rightText = styleBarMuted.Render(right) + styleBar.Render(" ")
	}

	gap := width - lipgloss.Width(left) - lipgloss.Width(rightText)
	if gap < 0 {
		rightText = ""
		gap = width - lipgloss.Width(left)
	}
	if gap < 1 {
		gap = 1
	}
	line := left + styleBar.Render(strings.Repeat(" ", gap)) + rightText
	line = padStyled(line, width, styleBar)

	accent := max(1, width/5)
	rule := styleBarRule.Render(strings.Repeat("─", accent)) +
		styleBorderRule.Render(strings.Repeat("─", max(0, width-accent)))
	return line + "\n" + rule
}

// renderFooter draws the full-width hint bar at the bottom of every screen.
// Hints that do not fit are dropped from the end rather than wrapped.
func renderFooter(width int, hints []keyHint) string {
	width = screenWidth(width)
	sep := styleFooterSep.Render(" · ")
	sepWidth := lipgloss.Width(sep)

	var parts []string
	used := 0
	for _, h := range hints {
		keyStyle := styleFooterKey
		if h.hot {
			keyStyle = styleFooterKeyHot
		}
		part := keyStyle.Render(h.key) + styleFooter.Render(" "+h.label)
		extra := lipgloss.Width(part)
		if len(parts) > 0 {
			extra += sepWidth
		}
		if used+extra > width-2 {
			break
		}
		if len(parts) > 0 {
			parts = append(parts, sep)
			used += sepWidth
		}
		parts = append(parts, part)
		used += lipgloss.Width(part)
	}

	line := styleFooter.Render(" ") + strings.Join(parts, "")
	return padStyled(line, width, styleFooter)
}

// renderScreen composes the shared chrome around a view body. The body should
// already be laid out for the available width (screen width minus its own
// horizontal padding); anything wider is truncated by MaxWidth.
func renderScreen(width, height int, section, right, body string, hints []keyHint) string {
	width, height = screenWidth(width), screenHeight(height)
	inner := height - 3 // two top-bar rows + one footer row
	if inner < 1 {
		inner = 1
	}
	body = lipgloss.NewStyle().
		MaxWidth(width).
		Height(inner).
		MaxHeight(inner).
		Render(body)

	return renderTopBar(width, section, right) + "\n" + body + "\n" + renderFooter(width, hints)
}

// centeredBody centers a box in the body area, used by the small modal-style
// forms (new task, filter, tags).
func centeredBody(width, height int, box string) string {
	width, height = screenWidth(width), screenHeight(height)
	inner := height - 3
	if inner < 1 {
		inner = 1
	}
	return lipgloss.Place(width, inner, lipgloss.Center, lipgloss.Center, box)
}

// paddedBody adds the two-column gutter that content views use inside the
// full-width chrome.
func paddedBody(s string) string {
	return lipgloss.NewStyle().Padding(0, 2).Render(s)
}
