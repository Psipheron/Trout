package main

import (
	"fmt"
	"strings"

	"github.com/charmbracelet/bubbles/textinput"
	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
)

type listView int

const (
	viewList listView = iota
	viewAddTitle
	viewAddDesc
	viewFilter
	viewTags
)

type tabKind = int

const (
	tabEmail tabKind = iota
	tabCoding
	tabCalendar
	tabOther
	tabConductor
	tabCount
)

// tabLabels keeps the built-in tab names available to callers and tests that
// predate configurable tabs. The live tab list is listModel.tabs.
var tabLabels = []string{"Email", "Coding", "Calendar", "Other", "Conductor"}

type listModel struct {
	store          *Store
	tabs           []TabConfig
	cursor         int
	tab            tabKind
	view           listView
	statusMsg      string
	inputTitle     textinput.Model
	inputDesc      textinput.Model
	filterInput    textinput.Model
	filterQuery    string
	tagsInput      textinput.Model
	width          int
	height         int
	spinnerFrame   int
	conductor      *conductorTab
	voiceAutostart bool
}

func newListModel(store *Store) listModel {
	return newListModelAt(store, tabOther, false)
}

func newListModelAt(store *Store, tab tabKind, autoVoice bool) listModel {
	ti := textinput.New()
	ti.Placeholder = "Task title..."
	ti.CharLimit = 120

	td := textinput.New()
	td.Placeholder = "Description (optional)..."
	td.CharLimit = 500

	fi := textinput.New()
	fi.Placeholder = "Filter by title, description, or tag..."
	fi.CharLimit = 120

	tg := textinput.New()
	tg.Placeholder = "tag-one, tag-two..."
	tg.CharLimit = 200
	styleTextInput(&ti)
	styleTextInput(&td)
	styleTextInput(&fi)
	styleTextInput(&tg)

	tabs := defaultTabs()
	if cfg, err := loadConfig(); err == nil && cfg != nil && len(cfg.Tabs) > 0 {
		tabs = cfg.Tabs
	}
	if int(tab) < 0 || int(tab) >= len(tabs) {
		tab = tabOther
	}

	return listModel{
		store:          store,
		tabs:           tabs,
		tab:            tab,
		inputTitle:     ti,
		inputDesc:      td,
		filterInput:    fi,
		tagsInput:      tg,
		conductor:      newConductorTab(autoVoice),
		voiceAutostart: autoVoice,
	}
}

func (m listModel) Init() tea.Cmd {
	if m.isConductorTab() && m.conductor != nil {
		return tea.Batch(
			storeTick(false),
			m.conductor.ensureCmd(m.currentConfig(), m.voiceAutostart),
			m.conductor.tickCmd(),
		)
	}
	return storeTick(false)
}

func (m listModel) tabsOrBuiltins() []TabConfig {
	if len(m.tabs) > 0 {
		return m.tabs
	}
	return defaultTabs()
}

func (m listModel) currentTab() TabConfig {
	tabs := m.tabsOrBuiltins()
	if m.tab < 0 {
		return tabs[0]
	}
	if m.tab >= len(tabs) {
		return tabs[len(tabs)-1]
	}
	return tabs[m.tab]
}

func (m listModel) currentTabID() string {
	return m.currentTab().ID
}

func (m listModel) isConductorTab() bool {
	return m.currentTab().ID == tabIDConductor
}

func (m listModel) isCodingTab() bool {
	return m.currentTab().Category == CategoryCoding
}

func (m listModel) tabTotal() int {
	return len(m.tabsOrBuiltins())
}

// refreshedTabs reloads configurable tabs after settings or the tab manager
// closes, keeping the same tab selected when it still exists.
func (m listModel) refreshedTabs() listModel {
	activeID := m.currentTabID()
	cfg, err := loadConfig()
	if err != nil || cfg == nil || len(cfg.Tabs) == 0 {
		m.tabs = defaultTabs()
	} else {
		m.tabs = cfg.Tabs
	}
	m.tab = 0
	found := false
	for i, tab := range m.tabs {
		if tab.ID == activeID {
			m.tab = i
			found = true
			break
		}
	}
	if !found {
		m.tab = min(tabOther, len(m.tabs)-1)
	}
	if m.tab >= len(m.tabs) {
		m.tab = max(0, len(m.tabs)-1)
	}
	return m
}

