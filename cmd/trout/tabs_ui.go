package main

import (
	"fmt"
	"strings"

	"github.com/charmbracelet/bubbles/textinput"
	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
)

type tabManagerView int

const (
	tabManagerList tabManagerView = iota
	tabManagerEdit
	tabManagerTools
)

type tabEditorField int

const (
	tabFieldName tabEditorField = iota
	tabFieldCategory
	tabFieldModel
	tabFieldTools
	tabFieldSave
	tabFieldCount
)

type tabEditor struct {
	tab         TabConfig
	isNew       bool
	cursor      tabEditorField
	editing     bool
	input       textinput.Model
	toolCursor  int
	toolDefault bool
	selected    map[string]bool
}

type tabManagerModel struct {
	store     *Store
	cfg       *Config
	cursor    int
	view      tabManagerView
	editor    tabEditor
	width     int
	height    int
	returnTo  listModel
	statusMsg string
}

func newTabManagerModel(returnTo listModel, w, h int) tabManagerModel {
	cfg, err := loadConfig()
	if err != nil || cfg == nil {
		cfg = defaultConfig()
	}
	cfg.Tabs = normalizeTabs(cfg.Tabs)

	cursor := returnTo.tab
	if cursor < 0 || cursor >= len(cfg.Tabs) {
		cursor = 0
	}

	ti := textinput.New()
	ti.CharLimit = 80
	styleTextInput(&ti)

	store := returnTo.store
	if store == nil {
		store = &Store{}
	}

	return tabManagerModel{
		store:    store,
		cfg:      cfg,
		cursor:   cursor,
		width:    w,
		height:   h,
		returnTo: returnTo,
		editor: tabEditor{
			input: ti,
		},
	}
}

func (m tabManagerModel) Init() tea.Cmd { return nil }

func (m tabManagerModel) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := msg.(type) {
	case tea.WindowSizeMsg:
		m.width, m.height = msg.Width, msg.Height
	case tea.KeyMsg:
		switch m.view {
		case tabManagerList:
			return m.updateList(msg)
		case tabManagerEdit:
			if m.editor.editing {
				return m.updateEditInput(msg)
			}
			return m.updateEditor(msg)
		case tabManagerTools:
			return m.updateTools(msg)
		}
	}
	if m.editor.editing {
		var cmd tea.Cmd
		m.editor.input, cmd = m.editor.input.Update(msg)
		return m, cmd
	}
	return m, nil
}

func (m tabManagerModel) updateList(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	tabs := m.cfg.Tabs
	switch msg.String() {
	case "esc", "q", "T":
		return m.returnTo.restored(m.store, m.width, m.height), nil
	case "ctrl+c":
		return m, tea.Quit
	case "up", "k":
		if m.cursor > 0 {
			m.cursor--
		}
	case "down", "j":
		if m.cursor < len(tabs)-1 {
			m.cursor++
		}
	case "a":
		tab := TabConfig{
			ID:       nextTabID(tabs),
			Name:     "New tab",
			Category: CategoryPending,
			Builtin:  false,
		}
		m.editor = m.newEditor(tab, true)
		m.view = tabManagerEdit
		m.statusMsg = ""
	case "enter", "e":
		if m.cursor >= 0 && m.cursor < len(tabs) {
			m.editor = m.newEditor(tabs[m.cursor], false)
			m.view = tabManagerEdit
			m.statusMsg = ""
		}
	case "d":
		if m.cursor >= 0 && m.cursor < len(tabs) && !tabs[m.cursor].Builtin {
			tab := tabs[m.cursor]
			if m.cfg.removeTab(tab.ID) {
				_ = saveConfig(m.cfg)
				if m.store != nil {
					m.store.clearTabID(tab.ID)
				}
				if m.cursor >= len(m.cfg.Tabs) && m.cursor > 0 {
					m.cursor--
				}
				m.returnTo = m.returnTo.refreshedTabs()
				m.statusMsg = "Deleted tab " + tab.Name
			}
		} else {
			m.statusMsg = "Built-in tabs cannot be deleted."
		}
	}
	return m, nil
}

func (m tabManagerModel) newEditor(tab TabConfig, isNew bool) tabEditor {
	ti := textinput.New()
	ti.CharLimit = 80
	styleTextInput(&ti)
	editor := tabEditor{
		tab:   tab,
		isNew: isNew,
		input: ti,
	}
	return editor
}

