package main

import (
	"fmt"
	"sort"
	"strconv"
	"strings"
	"time"

	"task-agent/internal/smelt"
)

// conductorTools gives the voice conductor a deliberately small action surface.
// It can inspect and change Trout state, but it never gets a shell, file tools,
// or a sandbox: anything that runs code belongs in a normal coding task.
type conductorTools struct {
	cfg     *Config
	store   *Store
	actions []string
}

func newConductorTools(cfg *Config, store *Store) *conductorTools {
	if store == nil {
		store = &Store{}
	}
	return &conductorTools{cfg: cfg, store: store}
}

// Actions returns human-readable descriptions of the tools used this turn.
func (t *conductorTools) Actions() []string {
	return append([]string(nil), t.actions...)
}

func (t *conductorTools) schemas() []toolSchema {
	return []toolSchema{
		{
			Name:        "list_tasks",
			Description: "List tasks with their short id, title, status, category, tags, and unread marker. Use this before changing a task.",
			Properties: map[string]any{
				"category":    map[string]any{"type": "string", "description": "Optional: email, coding, calendar, other, or pending."},
				"status":      map[string]any{"type": "string", "description": "Optional: todo, in_progress, or done."},
				"only_open":   map[string]any{"type": "boolean", "description": "Only todo and in-progress tasks."},
				"only_unread": map[string]any{"type": "boolean", "description": "Only tasks with unread agent replies."},
				"limit":       map[string]any{"type": "integer", "description": "Maximum tasks to return, default 20."},
			},
			Required: []string{},
		},
		{
			Name:        "read_task",
			Description: "Read one task and its latest comments, including any pending email draft or sandbox changes.",
			Properties: map[string]any{
				"id":    map[string]any{"type": "string", "description": "Task id from list_tasks."},
				"query": map[string]any{"type": "string", "description": "Title search when the id is unknown."},
			},
			Required: []string{},
		},
		{
			Name:        "create_task",
			Description: "Create a new Trout task. For coding work set category to coding and project_path and/or project_url when known. Otherwise the daemon will classify it. Set tab to a custom tab name or id to place it there. Set notify_on_finish when the user asks to be told, out loud, that the work is done.",
			Properties: map[string]any{
				"title":            map[string]any{"type": "string", "description": "Short task title."},
				"description":      map[string]any{"type": "string", "description": "What should be done."},
				"category":         map[string]any{"type": "string", "description": "Optional: email, coding, calendar, other. Omit to let the classifier decide."},
				"tab":              map[string]any{"type": "string", "description": "Optional tab id or name, for example a custom Rust tab."},
				"project_path":     map[string]any{"type": "string", "description": "Optional absolute project directory for coding tasks."},
				"project_url":      map[string]any{"type": "string", "description": "Optional web URL for the project, for example its GitHub page."},
				"notify_on_finish": map[string]any{"type": "boolean", "description": "Speak a short notice when this task finishes, fails, or has changes waiting for approval. Defaults to false so routine work stays silent."},
			},
			Required: []string{"title"},
		},
		{
			Name:        "set_task_status",
			Description: "Set a task's status exactly: todo, in_progress, or done.",
			Properties: map[string]any{
				"id":     map[string]any{"type": "string", "description": "Task id from list_tasks."},
				"query":  map[string]any{"type": "string", "description": "Title search when the id is unknown."},
				"status": map[string]any{"type": "string", "description": "todo, in_progress, or done."},
			},
			Required: []string{"status"},
		},
		{
			Name:        "stop_task",
			Description: "Stop the work currently running for a task. Coding tasks have their live smelt turn cancelled and the background screen closed, and the task stays open in todo. Only do this when the user asks to stop it.",
			Properties: map[string]any{
				"id":    map[string]any{"type": "string", "description": "Task id from list_tasks."},
				"query": map[string]any{"type": "string", "description": "Title search when the id is unknown."},
			},
			Required: []string{},
		},
		{
			Name:        "send_task_prompt",
			Description: "Send a new instruction to an existing task's agent. Coding tasks get the smelt turn cancelled and the prompt queued in the same saved session; other tasks get a user reply and are queued for the daemon. Only do this when the user asks to change or continue the task.",
			Properties: map[string]any{
				"id":               map[string]any{"type": "string", "description": "Task id from list_tasks."},
				"query":            map[string]any{"type": "string", "description": "Title search when the id is unknown."},
				"prompt":           map[string]any{"type": "string", "description": "The new instruction for the agent."},
				"interrupt":        map[string]any{"type": "boolean", "description": "Cancel the current coding turn before sending, default true."},
				"notify_on_finish": map[string]any{"type": "boolean", "description": "Speak a short notice when this follow-up finishes, fails, or has changes waiting for approval. Defaults to false."},
			},
			Required: []string{"prompt"},
		},
		{
			Name:        "tail_task_output",
			Description: "Read the latest agent output for a task without tool commands or model reasoning. Coding tasks include live smelt text and tool names; other tasks show recent agent comments.",
			Properties: map[string]any{
				"id":    map[string]any{"type": "string", "description": "Task id from list_tasks."},
				"query": map[string]any{"type": "string", "description": "Title search when the id is unknown."},
				"lines": map[string]any{"type": "integer", "description": "Recent messages or comments to return, default 6."},
			},
			Required: []string{},
		},
		{
			Name:        "approve_changes",
			Description: "Approve and apply a task's pending sandbox changes to the real workspace. Only do this when the user explicitly asks.",
			Properties: map[string]any{
				"id":    map[string]any{"type": "string", "description": "Task id with pending changes."},
				"query": map[string]any{"type": "string", "description": "Title search when the id is unknown."},
			},
			Required: []string{},
		},
		{
			Name:        "reject_changes",
			Description: "Reject and discard a task's pending sandbox changes. Only do this when the user explicitly asks.",
			Properties: map[string]any{
				"id":    map[string]any{"type": "string", "description": "Task id with pending changes."},
				"query": map[string]any{"type": "string", "description": "Title search when the id is unknown."},
			},
			Required: []string{},
		},
		{
			Name:        "send_email_draft",
			Description: "Send a task's pending email draft. Only do this when the user explicitly asks to send it.",
			Properties: map[string]any{
				"id":    map[string]any{"type": "string", "description": "Task id with a pending draft."},
				"query": map[string]any{"type": "string", "description": "Title search when the id is unknown."},
			},
			Required: []string{},
		},
		{
			Name:        "list_calendar_events",
			Description: "List upcoming Google Calendar events.",
			Properties: map[string]any{
				"days": map[string]any{"type": "integer", "description": "Days ahead, default 7."},
			},
			Required: []string{},
		},
		{
			Name:        "create_calendar_event",
			Description: "Create a Google Calendar event. Times must be RFC3339.",
			Properties: map[string]any{
				"title":       map[string]any{"type": "string", "description": "Event title."},
				"start":       map[string]any{"type": "string", "description": "Start, RFC3339."},
				"end":         map[string]any{"type": "string", "description": "End, RFC3339."},
				"description": map[string]any{"type": "string", "description": "Optional description."},
				"location":    map[string]any{"type": "string", "description": "Optional location."},
				"attendees":   map[string]any{"type": "string", "description": "Comma-separated invitee emails."},
			},
			Required: []string{"title", "start", "end"},
		},
		{
			Name:        "web_search",
			Description: "Search the web for a quick spoken answer. Pair with fetch_page only when needed.",
			Properties: map[string]any{
				"query": map[string]any{"type": "string", "description": "Search query."},
			},
			Required: []string{"query"},
		},
	}
}