func (m listModel) tabIndexForTask(t *Task) int {
	tabs := m.tabsOrBuiltins()
	if t.TabID != "" {
		for i, tab := range tabs {
			if tab.ID == t.TabID {
				return i
			}
		}
	}
	category := effectiveCategory(t)
	for i, tab := range tabs {
		if tab.Builtin && tab.ID != tabIDConductor && categoryMatchesTab(tab.Category, category) {
			return i
		}
	}
	return -1
}

// taskInTab reports whether a task belongs in the active tab. Pending tasks
// wait in Other until the daemon classifies them.
func (m listModel) taskInTab(t *Task) bool {
	tab := m.currentTab()
	if t != nil && t.TabID != "" {
		found := false
		for _, candidate := range m.tabsOrBuiltins() {
			if candidate.ID == t.TabID {
				found = true
				break
			}
		}
		if !found {
			// The tab was deleted or the config was edited; fall back to the
			// built-in tab for the task's category.
			if !tab.Builtin {
				return false
			}
			return categoryMatchesTab(tab.Category, effectiveCategory(t))
		}
	}
	return taskInTabConfig(tab, t)
}

// speakFinishNoticesCmd hands every queued completion notice to the conductor.
// If the voice helper is not ready, the notices stay in the store and a later
// tick tries again.
func (m listModel) speakFinishNoticesCmd() tea.Cmd {
	if m.store == nil || m.conductor == nil || !m.conductor.canSpeakFinishNotice() {
		return nil
	}
	notices := m.store.takeFinishNotices()
	if len(notices) == 0 {
		return nil
	}
	return m.conductor.speakFinishNotices(notices)
}

func (m listModel) visibleTasks() []*Task {
	q := strings.ToLower(strings.TrimSpace(m.filterQuery))
	var out []*Task
	for _, t := range m.store.Tasks {
		if !m.taskInTab(t) {
			continue
		}
		if q == "" {
			out = append(out, t)
			continue
		}
		if strings.Contains(strings.ToLower(t.Title), q) ||
			strings.Contains(strings.ToLower(t.Description), q) {
			out = append(out, t)
			continue
		}
		for _, tag := range t.Tags {
			if strings.Contains(strings.ToLower(tag), q) {
				out = append(out, t)
				break
			}
		}
	}
	return out
}

func (m listModel) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := msg.(type) {
	case tea.WindowSizeMsg:
		m.width = msg.Width
		m.height = msg.Height
		if m.conductor != nil {
			m.conductor.layout(msg.Width, msg.Height)
		}

	case conductorConnectedMsg:
		if m.conductor == nil {
			return m, nil
		}
		return m, m.conductor.handleConnected(msg)

	case conductorTickMsg:
		if m.conductor == nil {
			return m, nil
		}
		m.conductor.ticking = false
		if !m.isConductorTab() {
			return m, nil
		}
		m.spinnerFrame++
		return m, tea.Batch(m.speakFinishNoticesCmd(), m.conductor.tickCmd())

	case conductorEventMsg:
		if m.conductor == nil {
			return m, nil
		}
		cmd := m.conductor.handleEvent(msg.client, msg.event)
		return m, cmd

	case conductorReplyMsg:
		if m.conductor == nil {
			return m, nil
		}
		cmd := m.conductor.handleReply(msg)
		if fresh, err := loadStore(); err == nil {
			m.store = fresh
		}
		return m, cmd

	case conductorSpeakMsg:
		if m.conductor != nil {
			m.conductor.handleSpeakResult(msg)
		}
		return m, nil

	case smeltAttachedMsg:
		if msg.err != nil {
			m.statusMsg = "smelt attach failed: " + msg.err.Error()
		} else {
			m.statusMsg = ""
		}
		if fresh, err := loadStore(); err == nil {
			m.store = fresh
		}
		return m, storeTick(false)

	case storeTickMsg:
		anyProcessing := false
		if fresh, err := loadStore(); err == nil {
			m.store = fresh
		}
		tasks := m.visibleTasks()
		if m.cursor >= len(tasks) && m.cursor > 0 {
			m.cursor = len(tasks) - 1
		}
		for _, t := range m.store.Tasks {
			if t.Processing {
				anyProcessing = true
				break
			}
		}
		m.spinnerFrame++
		return m, tea.Batch(storeTick(anyProcessing), m.speakFinishNoticesCmd())

	case tea.KeyMsg:
		if m.isConductorTab() && m.view == viewList {
			return m.updateConductor(msg)
		}
		switch m.view {
		case viewList:
			return m.updateList(msg)
		case viewAddTitle:
			return m.updateAddTitle(msg)
		case viewAddDesc:
			return m.updateAddDesc(msg)
		case viewFilter:
			return m.updateFilter(msg)
		case viewTags:
			return m.updateTags(msg)
		}
	}

	if m.view == viewAddTitle {
		var cmd tea.Cmd
		m.inputTitle, cmd = m.inputTitle.Update(msg)
		return m, cmd
	}
	if m.view == viewAddDesc {
		var cmd tea.Cmd
		m.inputDesc, cmd = m.inputDesc.Update(msg)
		return m, cmd
	}
	return m, nil
}

