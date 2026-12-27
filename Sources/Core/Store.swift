import Foundation

struct UserError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// 数据访问：读写都在这里，界面层不碰 SQL。
final class Store: @unchecked Sendable {
    let db: Database
    let dataDirectory: String

    /// 默认用桌面版的数据目录；开发和测试用 WORKBENCH_DATA_DIR 指向副本。
    static func defaultDirectory() -> String {
        if let override = ProcessInfo.processInfo.environment["WORKBENCH_DATA_DIR"], !override.isEmpty { return override }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("GitWorkbench").path
    }

    init(directory: String = Store.defaultDirectory()) throws {
        dataDirectory = directory
        db = try Database(path: (directory as NSString).appendingPathComponent("workbench.sqlite3"))
        try Schema.migrate(db, now: Clock.stamp())
    }

    // MARK: 设置

    /// 上线后分支先留多少天不提示清理。
    var watchDays: Int { max(0, Int(setting("branch_watch_days")) ?? 14) }

    func setting(_ key: String) -> String {
        (try? db.query("SELECT value FROM app_settings WHERE key=?", [key]).first?.str("value")) ?? ""
    }

    func setSetting(_ key: String, _ value: String) throws {
        try db.execute("INSERT INTO app_settings (key,value) VALUES (?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", [key, value])
    }

    var author: String { setting("git_author") }

    /// 当量目标，默认 300。
    var target: Double { Double(setting("equivalent_target")) ?? 300 }

    // MARK: 项目

    func projects(includeArchived: Bool = false) throws -> [Project] {
        let sql = "SELECT * FROM projects WHERE deleted=0" + (includeArchived ? "" : " AND archived=0") + " ORDER BY sort_order,id"
        return try db.query(sql).map(Project.init(row:))
    }

    // MARK: 需求

