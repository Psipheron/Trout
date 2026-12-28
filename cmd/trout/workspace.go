package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

// defaultWorkspace returns ~/.task-agent/projects.
func defaultWorkspace() string {
	return dataPath("projects")
}

// sensitiveBlocks are path fragments that are always denied, even inside the workspace.
var sensitiveBlocks = []string{
	".ssh", ".aws", ".gnupg", ".netrc", ".kube",
	"id_rsa", "id_ed25519", "id_ecdsa", "id_dsa",
	".env", "credentials", "secrets", "private_key",
	"keychain", ".config/gcloud", ".config/gh",
	"token", "password", ".task-agent", "oauth_token", "gmail_seen",
}

// dangerousCmds are shell patterns that are always denied.
var dangerousCmds = []string{
	"sudo ", "su ", "rm -rf /", "mkfs", "dd if=",
	"> /etc", "> /usr", "> /bin", "> /sbin",
	":(){ :|:& };:", // fork bomb
	"curl | sh", "wget | sh", "curl|sh", "wget|sh",
}

// Executor runs tools inside the workspace with security checks.
type Executor struct {
	workspace string
	category  Category // tool scope for this run; never leave pending for a run
	written   []string // files written this session
	cfg       *Config
	sandbox   *Sandbox // non-nil when tools run against a lazy sandbox

	// tab optionally narrows this run to the tools enabled on a custom tab.
	// Category scoping still applies on top of it.
	tab        *TabConfig
	toolFilter map[string]bool

	// OnToolCall, if set, is invoked with a short human-readable
	// description right before each tool dispatch — used to surface live
	// agent activity in the TUI.
	OnToolCall func(description string)

	// Installed .qmd skills, loaded once per executor (one agent run).
	skills       []skill
	skillErrs    []error
	skillsLoaded bool

	// toolCache memoizes cacheableTools calls (name+input -> result) for
	// the lifetime of this Executor (one agent run). Models frequently
	// re-issue an identical read-only tool call across rounds — e.g.
	// searching or reading the same thing twice — burning rounds and
	// tokens for no new information; serving the cached result instead
	// both avoids the redundant call and nudges the model to stop asking.
	toolCache map[string]string
}

// cacheableTools are idempotent, read-only tools safe to memoize within a
// single agent run. Mutating tools (write_file, run_command, ...) are never
// cached — a repeat call there may be intentional (e.g. re-running tests).
var cacheableTools = map[string]bool{
	"read_file":            true,
	"list_files":           true,
	"search_files":         true,
	"web_search":           true,
	"fetch_page":           true,
	"list_calendar_events": true,
	"list_skills":          true,
}

func newExecutor(workspace string) (*Executor, error) {
	if err := os.MkdirAll(workspace, 0755); err != nil {
		return nil, err
	}
	abs, err := filepath.Abs(workspace)
	if err != nil {
		return nil, err
	}
	if resolved, err := filepath.EvalSymlinks(abs); err == nil {
		abs = resolved
	}
	return &Executor{workspace: abs, category: CategoryOther, toolCache: map[string]string{}}, nil
}

// newSandboxExecutor returns an Executor rooted at an already-indexed sandbox.
func newSandboxExecutor(sb *Sandbox, category Category) *Executor {
	return &Executor{
		workspace: sb.Dir,
		category:  category,
		sandbox:   sb,
		toolCache: map[string]string{},
	}
}

// newSandboxExecutorForTab adds a per-tab tool filter on top of the category
// scope. The filter can only narrow what the category already allows.
func newSandboxExecutorForTab(sb *Sandbox, category Category, tab *TabConfig) *Executor {
	exec := newSandboxExecutor(sb, category)
	exec.tab = tab
	exec.toolFilter = toolFilterForTab(tab, category)
	return exec
}

func toolFilterForTab(tab *TabConfig, category Category) map[string]bool {
	if tab == nil || !tab.RestrictTools {
		return nil
	}
	filter := make(map[string]bool, len(tab.Tools))
	for _, name := range tab.Tools {
		if toolAllowedForCategory(category, name) {
			filter[name] = true
		}
	}
	return filter
}

func (e *Executor) toolAllowed(name string) bool {
	category := e.category
	if category == "" {
		category = CategoryPending
	}
	if !toolAllowedForCategory(category, name) {
		return false
	}
	if e.toolFilter != nil && !e.toolFilter[name] {
		return false
	}
	return true
}

