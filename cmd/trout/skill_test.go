package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// withTempSkills points skillsDir at a temp directory for the duration of a
// test. The directory is not created unless the test asks for it, which lets
// tests exercise the first-run default install.
func withTempSkills(t *testing.T) string {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "skills")
	orig := skillsDir
	skillsDir = func() string { return dir }
	t.Cleanup(func() { skillsDir = orig })
	return dir
}

func writeSkillFile(t *testing.T, dir, name, content string) string {
	t.Helper()
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, name)
	if err := os.WriteFile(path, []byte(content), 0600); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestParseSkillShellChunks(t *testing.T) {
	src := `---
name: gh_issues
description: List open GitHub issues
triggers: [issues, github, gh]
---

List the open issues, then summarize them by priority.

` + "```{sh}\ngh issue list --limit 20\n```\n"
	s, err := parseSkill(src)
	if err != nil {
		t.Fatalf("parseSkill: %v", err)
	}
	if s.Name != "gh_issues" || s.Description != "List open GitHub issues" {
		t.Fatalf("unexpected metadata: %+v", s)
	}
	if len(s.Triggers) != 3 || s.Triggers[0] != "issues" {
		t.Fatalf("triggers = %v", s.Triggers)
	}
	if !strings.Contains(s.Body, "List the open issues") {
		t.Fatalf("body = %q", s.Body)
	}
	if len(s.Chunks) != 1 || s.Chunks[0].Lang != "sh" {
		t.Fatalf("chunks = %+v", s.Chunks)
	}
	if s.Chunks[0].Source != "gh issue list --limit 20" {
		t.Fatalf("chunk source = %q", s.Chunks[0].Source)
	}
}

func TestParseSkillPromptOnlyKeepsPlainFences(t *testing.T) {
	src := `---
name: explain
description: Explain something
---

Explain this: {input}

` + "```sh\necho this is documentation, not a chunk\n```\n"
	s, err := parseSkill(src)
	if err != nil {
		t.Fatalf("parseSkill: %v", err)
	}
	if len(s.Chunks) != 0 {
		t.Fatalf("plain fence should stay in prose, got chunks %+v", s.Chunks)
	}
	if !strings.Contains(s.Body, "```sh") || !strings.Contains(s.Body, "{input}") {
		t.Fatalf("body = %q", s.Body)
	}
}

func TestParseSkillMultipleChunksInOrder(t *testing.T) {
	src := `---
name: two_step
description: two shell steps
---

` + "```{sh}\necho one\n```\n\n```{bash}\necho two\n```\n"
	s, err := parseSkill(src)
	if err != nil {
		t.Fatalf("parseSkill: %v", err)
	}
	if len(s.Chunks) != 2 {
		t.Fatalf("chunks = %+v", s.Chunks)
	}
	if s.Chunks[0].Source != "echo one" || s.Chunks[1].Source != "echo two" {
		t.Fatalf("chunks = %+v", s.Chunks)
	}
	if s.Chunks[1].Lang != "bash" {
		t.Fatalf("second chunk lang = %q", s.Chunks[1].Lang)
	}
}

func TestParseSkillErrors(t *testing.T) {
	cases := map[string]string{
		"missing frontmatter":  "no frontmatter here\n",
		"unclosed frontmatter": "---\nname: x\n",
		"missing name":         "---\ndescription: x\n---\nbody\n",
		"bad yaml":             "---\nname: [unterminated\n---\nbody\n",
	}
	for name, src := range cases {
		if _, err := parseSkill(src); err == nil {
			t.Errorf("%s: expected an error", name)
		}
	}
}

func TestParseSkillToleratesBOMAndCRLF(t *testing.T) {
	src := "\ufeff---\r\nname: crlf\r\ndescription: line endings\r\ntriggers:\r\n  - windows\r\n---\r\n\r\nBody {input}\r\n"
	s, err := parseSkill(src)
	if err != nil {
		t.Fatalf("parseSkill: %v", err)
	}
	if s.Name != "crlf" || len(s.Triggers) != 1 || s.Triggers[0] != "windows" {
		t.Fatalf("unexpected metadata: %+v", s)
	}
	if !strings.Contains(s.Body, "Body {input}") {
		t.Fatalf("body = %q", s.Body)
	}
}

