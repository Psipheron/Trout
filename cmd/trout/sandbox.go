package main

// Lazy workspace sandbox.
//
// Each agent run gets a private directory. The real workspace is never handed
// to the model: we build a mirror containing placeholders for the indexed
// files, copy a real file in only when the model reads or writes it, and copy
// the whole indexed tree in before a shell command runs. At the end of the run
// we diff the sandbox against the real workspace and store a ChangeSet on the
// agent's comment for review. Nothing reaches the real workspace until the
// user approves that ChangeSet.

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"time"
)

var sandboxesDir = dataPath("sandboxes")

const (
	maxIndexedFiles = 50000
	maxDiffBytes    = 16000
	mxcTimeout      = 30 * time.Second
)

// Directories that are build output, dependency forests, or VCS metadata:
// skipped when indexing and when diffing so a run doesn't try to mirror 44GB
// or report every build artifact as a model change.
var sandboxIgnoreDirs = map[string]bool{
	".git": true, ".hg": true, ".svn": true,
	"node_modules": true, "bower_components": true, "vendor": true,
	"target": true, "build": true, "dist": true, "out": true,
	"bin": true, "obj": true, "coverage": true,
	".next": true, ".nuxt": true, ".cache": true, ".turbo": true,
	"__pycache__": true, ".venv": true, "venv": true,
	".idea": true, ".vscode": true,
	"DerivedData": true, ".gradle": true,
	// Tool caches created by commands. runMXC points HOME-relative caches
	// here so builds don't spill thousands of files into the review diff.
	".task-agent-cache": true,
}

var sandboxIgnoreFiles = map[string]bool{
	".DS_Store": true, "Thumbs.db": true,
}

type FileChange struct {
	Path     string `json:"path"`   // slash-separated path inside the sandbox
	Status   string `json:"status"` // "added" | "modified" | "deleted"
	BaseHash string `json:"base_hash,omitempty"`
	NewHash  string `json:"new_hash,omitempty"`
	Diff     string `json:"diff,omitempty"`

	// Imported folders are approved back to their original location instead
	// of the task's normal workspace. DestRoot is empty for normal changes,
	// in which case DestPath/Path are applied to ChangeSet.SourceDir.
	DestRoot string `json:"dest_root,omitempty"`
	DestPath string `json:"dest_path,omitempty"`
}

// Import is a real folder staged inside the sandbox for the model to work on.
type Import struct {
	RelPath   string // sandbox-relative folder, e.g. "imported/my-project"
	SourceDir string // absolute original folder on the host
}

type ChangeSet struct {
	ID         string       `json:"id"`
	SourceDir  string       `json:"source_dir"`
	SandboxDir string       `json:"sandbox_dir"`
	Status     string       `json:"status"` // "pending" | "approved" | "rejected"
	Files      []FileChange `json:"files"`
	CreatedAt  time.Time    `json:"created_at"`
	AppliedAt  *time.Time   `json:"applied_at,omitempty"`
}

type Sandbox struct {
	TaskID       string
	SourceDir    string
	Dir          string
	imports      []Import
	indexed      map[string]bool   // every file the workspace index contained
	placeholders map[string]bool   // indexed files still represented by an empty stub
	materialized map[string]bool   // files actually copied in at least once
	baseHashes   map[string]string // source hash at the moment the file entered the sandbox
}

// newSandbox creates a fresh sandbox for taskID seeded from sourceDir.
func newSandbox(taskID, sourceDir string) (*Sandbox, error) {
	abs, err := filepath.Abs(sourceDir)
	if err != nil {
		return nil, err
	}
	if resolved, err := filepath.EvalSymlinks(abs); err == nil {
		abs = resolved
	}
	info, err := os.Stat(abs)
	if err != nil {
		return nil, err
	}
	if !info.IsDir() {
		return nil, fmt.Errorf("workspace %q is not a directory", abs)
	}

	dir := filepath.Join(sandboxesDir, taskID, newID())
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, err
	}
	if resolved, err := filepath.EvalSymlinks(dir); err == nil {
		dir = resolved
	}

	sb := &Sandbox{
		TaskID:       taskID,
		SourceDir:    abs,
		Dir:          dir,
		indexed:      map[string]bool{},
		placeholders: map[string]bool{},
		materialized: map[string]bool{},
		baseHashes:   map[string]string{},
	}
	if err := sb.index(); err != nil {
		sb.Discard()
		return nil, err
	}
	return sb, nil
}

