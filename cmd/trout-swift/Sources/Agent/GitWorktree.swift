import Darwin
import Foundation

struct WorktreeInfo: Equatable {
    var repo: String
    var path: String
    var branch: String
    var baseBranch: String
    var baseHead: String

    init(repo: String, path: String, branch: String, baseBranch: String, baseHead: String) {
        self.repo = repo
        self.path = path
        self.branch = branch
        self.baseBranch = baseBranch
        self.baseHead = baseHead
    }

    init?(task: Task) {
        guard !task.worktreePath.isEmpty else { return nil }
        self.repo = task.worktreeRepo
        self.path = task.worktreePath
        self.branch = task.worktreeBranch
        self.baseBranch = task.worktreeBaseBranch
        self.baseHead = task.worktreeBaseHead
    }
}

struct WorktreeChangedFile {
    var path: String
    var status: String   // added | modified | deleted
    var diff: String
}

struct WorktreeError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Creates an isolated git worktree per coding task, inspects its changes, and
/// applies/discards them. When `mxc-exec-mac` is available OpenCode runs inside
/// an MXC seatbelt sandbox whose writable surface is the worktree, the repo's
/// `.git` metadata (needed for git operations inside the worktree), a per-task
/// cache directory, and OpenCode's own state directories.
enum GitWorktreeManager {
    static func gitBinary() -> String {
        let fm = FileManager.default
        for path in ["/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"] where fm.isExecutableFile(atPath: path) {
            return path
        }
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in pathEnv.split(separator: ":") {
            let candidate = String(dir) + "/git"
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return "/usr/bin/git"
    }

    private static func augmentedEnv() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = Paths.home.path
        let defaults = "/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        let existing = env["PATH"] ?? ""
        env["PATH"] = existing.isEmpty ? defaults : defaults + ":" + existing
        env["GIT_TERMINAL_PROMPT"] = "0"
        return env
    }

