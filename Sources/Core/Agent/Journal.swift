import Foundation

/// 助手的对话和操作记录，存在工作台的数据库里。
/// - agent_conversations / agent_messages：对话内容，重开应用可以接着看
/// - agent_steps：每次工具调用（调了什么、参数、结果摘要、耗时），随时能查它干了什么
/// 保留期由 app_settings.agent_history_days 决定，默认 30 天，0 表示永久保留。
enum AgentJournal {
    static let retentionKey = "agent_history_days"

    static func migrate(_ db: Database) throws {
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS agent_conversations (
            id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS agent_messages (
            id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL REFERENCES agent_conversations(id) ON DELETE CASCADE,
            seq INTEGER NOT NULL, role TEXT NOT NULL, payload TEXT NOT NULL, created_at TEXT NOT NULL);
        CREATE INDEX IF NOT EXISTS agent_messages_conversation ON agent_messages(conversation_id, seq);
        CREATE TABLE IF NOT EXISTS agent_steps (
            id INTEGER PRIMARY KEY, conversation_id TEXT NOT NULL REFERENCES agent_conversations(id) ON DELETE CASCADE,
            tool TEXT NOT NULL, arguments TEXT NOT NULL, summary TEXT NOT NULL, ok INTEGER NOT NULL,
            sensitive INTEGER NOT NULL, duration_ms INTEGER NOT NULL, created_at TEXT NOT NULL);
        """)
        try db.execute("INSERT OR IGNORE INTO app_settings (key,value) VALUES (?,'30')", [retentionKey])
    }

    struct Conversation: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let updatedAt: String
    }

    struct Step: Identifiable, Hashable, Sendable {
        let id: Int
        let tool: String
        let arguments: String
        let summary: String
        let ok: Bool
        let sensitive: Bool
        let durationMs: Int
        let createdAt: String
    }

    static func retentionDays(_ store: Store) -> Int { max(0, Int(store.setting(retentionKey)) ?? 30) }

    static func create(_ store: Store, title: String) throws -> String {
        let id = UUID().uuidString, stamp = Clock.stamp()
        try store.db.execute("INSERT INTO agent_conversations (id,title,created_at,updated_at) VALUES (?,?,?,?)",
                             [id, String(title.prefix(60)), stamp, stamp])
        return id
    }

    static func append(_ store: Store, conversation: String, _ message: AgentMessage) throws {
        let payload = String(decoding: try JSONEncoder().encode(message), as: UTF8.self)
        try store.db.transaction {
            let seq = (try store.db.query("SELECT COALESCE(MAX(seq),0)+1 AS n FROM agent_messages WHERE conversation_id=?", [conversation]).first?.int("n")) ?? 1
            try store.db.execute("INSERT OR REPLACE INTO agent_messages (id,conversation_id,seq,role,payload,created_at) VALUES (?,?,?,?,?,?)",
                                 [message.id, conversation, seq, message.role.rawValue, payload, message.createdAt])
            try store.db.execute("UPDATE agent_conversations SET updated_at=? WHERE id=?", [Clock.stamp(), conversation])
        }
    }

    static func messages(_ store: Store, conversation: String) throws -> [AgentMessage] {
        try store.db.query("SELECT payload FROM agent_messages WHERE conversation_id=? ORDER BY seq", [conversation]).compactMap {
            try? JSONDecoder().decode(AgentMessage.self, from: Data($0.str("payload").utf8))
        }
    }

    static func conversations(_ store: Store, limit: Int = 50) throws -> [Conversation] {
        try store.db.query("SELECT id,title,updated_at FROM agent_conversations ORDER BY updated_at DESC LIMIT ?", [limit]).map {
            Conversation(id: $0.str("id"), title: $0.str("title"), updatedAt: $0.str("updated_at"))
        }
    }

    static func delete(_ store: Store, conversation: String) throws {
        try store.db.execute("DELETE FROM agent_conversations WHERE id=?", [conversation])
    }

    static func logStep(_ store: Store, conversation: String, tool: String, arguments: String, output: ToolOutput?, error: String?, durationMs: Int) {
        try? store.db.execute("""
            INSERT INTO agent_steps (conversation_id,tool,arguments,summary,ok,sensitive,duration_ms,created_at) VALUES (?,?,?,?,?,?,?,?)
            """, [conversation, tool, String(arguments.prefix(2000)), output?.summary ?? error ?? "", error == nil,
                  output?.sensitive ?? false, durationMs, Clock.stamp()])
    }

    static func steps(_ store: Store, conversation: String) throws -> [Step] {
        try store.db.query("SELECT * FROM agent_steps WHERE conversation_id=? ORDER BY id", [conversation]).map {
            Step(id: $0.int("id"), tool: $0.str("tool"), arguments: $0.str("arguments"), summary: $0.str("summary"),
                 ok: $0.int("ok") != 0, sensitive: $0.int("sensitive") != 0, durationMs: $0.int("duration_ms"), createdAt: $0.str("created_at"))
        }
    }

    /// 删掉超过保留期的对话（按最后更新时间算）。返回删了几个。
    @discardableResult
    static func purge(_ store: Store, now: Date = Date()) -> Int {
        let days = retentionDays(store)
        guard days > 0, let cutoff = Clock.calendar.date(byAdding: .day, value: -days, to: now) else { return 0 }
        let stale = (try? store.db.query("SELECT id,updated_at FROM agent_conversations")) ?? []
        let ids = stale.filter { (Clock.parseISO($0.str("updated_at")) ?? now) < cutoff }.map { $0.str("id") }
        for id in ids { try? delete(store, conversation: id) }
        return ids.count
    }
}
