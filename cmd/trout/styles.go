package main

import (
	"github.com/charmbracelet/bubbles/textinput"
	"github.com/charmbracelet/lipgloss"
)

// Trout's palette: a midnight slate base with electric violet for focus and
// cyan for secondary affordances. Surfaces stay low-contrast for long runs;
// status colours are reserved for actual state so the list reads at a glance.
var (
	colorPrimary  = lipgloss.Color("#7C5CFF") // electric violet: headings, focus
	colorAccent   = lipgloss.Color("#5BC8FF") // cyan: keys, tags, secondary actions
	colorMuted    = lipgloss.Color("#7F8BA3") // slate-400: secondary text
	colorSubtext  = lipgloss.Color("#B9C3D5") // slate-300: descriptions
	colorText     = lipgloss.Color("#E9EEF7") // slate-100: body text
	colorBorder   = lipgloss.Color("#243049") // slate-700: rules and panels
	colorSurface  = lipgloss.Color("#111A2B") // slate-850: footer, inactive tabs
	colorSelected = lipgloss.Color("#1A2540") // slate-800: selected row
	colorBg       = lipgloss.Color("#0B1220") // slate-950: text on bright fills

	colorUnread = lipgloss.Color("#F6C453") // amber-400
	colorDone   = lipgloss.Color("#3DDC97") // emerald-400
	colorInProg = lipgloss.Color("#5B9DFF") // blue-400
	colorTodo   = lipgloss.Color("#8B97AB") // slate-400
	colorAgent  = lipgloss.Color("#C4B5FD") // violet-300
	colorUser   = lipgloss.Color("#5BC8FF") // cyan-300

	// Top bar
	colorBarBg    = lipgloss.Color("#0B1220")
	colorBarFg    = lipgloss.Color("#E9EEF7")
	colorBarMuted = lipgloss.Color("#8B97AB")
	colorBarSep   = lipgloss.Color("#32405C")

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
			Background(colorSurface).
			Padding(1, 2)

	styleSectionTitle = lipgloss.NewStyle().
				Foreground(colorAccent).
				Bold(true)

	styleStatPill = lipgloss.NewStyle().
			Background(colorSurface).
			Foreground(colorSubtext).
			Padding(0, 1)

	styleStatPillHot = lipgloss.NewStyle().
				Background(lipgloss.Color("#33260E")).
				Foreground(colorUnread).
				Bold(true).
				Padding(0, 1)

	styleStatPillActive = lipgloss.NewStyle().
				Background(lipgloss.Color("#122A44")).
				Foreground(colorInProg).
				Bold(true).
				Padding(0, 1)

	styleSelectedRow = lipgloss.NewStyle().Background(colorSelected)

	styleValuePill = lipgloss.NewStyle().
			Background(colorSelected).
			Foreground(colorAccent).
			Bold(true).
			Padding(0, 1)

	styleButton = lipgloss.NewStyle().
			Background(colorPrimary).
			Foreground(lipgloss.Color("#FFFFFF")).
			Bold(true).
			Padding(0, 1)

	styleButtonDanger = lipgloss.NewStyle().
				Background(lipgloss.Color("#4A1D2B")).
				Foreground(lipgloss.Color("#FF8FA3")).
				Bold(true).
				Padding(0, 1)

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
				Background(lipgloss.Color("#A78BFA")).
				Foreground(lipgloss.Color("#140B2E")).
				Bold(true)

	styleInactiveTab = lipgloss.NewStyle().
				Background(colorSurface).
				Foreground(colorMuted)

	styleInactiveTabCount = lipgloss.NewStyle().
				Background(colorSelected).
				Foreground(colorAccent).
				Bold(true)

	// Chrome: top bar and footer share these styles so every screen lines up.
	styleBar = lipgloss.NewStyle().
			Background(colorBarBg).
			Foreground(colorBarFg)

	styleBarBrand = lipgloss.NewStyle().
			Background(colorPrimary).
			Foreground(lipgloss.Color("#FFFFFF")).
			Bold(true).
			Padding(0, 1)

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
			Background(colorSelected).
			Foreground(colorAccent).
			Bold(true)

	styleFooterKeyHot = lipgloss.NewStyle().
				Background(lipgloss.Color("#3A2030")).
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

// styleTextInput gives every editable field the same prompt, placeholder and
// cursor treatment so forms read as one control language.
func styleTextInput(input *textinput.Model) {
	input.Prompt = "› "
	input.PromptStyle = lipgloss.NewStyle().Foreground(colorAccent).Bold(true)
	input.TextStyle = lipgloss.NewStyle().Foreground(colorText)
	input.PlaceholderStyle = lipgloss.NewStyle().Foreground(colorMuted)
	input.Cursor.Style = lipgloss.NewStyle().Foreground(colorPrimary)
}
