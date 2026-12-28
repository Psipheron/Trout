package main

import (
	"strings"
	"testing"
	"time"

	"github.com/charmbracelet/lipgloss"
	"github.com/charmbracelet/x/ansi"
)

func TestHyperlinkWrapsTextInOSC8(t *testing.T) {
	got := hyperlink("https://example.com/docs", "docs")
	want := "\x1b]8;;https://example.com/docs\x1b\\docs\x1b]8;;\x1b\\"
	if got != want {
		t.Fatalf("hyperlink = %q, want %q", got, want)
	}
	if got := hyperlink("", "docs"); got != "docs" {
		t.Fatalf("empty URI = %q, want plain text", got)
	}
}

func TestFileHyperlinkEscapesPath(t *testing.T) {
	got := hyperlink(fileURI("/tmp/my project"), "↗ my project")
	want := "\x1b]8;;file:///tmp/my%20project\x1b\\↗ my project\x1b]8;;\x1b\\"
	if got != want {
		t.Fatalf("file hyperlink = %q, want %q", got, want)
	}
}

func TestLinkifyHyperlinks(t *testing.T) {
	tests := []struct {
		name string
		in   string
		uri  string
		text string
		rest string
	}{
		{
			name: "bare url",
			in:   "see https://example.com/docs for details",
			uri:  "https://example.com/docs",
			text: "https://example.com/docs",
			rest: "for details",
		},
		{
			name: "sentence punctuation stays outside",
			in:   "docs: https://example.com/docs).",
			uri:  "https://example.com/docs",
			text: "https://example.com/docs",
			rest: ").",
		},
		{
			name: "www gets https scheme",
			in:   "visit www.example.com",
			uri:  "https://www.example.com",
			text: "www.example.com",
			rest: "",
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got := linkifyHyperlinks(tt.in)
			wantLink := "\x1b]8;;" + tt.uri + "\x1b\\" + tt.text + "\x1b]8;;\x1b\\"
			if !strings.Contains(got, wantLink) {
				t.Fatalf("linkifyHyperlinks(%q) = %q, missing %q", tt.in, got, wantLink)
			}
			if tt.rest != "" && !strings.Contains(got, tt.rest) {
				t.Fatalf("linkifyHyperlinks(%q) = %q, missing trailing %q", tt.in, got, tt.rest)
			}
		})
	}
}

func TestLinkifyHyperlinksLeavesANSIAlone(t *testing.T) {
	in := "\x1b[31mhttps://example.com\x1b[0m"
	got := linkifyHyperlinks(in)
	want := "\x1b[31m\x1b]8;;https://example.com\x1b\\https://example.com\x1b]8;;\x1b\\\x1b[0m"
	if got != want {
		t.Fatalf("linkifyHyperlinks = %q, want %q", got, want)
	}
}

func TestLinkifyHyperlinksDoesNotNestExistingLinks(t *testing.T) {
	in := "\x1b]8;;https://example.com\x1b\\docs\x1b]8;;\x1b\\ and https://other.example"
	if got := linkifyHyperlinks(in); got != in {
		t.Fatalf("linkifyHyperlinks = %q, want existing link untouched", got)
	}
}

func TestShortenLongURLsUsesClickableLabels(t *testing.T) {
	url := "https://us06web.zoom.us/j/89589435682?pwd=l2yKK0aHkTL8y5blTef56wo7u1E"
	shortened, links := shortenLongURLs("Join here: "+url+" now.", 35)
	if strings.Contains(shortened, "https://") {
		t.Fatalf("long URL was not shortened: %q", shortened)
	}
	if len(links) != 1 {
		t.Fatalf("links = %v, want one", links)
	}
	var label, target string
	for l, u := range links {
		label, target = l, u
	}
	if target != url {
		t.Fatalf("target = %q, want %q", target, url)
	}
	expanded := expandLinkLabels("See "+label+".", links)
	want := "\x1b]8;;" + url + "\x1b\\" + label + "\x1b]8;;\x1b\\"
	if !strings.Contains(expanded, want) {
		t.Fatalf("expanded = %q, missing %q", expanded, want)
	}
}

