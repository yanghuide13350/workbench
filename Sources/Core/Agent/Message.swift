import Foundation

/// 助手对话里的一条消息。和协议无关：发请求时再按 Anthropic 或 OpenAI 兼容格式组装。
/// 能存进数据库（Codable），重启后可以接着看。
struct AgentMessage: Codable, Identifiable, Sendable, Equatable {
    enum Role: String, Codable, Sendable { case user, assistant, tool }

    var id = UUID().uuidString
    var role: Role
    var text = ""
    /// 模型的思考内容。DeepSeek 开着思考调工具时，同一轮里要原样带回去。
    var reasoning = ""
    /// Anthropic 协议下助手消息的原始内容块（含思考签名），带回去时原样发送，不重新拼。
    var rawBlocks: Data?
    var toolCalls: [ToolCall] = []
    /// role == .tool 时：回应哪一次调用。
    var toolCallId = ""
    var toolName = ""
    /// 工具结果里有没有源码内容。有的话，这段对话只能继续发给可信接口。
    var sensitive = false
    /// 界面上显示的一句话摘要，比如「查了 12 条需求」。
    var summary = ""
    var failed = false
    /// 仅由本地确认按钮写入，旧记录与普通模型回复均为 nil。
    var navigationApplied: Bool?
    var createdAt = Clock.stamp()

    struct ToolCall: Codable, Sendable, Equatable {
        var id: String
        var name: String
        /// JSON 字符串
        var arguments: String
    }

    static func user(_ text: String) -> AgentMessage { AgentMessage(role: .user, text: text) }
}

/// 一次模型回复（流式拼完以后）。
struct AgentReply: Sendable {
    var message: AgentMessage
    var stopReason: String
}

/// 流式过程中推给界面的增量。
enum AgentDelta: Sendable {
    case text(String)
    case reasoning(String)
    case toolStarted(String)
}
