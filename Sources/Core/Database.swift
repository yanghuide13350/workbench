import Foundation
import SQLite3

/// 与 Python 版共用同一个 workbench.sqlite3：只加表、加列，不删不改旧结构。
enum DBValue: Equatable {
    case int(Int64), real(Double), text(String), null
}

typealias Row = [String: DBValue]

extension Dictionary where Key == String, Value == DBValue {
    func str(_ key: String) -> String {
        switch self[key] {
        case .text(let s)?: return s
        case .int(let i)?: return String(i)
        case .real(let d)?: return String(d)
        default: return ""
        }
    }
    func int(_ key: String) -> Int {
        switch self[key] {
        case .int(let i)?: return Int(i)
        case .real(let d)?: return Int(d)
        case .text(let s)?: return Int(s) ?? 0
        default: return 0
        }
    }
}

struct DatabaseError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class Database: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    let path: String

    init(path: String) throws {
        self.path = path
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            throw DatabaseError(message: "打不开数据库：\(path)")
        }
        sqlite3_busy_timeout(handle, 5000)
        try execute("PRAGMA foreign_keys = ON")
        chmod(path, 0o600)
    }

    deinit { sqlite3_close(handle) }

    private func prepare(_ sql: String, _ params: [Any?]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError(message: String(cString: sqlite3_errmsg(handle)))
        }
        for (offset, value) in params.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case nil: sqlite3_bind_null(statement, index)
            case let v as Int: sqlite3_bind_int64(statement, index, Int64(v))
            case let v as Int64: sqlite3_bind_int64(statement, index, v)
            case let v as Bool: sqlite3_bind_int64(statement, index, v ? 1 : 0)
            case let v as Double: sqlite3_bind_double(statement, index, v)
            case let v as String: sqlite3_bind_text(statement, index, v, -1, SQLITE_TRANSIENT)
            default: sqlite3_bind_text(statement, index, String(describing: value!), -1, SQLITE_TRANSIENT)
            }
        }
        return statement
    }

    @discardableResult
    func query(_ sql: String, _ params: [Any?] = []) throws -> [Row] {
        lock.lock(); defer { lock.unlock() }
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        var rows: [Row] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw DatabaseError(message: String(cString: sqlite3_errmsg(handle))) }
            var row: Row = [:]
            for column in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, column))
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: row[name] = .int(sqlite3_column_int64(statement, column))
                case SQLITE_FLOAT: row[name] = .real(sqlite3_column_double(statement, column))
                case SQLITE_NULL: row[name] = .null
                default:
                    if let text = sqlite3_column_text(statement, column) { row[name] = .text(String(cString: text)) }
                    else { row[name] = .null }
                }
            }
            rows.append(row)
        }
        return rows
    }

    func execute(_ sql: String, _ params: [Any?] = []) throws {
        try query(sql, params)
    }

    func executeScript(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var error: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &error) != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "数据库执行失败"
            sqlite3_free(error)
            throw DatabaseError(message: message)
        }
    }

    /// BEGIN IMMEDIATE：重复点击和并发写入串行化。
    func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try executeScript("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try executeScript("COMMIT")
            return value
        } catch {
            try? executeScript("ROLLBACK")
            throw error
        }
    }

    /// 上一条写语句改了几行（在同一个事务里调用才准）。
    var changes: Int {
        lock.lock(); defer { lock.unlock() }
        return Int(sqlite3_changes(handle))
    }

    func columns(of table: String) throws -> Set<String> {
        Set(try query("PRAGMA table_info(\(table))").map { $0.str("name") })
    }

    /// 在线备份：用于导出快照和开发期复制数据。
    func backup(to destination: String) throws {
        lock.lock(); defer { lock.unlock() }
        var target: OpaquePointer?
        guard sqlite3_open(destination, &target) == SQLITE_OK else { throw DatabaseError(message: "无法创建备份文件") }
        defer { sqlite3_close(target) }
        guard let backup = sqlite3_backup_init(target, "main", handle, "main") else {
            throw DatabaseError(message: "备份初始化失败")
        }
        sqlite3_backup_step(backup, -1)
        guard sqlite3_backup_finish(backup) == SQLITE_OK else { throw DatabaseError(message: "备份失败") }
    }
}

