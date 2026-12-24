package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"

	"gopkg.in/yaml.v3"
)

// skill is a reusable procedure loaded from a Quarto-style .qmd file: YAML
// frontmatter, optional markdown prose, and optional fenced {sh}/{bash}
// chunks. Chunks execute in the task workspace; prose is handed back to the
// model, together with the chunk output when a skill has both.
type skill struct {
	Name        string
	Description string
	Triggers    []string
	Body        string
	Chunks      []skillChunk
	Path        string
}

type skillChunk struct {
	Lang   string
	Source string
}

type skillFrontmatter struct {
	Name        string   `yaml:"name"`
	Description string   `yaml:"description"`
	Triggers    []string `yaml:"triggers"`
}

// skillsDir is a var so tests can point it at a temp directory.
var skillsDir = func() string { return dataPath("skills") }

// parseSkill parses a .qmd skill file's contents.
func parseSkill(data string) (*skill, error) {
	data = strings.TrimPrefix(data, "\ufeff") // tolerate a BOM
	rest := strings.TrimLeft(data, "\r\n")
	firstLine, after, _ := strings.Cut(rest, "\n")
	if strings.TrimSpace(firstLine) != "---" {
		return nil, fmt.Errorf("missing YAML frontmatter — a .qmd skill must start with a `---` block")
	}

	yamlText, bodyText, ok := splitFrontmatter(after)
	if !ok {
		return nil, fmt.Errorf("frontmatter is never closed — expected a line with just `---`")
	}

	var fm skillFrontmatter
	if err := yaml.Unmarshal([]byte(yamlText), &fm); err != nil {
		return nil, fmt.Errorf("frontmatter: %w", err)
	}
	fm.Name = strings.TrimSpace(fm.Name)
	fm.Description = strings.TrimSpace(fm.Description)
	if fm.Name == "" {
		return nil, fmt.Errorf("frontmatter is missing `name`")
	}

	body, chunks := splitSkillChunks(bodyText)
	return &skill{
		Name:        fm.Name,
		Description: fm.Description,
		Triggers:    fm.Triggers,
		Body:        body,
		Chunks:      chunks,
	}, nil
}

// splitFrontmatter splits the text after the opening `---` into the YAML
// block and the body that follows the closing `---` line.
func splitFrontmatter(s string) (yamlText, body string, ok bool) {
	offset := 0
	for _, line := range strings.SplitAfter(s, "\n") {
		if strings.TrimSpace(strings.TrimRight(line, "\r\n")) == "---" {
			return s[:offset], s[offset+len(line):], true
		}
		offset += len(line)
	}
	return "", "", false
}

// splitSkillChunks separates prose from executable fenced chunks. Only
// Quarto-style ```{sh} / ```{bash} fences are executable; a plain ```sh
// fence stays in the prose so a skill can document its own syntax.
func splitSkillChunks(body string) (string, []skillChunk) {
	var prose strings.Builder
	var chunks []skillChunk
	lines := strings.Split(body, "\n")

	for i := 0; i < len(lines); i++ {
		lang, executable := skillFenceLang(lines[i])
		if !executable {
			prose.WriteString(lines[i])
			prose.WriteString("\n")
			continue
		}

		var source []string
		i++
		for ; i < len(lines); i++ {
			if strings.TrimSpace(lines[i]) == "```" {
				break
			}
			source = append(source, lines[i])
		}
		chunks = append(chunks, skillChunk{
			Lang:   lang,
			Source: strings.TrimRight(strings.Join(source, "\n"), "\n"),
		})
	}
	return strings.TrimSpace(prose.String()), chunks
}

func skillFenceLang(line string) (string, bool) {
	trimmed := strings.TrimSpace(line)
	if !strings.HasPrefix(trimmed, "```") {
		return "", false
	}
	info := strings.TrimSpace(strings.TrimPrefix(trimmed, "```"))
	switch {
	case strings.HasPrefix(info, "{sh}"):
		return "sh", true
	case strings.HasPrefix(info, "{bash}"):
		return "bash", true
	}
	return "", false
}

// loadSkills loads every .qmd skill from skillsDir(), creating the directory
// and installing bundled examples the first time it is used.
func loadSkills() ([]skill, []error) {
	dir := skillsDir()
	ensureDefaultSkills(dir)
	return loadSkillsFromDir(dir)
}

