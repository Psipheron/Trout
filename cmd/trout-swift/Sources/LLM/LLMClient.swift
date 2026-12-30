import Foundation

struct LLMMessage {
    var role: String
    var content: String
}

struct ToolSpec {
    var name: String
    var description: String
    var properties: [String: Any]
    var required: [String]

    func claudeJSON() -> [String: Any] {
        [
            "name": name,
            "description": description,
            "input_schema": [
                "type": "object",
                "properties": properties,
                "required": required,
            ],
        ]
    }

    func openAIJSON() -> [String: Any] {
        [
            "type": "function",
            "function": [
                "name": name,
                "description": description,
                "parameters": [
                    "type": "object",
                    "properties": properties,
                    "required": required,
                ],
            ],
        ]
    }
}

enum LLMError: LocalizedError {
    case missingKey(String)
    case provider(String)
    case http(Int, String)
    case parse(String)

    var errorDescription: String? {
        switch self {
        case .missingKey(let provider):
            return "no API key set for provider \"\(provider)\" — open Settings with ⌘,"
        case .provider(let message): return message
        case .http(let code, let message): return "HTTP \(code): \(message)"
        case .parse(let message): return message
        }
    }
}

struct LLMResponse {
    var text: String
    var toolUses: [LLMToolUse]
    var stopReason: String
}

struct LLMToolUse {
    var id: String
    var name: String
    var input: [String: Any]
}