func (m listModel) updateList(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	tasks := m.visibleTasks()
	switch msg.String() {
	case "q", "ctrl+c":
		return m, tea.Quit

	case "1", "2", "3", "4", "5", "6", "7", "8", "9":
		idx := int(msg.String()[0] - '1')
		if idx < m.tabTotal() {
			m.tab = idx
			m.cursor = 0
			return m, m.enterTabCmd()
		}

	case "tab":
		m.tab = (m.tab + 1) % max(1, m.tabTotal())
		m.cursor = 0
		return m, m.enterTabCmd()

	case "shift+tab":
		m.tab = (m.tab + max(1, m.tabTotal()) - 1) % max(1, m.tabTotal())
		m.cursor = 0
		return m, m.enterTabCmd()

	case "up", "k":
		if m.cursor > 0 {
			m.cursor--
		}

	case "down", "j":
		if m.cursor < len(tasks)-1 {
			m.cursor++
		}

	case "n":
		m.view = viewAddTitle
		m.inputTitle.SetValue("")
		m.inputTitle.Focus()
		return m, textinput.Blink

	case "/":
		m.view = viewFilter
		m.filterInput.SetValue(m.filterQuery)
		m.filterInput.Focus()
		return m, textinput.Blink

	case "t":
		if len(tasks) > 0 {
			m.view = viewTags
			m.tagsInput.SetValue(strings.Join(tasks[m.cursor].Tags, ", "))
			m.tagsInput.Focus()
			return m, textinput.Blink
		}

	case "d":
		if len(tasks) > 0 {
			m.store.deleteTask(tasks[m.cursor].ID)
			if m.cursor >= len(m.visibleTasks()) && m.cursor > 0 {
				m.cursor--
			}
		}

	case "s":
		if len(tasks) > 0 {
			m.store.cycleStatus(tasks[m.cursor].ID)
		}

	case "R":
		if fresh, err := loadStore(); err == nil {
			m.store = fresh
			if m.cursor >= len(m.visibleTasks()) && m.cursor > 0 {
				m.cursor = len(m.visibleTasks()) - 1
			}
		}

	case "T":
		return newTabManagerModel(m, m.width, m.height), nil

	case "c":
		cfg, _ := loadConfig()
		if cfg == nil {
			cfg = defaultConfig()
		}
		config := newConfigModel(m.store, cfg, m.width, m.height)
		config.returnTo = m
		return config, nil

	case "K":
		return newSkillModel(m, m.width, m.height), nil

	case "enter":
		if len(tasks) > 0 {
			task := tasks[m.cursor]
			if task.HasUnread {
				if t := m.store.markRead(task.ID); t != nil {
					task = t
				}
			}
			// On the Coding tab, Enter attaches to the live smelt screen
			// session instead of opening the normal task thread.
			if m.isCodingTab() && task.SmeltScreen != "" {
				m.statusMsg = "Attaching to " + task.SmeltScreen + " — detach with Ctrl-A D"
				return m, attachSmeltCmd(task)
			}
			detail := newDetailModel(m.store, task, m.width, m.height)
			detail.returnTo = m
			return detail, storeTick(task.Processing)
		}
	}
	return m, nil
}

