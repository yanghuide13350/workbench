import Foundation

/// 仓库页：分支事实、分类、删除、回收站、同步远端。
/// 分类互斥，一个分支只落在一类里；"多久没动"只是属性，用来筛选，不再单独算一类。
enum BranchCategory: String, CaseIterable, Sendable {
    case cleanable = "可清理"
    case watching = "观察中"
    case orphan = "无主"
    case active = "进行中"
    case kept = "保留"
    case inUse = "正在用"
    case mainline = "主线"

    /// 能勾选删除的分类：可清理的，和你确定没用了的观察中分支（观察期只是提醒，不是禁止）。
    var deletable: Bool { self == .cleanable || self == .watching }

    var hint: String {
        switch self {
        case .cleanable: return "提交已经合进生产分支，过了观察期，可以删"
        case .watching: return "需求刚上线，先留着，线上有问题可以在原分支上继续修；确定没用了也可以删"
        case .orphan: return "没进生产分支、没挂需求、60 天以上没动，看看是继续做还是删"
        case .active: return "挂着进行中的需求，或者最近 60 天还在动"
        case .kept: return "填了保留原因、标了保留 / 暂停，或者是发布留档"
        case .inUse: return "某个工作区正检出着"
        case .mainline: return "项目配置的测试、生产、基线分支"
        }
    }
}

struct BranchInfo: Identifiable, Hashable, Sendable {
    var id: String { "\(projectId)\0\(name)" }
    let projectId: Int
    let projectName: String
    let name: String
    let localOid: String?
    let remoteOid: String?
    let modified: Date?
    let subject: String
    let daysIdle: Int?
    let sync: String
    let checkedOut: Bool
    let inTest: Bool?
    let inProd: Bool?
    let stage: Stage
    let isMainline: Bool
    let category: BranchCategory
    let purpose: String
    let keepReason: String
    let workStage: String
    let requirementTitle: String?

    var tipOid: String { remoteOid ?? localOid ?? "" }
    var location: String { localOid != nil && remoteOid != nil ? "本地 + 远端" : (localOid != nil ? "仅本地" : "仅远端") }
}

struct RecoveryItem: Identifiable, Hashable, Sendable {
    var id: String { "\(projectId)\0\(ref)" }
    let projectId: Int
    let projectName: String
    let branchName: String       // 旧版删除的没记名字，为空
    let ref: String
    let oid: String
    let subject: String
    let deletedAt: String
    let scope: String
}

enum Branches {
    static func ensureTable(_ db: Database) throws {
        try db.executeScript("""
        CREATE TABLE IF NOT EXISTS branch_recovery (
            ref TEXT NOT NULL, project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
            branch_name TEXT NOT NULL, oid TEXT NOT NULL, scope TEXT NOT NULL, deleted_at TEXT NOT NULL,
            restored_at TEXT NOT NULL DEFAULT '', PRIMARY KEY (project_id, ref));
        """)
    }

    // MARK: 扫描