func TestLoadSkillsFromDirSkipsBadFilesAndSorts(t *testing.T) {
	dir := t.TempDir()
	writeSkillFile(t, dir, "zebra.qmd", "---\nname: zebra\ndescription: z\n---\n")
	writeSkillFile(t, dir, "alpha.qmd", "---\nname: alpha\ndescription: a\n---\n")
	writeSkillFile(t, dir, "broken.qmd", "not a skill\n")
	writeSkillFile(t, dir, "notes.md", "---\nname: ignored\n---\n")
	writeSkillFile(t, dir, "upper.QMD", "---\nname: upper\ndescription: u\n---\n")

	skills, errs := loadSkillsFromDir(dir)
	if len(skills) != 3 {
		t.Fatalf("loaded %d skills, want 3: %+v", len(skills), skills)
	}
	if skills[0].Name != "alpha" || skills[1].Name != "upper" || skills[2].Name != "zebra" {
		t.Fatalf("skills not sorted: %+v", skills)
	}
	if len(errs) != 1 || !strings.Contains(errs[0].Error(), "broken.qmd") {
		t.Fatalf("errors = %v", errs)
	}
}

func TestLoadSkillsRejectsDuplicateNames(t *testing.T) {
	dir := t.TempDir()
	writeSkillFile(t, dir, "a.qmd", "---\nname: same\ndescription: first\n---\n")
	writeSkillFile(t, dir, "b.qmd", "---\nname: same\ndescription: second\n---\n")

	skills, errs := loadSkillsFromDir(dir)
	if len(skills) != 1 {
		t.Fatalf("loaded %d skills, want 1", len(skills))
	}
	if len(errs) != 1 || !strings.Contains(errs[0].Error(), "duplicate") {
		t.Fatalf("errors = %v", errs)
	}
}

func TestEnsureDefaultSkillsInstallsOnce(t *testing.T) {
	dir := withTempSkills(t)

	skills, errs := loadSkills()
	if len(errs) != 0 {
		t.Fatalf("loadSkills errors: %v", errs)
	}
	if len(skills) != len(defaultSkills()) {
		t.Fatalf("installed %d default skills, want %d", len(skills), len(defaultSkills()))
	}

	// A user edit must survive the next load, and a custom skill must be added.
	explorePath := filepath.Join(dir, "explore.qmd")
	if err := os.WriteFile(explorePath, []byte("---\nname: explore\ndescription: custom\n---\n"), 0600); err != nil {
		t.Fatal(err)
	}
	writeSkillFile(t, dir, "custom.qmd", "---\nname: custom\ndescription: mine\n---\n")

	skills, errs = loadSkills()
	if len(errs) != 0 {
		t.Fatalf("reload errors: %v", errs)
	}
	if len(skills) != len(defaultSkills())+1 {
		t.Fatalf("reloaded %d skills, want %d", len(skills), len(defaultSkills())+1)
	}
	for _, s := range skills {
		if s.Name == "explore" && s.Description != "custom" {
			t.Fatalf("default install overwrote a user edit: %+v", s)
		}
	}
}

func TestDefaultSkillsRoundTrip(t *testing.T) {
	for _, original := range defaultSkills() {
		data, err := renderSkill(&original)
		if err != nil {
			t.Fatalf("%s: renderSkill: %v", original.Name, err)
		}
		parsed, err := parseSkill(data)
		if err != nil {
			t.Fatalf("%s: parseSkill(rendered): %v\n%s", original.Name, err, data)
		}
		if parsed.Name != original.Name || parsed.Description != original.Description {
			t.Errorf("%s: metadata changed: %+v", original.Name, parsed)
		}
		if len(parsed.Triggers) != len(original.Triggers) {
			t.Errorf("%s: triggers = %v, want %v", original.Name, parsed.Triggers, original.Triggers)
		}
		if len(parsed.Chunks) != len(original.Chunks) || len(parsed.Chunks) == 0 {
			t.Errorf("%s: chunks = %+v", original.Name, parsed.Chunks)
		}
	}
}