    func requirements(projects: [Project]) throws -> [Requirement] {
        let names = Dictionary(uniqueKeysWithValues: try self.projects(includeArchived: true).map { ($0.id, $0.name) })
        let rows = try db.query("SELECT * FROM requirements WHERE deleted=0 ORDER BY release_date,created_at")
        var items = rows.map { Requirement(row: $0, projectName: names[$0.int("project_id")] ?? "已移除项目") }
        let byId = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        var snapshots: [Int: Result<RefSnapshot, Error>] = [:]
        let needed = Set(items.filter { !$0.branchName.isEmpty && $0.closedState.isEmpty }.map(\.projectId)).compactMap { byId[$0] }
        for (project, snapshot) in zip(needed, ConcurrentMap.run(needed, { p in Result { try Workflow.snapshot(p) } })) {
            snapshots[project.id] = snapshot
        }
        var tips: [Int: (repo: String, oid: String)] = [:]
        for index in items.indices {
            var item = items[index]
            if !item.closedState.isEmpty {
                item.stage = .closed
                item.stageReason = "手动标为\(item.closedState)"
                item.presence = .unlinked
            } else if item.branchName.isEmpty {
                item.stage = .todo
                item.stageReason = "还没关联开发分支"
                item.presence = .unlinked
            } else if let project = byId[item.projectId], let snapshot = snapshots[item.projectId] {
                switch snapshot {
                case .success(let refs):
                    let state = Workflow.state(project, branch: item.branchName, snapshot: refs, baseOid: item.baseOid)
                    item.presence = state.presence
                    item.stage = state.isMainline ? .todo : state.stage
                    item.stageReason = state.isMainline ? "关联的是主线分支，换成需求分支" : state.reason
                    item.actions = state.actions
                    if item.shippedOid.isEmpty, !state.isMainline, state.presence == .present,
                       let shipped = shippedPoint(item, project: project, state: state, refs: refs) {
                        freeze(&item, oid: shipped.oid, at: shipped.at)
                    }
                    if !item.shippedOid.isEmpty {
                        // 已封存：固定是已上线；分支上之后的提交另算（记成修复）
                        item.stage = .shipped
                        item.actions = []
                        item.stageReason = "\(item.shippedAt.prefix(10)) 上线，之后分支上的改动不算在这个需求里"
                        if state.presence == .present { tips[index] = (refs.repo, state.oid) }
                        if state.presence == .present, state.oid != item.shippedOid {
                            let count = Git.run(refs.repo, ["rev-list", "--count", item.shippedOid + ".." + state.oid]).output
                            item.reworkCommits = Int(count.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                        }
                    } else if state.presence == .missing {
                        // 上线后分支被清理是常态：沿用上次记录的阶段，并说清楚是记录不是现查。
                        let last = Stage(rawValue: item.storedStage) ?? .todo
                        item.stage = last
                        item.stageReason = last == .shipped ? "分支已清理，按记录是已上线" : "分支没找到，阶段按上次记录（\(last.rawValue)），没法核对"
                    }
                case .failure:
                    item.presence = .unreadable
                    item.stageReason = "仓库读不了，阶段没法核对"
                }
            } else {
                item.presence = .unreadable
                item.stageReason = "项目已停用或移除"
            }
            items[index] = item
        }
        // 修复上线后，原需求的「上线后又有几个提交」要从最后一次上线（原需求或它的修复）往后数，
        // 不然修复一上线、不再算进行中，原需求又拿老的上线点去数，今天页会再提示一遍记修复。
        // 修复自己不再单独提示：后面再有提交，都挂到原需求上算。
        for index in items.indices where items[index].isFix { items[index].reworkCommits = 0 }
        for index in items.indices where !items[index].isFix && items[index].reworkCommits > 0 {
            let parent = items[index]
            guard let tip = tips[index] else { continue }
            let releases = parent.followUpFixes(in: items).filter { !$0.shippedOid.isEmpty }
            if releases.contains(where: { $0.shippedOid == tip.oid }) {
                items[index].reworkCommits = 0
                continue
            }
            for oid in Set(releases.map(\.shippedOid)) where Git.isAncestor(tip.repo, oid, tip.oid) {
                let count = Git.run(tip.repo, ["rev-list", "--count", oid + ".." + tip.oid]).output
                if let remaining = Int(count.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    items[index].reworkCommits = min(items[index].reworkCommits, remaining)
                }
            }
        }
        // 能读到分支时把现查的阶段记下来，分支以后被清理也知道它最后到了哪一步。
        for item in items where item.presence == .present && item.closedState.isEmpty && item.stage.rawValue != item.storedStage {
            try? db.execute("UPDATE requirements SET stage=?,progress=? WHERE id=?",
                            [item.stage.rawValue, item.stage == .shipped ? 100 : 0, item.id])
        }
        return items
    }

    /// 这个需求是不是已经上线过、上线时分支在哪个提交：
    /// - 现查就是已上线 → 当前提交
    /// - 现查不是（上线后又有新提交），但工作台记过这个分支发布到生产的提交，而且那个提交确实在生产分支里、
    ///   是当前分支的祖先、发布发生在需求创建之后 → 用那个提交（修复记录不走这条，它只认现查）
    private func shippedPoint(_ item: Requirement, project: Project, state: WorkState, refs: RefSnapshot) -> (oid: String, at: String)? {
        let row = try? db.query("SELECT delivered_oid,updated_at FROM branch_workflow WHERE project_id=? AND branch_name=?",
                                [project.id, item.branchName]).first
        let delivered = row?.str("delivered_oid") ?? "", at = row?.str("updated_at") ?? ""
        if state.stage == .shipped {
            // 上线时间：工作台记过这次发布就用发布时间；没记过（手动合的）用计划上线日，日子还没到就算今天
            if delivered == state.oid, !at.isEmpty { return (state.oid, at) }
            let today = Clock.dayKey()
            return (state.oid, item.releaseDate <= today ? item.releaseDate + "T00:00:00" + String(Clock.stamp().suffix(6)) : Clock.stamp())
        }
        guard !item.isFix else { return nil }
        guard !delivered.isEmpty, delivered != item.baseOid, at >= item.createdAt,
              let prod = ["refs/remotes/origin/", "refs/heads/"].map({ $0 + project.prodLine }).first(where: { refs.refs[$0] != nil }),
              Git.isAncestor(refs.repo, delivered, prod), Git.isAncestor(refs.repo, delivered, state.oid) else { return nil }
        return (delivered, at)
    }

    private func freeze(_ item: inout Requirement, oid: String, at: String) {
        let changed = (try? db.transaction { () -> Bool in
            try db.execute("UPDATE requirements SET shipped_oid=?,shipped_at=?,stage=?,progress=100 WHERE id=? AND shipped_oid=''",
                           [oid, at, Stage.shipped.rawValue, item.id])
            guard db.changes > 0 else { return false }
            try logEvent(item.id, "已上线，封存在提交 \(oid.prefix(8))；之后分支上的改动另记修复", Clock.stamp())
            return true
        }) ?? false
        if changed { item.shippedOid = oid; item.shippedAt = at }
    }

    /// 在原分支上继续修：新建一条修复记录，挂在原需求下面，从原需求上线的提交往后算。
    @discardableResult
    func createFix(of parent: Requirement, title rawTitle: String, releaseDate: String) throws -> String {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw UserError("填一下修复的标题") }
        guard title.count <= 120 else { throw UserError("标题不能超过 120 个字") }
        try WorkCalendar.validateRelease(releaseDate)
        let id = Store.newRequirementId(), stamp = Clock.stamp()
        try db.transaction {
            guard let row = try db.query("SELECT * FROM requirements WHERE id=? AND deleted=0", [parent.id]).first else { throw UserError("原需求不存在") }
            let shipped = row.str("shipped_oid"), branch = row.str("branch_name")
            guard !shipped.isEmpty, !branch.isEmpty else { throw UserError("原需求还没上线，直接在原需求上继续做就行") }
            let busy = try db.query("SELECT title FROM requirements WHERE project_id=? AND branch_name=? AND deleted=0 AND shipped_oid='' AND closed_state='' AND id<>?",
                                    [row.int("project_id"), branch, parent.id])
            if let other = busy.first { throw UserError("这个分支上已经有一条没上线的记录：\(other.str("title"))") }
            try db.execute("""
                INSERT INTO requirements (id,project_id,title,description,release_date,priority,stage,progress,branch_name,base_branch,base_oid,parent_id,kind,created_at,updated_at)
                VALUES (?,?,?,'',?,'普通','待开发',0,?,'',?,?,?,?,?)
                """, [id, row.int("project_id"), title, releaseDate, branch, shipped, parent.id, Requirement.fixKind, stamp, stamp])
            try logEvent(id, "在原分支 \(branch) 上继续修（从 \(shipped.prefix(8)) 往后算）", stamp)
            try logEvent(parent.id, "上线后在原分支上继续修：\(title)", stamp)
        }
        return id
    }