enum Schema {
    /// 新装时建出与 Python 版一致的表，再补 v2 新列；已有数据库只做加法。
    static func migrate(_ db: Database, now: String) throws {
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS projects (
            id INTEGER PRIMARY KEY, name TEXT NOT NULL, path TEXT NOT NULL UNIQUE,
            dev_branch TEXT NOT NULL DEFAULT 'dev', test_branch TEXT NOT NULL DEFAULT 'test',
            prod_branch TEXT NOT NULL DEFAULT 'master', created_at TEXT NOT NULL,
            archived INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0,
            sort_order INTEGER NOT NULL DEFAULT 0, workflow_mode TEXT NOT NULL DEFAULT 'simple',
            base_branch TEXT NOT NULL DEFAULT 'test', deleted_at TEXT NOT NULL DEFAULT '');
        CREATE TABLE IF NOT EXISTS branch_notes (
            project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
            branch_name TEXT NOT NULL, purpose TEXT NOT NULL DEFAULT '', work_stage TEXT NOT NULL DEFAULT '',
            keep_reason TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL, PRIMARY KEY (project_id, branch_name));
        CREATE TABLE IF NOT EXISTS requirements (
            id TEXT PRIMARY KEY, project_id INTEGER NOT NULL REFERENCES projects(id),
            title TEXT NOT NULL, description TEXT NOT NULL DEFAULT '', release_date TEXT NOT NULL,
            priority TEXT NOT NULL DEFAULT '普通', stage TEXT NOT NULL DEFAULT '待开发',
            progress INTEGER NOT NULL DEFAULT 0, blocked TEXT NOT NULL DEFAULT '',
            branch_name TEXT NOT NULL DEFAULT '', base_branch TEXT NOT NULL DEFAULT '',
            base_oid TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
            deleted INTEGER NOT NULL DEFAULT 0, branch_explanation TEXT NOT NULL DEFAULT '',
            start_date TEXT NOT NULL DEFAULT '', remind_at TEXT NOT NULL DEFAULT '',
            reminder_ack_for TEXT NOT NULL DEFAULT '', deleted_at TEXT NOT NULL DEFAULT '');
        CREATE TABLE IF NOT EXISTS requirement_events (
            id INTEGER PRIMARY KEY, requirement_id TEXT NOT NULL REFERENCES requirements(id) ON DELETE CASCADE,
            summary TEXT NOT NULL, created_at TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS app_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS release_notes (
            id TEXT PRIMARY KEY, project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
            repository_name TEXT NOT NULL, branch_name TEXT NOT NULL, target_branch TEXT NOT NULL,
            base_oid TEXT NOT NULL, source_oid TEXT NOT NULL, merged_oid TEXT NOT NULL,
            context_json TEXT NOT NULL, content TEXT NOT NULL, revision INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS branch_workflow (
            project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
            branch_name TEXT NOT NULL, tested_oid TEXT NOT NULL DEFAULT '',
            deployed_oid TEXT NOT NULL DEFAULT '', submitted_oid TEXT NOT NULL DEFAULT '',
            delivered_oid TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL,
            PRIMARY KEY (project_id, branch_name));
        """)
        try db.execute("INSERT OR IGNORE INTO app_settings (key,value) VALUES ('git_author','')")
        // v2：需求手动关闭（完成 / 搁置 / 取消）。旧版本读不到这两列也不受影响。
        let requirementColumns = try db.columns(of: "requirements")
        if !requirementColumns.contains("closed_state") {
            try db.execute("ALTER TABLE requirements ADD COLUMN closed_state TEXT NOT NULL DEFAULT ''")
        }
        if !requirementColumns.contains("closed_at") {
            try db.execute("ALTER TABLE requirements ADD COLUMN closed_at TEXT NOT NULL DEFAULT ''")
        }
        // v2.1：上线封存和修复记录。上线后在原分支上继续修，原需求不再被算成延期。
        for (column, type) in [("shipped_oid", "TEXT NOT NULL DEFAULT ''"), ("shipped_at", "TEXT NOT NULL DEFAULT ''"),
                               ("parent_id", "TEXT NOT NULL DEFAULT ''"), ("kind", "TEXT NOT NULL DEFAULT ''")]
            where !requirementColumns.contains(column) {
            try db.execute("ALTER TABLE requirements ADD COLUMN \(column) \(type)")
        }
        try db.execute("INSERT OR IGNORE INTO app_settings (key,value) VALUES ('branch_watch_days','14')")
        // v2：一个需求挂多个仓库分支。旧的 requirements.branch_name 仍是主分支，额外分支放这里。
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS requirement_branches (
            requirement_id TEXT NOT NULL REFERENCES requirements(id) ON DELETE CASCADE,
            project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
            branch_name TEXT NOT NULL, base_oid TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL,
            PRIMARY KEY (requirement_id, project_id, branch_name));
        """)
        let noteColumns = try db.columns(of: "release_notes")
        for column in ["detail_content", "requirement_id", "evidence"] where !noteColumns.contains(column) {
            try db.execute("ALTER TABLE release_notes ADD COLUMN \(column) TEXT NOT NULL DEFAULT ''")
        }
        for column in ["delivery_base", "delivery_merge"] where !requirementColumns.contains(column) {
            try db.execute("ALTER TABLE requirements ADD COLUMN \(column) TEXT NOT NULL DEFAULT ''")
        }
        // 助手：对话和操作记录
        try AgentJournal.migrate(db)
        // 导航：自定义工作网址与双环境入口
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS quick_links (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            group_name TEXT NOT NULL DEFAULT '常用工具',
            url TEXT NOT NULL DEFAULT '',
            prod_url TEXT NOT NULL DEFAULT '',
            note TEXT NOT NULL DEFAULT '',
            icon TEXT NOT NULL DEFAULT '',
            color TEXT NOT NULL DEFAULT '',
            pinned INTEGER NOT NULL DEFAULT 0,
            sort_order INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        """)
        let linkColumns = try db.columns(of: "quick_links")
        for (column, type) in [("custom_icon", "TEXT NOT NULL DEFAULT ''"), ("project_ids", "TEXT NOT NULL DEFAULT ''")]
            where !linkColumns.contains(column) {
            try db.execute("ALTER TABLE quick_links ADD COLUMN \(column) \(type)")
        }
    }
}
