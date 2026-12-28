package main

import (
	"encoding/json"
	"fmt"
	"sort"
	"strings"
)

// repeatedToolCallLimit stops a run when the model keeps issuing the exact
// same tool call. There is no fixed round limit: a long but productive run is
// allowed to continue, while a stuck loop is cut off quickly.
const repeatedToolCallLimit = 3

type repeatedToolCallTracker struct {
	counts map[string]int
}

func newRepeatedToolCallTracker() *repeatedToolCallTracker {
	return &repeatedToolCallTracker{counts: map[string]int{}}
}

// Repeated records a tool call and reports whether it has now been issued
// repeatedToolCallLimit times.
func (t *repeatedToolCallTracker) Repeated(name string, input map[string]any) bool {
	key := toolCacheKey(name, input)
	t.counts[key]++
	return t.counts[key] >= repeatedToolCallLimit
}

func repeatedToolCallMessage(name string, input map[string]any) string {
	data, _ := json.Marshal(input)
	return fmt.Sprintf(
		"Agent stopped: repeated the same tool call %d times — %s %s",
		repeatedToolCallLimit, name, truncate(string(data), 200),
	)
}

// ── tool schemas ──────────────────────────────────────────────────────────────

// toolSchema is the JSON Schema for a single tool parameter object.
// Both Claude (input_schema) and OpenAI (parameters) use the same schema structure.
type toolSchema struct {
	Name        string
	Description string
	Properties  map[string]any
	Required    []string
}