// resolveSafe resolves path inside the workspace and checks safety.
// Returns a clear BLOCKED error if denied; the caller must send this to the LLM.
func (e *Executor) resolveSafe(path string) (string, error) {
	var abs string
	if filepath.IsAbs(path) {
		abs = filepath.Clean(path)
	} else {
		abs = filepath.Clean(filepath.Join(e.workspace, path))
	}

	wsPrefix := e.workspace + string(filepath.Separator)
	if abs != e.workspace && !strings.HasPrefix(abs, wsPrefix) {
		return "", fmt.Errorf(
			"BLOCKED: path %q is outside the workspace (%s) — access denied",
			path, e.workspace,
		)
	}

	// The lexical check above is not enough: a symlink inside the workspace
	// can point at ~/.ssh. Resolve existing components before trusting a path.
	if resolved, err := resolveSymlinks(abs); err == nil {
		abs = resolved
		if abs != e.workspace && !strings.HasPrefix(abs, wsPrefix) {
			return "", fmt.Errorf(
				"BLOCKED: path %q resolves outside the workspace — access denied",
				path,
			)
		}
	}

	lower := strings.ToLower(abs)
	for _, pattern := range sensitiveBlocks {
		if strings.Contains(lower, pattern) {
			return "", fmt.Errorf(
				"BLOCKED: path %q matches sensitive pattern %q — access denied",
				path, pattern,
			)
		}
	}
	return abs, nil
}

// resolveSymlinks resolves the deepest existing ancestor of path, so checks
// also cover paths that do not exist yet (e.g. a write_file target).
func resolveSymlinks(path string) (string, error) {
	if resolved, err := filepath.EvalSymlinks(path); err == nil {
		return resolved, nil
	}
	parent := filepath.Dir(path)
	if parent == path {
		return path, nil
	}
	resolvedParent, err := resolveSymlinks(parent)
	if err != nil {
		return "", err
	}
	return filepath.Join(resolvedParent, filepath.Base(path)), nil
}

// Dispatch executes the named tool with the given input map.
// Security violations are returned as errors; the caller forwards them to the LLM as tool errors.
func (e *Executor) Dispatch(name string, input map[string]any) (string, error) {
	category := e.category
	if category == "" {
		// A partially constructed executor must not get the unrestricted
		// default. Only an explicit CategoryOther is allowed to use all tools.
		category = CategoryPending
	}
	if !e.toolAllowed(name) {
		if category != "" && toolAllowedForCategory(category, name) {
			tabName := "current"
			if e.tab != nil && e.tab.Name != "" {
				tabName = e.tab.Name
			}
			return "", fmt.Errorf("BLOCKED: tool %q is not enabled for the %s tab", name, tabName)
		}
		return "", categoryOutOfScopeError(category, name)
	}

	str := func(k string) string { v, _ := input[k].(string); return v }
	if e.OnToolCall != nil {
		e.OnToolCall(describeToolCall(name, str))
	}

	if cacheableTools[name] {
		key := toolCacheKey(name, input)
		if cached, ok := e.toolCache[key]; ok {
			return "[identical call already made earlier in this run — result below, unchanged]\n" + cached, nil
		}
		result, err := e.dispatchTool(name, input, str)
		if err == nil {
			e.toolCache[key] = result
		}
		return result, err
	}
	return e.dispatchTool(name, input, str)
}

// toolCacheKey builds a stable cache key from a tool name and its input.
// encoding/json marshals map keys in sorted order, so equivalent inputs
// always produce the same key regardless of key ordering.
func toolCacheKey(name string, input map[string]any) string {
	data, _ := json.Marshal(input)
	return name + ":" + string(data)
}

func (e *Executor) dispatchTool(name string, input map[string]any, str func(string) string) (string, error) {
	switch name {
	case "read_file":
		return e.readFile(str("path"))
	case "write_file":
		return e.writeFile(str("path"), str("content"))
	case "run_command":
		return e.runCommand(str("command"))
	case "list_files":
		return e.listFiles(str("path"))
	case "create_directory":
		return e.createDirectory(str("path"))
	case "search_files":
		maxResults := 20
		if v, ok := input["max_results"].(float64); ok && v > 0 {
			maxResults = int(v)
		}
		return searchHostFiles(str("query"), str("root"), str("kind"), maxResults)
	case "import_folder":
		return e.importFolder(str("path"), str("name"))
	case "web_search":
		return e.googleSearch(str("query"))
	case "fetch_page":
		return e.fetchPage(str("url"), str("query"))
	case "list_skills":
		return e.listSkills()
	case "run_skill":
		return e.runSkill(str("name"), str("query"))
	case "list_calendar_events":
		days := 7
		if v, ok := input["days"].(float64); ok && v > 0 {
			days = int(v)
		}
		return e.listCalendarEvents(days)
	case "create_calendar_event":
		return e.createCalendarEvent(str("title"), str("start"), str("end"), str("description"), str("location"), str("attendees"))
	case "update_calendar_event":
		return e.updateCalendarEvent(str("event_id"), str("title"), str("start"), str("end"), str("description"), str("location"), str("attendees"))
	default:
		return "", fmt.Errorf("unknown tool: %q", name)
	}
}

