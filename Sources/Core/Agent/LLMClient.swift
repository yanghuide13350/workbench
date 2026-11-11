import Foundation

/// 给模型看的工具声明。参数格式用 JSON Schema（和 MCP 一样），存成字符串好跨线程传。
struct ToolSpec: Sendable {
    let name: String
    let description: String
    let schema: String
}

/// 助手的模型调用：流式输出、带工具。两种协议各一个组装和解析，循环本身不关心协议。
enum LLMClient {
    static func stream(_ config: AIConfig, system: String, messages: [AgentMessage], tools: [ToolSpec],
                       onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentReply {
        guard config.isReady else { throw UserError("先在设置里配好 AI（接口地址、模型和密钥）") }
        var request = AI.request(config)
        request.timeoutInterval = 180
        let anthropic = config.protocolName == "anthropic"
        let body = anthropic ? anthropicBody(config, system: system, messages: messages, tools: tools)
                             : openAIBody(config, system: system, messages: messages, tools: tools)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do { (bytes, response) = try await URLSession.shared.bytes(for: request) }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch { throw UserError("连不上 AI 接口：\(error.localizedDescription)") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            var raw = Data()
            for try await byte in bytes { raw.append(byte); if raw.count > 4000 { break } }
            throw UserError("AI 接口返回 HTTP \(status)" + detail(raw) + (status == 400 ? "。如果是思考参数不支持，换一档思考强度或换个模型试试" : ""))
        }
        return anthropic ? try await parseAnthropic(bytes, onDelta: onDelta) : try await parseOpenAI(bytes, deepseek: isDeepSeek(config), onDelta: onDelta)
    }

    static func isDeepSeek(_ config: AIConfig) -> Bool { config.resolvedAgentModel.lowercased().hasPrefix("deepseek") }

    private static func detail(_ data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let text = String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "" : "：\(text)"
        }
        let message = ((json["error"] as? [String: Any])?["message"] as? String) ?? (json["message"] as? String) ?? ""
        return message.isEmpty ? "" : "：\(message.prefix(200))"
    }

    private static func schemaObject(_ spec: ToolSpec) -> Any {
        (try? JSONSerialization.jsonObject(with: Data(spec.schema.utf8))) ?? ["type": "object", "properties": [:] as [String: Any]]
    }

