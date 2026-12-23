package main

import (
	"os"
	"path/filepath"
	"testing"
)

func withTempSandboxes(t *testing.T) {
	t.Helper()
	orig := sandboxesDir
	sandboxesDir = t.TempDir()
	t.Cleanup(func() { sandboxesDir = orig })
}

func writeTestFile(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0644); err != nil {
		t.Fatal(err)
	}
}

func TestSandboxIndexesAndMaterializesOnRead(t *testing.T) {
	withTempSandboxes(t)
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "a.txt"), "hello")
	writeTestFile(t, filepath.Join(src, "sub", "b.txt"), "world")
	writeTestFile(t, filepath.Join(src, "node_modules", "pkg", "index.js"), "ignored")
	writeTestFile(t, filepath.Join(src, ".git", "HEAD"), "ref")

	sb, err := newSandbox("task1", src)
	if err != nil {
		t.Fatalf("newSandbox: %v", err)
	}
	defer sb.Discard()

	if _, err := os.Stat(filepath.Join(sb.Dir, "a.txt")); err != nil {
		t.Fatalf("expected placeholder for a.txt: %v", err)
	}
	if _, err := os.Stat(filepath.Join(sb.Dir, "node_modules")); !os.IsNotExist(err) {
		t.Fatalf("build folder should not be mirrored into sandbox")
	}

	exec := newSandboxExecutor(sb, CategoryOther)
	got, err := exec.readFile("a.txt")
	if err != nil {
		t.Fatalf("readFile: %v", err)
	}
	if got != "hello" {
		t.Fatalf("readFile = %q, want real content", got)
	}
	if sb.placeholders["a.txt"] {
		t.Fatal("expected a.txt to be materialized")
	}
}

func TestSandboxDiffAndApply(t *testing.T) {
	withTempSandboxes(t)
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "modify.txt"), "old")
	writeTestFile(t, filepath.Join(src, "delete.txt"), "bye")
	writeTestFile(t, filepath.Join(src, "same.txt"), "same")

	sb, err := newSandbox("task2", src)
	if err != nil {
		t.Fatalf("newSandbox: %v", err)
	}
	exec := newSandboxExecutor(sb, CategoryOther)
	if _, err := exec.writeFile("modify.txt", "new"); err != nil {
		t.Fatal(err)
	}
	if _, err := exec.writeFile("added.txt", "fresh"); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(filepath.Join(sb.Dir, "delete.txt")); err != nil {
		t.Fatal(err)
	}

	cs, err := sb.Diff()
	if err != nil {
		t.Fatalf("Diff: %v", err)
	}
	if cs == nil {
		t.Fatal("expected a change set")
	}
	status := map[string]string{}
	for _, f := range cs.Files {
		status[f.Path] = f.Status
	}
	want := map[string]string{
		"modify.txt": "modified",
		"added.txt":  "added",
		"delete.txt": "deleted",
	}
	for path, wantStatus := range want {
		if status[path] != wantStatus {
			t.Errorf("%s status = %q, want %q", path, status[path], wantStatus)
		}
	}
	if len(status) != len(want) {
		t.Errorf("unexpected changes: %+v", status)
	}

	if err := ApplyChangeSet(cs); err != nil {
		t.Fatalf("ApplyChangeSet: %v", err)
	}
	if got, _ := os.ReadFile(filepath.Join(src, "modify.txt")); string(got) != "new" {
		t.Errorf("modify not applied: %q", got)
	}
	if got, _ := os.ReadFile(filepath.Join(src, "added.txt")); string(got) != "fresh" {
		t.Errorf("add not applied: %q", got)
	}
	if _, err := os.Stat(filepath.Join(src, "delete.txt")); !os.IsNotExist(err) {
		t.Errorf("delete not applied")
	}
}

