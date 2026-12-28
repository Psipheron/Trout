import Foundation

/// Lazy workspace mirror, ported from Trout's Go sandbox. The real workspace is
/// never edited directly: files are copied into the sandbox on first touch,
/// changes are diffed at the end of a run, and only an explicit approval copies
/// them back.
final class Sandbox {
    struct Import {
        var relPath: String
        var sourceDir: String
    }

    let taskID: String
    let sourceDir: String
    let dir: String
    var imports: [Import] = []
    var indexed = Set<String>()
    var placeholders = Set<String>()
    var materialized = Set<String>()
    var baseHashes: [String: String] = [:]

    static let ignoreDirs: Set<String> = [
        ".git", ".hg", ".svn", "node_modules", "bower_components", "vendor",
        "target", "build", "dist", "out", "bin", "obj", "coverage",
        ".next", ".nuxt", ".cache", ".turbo", "__pycache__", ".venv", "venv",
        ".idea", ".vscode", "DerivedData", ".gradle", ".task-agent-cache",
        ".build", "Pods",
    ]
    static let ignoreFiles: Set<String> = [".DS_Store", "Thumbs.db"]
    static let sensitiveBlocks: [String] = [
        ".ssh", ".aws", ".gnupg", ".netrc", ".kube",
        "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa",
        ".env", "credentials", "secrets", "private_key",
        "keychain", ".config/gcloud", ".config/gh",
        "token", "password", ".task-agent", "oauth_token", "gmail_seen",
    ]
    static let maxIndexedFiles = 50000
    static let maxDiffBytes = 16000

    init(taskID: String, sourceDir: String) throws {
        let rawURL = URL(fileURLWithPath: sourceDir).standardizedFileURL
        let resolved = rawURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue else {
            throw NSError(domain: "Sandbox", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "workspace \"\(resolved.path)\" is not a directory"])
        }
        self.taskID = taskID
        self.sourceDir = resolved.path
        let runID = Paths.newID()
        let sandDir = Paths.sandboxesDir.appendingPathComponent(taskID).appendingPathComponent(runID)
        try FileManager.default.createDirectory(at: sandDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        self.dir = sandDir.resolvingSymlinksInPath().path
        _ = try indexTree(sourceDir: resolved.path, prefix: "")
    }

    // MARK: - Indexing

    @discardableResult
    private func indexTree(sourceDir: String, prefix: String) throws -> Int {
        var count = 0
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: URL(fileURLWithPath: sourceDir),
                                             includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                                             options: []) else { return 0 }
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            let isDir = values?.isDirectory ?? false
            if isDir {
                if Self.ignoreDirs.contains(name) {
                    enumerator.skipDescendants()
                } else {
                    let rel = relativeTo(sourceDir: sourceDir, url: url)
                    let target = join(prefix: prefix, rel: rel)
                    try? fm.createDirectory(atPath: self.dir + "/" + target, withIntermediateDirectories: true)
                }
                continue
            }
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            if Self.ignoreFiles.contains(name) { continue }
            let rel = relativeTo(sourceDir: sourceDir, url: url)
            if Self.isSensitiveWorkspaceFile(path: url.path, rel: rel) { continue }
            if count >= Self.maxIndexedFiles { break }
            let globalRel = join(prefix: prefix, rel: rel)
            let dst = self.dir + "/" + globalRel
            try? fm.createDirectory(atPath: (dst as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fm.createFile(atPath: dst, contents: Data(), attributes: [.posixPermissions: 0o644])
            indexed.insert(globalRel)
            placeholders.insert(globalRel)
            count += 1
        }
        return count
    }

    private func relativeTo(sourceDir: String, url: URL) -> String {
        let base = sourceDir.hasSuffix("/") ? sourceDir : sourceDir + "/"
        let p = url.standardizedFileURL.path
        if p.hasPrefix(base) { return String(p.dropFirst(base.count)) }
        return url.lastPathComponent
    }

    private func join(prefix: String, rel: String) -> String {
        if prefix.isEmpty { return rel }
        if rel.isEmpty { return prefix }
        return prefix + "/" + rel
    }

