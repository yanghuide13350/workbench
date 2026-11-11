import Foundation

/// 项目管理：添加、编辑、停用、移除（30 天内可恢复）、排序。规则和旧版一致，两边共用数据。
/// 库里的字段名是历史遗留：dev_branch = 测试分支，test_branch = 生产分支，base_branch = 新分支从哪建；
/// prod_branch（master）现在的流程用不到，只保证它和另外两条不重名。
struct ProjectDraft: Sendable {
    var id: Int? = nil
    var name: String
    var path: String
    var testBranch: String       // → dev_branch
    var prodBranch: String       // → test_branch
    var baseBranch: String       // → base_branch
}

struct RemovedProject: Identifiable, Sendable {
    let id: Int
    let name: String
    let path: String
    let deletedAt: String
    var daysLeft: Int {
        guard let date = Clock.parseISO(deletedAt) else { return 30 }
        return max(0, 30 - (Clock.calendar.dateComponents([.day], from: date, to: Date()).day ?? 0))
    }
}

extension Store {
    /// 新加仓库时猜一下分支：有 dev 和 test 就按"dev 测试、test 生产"。
    static func guessBranches(repo: String) -> (test: String, prod: String, base: String) {
        let raw = (try? Git.output(repo, ["for-each-ref", "--format=%(refname:short)", "refs/heads", "refs/remotes/origin"])) ?? ""
        let names = Set(raw.split(separator: "\n").map { $0.hasPrefix("origin/") ? String($0.dropFirst(7)) : String($0) })
        let test = names.contains("dev") ? "dev" : (names.contains("develop") ? "develop" : "dev")
        let prod = names.contains("test") ? "test" : (names.contains("master") ? "master" : (names.contains("main") ? "main" : "test"))
        return (test, prod, prod)
    }

    /// 返回在本机找不到的分支，用来提醒，不阻止保存（可能还没 fetch）。
    static func missingBranches(repo: String, _ names: [String]) -> [String] {
        names.filter { name in
            !Git.run(repo, ["show-ref", "--verify", "--quiet", "refs/heads/" + name]).ok
                && !Git.run(repo, ["show-ref", "--verify", "--quiet", "refs/remotes/origin/" + name]).ok
        }
    }

    private func cleanBranch(_ value: String, _ label: String) throws -> String {
        let name = value.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw UserError("请填写\(label)") }
        guard name.count <= 100, Git.validBranchName(name) else { throw UserError("\(label)名不合法：\(name)") }
        return name
    }

    /// 保存项目，返回本机找不到的分支（提醒用）。
    @discardableResult
    func saveProject(_ draft: ProjectDraft) throws -> [String] {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80 else { throw UserError("项目名称要填，最多 80 个字") }
        let test = try cleanBranch(draft.testBranch, "测试分支")
        let prod = try cleanBranch(draft.prodBranch, "生产分支")
        let base = try cleanBranch(draft.baseBranch, "新分支基线")
        guard test != prod else { throw UserError("测试分支和生产分支不能是同一个") }
        // 旧字段 prod_branch 只要和另外两条不重名
        let legacy = ["master", "main", "release", "prod"].first { $0 != test && $0 != prod } ?? "master"
        try db.transaction {
            if let id = draft.id {
                guard let existing = try db.query("SELECT * FROM projects WHERE id=? AND deleted=0", [id]).first else { throw UserError("项目不存在") }
                let path = draft.path == existing.str("path") ? existing.str("path") : try Git.checkedRepo(draft.path)
                if path != existing.str("path"), try db.query("SELECT 1 FROM projects WHERE path=? AND id<>?", [path, id]).first != nil {
                    throw UserError("这个仓库已经在别的项目里了")
                }
                let keepLegacy = [test, prod].contains(existing.str("prod_branch")) ? legacy : existing.str("prod_branch")
                try db.execute("UPDATE projects SET name=?,path=?,dev_branch=?,test_branch=?,prod_branch=?,base_branch=?,workflow_mode='simple' WHERE id=?",
                               [name, path, test, prod, keepLegacy, base, id])
            } else {
                let path = try Git.checkedRepo(draft.path)
                if let existing = try db.query("SELECT deleted FROM projects WHERE path=?", [path]).first {
                    throw UserError(existing.int("deleted") == 1 ? "这个仓库之前移除过，到下面「已移除」里恢复就行" : "这个仓库已经添加过了")
                }
                let order = (try db.query("SELECT COALESCE(MAX(sort_order),0)+1 AS n FROM projects").first?.int("n")) ?? 1
                try db.execute("INSERT INTO projects (name,path,dev_branch,test_branch,prod_branch,created_at,workflow_mode,base_branch,sort_order) VALUES (?,?,?,?,?,?,'simple',?,?)",
                               [name, path, test, prod, legacy, Clock.stamp(), base, order])
            }
        }
        let repo = (try? Git.checkedRepo(draft.path)) ?? draft.path
        return Store.missingBranches(repo: repo, Array(Set([test, prod, base])))
    }

    func setArchived(_ id: Int, _ archived: Bool) throws {
        try db.execute("UPDATE projects SET archived=? WHERE id=? AND deleted=0", [archived ? 1 : 0, id])
    }

    /// 移除：退出扫描和统计，30 天内能恢复；到期才删工作台里的记录。Git 仓库文件始终不动。
    func removeProject(_ id: Int) throws {
        try db.execute("UPDATE projects SET deleted=1,deleted_at=? WHERE id=?", [Clock.stamp(), id])
    }

    func restoreProject(_ id: Int) throws {
        try db.execute("UPDATE projects SET deleted=0,deleted_at='' WHERE id=? AND deleted=1", [id])
    }

    func removedProjects() throws -> [RemovedProject] {
        try db.query("SELECT id,name,path,deleted_at FROM projects WHERE deleted=1 ORDER BY deleted_at DESC").map {
            RemovedProject(id: $0.int("id"), name: $0.str("name").replacingOccurrences(of: "  ", with: " "), path: $0.str("path"), deletedAt: $0.str("deleted_at"))
        }
    }

    /// 排序：按给定顺序重排，沿用原来的 sort_order 槽位。
    func reorderProjects(_ ids: [Int]) throws {
        try db.transaction {
            let rows = try db.query("SELECT id,sort_order FROM projects WHERE deleted=0 ORDER BY sort_order,id")
            guard Set(rows.map { $0.int("id") }) == Set(ids), rows.count == ids.count else { throw UserError("项目列表变了，刷新后再排") }
            let slots = rows.map { $0.int("sort_order") }.sorted()
            for (slot, id) in zip(slots, ids) { try db.execute("UPDATE projects SET sort_order=? WHERE id=?", [slot, id]) }
        }
    }
}
