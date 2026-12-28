import Foundation

struct SkillChunk: Equatable {
    var lang: String
    var source: String
}

struct Skill: Identifiable, Equatable {
    var id: String { name }
    var name: String
    var description: String
    var triggers: [String]
    var body: String
    var chunks: [SkillChunk]
    var path: String
    var parseError: String?
}

enum SkillStore {
    static func load() -> [Skill] {
        ensureDefaults()
        let dir = Paths.skillsDir
        let entries = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var skills: [Skill] = []
        var seen = Set<String>()
        for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard url.pathExtension.lowercased() == "qmd" else { continue }
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { continue }
            do {
                var skill = try parse(text)
                skill.path = url.path
                let key = skill.name.lowercased()
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                skills.append(skill)
            } catch {
                skills.append(Skill(name: url.deletingPathExtension().lastPathComponent,
                                    description: "Could not parse skill",
                                    triggers: [], body: text, chunks: [], path: url.path,
                                    parseError: "\(error)"))
            }
        }
        return skills.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    static func parse(_ raw: String) throws -> Skill {
        var text = raw
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        while text.hasPrefix("\n") || text.hasPrefix("\r\n") { text.removeFirst() }
        let lines = text.components(separatedBy: "\n")
        guard let first = lines.first, first.trimmingCharacters(in: .whitespacesAndNewlines) == "---" else {
            throw NSError(domain: "Skill", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "missing YAML frontmatter — a .qmd skill must start with a `---` block"])
        }
        var closingIndex: Int?
        for i in 1..<lines.count where lines[i].trimmingCharacters(in: .whitespacesAndNewlines) == "---" {
            closingIndex = i
            break
        }
        guard let closingIndex else {
            throw NSError(domain: "Skill", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "frontmatter is never closed — expected a line with just `---`"])
        }
        let yamlLines = Array(lines[1..<closingIndex])
        let bodyText = lines[(closingIndex + 1)...].joined(separator: "\n")

        var name = ""
        var description = ""
        var triggers: [String] = []
        var inTriggers = false
        for line in yamlLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("name:") {
                name = cleanYAML(String(trimmed.dropFirst(5)))
                inTriggers = false
            } else if trimmed.hasPrefix("description:") {
                description = cleanYAML(String(trimmed.dropFirst(12)))
                inTriggers = false
            } else if trimmed.hasPrefix("triggers:") {
                inTriggers = true
                let rest = String(trimmed.dropFirst(9)).trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix("[") {
                    let inner = rest.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                    triggers = inner.split(separator: ",").map { cleanYAML(String($0)) }.filter { !$0.isEmpty }
                    inTriggers = false
                } else if !rest.isEmpty {
                    triggers = [cleanYAML(rest)]
                    inTriggers = false
                }
            } else if inTriggers && trimmed.hasPrefix("-") {
                let v = cleanYAML(String(trimmed.dropFirst(1)))
                if !v.isEmpty { triggers.append(v) }
            }
        }
        guard !name.isEmpty else {
            throw NSError(domain: "Skill", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "frontmatter is missing `name`"])
        }
        let (body, chunks) = splitChunks(bodyText)
        return Skill(name: name, description: description, triggers: triggers,
                     body: body, chunks: chunks, path: "", parseError: nil)
    }

    private static func cleanYAML(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            s = String(s.dropFirst().dropLast())
        }
        return s
    }

    private static func splitChunks(_ body: String) -> (String, [SkillChunk]) {
        var prose: [String] = []
        var chunks: [SkillChunk] = []
        let lines = body.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            var lang: String?
            if trimmed.hasPrefix("```") {
                let info = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if info.hasPrefix("{sh}") || info.hasPrefix("{bash}") { lang = "sh" }
            }
            guard let lang else {
                prose.append(lines[i])
                i += 1
                continue
            }
            i += 1
            var source: [String] = []
            while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces) != "```" {
                source.append(lines[i])
                i += 1
            }
            chunks.append(SkillChunk(lang: lang, source: source.joined(separator: "\n")))
            i += 1
        }
        return (prose.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), chunks)
    }

    static func ensureDefaults() {
        let dir = Paths.skillsDir
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue {
            return
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let examples = [
            """
            ---
            name: explore
            description: Show the workspace file tree, excluding build and cache directories
            triggers: [explore, structure, list files, tree, project layout]
            ---

            ```{sh}
            D={query}; find "${D:-.}" -not -path '*/.git/*' -not -path '*/node_modules/*' -not -path '*/__pycache__/*' | sort | head -80
            ```
            """,
            """
            ---
            name: recent_commits
            description: Show recent git commits and summarize what changed
            triggers: [recent commits, git log, git history, what changed]
            ---

            The commit log above is from this workspace's git history. Summarize the overall themes of recent work in a few sentences.

            ```{sh}
            if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then echo "not a git repository"; exit 0; fi; Q={query}; git log --oneline -n 20 ${Q:+-- "$Q"}
            ```
            """,
        ]
        for text in examples {
            if let name = try? parse(text).name {
                let url = dir.appendingPathComponent("\(name).qmd")
                if !FileManager.default.fileExists(atPath: url.path) {
                    try? Data(text.utf8).write(to: url)
                }
            }
        }
    }
}