func loadSkillsFromDir(dir string) ([]skill, []error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		if os.IsNotExist(err) {
			return nil, nil
		}
		return nil, []error{err}
	}

	var skills []skill
	var errs []error
	seen := map[string]string{}
	for _, entry := range entries {
		if entry.IsDir() || !strings.EqualFold(filepath.Ext(entry.Name()), ".qmd") {
			continue
		}
		path := filepath.Join(dir, entry.Name())
		data, err := os.ReadFile(path)
		if err != nil {
			errs = append(errs, fmt.Errorf("%s: %w", entry.Name(), err))
			continue
		}
		s, err := parseSkill(string(data))
		if err != nil {
			errs = append(errs, fmt.Errorf("%s: %w", entry.Name(), err))
			continue
		}
		key := strings.ToLower(s.Name)
		if prev, ok := seen[key]; ok {
			errs = append(errs, fmt.Errorf("%s: duplicate skill name %q (already defined by %s)", entry.Name(), s.Name, prev))
			continue
		}
		s.Path = path
		seen[key] = entry.Name()
		skills = append(skills, *s)
	}
	sort.Slice(skills, func(i, j int) bool { return skills[i].Name < skills[j].Name })
	return skills, errs
}

// ensureDefaultSkills creates the skills directory and a few example skills
// on first use. Existing files are never overwritten. The mutex serialises
// concurrent task goroutines that could otherwise race the first install.
func ensureDefaultSkills(dir string) {
	defaultSkillsMu.Lock()
	defer defaultSkillsMu.Unlock()

	if _, err := os.Stat(dir); !os.IsNotExist(err) {
		return
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		return
	}
	for _, s := range defaultSkills() {
		path := filepath.Join(dir, s.Name+".qmd")
		if _, err := os.Stat(path); err == nil {
			continue
		}
		if data, err := renderSkill(&s); err == nil {
			_ = atomicWriteFile(path, []byte(data), 0600)
		}
	}
}

var defaultSkillsMu sync.Mutex

func defaultSkills() []skill {
	return []skill{
		{
			Name:        "explore",
			Description: "Show the workspace file tree, excluding build and cache directories",
			Triggers:    []string{"explore", "structure", "list files", "tree", "project layout"},
			Chunks: []skillChunk{{
				Lang: "sh",
				// {query} arrives already shell-quoted; ${D:-.} falls back to
				// the workspace root when the caller omits it.
				Source: `D={query}; find "${D:-.}" -not -path '*/.git/*' -not -path '*/node_modules/*' -not -path '*/__pycache__/*' -not -path '*/.task-agent-cache/*' | sort | head -80`,
			}},
		},
		{
			Name:        "ripgrep",
			Description: "Search file contents with ripgrep, falling back to grep",
			Triggers:    []string{"grep", "rg", "search code", "find in files"},
			Chunks: []skillChunk{{
				Lang: "sh",
				Source: `Q={query}; if command -v rg >/dev/null 2>&1; then ` +
					`rg --color never --max-count 5 --heading -- "$Q"; else ` +
					`grep -RIn --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=__pycache__ -- "$Q" . | head -50; fi`,
			}},
		},
		{
			Name:        "recent_commits",
			Description: "Show recent git commits and summarize what changed",
			Triggers:    []string{"recent commits", "git log", "git history", "what changed"},
			Body:        "The commit log above is from this workspace's git history. Summarize the overall themes of recent work in a few sentences.",
			Chunks: []skillChunk{{
				Lang: "sh",
				// Empty queries must not become a bare '' revision; ${Q:+...}
				// only adds the pathspec when it is non-empty.
				Source: `if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then echo "not a git repository"; exit 0; fi; Q={query}; git log --oneline -n 20 ${Q:+-- "$Q"}`,
			}},
		},
		{
			Name:        "explain_diff",
			Description: "Show the current git diff and explain the changes",
			Triggers:    []string{"explain diff", "review changes", "diff"},
			Body:        "Explain the diff above clearly: what changed, why it matters, and any risks. If the diff is empty, say so.",
			Chunks: []skillChunk{{
				Lang:   "sh",
				Source: `if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then echo "not a git repository"; exit 0; fi; Q={query}; git diff --stat; git diff ${Q:+-- "$Q"} | head -300`,
			}},
		},
	}
}