// currentConfig reloads config so a Conductor tab opened after a config change
// (or launched with --voice) sees the current voice settings.
func (m listModel) currentConfig() *Config {
	cfg, err := loadConfig()
	if err != nil || cfg == nil {
		return defaultConfig()
	}
	return cfg
}

// enterTabCmd starts or pauses the voice socket as the Conductor tab is opened
// or left. The helper stays warm between visits; only the microphone pauses.
func (m listModel) enterTabCmd() tea.Cmd {
	c := m.conductor
	if c == nil {
		return nil
	}
	if m.isConductorTab() {
		cfg := m.currentConfig()
		if c.client == nil {
			if !cfg.VoiceEnabled && !m.voiceAutostart && !c.forceVoice {
				c.state = "text only"
				c.status = "voice disabled — c config enables it"
				return nil
			}
			return tea.Batch(c.ensureCmd(cfg, false), c.tickCmd())
		}
		if !cfg.VoiceEnabled && !m.voiceAutostart && !c.forceVoice {
			return tea.Batch(c.pauseCmd(), c.tickCmd())
		}
		if c.helperBackend != "" && cfg.VoiceBackend != c.helperBackend {
			c.forceVoice = true
			return tea.Batch(c.ensureCmd(cfg, true), c.tickCmd())
		}
		// The shortcut is registered when the helper starts, so a changed
		// Dictation key takes effect on the next visit by restarting it once.
		if c.helperHotkey != "" && !strings.EqualFold(c.helperHotkey, effectiveHotkey(cfg)) {
			c.forceVoice = true
			c.restartHelper = true
			return tea.Batch(c.ensureCmd(cfg, true), c.tickCmd())
		}
		return tea.Batch(c.resumeCmd(), c.tickCmd())
	}
	return c.pauseCmd()
}

// updateConductor owns the Conductor tab's keys. Voice is the default input;
// i focuses a text fallback for noisy rooms or a missing helper.
func (m listModel) updateConductor(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	c := m.conductor
	if c == nil {
		return m, nil
	}
	if c.inputFocused {
		cmd, _ := c.updateInput(msg)
		return m, cmd
	}

	switch msg.String() {
	case "q", "ctrl+c":
		return m, tea.Quit

	case "1", "2", "3", "4", "5", "6", "7", "8", "9":
		idx := int(msg.String()[0] - '1')
		if idx < m.tabTotal() {
			m.tab = idx
			m.cursor = 0
			return m, m.enterTabCmd()
		}

	case "tab":
		m.tab = (m.tab + 1) % max(1, m.tabTotal())
		m.cursor = 0
		return m, m.enterTabCmd()

	case "shift+tab":
		m.tab = (m.tab + max(1, m.tabTotal()) - 1) % max(1, m.tabTotal())
		m.cursor = 0
		return m, m.enterTabCmd()

	case "i":
		c.inputFocused = true
		c.input.Focus()
		return m, textinput.Blink

	case "v":
		return m, tea.Batch(c.toggleListening(), c.tickCmd())

	case "s":
		return m, c.stopSpeaking()

	case "r":
		c.restartHelper = true
		return m, tea.Batch(c.ensureCmd(m.currentConfig(), true), c.tickCmd())

	case "T":
		return newTabManagerModel(m, m.width, m.height), nil

	case "c":
		cfg := m.currentConfig()
		config := newConfigModel(m.store, cfg, m.width, m.height)
		config.returnTo = m
		return config, nil

	case "esc":
		c.status = ""
		c.partial = ""
	}
	return m, nil
}

// restored returns the list screen to its previous state after a child view
// (task detail or config) closes. Keeping the whole listModel preserves the
// active tab, cursor, and filter instead of dropping back to the default tab.
func (m listModel) restored(store *Store, w, h int) listModel {
	if m.store == nil {
		m = newListModel(store)
	}
	m.store = store
	m.width, m.height = w, h
	m.view = viewList
	m = m.refreshedTabs()
	if n := len(m.visibleTasks()); n == 0 {
		m.cursor = 0
	} else if m.cursor >= n {
		m.cursor = n - 1
	}
	return m
}