// describeToolCall renders a short human-readable line for a tool call, for
// display as the agent's "current activity" in the TUI.
func describeToolCall(name string, str func(string) string) string {
	switch name {
	case "read_file":
		return "Reading " + str("path")
	case "write_file":
		return "Writing " + str("path")
	case "run_command":
		return "Running: " + str("command")
	case "list_files":
		p := str("path")
		if p == "" {
			p = "."
		}
		return "Listing " + p
	case "create_directory":
		return "Creating directory " + str("path")
	case "search_files":
		return "Searching computer for " + str("query")
	case "import_folder":
		return "Importing folder " + str("path")
	case "web_search":
		return "Searching: " + str("query")
	case "fetch_page":
		return "Fetching " + str("url")
	case "list_skills":
		return "Listing skills"
	case "run_skill":
		return "Running skill " + str("name")
	case "list_calendar_events":
		return "Reading calendar events"
	case "create_calendar_event":
		return "Creating calendar event: " + str("title")
	case "update_calendar_event":
		return "Updating calendar event: " + str("title")
	default:
		return "Running " + name
	}
}

func (e *Executor) readFile(path string) (string, error) {
	abs, err := e.resolveSafe(path)
	if err != nil {
		return "", err
	}
	if err := e.materialize(abs); err != nil {
		return "", err
	}
	data, err := os.ReadFile(abs)
	if err != nil {
		return "", err
	}
	return string(data), nil
}

func (e *Executor) writeFile(path, content string) (string, error) {
	abs, err := e.resolveSafe(path)
	if err != nil {
		return "", err
	}
	// Preserve the base file's mode and diff baseline before overwriting a
	// placeholder with model-supplied content.
	if err := e.materialize(abs); err != nil {
		return "", err
	}
	if err := os.MkdirAll(filepath.Dir(abs), 0755); err != nil {
		return "", err
	}
	if err := os.WriteFile(abs, []byte(content), 0644); err != nil {
		return "", err
	}
	// track for file links
	rel, _ := filepath.Rel(e.workspace, abs)
	e.written = append(e.written, rel)
	return fmt.Sprintf("wrote %d bytes → %s", len(content), path), nil
}

// importFolder stages a real folder inside the sandbox and returns the
// sandbox-relative path the model should use.
func (e *Executor) importFolder(path, name string) (string, error) {
	if e.sandbox == nil {
		return "", fmt.Errorf("import_folder is only available in sandbox mode")
	}
	rel, count, err := e.sandbox.ImportFolder(path, name)
	if err != nil {
		return "", err
	}
	return fmt.Sprintf(
		"Imported %d file(s) from %s into %s. Use read_file/write_file/list_files with paths under %s (for example %s). Changes are reviewed and approved back to %s.",
		count, path, rel, rel, rel+"/...", path,
	), nil
}

// materialize copies a sandbox placeholder from the real workspace the first
// time the model touches that path. It is a no-op outside sandbox mode.
func (e *Executor) materialize(abs string) error {
	if e.sandbox == nil {
		return nil
	}
	rel, ok := e.sandbox.relPath(abs)
	if !ok {
		return nil
	}
	return e.sandbox.Materialize(rel)
}