func TestRenderCommentKeepsLongZoomURLClickable(t *testing.T) {
	url := "https://us06web.zoom.us/j/89589435682?pwd=l2yKK0aHkTL8y5blTef56wo7u1E"
	c := Comment{
		Author:    "agent",
		Body:      "Join here: " + url + " now.",
		CreatedAt: time.Now(),
	}
	out := renderComment(c, 80)

	if !strings.Contains(out, "\x1b]8;;"+url+"\x1b\\") {
		t.Fatalf("comment missing full URL target:\n%q", out)
	}
	visible := ansi.Strip(out)
	if strings.Contains(visible, "https://us06web.zoom.us") {
		t.Fatalf("long URL leaked into visible text instead of a label:\n%q", visible)
	}
	if !strings.Contains(visible, "[us06web=zoom=us") {
		t.Fatalf("comment missing link label:\n%q", visible)
	}
	for _, line := range strings.Split(out, "\n") {
		if lipgloss.Width(line) > 80 {
			t.Fatalf("comment line is %d cells, want <= 80: %q", lipgloss.Width(line), line)
		}
	}
}

func TestShortenLongURLsSkipsCode(t *testing.T) {
	url := "https://us06web.zoom.us/j/89589435682?pwd=l2yKK0aHkTL8y5blTef56wo7u1E"
	body := "```\n" + url + "\n```\n`" + url + "`"
	shortened, links := shortenLongURLs(body, 35)
	if shortened != body || len(links) != 0 {
		t.Fatalf("code was rewritten: %q / %v", shortened, links)
	}
}

func TestShortenLongURLsHandlesMarkdownLinks(t *testing.T) {
	url := "https://us06web.zoom.us/j/89589435682?pwd=l2yKK0aHkTL8y5blTef56wo7u1E"
	shortened, links := shortenLongURLs("[Join]("+url+")", 35)
	if strings.Contains(shortened, url) {
		t.Fatalf("Markdown link URL was not shortened: %q", shortened)
	}
	if len(links) != 1 || !strings.Contains(shortened, "Join [") {
		t.Fatalf("shortened = %q links = %v", shortened, links)
	}
}

func TestShortenLongURLsLeavesShortURLs(t *testing.T) {
	body := "See https://example.com for details."
	shortened, links := shortenLongURLs(body, 35)
	if shortened != body || len(links) != 0 {
		t.Fatalf("short URL rewritten: %q / %v", shortened, links)
	}
}

func TestRenderCommentLinkifiesAgentOutput(t *testing.T) {
	c := Comment{
		Author:    "agent",
		Body:      "Results are at https://example.com/results",
		CreatedAt: time.Now(),
	}
	out := renderComment(c, 80)
	want := "\x1b]8;;https://example.com/results\x1b\\https://example.com/results\x1b]8;;\x1b\\"
	if !strings.Contains(out, want) {
		t.Fatalf("agent comment missing clickable URL:\n%q", out)
	}
}

func TestTaskHeaderShowsProjectHyperlink(t *testing.T) {
	task := &Task{
		ID:          "1",
		Title:       "Fix the parser",
		Status:      StatusTodo,
		Category:    CategoryCoding,
		ProjectPath: "/Users/henry/Developer/marlin",
		CreatedAt:   time.Now(),
	}
	m := newDetailModel(&Store{}, task, 120, 40)
	header := m.taskHeader()

	if !strings.Contains(header, "project:") {
		t.Fatalf("task header missing project label:\n%q", header)
	}
	want := "\x1b]8;;file:///Users/henry/Developer/marlin\x1b\\"
	if !strings.Contains(header, want) {
		t.Fatalf("task header missing file hyperlink %q:\n%q", want, header)
	}
}

func TestTaskHeaderShowsClassifierURLHyperlink(t *testing.T) {
	task := &Task{
		ID:         "1",
		Title:      "Fix the parser",
		Status:     StatusTodo,
		Category:   CategoryCoding,
		ProjectURL: "https://github.com/Psipheron/Trout",
		CreatedAt:  time.Now(),
	}
	m := newDetailModel(&Store{}, task, 120, 40)
	header := m.taskHeader()

	if !strings.Contains(header, "link:") {
		t.Fatalf("task header missing link label:\n%q", header)
	}
	want := "\x1b]8;;https://github.com/Psipheron/Trout\x1b\\"
	if !strings.Contains(header, want) {
		t.Fatalf("task header missing URL hyperlink %q:\n%q", want, header)
	}
}

