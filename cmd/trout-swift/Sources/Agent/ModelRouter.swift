import Foundation

// MARK: - Rigid inter-model schema (trout.stage.v1 / trout.handoff.v1)

struct ModelHandoff: Equatable {
    var schema: String = "trout.handoff.v1"
    var from: String
    var to: String
    var problem: String
    var blocker: String
    var attempted: [String]
    var context: String
    var question: String
    var constraints: [String]
    var expectedFormat: String = "trout.stage.v1"

    func dictionary() -> [String: Any] {
        [
            "schema": schema,
            "from": from,
            "to": to,
            "problem": problem,
            "blocker": blocker,
            "attempted": attempted,
            "context": context,
            "question": question,
            "constraints": constraints,
            "expected_format": expectedFormat,
        ]
    }

    func jsonString() -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dictionary(), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }
}

struct ParsedStageResponse {
    var stage: String
    var status: String
    var answer: String
    var reason: String
    var handoff: ModelHandoff?
}

enum StageSchemaError: LocalizedError {
    case violation(String)
    var errorDescription: String? {
        switch self { case .violation(let m): return m }
    }
}

enum StageSchema {
    static let stageSchema = "trout.stage.v1"
    static let handoffSchema = "trout.handoff.v1"

    static func instruction(stage: String, nextStage: String?, allowTools: Bool) -> String {
        let next = nextStage ?? ""
        let escalateRule: String
        if let nextStage {
            escalateRule = "- You may set status to \"escalate\" only when you are genuinely stuck, blocked, or lack capability. Then \"reason\" must explain the blocker, \"answer\" may be \"\", and \"handoff\" must be a complete object with \"from\":\"\(stage)\" and \"to\":\"\(nextStage)\"."
        } else {
            escalateRule = "- You are the final tier. You MUST return status \"answer\" and a complete answer; escalation is NOT allowed."
        }
        let toolRule = allowTools
            ? "- You may call the provided tools first when needed. After tool results, your FINAL message must be only the JSON object described here (no tool calls after the final JSON)."
            : "- You have no tools for this stage. Work from the handoff and provide the best final answer (or escalate one step if still blocked)."
        return """
        RIGID OUTPUT CONTRACT — \(stageSchema) (always enforced)
        Your final response MUST be exactly one JSON object and nothing else — no markdown fences, no prose before or after, no extra keys.
        Shape:
        {"schema":"\(stageSchema)","stage":"\(stage)","status":"answer"|"escalate","answer":"string","reason":"string","handoff":null|{"schema":"\(handoffSchema)","from":"\(stage)","to":"\(next)","problem":"string","blocker":"string","attempted":["string"],"context":"string","question":"string","constraints":["string"],"expected_format":"\(stageSchema)"}}
        Rules:
        - "schema" must be exactly "\(stageSchema)", "stage" must be exactly "\(stage)".
        - "status" must be "answer" or "escalate".
        - When status is "answer": "answer" must be the non-empty final user-facing reply, "reason" a short rationale, and "handoff" must be null (or omitted).
        \(escalateRule)
        - When "handoff" is present it must contain every key with the exact types above; "schema" must be "\(handoffSchema)", "expected_format" must be "\(stageSchema)".
        - If allowTools and you answer, keep the spoken "answer" concise and natural (plain spoken English, no markdown).
        \(toolRule)
        """
    }

    static func repairInstruction(error: Error, stage: String, nextStage: String?) -> String {
        let next = nextStage ?? ""
        return """
        Your previous reply was rejected by the rigid schema validator: \(error.localizedDescription)
        Return ONLY the corrected JSON object for schema \(stageSchema), stage "\(stage)", next stage "\(next)". No prose, no fences, no extra keys.
        """
    }