func (m tabManagerModel) updateEditor(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	e := &m.editor
	switch msg.String() {
	case "esc":
		m.view = tabManagerList
		m.statusMsg = ""
		return m, nil
	case "ctrl+c":
		return m, tea.Quit
	case "ctrl+s":
		return m.saveEditor()
	case "up", "k", "shift+tab":
		e.moveCursor(-1)
	case "down", "j", "tab":
		e.moveCursor(1)
	case "left", "h", "right", "l":
		if e.cursor == tabFieldCategory && !e.tab.Builtin {
			e.cycleCategory(msg.String() == "right" || msg.String() == "l")
		}
	case "enter", " ":
		switch e.cursor {
		case tabFieldName:
			e.editing = true
			e.input.SetValue(e.tab.Name)
			e.input.SetCursor(len(e.input.Value()))
			e.input.Focus()
			return m, textinput.Blink
		case tabFieldCategory:
			if !e.tab.Builtin {
				e.cycleCategory(true)
			}
		case tabFieldModel:
			e.editing = true
			e.input.SetValue(e.tab.Model)
			e.input.SetCursor(len(e.input.Value()))
			e.input.Focus()
			return m, textinput.Blink
		case tabFieldTools:
			if e.tab.ID == tabIDConductor {
				m.statusMsg = "The Conductor uses its fixed action tools."
				return m, nil
			}
			e.enterTools()
			m.view = tabManagerTools
		case tabFieldSave:
			return m.saveEditor()
		}
	}
	return m, nil
}

func (m tabManagerModel) updateEditInput(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch msg.String() {
	case "esc":
		m.editor.editing = false
		m.editor.input.Blur()
		return m, nil
	case "enter":
		value := strings.TrimSpace(m.editor.input.Value())
		switch m.editor.cursor {
		case tabFieldName:
			m.editor.tab.Name = value
		case tabFieldModel:
			m.editor.tab.Model = value
		}
		m.editor.editing = false
		m.editor.input.Blur()
		return m, nil
	case "ctrl+c":
		return m, tea.Quit
	}
	var cmd tea.Cmd
	m.editor.input, cmd = m.editor.input.Update(msg)
	return m, cmd
}

func (m tabManagerModel) saveEditor() (tea.Model, tea.Cmd) {
	e := &m.editor
	e.tab.Name = strings.TrimSpace(e.tab.Name)
	if e.tab.Name == "" {
		e.tab.Name = "Untitled tab"
	}
	if !e.tab.Builtin {
		e.tab.Category = normalizeTabCategory(e.tab.Category)
	}
	if e.tab.ID == "" {
		e.tab.ID = nextTabID(m.cfg.Tabs)
	}
	m.cfg.upsertTab(e.tab)
	if err := saveConfig(m.cfg); err != nil {
		m.statusMsg = "Save failed: " + err.Error()
		return m, nil
	}
	m.cfg.Tabs = normalizeTabs(m.cfg.Tabs)
	m.cursor = 0
	for i, tab := range m.cfg.Tabs {
		if tab.ID == e.tab.ID {
			m.cursor = i
			break
		}
	}
	m.returnTo.tabs = m.cfg.Tabs
	m.returnTo.tab = m.cursor
	m.returnTo = m.returnTo.refreshedTabs()
	m.view = tabManagerList
	m.statusMsg = "Saved tab " + e.tab.Name
	return m, nil
}

func (e *tabEditor) moveCursor(dir int) {
	for {
		next := int(e.cursor) + dir
		if next >= int(tabFieldCount) {
			next = 0
		}
		if next < 0 {
			next = int(tabFieldCount) - 1
		}
		e.cursor = tabEditorField(next)
		if e.cursor != tabFieldCategory || !e.tab.Builtin {
			return
		}
	}
}

func (e *tabEditor) cycleCategory(forward bool) {
	order := []Category{
		CategoryCoding,
		CategoryEmail,
		CategoryCalendar,
		CategoryOther,
		CategoryPending,
	}
	next := order[0]
	current := normalizeTabCategory(e.tab.Category)
	for i, category := range order {
		if category == current {
			if forward {
				next = order[(i+1)%len(order)]
			} else {
				next = order[(i+len(order)-1)%len(order)]
			}
			break
		}
	}
	e.tab.Category = next
	e.keepCompatibleTools()
}

// keepCompatibleTools drops selections that the new category cannot use, so
// a tab cannot advertise a tool its own scope would block.
func (e *tabEditor) keepCompatibleTools() {
	if !e.tab.RestrictTools || e.tab.Category == CategoryPending || e.tab.Category == "" {
		return
	}
	kept := make([]string, 0, len(e.tab.Tools))
	for _, name := range e.tab.Tools {
		if toolAllowedForCategory(e.tab.Category, name) {
			kept = append(kept, name)
		}
	}
	e.tab.Tools = kept
}