func TestProjectLinksFitHeaderWidth(t *testing.T) {
	task := &Task{
		ID:          "1",
		Title:       "Fix the parser",
		Status:      StatusTodo,
		Category:    CategoryCoding,
		ProjectPath: "/Users/henry/Developer/a-very-long-project-directory-name",
		ProjectURL:  "https://github.com/example/a-very-long-project-directory-name",
		CreatedAt:   time.Now(),
	}
	m := newDetailModel(&Store{}, task, 40, 24)
	header := m.taskHeader()
	for _, line := range strings.Split(header, "\n") {
		if w := lipgloss.Width(line); w > screenWidth(40)-4 {
			t.Fatalf("header line %q is %d cells, want <= %d", line, w, screenWidth(40)-4)
		}
	}
}

func TestConductorCreateTaskStoresProjectLink(t *testing.T) {
	withTempStore(t)
	store, err := loadStore()
	if err != nil {
		t.Fatal(err)
	}
	tools := newConductorTools(defaultConfig(), store)

	_, err = tools.dispatch("create_task", map[string]any{
		"title":        "Fix auth redirect",
		"description":  "The login callback loses the return path.",
		"category":     "coding",
		"project_path": "/tmp/project",
		"project_url":  "https://github.com/example/repo",
	})
	if err != nil {
		t.Fatalf("create_task: %v", err)
	}

	fresh, err := loadStore()
	if err != nil {
		t.Fatal(err)
	}
	if len(fresh.Tasks) != 1 {
		t.Fatalf("tasks = %d, want 1", len(fresh.Tasks))
	}
	task := fresh.Tasks[0]
	if task.ProjectPath != "/tmp/project" || task.ProjectURL != "https://github.com/example/repo" {
		t.Fatalf("project = %q / %q, want path and URL", task.ProjectPath, task.ProjectURL)
	}
}

func TestConductorCreateTaskTreatsURLPathAsLink(t *testing.T) {
	withTempStore(t)
	store, err := loadStore()
	if err != nil {
		t.Fatal(err)
	}
	tools := newConductorTools(defaultConfig(), store)

	_, err = tools.dispatch("create_task", map[string]any{
		"title":        "Fix auth redirect",
		"description":  "The login callback loses the return path.",
		"category":     "coding",
		"project_path": "https://github.com/example/repo",
	})
	if err != nil {
		t.Fatalf("create_task: %v", err)
	}

	fresh, err := loadStore()
	if err != nil {
		t.Fatal(err)
	}
	task := fresh.Tasks[0]
	if task.ProjectPath != "" || task.ProjectURL != "https://github.com/example/repo" {
		t.Fatalf("project = %q / %q, want URL with no path", task.ProjectPath, task.ProjectURL)
	}
}

func TestDetailViewWithProjectLinksFitsTerminal(t *testing.T) {
	task := &Task{
		ID:          "1",
		Title:       "Fix the parser",
		Status:      StatusTodo,
		Category:    CategoryCoding,
		ProjectPath: "/Users/henry/Developer/a-very-long-project-directory-name",
		ProjectURL:  "https://github.com/example/a-very-long-project-directory-name",
		Description: "The parser drops trailing commas.",
		Comments: []Comment{{
			Author: "agent", Body: "See https://example.com/docs for the grammar.", CreatedAt: time.Now(),
		}},
		CreatedAt: time.Now(),
	}
	for _, width := range []int{40, 80, 120} {
		m := newDetailModel(&Store{}, task, width, 24)
		out := m.View()
		lines := strings.Split(out, "\n")
		if len(lines) > 24 {
			t.Fatalf("width %d: rendered %d lines, want <= 24", width, len(lines))
		}
		for i, line := range lines {
			if w := lipgloss.Width(line); w > width {
				t.Fatalf("width %d: line %d is %d cells: %q", width, i, w, line)
			}
		}
	}
}