var toolSchemas = []toolSchema{
	{
		Name:        "read_file",
		Description: "Read a file from the workspace.",
		Properties: map[string]any{
			"path": map[string]any{"type": "string", "description": "Path relative to workspace root."},
		},
		Required: []string{"path"},
	},
	{
		Name:        "write_file",
		Description: "Write a file, creating parent directories as needed.",
		Properties: map[string]any{
			"path":    map[string]any{"type": "string", "description": "Path relative to workspace root; use projects/<name>/<file> for code."},
			"content": map[string]any{"type": "string", "description": "Full file content."},
		},
		Required: []string{"path", "content"},
	},
	{
		Name:        "run_command",
		Description: "Run a shell command in the workspace. 30s timeout.",
		Properties: map[string]any{
			"command": map[string]any{"type": "string", "description": "Shell command to execute."},
		},
		Required: []string{"command"},
	},
	{
		Name:        "list_files",
		Description: "List files and directories at a path.",
		Properties: map[string]any{
			"path": map[string]any{"type": "string", "description": "Relative path, empty for root."},
		},
		Required: []string{},
	},
	{
		Name:        "create_directory",
		Description: "Create a directory and parents.",
		Properties: map[string]any{
			"path": map[string]any{"type": "string", "description": "Relative path to create."},
		},
		Required: []string{"path"},
	},
	{
		Name:        "search_files",
		Description: "Search the real computer for files or directories by name (read-only, no file contents). Use this to find a project directory. Defaults to your home directory.",
		Properties: map[string]any{
			"query":       map[string]any{"type": "string", "description": "Name or glob to match, e.g. \"my-project\" or \"*invoice*\"."},
			"root":        map[string]any{"type": "string", "description": "Optional absolute directory to search under. Must be inside your home directory or /Volumes."},
			"kind":        map[string]any{"type": "string", "description": "Optional: dir, file, or any (default any)."},
			"max_results": map[string]any{"type": "integer", "description": "Maximum matches, default 20, cap 100."},
		},
		Required: []string{"query"},
	},
	{
		Name:        "import_folder",
		Description: "Copy a real folder into the sandbox workspace so you can read, edit, and run commands in it. Use search_files first to find the path. Approved changes are written back to the original folder.",
		Properties: map[string]any{
			"path": map[string]any{"type": "string", "description": "Absolute path of the folder to import. Must be inside your home directory or /Volumes."},
			"name": map[string]any{"type": "string", "description": "Optional folder name inside the sandbox. Defaults to the original folder name."},
		},
		Required: []string{"path"},
	},
	{
		Name:        "web_search",
		Description: "Search Google; returns title/URL/snippet. Pair with fetch_page for full content.",
		Properties: map[string]any{
			"query": map[string]any{"type": "string", "description": "Search query."},
		},
		Required: []string{"query"},
	},
	{
		Name:        "fetch_page",
		Description: "Fetch a URL's text content, optionally filtered by query. Cached 6h.",
		Properties: map[string]any{
			"url":   map[string]any{"type": "string", "description": "URL to fetch."},
			"query": map[string]any{"type": "string", "description": "Optional term to filter to relevant sections."},
		},
		Required: []string{"url"},
	},
	{
		Name:        "list_skills",
		Description: "List reusable .qmd skills installed in the skills directory, with their descriptions and trigger words.",
		Properties:  map[string]any{},
		Required:    []string{},
	},
	{
		Name:        "run_skill",
		Description: "Run an installed .qmd skill by name. Shell chunks execute in the workspace; prompt-only skills return instructions to follow. Call list_skills first if unsure which skills exist.",
		Properties: map[string]any{
			"name":  map[string]any{"type": "string", "description": "Skill name, e.g. \"explore\" or \"recent_commits\"."},
			"query": map[string]any{"type": "string", "description": "Optional input passed to the skill as {query} (shell chunks) or {input} (prose)."},
		},
		Required: []string{"name"},
	},
	{
		Name:        "list_calendar_events",
		Description: "List upcoming Google Calendar events (start, title, location, description).",
		Properties: map[string]any{
			"days": map[string]any{"type": "integer", "description": "Days ahead to look. Default 7."},
		},
		Required: []string{},
	},
	{
		Name:        "create_calendar_event",
		Description: "Create a Google Calendar event; always adds a Meet link.",
		Properties: map[string]any{
			"title":       map[string]any{"type": "string", "description": "Event title."},
			"start":       map[string]any{"type": "string", "description": "Start, RFC3339."},
			"end":         map[string]any{"type": "string", "description": "End, RFC3339."},
			"description": map[string]any{"type": "string", "description": "Optional description."},
			"location":    map[string]any{"type": "string", "description": "Optional location."},
			"attendees":   map[string]any{"type": "string", "description": "Comma-separated emails to invite."},
		},
		Required: []string{"title", "start", "end"},
	},
	{
		Name:        "update_calendar_event",
		Description: "Edit an existing event by ID (from list_calendar_events). Only provided fields change.",
		Properties: map[string]any{
			"event_id":    map[string]any{"type": "string", "description": "Event ID from list_calendar_events."},
			"title":       map[string]any{"type": "string", "description": "New title, or empty to keep."},
			"start":       map[string]any{"type": "string", "description": "New start, RFC3339, or empty to keep."},
			"end":         map[string]any{"type": "string", "description": "New end, RFC3339, or empty to keep."},
			"description": map[string]any{"type": "string", "description": "New description, or empty to keep."},
			"location":    map[string]any{"type": "string", "description": "New location, or empty to keep."},
			"attendees":   map[string]any{"type": "string", "description": "Comma-separated emails to invite or update."},
		},
		Required: []string{"event_id"},
	},
}

// toolSchemasForCategory returns only the tools the current agent category is
// allowed to use. Executor.Dispatch enforces the same allowlist separately.
func toolSchemasForCategory(category Category) []toolSchema {
	allowed := make([]toolSchema, 0, len(toolSchemas))
	for _, s := range toolSchemas {
		if toolAllowedForCategory(category, s.Name) {
			allowed = append(allowed, s)
		}
	}
	return allowed
}

// toolSchemasForExecutor applies the tab's tool filter on top of the category
// scope. Hiding a tool from the model is additive to the hard Dispatch check.
func toolSchemasForExecutor(exec *Executor) []toolSchema {
	category := exec.category
	if category == "" {
		category = CategoryPending
	}
	allowed := make([]toolSchema, 0, len(toolSchemas))
	for _, s := range toolSchemas {
		if !toolAllowedForCategory(category, s.Name) {
			continue
		}
		if exec.toolFilter != nil && !exec.toolFilter[s.Name] {
			continue
		}
		allowed = append(allowed, s)
	}
	return allowed
}

