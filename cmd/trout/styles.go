package main

import "github.com/charmbracelet/lipgloss"

// Trout's palette: a deep indigo/violet theme with warm accents. The top bar
// uses the strongest colour in the set so the current screen is always obvious
// at a glance, while content stays low-contrast enough to read for long runs.
var (
	colorPrimary  = lipgloss.Color("#8B5CF6") // violet-500: headings, active tabs
	colorAccent   = lipgloss.Color("#A78BFA") // violet-400: keys, tags, highlights
	colorMuted    = lipgloss.Color("#94A3B8") // slate-400: secondary text
	colorSubtext  = lipgloss.Color("#CBD5E1") // slate-300: descriptions
	colorText     = lipgloss.Color("#E2E8F0") // slate-200: body text
	colorBorder   = lipgloss.Color("#334155") // slate-700: rules and panels
	colorSurface  = lipgloss.Color("#1E293B") // slate-800: footer, inactive tabs
	colorSelected = lipgloss.Color("#312E81") // indigo-800: selected row
	colorBg       = lipgloss.Color("#0F172A") // slate-900: text on bright fills

	colorUnread = lipgloss.Color("#FBBF24") // amber-400
	colorDone   = lipgloss.Color("#34D399") // emerald-400
	colorInProg = lipgloss.Color("#60A5FA") // blue-400
	colorTodo   = lipgloss.Color("#94A3B8") // slate-400
	colorAgent  = lipgloss.Color("#C4B5FD") // violet-300
	colorUser   = lipgloss.Color("#6EE7B7") // emerald-300

	// Top bar
	colorBarBg    = lipgloss.Color("#4C1D95") // violet-900
	colorBarFg    = lipgloss.Color("#F5F3FF") // violet-50
	colorBarMuted = lipgloss.Color("#DDD6FE") // violet-200
	colorBarBrand = lipgloss.Color("#FDE68A") // amber-200
	colorBarSep   = lipgloss.Color("#A78BFA") // violet-400

	styleTitle = lipgloss.NewStyle().
			Bold(true).
			Foreground(colorPrimary)

	styleH1 = lipgloss.NewStyle().
		Bold(true).
		Foreground(lipgloss.Color("#FFFFFF"))

	styleSelected = lipgloss.NewStyle().
			Background(colorSelected).
			Foreground(lipgloss.Color("#FFFFFF"))

	styleUnreadDot = lipgloss.NewStyle().
			Foreground(colorUnread).
			Bold(true)

	styleMuted = lipgloss.NewStyle().Foreground(colorMuted)

	styleSubtext = lipgloss.NewStyle().Foreground(colorSubtext)

	styleBorder = lipgloss.NewStyle().
			Border(lipgloss.RoundedBorder()).
			BorderForeground(colorBorder).
			Padding(1, 2)

	styleStatusTodo = lipgloss.NewStyle().
			Foreground(colorTodo)

	styleStatusInProg = lipgloss.NewStyle().
				Foreground(colorInProg).
				Bold(true)

	styleStatusDone = lipgloss.NewStyle().
			Foreground(colorDone).
			Bold(true)

	styleAgentName = lipgloss.NewStyle().
			Foreground(colorAgent).
			Bold(true)

	styleUserName = lipgloss.NewStyle().
			Foreground(colorUser).
			Bold(true)

	styleHelp = lipgloss.NewStyle().
			Foreground(colorMuted)

	styleActivity = lipgloss.NewStyle().
			Foreground(colorInProg).
			Italic(true)

	styleSuccess = lipgloss.NewStyle().
			Foreground(colorDone)

	styleTag = lipgloss.NewStyle().
			Foreground(colorAccent)

	// Task list
	styleTaskTitle = lipgloss.NewStyle().
			Foreground(colorText)

	styleTaskTitleSelected = lipgloss.NewStyle().
				Bold(true).
				Foreground(lipgloss.Color("#FFFFFF"))

	styleSelectedBar = lipgloss.NewStyle().
				Foreground(colorAccent).
				Bold(true)

	styleColumnHeader = lipgloss.NewStyle().
				Foreground(colorMuted).
				Bold(true)

	styleBorderRule = lipgloss.NewStyle().
			Foreground(colorBorder)

	// Tabs
	styleActiveTab = lipgloss.NewStyle().
			Background(colorPrimary).
			Foreground(lipgloss.Color("#FFFFFF")).
			Bold(true)

	styleActiveTabCount = lipgloss.NewStyle().
				Background(colorPrimary).
				Foreground(lipgloss.Color("#FDE68A")).
				Bold(true)

	styleInactiveTab = lipgloss.NewStyle().
				Background(colorSurface).
				Foreground(colorMuted)

	styleInactiveTabCount = lipgloss.NewStyle().
				Background(colorSurface).
				Foreground(colorAccent)

	// Chrome: top bar and footer share these styles so every screen lines up.
	styleBar = lipgloss.NewStyle().
			Background(colorBarBg).
			Foreground(colorBarFg)

	styleBarBrand = lipgloss.NewStyle().
			Background(colorBarBg).
			Foreground(colorBarBrand).
			Bold(true)

	styleBarSection = lipgloss.NewStyle().
			Background(colorBarBg).
			Foreground(colorBarFg).
			Bold(true)

	styleBarMuted = lipgloss.NewStyle().
			Background(colorBarBg).
			Foreground(colorBarMuted)

	styleBarSep = lipgloss.NewStyle().
			Background(colorBarBg).
			Foreground(colorBarSep)

	styleBarRule = lipgloss.NewStyle().
			Foreground(colorPrimary)

	styleFooter = lipgloss.NewStyle().
			Background(colorSurface).
			Foreground(colorMuted)

	styleFooterKey = lipgloss.NewStyle().
			Background(colorSurface).
			Foreground(colorAccent).
			Bold(true)

	styleFooterKeyHot = lipgloss.NewStyle().
				Background(colorSurface).
				Foreground(colorUnread).
				Bold(true)

	styleFooterSep = lipgloss.NewStyle().
			Background(colorSurface).
			Foreground(colorBorder)
)

var spinnerFrames = []string{"⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"}

func spinnerChar(frame int) string {
	return spinnerFrames[frame%len(spinnerFrames)]
}

func statusStyle(s Status) lipgloss.Style {
	switch s {
	case StatusInProgress:
		return styleStatusInProg
	case StatusDone:
		return styleStatusDone
	default:
		return styleStatusTodo
	}
}

func statusLabel(s Status) string {
	switch s {
	case StatusInProgress:
		return "in progress"
	case StatusDone:
		return "done"
	default:
		return "todo"
	}
}

// statusGlyph is the compact status mark shown in list rows.
func statusGlyph(s Status) string {
	switch s {
	case StatusInProgress:
		return "◐"
	case StatusDone:
		return "✓"
	default:
		return "○"
	}
}