func (t *conductorTools) dispatch(name string, input map[string]any) (string, error) {
	switch name {
	case "list_tasks":
		return t.listTasks(input)
	case "read_task":
		return t.readTask(input)
	case "create_task":
		return t.createTask(input)
	case "set_task_status":
		return t.setTaskStatus(input)
	case "stop_task":
		return t.stopTask(input)
	case "send_task_prompt":
		return t.sendTaskPrompt(input)
	case "tail_task_output":
		return t.tailTaskOutput(input)
	case "approve_changes":
		return t.approveChanges(input, true)
	case "reject_changes":
		return t.approveChanges(input, false)
	case "send_email_draft":
		return t.sendEmailDraft(input)
	case "list_calendar_events":
		return t.listCalendar(input)
	case "create_calendar_event":
		return t.createCalendar(input)
	case "web_search":
		return t.webSearch(input)
	default:
		return "", fmt.Errorf("unknown conductor tool %q", name)
	}
}

func (t *conductorTools) listTasks(input map[string]any) (string, error) {
	category := strings.ToLower(strings.TrimSpace(strInput(input, "category")))
	status := strings.ToLower(strings.TrimSpace(strInput(input, "status")))
	onlyOpen, _ := input["only_open"].(bool)
	onlyUnread, _ := input["only_unread"].(bool)
	limit := intInput(input, "limit", 20)
	if limit <= 0 || limit > 100 {
		limit = 20
	}

	var lines []string
	for _, task := range t.store.Tasks {
		if category != "" && string(effectiveCategory(task)) != category {
			continue
		}
		if status != "" && string(task.Status) != status {
			continue
		}
		if onlyOpen && task.Status == StatusDone {
			continue
		}
		if onlyUnread && !task.HasUnread {
			continue
		}
		line := fmt.Sprintf("%s [%s/%s] %s", task.ID, effectiveCategory(task), task.Status, task.Title)
		if task.HasUnread {
			line += " (unread)"
		}
		if len(task.Tags) > 0 {
			line += " #" + strings.Join(task.Tags, " #")
		}
		if task.Processing {
			line += " (running)"
		}
		lines = append(lines, line)
		if len(lines) >= limit {
			break
		}
	}
	t.actions = append(t.actions, fmt.Sprintf("listed %d task(s)", len(lines)))
	if len(lines) == 0 {
		return "No matching tasks.", nil
	}
	return strings.Join(lines, "\n"), nil
}

