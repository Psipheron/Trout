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

type tabKind int

const (
	tabEmail tabKind = iota
	tabCoding
	tabCalendar
	tabOther
	tabConductor
	tabCount
)

var tabLabels = []string{"Email", "Coding", "Calendar", "Other", "Conductor"}

type listModel struct {
	store          *Store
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

	return listModel{
		store:          store,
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
	if m.tab == tabConductor && m.conductor != nil {
		return tea.Batch(
			storeTick(false),
			m.conductor.ensureCmd(m.currentConfig(), m.voiceAutostart),
			m.conductor.tickCmd(),
		)
	}
	return storeTick(false)
}

// taskInTab reports whether a task belongs in the active tab. Pending tasks
// wait in Other until the daemon classifies them.
func (m listModel) taskInTab(t *Task) bool {
	c := effectiveCategory(t)
	switch m.tab {
	case tabEmail:
		return c == CategoryEmail
	case tabCoding:
		return c == CategoryCoding
	case tabCalendar:
		return c == CategoryCalendar
	case tabConductor:
		return false
	default:
		// Pending tasks wait here until the daemon's classifier moves them.
		return c == CategoryOther || c == CategoryPending
	}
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
		if m.tab != tabConductor {
			return m, nil
		}
		m.spinnerFrame++
		return m, m.conductor.tickCmd()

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
		return m, storeTick(anyProcessing)

	case tea.KeyMsg:
		if m.tab == tabConductor && m.view == viewList {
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

	case "1", "2", "3", "4", "5":
		m.tab = tabKind(int(msg.String()[0] - '1'))
		m.cursor = 0
		return m, m.enterTabCmd()

	case "tab":
		m.tab = (m.tab + 1) % tabCount
		m.cursor = 0
		return m, m.enterTabCmd()

	case "shift+tab":
		m.tab = (m.tab + tabCount - 1) % tabCount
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
			if m.tab == tabCoding && task.SmeltScreen != "" {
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
	if m.tab == tabConductor {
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

	case "1", "2", "3", "4", "5":
		m.tab = tabKind(int(msg.String()[0] - '1'))
		m.cursor = 0
		return m, m.enterTabCmd()

	case "tab":
		m.tab = (m.tab + 1) % tabCount
		m.cursor = 0
		return m, m.enterTabCmd()

	case "shift+tab":
		m.tab = (m.tab + tabCount - 1) % tabCount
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
		return m, tea.Batch(c.ensureCmd(m.currentConfig(), true), c.tickCmd())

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
		m.store.addTask(
			strings.TrimSpace(m.inputTitle.Value()),
			strings.TrimSpace(m.inputDesc.Value()),
		)
		// Show the new task immediately in Other while the daemon classifies it.
		m.tab = tabOther
		if n := len(m.visibleTasks()); n > 0 {
			m.cursor = n - 1
		}
		m.statusMsg = "Task queued for classification"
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
	if m.view == viewList && m.tab == tabConductor && m.conductor != nil {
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
	counts := make([]int, tabCount)
	for _, t := range m.store.Tasks {
		switch effectiveCategory(t) {
		case CategoryEmail:
			counts[tabEmail]++
		case CategoryCoding:
			counts[tabCoding]++
		case CategoryCalendar:
			counts[tabCalendar]++
		default:
			counts[tabOther]++
		}
	}

	gap := 1
	if width < int(tabCount)*14 {
		gap = 0
	}
	avail := width - (int(tabCount)-1)*gap
	if avail < int(tabCount)*4 {
		avail = int(tabCount) * 4
	}
	base := avail / int(tabCount)
	rem := avail % int(tabCount)

	var b strings.Builder
	showCounts := width >= int(tabCount)*16
	for i, label := range tabLabels {
		segW := base
		if i < rem {
			segW++
		}
		count := counts[i]
		if tabKind(i) == tabConductor {
			switch {
			case m.conductor != nil && m.conductor.live():
				count = -1 // live dot
			default:
				count = -2 // offline dot
			}
		}
		if !showCounts {
			count = -3 // no room for counts; keep labels readable
		}
		b.WriteString(renderTabSegment(i, label, count, tabKind(i) == m.tab, segW))
		if gap > 0 && i < int(tabCount)-1 {
			b.WriteString(strings.Repeat(" ", gap))
		}
	}
	return padVisible(b.String(), width)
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
	maxRows := inner - 3 - statusLines // heading, tabs, column labels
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

	body := heading + "\n" + m.renderTabs(width) + "\n" + columns
	if len(rows) > 0 {
		body += "\n" + strings.Join(rows, "\n")
	}
	if m.statusMsg != "" {
		body += "\n " + styleSuccess.Render("✓ "+m.statusMsg)
	}

	return renderScreen(width, height, "Tasks", m.topBarRight(), body, m.footerHints())
}

func (m listModel) renderListHeading(total, start, end, width int) string {
	var counts []string
	counts = append(counts, fmt.Sprintf("%d %s", total, plural(total, "task", "tasks")))

	unread, active := 0, 0
	for _, t := range m.visibleTasks() {
		if t.HasUnread {
			unread++
		}
		if t.Status == StatusInProgress {
			active++
		}
	}
	if unread > 0 {
		counts = append(counts, styleUnreadDot.Render(fmt.Sprintf("%d unread", unread)))
	}
	if active > 0 {
		counts = append(counts, styleStatusInProg.Render(fmt.Sprintf("%d active", active)))
	}
	if m.filterQuery != "" {
		counts = append(counts, styleMuted.Render(fmt.Sprintf("filter %q", m.filterQuery)))
	}
	if total > end-start {
		counts = append(counts, styleMuted.Render(fmt.Sprintf("%d–%d", start+1, end)))
	}

	left := styleTitle.Render(tabLabels[m.tab])
	right := strings.Join(counts, styleMuted.Render(" · "))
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
	status := stStyle.Render(statusText)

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
	msg := "No tasks in " + tabLabels[m.tab] + " yet. Press n to add one."
	switch {
	case m.filterQuery != "":
		msg = fmt.Sprintf("No tasks match filter %q. Press / to change it.", m.filterQuery)
	case m.tab == tabOther:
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
	if m.tab == tabCoding {
		enterHelp = "open/attach"
	}
	return []keyHint{
		{key: "1-5", label: "tabs"},
		{key: "tab", label: "next"},
		{key: "n", label: "new"},
		{key: "enter", label: enterHelp},
		{key: "s", label: "status"},
		{key: "t", label: "tags"},
		{key: "/", label: "filter"},
		{key: "d", label: "delete"},
		{key: "R", label: "reload"},
		{key: "K", label: "skills"},
		{key: "c", label: "config"},
		{key: "q", label: "quit"},
	}
}

func plural(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}
