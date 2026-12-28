package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/charmbracelet/bubbles/textarea"
	"github.com/charmbracelet/bubbles/viewport"
	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/glamour"
	"github.com/charmbracelet/lipgloss"
)

type sv int

const (
	svThread sv = iota
	svReply
	svFilePick
	svFile
	svEditDraft
)

type detailModel struct {
	store        *Store
	task         *Task
	vp           viewport.Model
	reply        textarea.Model
	view         sv
	fileCursor   int
	viewFile     string
	statusMsg    string
	width        int
	height       int
	spinnerFrame int
	tabName      string
	returnTo     listModel
}

func newDetailModel(store *Store, task *Task, w, h int) detailModel {
	width, height := screenWidth(w), screenHeight(h)
	vp := viewport.New(width-4, 8)
	vp.SetContent(renderThread(task, width-4))

	ta := textarea.New()
	ta.Placeholder = "Write a comment..."
	ta.CharLimit = 2000
	ta.SetWidth(width - 4)
	ta.SetHeight(4)
	ta.ShowLineNumbers = false

	m := detailModel{
		store:  store,
		task:   task,
		vp:     vp,
		reply:  ta,
		width:  width,
		height: height,
	}
	if task.TabID != "" {
		if cfg, err := loadConfig(); err == nil && cfg != nil {
			if tab, ok := cfg.tabByID(task.TabID); ok {
				m.tabName = tab.Name
			}
		}
	}
	return m.layoutViewport()
}

func (m detailModel) Init() tea.Cmd { return storeTick(m.task.Processing) }

func (m detailModel) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := msg.(type) {
	case tea.WindowSizeMsg:
		m.width, m.height = msg.Width, msg.Height
		m.reply.SetWidth(screenWidth(msg.Width) - 4)
		m = m.refreshViewport()

	case storeTickMsg:
		if fresh, err := loadStore(); err == nil {
			m.store = fresh
			if t := m.store.findTask(m.task.ID); t != nil {
				m.task = t
			}
		}
		m.spinnerFrame++
		if m.view == svThread {
			m = m.refreshViewport()
		}
		m.returnTo.store = m.store
		return m, tea.Batch(storeTick(m.task.Processing), m.returnTo.speakFinishNoticesCmd())

	case tea.KeyMsg:
		switch m.view {
		case svThread:
			return m.keyThread(msg)
		case svReply:
			return m.keyReply(msg)
		case svFilePick:
			return m.keyFilePick(msg)
		case svFile:
			return m.keyFile(msg)
		case svEditDraft:
			return m.keyEditDraft(msg)
		}
	}

	if m.view == svThread || m.view == svFile {
		var cmd tea.Cmd
		m.vp, cmd = m.vp.Update(msg)
		return m, cmd
	}
	if m.view == svReply || m.view == svEditDraft {
		var cmd tea.Cmd
		m.reply, cmd = m.reply.Update(msg)
		return m, cmd
	}
	return m, nil
}

func (m detailModel) keyThread(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch msg.String() {
	case "q", "esc":
		lm := m.returnTo.restored(m.store, m.width, m.height)
		return lm, storeTick(false)
	case "ctrl+c":
		return m, tea.Quit
	case "r":
		m.view = svReply
		m.reply.SetValue("")
		m.reply.Focus()
		return m, textarea.Blink
	case "f":
		if len(m.allFiles()) > 0 {
			m.view = svFilePick
			m.fileCursor = 0
		}
	case "a":
		if cs := m.store.pendingChanges(m.task.ID); cs != nil {
			if err := ApplyChangeSet(cs); err != nil {
				m.statusMsg = "approve failed: " + err.Error()
			} else {
				if t := m.store.updateChangeSet(m.task.ID, cs.ID, "approved"); t != nil {
					m.task = t
				}
				cs.Discard()
				m.statusMsg = fmt.Sprintf("Applied %d change(s) to the workspace", len(cs.Files))
				m = m.refreshViewport()
			}
		}
	case "x":
		if cs := m.store.pendingChanges(m.task.ID); cs != nil {
			if t := m.store.updateChangeSet(m.task.ID, cs.ID, "rejected"); t != nil {
				m.task = t
			}
			cs.Discard()
			m.statusMsg = "Changes rejected — workspace untouched"
			m = m.refreshViewport()
		}
	case "y":
		if draft := m.store.pendingDraft(m.task.ID); draft != nil {
			cfg, _ := loadConfig()
			if err := sendEmail(cfg, draft); err != nil {
				m.statusMsg = "send failed: " + err.Error()
			} else {
				m.store.updateEmailDraft(m.task.ID, "sent")
				if t := m.store.findTask(m.task.ID); t != nil {
					m.task = t
				}
				m.statusMsg = "Email sent to " + draft.To
				m = m.refreshViewport()
			}
		}
	case "n":
		if draft := m.store.pendingDraft(m.task.ID); draft != nil {
			m.reply.SetValue(draft.Body)
			m.reply.Focus()
			m.view = svEditDraft
			return m, textarea.Blink
		}
	case "up", "k":
		m.vp.LineUp(3)
	case "down", "j":
		m.vp.LineDown(3)
	}
	var cmd tea.Cmd
	m.vp, cmd = m.vp.Update(msg)
	return m, cmd
}