// ── system prompt ─────────────────────────────────────────────────────────────

func buildAgentSystemPrompt(cfg *Config, task *Task, workspace string, category Category, skills []skill) string {
	return buildAgentSystemPromptForTab(cfg, task, workspace, category, skills, nil)
}

func buildAgentSystemPromptForTab(cfg *Config, task *Task, workspace string, category Category, skills []skill, tab *TabConfig) string {
	var b strings.Builder
	b.WriteString("You are a task agent. ")
	fmt.Fprintf(&b, "Sandbox workspace: %s\n", workspace)
	fmt.Fprintf(&b, "Task category: %s\n\n", categoryLabel(category))

	if tab != nil && tab.RestrictTools {
		b.WriteString("This tab restricts tool use. ")
		var tools []string
		for _, name := range tab.Tools {
			if toolAllowedForCategory(category, name) {
				tools = append(tools, name)
			}
		}
		if len(tools) == 0 {
			b.WriteString("No tools are enabled for this task's category; answer from the task and conversation without calling tools.\n\n")
		} else {
			sort.Strings(tools)
			fmt.Fprintf(&b, "The only tools available are: %s. Do not attempt any other tool; out-of-scope calls are blocked.\n\n", strings.Join(tools, ", "))
		}
	}

	switch category {
	case CategoryEmail:
		b.WriteString("You are the email agent. You may use only the calendar tools: use them to check availability, avoid conflicts, or create/update events requested by the email. ")
		b.WriteString("Do not search or read files, inspect the host, run commands, browse, or use web tools; those are out of scope and will be blocked. ")
		b.WriteString("Work from the task text and calendar information, then write a reviewable email draft. ")
		b.WriteString("Keep your written summary to one or two plain sentences (under 40 words): no headings, bullet lists, or restating the email. ")
		b.WriteString("If non-calendar information is missing, say so in the draft instead of trying to look it up.\n\n")
	case CategoryCalendar:
		b.WriteString("You are the calendar agent. You may use only the calendar tools. ")
		b.WriteString("File searches, file reads/writes, host searches, shell commands, imports, and web tools are out of scope and will be blocked. ")
		b.WriteString("List events before changing them, and after a calendar action report the event title, time, Meet link, and invitees.\n\n")
	case CategoryPending:
		b.WriteString("This task has not been classified. Do not call any tools until classification succeeds.\n\n")
	default:
		b.WriteString("You are isolated in a sandbox. You may edit files and run commands freely here; nothing you change reaches the real workspace until the user approves the diff. ")
		b.WriteString("Rules: gather info via tools before answering, don't guess. ")
		if tabAllowsTool(tab, category, "create_directory") {
			b.WriteString("For code tasks, create_directory(\"projects/<name>\") then write files inside it. ")
		}
		b.WriteString("Paths outside the workspace are blocked — adjust and continue. ")
		if tabAllowsTool(tab, category, "search_files") {
			b.WriteString("search_files locates file and directory names on the real computer. ")
		}
		if tabAllowsTool(tab, category, "import_folder") {
			b.WriteString("import_folder stages a real folder under imported/<name> in the sandbox, where the enabled file and shell tools can read and modify it; approved changes are written back. ")
		}
		b.WriteString("\n\n")
	}

	if len(skills) > 0 && tabAllowsTool(tab, category, "run_skill") {
		fmt.Fprintf(&b, "**Skills** — reusable procedures installed in %s:\n", skillsDir())
		for _, s := range skills {
			fmt.Fprintf(&b, "- %s — %s", s.Name, s.Description)
			if len(s.Triggers) > 0 {
				fmt.Fprintf(&b, " (triggers: %s)", strings.Join(s.Triggers, ", "))
			}
			if len(s.Chunks) == 0 {
				b.WriteString(" [prompt only]")
			}
			b.WriteString("\n")
		}
		b.WriteString("Call run_skill with the skill name and an optional query when a task matches. Shell chunks run in the workspace; prompt-only skills return instructions to follow. Call list_skills to reload the list.\n\n")
	}

	b.WriteString("**Current task:**\n")
	fmt.Fprintf(&b, "Title: %s\n", task.Title)
	if task.Description != "" {
		fmt.Fprintf(&b, "Description: %s\n", task.Description)
	}
	fmt.Fprintf(&b, "Status: %s\n\n", statusLabel(task.Status))

	if category == CategoryEmail {
		if isInboundEmailTask(task) {
			b.WriteString("Write a one-sentence summary, then include the required reply draft block below. Do not claim to have inspected files or run commands.\n")
		} else {
			b.WriteString("Write a one-sentence summary, then include the required email draft block below. Do not claim to have inspected files or run commands.\n")
		}
	} else {
		b.WriteString("Complete the task using tools, then write a clear summary. ")
		if category == CategoryCalendar {
			b.WriteString("Do not list files or claim filesystem changes.\n")
		} else {
			b.WriteString("List any files you wrote at the end, in this exact block:\n")
			b.WriteString("<!-- task-agent-files\nprojects/my-project/main.go\n-->\n")
		}
	}

	if category == CategoryEmail || cfg.EmailMode != EmailModeSummaryOnly {
		sender := emailSender(task)
		switch {
		case category == CategoryEmail && isInboundEmailTask(task):
			if sender == "" {
				sender = "the original sender"
			}
			fmt.Fprintf(&b, "\nThis is an inbound email task — you MUST reply to %s, subject \"%s\". ", sender, replySubject(task.Title))
			b.WriteString("Keep the draft short: plain text, at most four short paragraphs (about 100 words), no headings or bullet lists. ")
			b.WriteString("Append the draft in this exact block:\n")
			b.WriteString("<!-- task-agent-email\nto: sender@example.com\nsubject: Re: Original Subject\n---\nReply body here.\n-->\n")
		case category == CategoryEmail:
			b.WriteString("\nThis is a direct email request from the user — compose a new email that fulfils it. ")
			b.WriteString("Choose the recipient and a fitting subject from the request. Do not assume the user sent the original message, and do not prefix the subject with \"Re:\" unless the user explicitly asks for a reply. ")
			b.WriteString("Keep the draft short: plain text, at most four short paragraphs (about 100 words), no headings or bullet lists. ")
			b.WriteString("Append the draft in this exact block:\n")
			b.WriteString("<!-- task-agent-email\nto: recipient@example.com\nsubject: A clear subject\n---\nEmail body here.\n-->\n")
		case sender != "":
			fmt.Fprintf(&b, "\nThis task is about an email — you MUST reply to %s, subject \"%s\". ", sender, replySubject(task.Title))
			b.WriteString("Append the draft in this exact block:\n")
			b.WriteString("<!-- task-agent-email\nto: sender@example.com\nsubject: Re: Original Subject\n---\nReply body here.\n-->\n")
		default:
			b.WriteString("\nIf this task needs an email, append a draft in this exact block:\n")
			b.WriteString("<!-- task-agent-email\nto: recipient@example.com\nsubject: A clear subject\n---\nEmail body here.\n-->\n")
		}
		if cfg.EmailMode == EmailModeAutoSend {
			b.WriteString("The draft is sent automatically — write it ready to send.\n")
		} else {
			b.WriteString("The user reviews the draft before it's sent.\n")
		}
	}
	return b.String()
}