func TestDiffIgnoresHostEditToUntouchedMaterializedFile(t *testing.T) {
	withTempSandboxes(t)
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "a.txt"), "base")

	sb, err := newSandbox("task-readonly", src)
	if err != nil {
		t.Fatalf("newSandbox: %v", err)
	}
	defer sb.Discard()
	exec := newSandboxExecutor(sb, CategoryOther)
	if _, err := exec.readFile("a.txt"); err != nil {
		t.Fatal(err)
	}

	// The user edits the real file after the model read it. The model did not
	// write anything, so there is nothing to review.
	writeTestFile(t, filepath.Join(src, "a.txt"), "host edit")

	cs, err := sb.Diff()
	if err != nil {
		t.Fatalf("Diff: %v", err)
	}
	if cs != nil {
		t.Fatalf("host edit was misreported as a model change: %+v", cs.Files)
	}
}

func TestApplyChangeSetRefusesOnHostConflict(t *testing.T) {
	withTempSandboxes(t)
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "a.txt"), "base")

	sb, err := newSandbox("task3", src)
	if err != nil {
		t.Fatalf("newSandbox: %v", err)
	}
	defer sb.Discard()
	exec := newSandboxExecutor(sb, CategoryOther)
	if _, err := exec.writeFile("a.txt", "sandbox version"); err != nil {
		t.Fatal(err)
	}

	// The user edits the real file after the model read it but before review.
	writeTestFile(t, filepath.Join(src, "a.txt"), "host edit")

	cs, err := sb.Diff()
	if err != nil || cs == nil {
		t.Fatalf("Diff: %v, %+v", err, cs)
	}

	if err := ApplyChangeSet(cs); err == nil {
		t.Fatal("expected conflict error")
	}
	if got, _ := os.ReadFile(filepath.Join(src, "a.txt")); string(got) != "host edit" {
		t.Fatalf("conflict overwrote host file: %q", got)
	}
}

func TestSandboxSkipsSensitiveFiles(t *testing.T) {
	withTempSandboxes(t)
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, ".env"), "SECRET=1")
	writeTestFile(t, filepath.Join(src, "config.json"), `{"api_key":"sk-live"}`)
	writeTestFile(t, filepath.Join(src, "main.go"), "package main")

	sb, err := newSandbox("task-sensitive", src)
	if err != nil {
		t.Fatalf("newSandbox: %v", err)
	}
	defer sb.Discard()
	if err := sb.MaterializeAll(); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{".env", "config.json"} {
		if _, err := os.Stat(filepath.Join(sb.Dir, name)); !os.IsNotExist(err) {
			t.Errorf("sensitive file %s entered the sandbox", name)
		}
	}
	if _, err := os.Stat(filepath.Join(sb.Dir, "main.go")); err != nil {
		t.Errorf("regular source file missing from sandbox: %v", err)
	}
}

func TestImportFolderMaterializesEditsAndAppliesBack(t *testing.T) {
	withTempSandboxes(t)
	base := t.TempDir()
	writeTestFile(t, filepath.Join(base, "workspace.txt"), "base")

	target := t.TempDir()
	writeTestFile(t, filepath.Join(target, "main.go"), "package main // old")
	writeTestFile(t, filepath.Join(target, "sub", "data.txt"), "data")

	sb, err := newSandbox("task-import", base)
	if err != nil {
		t.Fatalf("newSandbox: %v", err)
	}
	defer sb.Discard()

	rel, count, err := sb.importFolder(target, "")
	if err != nil {
		t.Fatalf("importFolder: %v", err)
	}
	if count != 2 {
		t.Fatalf("imported %d files, want 2", count)
	}
	wantRel := filepath.ToSlash(filepath.Join("imported", filepath.Base(target)))
	if rel != wantRel {
		t.Fatalf("import path = %q, want %q", rel, wantRel)
	}

	exec := newSandboxExecutor(sb, CategoryOther)
	got, err := exec.readFile(rel + "/main.go")
	if err != nil {
		t.Fatalf("read imported file: %v", err)
	}
	if got != "package main // old" {
		t.Fatalf("read imported file = %q", got)
	}
	if _, err := exec.writeFile(rel+"/main.go", "package main // new"); err != nil {
		t.Fatalf("write imported file: %v", err)
	}

	cs, err := sb.Diff()
	if err != nil || cs == nil {
		t.Fatalf("Diff: %v, %+v", err, cs)
	}
	var change *FileChange
	for i := range cs.Files {
		if cs.Files[i].Path == rel+"/main.go" {
			change = &cs.Files[i]
		}
	}
	if change == nil {
		t.Fatalf("import change missing: %+v", cs.Files)
	}
	if change.DestRoot != target || change.DestPath != "main.go" {
		t.Fatalf("wrong destination: %+v", change)
	}

	if err := ApplyChangeSet(cs); err != nil {
		t.Fatalf("ApplyChangeSet: %v", err)
	}
	if got, _ := os.ReadFile(filepath.Join(target, "main.go")); string(got) != "package main // new" {
		t.Fatalf("target not updated: %q", got)
	}
	if _, err := os.Stat(filepath.Join(base, rel)); !os.IsNotExist(err) {
		t.Fatalf("import was incorrectly applied to the base workspace")
	}
}