    func events(for requirementId: String) throws -> [RequirementEvent] {
        try db.query("SELECT id,summary,created_at FROM requirement_events WHERE requirement_id=? ORDER BY id DESC", [requirementId])
            .map { RequirementEvent(id: $0.int("id"), summary: $0.str("summary"), createdAt: $0.str("created_at")) }
    }

    private func logEvent(_ id: String, _ summary: String, _ stamp: String) throws {
        try db.execute("INSERT INTO requirement_events (requirement_id,summary,created_at) VALUES (?,?,?)", [id, summary, stamp])
    }

    func reschedule(_ requirement: Requirement, to date: String) throws {
        try WorkCalendar.validateRelease(date)
        try db.transaction {
            let rows = try db.query("SELECT release_date,start_date FROM requirements WHERE id=? AND deleted=0", [requirement.id])
            guard let row = rows.first else { throw UserError("需求不存在或已删除") }
            let old = row.str("release_date")
            guard old == requirement.releaseDate else { throw UserError("排期刚被改过，刷新后再试") }
            guard date != old else { throw UserError("新日期和原来一样") }
            if !row.str("start_date").isEmpty && date < row.str("start_date") { throw UserError("上线日期不能早于计划开始日期") }
            let stamp = Clock.stamp()
            try db.execute("UPDATE requirements SET release_date=?,updated_at=? WHERE id=?", [date, stamp, requirement.id])
            try logEvent(requirement.id, "调整期限：\(old) → \(date)", stamp)
        }
    }