func (m detailModel) keyReply(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch msg.String() {
	case "esc":
		m.view = svThread
		return m, nil
	case "ctrl+c":
		return m, tea.Quit
	case "ctrl+s":
		body := strings.TrimSpace(m.reply.Value())
		if body != "" {
			if t := m.store.addComment(m.task.ID, "user", body, nil, nil); t != nil {
				m.task = t
			}
			m = m.refreshViewport()
			m.vp.GotoBottom()
		}
		m.view = svThread
		return m, nil
	}
	var cmd tea.Cmd
	m.reply, cmd = m.reply.Update(msg)
	return m, cmd
}

func (m detailModel) keyFilePick(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	files := m.allFiles()
	switch msg.String() {
	case "esc", "q":
		m.view = svThread
	case "ctrl+c":
		return m, tea.Quit
	case "up", "k":
		if m.fileCursor > 0 {
			m.fileCursor--
		}
	case "down", "j":
		if m.fileCursor < len(files)-1 {
			m.fileCursor++
		}
	case "enter":
		if len(files) > 0 {
			m.viewFile = files[m.fileCursor]
			m.vp.SetContent(m.renderFile(m.viewFile))
			m.vp.GotoTop()
			m.view = svFile
		}
	}
	return m, nil
}

func (m detailModel) keyFile(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch msg.String() {
	case "esc", "q":
		m.view = svFilePick
		return m, nil
	case "ctrl+c":
		return m, tea.Quit
	case "b":
		m.view = svThread
		m = m.refreshViewport()
		return m, nil
	}
	var cmd tea.Cmd
	m.vp, cmd = m.vp.Update(msg)
	return m, cmd
}

func (m detailModel) keyEditDraft(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch msg.String() {
	case "esc":
		m.view = svThread
		m.reply.Blur()
		return m, nil
	case "ctrl+c":
		return m, tea.Quit
	case "ctrl+s":
		draft := m.store.pendingDraft(m.task.ID)
		if draft != nil {
			draft.Body = m.reply.Value()
			cfg, _ := loadConfig()
			if err := sendEmail(cfg, draft); err != nil {
				m.statusMsg = "send failed: " + err.Error()
			} else {
				m.store.updateEmailDraft(m.task.ID, "sent")
				if t := m.store.findTask(m.task.ID); t != nil {
					m.task = t
				}
				m.statusMsg = "Email sent to " + draft.To
				m = m.refreshViewport()
			}
		}
		m.view = svThread
		m.reply.Blur()
		return m, nil
	}
	var cmd tea.Cmd
	m.reply, cmd = m.reply.Update(msg)
	return m, cmd
}

// layoutViewport sizes the scroll area against the shared chrome plus the
// task header, so the footer never covers the last line of the thread.
func (m detailModel) layoutViewport() detailModel {
	m.vp.Width = screenWidth(m.width) - 4
	if m.view == svFile {
		m.vp.Height = max(3, screenHeight(m.height)-5)
		return m
	}
	composing := m.view == svReply || m.view == svEditDraft
	reserved := lipgloss.Height(m.taskHeader()) + 1 // header + divider
	if composing {
		reserved += 6 // reply box and its spacing
	}
	if m.statusMsg != "" {
		reserved++
	}
	m.vp.Height = max(3, screenHeight(m.height)-3-reserved-1)
	return m
}

func (m detailModel) refreshViewport() detailModel {
	m = m.layoutViewport()
	if m.view == svFile {
		m.vp.SetContent(m.renderFile(m.viewFile))
		return m
	}
	m.vp.SetContent(renderThread(m.task, m.vp.Width))
	return m
}