// ── main dispatcher ───────────────────────────────────────────────────────────

// toolLoop is the provider-independent shape of an agent run. Task agents build
// it around a sandbox Executor; the voice conductor builds it around its own
// small Trout-action dispatcher.
type toolLoop struct {
	System       string
	Messages     []llmMessage
	Tools        []toolSchema
	Dispatch     func(name string, input map[string]any) (string, error)
	WrittenFiles func() []string
}

// callLLMLoop runs the full agentic loop: tool calls → execute → results → repeat.
// Returns the final text response and any files the agent wrote.
func callLLMLoop(cfg *Config, task *Task, exec *Executor) (string, []string, error) {
	if exec.category == "" || exec.category == CategoryPending {
		return "", nil, fmt.Errorf("task must be classified before tools can run")
	}
	loop := toolLoop{
		System:       buildAgentSystemPromptForTab(cfg, task, exec.workspace, exec.category, exec.promptSkills(), exec.tab),
		Messages:     buildMessages(task),
		Tools:        toolSchemasForExecutor(exec),
		Dispatch:     exec.Dispatch,
		WrittenFiles: func() []string { return exec.written },
	}
	if cfg.Provider == "claude" {
		return runClaudeToolLoop(cfg, loop)
	}
	return runOpenAIToolLoop(cfg, loop)
}

