package main

// Read-only host search.
//
// The agent is normally confined to its sandbox. search_files is the one
// deliberate exception: it can look up file and directory *names* on the real
// machine so the agent can answer "where is that project?". It never reads
// file contents and never grants the sandbox access to the paths it returns.

import (
	"bufio"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"time"
)

const (
	hostSearchTimeout    = 8 * time.Second
	hostSearchMaxResults = 100
	hostSearchScanLimit  = 5000 // stop reading an unbounded mdfind stream
)

var hostSearchSkipDirs = map[string]bool{
	// Very large or system-managed trees that never contain project folders.
	"Library": true, ".Trash": true, "Applications": true,
	"Music": true, "Movies": true, "Pictures": true,
	"Photos Library.photoslibrary": true,
	// Build/dependency output, same as the sandbox index.
	".git": true, ".hg": true, ".svn": true,
	"node_modules": true, "bower_components": true, "vendor": true,
	"target": true, "build": true, "dist": true, "out": true,
	"bin": true, "obj": true, "coverage": true,
	".next": true, ".nuxt": true, ".cache": true, ".turbo": true,
	"__pycache__": true, ".venv": true, "venv": true,
	".idea": true, ".vscode": true,
	"DerivedData": true, ".gradle": true,
}

type hostSearchResult struct {
	Path  string
	IsDir bool
}

// searchHostFiles is the tool entry point. root defaults to the user's home
// directory and may be any directory under home or /Volumes.
func searchHostFiles(query, root, kind string, maxResults int) (string, error) {
	query = strings.TrimSpace(query)
	if query == "" {
		return "", fmt.Errorf("query is required")
	}
	root, err := normalizeHostSearchRoot(root)
	if err != nil {
		return "", err
	}
	kind = normalizeHostSearchKind(kind)
	if maxResults <= 0 {
		maxResults = 20
	}
	if maxResults > hostSearchMaxResults {
		maxResults = hostSearchMaxResults
	}

	// Spotlight is fast and covers the whole machine. Fall back to a bounded
	// filesystem walk when it is unavailable or has no matches (Spotlight may
	// be disabled or the target may be in an unindexed folder).
	results, timedOut, ok := spotlightSearch(root, query, kind, maxResults)
	if !ok {
		results, timedOut = walkHostSearch(root, query, kind, maxResults)
	}
	return formatHostSearchResults(query, root, results, timedOut), nil
}

func normalizeHostSearchRoot(root string) (string, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return "", fmt.Errorf("cannot determine home directory: %w", err)
	}
	if strings.TrimSpace(root) == "" {
		root = home
	}
	abs, err := filepath.Abs(root)
	if err != nil {
		return "", err
	}
	if resolved, err := filepath.EvalSymlinks(abs); err == nil {
		abs = resolved
	}
	info, err := os.Stat(abs)
	if err != nil {
		return "", fmt.Errorf("search root: %w", err)
	}
	if !info.IsDir() {
		return "", fmt.Errorf("search root %q is not a directory", abs)
	}

	if hostPathAllowed(abs) {
		return abs, nil
	}
	return "", fmt.Errorf("search root must be inside %s", strings.Join(allowedHostRoots(), " or "))
}

// allowedHostRoots is the set of real-machine locations the agent may read
// from: the user's home directory and external volumes.
func allowedHostRoots() []string {
	home, _ := os.UserHomeDir()
	roots := []string{home}
	if runtime.GOOS == "darwin" {
		roots = append(roots, "/Volumes")
	}
	return roots
}

func hostPathAllowed(abs string) bool {
	for _, base := range allowedHostRoots() {
		if withinDir(base, abs) {
			return true
		}
	}
	return false
}

func normalizeHostSearchKind(kind string) string {
	switch strings.ToLower(strings.TrimSpace(kind)) {
	case "dir", "directory", "directories", "folder", "folders":
		return "dir"
	case "file", "files":
		return "file"
	default:
		return "any"
	}
}

func hostKindMatches(isDir bool, kind string) bool {
	switch kind {
	case "dir":
		return isDir
	case "file":
		return !isDir
	default:
		return true
	}
}

func hostNameMatches(name, query string) bool {
	name = strings.ToLower(name)
	query = strings.ToLower(query)
	if strings.ContainsAny(query, "*?[") {
		ok, err := filepath.Match(query, name)
		return err == nil && ok
	}
	return strings.Contains(name, query)
}