func (e *Executor) runCommand(command string) (string, error) {
	// In sandbox mode the MXC kernel policy enforces the filesystem boundary,
	// so the in-process deny-list (which blocks safe-but-destructive-looking
	// commands) is unnecessary. Inside the sandbox the model gets yolo mode.
	if e.sandbox != nil {
		if err := e.sandbox.MaterializeAll(); err != nil {
			return "", fmt.Errorf("sandbox materialize: %w", err)
		}
		return runMXC(e.sandbox.Dir, command)
	}

	lower := strings.ToLower(command)
	for _, blocked := range dangerousCmds {
		if strings.Contains(lower, strings.ToLower(blocked)) {
			return "", fmt.Errorf(
				"BLOCKED: command contains dangerous pattern %q — denied",
				blocked,
			)
		}
	}
	if err := e.checkCmdPaths(command); err != nil {
		return "", err
	}

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	cmd := exec.CommandContext(ctx, "sh", "-c", command)
	cmd.Dir = e.workspace
	out, err := cmd.CombinedOutput()
	output := strings.TrimRight(string(out), "\n")
	if err != nil {
		msg := "command failed: " + err.Error()
		if output != "" {
			msg = output + "\n" + msg
		}
		return msg, err
	}
	if output == "" {
		return "(no output)", nil
	}
	return output, nil
}

func (e *Executor) listFiles(path string) (string, error) {
	dir := e.workspace
	if path != "" && path != "." {
		abs, err := e.resolveSafe(path)
		if err != nil {
			return "", err
		}
		dir = abs
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return "", err
	}
	if len(entries) == 0 {
		return "(empty directory)", nil
	}
	var lines []string
	for _, entry := range entries {
		prefix := "  "
		if entry.IsDir() {
			prefix = "d "
		}
		lines = append(lines, prefix+entry.Name())
	}
	return strings.Join(lines, "\n"), nil
}

func (e *Executor) createDirectory(path string) (string, error) {
	abs, err := e.resolveSafe(path)
	if err != nil {
		return "", err
	}
	if err := os.MkdirAll(abs, 0755); err != nil {
		return "", err
	}
	return "created: " + path, nil
}

// googleSearch constructs a Google search URL, scrapes the results page via the
// local-search server, and returns titles/URLs/snippets for the top results.
func (e *Executor) googleSearch(query string) (string, error) {
	if query == "" {
		return "", fmt.Errorf("query is required")
	}

	reqURL := "http://localhost:8000/search/web?format=llm&q=" + url.QueryEscape(query)
	req, err := http.NewRequest("GET", reqURL, nil)
	if err != nil {
		return "", err
	}

	client := &http.Client{Timeout: 15 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return "", fmt.Errorf("local-search server not reachable (run ./start.sh in ~/Developer/local-search): %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		return "", fmt.Errorf("web_search: status %d", resp.StatusCode)
	}

	var buf strings.Builder
	tmp := make([]byte, 4096)
	for {
		n, readErr := resp.Body.Read(tmp)
		if n > 0 {
			buf.Write(tmp[:n])
		}
		if readErr != nil {
			break
		}
	}
	return strings.TrimSpace(buf.String()), nil
}

// fetchPage asks the local-search server to fetch a URL and return relevant
// chunks. query is optional — if empty, the first few chunks are returned.
func (e *Executor) fetchPage(pageURL, query string) (string, error) {
	if pageURL == "" {
		return "", fmt.Errorf("url is required")
	}

	reqURL := "http://localhost:8000/fetch?format=llm&limit=5&url=" + url.QueryEscape(pageURL)
	if query != "" {
		reqURL += "&q=" + url.QueryEscape(query)
	}

	req, err := http.NewRequest("GET", reqURL, nil)
	if err != nil {
		return "", err
	}

	client := &http.Client{Timeout: 20 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return "", fmt.Errorf("local-search server not reachable (run ./start.sh in ~/Developer/local-search): %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		return "", fmt.Errorf("fetch_page: status %d", resp.StatusCode)
	}

	var buf strings.Builder
	tmp := make([]byte, 4096)
	for {
		n, readErr := resp.Body.Read(tmp)
		if n > 0 {
			buf.Write(tmp[:n])
		}
		if readErr != nil {
			break
		}
	}
	return strings.TrimSpace(buf.String()), nil
}

// checkCmdPaths is a best-effort scan that blocks absolute paths outside workspace in commands.
func (e *Executor) checkCmdPaths(command string) error {
	for _, token := range strings.Fields(command) {
		token = strings.Trim(token, `"'`)
		if !strings.HasPrefix(token, "/") {
			continue
		}
		clean := filepath.Clean(token)
		wsPrefix := e.workspace + string(filepath.Separator)
		if clean == e.workspace || strings.HasPrefix(clean, wsPrefix) {
			continue
		}
		return fmt.Errorf(
			"BLOCKED: command references path outside workspace: %q — denied",
			token,
		)
	}
	return nil
}