func (m listModel) updateAddTitle(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch msg.String() {
	case "esc":
		m.view = viewList
		return m, nil
	case "enter":
		if strings.TrimSpace(m.inputTitle.Value()) != "" {
			m.view = viewAddDesc
			m.inputDesc.SetValue("")
			m.inputDesc.Focus()
			return m, textinput.Blink
		}
	case "ctrl+c":
		return m, tea.Quit
	}
	var cmd tea.Cmd
	m.inputTitle, cmd = m.inputTitle.Update(msg)
	return m, cmd
}

func (m listModel) updateAddDesc(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch msg.String() {
	case "esc":
		m.view = viewList
		return m, nil
	case "enter":
		tab := m.currentTab()
		category := CategoryPending
		tabID := ""
		switch tab.ID {
		case tabIDEmail:
			category = CategoryEmail
		case tabIDCoding:
			category = CategoryCoding
		case tabIDCalendar:
			category = CategoryCalendar
		case tabIDOther, tabIDConductor:
			category = CategoryPending
		default:
			if tab.Category != CategoryPending && tab.Category != "" {
				category = tab.Category
			}
			tabID = tab.ID
		}
		m.store.addTaskInTab(
			strings.TrimSpace(m.inputTitle.Value()),
			strings.TrimSpace(m.inputDesc.Value()),
			category,
			nil,
			false,
			tabID,
		)
		if n := len(m.visibleTasks()); n > 0 {
			m.cursor = n - 1
		}
		if category == CategoryPending {
			m.statusMsg = "Task queued for classification"
		} else {
			m.statusMsg = "Task added"
		}
		m.view = viewList
		return m, nil
	case "ctrl+c":
		return m, tea.Quit
	}
	var cmd tea.Cmd
	m.inputDesc, cmd = m.inputDesc.Update(msg)
	return m, cmd
}

func (m listModel) updateFilter(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch msg.String() {
	case "esc":
		m.view = viewList
		return m, nil
	case "enter":
		m.filterQuery = strings.TrimSpace(m.filterInput.Value())
		m.cursor = 0
		m.view = viewList
		return m, nil
	case "ctrl+c":
		return m, tea.Quit
	}
	var cmd tea.Cmd
	m.filterInput, cmd = m.filterInput.Update(msg)
	return m, cmd
}

func (m listModel) updateTags(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch msg.String() {
	case "esc":
		m.view = viewList
		return m, nil
	case "enter":
		tasks := m.visibleTasks()
		if m.cursor < len(tasks) {
			var tags []string
			for _, part := range strings.Split(m.tagsInput.Value(), ",") {
				if p := strings.TrimSpace(part); p != "" {
					tags = append(tags, p)
				}
			}
			m.store.setTags(tasks[m.cursor].ID, tags)
		}
		m.view = viewList
		return m, nil
	case "ctrl+c":
		return m, tea.Quit
	}
	var cmd tea.Cmd
	m.tagsInput, cmd = m.tagsInput.Update(msg)
	return m, cmd
}

func (m listModel) View() string {
	if m.view == viewList && m.isConductorTab() && m.conductor != nil {
		return m.conductor.render(m.width, m.height)
	}
	switch m.view {
	case viewAddTitle:
		return m.renderInput("New task", "Title", m.inputTitle, "enter to continue  •  esc to cancel")
	case viewAddDesc:
		return m.renderInput("New task", "Description", m.inputDesc, "enter to save  •  esc to cancel")
	case viewFilter:
		return m.renderInput("Filter tasks", "Filter", m.filterInput, "enter to apply  •  empty + enter to clear  •  esc to cancel")
	case viewTags:
		return m.renderInput("Edit tags", "Tags", m.tagsInput, "enter to save  •  comma-separated  •  esc to cancel")
	}
	return m.renderList()
}

func (m listModel) renderInput(section, label string, input textinput.Model, help string) string {
	width := screenWidth(m.width)
	boxW := width - 8
	if boxW > 64 {
		boxW = 64
	}
	if boxW < 28 {
		boxW = 28
	}
	input.Width = boxW - 8

	box := styleBorder.
		BorderForeground(colorPrimary).
		Width(boxW - 2). // Width includes padding; the border adds two columns.
		Render(
			styleTitle.Render(label) + "\n\n" +
				input.View() + "\n\n" +
				styleHelp.Render(help),
		)
	body := centeredBody(width, m.height, box)
	return renderScreen(width, m.height, section, "", body, []keyHint{
		{key: "enter", label: "confirm"},
		{key: "esc", label: "cancel"},
	})
}