func (t *conductorTools) readTask(input map[string]any) (string, error) {
	task, err := t.lookupTask(input)
	if err != nil {
		return "", err
	}
	var b strings.Builder
	fmt.Fprintf(&b, "Task %s: %s\nstatus: %s  category: %s\n", task.ID, task.Title, task.Status, effectiveCategory(task))
	if task.Description != "" {
		fmt.Fprintf(&b, "description: %s\n", task.Description)
	}
	if len(task.Tags) > 0 {
		fmt.Fprintf(&b, "tags: %s\n", strings.Join(task.Tags, ", "))
	}
	if cs := t.store.pendingChanges(task.ID); cs != nil {
		fmt.Fprintf(&b, "pending changes: %d file(s), waiting for approval\n", len(cs.Files))
	}
	if d := t.store.pendingDraft(task.ID); d != nil {
		fmt.Fprintf(&b, "pending email draft to %s, subject %q\n%s\n", d.To, d.Subject, d.Body)
	}
	start := len(task.Comments) - 4
	if start < 0 {
		start = 0
	}
	for _, c := range task.Comments[start:] {
		fmt.Fprintf(&b, "\n%s: %s", c.Author, truncate(c.Body, 600))
	}
	t.actions = append(t.actions, "read task "+task.ID)
	return b.String(), nil
}

func (t *conductorTools) createTask(input map[string]any) (string, error) {
	title := strings.TrimSpace(strInput(input, "title"))
	if title == "" {
		return "", fmt.Errorf("title is required")
	}
	description := strings.TrimSpace(strInput(input, "description"))
	category := parseCategory(strInput(input, "category"))
	tabName := strings.TrimSpace(strInput(input, "tab"))
	project := strings.TrimSpace(strInput(input, "project_path"))
	projectURL := strings.TrimSpace(strInput(input, "project_url"))
	notifyOnFinish, _ := input["notify_on_finish"].(bool)

	var selectedTab *TabConfig
	if tabName != "" && t.cfg != nil {
		for i := range t.cfg.Tabs {
			candidate := &t.cfg.Tabs[i]
			if candidate.ID == tabName || strings.EqualFold(candidate.Name, tabName) {
				selectedTab = candidate
				break
			}
		}
	}

	resolvedCategory := category
	tabID := ""
	if selectedTab != nil {
		if selectedTab.Builtin {
			// Built-in Email/Coding/Calendar have fixed scopes; the Other tab
			// still lets an explicit category through to classification.
			if selectedTab.Category != "" && selectedTab.Category != CategoryOther {
				resolvedCategory = selectedTab.Category
			}
		} else if selectedTab.Category != "" && selectedTab.Category != CategoryPending {
			resolvedCategory = selectedTab.Category
		}
		if !selectedTab.Builtin {
			tabID = selectedTab.ID
		}
	}
	if resolvedCategory == "" {
		resolvedCategory = CategoryPending
	}

	task := t.store.addTaskInTab(title, description, resolvedCategory, nil, notifyOnFinish, tabID)
	if resolvedCategory == CategoryCoding {
		// A URL in project_path is a link, not a directory; keep a real
		// directory as the path and store the web page separately.
		link := normalizeProjectURL(projectURL)
		if link == "" {
			link = normalizeProjectURL(project)
		}
		path := project
		if normalizeProjectURL(project) != "" {
			path = ""
		}
		if path != "" || link != "" {
			task = t.store.setCategory(task.ID, resolvedCategory, path, link)
		}
	}
	t.actions = append(t.actions, fmt.Sprintf("created task %q (%s)", title, task.ID))
	if notifyOnFinish {
		t.actions[len(t.actions)-1] += ", notify on finish"
	}
	return fmt.Sprintf("Created task %s: %s (category %s).", task.ID, title, effectiveCategory(task)), nil
}