func (m detailModel) allFiles() []string {
	var files []string
	seen := map[string]bool{}
	add := func(f string) {
		if f != "" && !seen[f] {
			files = append(files, f)
			seen[f] = true
		}
	}
	for _, c := range m.task.Comments {
		for _, f := range c.Files {
			add(f)
		}
		if c.Changes != nil {
			for _, ch := range c.Changes.Files {
				add(ch.Path)
			}
		}
	}
	return files
}

// changeFor returns the stored diff for a changed file, if any.
func (m detailModel) changeFor(path string) *FileChange {
	for i := len(m.task.Comments) - 1; i >= 0; i-- {
		cs := m.task.Comments[i].Changes
		if cs == nil {
			continue
		}
		for j := range cs.Files {
			if cs.Files[j].Path == path {
				return &cs.Files[j]
			}
		}
	}
	return nil
}

func (m detailModel) renderFile(path string) string {
	if ch := m.changeFor(path); ch != nil && ch.Diff != "" {
		md := fmt.Sprintf("**`%s`** — %s\n\n```diff\n%s\n```", path, ch.Status, ch.Diff)
		r, err := glamour.NewTermRenderer(
			glamour.WithStandardStyle("dark"),
			glamour.WithWordWrap(m.width-6),
		)
		if err == nil {
			if rendered, err := r.Render(md); err == nil {
				return rendered
			}
		}
		return ch.Diff
	}

	cfg, _ := loadConfig()
	workDir := "."
	if cfg != nil {
		workDir = cfg.WorkDir
	}

	content, err := readFile(path, workDir)
	if err != nil {
		return lipgloss.NewStyle().Foreground(lipgloss.Color("#EF4444")).
			Render(fmt.Sprintf("Cannot read file: %s\n%s", path, err))
	}

	ext := strings.TrimPrefix(filepath.Ext(path), ".")
	if ext == "" {
		ext = "text"
	}
	md := fmt.Sprintf("**`%s`**\n\n```%s\n%s\n```", path, ext, content)
	r, err := glamour.NewTermRenderer(
		glamour.WithStandardStyle("dark"),
		glamour.WithWordWrap(m.width-6),
	)
	if err != nil {
		return content
	}
	rendered, err := r.Render(md)
	if err != nil {
		return content
	}
	return rendered
}

func (m detailModel) View() string {
	switch m.view {
	case svFilePick:
		return m.viewFilePicker()
	case svFile:
		return m.viewFileContent()
	case svReply:
		return m.viewWithReply()
	case svEditDraft:
		return m.viewEditDraft()
	default:
		return m.viewThread()
	}
}

func (m detailModel) viewThread() string {
	width, height := screenWidth(m.width), screenHeight(m.height)
	m = m.layoutViewport()

	body := m.taskHeader() + "\n" + m.divider() + "\n" + m.vp.View()
	if m.statusMsg != "" {
		body += "\n" + styleSuccess.Render("✓ "+m.statusMsg)
	}
	return renderScreen(width, height, "Task", m.topBarRight(), paddedBody(body), m.threadHints())
}

func (m detailModel) threadHints() []keyHint {
	hints := []keyHint{
		{key: "r", label: "reply"},
		{key: "j/k", label: "scroll"},
	}
	if n := len(m.allFiles()); n > 0 {
		hints = append(hints, keyHint{key: "f", label: fmt.Sprintf("files (%d)", n)})
	}
	if m.store.pendingDraft(m.task.ID) != nil {
		hints = append(hints,
			keyHint{key: "y", label: "send", hot: true},
			keyHint{key: "n", label: "edit", hot: true},
		)
	}
	if m.store.pendingChanges(m.task.ID) != nil {
		hints = append(hints,
			keyHint{key: "a", label: "approve", hot: true},
			keyHint{key: "x", label: "reject", hot: true},
		)
	}
	return append(hints, keyHint{key: "esc", label: "back"})
}

func (m detailModel) viewWithReply() string {
	width, height := screenWidth(m.width), screenHeight(m.height)
	m = m.layoutViewport()

	body := m.taskHeader() + "\n" + m.divider() + "\n" + m.vp.View() +
		"\n\n" + m.reply.View()
	return renderScreen(width, height, "Reply", m.topBarRight(), paddedBody(body), []keyHint{
		{key: "ctrl+s", label: "send", hot: true},
		{key: "esc", label: "cancel"},
	})
}