// index mirrors the workspace directory structure with empty placeholders.
func (sb *Sandbox) index() error {
	_, err := sb.indexTree(sb.SourceDir, "")
	if err != nil {
		return fmt.Errorf("index workspace: %w", err)
	}
	return nil
}

// indexTree adds sourceDir under sandbox prefix (empty for the base
// workspace, "imported/<name>" for an imported folder).
func (sb *Sandbox) indexTree(sourceDir, prefix string) (int, error) {
	count := 0
	err := filepath.WalkDir(sourceDir, func(srcPath string, d os.DirEntry, err error) error {
		if err != nil {
			return nil // unreadable entries are simply not indexed
		}
		if srcPath == sourceDir {
			return nil
		}
		name := d.Name()
		rel, err := filepath.Rel(sourceDir, srcPath)
		if err != nil {
			return nil
		}
		srcRel := filepath.ToSlash(rel)
		globalRel := path.Join(prefix, srcRel)

		if d.IsDir() {
			if sandboxIgnoreDirs[name] {
				return filepath.SkipDir
			}
			_ = os.MkdirAll(filepath.Join(sb.Dir, filepath.FromSlash(globalRel)), 0755)
			return nil
		}
		if sandboxIgnoreFiles[name] || !d.Type().IsRegular() {
			return nil
		}
		if isSensitiveWorkspaceFile(srcPath, srcRel) {
			return nil
		}
		if count >= maxIndexedFiles {
			return filepath.SkipAll
		}
		dst := filepath.Join(sb.Dir, filepath.FromSlash(globalRel))
		if err := os.MkdirAll(filepath.Dir(dst), 0755); err != nil {
			return err
		}
		f, err := os.OpenFile(dst, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0644)
		if err != nil {
			return err
		}
		f.Close()
		sb.indexed[globalRel] = true
		sb.placeholders[globalRel] = true
		count++
		return nil
	})
	return count, err
}

// relPath returns the slash-separated path of abs inside the sandbox.
func (sb *Sandbox) relPath(abs string) (string, bool) {
	rel, err := filepath.Rel(sb.Dir, abs)
	if err != nil || rel == "." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) || rel == ".." {
		return "", false
	}
	return filepath.ToSlash(rel), true
}

// sourceForRel maps a sandbox path to the real file that backs it. Imported
// folders win over the base workspace prefix.
func (sb *Sandbox) sourceForRel(rel string) (sourcePath, sourceRel string, err error) {
	rel = filepath.ToSlash(rel)
	for _, imp := range sb.imports {
		if rel == imp.RelPath {
			return imp.SourceDir, ".", nil
		}
		prefix := imp.RelPath + "/"
		if strings.HasPrefix(rel, prefix) {
			sub := strings.TrimPrefix(rel, prefix)
			src, err := safeJoin(imp.SourceDir, sub)
			return src, sub, err
		}
	}
	src, err := safeJoin(sb.SourceDir, rel)
	return src, rel, err
}

// ImportFolder validates and stages a real folder inside the sandbox.
func (sb *Sandbox) ImportFolder(target, name string) (string, int, error) {
	abs, err := normalizeImportFolder(target)
	if err != nil {
		return "", 0, err
	}
	return sb.importFolder(abs, name)
}