// renderTabs draws the category tabs as equal-width segments that span the
// full terminal width. The active tab is a solid accent block and each tab
// carries its task count, so the bar reads as one organised strip.
func (m listModel) renderTabs(width int) string {
	width = screenWidth(width)
	tabs := m.tabsOrBuiltins()
	total := len(tabs)
	if total == 0 {
		return padVisible("", width)
	}
	counts := make([]int, total)
	for _, t := range m.store.Tasks {
		if idx := m.tabIndexForTask(t); idx >= 0 && idx < len(counts) {
			counts[idx]++
		}
	}

	showCounts := width >= total*14
	showGlyphs := width >= total*13
	gap := 1
	if width < total*10 {
		gap = 0
	}
	prefix := func(i int) string {
		if showCounts {
			return fmt.Sprintf(" %d ", i+1)
		}
		return fmt.Sprintf("%d ", i+1)
	}
	label := func(tab TabConfig) string {
		if showGlyphs {
			return tabGlyph(tab) + " " + tab.Name
		}
		return tab.Name
	}
	countLabel := func(i int, tab TabConfig) string {
		if tab.ID == tabIDConductor {
			if m.conductor != nil && m.conductor.live() {
				return "●"
			}
			return "○"
		}
		return fmt.Sprintf("%d", counts[i])
	}

	// Size tabs to their content when there is room, then spread the leftover
	// columns evenly. Equal-width segments are the fallback on narrow screens.
	widths := make([]int, total)
	natural := (total - 1) * gap
	for i, tab := range tabs {
		w := lipgloss.Width(prefix(i)) + lipgloss.Width(label(tab)) + 1
		if showCounts {
			w += lipgloss.Width(countLabel(i, tab)) + 1
		}
		widths[i] = w
		natural += w
	}
	if natural <= width {
		extra := width - natural
		for i := range widths {
			widths[i] += extra / total
			if i < extra%total {
				widths[i]++
			}
		}
	} else {
		avail := width - (total-1)*gap
		if avail < total*4 {
			avail = total * 4
		}
		base := avail / total
		rem := avail % total
		for i := range widths {
			widths[i] = base
			if i < rem {
				widths[i]++
			}
		}
	}

	var b strings.Builder
	for i, tab := range tabs {
		count := -3
		if showCounts {
			count = counts[i]
			if tab.ID == tabIDConductor {
				if m.conductor != nil && m.conductor.live() {
					count = -1
				} else {
					count = -2
				}
			}
		}
		b.WriteString(renderTabSegment(i, label(tab), count, i == m.tab, widths[i]))
		if gap > 0 && i < total-1 {
			b.WriteString(strings.Repeat(" ", gap))
		}
	}
	return padVisible(b.String(), width)
}

func tabGlyph(tab TabConfig) string {
	switch tab.ID {
	case tabIDEmail:
		return "✉"
	case tabIDCoding:
		return "⌘"
	case tabIDCalendar:
		return "◷"
	case tabIDConductor:
		return "◉"
	case tabIDOther:
		return "◇"
	}
	switch tab.Category {
	case CategoryEmail:
		return "✉"
	case CategoryCoding:
		return "⌘"
	case CategoryCalendar:
		return "◷"
	default:
		return "◆"
	}
}