func (m detailModel) viewEditDraft() string {
	width, height := screenWidth(m.width), screenHeight(m.height)
	draft := m.store.pendingDraft(m.task.ID)
	envelope := ""
	if draft != nil {
		envelope = styleMuted.Render("To: ") + draft.To +
			"    " + styleMuted.Render("Subject: ") + draft.Subject
	}

	body := m.taskHeader() + "\n" + m.divider() + "\n" + envelope +
		"\n\n" + m.reply.View()
	return renderScreen(width, height, "Edit draft", m.topBarRight(), paddedBody(body), []keyHint{
		{key: "ctrl+s", label: "send", hot: true},
		{key: "esc", label: "cancel"},
	})
}

func (m detailModel) viewFilePicker() string {
	width, height := screenWidth(m.width), screenHeight(m.height)
	files := m.allFiles()

	maxRows := max(1, height-5) // chrome + heading + blank line
	start := 0
	if m.fileCursor >= maxRows {
		start = m.fileCursor - maxRows + 1
	}
	if start > len(files)-maxRows {
		start = len(files) - maxRows
	}
	if start < 0 {
		start = 0
	}
	end := min(start+maxRows, len(files))

	var rows []string
	for i := start; i < end; i++ {
		name := truncate(files[i], width-12)
		if i == m.fileCursor {
			rows = append(rows, styleSelected.Render(padVisible("  ↗ "+name, width-4)))
		} else {
			rows = append(rows, "  "+styleMuted.Render("↗")+" "+name)
		}
	}
	if len(rows) == 0 {
		rows = append(rows, "  "+styleMuted.Render("No files linked to this task yet."))
	}

	heading := styleTitle.Render("Files") + "  " +
		styleMuted.Render(fmt.Sprintf("%d linked", len(files)))
	body := heading + "\n\n" + strings.Join(rows, "\n")
	return renderScreen(width, height, "Files", m.topBarRight(), paddedBody(body), []keyHint{
		{key: "enter", label: "open"},
		{key: "j/k", label: "navigate"},
		{key: "esc", label: "back"},
	})
}

func (m detailModel) viewFileContent() string {
	width, height := screenWidth(m.width), screenHeight(m.height)
	m = m.layoutViewport()

	header := styleH1.Render(truncate(m.viewFile, width-12))
	body := header + "\n" + m.divider() + "\n" + m.vp.View()
	return renderScreen(width, height, "File", m.topBarRight(), paddedBody(body), []keyHint{
		{key: "j/k", label: "scroll"},
		{key: "esc", label: "file list"},
		{key: "b", label: "thread"},
	})
}

func (m detailModel) taskHeader() string {
	w := screenWidth(m.width) - 4

	titleW := w - 18
	if titleW < 12 {
		titleW = 12
	}
	status := statusStyle(m.task.Status).
		Padding(0, 1).
		Render(statusGlyph(m.task.Status) + " " + statusLabel(m.task.Status))
	h := styleH1.Render(truncate(m.task.Title, titleW)) + "  " + status

	meta := []string{m.task.CreatedAt.Format("Jan 2, 2006")}
	if m.tabName != "" {
		meta = append(meta, m.tabName)
	}
	if cat := effectiveCategory(m.task); cat != "" {
		meta = append(meta, categoryLabel(cat))
	}
	if n := len(m.task.Comments); n > 0 {
		meta = append(meta, fmt.Sprintf("%d %s", n, plural(n, "comment", "comments")))
	}
	for _, tag := range m.task.Tags {
		meta = append(meta, "#"+tag)
	}
	h += "\n" + styleMuted.Render(strings.Join(meta, "  ·  "))

	// The classifier resolves the project directory and web page for coding
	// tasks. Surface both as clickable links instead of leaving them hidden in
	// tasks.json.
	if links := m.projectLinks(w); links != "" {
		h += "\n" + links
	}

	if m.task.Processing {
		h += "\n" + styleActivity.Render(spinnerChar(m.spinnerFrame)+" "+m.task.CurrentActivity)
	}
	if m.task.Description != "" {
		h += "\n" + lipgloss.NewStyle().
			Foreground(colorSubtext).
			Width(w).
			Render(m.task.Description)
	}
	return h
}