    @discardableResult
    static func runGit(_ args: [String], cwd: String? = nil, env: [String: String]? = nil) -> (status: Int32, output: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: gitBinary())
        proc.arguments = args
        if let cwd, !cwd.isEmpty { proc.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        proc.environment = env ?? augmentedEnv()
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        proc.standardInput = FileHandle.nullDevice
        do { try proc.run() } catch { return (127, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let out = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (proc.terminationStatus, out)
    }

    private static func resolved(_ path: String) -> String {
        if let r = realpath(path, nil) {
            defer { free(r) }
            return String(cString: r)
        }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    static func isGitRepo(_ project: String) -> Bool {
        guard FileManager.default.fileExists(atPath: project) else { return false }
        let r = runGit(["-C", project, "rev-parse", "--is-inside-work-tree"])
        return r.status == 0 && r.output.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    static func repoRoot(for project: String) -> String? {
        let r = runGit(["-C", project, "rev-parse", "--show-toplevel"])
        guard r.status == 0, !r.output.isEmpty else { return nil }
        return resolved(r.output)
    }

    static func currentBranch(repo: String) -> String {
        let r = runGit(["-C", repo, "symbolic-ref", "--short", "HEAD"])
        return r.status == 0 ? r.output.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    private static func headCommit(repo: String) -> String {
        let r = runGit(["-C", repo, "rev-parse", "HEAD"])
        return r.status == 0 ? r.output.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    private static func branchExists(repo: String, branch: String) -> Bool {
        runGit(["-C", repo, "show-ref", "--verify", "--quiet", "refs/heads/\(branch)"]).status == 0
    }

    private static func isWorktree(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        return runGit(["-C", path, "rev-parse", "--is-inside-work-tree"]).status == 0
    }

    static func worktreeCacheDir(taskID: String) -> URL {
        let safe = taskID.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? String($0) : "_" }.joined()
        let dir = Paths.dataPath("worktree-cache").appendingPathComponent(safe)
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("tmp"), withIntermediateDirectories: true)
        return dir
    }

    static func createOrReuse(project: String, taskID: String, existing: WorktreeInfo?) throws -> WorktreeInfo {
        guard let repo = repoRoot(for: project) else {
            throw WorktreeError(message: "\(project) is not inside a git repository")
        }
        if let existing, !existing.path.isEmpty, isWorktree(existing.path), resolved(existing.repo) == repo {
            return existing
        }
        let safe = taskID.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? String($0) : "_" }.joined()
        let root = Paths.dataPath("worktrees")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = root.appendingPathComponent(safe).path
        let fm = FileManager.default
        if fm.fileExists(atPath: path) || isWorktree(path) {
            _ = runGit(["-C", repo, "worktree", "remove", "--force", path])
            if fm.fileExists(atPath: path) { try? fm.removeItem(atPath: path) }
        }
        _ = runGit(["-C", repo, "worktree", "prune"])

        let baseBranch = currentBranch(repo: repo)
        let baseHead = headCommit(repo: repo)
        guard !baseHead.isEmpty else { throw WorktreeError(message: "repository has no commits yet") }
        var branch = "trout/" + safe
        var result: (status: Int32, output: String)
        if branchExists(repo: repo, branch: branch) {
            result = runGit(["-C", repo, "worktree", "add", path, branch])
            if result.status != 0 {
                branch = "trout/" + safe + "-" + Paths.newID().prefix(4)
                result = runGit(["-C", repo, "worktree", "add", "-b", branch, path, baseHead])
            }
        } else {
            result = runGit(["-C", repo, "worktree", "add", "-b", branch, path, baseHead])
        }
        guard result.status == 0, isWorktree(path) else {
            throw WorktreeError(message: "git worktree add failed: \(result.output)")
        }
        _ = worktreeCacheDir(taskID: taskID)
        return WorktreeInfo(repo: repo, path: resolved(path), branch: branch,
                            baseBranch: baseBranch, baseHead: baseHead)
    }

    private static func ensureValid(_ info: WorktreeInfo) throws {
        guard isWorktree(info.path) else {
            throw WorktreeError(message: "worktree is missing: \(info.path)")
        }
    }

    static func changedFiles(_ info: WorktreeInfo) throws -> [WorktreeChangedFile] {
        try ensureValid(info)
        let add = runGit(["-C", info.path, "add", "-A"])
        guard add.status == 0 else { throw WorktreeError(message: "git add failed: \(add.output)") }
        defer { _ = runGit(["-C", info.path, "reset", "-q"]) }
        let names = runGit(["-C", info.path, "-c", "core.quotepath=false", "diff", "--cached", "--no-renames", "--name-status"])
        guard names.status == 0 else { throw WorktreeError(message: "git diff failed: \(names.output)") }
        let generatedNames: Set<String> = [
            ".DS_Store", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache",
            ".task-agent-cache", "DerivedData",
        ]
        var files: [WorktreeChangedFile] = []
        for line in names.output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let changedPath = parts[1]
            let comps = Set(changedPath.split(separator: "/").map(String.init))
            if !comps.isDisjoint(with: generatedNames) || changedPath.hasSuffix(".pyc") { continue }
            let code = parts[0].prefix(1)
            let status: String
            switch code {
            case "A": status = "added"
            case "D": status = "deleted"
            default: status = "modified"
            }
            let diff = runGit(["-C", info.path, "diff", "--cached", "--no-color", "--no-renames", "--", parts[1]])
            var diffText = diff.output
            if diffText.count > 30000 { diffText = String(diffText.prefix(30000)) + "\n… (diff truncated)" }
            files.append(WorktreeChangedFile(path: changedPath, status: status, diff: diffText))
        }
        files.sort { $0.path < $1.path }
        return files
    }

    static func changedPaths(_ info: WorktreeInfo) -> [String] {
        ((try? changedFiles(info)) ?? []).map { $0.path }
    }

    static func apply(_ info: WorktreeInfo, title: String, taskID: String) throws -> String {
        try ensureValid(info)
        guard !info.repo.isEmpty, !info.baseBranch.isEmpty else {
            throw WorktreeError(message: "cannot apply: base branch is unknown (detached HEAD?)")
        }
        let add = runGit(["-C", info.path, "add", "-A"])
        guard add.status == 0 else { throw WorktreeError(message: "git add failed: \(add.output)") }
        let staged = runGit(["-C", info.path, "diff", "--cached", "--quiet"])
        guard staged.status == 1 else {
            throw WorktreeError(message: staged.status == 0 ? "no changes in the worktree" : staged.output)
        }
        var commitArgs = ["-C", info.path]
        let hasName = !runGit(["-C", info.path, "config", "user.name"]).output.isEmpty
        let hasEmail = !runGit(["-C", info.path, "config", "user.email"]).output.isEmpty
        if !hasName { commitArgs.append(contentsOf: ["-c", "user.name=Trout"]) }
        if !hasEmail { commitArgs.append(contentsOf: ["-c", "user.email=trout@localhost"]) }
        let message = "Trout: \(title) (task \(taskID))"
        commitArgs.append(contentsOf: ["commit", "-m", message])
        let commit = runGit(commitArgs)
        guard commit.status == 0 else { throw WorktreeError(message: "git commit failed: \(commit.output)") }

        let branch = currentBranch(repo: info.repo)
        guard branch == info.baseBranch else {
            throw WorktreeError(message: "checkout \(info.baseBranch) in the repo before applying (currently on \(branch.isEmpty ? "detached HEAD" : branch))")
        }
        let status = runGit(["-C", info.repo, "status", "--porcelain"])
        guard status.output.isEmpty else {
            throw WorktreeError(message: "commit or stash changes in \(info.repo) before applying the worktree")
        }
        let merge = runGit(["-C", info.repo, "merge", "--no-edit", info.branch])
        if merge.status != 0 {
            _ = runGit(["-C", info.repo, "merge", "--abort"])
            throw WorktreeError(message: "merge failed (left the worktree intact): \(merge.output)")
        }
        _ = runGit(["-C", info.repo, "worktree", "remove", "--force", info.path])
        _ = runGit(["-C", info.repo, "branch", "-d", info.branch])
        _ = runGit(["-C", info.repo, "worktree", "prune"])
        try? FileManager.default.removeItem(at: worktreeCacheDir(taskID: taskID))
        return "Merged \(info.branch) into \(info.baseBranch)"
    }

    static func discard(_ info: WorktreeInfo, taskID: String) {
        if !info.repo.isEmpty {
            _ = runGit(["-C", info.repo, "worktree", "remove", "--force", info.path])
            _ = runGit(["-C", info.repo, "worktree", "prune"])
            if !info.branch.isEmpty {
                _ = runGit(["-C", info.repo, "branch", "-D", info.branch])
            }
        }
        if FileManager.default.fileExists(atPath: info.path) {
            try? FileManager.default.removeItem(atPath: info.path)
        }
        try? FileManager.default.removeItem(at: worktreeCacheDir(taskID: taskID))
    }

    // MARK: - MXC sandbox

    static func mxcPath(custom: String = "") -> String? {
        let fm = FileManager.default
        func check(_ raw: String) -> String? {
            let p = (raw as NSString).expandingTildeInPath
            return fm.isExecutableFile(atPath: p) ? p : nil
        }
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let found = check(trimmed) { return found }
        if let env = ProcessInfo.processInfo.environment["TROUT_MXC_BIN"]?.trimmingCharacters(in: .whitespaces),
           !env.isEmpty, let found = check(env) { return found }
        for candidate in ["~/.local/bin/mxc-exec-mac", "/opt/homebrew/bin/mxc-exec-mac",
                          "/usr/local/bin/mxc-exec-mac"] {
            if let found = check(candidate) { return found }
        }
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in pathEnv.split(separator: ":") {
            let candidate = String(dir) + "/mxc-exec-mac"
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func uniquePaths(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for p in paths where !p.isEmpty {
            let r = resolved(p)
            if !seen.contains(r) {
                seen.insert(r)
                out.append(r)
            }
        }
        return out
    }

    /// Writes a temporary MXC seatbelt config. Returns its path (0600); the
    /// caller must delete it after the process finishes.
    static func writeMXCConfig(taskID: String, command: [String], worktree: WorktreeInfo) -> URL? {
        let fm = FileManager.default
        let home = resolved(Paths.home.path)
        let cacheDir = resolved(worktreeCacheDir(taskID: taskID).path)
        let tmpDir = cacheDir + "/tmp"
        try? fm.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
        for dir in ["\(home)/.local/share/opencode", "\(home)/.config/opencode",
                    "\(home)/.cache/opencode", "\(home)/.local/state/opencode"] {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }

        var env = ProcessInfo.processInfo.environment
        let defaultPath = "/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        let existingPath = env["PATH"] ?? ""
        env["PATH"] = existingPath.isEmpty ? defaultPath : defaultPath + ":" + existingPath
        env["TMPDIR"] = tmpDir
        env["TERM"] = "dumb"
        env["SHELL"] = "/bin/sh"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["OPENCODE_DISABLE_AUTOUPDATE"] = "1"
        let envStrings = env.map { "\($0.key)=\($0.value)" }

        let fullCommand = command.map(shellQuote).joined(separator: " ")
        let commandLine = "sh -c " + shellQuote(fullCommand)

        let rw = uniquePaths([
            worktree.path,
            worktree.repo + "/.git",
            cacheDir,
            "\(home)/.local/share/opencode",
            "\(home)/.config/opencode",
            "\(home)/.cache/opencode",
            "\(home)/.local/state/opencode",
        ])
        let readonlyCandidates = ["/opt/homebrew", "/usr/local", "\(home)/.cargo", "\(home)/.rustup",
                                  "\(home)/go", "\(home)/.nvm", "\(home)/.pyenv",
                                  "\(home)/.config/git", "\(home)/.gitconfig", "\(home)/.gitignore_global"]
        let readonly = uniquePaths(readonlyCandidates.filter { fm.fileExists(atPath: $0) })
        let deniedCandidates = ["\(home)/.ssh", "\(home)/.aws", "\(home)/.gnupg", "\(home)/.kube",
                                "\(home)/.netrc", "\(home)/.npmrc", "\(home)/.config/gcloud",
                                "\(home)/.config/gh", "\(home)/.cargo/credentials",
                                "\(home)/.cargo/credentials.toml", "\(home)/Library/Keychains"]
        let denied = uniquePaths(deniedCandidates.filter { fm.fileExists(atPath: $0) })

        let cfg: [String: Any] = [
            "version": "0.8.0-alpha",
            "containment": "seatbelt",
            "process": [
                "commandLine": commandLine,
                "cwd": worktree.path,
                "timeout": 1_800_000,
                "env": envStrings,
            ],
            "filesystem": [
                "readwritePaths": rw,
                "readonlyPaths": readonly,
                "deniedPaths": denied,
            ],
            // Outbound network is allowed for model calls; local network is
            // allowed because `opencode --standalone` hosts its private API on
            // loopback inside this sandbox.
            "network": [
                "defaultPolicy": "allow",
                "allowLocalNetwork": true,
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: cfg, options: [.prettyPrinted, .sortedKeys]) else { return nil }
        let url = Paths.dataPath("opencode").appendingPathComponent("mxc-\(taskID)-\(Paths.newID()).json")
        do {
            try Paths.atomicWrite(data, to: url, permissions: 0o600)
            return url
        } catch {
            return nil
        }
    }
}