func TestImportFolderUsesUniqueNames(t *testing.T) {
	withTempSandboxes(t)
	base := t.TempDir()
	target := t.TempDir()
	writeTestFile(t, filepath.Join(target, "a.txt"), "a")

	sb, err := newSandbox("task-import-name", base)
	if err != nil {
		t.Fatal(err)
	}
	defer sb.Discard()

	first, _, err := sb.importFolder(target, "project")
	if err != nil {
		t.Fatal(err)
	}
	second, _, err := sb.importFolder(target, "project")
	if err != nil {
		t.Fatal(err)
	}
	if first != "imported/project" || second != "imported/project-2" {
		t.Fatalf("unexpected import paths: %q, %q", first, second)
	}
}

func TestImportFolderSkipsSensitiveFiles(t *testing.T) {
	withTempSandboxes(t)
	base := t.TempDir()
	target := t.TempDir()
	writeTestFile(t, filepath.Join(target, ".env"), "SECRET=1")
	writeTestFile(t, filepath.Join(target, "main.go"), "package main")

	sb, err := newSandbox("task-import-sensitive", base)
	if err != nil {
		t.Fatal(err)
	}
	defer sb.Discard()
	rel, _, err := sb.importFolder(target, "")
	if err != nil {
		t.Fatal(err)
	}
	if err := sb.MaterializeAll(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(sb.Dir, filepath.FromSlash(rel), ".env")); !os.IsNotExist(err) {
		t.Fatal("sensitive file entered the imported folder")
	}
	if _, err := os.Stat(filepath.Join(sb.Dir, filepath.FromSlash(rel), "main.go")); err != nil {
		t.Fatalf("regular imported file missing: %v", err)
	}
}

func TestNormalizeImportFolderRejectsOutsideRoots(t *testing.T) {
	if _, err := normalizeImportFolder("/etc"); err == nil {
		t.Fatal("expected /etc import to be rejected")
	}
}

func TestRunMXCContainsFilesystemWrites(t *testing.T) {
	if _, err := mxcPath(); err != nil {
		t.Skipf("mxc not installed: %v", err)
	}
	work := t.TempDir()
	outside := t.TempDir()
	outsideFile := filepath.Join(outside, "escaped.txt")

	cmd := "echo inside > ok.txt; echo nope > " + shellQuote(outsideFile)
	if _, err := runMXC(work, cmd); err == nil {
		t.Fatal("expected the out-of-sandbox write to fail")
	}
	if _, err := os.Stat(filepath.Join(work, "ok.txt")); err != nil {
		t.Fatalf("in-sandbox write did not happen: %v", err)
	}
	if _, err := os.Stat(outsideFile); !os.IsNotExist(err) {
		t.Fatalf("sandbox escaped and wrote %s", outsideFile)
	}
}

func TestResolveSafeBlocksSymlinkEscape(t *testing.T) {
	e := newTestExecutor(t)
	outside := t.TempDir()
	writeTestFile(t, filepath.Join(outside, "secret.txt"), "secret")
	if err := os.Symlink(filepath.Join(outside, "secret.txt"), filepath.Join(e.workspace, "link.txt")); err != nil {
		t.Skipf("symlink unavailable: %v", err)
	}
	if _, err := e.readFile("link.txt"); err == nil {
		t.Fatal("expected read through symlink outside workspace to be blocked")
	}
}