    func close(_ requirement: Requirement, as state: ClosedState) throws {
        try db.transaction {
            let stamp = Clock.stamp()
            if state == .cancelled {
                guard try db.query("""
                    SELECT 1 FROM requirements WHERE id=? AND project_id=? AND branch_name=? AND deleted=0
                    AND closed_state='' AND shipped_oid='' AND stage<>?
                    """, [requirement.id, requirement.projectId, requirement.branchName, Stage.shipped.rawValue]).first != nil else {
                    throw UserError("需求状态或关联分支已变化，请刷新后再操作")
                }
            }
            try db.execute("UPDATE requirements SET closed_state=?,closed_at=?,updated_at=? WHERE id=? AND deleted=0",
                           [state.rawValue, stamp, stamp, requirement.id])
            try logEvent(requirement.id, "手动标为\(state.rawValue)（当时阶段：\(requirement.stage.rawValue)）", stamp)
        }
    }

    func reopen(_ requirement: Requirement) throws {
        try db.transaction {
            let stamp = Clock.stamp()
            guard let row = try db.query("SELECT project_id,branch_name,stage,shipped_oid FROM requirements WHERE id=? AND deleted=0 AND closed_state<>''", [requirement.id]).first else {
                throw UserError("需求状态已变化，请刷新")
            }
            if row.str("shipped_oid").isEmpty && row.str("stage") != Stage.shipped.rawValue {
                let links = try db.query("SELECT project_id,branch_name FROM requirement_branches WHERE requirement_id=?", [requirement.id])
                for link in [row] + links where !link.str("branch_name").isEmpty {
                    if try Branches.shared(store: self, requirementId: requirement.id, projectId: link.int("project_id"), name: link.str("branch_name")) {
                        throw UserError("分支 " + link.str("branch_name") + " 已关联其他进行中的需求，无法重新打开")
                    }
                }
            }
            try db.execute("UPDATE requirements SET closed_state='',closed_at='',updated_at=? WHERE id=?", [stamp, requirement.id])
            try logEvent(requirement.id, "重新打开", stamp)
        }
    }

    static let closedRetentionDays = 7

    /// 彻底删除关闭满指定天数的需求（连同级联的变更记录与额外分支关联）。
    @discardableResult
    func pruneExpiredClosed(days: Int = Store.closedRetentionDays, now: Date = Date()) throws -> Int {
        guard days >= 0, let cutoff = Clock.calendar.date(byAdding: .day, value: -days, to: now) else { return 0 }
        return try db.transaction {
            let rows = try db.query("SELECT id,closed_at,updated_at FROM requirements WHERE closed_state<>''")
            var removed = 0
            for row in rows {
                let raw = row.str("closed_at").isEmpty ? row.str("updated_at") : row.str("closed_at")
                guard let closedDate = Clock.parseISO(raw) ?? Clock.date(fromKey: raw), closedDate < cutoff else { continue }
                try db.execute("DELETE FROM requirements WHERE id=?", [row.str("id")])
                removed += db.changes
            }
            return removed
        }
    }

    func acknowledgeReminder(_ requirement: Requirement) throws {
        try db.execute("UPDATE requirements SET reminder_ack_for=? WHERE id=?", [requirement.remindAt, requirement.id])
    }
}