    static func scan(store: Store, project: Project) throws -> [BranchInfo] {
        let repo = try Git.checkedRepo(project.path)
        let snapshot = try Workflow.snapshot(project)
        let raw = try Git.output(repo, ["for-each-ref", "--format=%(refname)%00%(objectname)%00%(committerdate:iso8601)%00%(subject)", "refs/heads", "refs/remotes/origin"])
        var local: [String: (String, String, String)] = [:], remote: [String: (String, String, String)] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "\0", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 4 else { continue }
            if parts[0].hasPrefix("refs/heads/") { local[String(parts[0].dropFirst(11))] = (parts[1], parts[2], parts[3]) }
            else if parts[0].hasPrefix("refs/remotes/origin/"), parts[0] != "refs/remotes/origin/HEAD" {
                remote[String(parts[0].dropFirst(20))] = (parts[1], parts[2], parts[3])
            }
        }
        let checkedOut = Set(try Git.output(repo, ["worktree", "list", "--porcelain"]).split(separator: "\n")
            .filter { $0.hasPrefix("branch refs/heads/") }.map { String($0.dropFirst(18)) })
        var notes: [String: Row] = [:]
        for row in try store.db.query("SELECT * FROM branch_notes WHERE project_id=?", [project.id]) { notes[row.str("branch_name")] = row }
        var openReqs: [String: String] = [:], anyReqs: [String: String] = [:], shippedAt: [String: String] = [:]
        for row in try store.db.query("SELECT title,branch_name,stage,closed_state,shipped_at FROM requirements WHERE project_id=? AND deleted=0 AND branch_name<>''", [project.id]) {
            anyReqs[row.str("branch_name")] = row.str("title")
            let at = row.str("shipped_at")
            if !at.isEmpty, at > (shippedAt[row.str("branch_name")] ?? "") { shippedAt[row.str("branch_name")] = at }
            if row.str("stage") != Stage.shipped.rawValue && row.str("closed_state").isEmpty { openReqs[row.str("branch_name")] = row.str("title") }
        }
        let today = Clock.calendar.startOfDay(for: Date())
        let watchFrom = Clock.addDays(Clock.dayKey(), -store.watchDays)
        var result: [BranchInfo] = []
        for name in Set(local.keys).union(remote.keys) {
            let l = local[name], r = remote[name]
            let latest = r ?? l!
            let modified = Clock.parseISO(latest.1)
            let idle = modified.map { max(0, Clock.calendar.dateComponents([.day], from: Clock.calendar.startOfDay(for: $0), to: today).day ?? 0) }
            let sync: String = {
                guard let l, let r else { return l != nil ? "仅本地" : "仅远端" }
                if l.0 == r.0 { return "本地和远端一致" }
                if Git.isAncestor(repo, l.0, r.0) { return "本地落后远端" }
                if Git.isAncestor(repo, r.0, l.0) { return "本地领先远端" }
                return "本地和远端分叉了"
            }()
            let state = Workflow.state(project, branch: name, snapshot: snapshot)
            let note = notes[name]
            let keep = note?.str("keep_reason") ?? "", work = note?.str("work_stage") ?? ""
            let archive = name.hasPrefix(project.prodBranch + "_") || name.hasPrefix("release/")
            // 常见主线名一律当主线，就算项目配置里没写（和报表排除的范围一致）
            let mainline = project.mainlines.contains(name) || ["main", "master", "dev", "test"].contains(name)
            let category: BranchCategory = {
                if mainline { return .mainline }
                if !keep.isEmpty || ["保留", "暂停"].contains(work) || archive { return .kept }
                if checkedOut.contains(name) { return .inUse }
                if openReqs[name] != nil { return .active }
                // 上线没多久的先观察：线上有问题还要在原分支上继续修
                if state.inProd == true, let at = shippedAt[name], String(at.prefix(10)) > watchFrom { return .watching }
                if state.inProd == true { return .cleanable }
                if let idle, idle >= 60 { return .orphan }
                return .active
            }()
            result.append(BranchInfo(projectId: project.id, projectName: project.name, name: name, localOid: l?.0, remoteOid: r?.0,
                                     modified: modified, subject: latest.2, daysIdle: idle, sync: sync, checkedOut: checkedOut.contains(name),
                                     inTest: state.inTest, inProd: state.inProd, stage: state.isMainline ? .todo : state.stage,
                                     isMainline: mainline, category: category,
                                     purpose: note?.str("purpose") ?? "", keepReason: keep, workStage: work,
                                     requirementTitle: openReqs[name] ?? anyReqs[name]))
        }
        return result.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
    }

    static func recentCommits(project: Project, branch: BranchInfo) throws -> [(sha: String, subject: String, author: String, date: String)] {
        let ref = branch.localOid != nil ? "refs/heads/" + branch.name : "refs/remotes/origin/" + branch.name
        let output = try Git.output(project.path, ["log", "-20", "--date-order", "--format=%H%x00%an%x00%cI%x00%s%x00", ref, "--"])
        let fields = output.components(separatedBy: "\0")
        var commits: [(String, String, String, String)] = []
        var i = 0
        while i + 4 < fields.count {
            commits.append((fields[i].trimmingCharacters(in: .whitespacesAndNewlines), fields[i + 3], fields[i + 1], String(fields[i + 2].prefix(16)).replacingOccurrences(of: "T", with: " ")))
            i += 4
        }
        return commits.map { (sha: $0.0, subject: $0.1, author: $0.2, date: $0.3) }
    }

    static func saveNote(store: Store, projectId: Int, branch: String, purpose: String, keepReason: String) throws {
        try store.db.execute("""
            INSERT INTO branch_notes (project_id,branch_name,purpose,keep_reason,updated_at) VALUES (?,?,?,?,?)
            ON CONFLICT(project_id,branch_name) DO UPDATE SET purpose=excluded.purpose,keep_reason=excluded.keep_reason,updated_at=excluded.updated_at
            """, [projectId, branch, String(purpose.prefix(500)), String(keepReason.prefix(300)), Clock.stamp()])
    }

    // MARK: 删除

    enum Scope: String, Sendable { case local, all }

    struct DeleteOutcome: Sendable {
        let project: Project
        var branchId: String { "\(project.id)\0\(name)" }
        let name: String
        let ok: Bool
        let message: String
        /// 只删了本地，origin 上的同名分支还在。
        var remoteLeft = false
    }

    /// 锁住所有工作区 HEAD，再按旧提交条件删本地引用：检查和删除之间有人 checkout 或提交都会失败。
    static func deleteLocalRef(_ repo: String, name: String, expected: String) throws {
        let common = try Git.output(repo, ["rev-parse", "--path-format=absolute", "--git-common-dir"]).trimmingCharacters(in: .whitespacesAndNewlines)
        var heads = [common + "/HEAD"]
        let worktrees = common + "/worktrees"
        let listed = ((try? FileManager.default.contentsOfDirectory(atPath: worktrees)) ?? []).sorted()
        heads += listed.map { "\(worktrees)/\($0)/HEAD" }.filter { FileManager.default.fileExists(atPath: $0) }
        var locks: [String] = []
        defer { locks.forEach { unlink($0) } }
        for head in heads {
            let lock = head + ".lock"
            let fd = open(lock, O_CREAT | O_EXCL | O_WRONLY, 0o600)
            guard fd >= 0 else { throw UserError("工作区正在执行 Git 操作，本地分支没删，稍后再试") }
            close(fd); locks.append(lock)
            let value = ((try? String(contentsOfFile: head, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if value == "ref: refs/heads/\(name)" { throw UserError("分支正在某个工作区用着，本地分支没删") }
            guard value.hasPrefix("ref: ") || value.range(of: "^[0-9a-f]{40,64}$", options: .regularExpression) != nil else {
                throw UserError("工作区 HEAD 状态不对，本地分支没删")
            }
        }
        let now = ((try? FileManager.default.contentsOfDirectory(atPath: worktrees)) ?? []).sorted()
        guard now == listed else { throw UserError("工作区列表变了，本地分支没删，重新扫描一下") }
        guard Git.run(repo, ["update-ref", "--no-deref", "-d", "refs/heads/\(name)", expected]).ok else {
            throw UserError("分支提交变了或者引用被锁住，本地分支没删，重新扫描一下")
        }
    }

    /// 删之前复查发现不能删了：说清楚为什么、接下来怎么做。
    static func refusal(_ branch: BranchInfo, repo: String) -> String {
        if branch.category == .inUse {
            let path = (try? Checkout.worktrees(repo))?.first { $0.branch == branch.name }?.path
            if let path, Checkout.resolved(path) != repo {
                return "\(branch.name) 在另一个工作区里检出着（\(path)），没删。先在那边切走，再回来删"
            }
            return "\(branch.name) 是你工作区现在停着的分支，Git 不让删当前分支，没删。先切到别的分支，再回来删"
        }
        return "\(branch.name) 现在归到「\(branch.category.rawValue)」了（\(branch.category.hint)），没删。列表已经按最新情况更新"
    }

    static func shared(store: Store, requirementId: String, projectId: Int, name: String) throws -> Bool {
        try store.db.query("""
            SELECT 1 FROM requirements r WHERE r.deleted=0 AND r.id<>? AND r.closed_state=''
            AND r.shipped_oid='' AND r.stage<>? AND ((r.project_id=? AND r.branch_name=?) OR EXISTS (
                SELECT 1 FROM requirement_branches b WHERE b.requirement_id=r.id AND b.project_id=? AND b.branch_name=?))
            LIMIT 1
            """, [requirementId, Stage.shipped.rawValue, projectId, name, projectId, name]).first != nil
    }

    static func cancellationBranch(store: Store, requirement: Requirement, project: Project) throws -> BranchInfo? {
        let name = requirement.branchName
        guard !name.isEmpty, !(try shared(store: store, requirementId: requirement.id, projectId: project.id, name: name)) else { return nil }
        let repo = try Git.checkedRepo(project.path)
        if Git.run(repo, ["remote", "get-url", "origin"]).ok {
            let ref = "refs/heads/" + name, tracking = "refs/remotes/origin/" + name
            let lookup = Git.run(repo, ["ls-remote", "--heads", "origin", ref], timeout: 8)
            if !lookup.ok {
                // 离线时仍可选择已核实的本地分支；涉及远端的删除仍受 push 租约保护。
                if let local = try scan(store: store, project: project).first(where: { $0.name == name && $0.localOid != nil }) { return local }
                throw UserError("无法核实远端分支状态")
            }
            let live = lookup.output.split(whereSeparator: { $0.isWhitespace }).first.map(String.init)
            let local = Git.run(repo, ["show-ref", "--verify", "--hash", tracking])
            let tracked = local.ok ? local.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            if live != tracked {
                if live != nil { try Git.output(repo, ["fetch", "--no-tags", "origin", "+" + ref + ":" + tracking]) }
                else if let tracked { try Git.output(repo, ["update-ref", "-d", tracking, tracked]) }
            }
        }
        return try scan(store: store, project: project).first { $0.name == name }
    }

    /// 删一个可清理的分支：删前重扫核对，先建恢复点；远端用提交租约删，服务器上变了就拒绝。
    static func delete(store: Store, project: Project, name: String, expectedLocal: String?, expectedRemote: String?, scope: Scope) -> DeleteOutcome {
        return deleteChecked(store: store, project: project, name: name, expectedLocal: expectedLocal, expectedRemote: expectedRemote, scope: scope, cancelledId: nil)
    }

    static func deleteAfterCancellation(store: Store, project: Project, branch: BranchInfo, scope: Scope, requirementId: String) -> DeleteOutcome {
        do {
            // 保持独占关系直至删除完成，阻止其他连接在复查后重新关联。
            return try store.db.transaction {
                guard try store.db.query("SELECT 1 FROM requirements WHERE id=? AND project_id=? AND branch_name=? AND closed_state=? AND deleted=0",
                                         [requirementId, project.id, branch.name, ClosedState.cancelled.rawValue]).first != nil,
                      !(try shared(store: store, requirementId: requirementId, projectId: project.id, name: branch.name)) else {
                    throw UserError("需求关联已变化或分支仍由其他需求使用")
                }
                return deleteChecked(store: store, project: project, name: branch.name, expectedLocal: branch.localOid,
                                     expectedRemote: branch.remoteOid, scope: scope, cancelledId: requirementId)
            }
        } catch { return DeleteOutcome(project: project, name: branch.name, ok: false, message: error.localizedDescription) }
    }

    private static func deleteChecked(store: Store, project: Project, name: String, expectedLocal: String?, expectedRemote: String?,
                                      scope: Scope, cancelledId: String?) -> DeleteOutcome {
        do {
            try ensureTable(store.db)
            let repo = try Git.checkedRepo(project.path)
            guard let current = try scan(store: store, project: project).first(where: { $0.name == name }) else {
                throw UserError("分支已经不在了")
            }
            let cancelledFeature = cancelledId != nil && [.active, .orphan].contains(current.category)
            guard !current.checkedOut, (current.category.deletable && current.inProd == true) || cancelledFeature else { throw UserError(refusal(current, repo: repo)) }
            guard current.localOid == expectedLocal, current.remoteOid == expectedRemote else { throw UserError("分支有新提交，重新扫描后再删") }
            if scope == .local && current.localOid == nil { throw UserError("没有本地分支") }
            let stamp = Clock.stamp()
            let base = "refs/workbench/recovery/" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
            let primaryOid = current.localOid ?? current.remoteOid!
            var refs: [(String, String, String)] = [(base, primaryOid, scope.rawValue)]
            if scope == .all, let remoteOid = current.remoteOid, let localOid = current.localOid, remoteOid != localOid {
                refs.append((base + "-remote", remoteOid, "remote"))
            }
            for (ref, oid, _) in refs {
                guard Git.run(repo, ["update-ref", ref, oid]).ok else { throw UserError("恢复点建不了，分支没删") }
            }
            // 真删掉了才进回收站；一步都没删成就把恢复点收回
            func record() throws {
                for (ref, oid, kind) in refs {
                    try store.db.execute("INSERT OR IGNORE INTO branch_recovery (ref,project_id,branch_name,oid,scope,deleted_at) VALUES (?,?,?,?,?,?)",
                                         [ref, project.id, name, oid, kind, stamp])
                }
            }
            func discard() { for (ref, oid, _) in refs { _ = Git.run(repo, ["update-ref", "-d", ref, oid]) } }
            var parts: [String] = []
            if scope == .all, let remoteOid = current.remoteOid {
                let push = Git.run(repo, ["-c", "core.sshCommand=ssh -o BatchMode=yes", "push", "--porcelain",
                                          "--force-with-lease=refs/heads/\(name):\(remoteOid)", "origin", "--delete", "refs/heads/\(name)"], timeout: 30)
                guard push.ok else { discard(); throw UserError("远端没删掉：可能没权限，或者远端分支变了。本地也没动") }
                parts.append("远端")
            }
            if let localOid = current.localOid {
                do { try deleteLocalRef(repo, name: name, expected: localOid); parts.append("本地") }
                catch {
                    if parts.isEmpty { discard() } else { try record() }
                    return DeleteOutcome(project: project, name: name, ok: false, message: (parts.isEmpty ? "" : "远端已删，") + error.localizedDescription)
                }
            }
            try record()
            // 只删了本地、origin 上还有同名分支：说清楚，不然列表里又冒出一条会以为没删掉
            if scope == .local, current.remoteOid != nil {
                return DeleteOutcome(project: project, name: name, ok: true, message: "已删除本地；origin 上的同名分支还在，列表里会显示成「仅远端」", remoteLeft: true)
            }
            return DeleteOutcome(project: project, name: name, ok: true, message: "已删除" + parts.joined(separator: "和"))
        } catch {
            return DeleteOutcome(project: project, name: name, ok: false, message: error.localizedDescription)
        }
    }

    // MARK: 回收站

    static func recovery(store: Store, projects: [Project]) throws -> [RecoveryItem] {
        try ensureTable(store.db)
        var known: [String: Row] = [:]
        for row in try store.db.query("SELECT * FROM branch_recovery WHERE restored_at=''") { known["\(row.int("project_id"))\0\(row.str("ref"))"] = row }
        var items: [RecoveryItem] = []
        for project in projects {
            guard let raw = try? Git.output(project.path, ["for-each-ref", "--sort=-creatordate",
                                                          "--format=%(refname)%00%(objectname)%00%(subject)%00%(creatordate:iso8601)", "refs/workbench/recovery"]) else { continue }
            for line in raw.split(separator: "\n") {
                let parts = line.split(separator: "\0", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 4 else { continue }
                let row = known["\(project.id)\0\(parts[0])"]
                if row == nil, (try? store.db.query("SELECT 1 FROM branch_recovery WHERE project_id=? AND ref=? AND restored_at<>''", [project.id, parts[0]]).first) != nil { continue }
                items.append(RecoveryItem(projectId: project.id, projectName: project.name, branchName: row?.str("branch_name") ?? "",
                                          ref: parts[0], oid: parts[1], subject: parts[2],
                                          deletedAt: row?.str("deleted_at") ?? parts[3], scope: row?.str("scope") ?? ""))
            }
        }
        return items.sorted { $0.deletedAt > $1.deletedAt }
    }

    /// 从恢复点重建本地分支。远端要恢复的话，建好后自己 push。
    static func restore(store: Store, project: Project, item: RecoveryItem, as name: String) throws {
        let branch = name.trimmingCharacters(in: .whitespaces)
        guard Git.validBranchName(branch) else { throw UserError("分支名不合法") }
        let repo = try Git.checkedRepo(project.path)
        if Git.run(repo, ["show-ref", "--verify", "--quiet", "refs/heads/" + branch]).ok { throw UserError("本地已经有 \(branch) 了，换个名字") }
        try Git.output(repo, ["branch", "--", branch, item.oid])
        try ensureTable(store.db)
        try store.db.execute("INSERT INTO branch_recovery (ref,project_id,branch_name,oid,scope,deleted_at,restored_at) VALUES (?,?,?,?,?,?,?) ON CONFLICT(project_id,ref) DO UPDATE SET restored_at=excluded.restored_at",
                             [item.ref, project.id, branch, item.oid, item.scope.isEmpty ? "legacy" : item.scope, item.deletedAt, Clock.stamp()])
    }

    // MARK: 同步远端

    /// 只有你点了才跑：fetch --prune 只更新本机的 origin/* 跟踪引用，不动工作区和本地分支。
    static func fetch(_ projects: [Project]) -> [String] {
        let results = ConcurrentMap.run(projects) { project -> String? in
            let result = Git.run(project.path, ["-c", "core.sshCommand=ssh -o BatchMode=yes", "fetch", "--prune", "--no-tags", "origin"], timeout: 120)
            return result.ok ? nil : "\(project.name)：\(result.error.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))"
        }
        return results.compactMap { $0 }
    }
}