// projectLinks renders the classifier's project directory and URL as
// clickable OSC 8 links, one per line. It returns "" when it found neither.
func (m detailModel) projectLinks(w int) string {
	var lines []string
	if project := strings.TrimSpace(m.task.ProjectPath); project != "" {
		lines = append(lines, linkLine("project", project, fileURI(project), w))
	}
	if projectURL := strings.TrimSpace(m.task.ProjectURL); projectURL != "" {
		lines = append(lines, linkLine("link", projectURL, projectURL, w))
	}
	return strings.Join(lines, "\n")
}

// linkLine renders one "label: ↗ text" row, truncating the visible text but
// keeping the full target in the hyperlink.
func linkLine(label, text, uri string, w int) string {
	prefix := label + ": "
	avail := max(4, w-lipgloss.Width(prefix))
	display := "↗ " + text
	if lipgloss.Width(display) > avail {
		display = "↗ " + truncate(text, max(1, avail-2))
	}
	return styleMuted.Render(prefix) +
		lipgloss.NewStyle().Foreground(colorPrimary).Render(hyperlink(uri, display))
}

func (m detailModel) topBarRight() string {
	parts := []string{categoryLabel(effectiveCategory(m.task))}
	if n := len(m.task.Comments); n > 0 {
		parts = append(parts, fmt.Sprintf("%d %s", n, plural(n, "comment", "comments")))
	}
	if m.task.Processing {
		parts = append(parts, "processing")
	}
	return strings.Join(parts, "  ·  ")
}

func (m detailModel) divider() string {
	n := screenWidth(m.width) - 4
	if n < 0 {
		n = 0
	}
	return styleBorderRule.Render(strings.Repeat("─", n))
}

// ── thread rendering ──────────────────────────────────────────────────────────

func renderThread(task *Task, width int) string {
	if len(task.Comments) == 0 {
		return styleMuted.Render("No comments yet. Press r to reply, or start the daemon to process this task.")
	}
	var parts []string
	for _, c := range task.Comments {
		parts = append(parts, renderComment(c, width))
	}
	return strings.Join(parts, "\n\n")
}

func renderComment(c Comment, width int) string {
	isAgent := c.Author == "agent"
	var nameStyle lipgloss.Style
	var label string
	if isAgent {
		nameStyle = styleAgentName
		label = "agent"
	} else {
		nameStyle = styleUserName
		label = "you"
	}

	header := nameStyle.Render(label) + styleMuted.Render("  "+c.CreatedAt.Format(time.Kitchen))

	// render markdown for agent comments
	body := c.Body
	var linkLabels map[string]string
	if isAgent {
		// Glamour wraps at breakpoints inside long URLs (periods, hyphens),
		// which would make a Zoom-style link only partially clickable. Swap
		// long URLs for short labels while rendering and expand them back to
		// OSC 8 links below.
		body, linkLabels = shortenLongURLs(body, max(16, (width-6)/2))
		r, err := glamour.NewTermRenderer(
			glamour.WithStandardStyle("dark"),
			glamour.WithWordWrap(width-6),
		)
		if err == nil {
			if rendered, err := r.Render(body); err == nil {
				body = strings.TrimRight(rendered, "\n")
			}
		}
	} else {
		body, linkLabels = shortenLongURLs(body, max(16, (width-4)/2))
		body = lipgloss.NewStyle().Foreground(colorText).Width(width - 4).Render(body)
	}
	// Subagents report URLs (project links, docs, search results). Make them
	// clickable without changing how the text reads in terminals that don't
	// support hyperlinks. Short URLs are linkified in place; long ones were
	// replaced by labels above and are expanded here.
	body = linkifyHyperlinks(body)
	body = expandLinkLabels(body, linkLabels)

	// file links
	var fileSection string
	if len(c.Files) > 0 {
		links := make([]string, len(c.Files))
		for i, f := range c.Files {
			links[i] = lipgloss.NewStyle().Foreground(colorPrimary).Render("↗ " + f)
		}
		fileSection = "\n" + styleMuted.Render("files: ") + strings.Join(links, "  ")
	}

	// sandbox changes
	changesSection := renderChangeSet(c.Changes)

	// email draft
	emailSection := renderEmailDraft(c.EmailDraft)

	borderColor := colorAgent
	if !isAgent {
		borderColor = colorUser
	}

	return lipgloss.NewStyle().
		BorderLeft(true).
		BorderStyle(lipgloss.ThickBorder()).
		BorderForeground(borderColor).
		Background(colorSurface).
		Padding(0, 1).
		Render(header + "\n" + body + fileSection + changesSection + emailSection)
}