func (t *conductorTools) setTaskStatus(input map[string]any) (string, error) {
	task, err := t.lookupTask(input)
	if err != nil {
		return "", err
	}
	status := Status(strings.TrimSpace(strInput(input, "status")))
	switch status {
	case StatusTodo, StatusInProgress, StatusDone:
	default:
		return "", fmt.Errorf("status must be todo, in_progress, or done")
	}
	updated := t.store.setStatus(task.ID, status)
	if updated == nil {
		return "", fmt.Errorf("task %s no longer exists", task.ID)
	}
	if status == StatusDone {
		// The user closed the task themselves; do not announce it later.
		t.store.setNotifyOnFinish(task.ID, false)
	}
	t.actions = append(t.actions, fmt.Sprintf("marked %q %s", updated.Title, statusLabel(status)))
	return fmt.Sprintf("Task %s is now %s.", updated.ID, statusLabel(status)), nil
}

func (t *conductorTools) stopTask(input map[string]any) (string, error) {
	task, err := t.lookupTask(input)
	if err != nil {
		return "", err
	}

	sessionID := strings.TrimSpace(task.SmeltSessionID)
	if sessionID == "" && isCodingTask(task) {
		if project := t.codingProject(task); project != "" {
			if info, findErr := smelt.FindSessionForProject(project); findErr == nil {
				sessionID = info.Session.ID
			}
		}
	}

	stoppedAgent := false
	var cancelErr error
	if sessionID != "" {
		if _, err := smelt.FindSession(sessionID); err == nil {
			if _, err := smelt.CancelSessionTurn(sessionID); err == nil {
				stoppedAgent = true
			} else {
				cancelErr = err
			}
		}
	}
	screen := strings.TrimSpace(task.SmeltScreen)
	if screen == "" && sessionID != "" {
		screen = smelt.ScreenName(task.ID)
	}
	if screen != "" {
		screenAlive := smelt.ScreenExists(screen)
		if err := smelt.StopScreen(screen); err != nil {
			return "", fmt.Errorf("stop smelt screen: %w", err)
		}
		if screenAlive {
			stoppedAgent = true
		}
	}
	if !stoppedAgent && cancelErr != nil {
		return "", fmt.Errorf("stop smelt turn: %w", cancelErr)
	}

	t.store.setStatus(task.ID, StatusTodo)
	t.store.setNotifyOnFinish(task.ID, false)
	if stoppedAgent {
		t.store.addComment(task.ID, "agent", "*Conductor stopped the running agent. The task is back in todo.*", nil, nil)
		t.actions = append(t.actions, "stopped the agent for "+task.Title)
		return fmt.Sprintf("Stopped the running agent for %q. The task is back in todo.", task.Title), nil
	}
	if task.Processing {
		// processTask marks a todo task in_progress when a run finishes, so a
		// stopped in-process run needs done to stay stopped.
		t.store.setStatus(task.ID, StatusDone)
		t.actions = append(t.actions, "asked to stop "+task.Title)
		return fmt.Sprintf("Marked %q done. Its current in-process agent run cannot be interrupted mid-request; it will finish, but no further run will start.", task.Title), nil
	}
	t.actions = append(t.actions, "left "+task.Title+" todo")
	return fmt.Sprintf("%q is not running; it is still in todo.", task.Title), nil
}