    func relPath(_ abs: String) -> String? {
        let base = dir.hasSuffix("/") ? dir : dir + "/"
        let p = URL(fileURLWithPath: abs).standardizedFileURL.path
        guard p.hasPrefix(base) else { return nil }
        let rel = String(p.dropFirst(base.count))
        return rel.isEmpty ? nil : rel
    }

    func sourceForRel(_ rel: String) throws -> (path: String, sourceRel: String) {
        for imp in imports {
            if rel == imp.relPath { return (imp.sourceDir, ".") }
            let prefix = imp.relPath + "/"
            if rel.hasPrefix(prefix) {
                let sub = String(rel.dropFirst(prefix.count))
                return (try Self.safeJoin(imp.sourceDir, sub), sub)
            }
        }
        return (try Self.safeJoin(sourceDir, rel), rel)
    }

    // MARK: - Imports

    func importFolder(target: String, name: String) throws -> (String, Int) {
        let raw = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw Self.err("path is required") }
        let abs = URL(fileURLWithPath: Paths.expandPath(raw)).resolvingSymlinksInPath().path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: abs, isDirectory: &isDir), isDir.boolValue else {
            throw Self.err("\"\(abs)\" is not a directory")
        }
        let home = Paths.home.resolvingSymlinksInPath().path
        guard abs == home || abs.hasPrefix(home + "/") || abs.hasPrefix("/Volumes/") else {
            throw Self.err("import path must be inside \(home) or /Volumes")
        }
        let dataRoot = Paths.dataDir.resolvingSymlinksInPath().path
        guard abs != dataRoot, !Self.withinDir(dataRoot, abs) else {
            throw Self.err("cannot import task-agent data or sandbox directories")
        }
        var base = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.contains("/") || base.contains("\\") || base == "." || base == ".." {
            throw Self.err("invalid import name \"\(base)\"")
        }
        if base.isEmpty { base = URL(fileURLWithPath: abs).lastPathComponent }
        if base.isEmpty || base == "." || base == "/" { base = "folder" }

        try FileManager.default.createDirectory(atPath: dir + "/imported", withIntermediateDirectories: true)
        var rel = "imported/\(base)"
        var n = 2
        while FileManager.default.fileExists(atPath: dir + "/" + rel) {
            rel = "imported/\(base)-\(n)"
            n += 1
        }
        try FileManager.default.createDirectory(atPath: dir + "/" + rel, withIntermediateDirectories: true)
        let count = try indexTree(sourceDir: abs, prefix: rel)
        imports.append(Import(relPath: rel, sourceDir: abs))
        return (rel, count)
    }

    // MARK: - Materialize

    func materialize(_ rel: String) throws {
        let dst = dir + "/" + rel
        let exists = FileManager.default.fileExists(atPath: dst)
        if exists && !placeholders.contains(rel) {
            materialized.insert(rel)
            return
        }
        if !exists && materialized.contains(rel) { return }
        let (src, srcRel) = try sourceForRel(rel)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: src),
              (attrs[.type] as? FileAttributeType) == .typeRegular else {
            placeholders.remove(rel)
            return
        }
        if Self.isSensitiveWorkspaceFile(path: src, rel: srcRel) {
            throw Self.err("BLOCKED: \"\(rel)\" is sensitive — access denied")
        }
        if let hash = Paths.sha256(of: URL(fileURLWithPath: src)) {
            baseHashes[rel] = hash
        }
        let perm = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
        try? FileManager.default.createDirectory(atPath: (dst as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: dst) { try? FileManager.default.removeItem(atPath: dst) }
        try FileManager.default.copyItem(atPath: src, toPath: dst)
        try? FileManager.default.setAttributes([.posixPermissions: perm], ofItemAtPath: dst)
        materialized.insert(rel)
        placeholders.remove(rel)
    }

    func materializeAll() throws {
        for rel in placeholders.sorted() {
            try materialize(rel)
        }
    }

    func discard() {
        try? FileManager.default.removeItem(atPath: dir)
    }

    // MARK: - Diff

    func diff() throws -> ChangeSet? {
        var cs = ChangeSet()
        cs.id = Paths.newID()
        cs.sourceDir = sourceDir
        cs.sandboxDir = dir
        cs.status = "pending"
        cs.createdAt = Date()
        try diffTree(&cs, sbPrefix: "", destRoot: "", sourceDir: sourceDir, skipImports: true)
        for imp in imports {
            try diffTree(&cs, sbPrefix: imp.relPath, destRoot: imp.sourceDir,
                         sourceDir: imp.sourceDir, skipImports: false)
        }
        if cs.files.isEmpty { return nil }
        cs.files.sort { $0.path < $1.path }
        return cs
    }

    private func diffTree(_ cs: inout ChangeSet, sbPrefix: String, destRoot: String,
                          sourceDir: String, skipImports: Bool) throws {
        let srcFiles = Self.listFiles(sourceDir)
        let sandboxRoot = sbPrefix.isEmpty ? dir : dir + "/" + sbPrefix
        let sbFiles = Self.listFiles(sandboxRoot)

        for (rel, sbPath) in sbFiles {
            let global = join(prefix: sbPrefix, rel: rel)
            if skipImports && isImported(global) { continue }
            if placeholders.contains(global) { continue }
            guard let newHash = Paths.sha256(of: URL(fileURLWithPath: sbPath)) else { continue }
            if let srcPath = srcFiles[rel] {
                let oldHash = Paths.sha256(of: URL(fileURLWithPath: srcPath)) ?? ""
                let baseHash = baseHashes[global] ?? oldHash
                if newHash == baseHash { continue }
                var fc = FileChange()
                fc.path = global
                fc.status = "modified"
                fc.baseHash = baseHash
                fc.newHash = newHash
                fc.destRoot = destRoot
                fc.destPath = rel
                fc.diff = Self.fileDiff(rel: global, oldPath: srcPath, newPath: sbPath, status: "modified")
                cs.files.append(fc)
            } else {
                var fc = FileChange()
                fc.path = global
                fc.status = "added"
                fc.newHash = newHash
                fc.destRoot = destRoot
                fc.destPath = rel
                fc.diff = Self.fileDiff(rel: global, oldPath: "", newPath: sbPath, status: "added")
                cs.files.append(fc)
            }
        }
        for (rel, srcPath) in srcFiles where sbFiles[rel] == nil {
            let global = join(prefix: sbPrefix, rel: rel)
            if skipImports && isImported(global) { continue }
            guard indexed.contains(global) else { continue }
            let oldHash = Paths.sha256(of: URL(fileURLWithPath: srcPath)) ?? ""
            let baseHash = baseHashes[global] ?? oldHash
            var fc = FileChange()
            fc.path = global
            fc.status = "deleted"
            fc.baseHash = baseHash
            fc.destRoot = destRoot
            fc.destPath = rel
            fc.diff = Self.fileDiff(rel: global, oldPath: srcPath, newPath: "", status: "deleted")
            cs.files.append(fc)
        }
    }

    private func isImported(_ rel: String) -> Bool {
        imports.contains { rel == $0.relPath || rel.hasPrefix($0.relPath + "/") }
    }

    static func listFiles(_ root: String) -> [String: String] {
        var out: [String: String] = [:]
        let base = root.hasSuffix("/") ? root : root + "/"
        guard let en = FileManager.default.enumerator(at: URL(fileURLWithPath: root),
                                                      includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                                                      options: []) else { return out }
        for case let url as URL in en {
            let name = url.lastPathComponent
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if vals?.isDirectory == true {
                if Self.ignoreDirs.contains(name) { en.skipDescendants() }
                continue
            }
            guard vals?.isRegularFile == true, !Self.ignoreFiles.contains(name) else { continue }
            let p = url.standardizedFileURL.path
            guard p.hasPrefix(base) else { continue }
            let rel = String(p.dropFirst(base.count))
            if Self.isSensitiveWorkspaceFile(path: p, rel: rel) { continue }
            out[rel] = p
        }
        return out
    }

    // MARK: - Static helpers

    static func err(_ message: String) -> NSError {
        NSError(domain: "Sandbox", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func withinDir(_ base: String, _ path: String) -> Bool {
        let b = URL(fileURLWithPath: base).standardizedFileURL.path
        let p = URL(fileURLWithPath: path).standardizedFileURL.path
        return p == b || p.hasPrefix(b + "/")
    }

    static func safeJoin(_ base: String, _ rel: String) throws -> String {
        let b = URL(fileURLWithPath: base).standardizedFileURL.path
        let joined = URL(fileURLWithPath: base).appendingPathComponent(rel).standardizedFileURL.path
        guard withinDir(b, joined) else {
            throw err("BLOCKED: path \"\(rel)\" escapes \(base)")
        }
        return joined
    }

    static func isSensitiveWorkspaceFile(path: String, rel: String) -> Bool {
        let lower = rel.lowercased()
        for pattern in sensitiveBlocks where lower.contains(pattern) { return true }
        if URL(fileURLWithPath: rel).lastPathComponent.lowercased() == "config.json" {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let text = String(data: data, encoding: .utf8) else { return true }
            for key in ["\"api_key\"", "\"gmail_client_secret\"", "\"smtp_password\""] where text.contains(key) {
                return true
            }
        }
        return false
    }

    static func looksBinary(_ path: String) -> Bool {
        guard !path.isEmpty, let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: 8192)
        return data.contains(0)
    }

    static func fileDiff(rel: String, oldPath: String, newPath: String, status: String) -> String {
        if looksBinary(oldPath) || looksBinary(newPath) {
            return "binary file \(status)"
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/diff")
        proc.arguments = [
            "-u", "--label", "a/\(rel)", "--label", "b/\(rel)",
            oldPath.isEmpty ? "/dev/null" : oldPath,
            newPath.isEmpty ? "/dev/null" : newPath,
        ]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do { try proc.run() } catch { return "\(status) (diff unavailable)" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        var text = String(data: data, encoding: .utf8) ?? ""
        if text.isEmpty { return "\(status) (contents changed)" }
        if text.utf8.count > Self.maxDiffBytes {
            let cut = text.prefix(Self.maxDiffBytes)
            text = String(cut) + "\n… (diff truncated)"
        }
        return text
    }

    /// Copies an approved change set into the real workspace after verifying
    /// every destination so a conflict cannot leave a half-applied batch.
    static func apply(_ cs: ChangeSet) throws {
        guard cs.status == "pending" else { throw err("change set is not pending") }
        struct Action { let change: FileChange; let src: String; let dst: String }
        var actions: [Action] = []
        for change in cs.files {
            let src = try safeJoin(cs.sandboxDir, change.path)
            let destRoot = change.destRoot?.isEmpty == false ? change.destRoot! : cs.sourceDir
            let destRel = change.destPath?.isEmpty == false ? change.destPath! : change.path
            var dst = try safeJoin(destRoot, destRel)
            let resolvedDst = URL(fileURLWithPath: dst).resolvingSymlinksInPath().path
            let resolvedRoot = URL(fileURLWithPath: destRoot).resolvingSymlinksInPath().path
            guard withinDir(resolvedRoot, resolvedDst) else {
                throw err("conflict: \(change.path) resolves outside the target folder")
            }
            dst = resolvedDst
            if change.status == "added" {
                if FileManager.default.fileExists(atPath: dst) {
                    throw err("conflict: \(change.path) was created outside the sandbox")
                }
            } else {
                guard let nowHash = Paths.sha256(of: URL(fileURLWithPath: dst)) else {
                    throw err("conflict: cannot read \(change.path)")
                }
                if nowHash != change.baseHash {
                    throw err("conflict: \(change.path) changed outside the sandbox since the run started")
                }
            }
            actions.append(Action(change: change, src: src, dst: dst))
        }
        let fm = FileManager.default
        for action in actions {
            switch action.change.status {
            case "added", "modified":
                let dir = (action.dst as NSString).deletingLastPathComponent
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
                if fm.fileExists(atPath: action.dst) { try fm.removeItem(atPath: action.dst) }
                try fm.copyItem(atPath: action.src, toPath: action.dst)
            case "deleted":
                if fm.fileExists(atPath: action.dst) { try fm.removeItem(atPath: action.dst) }
            default:
                throw err("unknown change status \"\(action.change.status)\"")
            }
        }
    }
}