func renderTabSegment(index int, label string, count int, active bool, width int) string {
	if width < 4 {
		width = 4
	}
	base, countStyle := styleInactiveTab, styleInactiveTabCount
	if active {
		base, countStyle = styleActiveTab, styleActiveTabCount
	}

	prefix := fmt.Sprintf(" %d ", index+1)
	if count == -3 {
		prefix = fmt.Sprintf("%d ", index+1)
	}
	countStr := fmt.Sprintf("%d", count)
	switch count {
	case -1:
		countStr = "●"
	case -2:
		countStr = "○"
	case -3:
		countStr = ""
	}
	countW := lipgloss.Width(countStr)
	inner := width - lipgloss.Width(prefix) - 1 // one trailing space
	if inner < 1 {
		return base.Render(truncate(" "+label, width))
	}

	showCount := countStr != "" && inner >= countW+2
	labelW := inner
	if showCount {
		labelW -= countW + 1
	}
	text := prefix + truncate(label, labelW)
	fill := width - lipgloss.Width(text) - 1
	if fill < 0 {
		fill = 0
	}
	if !showCount {
		return base.Render(text + strings.Repeat(" ", fill) + " ")
	}
	gap := fill - countW
	if gap < 0 {
		gap = 0
	}
	return base.Render(text+strings.Repeat(" ", gap)) +
		countStyle.Render(countStr) +
		base.Render(" ")
}

func (m listModel) renderList() string {
	width, height := screenWidth(m.width), screenHeight(m.height)
	tasks := m.visibleTasks()

	inner := height - 3 // shared top bar + footer
	statusLines := 0
	if m.statusMsg != "" {
		statusLines = 1
	}
	maxRows := inner - 4 - statusLines // heading, rule, tabs, column labels
	if maxRows < 1 {
		maxRows = 1
	}

	start := 0
	if m.cursor >= maxRows {
		start = m.cursor - maxRows + 1
	}
	if start > len(tasks)-maxRows {
		start = len(tasks) - maxRows
	}
	if start < 0 {
		start = 0
	}
	end := start + maxRows
	if end > len(tasks) {
		end = len(tasks)
	}

	var rows []string
	if len(tasks) == 0 {
		rows = m.emptyRows(maxRows)
	} else {
		for i := start; i < end; i++ {
			rows = append(rows, m.renderTaskRow(tasks[i], i == m.cursor, width))
		}
	}

	heading := m.renderListHeading(len(tasks), start, end, width)
	columns := renderListColumns(width)
	rule := styleBorderRule.Render(strings.Repeat("─", width))

	body := heading + "\n" + m.renderTabs(width) + "\n" + rule + "\n" + columns
	if len(rows) > 0 {
		body += "\n" + strings.Join(rows, "\n")
	}
	if m.statusMsg != "" {
		body += "\n " + styleSuccess.Render("✓ "+m.statusMsg)
	}

	return renderScreen(width, height, "Tasks", m.topBarRight(), body, m.footerHints())
}

func (m listModel) renderListHeading(total, start, end, width int) string {
	unread, active := 0, 0
	for _, t := range m.visibleTasks() {
		if t.HasUnread {
			unread++
		}
		if t.Status == StatusInProgress {
			active++
		}
	}

	left := styleTitle.Render(m.currentTab().Name)

	pills := []string{styleStatPill.Render(fmt.Sprintf("%d %s", total, plural(total, "task", "tasks")))}
	if unread > 0 {
		pills = append(pills, styleStatPillHot.Render(fmt.Sprintf("%d unread", unread)))
	}
	if active > 0 {
		pills = append(pills, styleStatPillActive.Render(fmt.Sprintf("%d active", active)))
	}
	if m.filterQuery != "" {
		pills = append(pills, styleStatPill.Render(fmt.Sprintf("filter: %s", m.filterQuery)))
	}
	if total > end-start {
		pills = append(pills, styleStatPill.Render(fmt.Sprintf("%d–%d", start+1, end)))
	}

	right := strings.Join(pills, " ")
	gap := width - lipgloss.Width(left) - lipgloss.Width(right)
	if gap < 1 {
		right = styleMuted.Render(fmt.Sprintf("%d tasks", total))
		gap = width - lipgloss.Width(left) - lipgloss.Width(right)
	}
	if gap < 1 {
		gap = 1
	}
	return left + strings.Repeat(" ", gap) + right
}

func renderListColumns(width int) string {
	left := "    " + styleColumnHeader.Render("TASK")
	right := styleColumnHeader.Render("STATUS")
	if gap := width - lipgloss.Width(left) - lipgloss.Width(right); gap > 0 {
		return left + strings.Repeat(" ", gap) + right
	}
	return left
}