final class LLMClient {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 300
        session = URLSession(configuration: config)
    }

    // MARK: - Simple text completion

    func completeText(config: Config, system: String, messages: [LLMMessage], jsonMode: Bool = false,
                      reasoningEffort: String? = nil) async throws -> String {
        if config.provider != "local" && config.apiKey.isEmpty {
            throw LLMError.missingKey(config.provider)
        }
        if config.provider == "claude" {
            let response = try await claudeRequest(config: config, system: system, messages: messages, tools: nil, rawMessages: nil)
            return response.text
        } else {
            let allMessages: [[String: Any]] = [["role": "system", "content": system]] +
                messages.map { ["role": $0.role, "content": $0.content] }
            do {
                let response = try await openAIRequest(config: config, messages: allMessages, tools: nil,
                                                       rawMessages: nil, jsonMode: jsonMode,
                                                       reasoningEffort: reasoningEffort)
                return response.text
            } catch LLMError.http(let code, let message) where code == 400 {
                // Some OpenAI-compatible servers reject response_format or reasoning_effort; drop them in turn.
                _ = message
                do {
                    let response = try await openAIRequest(config: config, messages: allMessages, tools: nil,
                                                           rawMessages: nil, jsonMode: jsonMode,
                                                           reasoningEffort: nil)
                    return response.text
                } catch LLMError.http(let code2, _) where jsonMode && code2 == 400 {
                    let response = try await openAIRequest(config: config, messages: allMessages, tools: nil,
                                                           rawMessages: nil, jsonMode: false,
                                                           reasoningEffort: nil)
                    return response.text
                }
            }
        }
    }

    // MARK: - Tool loop

    func runToolLoop(
        config: Config,
        system: String,
        messages: [LLMMessage],
        tools: [ToolSpec],
        dispatch: @escaping (String, [String: Any]) async throws -> String,
        onTool: (@Sendable (String) -> Void)? = nil,
        jsonMode: Bool = false,
        reasoningEffort: String? = nil,
        shouldStop: (@Sendable () -> Bool)? = nil,
        contextBudget: Int = 0,
        onCompact: (@Sendable () -> Void)? = nil,
        onTextDelta: (@Sendable (String) -> Void)? = nil,
        onReasoningDelta: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        if config.provider != "local" && config.apiKey.isEmpty {
            throw LLMError.missingKey(config.provider)
        }
        var tracker: [String: Int] = [:]
        if config.provider == "claude" {
            return try await runClaudeLoop(config: config, system: system, messages: messages, tools: tools,
                                           dispatch: dispatch, onTool: onTool, tracker: &tracker, shouldStop: shouldStop)
        } else {
            return try await runOpenAILoop(config: config, system: system, messages: messages, tools: tools,
                                           dispatch: dispatch, onTool: onTool, tracker: &tracker,
                                           jsonMode: jsonMode, reasoningEffort: reasoningEffort, shouldStop: shouldStop,
                                           contextBudget: contextBudget, onCompact: onCompact,
                                           onTextDelta: onTextDelta, onReasoningDelta: onReasoningDelta)
        }
    }

    private func runClaudeLoop(
        config: Config, system: String, messages: [LLMMessage], tools: [ToolSpec],
        dispatch: @escaping (String, [String: Any]) async throws -> String,
        onTool: (@Sendable (String) -> Void)?,
        tracker: inout [String: Int],
        shouldStop: (@Sendable () -> Bool)?
    ) async throws -> String {
        var raw: [[String: Any]] = messages.map { ["role": $0.role, "content": $0.content] }
        while true {
            if shouldStop?() == true { return "Cancelled." }
            let response = try await claudeRequest(config: config, system: system, messages: [], tools: tools, rawMessages: raw)
            let toolUses = response.toolUses
            if response.stopReason == "end_turn" || toolUses.isEmpty {
                return response.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var assistantBlocks: [[String: Any]] = []
            if !response.text.isEmpty {
                assistantBlocks.append(["type": "text", "text": response.text])
            }
            for use in toolUses {
                assistantBlocks.append([
                    "type": "tool_use",
                    "id": use.id,
                    "name": use.name,
                    "input": use.input,
                ])
            }
            raw.append(["role": "assistant", "content": assistantBlocks])

            var results: [[String: Any]] = []
            for use in toolUses {
                if shouldStop?() == true { return "Cancelled." }
                let key = toolKey(use.name, use.input)
                tracker[key, default: 0] += 1
                if tracker[key, default: 0] >= 3 {
                    return "Agent stopped: repeated the same tool call 3 times — \(use.name)"
                }
                onTool?(use.name)
                var content = ""
                var isError = false
                do {
                    content = try await dispatch(use.name, use.input)
                } catch {
                    content = error.localizedDescription
                    isError = true
                }
                if shouldStop?() == true { return "Cancelled." }
                results.append([
                    "type": "tool_result",
                    "tool_use_id": use.id,
                    "content": content,
                    "is_error": isError,
                ])
            }
            raw.append(["role": "user", "content": results])
        }
    }

    private func runOpenAILoop(
        config: Config, system: String, messages: [LLMMessage], tools: [ToolSpec],
        dispatch: @escaping (String, [String: Any]) async throws -> String,
        onTool: (@Sendable (String) -> Void)?,
        tracker: inout [String: Int],
        jsonMode: Bool = false,
        reasoningEffort: String? = nil,
        shouldStop: (@Sendable () -> Bool)? = nil,
        contextBudget: Int = 0,
        onCompact: (@Sendable () -> Void)? = nil,
        onTextDelta: (@Sendable (String) -> Void)? = nil,
        onReasoningDelta: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        var raw: [[String: Any]] = [["role": "system", "content": system]]
        raw.append(contentsOf: messages.map { ["role": $0.role, "content": $0.content] })
        var useJsonMode = jsonMode
        var effort = reasoningEffort
        var compactCount = 0
        var emptyRetries = 0
        while true {
            if shouldStop?() == true { return "Cancelled." }
            if contextBudget > 0 && compactCount < 32 {
                let trigger = max(1200, contextBudget * 3 / 4)
                let estimate = Self.estimateConversationTokens(raw)
                if estimate > trigger {
                    onCompact?()
                    if let compacted = try? await compactOpenAIMessages(
                        config: config, raw: raw, trigger: trigger, tailBudget: max(400, contextBudget / 4)
                    ) {
                        raw = compacted
                        // Compaction intentionally drops old tool results. A model
                        // re-reading a file or re-running a search afterwards is
                        // recovering context, not looping, so reset the duplicate
                        // tool-call detector with the new compacted history.
                        tracker.removeAll()
                        compactCount += 1
                    } else {
                        compactCount += 1
                    }
                }
            }
            let response: LLMResponse
            do {
                response = try await openAIRequest(config: config, messages: raw, tools: tools, rawMessages: nil,
                                                   jsonMode: useJsonMode, reasoningEffort: effort,
                                                   onTextDelta: onTextDelta, onReasoningDelta: onReasoningDelta)
            } catch LLMError.http(let code, let message) where code == 400 && (useJsonMode || effort != nil) {
                _ = message
                useJsonMode = false
                effort = nil
                response = try await openAIRequest(config: config, messages: raw, tools: tools, rawMessages: nil,
                                                   jsonMode: false, reasoningEffort: nil,
                                                   onTextDelta: onTextDelta, onReasoningDelta: onReasoningDelta)
            }
            var assistant: [String: Any] = ["role": "assistant"]
            assistant["content"] = response.text.isEmpty ? NSNull() : response.text
            if !response.toolUses.isEmpty {
                assistant["tool_calls"] = response.toolUses.map { use -> [String: Any] in
                    let argsData = (try? JSONSerialization.data(withJSONObject: use.input)) ?? Data("{}".utf8)
                    let args = String(data: argsData, encoding: .utf8) ?? "{}"
                    return [
                        "id": use.id,
                        "type": "function",
                        "function": ["name": use.name, "arguments": args],
                    ]
                }
            }
            raw.append(assistant)
            if response.toolUses.isEmpty {
                let visible = Self.visibleText(response.text)
                if visible.isEmpty && emptyRetries < 3 && shouldStop?() != true {
                    // Local models occasionally emit only reasoning/whitespace
                    // with no tool call. Treat that as a dropped turn, not a
                    // finished task, and ask the model to continue.
                    emptyRetries += 1
                    raw.removeLast()
                    raw.append(["role": "user", "content": "Your previous response was empty or contained only reasoning. Do not stop. Continue the task by calling the next tool, or provide a concise final answer if the work is complete."])
                    continue
                }
                return visible
            }
            emptyRetries = 0
            for use in response.toolUses {
                if shouldStop?() == true { return "Cancelled." }
                let key = toolKey(use.name, use.input)
                tracker[key, default: 0] += 1
                if tracker[key, default: 0] >= 3 {
                    return "Agent stopped: repeated the same tool call 3 times — \(use.name)"
                }
                onTool?(use.name)
                var content = ""
                do {
                    content = try await dispatch(use.name, use.input)
                } catch {
                    content = error.localizedDescription
                }
                if shouldStop?() == true { return "Cancelled." }
                raw.append([
                    "role": "tool",
                    "tool_call_id": use.id,
                    "name": use.name,
                    "content": content,
                ])
            }
        }
    }

    private func toolKey(_ name: String, _ input: [String: Any]) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
           let s = String(data: data, encoding: .utf8) {
            return name + ":" + s
        }
        return name
    }

    // MARK: - Claude

    private func claudeRequest(
        config: Config, system: String, messages: [LLMMessage], tools: [ToolSpec]?,
        rawMessages: [[String: Any]]?
    ) async throws -> LLMResponse {
        var body: [String: Any] = [
            "model": config.model,
            "max_tokens": 4096,
            "system": system,
            "messages": rawMessages ?? messages.map { ["role": $0.role, "content": $0.content] },
        ]
        if let tools, !tools.isEmpty {
            body["tools"] = tools.map { $0.claudeJSON() }
        }
        let headers = [
            "x-api-key": config.apiKey,
            "anthropic-version": "2023-06-01",
            "content-type": "application/json",
        ]
        let data = try await post(url: "https://api.anthropic.com/v1/messages", body: body, headers: headers, provider: config.provider)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError.parse("claude parse: invalid response")
        }
        if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
            throw LLMError.provider("claude: \(msg)")
        }
        let stopReason = obj["stop_reason"] as? String ?? ""
        var texts: [String] = []
        var uses: [LLMToolUse] = []
        if let blocks = obj["content"] as? [[String: Any]] {
            for block in blocks {
                guard let type = block["type"] as? String else { continue }
                if type == "text", let text = block["text"] as? String {
                    texts.append(text)
                } else if type == "tool_use" {
                    let id = block["id"] as? String ?? UUID().uuidString
                    let name = block["name"] as? String ?? ""
                    let input = normalizeInput(block["input"])
                    uses.append(LLMToolUse(id: id, name: name, input: input))
                }
            }
        }
        return LLMResponse(text: texts.joined(separator: "\n"), toolUses: uses, stopReason: stopReason)
    }

    // MARK: - OpenAI compatible

    private func openAIRequest(
        config: Config, messages: [[String: Any]], tools: [ToolSpec]?,
        rawMessages: [[String: Any]]?, jsonMode: Bool = false, reasoningEffort: String? = nil,
        onTextDelta: (@Sendable (String) -> Void)? = nil,
        onReasoningDelta: (@Sendable (String) -> Void)? = nil
    ) async throws -> LLMResponse {
        var body: [String: Any] = [
            "model": config.model,
            "messages": rawMessages ?? messages,
        ]
        if jsonMode {
            body["response_format"] = ["type": "json_object"]
        }
        if let reasoningEffort, !reasoningEffort.isEmpty {
            body["reasoning_effort"] = reasoningEffort
        }
        if let tools, !tools.isEmpty {
            body["tools"] = tools.map { $0.openAIJSON() }
        }
        var headers = ["Authorization": "Bearer " + config.apiKey,
                       "content-type": "application/json"]
        if config.provider == "local" {
            // Inferrax reserves batch slots for priority requests (Trout conductor).
            headers["X-Inferrax-Priority"] = "high"
        }
        if onTextDelta != nil || onReasoningDelta != nil {
            return try await openAIStreamRequest(config: config, body: body, headers: headers,
                                                  onTextDelta: onTextDelta, onReasoningDelta: onReasoningDelta)
        }
        let data = try await post(url: openAIBaseURL(config) + "/chat/completions", body: body,
                                  headers: headers,
                                  provider: config.provider)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError.parse("\(config.provider): invalid response")
        }
        if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
            throw LLMError.provider("\(config.provider): \(msg)")
        }
        guard let choices = obj["choices"] as? [[String: Any]], let choice = choices.first,
              let message = choice["message"] as? [String: Any] else {
            throw LLMError.parse("\(config.provider): empty response")
        }
        let text = message["content"] as? String ?? ""
        var uses: [LLMToolUse] = []
        if let calls = message["tool_calls"] as? [[String: Any]] {
            for call in calls {
                let id = call["id"] as? String ?? UUID().uuidString
                guard let fn = call["function"] as? [String: Any] else { continue }
                let name = fn["name"] as? String ?? ""
                let argsString = fn["arguments"] as? String ?? "{}"
                let argsData = Data(argsString.utf8)
                let argsObj = (try? JSONSerialization.jsonObject(with: argsData)) ?? [:]
                uses.append(LLMToolUse(id: id, name: name, input: normalizeInput(argsObj)))
            }
        }
        let finish = choice["finish_reason"] as? String ?? ""
        return LLMResponse(text: text, toolUses: uses, stopReason: finish)
    }

    private func openAIStreamRequest(
        config: Config, body baseBody: [String: Any], headers: [String: String],
        onTextDelta: (@Sendable (String) -> Void)?,
        onReasoningDelta: (@Sendable (String) -> Void)?
    ) async throws -> LLMResponse {
        var body = baseBody
        body["stream"] = true
        var request = URLRequest(url: URL(string: openAIBaseURL(config) + "/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LLMError.parse("\(config.provider): invalid streaming response")
        }
        if http.statusCode != 200 {
            var data = Data()
            var count = 0
            do {
                for try await byte in bytes {
                    data.append(byte)
                    count += 1
                    if count >= 65536 { break }
                }
            } catch {}
            let raw = String(decoding: data, as: UTF8.self)
            var message = raw
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
                message = msg
            }
            throw LLMError.http(http.statusCode, message.isEmpty ? "HTTP \(http.statusCode)" : message)
        }
        var text = ""
        var reasoning = ""
        var finish = ""
        var streamError: String?
        struct PartialCall { var id = ""; var name = ""; var args = "" }
        var calls: [Int: PartialCall] = [:]
        func handlePayload(_ payload: String) {
            let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "[DONE]" { return }
            guard let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
                streamError = msg
                return
            }
            guard let choices = obj["choices"] as? [[String: Any]], let choice = choices.first else { return }
            if let fr = choice["finish_reason"] as? String, !fr.isEmpty { finish = fr }
            guard let delta = choice["delta"] as? [String: Any] else { return }
            if let chunk = delta["content"] as? String, !chunk.isEmpty {
                text += chunk
                onTextDelta?(chunk)
            }
            if let chunk = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !chunk.isEmpty {
                reasoning += chunk
                onReasoningDelta?(chunk)
            }
            if let toolDeltas = delta["tool_calls"] as? [[String: Any]] {
                for td in toolDeltas {
                    let idx = (td["index"] as? NSNumber)?.intValue ?? (td["index"] as? Int) ?? 0
                    var pc = calls[idx] ?? PartialCall()
                    if let id = td["id"] as? String, !id.isEmpty { pc.id = id }
                    if let fn = td["function"] as? [String: Any] {
                        if let name = fn["name"] as? String, !name.isEmpty { pc.name += name }
                        if let args = fn["arguments"] as? String { pc.args += args }
                    }
                    calls[idx] = pc
                }
            }
        }
        var sawDone = false
        do {
            for try await line in bytes.lines {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.hasPrefix(":") || trimmed.hasPrefix("event:") { continue }
                if trimmed.hasPrefix("data:") {
                    let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                    if payload == "[DONE]" { sawDone = true; break }
                    handlePayload(payload)
                }
            }
        } catch {
            if text.isEmpty && calls.isEmpty {
                throw error
            }
        }
        _ = sawDone
        if let streamError, text.isEmpty, calls.isEmpty {
            throw LLMError.provider("\(config.provider): \(streamError)")
        }
        var uses: [LLMToolUse] = []
        for idx in calls.keys.sorted() {
            guard let pc = calls[idx], !pc.name.isEmpty else { continue }
            let argsString = pc.args.isEmpty ? "{}" : pc.args
            let argsObj = (try? JSONSerialization.jsonObject(with: Data(argsString.utf8))) ?? [:]
            uses.append(LLMToolUse(id: pc.id.isEmpty ? UUID().uuidString : pc.id,
                                   name: pc.name, input: normalizeInput(argsObj)))
        }
        let _ = reasoning
        return LLMResponse(text: text, toolUses: uses, stopReason: finish)
    }

    private static func visibleText(_ input: String) -> String {
        var s = input
        s = s.replacingOccurrences(of: "(?is) thinking.*?</think>", with: "", options: .regularExpression)
        if let lower = s.range(of: " thinking", options: .caseInsensitive) {
            s = String(s[..<lower.lowerBound])
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func estimateTokens(_ text: String) -> Int {
        if text.isEmpty { return 0 }
        return max(1, text.utf8.count / 3)
    }

    private static func messageTokens(_ msg: [String: Any]) -> Int {
        var n = 6
        if let content = msg["content"] as? String { n += estimateTokens(content) }
        if let calls = msg["tool_calls"] as? [[String: Any]] {
            for call in calls {
                if let fn = call["function"] as? [String: Any] {
                    if let name = fn["name"] as? String { n += estimateTokens(name) }
                    if let args = fn["arguments"] as? String { n += estimateTokens(args) }
                }
            }
        }
        if let name = msg["name"] as? String { n += estimateTokens(name) }
        return n
    }

    private static func estimateConversationTokens(_ raw: [[String: Any]]) -> Int {
        guard raw.count > 1 else { return 0 }
        return raw[1...].reduce(0) { $0 + messageTokens($1) }
    }

    private static func renderForSummary(_ msg: [String: Any]) -> String {
        let role = msg["role"] as? String ?? "?"
        if role == "system" { return "" }
        var out = "[\(role)]"
        if let name = msg["name"] as? String, !name.isEmpty { out += " \(name)" }
        if let content = msg["content"] as? String, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let cap = role == "tool" ? 1400 : 2200
            let trimmed = content.count > cap ? String(content.prefix(cap)) + "…" : content
            out += "\n" + trimmed
        }
        if let calls = msg["tool_calls"] as? [[String: Any]] {
            for call in calls {
                if let fn = call["function"] as? [String: Any] {
                    let name = fn["name"] as? String ?? "tool"
                    let args = fn["arguments"] as? String ?? "{}"
                    let cap = args.count > 700 ? String(args.prefix(700)) + "…" : args
                    out += "\n-> call \(name)(\(cap))"
                }
            }
        }
        return out
    }

    private func contextBudgetChars(trigger: Int) -> Int {
        // Summary budget is roughly 10% of the context tokens (~3 chars/token).
        return max(400, trigger * 4 / 5)
    }

    /// Summarize older tool-loop messages into a compact user note while keeping
    /// a valid recent tail (never starting on a tool result without its call).
    private func compactOpenAIMessages(config: Config, raw: [[String: Any]],
                                       trigger: Int, tailBudget: Int) async throws -> [[String: Any]] {
        guard raw.count > 2, let system = raw.first else { return raw }
        var tailStart = raw.count
        var tailTokens = 0
        var i = raw.count - 1
        while i >= 1 {
            let mt = Self.messageTokens(raw[i])
            if tailStart < raw.count && tailTokens + mt > tailBudget { break }
            tailStart = i
            tailTokens += mt
            i -= 1
        }
        // A tail must never start with a tool result: pull back to the
        // assistant message that issued the matching tool_calls.
        while tailStart > 1, (raw[tailStart]["role"] as? String) == "tool" {
            tailStart -= 1
        }
        if tailStart <= 1 {
            // Keep at least the most recent complete exchange if possible.
            tailStart = min(raw.count - 1, 2)
            while tailStart < raw.count, (raw[tailStart]["role"] as? String) == "tool" { tailStart += 1 }
            if tailStart >= raw.count { return raw }
        }
        let old = Array(raw[1..<tailStart])
        guard !old.isEmpty else { return raw }
        var transcript = ""
        for msg in old {
            let piece = Self.renderForSummary(msg)
            if piece.isEmpty { continue }
            if transcript.count + piece.count > 56000 {
                transcript += "\n…[earlier transcript truncated]"
                break
            }
            transcript += piece + "\n"
        }
        let summaryPrompt = """
        You are compacting a coding agent conversation so it can continue in a smaller context window.
        Write a terse but complete plain-text summary (maximum ~300 words) preserving:
        - the user's task and constraints,
        - files/directories inspected, created, or modified with exact paths,
        - important code symbols, edits made, and key excerpts/decisions,
        - commands run and their important results/failures,
        - current progress and the exact next steps.
        If a file's contents are needed for upcoming work but no longer present in recent messages,
        list its exact path (and line ranges already read) so the agent can re-read it instead of guessing.
        Do not invent facts. Do not use markdown fences. Start directly with the summary.
        """
        var summary = ""
        do {
            summary = try await completeText(
                config: config,
                system: summaryPrompt,
                messages: [LLMMessage(role: "user", content: "Conversation transcript to compact:\n\n" + transcript)],
                reasoningEffort: "off"
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            summary = ""
        }
        let maxSummaryChars = min(4000, max(600, contextBudgetChars(trigger: trigger)))
        if summary.count > maxSummaryChars {
            summary = String(summary.prefix(maxSummaryChars)) + "…"
        }
        if summary.isEmpty {
            summary = "Earlier \(old.count) messages were compacted due to context limits. Continue from the most recent tool results and preserve the original task."
        }
        let note: [String: Any] = [
            "role": "user",
            "content": "[Compacted earlier conversation — preserve this context]\n" + summary + "\n\nContinue the task from the recent messages below. Do not repeat completed work.",
        ]
        var out: [[String: Any]] = [system, note]
        out.append(contentsOf: raw[tailStart...])
        // If the tail cut starts with an orphaned tool result (malformed history),
        // drop those results so the compacted request always validates.
        while out.count > 2, (out[2]["role"] as? String) == "tool" {
            out.remove(at: 2)
        }
        // A single recent tool output can be much larger than the tail budget.
        // Shrink the largest retained contents until the compacted history has
        // real headroom below the trigger instead of compacting again on the
        // very next tool result.
        let compactTarget = max(800, trigger / 2)
        var guardRounds = 0
        while Self.estimateConversationTokens(out) > compactTarget && guardRounds < 16 {
            guardRounds += 1
            var largestIdx = -1
            var largestLen = 0
            for idx in 2..<out.count {
                if let content = out[idx]["content"] as? String, content.count > largestLen, content.count > 200 {
                    largestIdx = idx
                    largestLen = content.count
                }
            }
            if largestIdx < 0 { break }
            var msg = out[largestIdx]
            let content = msg["content"] as? String ?? ""
            let keep = max(200, content.count / 2)
            msg["content"] = String(content.prefix(keep)) + "\n… (truncated during compaction)"
            out[largestIdx] = msg
        }
        if ProcessInfo.processInfo.environment["TROUT_COMPACT_DEBUG"] == "1" {
            let before = Self.estimateConversationTokens(raw)
            let after = Self.estimateConversationTokens(out)
            let line = "[trout-compact] \(raw.count) msgs/\(before) tok -> \(out.count) msgs/\(after) tok (summary \(summary.count) chars)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        return out
    }

    private func openAIBaseURL(_ config: Config) -> String {
        switch config.provider {
        case "gemini": return "https://generativelanguage.googleapis.com/v1beta/openai"
        case "groq": return "https://api.groq.com/openai/v1"
        default:
            var base = config.localURL.trimmingCharacters(in: .whitespacesAndNewlines)
            while base.hasSuffix("/") { base.removeLast() }
            if !base.hasSuffix("/v1") { base += "/v1" }
            return base
        }
    }

    private func normalizeInput(_ value: Any?) -> [String: Any] {
        if let dict = value as? [String: Any] { return dict }
        if let str = value as? String, let data = str.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }
        return [:]
    }

    // MARK: - HTTP

    private func post(url: String, body: [String: Any], headers: [String: String], provider: String) async throws -> Data {
        guard let url = URL(string: url) else { throw LLMError.provider("Invalid provider URL") }
        let payload = try JSONSerialization.data(withJSONObject: body)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = payload
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }

        var lastError: Error?
        for attempt in 0..<3 {
            if attempt > 0 {
                let delay = UInt64(1 << (attempt - 1)) * 1_000_000_000
                try? await Swift.Task.sleep(nanoseconds: delay)
            }
            do {
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 429 || status >= 500 {
                    lastError = LLMError.http(status, errorMessage(from: data))
                    continue
                }
                if status >= 400 {
                    throw LLMError.http(status, errorMessage(from: data))
                }
                return data
            } catch let error as LLMError {
                throw error
            } catch {
                lastError = error
            }
        }
        throw lastError ?? LLMError.provider("\(provider): request failed")
    }

    private func errorMessage(from data: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
            return msg
        }
        return String(data: data, encoding: .utf8) ?? "unknown error"
    }
}