func (t *conductorTools) sendTaskPrompt(input map[string]any) (string, error) {
	task, err := t.lookupTask(input)
	if err != nil {
		return "", err
	}
	prompt := strings.TrimSpace(strInput(input, "prompt"))
	if prompt == "" {
		return "", fmt.Errorf("prompt is required")
	}
	interrupt := true
	if value, ok := input["interrupt"].(bool); ok {
		interrupt = value
	}
	notifyOnFinish, _ := input["notify_on_finish"].(bool)

	if isCodingTask(task) {
		sessionID, err := t.ensureLiveCodingSession(task)
		if err != nil {
			return "", err
		}
		baseline := 0
		if notifyOnFinish {
			baseline = lastFinishedTurn(sessionID)
		}
		if interrupt {
			if _, err := smelt.CancelSessionTurn(sessionID); err != nil {
				return "", fmt.Errorf("stop the current smelt turn: %w", err)
			}
		}
		if err := smelt.SendSessionPrompt(sessionID, prompt); err != nil {
			return "", fmt.Errorf("send prompt to smelt: %w", err)
		}
		t.store.setStatus(task.ID, StatusInProgress)
		t.store.addComment(task.ID, "agent", fmt.Sprintf("*Conductor sent a new instruction to the coding agent:*\n\n%s", prompt), nil, nil)
		if notifyOnFinish {
			t.store.setNotifyOnFinish(task.ID, true)
			screen := strings.TrimSpace(task.SmeltScreen)
			if screen == "" {
				screen = smelt.ScreenName(task.ID)
			}
			go watchCodingTask(task.ID, sessionID, screen, baseline)
		}
		t.actions = append(t.actions, "sent an instruction to the coding agent for "+task.Title)
		return fmt.Sprintf("Sent the instruction to the coding agent for %q.", task.Title), nil
	}

	if task.Processing {
		return "", fmt.Errorf("task %s is mid-run; stop it first, then send the new instruction", task.ID)
	}
	t.store.setStatus(task.ID, StatusTodo)
	if notifyOnFinish {
		// Arm before the user reply makes the task claimable by the daemon.
		t.store.setNotifyOnFinish(task.ID, true)
	}
	t.store.addComment(task.ID, "user", prompt, nil, nil)
	t.actions = append(t.actions, "queued an instruction for "+task.Title)
	return fmt.Sprintf("Queued the instruction for %q.", task.Title), nil
}

func (t *conductorTools) tailTaskOutput(input map[string]any) (string, error) {
	task, err := t.lookupTask(input)
	if err != nil {
		return "", err
	}
	limit := intInput(input, "lines", 6)
	if limit <= 0 {
		limit = 6
	}
	if limit > 20 {
		limit = 20
	}

	if isCodingTask(task) {
		sessionID := strings.TrimSpace(task.SmeltSessionID)
		if sessionID == "" {
			if project := t.codingProject(task); project != "" {
				if info, findErr := smelt.FindSessionForProject(project); findErr == nil {
					sessionID = info.Session.ID
				}
			}
		}
		if sessionID != "" {
			if out := t.tailCodingSession(task, sessionID, limit); out != "" {
				t.actions = append(t.actions, "read the latest output for "+task.Title)
				return out, nil
			}
		}
	}

	var recent []string
	for i := len(task.Comments) - 1; i >= 0 && len(recent) < limit; i-- {
		comment := task.Comments[i]
		if comment.Author != "agent" {
			continue
		}
		recent = append(recent, truncate(comment.Body, 600))
	}
	if len(recent) == 0 {
		t.actions = append(t.actions, "checked for output from "+task.Title)
		return fmt.Sprintf("No agent output yet for %q.", task.Title), nil
	}
	for left, right := 0, len(recent)-1; left < right; left, right = left+1, right-1 {
		recent[left], recent[right] = recent[right], recent[left]
	}
	t.actions = append(t.actions, "read the latest output for "+task.Title)
	return strings.Join(recent, "\n\n"), nil
}