// isSensitiveHostPath keeps key material and task-agent internals out of
// search results. It checks both the basename and the path relative to home,
// so a home directory named e.g. "tokenizer" doesn't hide everything.
// hasHostSearchSkipDir reports whether any component below root is a
// build/dependency/system directory. Spotlight returns files deep inside
// node_modules and Library, so it needs the same filter as the walk.
func hasHostSearchSkipDir(root, path string) bool {
	rel, err := filepath.Rel(root, path)
	if err != nil {
		return false
	}
	for _, part := range strings.Split(filepath.ToSlash(rel), "/") {
		if hostSearchSkipDirs[part] {
			return true
		}
	}
	return false
}

func isSensitiveHostPath(path string) bool {
	lowerBase := strings.ToLower(filepath.Base(path))
	home, _ := os.UserHomeDir()
	rel, _ := filepath.Rel(home, path)
	lowerRel := strings.ToLower(filepath.ToSlash(rel))
	for _, pattern := range sensitiveBlocks {
		if strings.Contains(lowerBase, pattern) || strings.Contains(lowerRel, pattern) {
			return true
		}
	}
	return false
}

func spotlightSearch(root, query, kind string, maxResults int) ([]hostSearchResult, bool, bool) {
	mdfind, err := exec.LookPath("mdfind")
	if err != nil {
		return nil, false, false
	}

	ctx, cancel := context.WithTimeout(context.Background(), hostSearchTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, mdfind, "-name", query)
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return nil, false, false
	}
	if err := cmd.Start(); err != nil {
		return nil, false, false
	}

	seen := map[string]bool{}
	var results []hostSearchResult
	scanned := 0
	scanner := bufio.NewScanner(stdout)
	for scanner.Scan() {
		scanned++
		if scanned > hostSearchScanLimit {
			break
		}
		path := strings.TrimSpace(scanner.Text())
		if path == "" || seen[path] || !withinDir(root, path) ||
			hasHostSearchSkipDir(root, path) || isSensitiveHostPath(path) {
			continue
		}
		info, err := os.Stat(path)
		if err != nil {
			continue
		}
		if !hostKindMatches(info.IsDir(), kind) {
			continue
		}
		seen[path] = true
		results = append(results, hostSearchResult{Path: path, IsDir: info.IsDir()})
		if len(results) >= maxResults {
			break
		}
	}
	// If we stopped with the pipe still open, Wait would block on the child's
	// pending writes. Kill it first; the results we already read are valid.
	if len(results) >= maxResults || scanned > hostSearchScanLimit {
		_ = cmd.Process.Kill()
	}
	_ = cmd.Wait()

	timedOut := ctx.Err() != nil
	if len(results) == 0 && !timedOut {
		return nil, false, false // likely unindexed; use the walk fallback
	}
	return results, timedOut, true
}

func walkHostSearch(root, query, kind string, maxResults int) ([]hostSearchResult, bool) {
	ctx, cancel := context.WithTimeout(context.Background(), hostSearchTimeout)
	defer cancel()

	var results []hostSearchResult
	seen := map[string]bool{}
	timedOut := false
	_ = filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
		select {
		case <-ctx.Done():
			timedOut = true
			return filepath.SkipAll
		default:
		}
		if err != nil || path == root {
			return nil
		}
		if d.IsDir() {
			if hostSearchSkipDirs[d.Name()] || isSensitiveHostPath(path) {
				return filepath.SkipDir
			}
		} else if !d.Type().IsRegular() || isSensitiveHostPath(path) {
			return nil
		}
		if !hostNameMatches(d.Name(), query) || !hostKindMatches(d.IsDir(), kind) {
			return nil
		}
		if !seen[path] {
			seen[path] = true
			results = append(results, hostSearchResult{Path: path, IsDir: d.IsDir()})
		}
		if len(results) >= maxResults {
			return filepath.SkipAll
		}
		return nil
	})
	return results, timedOut
}

func formatHostSearchResults(query, root string, results []hostSearchResult, timedOut bool) string {
	sort.Slice(results, func(i, j int) bool {
		if results[i].IsDir != results[j].IsDir {
			return results[i].IsDir
		}
		if len(results[i].Path) != len(results[j].Path) {
			return len(results[i].Path) < len(results[j].Path)
		}
		return results[i].Path < results[j].Path
	})

	if len(results) == 0 {
		msg := fmt.Sprintf("No matches for %q under %s.", query, root)
		if timedOut {
			msg += " Search timed out before finding anything."
		}
		return msg
	}

	var b strings.Builder
	fmt.Fprintf(&b, "Found %d match(es) for %q under %s:\n", len(results), query, root)
	for _, r := range results {
		kind := "f"
		if r.IsDir {
			kind = "d"
		}
		fmt.Fprintf(&b, "%s  %s\n", kind, r.Path)
	}
	if timedOut {
		b.WriteString("… (search stopped after 8s; results may be partial)\n")
	}
	return strings.TrimRight(b.String(), "\n")
}
