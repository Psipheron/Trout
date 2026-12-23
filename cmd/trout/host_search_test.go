package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestWalkHostSearchMatchesNamesAndKinds(t *testing.T) {
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "project-alpha", "src"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(root, "node_modules", "project-alpha"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(root, ".ssh", "project-alpha"), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "project-alpha.txt"), []byte("x"), 0644); err != nil {
		t.Fatal(err)
	}

	dirs, _ := walkHostSearch(root, "project-alpha", "dir", 20)
	if len(dirs) != 1 || dirs[0].Path != filepath.Join(root, "project-alpha") || !dirs[0].IsDir {
		t.Fatalf("dir results = %+v", dirs)
	}

	files, _ := walkHostSearch(root, "project-alpha", "file", 20)
	if len(files) != 1 || files[0].Path != filepath.Join(root, "project-alpha.txt") || files[0].IsDir {
		t.Fatalf("file results = %+v", files)
	}

	all, _ := walkHostSearch(root, "project-alpha", "any", 20)
	if len(all) != 2 {
		t.Fatalf("any results = %+v", all)
	}
}

func TestWalkHostSearchSupportsGlobs(t *testing.T) {
	root := t.TempDir()
	for _, name := range []string{"invoice-2024.pdf", "invoice-2025.pdf", "notes.txt"} {
		if err := os.WriteFile(filepath.Join(root, name), []byte("x"), 0644); err != nil {
			t.Fatal(err)
		}
	}
	got, _ := walkHostSearch(root, "invoice-*.pdf", "file", 20)
	if len(got) != 2 {
		t.Fatalf("expected two glob matches, got %+v", got)
	}
}

func TestNormalizeHostSearchRootRestrictsScope(t *testing.T) {
	home, err := os.UserHomeDir()
	if err != nil {
		t.Skip(err)
	}
	got, err := normalizeHostSearchRoot("")
	if err != nil || got != home {
		t.Fatalf("default root = %q, %v; want %q", got, err, home)
	}
	if _, err := normalizeHostSearchRoot("/etc"); err == nil {
		t.Fatal("expected /etc to be rejected as a search root")
	}
}

func TestFormatHostSearchResults(t *testing.T) {
	out := formatHostSearchResults("proj", "/home/me", []hostSearchResult{
		{Path: "/home/me/b/proj-file.txt"},
		{Path: "/home/me/proj", IsDir: true},
	}, false)
	if !strings.Contains(out, "d  /home/me/proj") {
		t.Fatalf("directory marker missing:\n%s", out)
	}
	if strings.Index(out, "d  /home/me/proj") > strings.Index(out, "f  /home/me/b/proj-file.txt") {
		t.Fatalf("directories should sort first:\n%s", out)
	}
}