func (t *conductorTools) tailCodingSession(task *Task, sessionID string, limit int) string {
	var b strings.Builder
	live := false
	if info, err := smelt.FindSession(sessionID); err == nil {
		fmt.Fprintf(&b, "session: %s", info.State)
		if info.Activity.Turn != nil {
			fmt.Fprintf(&b, ", turn %d", *info.Activity.Turn)
		}
		if info.Activity.Queued > 0 {
			fmt.Fprintf(&b, ", %d queued", info.Activity.Queued)
		}
		b.WriteString("\n")
		live = info.State == "busy" || info.Activity.Queued > 0
	}

	messages, msgErr := smelt.SessionMessages(sessionID, limit)
	if msgErr == nil {
		for _, message := range messages {
			if message.Role != "assistant" || strings.TrimSpace(message.Text) == "" {
				continue
			}
			fmt.Fprintf(&b, "\n%s", truncate(message.Text, 600))
		}
	}

	if live {
		if events, err := smelt.TailSessionEvents(sessionID, 900*time.Millisecond); err == nil && len(events) > 0 {
			var liveText strings.Builder
			var tools []string
			seenTool := map[string]bool{}
			for _, event := range events {
				switch event.Event {
				case "text":
					liveText.WriteString(event.Text)
				case "tool_started":
					if event.Tool != "" && !seenTool[event.Tool] {
						seenTool[event.Tool] = true
						tools = append(tools, event.Tool)
					}
				}
			}
			if text := strings.TrimSpace(liveText.String()); text != "" {
				fmt.Fprintf(&b, "\nLive: %s", truncate(text, 600))
			}
			if len(tools) > 0 {
				fmt.Fprintf(&b, "\nTool activity: %s", strings.Join(tools, ", "))
			}
		}
	}
	out := strings.TrimSpace(b.String())
	if out == "" {
		return ""
	}
	return fmt.Sprintf("Task %s: %s\n%s", task.ID, task.Title, truncate(out, 2000))
}

func (t *conductorTools) ensureLiveCodingSession(task *Task) (string, error) {
	sessionID := strings.TrimSpace(task.SmeltSessionID)
	if sessionID == "" {
		if project := t.codingProject(task); project != "" {
			if info, err := smelt.FindSessionForProject(project); err == nil {
				sessionID = info.Session.ID
				t.store.setSmelt(task.ID, task.SmeltScreen, sessionID, project)
			}
		}
	}
	if sessionID == "" {
		return "", fmt.Errorf("task %s has no smelt session yet", task.ID)
	}
	if _, err := smelt.FindSession(sessionID); err == nil && smelt.SessionAcceptsControl(sessionID) {
		return sessionID, nil
	}

	project := t.codingProject(task)
	if project == "" {
		return "", fmt.Errorf("task %s has no project path for its smelt session", task.ID)
	}
	screenBin, err := smelt.FindScreen()
	if err != nil {
		return "", err
	}
	smeltBin, err := smelt.FindBinary()
	if err != nil {
		return "", err
	}
	screen := strings.TrimSpace(task.SmeltScreen)
	if screen == "" {
		screen = smelt.ScreenName(task.ID)
	}
	out, err := smelt.StartResumeScreen(screenBin, smeltBin, screen, project, sessionID)
	if err != nil {
		return "", fmt.Errorf("resume smelt: %w\n%s", err, out)
	}
	if !smelt.WaitForLive(sessionID, 10*time.Second) {
		return "", fmt.Errorf("smelt session %s did not become controllable", sessionID)
	}
	t.store.setSmelt(task.ID, screen, sessionID, project)
	return sessionID, nil
}

func (t *conductorTools) codingProject(task *Task) string {
	project := strings.TrimSpace(task.SmeltProject)
	if project == "" {
		project = strings.TrimSpace(task.ProjectPath)
	}
	if project == "" && t.cfg != nil {
		if resolved, err := resolveCodingProject(t.cfg, task); err == nil {
			project = resolved
		}
	}
	return project
}

func isCodingTask(task *Task) bool {
	return effectiveCategory(task) == CategoryCoding || task.SmeltSessionID != "" || task.SmeltScreen != ""
}

func (t *conductorTools) approveChanges(input map[string]any, approve bool) (string, error) {
	task, err := t.lookupTask(input)
	if err != nil {
		return "", err
	}
	cs := t.store.pendingChanges(task.ID)
	if cs == nil {
		return "", fmt.Errorf("task %s has no pending changes", task.ID)
	}
	if approve {
		if err := ApplyChangeSet(cs); err != nil {
			return "", fmt.Errorf("approve changes: %w", err)
		}
		t.store.updateChangeSet(task.ID, cs.ID, "approved")
		t.actions = append(t.actions, fmt.Sprintf("approved %d change(s) for %q", len(cs.Files), task.Title))
		cs.Discard()
		return fmt.Sprintf("Approved and applied %d change(s) for %q.", len(cs.Files), task.Title), nil
	}
	t.store.updateChangeSet(task.ID, cs.ID, "rejected")
	t.actions = append(t.actions, fmt.Sprintf("rejected changes for %q", task.Title))
	cs.Discard()
	return fmt.Sprintf("Rejected the pending changes for %q.", task.Title), nil
}