    private static func stripFences(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            if let firstNewline = s.firstIndex(of: "\n") {
                s = String(s[s.index(after: firstNewline)...])
            } else {
                s = ""
            }
            if s.hasSuffix("```") { s.removeLast(3) }
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    static func parse(_ raw: String, expectedStage: String, nextStage: String?) throws -> ParsedStageResponse {
        let cleaned = stripFences(raw)
        guard !cleaned.isEmpty else { throw StageSchemaError.violation("empty response") }
        guard let data = cleaned.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data),
              let obj = any as? [String: Any] else {
            throw StageSchemaError.violation("response is not a single JSON object")
        }
        let allowed: Set<String> = ["schema", "stage", "status", "answer", "reason", "handoff"]
        let required: Set<String> = ["schema", "stage", "status", "answer", "reason"]
        let keys = Set(obj.keys)
        if let extra = keys.subtracting(allowed).first {
            throw StageSchemaError.violation("unexpected top-level key \"\(extra)\"")
        }
        if let missing = required.subtracting(keys).first {
            throw StageSchemaError.violation("missing required key \"\(missing)\"")
        }
        guard let schema = obj["schema"] as? String, schema == stageSchema else {
            throw StageSchemaError.violation("\"schema\" must be \"\(stageSchema)\"")
        }
        guard let stage = obj["stage"] as? String, stage == expectedStage else {
            throw StageSchemaError.violation("\"stage\" must be \"\(expectedStage)\"")
        }
        guard let status = obj["status"] as? String, status == "answer" || status == "escalate" else {
            throw StageSchemaError.violation("\"status\" must be \"answer\" or \"escalate\"")
        }
        guard let answer = obj["answer"] as? String else {
            throw StageSchemaError.violation("\"answer\" must be a string")
        }
        guard let reason = obj["reason"] as? String else {
            throw StageSchemaError.violation("\"reason\" must be a string")
        }

        if status == "answer" {
            guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw StageSchemaError.violation("\"answer\" must be non-empty when status is \"answer\"")
            }
            if let h = obj["handoff"], !(h is NSNull) {
                throw StageSchemaError.violation("\"handoff\" must be null or omitted when status is \"answer\"")
            }
            return ParsedStageResponse(stage: stage, status: status, answer: answer.trimmingCharacters(in: .whitespacesAndNewlines),
                                       reason: reason, handoff: nil)
        }

        guard let nextStage else {
            throw StageSchemaError.violation("escalation is not allowed at the final tier")
        }
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StageSchemaError.violation("\"reason\" must be non-empty when escalating")
        }
        guard let hObj = obj["handoff"] as? [String: Any] else {
            throw StageSchemaError.violation("\"handoff\" object is required when status is \"escalate\"")
        }
        let handoff = try parseHandoff(hObj, expectedFrom: expectedStage, expectedTo: nextStage)
        return ParsedStageResponse(stage: stage, status: status, answer: answer.trimmingCharacters(in: .whitespacesAndNewlines),
                                   reason: reason, handoff: handoff)
    }

    private static func parseHandoff(_ obj: [String: Any], expectedFrom: String, expectedTo: String) throws -> ModelHandoff {
        let allowed: Set<String> = ["schema", "from", "to", "problem", "blocker", "attempted", "context", "question", "constraints", "expected_format"]
        let keys = Set(obj.keys)
        if let extra = keys.subtracting(allowed).first {
            throw StageSchemaError.violation("unexpected handoff key \"\(extra)\"")
        }
        if let missing = allowed.subtracting(keys).first {
            throw StageSchemaError.violation("missing handoff key \"\(missing)\"")
        }
        func string(_ key: String, nonEmpty: Bool = true) throws -> String {
            guard let v = obj[key] as? String else {
                throw StageSchemaError.violation("handoff.\(key) must be a string")
            }
            if nonEmpty && v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw StageSchemaError.violation("handoff.\(key) must be non-empty")
            }
            return v
        }
        func stringArray(_ key: String) throws -> [String] {
            guard let arr = obj[key] as? [Any] else {
                throw StageSchemaError.violation("handoff.\(key) must be an array of strings")
            }
            var out: [String] = []
            for item in arr {
                guard let s = item as? String else {
                    throw StageSchemaError.violation("handoff.\(key) must contain only strings")
                }
                out.append(s)
            }
            return out
        }
        guard try string("schema") == handoffSchema else {
            throw StageSchemaError.violation("handoff.schema must be \"\(handoffSchema)\"")
        }
        let from = try string("from")
        guard from == expectedFrom else {
            throw StageSchemaError.violation("handoff.from must be \"\(expectedFrom)\"")
        }
        let to = try string("to")
        guard to == expectedTo else {
            throw StageSchemaError.violation("handoff.to must be \"\(expectedTo)\"")
        }
        let expectedFormat = try string("expected_format")
        guard expectedFormat == stageSchema else {
            throw StageSchemaError.violation("handoff.expected_format must be \"\(stageSchema)\"")
        }
        return ModelHandoff(
            schema: handoffSchema,
            from: from,
            to: to,
            problem: try string("problem"),
            blocker: try string("blocker"),
            attempted: try stringArray("attempted"),
            context: try string("context", nonEmpty: false),
            question: try string("question"),
            constraints: try stringArray("constraints"),
            expectedFormat: expectedFormat
        )
    }
}