// callConductorLoop gives the voice conductor an agentic turn without a sandbox
// or task scope. Its dispatcher is limited to explicit Trout actions.
func callConductorLoop(cfg *Config, system string, messages []llmMessage, tools []toolSchema, dispatch func(string, map[string]any) (string, error)) (string, error) {
	if cfg == nil {
		return "", fmt.Errorf("no config available")
	}
	if cfg.APIKey == "" && cfg.Provider != "local" {
		return "", fmt.Errorf("no API key set for provider %q — open config with 'c'", cfg.Provider)
	}
	loop := toolLoop{
		System:       system,
		Messages:     messages,
		Tools:        tools,
		Dispatch:     dispatch,
		WrittenFiles: func() []string { return nil },
	}
	var reply string
	var err error
	if cfg.Provider == "claude" {
		reply, _, err = runClaudeToolLoop(cfg, loop)
	} else {
		reply, _, err = runOpenAIToolLoop(cfg, loop)
	}
	return reply, err
}

// ── Claude agent loop ─────────────────────────────────────────────────────────

// Claude content block types
type claudeTextBlock struct {
	Type string `json:"type"`
	Text string `json:"text"`
}
type claudeToolUseBlock struct {
	Type  string          `json:"type"`
	ID    string          `json:"id"`
	Name  string          `json:"name"`
	Input json.RawMessage `json:"input"`
}
type claudeToolResultBlock struct {
	Type      string `json:"type"`
	ToolUseID string `json:"tool_use_id"`
	Content   string `json:"content"`
	IsError   bool   `json:"is_error,omitempty"`
}

type claudeMsg struct {
	Role    string `json:"role"`
	Content any    `json:"content"` // string | []any
}

func claudeAgentLoop(cfg *Config, task *Task, exec *Executor) (string, []string, error) {
	return runClaudeToolLoop(cfg, toolLoop{
		System:       buildAgentSystemPromptForTab(cfg, task, exec.workspace, exec.category, exec.promptSkills(), exec.tab),
		Messages:     buildMessages(task),
		Tools:        toolSchemasForExecutor(exec),
		Dispatch:     exec.Dispatch,
		WrittenFiles: func() []string { return exec.written },
	})
}