func (sb *Sandbox) importFolder(abs, name string) (string, int, error) {
	if err := os.MkdirAll(filepath.Join(sb.Dir, "imported"), 0755); err != nil {
		return "", 0, err
	}
	base, err := sanitizeImportName(name)
	if err != nil {
		return "", 0, err
	}
	if base == "" {
		base = strings.TrimSpace(filepath.Base(abs))
	}
	if base == "" || base == "." || base == string(filepath.Separator) {
		base = "folder"
	}
	rel := path.Join("imported", base)
	for n := 2; ; n++ {
		if _, err := os.Lstat(filepath.Join(sb.Dir, filepath.FromSlash(rel))); os.IsNotExist(err) {
			break
		}
		rel = path.Join("imported", fmt.Sprintf("%s-%d", base, n))
	}
	if err := os.MkdirAll(filepath.Join(sb.Dir, filepath.FromSlash(rel)), 0755); err != nil {
		return "", 0, err
	}
	count, err := sb.indexTree(abs, rel)
	if err != nil {
		_ = os.RemoveAll(filepath.Join(sb.Dir, filepath.FromSlash(rel)))
		return "", 0, err
	}
	sb.imports = append(sb.imports, Import{RelPath: rel, SourceDir: abs})
	return rel, count, nil
}

