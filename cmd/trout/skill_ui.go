package main

import (
	"fmt"
	"strings"

	tea "github.com/charmbracelet/bubbletea"
)

// skillModel browses the .qmd skills installed in the skills directory. It is
// read-only: skills are edited as files, and r reloads them from disk.
type skillModel struct {
	skills        []skill
	errs          []error
	cursor        int
	detail        bool
	width, height int
	returnTo      listModel
}

func newSkillModel(returnTo listModel, w, h int) skillModel {
	m := skillModel{width: w, height: h, returnTo: returnTo}
	m.reload()
	return m
}

func (m *skillModel) reload() {
	m.skills, m.errs = loadSkills()
	if len(m.skills) == 0 {
		m.cursor = 0
		m.detail = false
	} else if m.cursor >= len(m.skills) {
		m.cursor = len(m.skills) - 1
	}
}

func (m skillModel) Init() tea.Cmd { return nil }

func (m skillModel) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := msg.(type) {
	case tea.WindowSizeMsg:
		m.width, m.height = msg.Width, msg.Height

	case tea.KeyMsg:
		switch msg.String() {
		case "esc", "q":
			if m.detail {
				m.detail = false
				return m, nil
			}
			return m.returnTo.restored(m.returnTo.store, m.width, m.height), storeTick(false)
		case "ctrl+c":
			return m, tea.Quit
		case "up", "k":
			if m.cursor > 0 {
				m.cursor--
			}
		case "down", "j":
			if m.cursor < len(m.skills)-1 {
				m.cursor++
			}
		case "enter":
			if m.cursor >= 0 && m.cursor < len(m.skills) {
				m.detail = !m.detail
			}
		case "r":
			m.reload()
		}
	}
	return m, nil
}

func (m skillModel) View() string {
	width, height := screenWidth(m.width), screenHeight(m.height)
	if m.detail && m.cursor >= 0 && m.cursor < len(m.skills) {
		return m.renderSkillDetail(m.skills[m.cursor], width, height)
	}

	var b strings.Builder
	b.WriteString(styleTitle.Render("Installed skills"))
	b.WriteString("  ")
	b.WriteString(styleMuted.Render(skillsDir()))
	b.WriteString("\n\n")

	if len(m.skills) == 0 {
		fmt.Fprintf(&b, "%s\n", styleMuted.Render(
			"No loadable .qmd skills here yet. Add one and press r to reload."))
	}
	for i, s := range m.skills {
		plain := fmt.Sprintf("%s — %s", s.Name, s.Description)
		promptOnly := len(s.Chunks) == 0
		if promptOnly {
			plain += "  [prompt only]"
		}
		if i == m.cursor {
			b.WriteString(styleSelected.Render(padVisible("  "+plain, width-4)))
		} else {
			line := "  " + fmt.Sprintf("%s — %s", s.Name, s.Description)
			if promptOnly {
				line += "  " + styleMuted.Render("[prompt only]")
			}
			b.WriteString(line)
		}
		b.WriteString("\n")
	}

	if len(m.errs) > 0 {
		b.WriteString("\n")
		b.WriteString(styleActivity.Render(fmt.Sprintf("%d skill file(s) failed to load:", len(m.errs))))
		b.WriteString("\n")
		for _, err := range m.errs {
			b.WriteString(styleMuted.Render("  ! " + truncate(err.Error(), 120)))
			b.WriteString("\n")
		}
	}

	right := fmt.Sprintf("%d %s", len(m.skills), plural(len(m.skills), "skill", "skills"))
	return renderScreen(width, height, "Skills", right, paddedBody(b.String()), []keyHint{
		{key: "j/k", label: "move"},
		{key: "enter", label: "details"},
		{key: "r", label: "reload"},
		{key: "esc", label: "back"},
	})
}

func (m skillModel) renderSkillDetail(s skill, width, height int) string {
	var b strings.Builder
	b.WriteString(styleH1.Render(s.Name))
	b.WriteString("\n")
	if s.Description != "" {
		b.WriteString(styleSubtext.Render(s.Description))
		b.WriteString("\n")
	}
	if len(s.Triggers) > 0 {
		b.WriteString(styleMuted.Render("triggers: " + strings.Join(s.Triggers, ", ")))
		b.WriteString("\n")
	}
	b.WriteString(styleMuted.Render(s.Path))
	b.WriteString("\n")
	b.WriteString(styleBorderRule.Render(strings.Repeat("─", width-4)))
	b.WriteString("\n\n")

	if s.Body != "" {
		b.WriteString(s.Body)
		b.WriteString("\n\n")
	}
	for _, chunk := range s.Chunks {
		b.WriteString(styleMuted.Render(fmt.Sprintf("```{%s}", chunk.Lang)))
		b.WriteString("\n")
		b.WriteString(chunk.Source)
		b.WriteString("\n")
		b.WriteString(styleMuted.Render("```"))
		b.WriteString("\n\n")
	}

	return renderScreen(width, height, "Skill", s.Name, paddedBody(b.String()), []keyHint{
		{key: "esc", label: "back"},
		{key: "r", label: "reload"},
	})
}
