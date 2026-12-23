package main

import (
	"testing"

	tea "github.com/charmbracelet/bubbletea"
)

func TestTaskDetailReturnsToPreviousTab(t *testing.T) {
	store := &Store{Tasks: []*Task{
		{ID: "e", Title: "Email task", Category: CategoryEmail},
		{ID: "c", Title: "Coding task", Category: CategoryCoding},
	}}
	m := newListModel(store)
	m.width, m.height = 80, 24
	m.tab = tabCoding
	m.filterQuery = "task"

	model, _ := m.updateList(tea.KeyMsg{Type: tea.KeyEnter})
	detail, ok := model.(detailModel)
	if !ok {
		t.Fatalf("enter returned %T, want detailModel", model)
	}

	back, _ := detail.Update(tea.KeyMsg{Type: tea.KeyEsc})
	list, ok := back.(listModel)
	if !ok {
		t.Fatalf("esc returned %T, want listModel", back)
	}
	if list.tab != tabCoding {
		t.Fatalf("tab after closing detail = %v, want %v", list.tab, tabCoding)
	}
	if list.filterQuery != "task" {
		t.Fatalf("filter after closing detail = %q, want %q", list.filterQuery, "task")
	}
}

func TestConfigReturnsToPreviousTab(t *testing.T) {
	store := &Store{Tasks: []*Task{{ID: "e", Title: "Email task", Category: CategoryEmail}}}
	m := newListModel(store)
	m.width, m.height = 80, 24
	m.tab = tabEmail

	model, _ := m.updateList(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{'c'}})
	config, ok := model.(configModel)
	if !ok {
		t.Fatalf("c returned %T, want configModel", model)
	}

	back, _ := config.Update(tea.KeyMsg{Type: tea.KeyEsc})
	list, ok := back.(listModel)
	if !ok {
		t.Fatalf("esc returned %T, want listModel", back)
	}
	if list.tab != tabEmail {
		t.Fatalf("tab after closing config = %v, want %v", list.tab, tabEmail)
	}
}