func (m listModel) renderTaskRow(t *Task, selected bool, width int) string {
	bg := lipgloss.NewStyle()
	if selected {
		bg = bg.Background(colorSelected)
	}

	gutter := "  "
	if selected {
		gutter = styleSelectedBar.Background(colorSelected).Render("▌") + bg.Render(" ")
	}

	dot := "  "
	if t.HasUnread {
		dotStyle := styleUnreadDot
		if selected {
			dotStyle = dotStyle.Background(colorSelected)
		}
		dot = dotStyle.Render("●") + bg.Render(" ")
	}

	statusText := statusGlyph(t.Status)
	if width >= 52 {
		statusText += " " + statusLabel(t.Status)
	}
	stStyle := statusStyle(t.Status)
	if selected {
		stStyle = stStyle.Background(colorSelected)
	}
	status := stStyle.Padding(0, 1).Render(statusText)

	meta := ""
	metaStyle := styleMuted
	if selected {
		metaStyle = metaStyle.Background(colorSelected)
	}
	switch {
	case effectiveCategory(t) == CategoryPending:
		meta = metaStyle.Italic(true).Render("classifying")
	case t.SmeltScreen != "":
		meta = metaStyle.Render("▣ smelt")
	case t.Processing:
		activityStyle := styleActivity
		if selected {
			activityStyle = activityStyle.Background(colorSelected)
		}
		meta = activityStyle.Render(spinnerChar(m.spinnerFrame) + " " + truncate(t.CurrentActivity, 28))
	case len(t.Tags) > 0:
		var chips []string
		for _, tag := range t.Tags {
			tagStyle := styleTag
			if selected {
				tagStyle = tagStyle.Background(colorSelected)
			}
			chips = append(chips, tagStyle.Render("#"+tag))
		}
		meta = strings.Join(chips, bg.Render(" "))
	}

	metaBlock := ""
	if meta != "" {
		metaBlock = meta + bg.Render("  ")
	}

	titleStyle := styleTaskTitle
	if selected {
		titleStyle = styleTaskTitleSelected.Background(colorSelected)
	}
	titleAvail := width - 4 - lipgloss.Width(metaBlock) - lipgloss.Width(status) - 2
	if titleAvail < 6 {
		titleAvail = 6
	}
	title := truncate(t.Title, titleAvail)
	fill := titleAvail - lipgloss.Width(title)
	if fill < 0 {
		fill = 0
	}

	line := gutter + dot + titleStyle.Render(title) +
		bg.Render(strings.Repeat(" ", fill)) +
		bg.Render("  ") + metaBlock + status
	return padVisible(line, width)
}

func (m listModel) emptyRows(max int) []string {
	msg := "No tasks in " + m.currentTab().Name + " yet. Press n to add one."
	switch {
	case m.filterQuery != "":
		msg = fmt.Sprintf("No tasks match filter %q. Press / to change it.", m.filterQuery)
	case m.currentTabID() == tabIDOther:
		msg = "No uncategorised tasks. New tasks wait here until the classifier routes them."
	}
	rows := []string{"  " + styleMuted.Render(msg)}
	if max > 1 {
		rows = append(rows, "")
	}
	return rows
}

func (m listModel) topBarRight() string {
	var parts []string
	if running, _ := isDaemonRunning(); running {
		parts = append(parts, "● daemon")
	} else {
		parts = append(parts, "○ daemon off")
	}
	unread := 0
	for _, t := range m.store.Tasks {
		if t.HasUnread {
			unread++
		}
	}
	if unread > 0 {
		parts = append(parts, fmt.Sprintf("%d unread", unread))
	}
	return strings.Join(parts, "  ·  ")
}

func (m listModel) footerHints() []keyHint {
	enterHelp := "open"
	if m.isCodingTab() {
		enterHelp = "open/attach"
	}
	return []keyHint{
		{key: "n", label: "new"},
		{key: "enter", label: enterHelp},
		{key: "s", label: "status"},
		{key: "T", label: "tabs"},
		{key: "/", label: "filter"},
		{key: "t", label: "tags"},
		{key: "d", label: "delete"},
		{key: "c", label: "config"},
		{key: "q", label: "quit"},
		{key: "K", label: "skills"},
		{key: "R", label: "reload"},
		{key: "tab", label: "next tab"},
	}
}

func plural(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}
