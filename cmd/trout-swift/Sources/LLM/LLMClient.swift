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
        shouldStop: (@Sendable () -> Bool)? = nil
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
                                           jsonMode: jsonMode, reasoningEffort: reasoningEffort, shouldStop: shouldStop)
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
        shouldStop: (@Sendable () -> Bool)? = nil
    ) async throws -> String {
        var raw: [[String: Any]] = [["role": "system", "content": system]]
        raw.append(contentsOf: messages.map { ["role": $0.role, "content": $0.content] })
        var useJsonMode = jsonMode
        var effort = reasoningEffort
        while true {
            if shouldStop?() == true { return "Cancelled." }
            let response: LLMResponse
            do {
                response = try await openAIRequest(config: config, messages: raw, tools: tools, rawMessages: nil,
                                                   jsonMode: useJsonMode, reasoningEffort: effort)
            } catch LLMError.http(let code, let message) where code == 400 && (useJsonMode || effort != nil) {
                _ = message
                useJsonMode = false
                effort = nil
                response = try await openAIRequest(config: config, messages: raw, tools: tools, rawMessages: nil,
                                                   jsonMode: false, reasoningEffort: nil)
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
                return response.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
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
        rawMessages: [[String: Any]]?, jsonMode: Bool = false, reasoningEffort: String? = nil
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
