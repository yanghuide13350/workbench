import Foundation

/// 新建 / 编辑需求、关联分支。规则与 Python 版 requirement_service.save / branch 一致。
struct RequirementDraft: Sendable {
    var id: String? = nil
    var projectId: Int
    var title: String
    var description: String = ""
    var releaseDate: String
    var startDate: String = ""
    var branchExplanation: String = ""
}

enum BranchLink: Sendable, Equatable {
    case none
    case existing(String)
    case new(name: String, base: String)
}

extension Store {
    func project(_ id: Int) throws -> Project {
        guard let row = try db.query("SELECT * FROM projects WHERE id=? AND deleted=0", [id]).first else {
            throw UserError("项目不存在")
        }
        return Project(row: row)
    }

    /// 本机的分支名（本地 + origin），主线排前面，用于选择基准和已有分支。
    func branchNames(_ project: Project) throws -> [String] {
        let repo = try Git.checkedRepo(project.path)
        let raw = try Git.output(repo, ["for-each-ref", "--sort=-committerdate", "--format=%(refname)", "refs/heads", "refs/remotes/origin"])
        var seen = Set<String>(), names: [String] = []
        for line in raw.split(separator: "\n") {
            var name = String(line)
            if name.hasPrefix("refs/heads/") { name.removeFirst(11) }
            else if name.hasPrefix("refs/remotes/origin/") { name.removeFirst(20) } else { continue }
            if name == "HEAD" || !seen.insert(name).inserted { continue }
            names.append(name)
        }
        let mains = [project.baseBranch, project.testLine, project.prodLine].filter(seen.contains)
        return Array(NSOrderedSet(array: mains + names.filter { !mains.contains($0) })) as! [String]
    }

    static func suggestedBranchName(requirementId: String, date: Date = Date()) -> String {
        "feature/" + Clock.dayKey(date).replacingOccurrences(of: "-", with: "") + "-" + requirementId
    }