func TestResolveSkillChunkQuotesQuery(t *testing.T) {
	got := resolveSkillChunk("printf '%s' {query}", "a; rm -rf /")
	want := `printf '%s' 'a; rm -rf /'`
	if got != want {
		t.Fatalf("resolveSkillChunk = %q, want %q", got, want)
	}

	got = resolveSkillChunk("echo {query}", "it's")
	want = `echo 'it'\''s'`
	if got != want {
		t.Fatalf("resolveSkillChunk = %q, want %q", got, want)
	}
}

func TestRunSkillShellChunkDoesNotAllowInjection(t *testing.T) {
	dir := withTempSkills(t)
	writeSkillFile(t, dir, "echo_query.qmd", "---\nname: echo_query\ndescription: echo\n---\n\n```{sh}\nprintf '%s' {query}\n```\n")

	e, err := newExecutor(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	got, err := e.runSkill("echo_query", "hello; echo INJECTED")
	if err != nil {
		t.Fatalf("runSkill: %v", err)
	}
	if got != "hello; echo INJECTED" {
		t.Fatalf("runSkill output = %q", got)
	}
}

func TestRunSkillPromptOnly(t *testing.T) {
	dir := withTempSkills(t)
	writeSkillFile(t, dir, "summarize.qmd", "---\nname: summarize\ndescription: summarize input\n---\n\nSummarize this: {input}\n")

	e, err := newExecutor(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	got, err := e.runSkill("summarize", "the release notes")
	if err != nil {
		t.Fatalf("runSkill: %v", err)
	}
	if got != "Summarize this: the release notes" {
		t.Fatalf("runSkill output = %q", got)
	}
}

func TestRunSkillCombinesProseAndChunks(t *testing.T) {
	dir := withTempSkills(t)
	writeSkillFile(t, dir, "combined.qmd", "---\nname: combined\ndescription: both\n---\n\nExplain the output for {input}.\n\n```{sh}\necho ok\n```\n")

	e, err := newExecutor(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	got, err := e.runSkill("combined", "tests")
	if err != nil {
		t.Fatalf("runSkill: %v", err)
	}
	if !strings.Contains(got, "Explain the output for tests.") || !strings.Contains(got, "ok") {
		t.Fatalf("runSkill output = %q", got)
	}
	if strings.Index(got, "Explain") > strings.Index(got, "ok") {
		t.Fatalf("prose should come before chunk output: %q", got)
	}
}

func TestRunSkillErrors(t *testing.T) {
	dir := withTempSkills(t)
	writeSkillFile(t, dir, "ok.qmd", "---\nname: ok\ndescription: works\n---\n")

	e, err := newExecutor(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}

	if _, err := e.runSkill("", ""); err == nil || !strings.Contains(err.Error(), "name is required") {
		t.Fatalf("empty name error = %v", err)
	}
	if _, err := e.runSkill("missing", ""); err == nil || !strings.Contains(err.Error(), "available: ok") {
		t.Fatalf("unknown skill error = %v", err)
	}
	if _, err := e.runSkill("ok", ""); err == nil || !strings.Contains(err.Error(), "no shell chunks") {
		t.Fatalf("empty skill error = %v", err)
	}
}

func TestRunSkillChunkFailureMentionsSkill(t *testing.T) {
	dir := withTempSkills(t)
	writeSkillFile(t, dir, "fail.qmd", "---\nname: fail\ndescription: fails\n---\n\n```{sh}\nexit 7\n```\n")

	e, err := newExecutor(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	_, err = e.runSkill("fail", "")
	if err == nil || !strings.Contains(err.Error(), `skill "fail" chunk 1 failed`) {
		t.Fatalf("chunk failure error = %v", err)
	}
}

func TestListSkills(t *testing.T) {
	dir := withTempSkills(t)
	writeSkillFile(t, dir, "one.qmd", "---\nname: one\ndescription: first skill\ntriggers: [uno]\n---\n\n```{sh}\necho one\n```\n")
	writeSkillFile(t, dir, "two.qmd", "---\nname: two\ndescription: prompt skill\n---\n\nDo {input}\n")
	writeSkillFile(t, dir, "bad.qmd", "broken\n")

	e, err := newExecutor(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	out, err := e.listSkills()
	if err != nil {
		t.Fatalf("listSkills: %v", err)
	}
	for _, want := range []string{"one — first skill", "triggers: uno", "two — prompt skill", "[prompt only]", "bad.qmd"} {
		if !strings.Contains(out, want) {
			t.Errorf("listSkills output missing %q:\n%s", want, out)
		}
	}
}

func TestSkillToolsAreCategoryScoped(t *testing.T) {
	for _, tool := range []string{"list_skills", "run_skill"} {
		for _, category := range []Category{CategoryPending, CategoryEmail, CategoryCalendar} {
			if toolAllowedForCategory(category, tool) {
				t.Errorf("%s task was allowed to use %s", category, tool)
			}
		}
		for _, category := range []Category{CategoryCoding, CategoryOther} {
			if !toolAllowedForCategory(category, tool) {
				t.Errorf("%s task was denied %s", category, tool)
			}
		}
	}

	emailTools := map[string]bool{}
	for _, s := range toolSchemasForCategory(CategoryEmail) {
		emailTools[s.Name] = true
	}
	if emailTools["run_skill"] || emailTools["list_skills"] {
		t.Fatal("email task was offered skill tools")
	}

	otherTools := map[string]bool{}
	for _, s := range toolSchemasForCategory(CategoryOther) {
		otherTools[s.Name] = true
	}
	if !otherTools["run_skill"] || !otherTools["list_skills"] {
		t.Fatal("general task was not offered skill tools")
	}
}

func TestDispatchBlocksSkillsForEmail(t *testing.T) {
	e := newTestExecutor(t)
	e.category = CategoryEmail
	_, err := e.Dispatch("run_skill", map[string]any{"name": "explore"})
	if err == nil || !strings.Contains(err.Error(), "out of scope") {
		t.Fatalf("email run_skill error = %v", err)
	}
}

func TestPromptAdvertisesSkillsOnlyWhenAllowed(t *testing.T) {
	cfg := defaultConfig()
	task := &Task{Title: "do something", Status: StatusTodo}
	sample := []skill{{Name: "explore", Description: "Show the tree", Triggers: []string{"tree"}}}

	other := buildAgentSystemPrompt(cfg, task, "/tmp/ws", CategoryOther, sample)
	if !strings.Contains(other, "**Skills**") || !strings.Contains(other, "explore — Show the tree") {
		t.Fatalf("general prompt missing skills:\n%s", other)
	}

	email := buildAgentSystemPrompt(cfg, task, "/tmp/ws", CategoryEmail, sample)
	if strings.Contains(email, "**Skills**") || strings.Contains(email, "explore — Show the tree") {
		t.Fatalf("email prompt should not advertise skills:\n%s", email)
	}
}

func TestSkillModelRendersListAndDetail(t *testing.T) {
	dir := withTempSkills(t)
	writeSkillFile(t, dir, "explore.qmd", "---\nname: explore\ndescription: Show the tree\ntriggers: [tree]\n---\n\n```{sh}\nfind . -maxdepth 2\n```\n")
	writeSkillFile(t, dir, "broken.qmd", "not a skill\n")

	m := newSkillModel(listModel{}, 80, 24)
	list := m.View()
	for _, want := range []string{"Skills", "explore — Show the tree", "broken.qmd"} {
		if !strings.Contains(list, want) {
			t.Errorf("list view missing %q:\n%s", want, list)
		}
	}

	m.detail = true
	detail := m.View()
	for _, want := range []string{"explore", "find . -maxdepth 2", "triggers: tree"} {
		if !strings.Contains(detail, want) {
			t.Errorf("detail view missing %q:\n%s", want, detail)
		}
	}
}
