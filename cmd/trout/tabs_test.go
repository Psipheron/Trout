package main

import (
	"strings"
	"testing"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
)

func keyRune(r rune) tea.KeyMsg {
	return tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune{r}}
}

func TestNormalizeTabsKeepsBuiltinsAndCustoms(t *testing.T) {
	custom := TabConfig{
		ID:            "rust",
		Name:          "  Rust  ",
		Category:      CategoryCoding,
		Model:         "claude-test",
		RestrictTools: true,
		Tools:         []string{"read_file", "read_file", "not-a-tool"},
	}
	tabs := normalizeTabs(append(defaultTabs(), custom))
	if len(tabs) != len(defaultTabs())+1 {
		t.Fatalf("tabs = %d, want %d", len(tabs), len(defaultTabs())+1)
	}
	for i, builtin := range defaultTabs() {
		if tabs[i].ID != builtin.ID || !tabs[i].Builtin {
			t.Fatalf("tab %d = %+v, want built-in %s", i, tabs[i], builtin.ID)
		}
	}
	got := tabs[len(tabs)-1]
	if got.Builtin || got.Name != "Rust" || got.Model != "claude-test" {
		t.Fatalf("custom tab = %+v", got)
	}
	if !got.RestrictTools || len(got.Tools) != 1 || got.Tools[0] != "read_file" {
		t.Fatalf("custom tools = %+v", got.Tools)
	}
}

func TestTabMembershipAndModelOverride(t *testing.T) {
	cfg := defaultConfig()
	cfg.Tabs = normalizeTabs(append(cfg.Tabs, TabConfig{
		ID:       "rust",
		Name:     "Rust",
		Category: CategoryCoding,
		Model:    "tab-model",
	}))
	rust, ok := cfg.tabByID("rust")
	if !ok {
		t.Fatal("custom tab missing")
	}
	coding, _ := cfg.tabByID(tabIDCoding)

	assigned := &Task{ID: "a", Category: CategoryCoding, TabID: "rust"}
	if !taskInTabConfig(rust, assigned) {
		t.Fatal("assigned task not in custom tab")
	}
	if taskInTabConfig(coding, assigned) {
		t.Fatal("assigned custom task leaked into built-in Coding")
	}
	plain := &Task{ID: "b", Category: CategoryCoding}
	if !taskInTabConfig(coding, plain) {
		t.Fatal("unassigned task missing from built-in Coding")
	}
	if taskInTabConfig(rust, plain) {
		t.Fatal("unassigned task leaked into custom tab")
	}

	run := configForTask(cfg, assigned)
	if run.Model != "tab-model" {
		t.Fatalf("model = %q, want tab override", run.Model)
	}
	if cfg.Model == "tab-model" {
		t.Fatal("configForTask mutated the global config")
	}
	plainRun := configForTask(cfg, plain)
	if plainRun.Model != cfg.Model {
		t.Fatalf("plain task model = %q, want global %q", plainRun.Model, cfg.Model)
	}
}

func TestTabToolFilterNarrowsCategoryScope(t *testing.T) {
	tab := TabConfig{
		ID:            "rust",
		Name:          "Rust",
		Category:      CategoryCoding,
		RestrictTools: true,
		Tools:         []string{"read_file"},
	}
	filter := toolFilterForTab(&tab, CategoryCoding)
	exec := &Executor{category: CategoryCoding, toolFilter: filter, tab: &tab}
	if !exec.toolAllowed("read_file") {
		t.Fatal("read_file should be allowed")
	}
	if exec.toolAllowed("run_command") {
		t.Fatal("run_command should be blocked by the tab")
	}
	if exec.toolAllowed("list_calendar_events") {
		t.Fatal("calendar tools should stay blocked for Coding")
	}
	names := map[string]bool{}
	for _, schema := range toolSchemasForExecutor(exec) {
		names[schema.Name] = true
	}
	if !names["read_file"] || names["run_command"] {
		t.Fatalf("schemas = %v", names)
	}
}