func availableTabTools(category Category) []toolSchema {
	if category == CategoryPending || category == "" {
		return toolSchemas
	}
	return toolSchemasForCategory(category)
}

func (e *tabEditor) enterTools() {
	available := availableTabTools(e.tab.Category)
	e.selected = make(map[string]bool, len(available))
	if e.tab.RestrictTools {
		for _, name := range e.tab.Tools {
			e.selected[name] = true
		}
	} else {
		e.toolDefault = true
		for _, schema := range available {
			e.selected[schema.Name] = true
		}
	}
	e.toolCursor = 0
}

func (e *tabEditor) leaveTools() {
	if e.toolDefault {
		e.tab.RestrictTools = false
		e.tab.Tools = nil
		return
	}
	e.tab.RestrictTools = true
	e.tab.Tools = nil
	for _, schema := range availableTabTools(e.tab.Category) {
		if e.selected[schema.Name] {
			e.tab.Tools = append(e.tab.Tools, schema.Name)
		}
	}
}

func (m tabManagerModel) updateTools(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	e := &m.editor
	tools := availableTabTools(e.tab.Category)
	switch msg.String() {
	case "esc", "tab":
		e.leaveTools()
		m.view = tabManagerEdit
		return m, nil
	case "ctrl+c":
		return m, tea.Quit
	case "up", "k":
		if e.toolCursor > 0 {
			e.toolCursor--
		}
	case "down", "j":
		if e.toolCursor < len(tools)-1 {
			e.toolCursor++
		}
	case " ", "enter", "x":
		if e.toolCursor >= 0 && e.toolCursor < len(tools) {
			name := tools[e.toolCursor].Name
			e.selected[name] = !e.selected[name]
			e.toolDefault = false
		}
	case "a":
		for _, schema := range tools {
			e.selected[schema.Name] = true
		}
		e.toolDefault = false
	case "n":
		for _, schema := range tools {
			e.selected[schema.Name] = false
		}
		e.toolDefault = false
	case "d":
		e.toolDefault = true
		for _, schema := range tools {
			e.selected[schema.Name] = true
		}
	}
	return m, nil
}

func (m tabManagerModel) View() string {
	width, height := screenWidth(m.width), screenHeight(m.height)
	switch m.view {
	case tabManagerEdit:
		return m.viewEditor(width, height)
	case tabManagerTools:
		return m.viewTools(width, height)
	default:
		return m.viewList(width, height)
	}
}

func (m tabManagerModel) viewList(width, height int) string {
	tabs := m.cfg.Tabs
	visible := max(1, height-8)
	scroll := 0
	if m.cursor >= visible {
		scroll = m.cursor - visible + 1
	}
	end := min(len(tabs), scroll+visible)

	heading := styleTitle.Render("Tabs") + styleMuted.Render(fmt.Sprintf("  %d total", len(tabs)))
	if len(tabs) > visible {
		heading += styleMuted.Render(fmt.Sprintf("  %d–%d", scroll+1, end))
	}
	body := heading + "\n" + styleMuted.Render("  Add custom tabs and give each one its own tools and model.") + "\n\n"
	body += "  " + styleColumnHeader.Render("TAB") +
		strings.Repeat(" ", 21) +
		styleColumnHeader.Render("SCOPE") + "\n"
	for i := scroll; i < end; i++ {
		body += m.renderTabRow(i, tabs[i], i == m.cursor, width) + "\n"
	}
	if m.statusMsg != "" {
		body += "\n " + styleSuccess.Render("✓ "+m.statusMsg)
	}
	return renderScreen(width, height, "Tabs", "tool + model scope", paddedBody(body), []keyHint{
		{key: "a", label: "add tab"},
		{key: "enter", label: "edit"},
		{key: "d", label: "delete", hot: true},
		{key: "esc", label: "back"},
	})
}

func (m tabManagerModel) renderTabRow(index int, tab TabConfig, selected bool, width int) string {
	gutter := "  "
	if selected {
		gutter = styleSelectedBar.Render("▌") + " "
	}
	name := tab.Name
	kind := "custom"
	if tab.Builtin {
		kind = "built-in"
	}
	nameStyle := styleTaskTitle
	if selected {
		nameStyle = styleTaskTitleSelected
	}
	nameCell := nameStyle.Render(truncate(name, 22))
	gap := max(1, 24-lipgloss.Width(nameCell))
	scope := tabCategoryLabel(tab)
	if width >= 72 {
		scope += styleMuted.Render(" · " + tabModelLabel(tab, m.cfg))
	}
	if width >= 90 {
		scope += styleMuted.Render(" · tools " + tabToolsLabel(tab, tab.Category))
	}
	scope += styleMuted.Render("  " + kind)
	line := nameCell + strings.Repeat(" ", gap) + styleSubtext.Render(scope)
	if selected {
		line = styleSelectedRow.Render(line)
	}
	return gutter + line
}