func renderChangeSet(cs *ChangeSet) string {
	if cs == nil || len(cs.Files) == 0 {
		return ""
	}

	var rows []string
	for _, ch := range cs.Files {
		marker, color := "M", colorUnread
		switch ch.Status {
		case "added":
			marker, color = "A", colorDone
		case "deleted":
			marker, color = "D", colorInProg
		}
		label := ch.Path
		if ch.DestRoot != "" {
			label += styleMuted.Render(" → " + filepath.Join(ch.DestRoot, ch.DestPath))
		}
		rows = append(rows, "  "+
			lipgloss.NewStyle().Foreground(color).Bold(true).Render(marker)+
			" "+label)
	}

	var title string
	switch cs.Status {
	case "approved":
		title = lipgloss.NewStyle().Foreground(colorDone).Bold(true).
			Render(fmt.Sprintf("Changes applied (%d files)", len(cs.Files)))
	case "rejected":
		title = styleMuted.Render(fmt.Sprintf("Changes rejected (%d files)", len(cs.Files)))
	default:
		title = lipgloss.NewStyle().Foreground(colorUnread).Bold(true).
			Render(fmt.Sprintf("Sandbox changes ready (%d files)", len(cs.Files)))
	}

	body := title + "\n" + strings.Join(rows, "\n")
	if cs.Status == "pending" {
		body += "\n" + styleHelp.Render("a approve  •  x reject  •  f inspect diffs")
	}
	return "\n" + lipgloss.NewStyle().
		Border(lipgloss.RoundedBorder()).
		BorderForeground(colorBorder).
		Padding(0, 1).
		MarginTop(1).
		Render(body)
}

func renderEmailDraft(d *EmailDraft) string {
	if d == nil {
		return ""
	}

	envelope := lipgloss.NewStyle().Foreground(colorUnread).Render("✉")

	switch d.Status {
	case "sent":
		ts := ""
		if d.SentAt != nil {
			ts = "  " + styleMuted.Render(d.SentAt.Format(time.Kitchen))
		}
		return "\n" + envelope + " " +
			lipgloss.NewStyle().Foreground(colorDone).Render("Sent → "+d.To) + ts

	case "rejected":
		return "\n" + envelope + " " + styleMuted.Render("Draft rejected")
	}

	// pending
	subj := styleMuted.Render("Subject: ") + d.Subject
	to := styleMuted.Render("To:      ") + d.To

	// preview first 3 lines of body
	bodyLines := strings.Split(strings.TrimSpace(d.Body), "\n")
	if len(bodyLines) > 3 {
		bodyLines = append(bodyLines[:3], styleMuted.Render("…"))
	}
	preview := strings.Join(bodyLines, "\n")

	box := lipgloss.NewStyle().
		Border(lipgloss.RoundedBorder()).
		BorderForeground(colorUnread).
		Padding(0, 1).
		MarginTop(1).
		Render(
			envelope + " " + lipgloss.NewStyle().Foreground(colorUnread).Bold(true).Render("Draft ready") +
				"\n" + to + "\n" + subj +
				"\n" + styleMuted.Render(strings.Repeat("─", 30)) +
				"\n" + lipgloss.NewStyle().Foreground(colorSubtext).Render(preview),
		)
	return "\n" + box
}

// ── file loading ──────────────────────────────────────────────────────────────

func readFile(path, workDir string) (string, error) {
	// try as-is (absolute path)
	if data, err := os.ReadFile(path); err == nil {
		return string(data), nil
	}
	// try relative to workDir
	joined := filepath.Join(workDir, path)
	if data, err := os.ReadFile(joined); err == nil {
		return string(data), nil
	}
	// workDir may already end with "projects/" while the stored path starts
	// with "projects/", producing a doubled segment — strip it and retry.
	base := filepath.Base(filepath.Clean(workDir))
	stripped := path
	if base == "projects" && strings.HasPrefix(path, "projects/") {
		stripped = path[len("projects/"):]
	}
	if stripped != path {
		if data, err := os.ReadFile(filepath.Join(workDir, stripped)); err == nil {
			return string(data), nil
		}
	}
	return "", fmt.Errorf("%s: no such file", joined)
}