func TestAddTaskUsesActiveCustomTab(t *testing.T) {
	withTempStore(t)
	store := &Store{}
	m := newListModel(store)
	m.tabs = normalizeTabs(append(defaultTabs(), TabConfig{
		ID:       "deep",
		Name:     "Deep work",
		Category: CategoryOther,
	}))
	m.tab = len(m.tabs) - 1
	m.inputTitle.SetValue("Write the design doc")
	m.inputDesc.SetValue("Cover the migration plan.")

	model, _ := m.updateAddDesc(tea.KeyMsg{Type: tea.KeyEnter})
	m = model.(listModel)
	if len(store.Tasks) != 1 {
		t.Fatalf("tasks = %d, want 1", len(store.Tasks))
	}
	task := store.Tasks[0]
	if task.TabID != "deep" || task.Category != CategoryOther {
		t.Fatalf("task tab/category = %q / %q", task.TabID, task.Category)
	}
	if !m.taskInTab(task) {
		t.Fatal("new task is not visible in its custom tab")
	}
}

func TestTabManagerAddsAndPersistsTab(t *testing.T) {
	withTempConfig(t)
	withTempStore(t)
	if err := saveConfig(defaultConfig()); err != nil {
		t.Fatal(err)
	}
	store := &Store{}
	m := newTabManagerModel(newListModel(store), 100, 30)
	model, _ := m.Update(keyRune('a'))
	m = model.(tabManagerModel)

	m.editor.tab.Name = "Rust workspace"
	m.editor.tab.Category = CategoryCoding
	m.editor.tab.Model = "claude-test"
	model, _ = m.saveEditor()
	m = model.(tabManagerModel)

	fresh, err := loadConfig()
	if err != nil {
		t.Fatal(err)
	}
	var found *TabConfig
	for i := range fresh.Tabs {
		if fresh.Tabs[i].Name == "Rust workspace" {
			found = &fresh.Tabs[i]
			break
		}
	}
	if found == nil {
		t.Fatalf("new tab not saved: %+v", fresh.Tabs)
	}
	if found.Category != CategoryCoding || found.Model != "claude-test" || found.Builtin {
		t.Fatalf("saved tab = %+v", *found)
	}
}

func TestTabManagerViewsFitTerminal(t *testing.T) {
	withTempConfig(t)
	if err := saveConfig(defaultConfig()); err != nil {
		t.Fatal(err)
	}
	for _, size := range [][2]int{{40, 12}, {80, 24}, {120, 40}} {
		width, height := size[0], size[1]
		m := newTabManagerModel(newListModel(&Store{}), width, height)
		cases := map[string]string{
			"list": m.View(),
			"edit": func() string {
				m.editor = m.newEditor(defaultTabs()[tabCoding], false)
				m.view = tabManagerEdit
				return m.View()
			}(),
			"tools": func() string {
				m.editor = m.newEditor(defaultTabs()[tabCoding], false)
				m.editor.enterTools()
				m.view = tabManagerTools
				return m.View()
			}(),
		}
		for name, out := range cases {
			lines := strings.Split(out, "\n")
			if len(lines) > height {
				t.Errorf("%s at %dx%d rendered %d lines, want <= %d", name, width, height, len(lines), height)
			}
			for i, line := range lines {
				if w := lipgloss.Width(line); w > width {
					t.Errorf("%s at %dx%d line %d is %d cells: %q", name, width, height, i, w, line)
				}
			}
			if !strings.Contains(out, "TROUT") {
				t.Errorf("%s at %dx%d missing top bar", name, width, height)
			}
		}
	}
}

func TestRestrictedTabPromptNamesOnlyAllowedTools(t *testing.T) {
	cfg := defaultConfig()
	task := &Task{ID: "t", Title: "Work", Category: CategoryCoding}
	tab := TabConfig{
		ID:            "rust",
		Name:          "Rust",
		Category:      CategoryCoding,
		RestrictTools: true,
		Tools:         []string{"read_file"},
	}
	prompt := buildAgentSystemPromptForTab(cfg, task, "/tmp", CategoryCoding, nil, &tab)
	if !strings.Contains(prompt, "read_file") {
		t.Fatalf("prompt missing allowed tool:\n%s", prompt)
	}
	if strings.Contains(prompt, "run_command") {
		t.Fatalf("prompt leaked a blocked tool:\n%s", prompt)
	}
}