func runClaudeToolLoop(cfg *Config, loop toolLoop) (string, []string, error) {
	system := loop.System

	// seed conversation from prior comments
	var messages []claudeMsg
	for _, m := range loop.Messages {
		messages = append(messages, claudeMsg{Role: m.Role, Content: m.Content})
	}

	// build tool definitions for Claude, limited to this category's scope
	var tools []any
	for _, s := range loop.Tools {
		tools = append(tools, map[string]any{
			"name":         s.Name,
			"description":  s.Description,
			"input_schema": map[string]any{"type": "object", "properties": s.Properties, "required": s.Required},
		})
	}

	tracker := newRepeatedToolCallTracker()
	for {
		reqBody := map[string]any{
			"model":      cfg.Model,
			"max_tokens": 4096,
			"system":     system,
			"messages":   messages,
		}
		if len(tools) > 0 {
			reqBody["tools"] = tools
		}
		body, _ := json.Marshal(reqBody)

		raw, err := httpPost("https://api.anthropic.com/v1/messages", body, map[string]string{
			"x-api-key":         cfg.APIKey,
			"anthropic-version": "2023-06-01",
			"content-type":      "application/json",
		})
		if err != nil {
			return "", nil, err
		}

		var resp struct {
			StopReason string            `json:"stop_reason"`
			Content    []json.RawMessage `json:"content"`
			Error      *struct {
				Message string `json:"message"`
			} `json:"error"`
		}
		if err := json.Unmarshal(raw, &resp); err != nil {
			return "", nil, fmt.Errorf("claude parse: %w\nraw: %s", err, raw)
		}
		if resp.Error != nil {
			return "", nil, fmt.Errorf("claude: %s", resp.Error.Message)
		}

		// Decode content blocks
		var textParts []string
		var toolCalls []claudeToolUseBlock
		var assistantBlocks []any

		for _, block := range resp.Content {
			var base struct {
				Type string `json:"type"`
			}
			json.Unmarshal(block, &base)
			switch base.Type {
			case "text":
				var tb claudeTextBlock
				json.Unmarshal(block, &tb)
				textParts = append(textParts, tb.Text)
				assistantBlocks = append(assistantBlocks, tb)
			case "tool_use":
				var tu claudeToolUseBlock
				json.Unmarshal(block, &tu)
				toolCalls = append(toolCalls, tu)
				assistantBlocks = append(assistantBlocks, tu)
			}
		}

		if resp.StopReason == "end_turn" || len(toolCalls) == 0 {
			text := strings.TrimSpace(strings.Join(textParts, "\n"))
			body, files := parseAgentResponse(text)
			// Also include files the executor tracked (written via write_file)
			files = mergeFiles(files, loop.WrittenFiles())
			return body, files, nil
		}

		// Append assistant turn with tool use blocks
		messages = append(messages, claudeMsg{Role: "assistant", Content: assistantBlocks})

		// Execute each tool call and collect results
		var resultBlocks []any
		for _, tc := range toolCalls {
			var inputMap map[string]any
			json.Unmarshal(tc.Input, &inputMap)
			if tracker.Repeated(tc.Name, inputMap) {
				return repeatedToolCallMessage(tc.Name, inputMap), nil, nil
			}

			result, err := loop.Dispatch(tc.Name, inputMap)
			isErr := err != nil
			content := result
			if isErr {
				content = err.Error()
			}
			resultBlocks = append(resultBlocks, claudeToolResultBlock{
				Type:      "tool_result",
				ToolUseID: tc.ID,
				Content:   content,
				IsError:   isErr,
			})
		}
		messages = append(messages, claudeMsg{Role: "user", Content: resultBlocks})
	}
}

// ── OpenAI-compatible agent loop ─────────────────────────────────────────────

type openAIMsg struct {
	Role       string        `json:"role"`
	Content    any           `json:"content"` // string or null
	ToolCalls  []oaiToolCall `json:"tool_calls,omitempty"`
	ToolCallID string        `json:"tool_call_id,omitempty"`
	Name       string        `json:"name,omitempty"`
}

type oaiToolCall struct {
	ID       string `json:"id"`
	Type     string `json:"type"`
	Function struct {
		Name      string `json:"name"`
		Arguments string `json:"arguments"`
	} `json:"function"`
}

func openaiAgentLoop(cfg *Config, task *Task, exec *Executor) (string, []string, error) {
	return runOpenAIToolLoop(cfg, toolLoop{
		System:       buildAgentSystemPromptForTab(cfg, task, exec.workspace, exec.category, exec.promptSkills(), exec.tab),
		Messages:     buildMessages(task),
		Tools:        toolSchemasForExecutor(exec),
		Dispatch:     exec.Dispatch,
		WrittenFiles: func() []string { return exec.written },
	})
}