// MARK: - Router

struct RouterResult {
    var reply: String
    var actions: [String]
    var stage: String       // "qwen3.5", "glimmer 30B", "deepseek"
    var notes: [String]     // escalation trace for the UI
}

enum ModelRouterError: LocalizedError {
    case allTiersFailed(String)
    var errorDescription: String? {
        switch self { case .allTiersFailed(let m): return m }
    }
}

/// Three-tier conductor routing:
///   Qwen 3.5 (conductor + tools) -> Glimmer 30B (reasoning rescue) -> DeepSeek (final advice)
///
/// Every transition and final answer is validated against the rigid
/// `trout.stage.v1` / `trout.handoff.v1` JSON schema; malformed output is
/// repaired once, then escalated automatically rather than leaking raw text.
final class ModelRouter {
    static let stageConductor = "qwen3.5"
    static let stageGlimmer = "glimmer"
    static let stageDeepSeek = "deepseek"

    private let client = LLMClient()

    private func trim(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func truncate(_ s: String, _ max: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count <= max ? t : String(t.prefix(max - 1)) + "…"
    }

    private func tierConfig(base: Config, model: String, url: String, apiKey: String) -> Config {
        var c = base
        c.provider = "local"
        c.model = model
        c.localURL = url
        c.apiKey = apiKey
        return c
    }

    private func deepSeekKey(_ config: Config) -> String {
        let stored = trim(config.deepseekAPIKey)
        if !stored.isEmpty { return stored }
        let env = ProcessInfo.processInfo.environment
        return trim(env["DEEPSEEK_API_KEY"] ?? "") != "" ? trim(env["DEEPSEEK_API_KEY"]!) : trim(env["OLLAMA_API_KEY"] ?? "")
    }

    private func contextSummary(history: [LLMMessage], actions: [String]) -> String {
        var lines: [String] = []
        for m in history.suffix(10) {
            lines.append("\(m.role): \(truncate(m.content, 700))")
        }
        if !actions.isEmpty {
            lines.append("conductor tools used: " + actions.joined(separator: "; "))
        }
        return truncate(lines.joined(separator: "\n"), 4500)
    }

    private func syntheticHandoff(from: String, to: String, userText: String, blocker: String,
                                  context: String, attempted: [String]) -> ModelHandoff {
        ModelHandoff(
            from: from,
            to: to,
            problem: truncate(userText.isEmpty ? "Answer the user's request." : userText, 900),
            blocker: truncate(blocker.isEmpty ? "previous tier could not complete the request" : blocker, 900),
            attempted: attempted.isEmpty ? ["\(from) attempted to answer"] : attempted,
            context: truncate(context, 4200),
            question: "Solve the user's request directly and return the final answer.",
            constraints: [
                "Return only the JSON object required by trout.stage.v1",
                "No markdown fences and no extra keys",
                "Keep the answer concise and useful",
            ],
            expectedFormat: StageSchema.stageSchema
        )
    }

    private func repairConductor(stageConfig: Config, systemBase: String, history: [LLMMessage],
                                 badRaw: String, schemaInstruction: String,
                                 error: Error, nextStage: String?) async throws -> ParsedStageResponse {
        let repairMessages = history + [
            LLMMessage(role: "assistant", content: badRaw),
            LLMMessage(role: "user", content: StageSchema.repairInstruction(error: error, stage: Self.stageConductor, nextStage: nextStage)),
        ]
        let repairSystem = systemBase + "\n\n" + schemaInstruction
        let raw = try await client.completeText(config: stageConfig, system: repairSystem,
                                                messages: repairMessages, jsonMode: true,
                                                reasoningEffort: "low")
        return try StageSchema.parse(raw, expectedStage: Self.stageConductor, nextStage: nextStage)
    }

    private func runTextStage(stage: String, tierLabel: String, nextStage: String?, config: Config,
                              handoff: ModelHandoff, userText: String, persona: String) async throws -> ParsedStageResponse {
        let instruction = StageSchema.instruction(stage: stage, nextStage: nextStage, allowTools: false)
        let system = """
        \(persona)

        \(instruction)
        """
        let prompt = """
        ORIGINAL USER REQUEST:
        \(userText)

        ESCALATION HANDOFF (trout.handoff.v1):
        \(handoff.jsonString())

        Respond as stage "\(stage)" using the rigid schema.
        """
        let messages = [LLMMessage(role: "user", content: prompt)]
        do {
            let effort = stage == Self.stageGlimmer ? "medium" : nil
            let raw = try await client.completeText(config: config, system: system, messages: messages,
                                                    jsonMode: true, reasoningEffort: effort)
            do {
                return try StageSchema.parse(raw, expectedStage: stage, nextStage: nextStage)
            } catch {
                let repairMessages = messages + [
                    LLMMessage(role: "assistant", content: raw),
                    LLMMessage(role: "user", content: StageSchema.repairInstruction(error: error, stage: stage, nextStage: nextStage)),
                ]
                let raw2 = try await client.completeText(config: config, system: system, messages: repairMessages,
                                                         jsonMode: true, reasoningEffort: effort)
                return try StageSchema.parse(raw2, expectedStage: stage, nextStage: nextStage)
            }
        } catch {
            throw ModelRouterError.allTiersFailed("\(tierLabel) failed: \(error.localizedDescription)")
        }
    }

    func runTurn(config: Config, history: [LLMMessage]) async throws -> RouterResult {
        let userText = history.last(where: { $0.role == "user" })?.content ?? ""
        let glimmerModel = trim(config.escalationModel)
        let glimmerURL = trim(config.escalationURL)
        let glimmerEnabled = config.escalationEnabled && !glimmerModel.isEmpty && !glimmerURL.isEmpty
        let glimmerKey = trim(config.escalationAPIKey).isEmpty ? "inferrax" : trim(config.escalationAPIKey)

        let deepModel = trim(config.deepseekModel)
        let deepURL = trim(config.deepseekURL)
        let deepKey = deepSeekKey(config)
        let deepEnabled = config.deepseekEnabled && !deepModel.isEmpty && !deepURL.isEmpty && !deepKey.isEmpty

        var notes: [String] = []
        var actions: [String] = []
        var handoff: ModelHandoff?
        var context = contextSummary(history: history, actions: [])
        var attempted: [String] = []

        let nextAfterConductor: String? = glimmerEnabled ? Self.stageGlimmer : (deepEnabled ? Self.stageDeepSeek : nil)
        let schemaInstruction = StageSchema.instruction(stage: Self.stageConductor, nextStage: nextAfterConductor, allowTools: true)
        let engine = ConductorEngine(config: config)
        var conductorFailure: String?

        do {
            let outcome = try await engine.runTurn(config: config, history: history,
                                                   schemaInstruction: schemaInstruction, jsonMode: true)
            actions = outcome.actions
            context = contextSummary(history: history, actions: actions)
            do {
                let parsed = try StageSchema.parse(outcome.reply, expectedStage: Self.stageConductor,
                                                   nextStage: nextAfterConductor)
                if parsed.status == "answer" {
                    return RouterResult(reply: parsed.answer, actions: actions, stage: Self.stageConductor, notes: notes)
                }
                handoff = parsed.handoff
                if let h = handoff {
                    notes.append("qwen3.5 escalated to \(h.to): \(truncate(parsed.reason, 160))")
                    attempted.append("qwen3.5 escalated: \(truncate(h.blocker, 200))")
                }
            } catch {
                conductorFailure = "qwen3.5 returned invalid schema: \(error.localizedDescription)"
                attempted.append("qwen3.5 output failed trout.stage.v1 validation")
                // One repair attempt on the same conductor model, even when no
                // escalation tiers are enabled.
                let systemBase = engine.systemPrompt(config: config)
                if let repaired = try? await repairConductor(stageConfig: config, systemBase: systemBase,
                                                             history: history, badRaw: outcome.reply,
                                                             schemaInstruction: schemaInstruction, error: error,
                                                             nextStage: nextAfterConductor) {
                    if repaired.status == "answer" {
                        return RouterResult(reply: repaired.answer, actions: actions,
                                            stage: Self.stageConductor, notes: notes)
                    }
                    handoff = repaired.handoff
                    if let h = handoff {
                        notes.append("qwen3.5 escalated to \(h.to): \(truncate(repaired.reason, 160))")
                        attempted.append("qwen3.5 escalated after repair: \(truncate(h.blocker, 200))")
                    }
                }
            }
        } catch {
            conductorFailure = "qwen3.5 error: \(error.localizedDescription)"
            attempted.append("qwen3.5 failed: \(truncate(error.localizedDescription, 220))")
        }

        if handoff == nil, let failure = conductorFailure {
            if let next = nextAfterConductor {
                handoff = syntheticHandoff(from: Self.stageConductor, to: next, userText: userText,
                                           blocker: failure, context: context, attempted: attempted)
                notes.append("qwen3.5 -> \(next) fallback: \(truncate(failure, 160))")
            } else {
                throw ModelRouterError.allTiersFailed("\(failure). No escalation tiers are enabled.")
            }
        }

        // Stage 2: Glimmer 30B reasoning rescue.
        if glimmerEnabled, var current = handoff, current.to == Self.stageGlimmer {
            let next = deepEnabled ? Self.stageDeepSeek : nil
            let cfg = tierConfig(base: config, model: glimmerModel, url: glimmerURL, apiKey: glimmerKey)
            let persona = "You are Muse Glimmer 1.5 30B, the reasoning escalation tier for Trout. The local conductor model (qwen3.5) could not finish or escalated this request. Solve it carefully and return the final user-facing answer, or escalate once to DeepSeek if still genuinely blocked. You have no Trout tools."
            do {
                let parsed = try await runTextStage(stage: Self.stageGlimmer, tierLabel: "Glimmer 30B",
                                                    nextStage: next, config: cfg, handoff: current,
                                                    userText: userText, persona: persona)
                if parsed.status == "answer" {
                    return RouterResult(reply: parsed.answer, actions: actions, stage: "glimmer 30B", notes: notes)
                }
                if let h = parsed.handoff {
                    notes.append("glimmer 30B escalated to \(h.to): \(truncate(parsed.reason, 160))")
                    attempted.append("glimmer 30B escalated: \(truncate(h.blocker, 200))")
                    current = h
                    handoff = h
                }
            } catch {
                if deepEnabled {
                    let msg = "glimmer 30B failed: \(error.localizedDescription)"
                    notes.append("glimmer 30B -> deepseek fallback: \(truncate(msg, 160))")
                    attempted.append(truncate(msg, 220))
                    handoff = syntheticHandoff(from: Self.stageGlimmer, to: Self.stageDeepSeek,
                                               userText: userText, blocker: msg, context: context,
                                               attempted: attempted)
                } else {
                    throw ModelRouterError.allTiersFailed(error.localizedDescription)
                }
            }
        }

        // Stage 3: DeepSeek final advice tier.
        if deepEnabled {
            let resolvedHandoff: ModelHandoff
            if let h = handoff {
                resolvedHandoff = h
            } else {
                resolvedHandoff = syntheticHandoff(from: Self.stageConductor, to: Self.stageDeepSeek,
                                                   userText: userText,
                                                   blocker: conductorFailure ?? "previous tiers could not answer",
                                                   context: context, attempted: attempted)
            }
            let cfg = tierConfig(base: config, model: deepModel, url: deepURL, apiKey: deepKey)
            let persona = "You are DeepSeek, the final escalation and problem-solving tier for Trout. No further model is available, so you MUST return status \"answer\" with a concrete, correct solution. You have no Trout tools."
            let parsed = try await runTextStage(stage: Self.stageDeepSeek, tierLabel: "DeepSeek",
                                                nextStage: nil, config: cfg, handoff: resolvedHandoff,
                                                userText: userText, persona: persona)
            return RouterResult(reply: parsed.answer, actions: actions, stage: "deepseek", notes: notes)
        }

        if let failure = conductorFailure {
            throw ModelRouterError.allTiersFailed("\(failure). No escalation tiers are configured or reachable.")
        }
        throw ModelRouterError.allTiersFailed("All conductor tiers failed to produce a valid structured answer.")
    }
}