    private static func argumentsObject(_ text: String) -> Any {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:] as [String: Any]
    }

    // MARK: Anthropic Messages

    static func anthropicBody(_ config: AIConfig, system: String, messages: [AgentMessage], tools: [ToolSpec]) -> [String: Any] {
        var wire: [[String: Any]] = []
        var pendingResults: [[String: Any]] = []
        func flushResults() {
            if !pendingResults.isEmpty { wire.append(["role": "user", "content": pendingResults]); pendingResults = [] }
        }
        for message in messages {
            switch message.role {
            case .user:
                flushResults()
                wire.append(["role": "user", "content": message.text])
            case .assistant:
                flushResults()
                if let raw = message.rawBlocks, let blocks = try? JSONSerialization.jsonObject(with: raw) as? [[String: Any]], !blocks.isEmpty {
                    wire.append(["role": "assistant", "content": blocks])
                } else {
                    var blocks: [[String: Any]] = []
                    if !message.text.isEmpty { blocks.append(["type": "text", "text": message.text]) }
                    for call in message.toolCalls {
                        blocks.append(["type": "tool_use", "id": call.id, "name": call.name, "input": argumentsObject(call.arguments)])
                    }
                    if !blocks.isEmpty { wire.append(["role": "assistant", "content": blocks]) }
                }
            case .tool:
                pendingResults.append(["type": "tool_result", "tool_use_id": message.toolCallId, "content": message.text, "is_error": message.failed])
            }
        }
        flushResults()
        var body: [String: Any] = ["model": config.resolvedAgentModel, "system": system, "messages": wire, "stream": true]
        if !tools.isEmpty {
            body["tools"] = tools.map { ["name": $0.name, "description": $0.description, "input_schema": schemaObject($0)] }
        }
        let budget = ["low": 2048, "medium": 6000, "high": 16000][config.agentThinking] ?? 6000
        if isDeepSeek(config) {
            body["thinking"] = ["type": "enabled"]
            body["reasoning_effort"] = config.agentThinking
            body["max_tokens"] = 16384
        } else {
            body["thinking"] = ["type": "enabled", "budget_tokens": budget]
            body["max_tokens"] = budget + 8192
        }
        return body
    }

    private static func parseAnthropic(_ bytes: URLSession.AsyncBytes, onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentReply {
        var blocks: [Int: [String: Any]] = [:]
        var partialJSON: [Int: String] = [:]
        var stopReason = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let event = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }
            let index = event["index"] as? Int ?? 0
            switch event["type"] as? String {
            case "content_block_start":
                guard var block = event["content_block"] as? [String: Any] else { continue }
                if block["type"] as? String == "tool_use" {
                    partialJSON[index] = ""
                    onDelta(.toolStarted(block["name"] as? String ?? ""))
                }
                if block["type"] as? String == "text", block["text"] == nil { block["text"] = "" }
                blocks[index] = block
            case "content_block_delta":
                guard let delta = event["delta"] as? [String: Any], var block = blocks[index] else { continue }
                switch delta["type"] as? String {
                case "text_delta":
                    let piece = delta["text"] as? String ?? ""
                    block["text"] = (block["text"] as? String ?? "") + piece
                    onDelta(.text(piece))
                case "thinking_delta":
                    let piece = delta["thinking"] as? String ?? ""
                    block["thinking"] = (block["thinking"] as? String ?? "") + piece
                    onDelta(.reasoning(piece))
                case "signature_delta":
                    block["signature"] = (block["signature"] as? String ?? "") + (delta["signature"] as? String ?? "")
                case "input_json_delta":
                    partialJSON[index, default: ""] += delta["partial_json"] as? String ?? ""
                default: break
                }
                blocks[index] = block
            case "content_block_stop":
                if var block = blocks[index], block["type"] as? String == "tool_use" {
                    let text = partialJSON[index] ?? ""
                    block["input"] = text.isEmpty ? [:] as [String: Any] : argumentsObject(text)
                    blocks[index] = block
                }
            case "message_delta":
                if let reason = (event["delta"] as? [String: Any])?["stop_reason"] as? String { stopReason = reason }
            case "error":
                let message = ((event["error"] as? [String: Any])?["message"] as? String) ?? "未知错误"
                throw UserError("AI 接口出错：\(message.prefix(200))")
            default: break
            }
        }
        let ordered = blocks.keys.sorted().compactMap { blocks[$0] }
        var message = AgentMessage(role: .assistant)
        message.text = ordered.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        message.reasoning = ordered.filter { $0["type"] as? String == "thinking" }.compactMap { $0["thinking"] as? String }.joined()
        message.toolCalls = ordered.filter { $0["type"] as? String == "tool_use" }.map { block in
            let input = block["input"] ?? [:] as [String: Any]
            let arguments = (try? JSONSerialization.data(withJSONObject: input)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return .init(id: block["id"] as? String ?? UUID().uuidString, name: block["name"] as? String ?? "", arguments: arguments)
        }
        // 空的文字块不带回去（接口不接受空文本）
        let kept = ordered.filter { !($0["type"] as? String == "text" && ($0["text"] as? String ?? "").isEmpty) }
        message.rawBlocks = kept.isEmpty ? nil : try? JSONSerialization.data(withJSONObject: kept)
        guard !ordered.isEmpty else { throw UserError("AI 没返回内容，稍后再试") }
        return AgentReply(message: message, stopReason: stopReason)
    }

    // MARK: OpenAI 兼容

    static func openAIBody(_ config: AIConfig, system: String, messages: [AgentMessage], tools: [ToolSpec]) -> [String: Any] {
        let deepseek = isDeepSeek(config)
        // DeepSeek 的思考内容只在当前这一问里带回去（调工具时需要），之前几问的不带
        let lastUser = messages.lastIndex { $0.role == .user } ?? 0
        var wire: [[String: Any]] = [["role": "system", "content": system]]
        for (index, message) in messages.enumerated() {
            switch message.role {
            case .user:
                wire.append(["role": "user", "content": message.text])
            case .assistant:
                var item: [String: Any] = ["role": "assistant", "content": message.text]
                if !message.toolCalls.isEmpty {
                    item["tool_calls"] = message.toolCalls.map {
                        ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.arguments]] as [String: Any]
                    }
                }
                if deepseek, index > lastUser, !message.reasoning.isEmpty { item["reasoning_content"] = message.reasoning }
                if message.text.isEmpty && message.toolCalls.isEmpty { continue }
                wire.append(item)
            case .tool:
                wire.append(["role": "tool", "tool_call_id": message.toolCallId, "content": message.text])
            }
        }
        var body: [String: Any] = ["model": config.resolvedAgentModel, "messages": wire, "stream": true]
        if !tools.isEmpty {
            body["tools"] = tools.map {
                ["type": "function", "function": ["name": $0.name, "description": $0.description, "parameters": schemaObject($0)] as [String: Any]]
            }
        }
        if deepseek { body["thinking"] = ["type": "enabled"] }
        body["reasoning_effort"] = config.agentThinking
        return body
    }

    private static func parseOpenAI(_ bytes: URLSession.AsyncBytes, deepseek: Bool, onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentReply {
        var text = "", reasoning = "", stopReason = ""
        var calls: [Int: (id: String, name: String, arguments: String)] = [:]
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let event = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }
            if let error = event["error"] as? [String: Any] {
                throw UserError("AI 接口出错：\((error["message"] as? String ?? "未知错误").prefix(200))")
            }
            guard let choice = (event["choices"] as? [[String: Any]])?.first else { continue }
            if let reason = choice["finish_reason"] as? String { stopReason = reason }
            guard let delta = choice["delta"] as? [String: Any] else { continue }
            if let piece = delta["content"] as? String, !piece.isEmpty { text += piece; onDelta(.text(piece)) }
            if let piece = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !piece.isEmpty {
                reasoning += piece; onDelta(.reasoning(piece))
            }
            for call in delta["tool_calls"] as? [[String: Any]] ?? [] {
                let index = call["index"] as? Int ?? calls.count
                var current = calls[index] ?? ("", "", "")
                if let id = call["id"] as? String, !id.isEmpty { current.id = id }
                if let function = call["function"] as? [String: Any] {
                    if let name = function["name"] as? String, !name.isEmpty {
                        if current.name.isEmpty { onDelta(.toolStarted(name)) }
                        current.name += name
                    }
                    current.arguments += function["arguments"] as? String ?? ""
                }
                calls[index] = current
            }
        }
        var message = AgentMessage(role: .assistant)
        message.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        message.reasoning = reasoning
        message.toolCalls = calls.keys.sorted().compactMap { calls[$0] }.filter { !$0.name.isEmpty }.map {
            .init(id: $0.id.isEmpty ? "call_" + UUID().uuidString.prefix(8) : $0.id, name: $0.name, arguments: $0.arguments.isEmpty ? "{}" : $0.arguments)
        }
        guard !message.text.isEmpty || !message.toolCalls.isEmpty else { throw UserError("AI 没返回内容，稍后再试") }
        return AgentReply(message: message, stopReason: stopReason)
    }
}