func runOpenAIToolLoop(cfg *Config, loop toolLoop) (string, []string, error) {
	baseURL := openaiBaseURL(cfg)
	system := loop.System

	// seed with system + conversation history
	messages := []openAIMsg{{Role: "system", Content: system}}
	for _, m := range loop.Messages {
		messages = append(messages, openAIMsg{Role: m.Role, Content: m.Content})
	}

	// build OpenAI-format tools, limited to this category's scope
	var tools []any
	for _, s := range loop.Tools {
		tools = append(tools, map[string]any{
			"type": "function",
			"function": map[string]any{
				"name":        s.Name,
				"description": s.Description,
				"parameters":  map[string]any{"type": "object", "properties": s.Properties, "required": s.Required},
			},
		})
	}

	tracker := newRepeatedToolCallTracker()
	for {
		reqBody := map[string]any{
			"model":    cfg.Model,
			"messages": messages,
		}
		if len(tools) > 0 {
			reqBody["tools"] = tools
		}
		body, _ := json.Marshal(reqBody)

		raw, err := httpPost(baseURL+"/chat/completions", body, map[string]string{
			"Authorization": "Bearer " + cfg.APIKey,
			"content-type":  "application/json",
		})
		if err != nil {
			return "", nil, err
		}

		var resp struct {
			Choices []struct {
				Message      openAIMsg `json:"message"`
				FinishReason string    `json:"finish_reason"`
			} `json:"choices"`
			Error *struct {
				Message string `json:"message"`
			} `json:"error"`
		}
		if err := json.Unmarshal(raw, &resp); err != nil {
			return "", nil, fmt.Errorf("openai parse: %w\nraw: %s", err, raw)
		}
		if resp.Error != nil {
			return "", nil, fmt.Errorf("%s: %s", cfg.Provider, resp.Error.Message)
		}
		if len(resp.Choices) == 0 {
			return "", nil, fmt.Errorf("%s: empty response", cfg.Provider)
		}

		choice := resp.Choices[0]
		messages = append(messages, choice.Message)

		if choice.FinishReason != "tool_calls" || len(choice.Message.ToolCalls) == 0 {
			text := ""
			if s, ok := choice.Message.Content.(string); ok {
				text = strings.TrimSpace(s)
			}
			body, files := parseAgentResponse(text)
			files = mergeFiles(files, loop.WrittenFiles())
			return body, files, nil
		}

		// Execute each tool call
		for _, tc := range choice.Message.ToolCalls {
			var inputMap map[string]any
			json.Unmarshal([]byte(tc.Function.Arguments), &inputMap)
			if tracker.Repeated(tc.Function.Name, inputMap) {
				return repeatedToolCallMessage(tc.Function.Name, inputMap), nil, nil
			}

			result, err := loop.Dispatch(tc.Function.Name, inputMap)
			content := result
			if err != nil {
				content = err.Error()
			}
			messages = append(messages, openAIMsg{
				Role:       "tool",
				ToolCallID: tc.ID,
				Name:       tc.Function.Name,
				Content:    content,
			})
		}
	}
}

func openaiBaseURL(cfg *Config) string {
	switch cfg.Provider {
	case "gemini":
		return "https://generativelanguage.googleapis.com/v1beta/openai"
	case "groq":
		return "https://api.groq.com/openai/v1"
	default: // local
		base := strings.TrimRight(cfg.LocalURL, "/")
		if !strings.HasSuffix(base, "/v1") {
			base += "/v1"
		}
		return base
	}
}

// ── helpers ───────────────────────────────────────────────────────────────────

// httpPost sends a JSON POST with the given headers, using the shared httpDo from llm.go.
func httpPost(url string, body []byte, headers map[string]string) ([]byte, error) {
	req, err := newHTTPReq("POST", url, body)
	if err != nil {
		return nil, err
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	return httpDo(req)
}

// mergeFiles deduplicates two file slices, keeping order.
func mergeFiles(a, b []string) []string {
	seen := map[string]bool{}
	var out []string
	for _, f := range append(a, b...) {
		if f != "" && !seen[f] {
			seen[f] = true
			out = append(out, f)
		}
	}
	return out
}