func sanitizeImportName(name string) (string, error) {
	name = strings.TrimSpace(name)
	if name == "" {
		return "", nil
	}
	if name == "." || name == ".." || strings.ContainsAny(name, `/\`) {
		return "", fmt.Errorf("invalid import name %q", name)
	}
	return name, nil
}

func normalizeImportFolder(target string) (string, error) {
	if strings.TrimSpace(target) == "" {
		return "", fmt.Errorf("path is required")
	}
	abs, err := filepath.Abs(target)
	if err != nil {
		return "", err
	}
	if resolved, err := filepath.EvalSymlinks(abs); err == nil {
		abs = resolved
	}
	info, err := os.Stat(abs)
	if err != nil {
		return "", fmt.Errorf("import folder: %w", err)
	}
	if !info.IsDir() {
		return "", fmt.Errorf("%q is not a directory", abs)
	}
	if !hostPathAllowed(abs) {
		return "", fmt.Errorf("import path must be inside %s", strings.Join(allowedHostRoots(), " or "))
	}
	if abs == dataPath("") || withinDir(sandboxesDir, abs) {
		return "", fmt.Errorf("cannot import task-agent data or sandbox directories")
	}
	return abs, nil
}

// Materialize copies the real file at rel into the sandbox the first time the
// model touches it. This covers both indexed placeholders and a file the
// index deliberately skipped (build output, VCS metadata) that the model
// explicitly asked to read. Missing source files are left alone (a new file).
func (sb *Sandbox) Materialize(rel string) error {
	rel = filepath.ToSlash(rel)
	dst := filepath.Join(sb.Dir, filepath.FromSlash(rel))
	_, statErr := os.Lstat(dst)
	dstExists := statErr == nil
	if dstExists && !sb.placeholders[rel] {
		sb.materialized[rel] = true
		return nil
	}
	// It was copied in earlier and has since been deleted inside the sandbox;
	// don't resurrect it from the real workspace.
	if !dstExists && sb.materialized[rel] {
		return nil
	}
	src, srcRel, err := sb.sourceForRel(rel)
	if err != nil {
		return err
	}
	info, err := os.Lstat(src)
	if err != nil {
		if os.IsNotExist(err) {
			delete(sb.placeholders, rel)
			return nil
		}
		return err
	}
	if !info.Mode().IsRegular() {
		delete(sb.placeholders, rel)
		return nil
	}
	if isSensitiveWorkspaceFile(src, srcRel) {
		return fmt.Errorf("BLOCKED: %q is sensitive — access denied", rel)
	}
	if h, err := hashFile(src); err == nil {
		sb.baseHashes[rel] = h
	}
	if err := copyFile(src, dst, info.Mode().Perm()); err != nil {
		return err
	}
	sb.materialized[rel] = true
	delete(sb.placeholders, rel)
	return nil
}

// MaterializeAll copies every indexed file into the sandbox. Commands get a
// full tree because a shell can read any path, not just the one it names.
func (sb *Sandbox) MaterializeAll() error {
	rels := make([]string, 0, len(sb.placeholders))
	for rel := range sb.placeholders {
		rels = append(rels, rel)
	}
	sort.Strings(rels)
	for _, rel := range rels {
		if err := sb.Materialize(rel); err != nil {
			return err
		}
	}
	return nil
}

func (sb *Sandbox) Discard() {
	if sb == nil || sb.Dir == "" {
		return
	}
	_ = os.RemoveAll(sb.Dir)
}

// Discard removes a change set's sandbox files once it has been resolved.
func (cs *ChangeSet) Discard() {
	if cs == nil || cs.SandboxDir == "" {
		return
	}
	_ = os.RemoveAll(cs.SandboxDir)
}

func copyFile(src, dst string, perm os.FileMode) error {
	if err := os.MkdirAll(filepath.Dir(dst), 0755); err != nil {
		return err
	}
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, perm)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	return out.Close()
}

// withinDir reports whether path is base or lives under it (lexically).
func withinDir(base, path string) bool {
	if path == base {
		return true
	}
	return strings.HasPrefix(path, base+string(filepath.Separator))
}

// safeJoin joins base and a slash-separated relative path, rejecting escapes.
func safeJoin(base, rel string) (string, error) {
	if filepath.IsAbs(rel) {
		return "", fmt.Errorf("absolute path not allowed: %q", rel)
	}
	joined := filepath.Clean(filepath.Join(base, filepath.FromSlash(rel)))
	prefix := base + string(filepath.Separator)
	if joined != base && !strings.HasPrefix(joined, prefix) {
		return "", fmt.Errorf("path escapes workspace: %q", rel)
	}
	return joined, nil
}

// sandboxFiles returns rel -> absolute path for regular files under root,
// skipping the same build/VCS directories as the index.
func sandboxFiles(root string) (map[string]string, error) {
	out := map[string]string{}
	err := filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if path == root {
			return nil
		}
		if d.IsDir() {
			if sandboxIgnoreDirs[d.Name()] {
				return filepath.SkipDir
			}
			return nil
		}
		if sandboxIgnoreFiles[d.Name()] || !d.Type().IsRegular() {
			return nil
		}
		rel, err := filepath.Rel(root, path)
		if err != nil {
			return nil
		}
		out[filepath.ToSlash(rel)] = path
		return nil
	})
	return out, err
}

func hashFile(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// Diff compares the sandbox to the real workspace and returns the pending
// change set, or nil when nothing changed.
func (sb *Sandbox) Diff() (*ChangeSet, error) {
	cs := &ChangeSet{
		ID:         newID(),
		SourceDir:  sb.SourceDir,
		SandboxDir: sb.Dir,
		Status:     "pending",
		CreatedAt:  nowTime(),
	}

	if err := sb.diffTree(cs, "", "", sb.SourceDir, true); err != nil {
		return nil, err
	}
	for _, imp := range sb.imports {
		if err := sb.diffTree(cs, imp.RelPath, imp.SourceDir, imp.SourceDir, false); err != nil {
			return nil, err
		}
	}

	if len(cs.Files) == 0 {
		return nil, nil
	}
	sort.Slice(cs.Files, func(i, j int) bool { return cs.Files[i].Path < cs.Files[j].Path })
	return cs, nil
}

// diffTree compares one source tree with its mirrored sandbox subtree.
// skipImports is set for the base workspace so imported folders are not
// reported twice.
func (sb *Sandbox) diffTree(cs *ChangeSet, sbPrefix, destRoot, sourceDir string, skipImports bool) error {
	srcFiles, err := sandboxFiles(sourceDir)
	if err != nil {
		return err
	}
	sandboxRoot := sb.Dir
	if sbPrefix != "" {
		sandboxRoot = filepath.Join(sb.Dir, filepath.FromSlash(sbPrefix))
	}
	sbFiles, err := sandboxFiles(sandboxRoot)
	if err != nil {
		return err
	}

	for rel, sbPath := range sbFiles {
		global := path.Join(sbPrefix, rel)
		if skipImports && sb.isImported(global) {
			continue
		}
		// An untouched placeholder is not a change; it just marks the file in
		// the sandbox's directory tree.
		if sb.placeholders[global] {
			continue
		}
		srcPath, inSource := srcFiles[rel]
		newHash, err := hashFile(sbPath)
		if err != nil {
			return err
		}
		if !inSource {
			cs.Files = append(cs.Files, FileChange{
				Path:     global,
				Status:   "added",
				NewHash:  newHash,
				DestRoot: destRoot,
				DestPath: rel,
				Diff:     fileDiff(global, "", sbPath, "added"),
			})
			continue
		}
		oldHash, err := hashFile(srcPath)
		if err != nil {
			return err
		}
		baseHash := sb.baseHashes[global]
		if baseHash == "" {
			baseHash = oldHash
		}
		// Compare the sandbox to the version the model started from, not the
		// current host file: an edit the user made mid-run is a conflict at
		// approval time, not a model change.
		if newHash == baseHash {
			continue
		}
		cs.Files = append(cs.Files, FileChange{
			Path:     global,
			Status:   "modified",
			BaseHash: baseHash,
			NewHash:  newHash,
			DestRoot: destRoot,
			DestPath: rel,
			Diff:     fileDiff(global, srcPath, sbPath, "modified"),
		})
	}

	for rel, srcPath := range srcFiles {
		global := path.Join(sbPrefix, rel)
		if _, ok := sbFiles[rel]; ok {
			continue
		}
		if skipImports && sb.isImported(global) {
			continue
		}
		// Only indexed files were ever represented in the sandbox; anything
		// we deliberately skipped (build output, VCS metadata) cannot be a
		// deletion just because it isn't mirrored.
		if !sb.indexed[global] {
			continue
		}
		oldHash, err := hashFile(srcPath)
		if err != nil {
			return err
		}
		baseHash := sb.baseHashes[global]
		if baseHash == "" {
			baseHash = oldHash
		}
		cs.Files = append(cs.Files, FileChange{
			Path:     global,
			Status:   "deleted",
			BaseHash: baseHash,
			DestRoot: destRoot,
			DestPath: rel,
			Diff:     fileDiff(global, srcPath, "", "deleted"),
		})
	}
	return nil
}

func (sb *Sandbox) isImported(rel string) bool {
	rel = filepath.ToSlash(rel)
	for _, imp := range sb.imports {
		if rel == imp.RelPath || strings.HasPrefix(rel, imp.RelPath+"/") {
			return true
		}
	}
	return false
}

// fileDiff renders a capped unified diff. It uses the system diff(1) because
// the standard library has no diff implementation; a failure degrades to a
// short note rather than hiding the change.
func fileDiff(rel, oldPath, newPath, status string) string {
	if looksBinary(oldPath) || looksBinary(newPath) {
		return fmt.Sprintf("binary file %s", status)
	}
	if _, err := exec.LookPath("diff"); err != nil {
		return fmt.Sprintf("%s (diff unavailable)", status)
	}
	if oldPath == "" {
		oldPath = os.DevNull
	}
	if newPath == "" {
		newPath = os.DevNull
	}
	out, _ := exec.Command("diff", "-u",
		"--label", "a/"+rel,
		"--label", "b/"+rel,
		oldPath, newPath).CombinedOutput()
	if len(out) == 0 {
		return fmt.Sprintf("%s (contents changed)", status)
	}
	if len(out) > maxDiffBytes {
		out = append(out[:maxDiffBytes], []byte("\n… (diff truncated)")...)
	}
	return string(out)
}

// isSensitiveWorkspaceFile decides whether a workspace file must never enter
// the sandbox. Filename patterns (existing sensitiveBlocks) cover keys and
// env files; the content check keeps a task-agent config.json containing an
// API key out even when the workspace happens to be this repo.
func isSensitiveWorkspaceFile(path, rel string) bool {
	lower := strings.ToLower(rel)
	for _, pattern := range sensitiveBlocks {
		if strings.Contains(lower, pattern) {
			return true
		}
	}
	if strings.EqualFold(filepath.Base(rel), "config.json") {
		data, err := os.ReadFile(path)
		if err != nil {
			return true
		}
		for _, key := range []string{`"api_key"`, `"gmail_client_secret"`, `"smtp_password"`} {
			if bytes.Contains(data, []byte(key)) {
				return true
			}
		}
	}
	return false
}

func looksBinary(path string) bool {
	if path == "" {
		return false
	}
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	buf := make([]byte, 8192)
	n, _ := f.Read(buf)
	return bytes.IndexByte(buf[:n], 0) >= 0
}

// ApplyChangeSet copies approved files into the real workspace. It preflights
// every file first so a conflict can never leave a half-applied change set.
func ApplyChangeSet(cs *ChangeSet) error {
	if cs == nil || cs.Status != "pending" {
		return fmt.Errorf("change set is not pending")
	}

	type action struct {
		change FileChange
		src    string
		dst    string
	}
	var actions []action
	for _, ch := range cs.Files {
		src, err := safeJoin(cs.SandboxDir, ch.Path)
		if err != nil {
			return err
		}
		destRoot := ch.DestRoot
		if destRoot == "" {
			destRoot = cs.SourceDir
		}
		destRel := ch.DestPath
		if destRel == "" {
			destRel = ch.Path
		}
		dst, err := safeJoin(destRoot, destRel)
		if err != nil {
			return err
		}
		// A symlink in the workspace could redirect an otherwise in-bounds
		// path outside. Approvals must respect the resolved destination.
		resolvedDst, err := resolveSymlinks(dst)
		resolvedDestRoot, rootErr := resolveSymlinks(destRoot)
		if err != nil || rootErr != nil || !withinDir(resolvedDestRoot, resolvedDst) {
			return fmt.Errorf("conflict: %s resolves outside the target folder", ch.Path)
		}
		dst = resolvedDst
		if ch.Status == "added" {
			if _, err := os.Lstat(dst); err == nil {
				return fmt.Errorf("conflict: %s was created outside the sandbox", ch.Path)
			}
		} else {
			nowHash, err := hashFile(dst)
			if err != nil {
				return fmt.Errorf("conflict: cannot read %s: %w", ch.Path, err)
			}
			if nowHash != ch.BaseHash {
				return fmt.Errorf("conflict: %s changed outside the sandbox since the run started", ch.Path)
			}
		}
		actions = append(actions, action{change: ch, src: src, dst: dst})
	}

	for _, a := range actions {
		switch a.change.Status {
		case "added", "modified":
			info, err := os.Stat(a.src)
			if err != nil {
				return err
			}
			if err := copyFile(a.src, a.dst, info.Mode().Perm()); err != nil {
				return err
			}
		case "deleted":
			if err := os.Remove(a.dst); err != nil && !os.IsNotExist(err) {
				return err
			}
		default:
			return fmt.Errorf("unknown change status %q", a.change.Status)
		}
	}
	return nil
}

// ── MXC command isolation ─────────────────────────────────────────────────────

func mxcBinaryName() string {
	switch runtime.GOOS {
	case "darwin":
		return "mxc-exec-mac"
	case "windows":
		return "wxc-exec.exe"
	default:
		return "lxc-exec"
	}
}

func mxcPath() (string, error) {
	name := mxcBinaryName()
	p, err := exec.LookPath(name)
	if err != nil {
		return "", fmt.Errorf("sandbox unavailable: %s not found in PATH — refusing to run commands on the host", name)
	}
	return p, nil
}

// shellQuote makes s one safe shell word.
func shellQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

func toolchainReadonlyPaths() []string {
	home, _ := os.UserHomeDir()
	candidates := []string{
		"/opt/homebrew", "/usr/local",
		filepath.Join(home, ".cargo"),
		filepath.Join(home, ".rustup"),
		filepath.Join(home, "go"),
		filepath.Join(home, ".nvm"),
		filepath.Join(home, ".pyenv"),
	}
	var out []string
	for _, p := range candidates {
		if info, err := os.Stat(p); err == nil && info.IsDir() {
			out = append(out, p)
		}
	}
	return out
}

func deniedReadPaths() []string {
	home, _ := os.UserHomeDir()
	candidates := []string{
		filepath.Join(home, ".ssh"),
		filepath.Join(home, ".aws"),
		filepath.Join(home, ".gnupg"),
		filepath.Join(home, ".kube"),
		filepath.Join(home, ".netrc"),
		filepath.Join(home, ".npmrc"),
		filepath.Join(home, ".config", "gcloud"),
		filepath.Join(home, ".config", "gh"),
		filepath.Join(home, ".cargo", "credentials"),
		filepath.Join(home, ".cargo", "credentials.toml"),
		filepath.Join(home, ".cargo", "config"),
		filepath.Join(home, ".cargo", "config.toml"),
		filepath.Join(home, ".local", "share", "keyrings"),
		filepath.Join(home, "Library", "Keychains"),
	}
	var out []string
	for _, p := range candidates {
		if _, err := os.Lstat(p); err == nil {
			out = append(out, p)
		}
	}
	return out
}

func runMXC(workDir, command string) (string, error) {
	mxc, err := mxcPath()
	if err != nil {
		return "", err
	}
	if resolved, err := filepath.EvalSymlinks(workDir); err == nil {
		workDir = resolved
	}

	cacheDir := filepath.Join(workDir, ".task-agent-cache")
	env := []string{
		"HOME=" + workDir,
		"TMPDIR=" + workDir,
		"PATH=" + envOr("PATH", "/usr/bin:/bin:/usr/sbin:/sbin"),
		"LANG=" + envOr("LANG", "en_US.UTF-8"),
		"TERM=" + envOr("TERM", "dumb"),
		"SHELL=/bin/sh",
		"GOCACHE=" + filepath.Join(cacheDir, "go-build"),
		"GOMODCACHE=" + filepath.Join(cacheDir, "go-mod"),
		"GOTELEMETRY=off",
		"CARGO_HOME=" + filepath.Join(cacheDir, "cargo"),
		"PIP_CACHE_DIR=" + filepath.Join(cacheDir, "pip"),
		"npm_config_cache=" + filepath.Join(cacheDir, "npm"),
	}
	if home, err := os.UserHomeDir(); err == nil {
		// Keep the read-only rustup toolchains visible; cargo's registry and
		// build output still go to the sandbox cache above.
		rustup := filepath.Join(home, ".rustup")
		if _, err := os.Stat(rustup); err == nil {
			env = append(env, "RUSTUP_HOME="+rustup)
		}
	}
	for _, key := range []string{"USER", "LOGNAME", "LC_ALL"} {
		if v := os.Getenv(key); v != "" {
			env = append(env, key+"="+v)
		}
	}

	containment := "process"
	if runtime.GOOS == "darwin" {
		containment = "seatbelt"
	}

	cfg := map[string]any{
		"version":     "0.8.0-alpha",
		"containment": containment,
		"process": map[string]any{
			"commandLine": "sh -c " + shellQuote(command),
			"cwd":         workDir,
			"timeout":     int(mxcTimeout / time.Millisecond),
			"env":         env,
		},
		"filesystem": map[string]any{
			"readwritePaths": []string{workDir},
			"readonlyPaths":  toolchainReadonlyPaths(),
			"deniedPaths":    deniedReadPaths(),
		},
		// "Filesystem only" policy: keep outbound network, but deny inbound
		// and host loopback. This is the legacy network shape understood by
		// the MXC <= 0.8 executables currently shipped with marlin.
		"network": map[string]any{
			"defaultPolicy":     "allow",
			"allowLocalNetwork": false,
		},
	}

	data, err := json.Marshal(cfg)
	if err != nil {
		return "", err
	}
	f, err := os.CreateTemp("", "task-agent-mxc-*.json")
	if err != nil {
		return "", err
	}
	cfgPath := f.Name()
	defer os.Remove(cfgPath)
	if _, err := f.Write(data); err != nil {
		f.Close()
		return "", err
	}
	if err := f.Close(); err != nil {
		return "", err
	}

	ctx, cancel := context.WithTimeout(context.Background(), mxcTimeout)
	defer cancel()
	out, err := exec.CommandContext(ctx, mxc, cfgPath).CombinedOutput()
	output := strings.TrimRight(string(out), "\n")
	if err != nil {
		if ctx.Err() != nil {
			return "", fmt.Errorf("sandbox command timed out after %s", mxcTimeout)
		}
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

func envOr(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}