    static func newRequirementId() -> String {
        String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12))
    }

    private func clean(_ value: String, _ label: String, _ limit: Int, required: Bool = false) throws -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if required && text.isEmpty { throw UserError("请填写\(label)") }
        if text.count > limit { throw UserError("\(label)不能超过 \(limit) 个字") }
        return text
    }

    /// 保存需求，返回需求编号。新建时可以顺手建分支或关联已有分支。
    @discardableResult
    func saveRequirement(_ draft: RequirementDraft, link: BranchLink = .none) throws -> (id: String, warning: String?) {
        let title = try clean(draft.title, "需求标题", 120, required: true)
        let description = try clean(draft.description, "需求说明", 4000)
        let explanation = try clean(draft.branchExplanation, "分支说明", 500)
        guard draft.projectId > 0 else { throw UserError("请选择所属项目") }
        try WorkCalendar.validateRelease(draft.releaseDate)
        if !draft.startDate.isEmpty && draft.startDate > draft.releaseDate { throw UserError("开始日期不能晚于上线日期") }
        let project = try self.project(draft.projectId)
        let stamp = Clock.stamp()
        let id = draft.id ?? Store.newRequirementId()

        try db.transaction {
            if let existingId = draft.id {
                guard let old = try db.query("SELECT * FROM requirements WHERE id=? AND deleted=0", [existingId]).first else {
                    throw UserError("需求不存在")
                }
                if old.int("project_id") != draft.projectId {
                    if project.archived { throw UserError("这个项目已停用，先恢复项目") }
                    if !old.str("branch_name").isEmpty { throw UserError("已经关联分支的需求不能换项目") }
                }
                let fields: [(String, String, String)] = [
                    ("title", "标题", title), ("description", "需求说明", description), ("release_date", "计划上线", draft.releaseDate),
                    ("start_date", "计划开始", draft.startDate), ("branch_explanation", "分支说明", explanation),
                ]
                var changes = fields.filter { old.str($0.0) != $0.2 }.map { "\($0.1)：\(old.str($0.0).isEmpty ? "未设置" : old.str($0.0)) → \($0.2.isEmpty ? "未设置" : $0.2)" }
                if old.int("project_id") != draft.projectId { changes.append("所属项目 → \(project.name)") }
                if !changes.isEmpty {
                    try db.execute("UPDATE requirements SET title=?,description=?,release_date=?,start_date=?,branch_explanation=?,project_id=?,updated_at=? WHERE id=?",
                                   [title, description, draft.releaseDate, draft.startDate, explanation, draft.projectId, stamp, existingId])
                    try db.execute("INSERT INTO requirement_events (requirement_id,summary,created_at) VALUES (?,?,?)", [existingId, changes.joined(separator: "；"), stamp])
                }
            } else {
                if project.archived { throw UserError("这个项目已停用，先恢复项目") }
                try db.execute("""
                    INSERT INTO requirements (id,project_id,title,description,release_date,priority,stage,progress,start_date,branch_explanation,created_at,updated_at)
                    VALUES (?,?,?,?,?,'普通','待开发',0,?,?,?,?)
                    """, [id, draft.projectId, title, description, draft.releaseDate, draft.startDate, explanation, stamp, stamp])
                try db.execute("INSERT INTO requirement_events (requirement_id,summary,created_at) VALUES (?,?,?)", [id, "创建需求", stamp])
            }
            // 已有分支只更新本地数据库，可以和需求一起保存或回滚。
            if case .existing = link {
                try updateBranchLink(requirementId: id, link)
            }
        }
        // 建新分支会写入 Git，失败时保留需求，可以在详情里重新操作。
        if case .new = link {
            do { try linkBranch(requirementId: id, link) }
            catch { return (id, "需求已保存，但分支没建成：\(error.localizedDescription)") }
        }
        return (id, nil)
    }

    /// 关联已有分支或新建分支。新建时记下基准提交，阶段判断和报表都靠它排除继承来的历史。
    func linkBranch(requirementId: String, _ link: BranchLink, replacing expected: String? = nil) throws {
        try db.transaction {
            try updateBranchLink(requirementId: requirementId, link, replacing: expected)
        }
    }

    private func updateBranchLink(requirementId: String, _ link: BranchLink, replacing expected: String? = nil) throws {
        guard let req = try db.query("SELECT * FROM requirements WHERE id=? AND deleted=0", [requirementId]).first else {
            throw UserError("需求不存在")
        }
        let previous = req.str("branch_name")
        if let expected { guard expected == previous else { throw UserError("分支关联刚被改过，刷新后再试") } }
        else if !previous.isEmpty { throw UserError("这个需求已经关联了分支") }
        let project = try self.project(req.int("project_id"))
        if project.archived { throw UserError("这个项目已停用，先恢复项目") }
        let stamp = Clock.stamp()
        func event(_ summary: String) throws {
            try db.execute("INSERT INTO requirement_events (requirement_id,summary,created_at) VALUES (?,?,?)", [requirementId, summary, stamp])
        }
        switch link {
        case .none:
            guard !previous.isEmpty else { return }
            try db.execute("UPDATE requirements SET branch_name='',base_branch='',base_oid='',updated_at=? WHERE id=?", [stamp, requirementId])
            try event("解除分支关联：\(previous) → 未关联")
        case .existing(let rawName):
            let name = rawName.trimmingCharacters(in: .whitespaces)
            guard Git.validBranchName(name) else { throw UserError("分支名不合法") }
            guard name != previous else { throw UserError("和现在关联的是同一个分支") }
            guard !project.mainlines.contains(name) else { throw UserError("不能关联主线分支，选一个需求分支") }
            let repo = try Git.checkedRepo(project.path)
            let refs = Set(try Git.output(repo, ["for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes/origin"]).split(separator: "\n").map(String.init))
            guard refs.contains("refs/heads/" + name) || refs.contains("refs/remotes/origin/" + name) else {
                throw UserError("本机没有这个分支，重新选一个")
            }
            let others = try db.query("SELECT title,stage,closed_state FROM requirements WHERE project_id=? AND branch_name=? AND deleted=0 AND id<>?",
                                      [project.id, name, requirementId])
            if let busy = others.first(where: { $0.str("stage") != Stage.shipped.rawValue && $0.str("closed_state").isEmpty }) {
                throw UserError("这个分支已经挂在进行中的需求上：\(busy.str("title"))")
            }
            try db.execute("UPDATE requirements SET branch_name=?,base_branch='',base_oid='',updated_at=? WHERE id=?", [name, stamp, requirementId])
            try event(previous.isEmpty ? "关联已有分支：\(name)" : "更换分支关联：\(previous) → \(name)")
        case .new(let rawName, let base):
            let name = rawName.trimmingCharacters(in: .whitespaces)
            guard Git.validBranchName(name) else { throw UserError("分支名不合法：不能有空格、~ ^ : ? * [ 等字符，也不能以 - 开头") }
            let repo = try Git.checkedRepo(project.path)
            let refs = Set(try Git.output(repo, ["for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes/origin"]).split(separator: "\n").map(String.init))
            if refs.contains("refs/heads/" + name) || refs.contains("refs/remotes/origin/" + name) { throw UserError("分支名已经有了，换一个") }
            guard let baseRef = ["refs/heads/" + base, "refs/remotes/origin/" + base].first(where: refs.contains) else {
                throw UserError("基准分支 \(base) 在本机不存在")
            }
            let oid = try Git.output(repo, ["rev-parse", "--verify", baseRef + "^{commit}"]).trimmingCharacters(in: .whitespacesAndNewlines)
            // 只建引用，不切换工作区，也不推送。
            try Git.output(repo, ["branch", "--", name, oid])
            do {
                try db.execute("UPDATE requirements SET branch_name=?,base_branch=?,base_oid=?,updated_at=? WHERE id=?", [name, base, oid, stamp, requirementId])
                try event(previous.isEmpty ? "创建并关联分支：\(name)（从 \(base) \(oid.prefix(8))）" : "创建并更换分支：\(previous) → \(name)")
            } catch {
                _ = Git.run(repo, ["update-ref", "-d", "refs/heads/" + name, oid])
                throw error
            }
        }
    }
}

struct RequirementCommit: Sendable {
    let hash: String
    let shortHash: String
    let subject: String
    let date: Date
}

extension Requirement {
    func commits(in path: String) throws -> [RequirementCommit] {
        guard !branchName.isEmpty, Clock.parseISO(createdAt) != nil else { return [] }
        let repo = try Git.checkedRepo(path)
        let end: String
        if !shippedOid.isEmpty {
            end = shippedOid
        } else {
            let local = "refs/heads/" + branchName
            end = Git.run(repo, ["show-ref", "--verify", "--quiet", local]).ok ? local : "refs/remotes/origin/" + branchName
        }
        let range = baseOid.isEmpty ? end : baseOid + ".." + end
        let output = try Git.output(repo, ["log", "--no-merges", "-50", "--after=" + createdAt,
                                         "--format=%H%x00%h%x00%cI%x00%s", "--end-of-options", range, "--"])
        return output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\0", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count == 4, let date = Clock.parseISO(String(fields[2])) else { return nil }
            return RequirementCommit(hash: String(fields[0]), shortHash: String(fields[1]), subject: String(fields[3]), date: date)
        }
    }
}
