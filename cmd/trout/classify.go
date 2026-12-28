package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

const classifySystemPrompt = `You route tasks for a personal assistant.

Classify the task into exactly one category:
- "email": replying to, triaging, or handling an email.
- "coding": writing, modifying, debugging, running, or explaining code in a project.
- "calendar": scheduling, meetings, events, reminders, or a calendar overview.
- "other": anything else.

For a coding task:
- Put an absolute directory path in "project_path" only when the task explicitly gives one.
- Otherwise put the project or folder name in "project_name" (for example "qwen-metal-rs"). trout will search the user's home directory for it.
- If the task names a web page for the project (for example its GitHub repository), put that URL in "project_url".
For every other category, leave all three fields empty.

Reply with JSON only, no prose and no code fence:
{"category":"email|coding|calendar|other","project_path":"","project_name":"","project_url":""}`

type taskClassification struct {
	Category    string `json:"category"`
	ProjectPath string `json:"project_path"`
	ProjectName string `json:"project_name"`
	ProjectURL  string `json:"project_url"`
}

// classifiedTask is a validated classifier result.
type classifiedTask struct {
	Category Category
	Path     string
	Name     string
	URL      string
}

// classifyTask asks the configured model to route a newly created task.
func classifyTask(cfg *Config, task *Task) (classifiedTask, error) {
	desc := task.Description
	if len(desc) > 6000 {
		desc = desc[:6000] + "\n...(truncated)"
	}
	user := fmt.Sprintf("Title: %s\n\nDescription:\n%s", task.Title, desc)
	raw, err := callLLMText(cfg, classifySystemPrompt, []llmMessage{{Role: "user", Content: user}})
	if err != nil {
		return classifiedTask{Category: CategoryOther}, err
	}

	result, err := parseClassification(raw)
	if err != nil {
		return classifiedTask{Category: CategoryOther}, err
	}
	result.Path = resolveClassifiedProject(result)
	result.URL = normalizeProjectURL(result.URL)
	return result, nil
}

// parseClassification extracts the classifier's JSON object.
func parseClassification(raw string) (classifiedTask, error) {
	start := strings.Index(raw, "{")
	end := strings.LastIndex(raw, "}")
	if start == -1 || end < start {
		return classifiedTask{Category: CategoryOther}, fmt.Errorf("classifier returned no JSON")
	}
	var result taskClassification
	if err := json.Unmarshal([]byte(raw[start:end+1]), &result); err != nil {
		return classifiedTask{Category: CategoryOther}, fmt.Errorf("classifier JSON: %w", err)
	}

	category := CategoryOther
	switch strings.ToLower(strings.TrimSpace(result.Category)) {
	case "email":
		category = CategoryEmail
	case "coding":
		category = CategoryCoding
	case "calendar":
		category = CategoryCalendar
	}
	projectURL := ""
	if category == CategoryCoding {
		projectURL = classifyProjectURL(result)
	}
	return classifiedTask{
		Category: category,
		Path:     strings.TrimSpace(result.ProjectPath),
		Name:     strings.TrimSpace(result.ProjectName),
		URL:      projectURL,
	}, nil
}

// classifyProjectURL prefers an explicit project_url, then falls back to a URL
// the model put in the path/name fields (for example a GitHub repository).
func classifyProjectURL(result taskClassification) string {
	for _, candidate := range []string{result.ProjectURL, result.ProjectPath, result.ProjectName} {
		if link := normalizeProjectURL(candidate); link != "" {
			return link
		}
		if link := firstLink(candidate); link != "" {
			return link
		}
	}
	return ""
}

func resolveClassifiedProject(result classifiedTask) string {
	if result.Category != CategoryCoding {
		return ""
	}
	if p := normalizeClassifiedProjectPath(result.Path); p != "" {
		return p
	}
	name := result.Name
	if name == "" {
		name = result.Path
	}
	if name == "" {
		return ""
	}
	if p := normalizeClassifiedProjectPath(name); p != "" {
		return p
	}
	return findProjectDirectory(name)
}

// findProjectDirectory locates a directory by name using Spotlight first and
// a bounded filesystem walk as fallback. Exact basename matches win, then the
// shortest path.
func findProjectDirectory(name string) string {
	name = strings.TrimSpace(name)
	if name == "" || strings.ContainsAny(name, `/\`) {
		return ""
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	results, _, ok := spotlightSearch(home, name, "dir", 50)
	if !ok || len(results) == 0 {
		// Spotlight may not index a project directory. Search the usual
		// project roots first so we don't spend the whole timeout walking
		// the entire home directory.
		for _, root := range projectSearchRoots(home) {
			found, _ := walkHostSearch(root, name, "dir", 50)
			results = append(results, found...)
			for _, r := range found {
				if strings.EqualFold(filepath.Base(r.Path), name) && existingDir(r.Path) {
					return r.Path
				}
			}
		}
	}

	best := ""
	for _, r := range results {
		if !r.IsDir || !strings.EqualFold(filepath.Base(r.Path), name) || !existingDir(r.Path) {
			continue
		}
		if best == "" || len(r.Path) < len(best) {
			best = r.Path
		}
	}
	if best != "" {
		return best
	}
	for _, r := range results {
		if r.IsDir && existingDir(r.Path) && (best == "" || len(r.Path) < len(best)) {
			best = r.Path
		}
	}
	return best
}

func existingDir(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.IsDir()
}

func projectSearchRoots(home string) []string {
	candidates := []string{
		filepath.Join(home, "Developer"),
		filepath.Join(home, "Projects"),
		filepath.Join(home, "projects"),
		filepath.Join(home, "src"),
		filepath.Join(home, "code"),
		filepath.Join(home, "Documents"),
		filepath.Join(home, "Desktop"),
		filepath.Join(home, "Downloads"),
		home,
	}
	var roots []string
	seen := map[string]bool{}
	for _, p := range candidates {
		if seen[p] {
			continue
		}
		seen[p] = true
		if info, err := os.Stat(p); err == nil && info.IsDir() {
			roots = append(roots, p)
		}
	}
	return roots
}

// normalizeClassifiedProjectPath only accepts an existing directory the
// import/search tools are allowed to read.
func normalizeClassifiedProjectPath(path string) string {
	path = strings.TrimSpace(path)
	if path == "" {
		return ""
	}
	if path == "~" || strings.HasPrefix(path, "~/") {
		home, err := os.UserHomeDir()
		if err != nil {
			return ""
		}
		path = filepath.Join(home, strings.TrimPrefix(path, "~/"))
	}
	abs, err := normalizeImportFolder(path)
	if err != nil {
		return ""
	}
	return abs
}