func (m tabManagerModel) viewEditor(width, height int) string {
	e := m.editor
	title := "Edit tab"
	if e.isNew {
		title = "New tab"
	}
	heading := styleTitle.Render(title) + styleMuted.Render("  "+e.tab.Name)
	body := heading + "\n\n"
	body += m.renderEditorRow(tabFieldName, "Name", e.tab.Name, width)
	body += "\n" + m.renderEditorRow(tabFieldCategory, "Category", tabCategoryLabel(e.tab), width)
	body += "\n" + m.renderEditorRow(tabFieldModel, "Model", tabModelLabel(e.tab, m.cfg), width)
	body += "\n" + m.renderEditorRow(tabFieldTools, "Tools", tabToolsLabel(e.tab, e.tab.Category), width)
	if e.tab.Category == CategoryCoding {
		body += "\n" + styleMuted.Render("  Coding tasks run in smelt; this tool set covers Trout's fallback executor.")
	} else if e.tab.ID == tabIDConductor {
		body += "\n" + styleMuted.Render("  The Conductor always uses its fixed task-action tools.")
	}
	body += "\n\n" + m.renderEditorRow(tabFieldSave, "Save", "write these settings", width)
	if e.editing {
		body += "\n\n" + styleMuted.Render("Editing: ") + e.input.View()
	}
	if m.statusMsg != "" {
		body += "\n\n" + styleSuccess.Render("✓ "+m.statusMsg)
	}
	help := []keyHint{
		{key: "↑↓", label: "field"},
		{key: "enter", label: "edit/select"},
		{key: "ctrl+s", label: "save"},
		{key: "esc", label: "back"},
	}
	return renderScreen(width, height, "Tabs", "tool + model scope", paddedBody(body), help)
}

func (m tabManagerModel) renderEditorRow(field tabEditorField, label, value string, width int) string {
	selected := m.editor.cursor == field
	prefix := "  "
	if selected {
		prefix = styleSelectedBar.Render("▌") + " "
	}
	labelStyle := lipgloss.NewStyle().Foreground(colorSubtext).Width(12)
	if selected {
		labelStyle = labelStyle.Foreground(lipgloss.Color("#FFFFFF")).Bold(true)
	}
	val := value
	if m.editor.editing && selected {
		val = m.editor.input.View()
	}
	if field == tabFieldSave {
		val = styleButton.Render("Save settings")
	} else if selected {
		val = styleSubtext.Render(val)
	} else {
		val = styleMuted.Render(val)
	}
	line := labelStyle.Render(label) + " " + val
	if selected && !m.editor.editing {
		line = styleSelectedRow.Render(line)
	}
	return prefix + line
}

func (m tabManagerModel) viewTools(width, height int) string {
	e := m.editor
	tools := availableTabTools(e.tab.Category)
	heading := styleTitle.Render("Tools") + styleMuted.Render("  "+e.tab.Name)
	if e.toolDefault {
		heading += "  " + styleMuted.Render("(category defaults)")
	}
	body := heading + "\n\n"
	visible := max(1, height-8)
	scroll := 0
	if e.toolCursor >= visible {
		scroll = e.toolCursor - visible + 1
	}
	end := min(len(tools), scroll+visible)
	if len(tools) > visible {
		body += styleMuted.Render(fmt.Sprintf("%d–%d of %d\n\n", scroll+1, end, len(tools)))
	}
	for i := scroll; i < end; i++ {
		schema := tools[i]
		check := "[ ]"
		if e.selected[schema.Name] {
			check = "[x]"
		}
		prefix := "  "
		if i == e.toolCursor {
			prefix = styleSelectedBar.Render("▌") + " "
		}
		line := prefix + styleTag.Render(check) + " " + styleTaskTitle.Render(truncate(schema.Name, 24))
		if width >= 64 {
			line += "  " + styleMuted.Render(truncate(schema.Description, max(10, width-42)))
		}
		body += line + "\n"
	}
	help := []keyHint{
		{key: "space", label: "toggle"},
		{key: "a", label: "all"},
		{key: "n", label: "none"},
		{key: "d", label: "default"},
		{key: "esc", label: "done"},
	}
	return renderScreen(width, height, "Tabs", "tool + model scope", paddedBody(body), help)
}