func (t *conductorTools) sendEmailDraft(input map[string]any) (string, error) {
	task, err := t.lookupTask(input)
	if err != nil {
		return "", err
	}
	draft := t.store.pendingDraft(task.ID)
	if draft == nil {
		return "", fmt.Errorf("task %s has no pending email draft", task.ID)
	}
	if err := sendEmail(t.cfg, draft); err != nil {
		return "", fmt.Errorf("send email: %w", err)
	}
	t.store.updateEmailDraft(task.ID, "sent")
	t.actions = append(t.actions, fmt.Sprintf("sent email to %s", draft.To))
	return fmt.Sprintf("Sent the email to %s.", draft.To), nil
}

func (t *conductorTools) listCalendar(input map[string]any) (string, error) {
	exec, err := t.executor()
	if err != nil {
		return "", err
	}
	days := intInput(input, "days", 7)
	if days <= 0 {
		days = 7
	}
	if days > 90 {
		days = 90
	}
	out, err := exec.listCalendarEvents(days)
	if err != nil {
		return "", err
	}
	t.actions = append(t.actions, fmt.Sprintf("checked calendar (%d days)", days))
	return out, nil
}

func (t *conductorTools) createCalendar(input map[string]any) (string, error) {
	exec, err := t.executor()
	if err != nil {
		return "", err
	}
	out, err := exec.createCalendarEvent(
		strInput(input, "title"), strInput(input, "start"), strInput(input, "end"),
		strInput(input, "description"), strInput(input, "location"), strInput(input, "attendees"),
	)
	if err != nil {
		return "", err
	}
	t.actions = append(t.actions, "created calendar event "+strInput(input, "title"))
	return out, nil
}

func (t *conductorTools) webSearch(input map[string]any) (string, error) {
	exec, err := t.executor()
	if err != nil {
		return "", err
	}
	query := strings.TrimSpace(strInput(input, "query"))
	out, err := exec.googleSearch(query)
	if err != nil {
		return "", err
	}
	t.actions = append(t.actions, "searched the web for "+truncate(query, 60))
	return out, nil
}

func (t *conductorTools) executor() (*Executor, error) {
	workDir := t.cfg.WorkDir
	if workDir == "" {
		workDir = defaultWorkspace()
	}
	exec, err := newExecutor(workDir)
	if err != nil {
		return nil, err
	}
	exec.cfg = t.cfg
	return exec, nil
}

func (t *conductorTools) lookupTask(input map[string]any) (*Task, error) {
	id := strings.TrimSpace(strInput(input, "id"))
	query := strings.TrimSpace(strInput(input, "query"))
	if id != "" {
		if task := t.store.findTask(id); task != nil {
			return task, nil
		}
		return nil, fmt.Errorf("task %s not found", id)
	}
	if query == "" {
		return nil, fmt.Errorf("provide a task id or title query")
	}
	q := strings.ToLower(query)
	var matches []*Task
	var exact *Task
	for _, task := range t.store.Tasks {
		title := strings.ToLower(task.Title)
		if title == q {
			exact = task
			break
		}
		if strings.Contains(title, q) {
			matches = append(matches, task)
		}
	}
	if exact != nil {
		return exact, nil
	}
	if len(matches) == 1 {
		return matches[0], nil
	}
	if len(matches) == 0 {
		return nil, fmt.Errorf("no task matches %q", query)
	}
	sort.Slice(matches, func(i, j int) bool { return matches[i].CreatedAt.After(matches[j].CreatedAt) })
	var lines []string
	for _, task := range matches {
		lines = append(lines, task.ID+" "+task.Title)
	}
	if len(lines) > 8 {
		lines = lines[:8]
	}
	return nil, fmt.Errorf("ambiguous task %q; use an id:\n%s", query, strings.Join(lines, "\n"))
}

func strInput(input map[string]any, key string) string {
	v, _ := input[key].(string)
	return v
}

func intInput(input map[string]any, key string, def int) int {
	switch v := input[key].(type) {
	case float64:
		return int(v)
	case int:
		return v
	case string:
		if n, err := strconv.Atoi(strings.TrimSpace(v)); err == nil {
			return n
		}
	}
	return def
}

func parseCategory(raw string) Category {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "email":
		return CategoryEmail
	case "coding":
		return CategoryCoding
	case "calendar":
		return CategoryCalendar
	case "other":
		return CategoryOther
	default:
		return ""
	}
}