// renderSkill writes a skill back out in .qmd form.
func renderSkill(s *skill) (string, error) {
	yamlText, err := yaml.Marshal(skillFrontmatter{
		Name:        s.Name,
		Description: s.Description,
		Triggers:    s.Triggers,
	})
	if err != nil {
		return "", err
	}

	var b strings.Builder
	b.WriteString("---\n")
	b.WriteString(strings.TrimRight(string(yamlText), "\n"))
	b.WriteString("\n---\n\n")
	if body := strings.TrimSpace(s.Body); body != "" {
		b.WriteString(body)
		b.WriteString("\n\n")
	}
	for _, chunk := range s.Chunks {
		fmt.Fprintf(&b, "```{%s}\n%s\n```\n\n", chunk.Lang, strings.TrimRight(chunk.Source, "\n"))
	}
	return strings.TrimRight(b.String(), "\n") + "\n", nil
}

// resolveSkillChunk substitutes {query} as one POSIX shell-quoted word, so a
// query containing quotes, semicolons, or backticks cannot inject commands.
func resolveSkillChunk(source, query string) string {
	return strings.ReplaceAll(source, "{query}", shellQuote(query))
}

// expandSkillPrompt substitutes the raw query into a prompt-only skill body.
func expandSkillPrompt(body, query string) string {
	return strings.ReplaceAll(strings.ReplaceAll(body, "{input}", query), "{query}", query)
}

// installedSkills lazily loads the skill directory once per executor/run.
func (e *Executor) installedSkills() ([]skill, []error) {
	if !e.skillsLoaded {
		e.skills, e.skillErrs = loadSkills()
		e.skillsLoaded = true
	}
	return e.skills, e.skillErrs
}

// promptSkills returns the skills to advertise to the model, or nil when the
// current category is not allowed to run them.
func (e *Executor) promptSkills() []skill {
	if !toolAllowedForCategory(e.category, "run_skill") {
		return nil
	}
	skills, _ := e.installedSkills()
	return skills
}

func (e *Executor) listSkills() (string, error) {
	skills, errs := e.installedSkills()

	var b strings.Builder
	fmt.Fprintf(&b, "Installed skills (%d) in %s:\n", len(skills), skillsDir())
	if len(skills) == 0 {
		b.WriteString("- (none — add a .qmd file to the skills directory and call list_skills again)\n")
	}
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
	if len(errs) > 0 {
		b.WriteString("\nSkill files that could not be loaded:\n")
		for _, err := range errs {
			fmt.Fprintf(&b, "- %s\n", err)
		}
	}
	return strings.TrimRight(b.String(), "\n"), nil
}

func (e *Executor) runSkill(name, query string) (string, error) {
	name = strings.TrimSpace(name)
	if name == "" {
		return "", fmt.Errorf("skill name is required")
	}

	skills, errs := e.installedSkills()
	var found *skill
	for i := range skills {
		if strings.EqualFold(skills[i].Name, name) {
			found = &skills[i]
			break
		}
	}
	if found == nil {
		names := make([]string, 0, len(skills))
		for _, s := range skills {
			names = append(names, s.Name)
		}
		if len(names) == 0 {
			return "", fmt.Errorf("unknown skill %q: no loadable skills are installed in %s%s", name, skillsDir(), skillErrorSuffix(errs))
		}
		return "", fmt.Errorf("unknown skill %q; available: %s%s", name, strings.Join(names, ", "), skillErrorSuffix(errs))
	}
	if len(found.Chunks) == 0 && strings.TrimSpace(found.Body) == "" {
		return "", fmt.Errorf("skill %q has no shell chunks and no prompt body", found.Name)
	}

	var outputs []string
	for i, chunk := range found.Chunks {
		out, err := e.runCommand(resolveSkillChunk(chunk.Source, query))
		if err != nil {
			return "", fmt.Errorf("skill %q chunk %d failed: %s", found.Name, i+1, out)
		}
		outputs = append(outputs, out)
	}

	var parts []string
	if body := strings.TrimSpace(found.Body); body != "" {
		parts = append(parts, expandSkillPrompt(body, query))
	}
	if len(outputs) > 0 {
		parts = append(parts, strings.Join(outputs, "\n\n"))
	}
	return strings.Join(parts, "\n\n"), nil
}

func skillErrorSuffix(errs []error) string {
	if len(errs) == 0 {
		return ""
	}
	return fmt.Sprintf(" (skill files with errors: %s)", errors.Join(errs...))
}
