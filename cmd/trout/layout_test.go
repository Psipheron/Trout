package main

import (
	"strings"
	"testing"
	"time"

	"github.com/charmbracelet/lipgloss"
)

func layoutStore() *Store {
	now := time.Now()
	return &Store{Tasks: []*Task{
		{
			ID: "1", Title: "Reply to Alice about the launch schedule", Status: StatusInProgress,
			CreatedAt: now, Category: CategoryEmail, HasUnread: true, Tags: []string{"launch"},
			Description: "Alice is asking about the launch schedule.",
			Comments: []Comment{
				{ID: "c1", Author: "agent", Body: "Alice asked whether Friday still works.", CreatedAt: now},
				{ID: "c2", Author: "user", Body: "Yes, confirm Friday.", CreatedAt: now},
			},
		},
		{ID: "2", Title: "Fix login redirect bug", Status: StatusTodo, CreatedAt: now, Category: CategoryCoding},
		{ID: "3", Title: "Plan sprint retro", Status: StatusDone, CreatedAt: now, Category: CategoryCalendar},
		{ID: "4", Title: "Draft onboarding email", Status: StatusTodo, CreatedAt: now, Category: CategoryEmail, Processing: true, CurrentActivity: "drafting reply"},
		{ID: "5", Title: "Sort paperwork", Status: StatusTodo, CreatedAt: now, Category: CategoryPending},
	}}
}

func TestScreensFitTerminal(t *testing.T) {
	store := layoutStore()
	sizes := [][2]int{{40, 12}, {80, 24}, {120, 40}}

	for _, size := range sizes {
		w, h := size[0], size[1]
		cases := map[string]string{
			"list":   func() string { m := newListModel(store); m.width, m.height = w, h; return m.View() }(),
			"detail": func() string { return newDetailModel(store, store.Tasks[0], w, h).View() }(),
			"config": func() string { return newConfigModel(store, defaultConfig(), w, h).View() }(),
			"conductor": func() string {
				m := newListModel(store)
				m.tab = tabConductor
				m.width, m.height = w, h
				m.conductor.layout(w, h)
				m.conductor.entries = append(m.conductor.entries,
					conductorEntry{kind: conductorUser, text: "create a coding task to fix the login redirect bug and check my calendar tomorrow"},
					conductorEntry{kind: conductorAssistant, text: "I created the coding task. Your calendar is clear tomorrow morning.", actions: []string{"created task Fix login redirect"}},
				)
				return m.View()
			}(),
			"skills": func() string {
				return skillModel{width: w, height: h, skills: []skill{
					{Name: "explore", Description: "Show the tree", Triggers: []string{"tree"}},
				}}.View()
			}(),
		}

		for name, out := range cases {
			lines := strings.Split(out, "\n")
			if len(lines) > h {
				t.Errorf("%s at %dx%d rendered %d lines, want <= %d", name, w, h, len(lines), h)
			}
			for i, line := range lines {
				if lw := lipgloss.Width(line); lw > w {
					t.Errorf("%s at %dx%d line %d is %d cells wide, want <= %d", name, w, h, i, lw, w)
				}
			}
			if !strings.Contains(out, "TROUT") {
				t.Errorf("%s at %dx%d is missing the top bar", name, w, h)
			}
		}
	}
}

func TestTabBarSpansScreenWidth(t *testing.T) {
	m := newListModel(layoutStore())
	m.tabs = defaultTabs()
	for _, width := range []int{60, 80, 120} {
		bar := m.renderTabs(width)
		if got := lipgloss.Width(bar); got != width {
			t.Fatalf("tab bar width = %d, want %d", got, width)
		}
		for _, label := range tabLabels {
			if !strings.Contains(bar, label) {
				t.Fatalf("tab bar missing %q: %q", label, bar)
			}
		}
	}
}

func TestConfigViewKeepsFocusedRowVisible(t *testing.T) {
	m := newConfigModel(&Store{}, defaultConfig(), 80, 24)
	m.cursor = cfgDaemonBtn

	out := m.View()
	for _, want := range []string{"Daemon", "of"} {
		if !strings.Contains(out, want) {
			t.Errorf("config view missing %q; focused row scrolled out of view:\n%s", want, out)
		}
	}
}
