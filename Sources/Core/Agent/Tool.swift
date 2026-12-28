import Foundation

/// 助手的工具。每个工具声明名称、参数格式、风险级别、要不要读源码。
/// 一期只有只读工具；以后的写操作工具不直接执行，只返回一份提议，由界面确认后再走工作台现有的流程。
struct AgentTool: Sendable {
    enum Risk: String, Sendable { case read = "只读", localWrite = "本地写", remote = "推远端" }

    let spec: ToolSpec
    let risk: Risk
    /// 结果里会有源码内容：只在可信接口下出现。
    let readsSource: Bool
    /// 给界面显示的动作名，比如「搜代码」。
    let label: String
    let run: @Sendable (ToolContext, ToolArgs) throws -> ToolOutput

    var name: String { spec.name }
}

struct ToolContext: Sendable {
    let store: Store
    /// 所有项目（含停用的），按名字或编号找。
    let projects: [Project]
    let author: String
    var proposeNavigation: (@Sendable (NavigationChange) -> Void)? = nil

    func project(_ raw: String?) throws -> Project {
        let names = projects.map(\.name).joined(separator: "、")
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else {
            if projects.count == 1 { return projects[0] }
            throw UserError("要指定项目，可选：\(names)")
        }
        if let id = Int(raw), let hit = projects.first(where: { $0.id == id }) { return hit }
        if let hit = projects.first(where: { $0.name == raw }) { return hit }
        let fuzzy = projects.filter { $0.name.localizedCaseInsensitiveContains(raw) || raw.localizedCaseInsensitiveContains($0.name) }
        if fuzzy.count == 1 { return fuzzy[0] }
        throw UserError(fuzzy.isEmpty ? "没有叫「\(raw)」的项目，可选：\(names)" : "「\(raw)」对应多个项目：\(fuzzy.map(\.name).joined(separator: "、"))")
    }

    /// 不指定项目就是全部项目。
    func projects(_ raw: String?) throws -> [Project] {
        guard let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return projects.filter { !$0.archived } }
        return [try project(raw)]
    }
}

/// 模型给的参数。类型不对时宽松处理：数字字符串也认。
struct ToolArgs: @unchecked Sendable {
    let raw: [String: Any]

    init(_ json: String) {
        raw = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
    }

    func string(_ key: String) -> String? {
        if let value = raw[key] as? String { return value.isEmpty ? nil : value }
        if let value = raw[key] as? NSNumber { return value.stringValue }
        return nil
    }
    func int(_ key: String, _ fallback: Int, max upper: Int) -> Int {
        let value = (raw[key] as? Int) ?? Int(string(key) ?? "") ?? fallback
        return Swift.max(1, Swift.min(value, upper))
    }
    func bool(_ key: String) -> Bool {
        if let value = raw[key] as? Bool { return value }
        return ["true", "1", "yes"].contains(string(key)?.lowercased() ?? "")
    }
    func required(_ key: String) throws -> String {
        guard let value = string(key)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { throw UserError("缺少参数 \(key)") }
        return value
    }
}

struct ToolOutput: Sendable {
    /// 给模型看的内容（JSON 或纯文本）。
    var text: String
    /// 给人看的一句话。
    var summary: String
    var sensitive = false

    /// 单次结果的长度上限：太长会挤掉上下文，也拖慢回答。
    static let limit = 24_000

    static func json(_ object: Any, summary: String, sensitive: Bool = false) -> ToolOutput {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return ToolOutput(text: clip(String(decoding: data, as: UTF8.self)), summary: summary, sensitive: sensitive)
    }

    static func clip(_ text: String) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "\n…（结果太长，后面截掉了。缩小范围再查一次）"
    }
}

enum AgentTools {
    static let all: [AgentTool] = BusinessTools.all + CodeTools.all + [NavigationTools.list, NavigationTools.plan]

    /// 当前接口能用的工具：不可信接口拿不到读源码的工具，模型根本看不到它们。
    static func available(_ config: AIConfig) -> [AgentTool] {
        all.filter { !$0.readsSource || config.allowsSource }
    }

    static func named(_ name: String) -> AgentTool? { all.first { $0.name == name } }
}
