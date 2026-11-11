import Foundation

/// 业务数据的只读工具：需求、分支、提交、当量、今天。只返回标题、提交说明这类元数据，不含源码内容。
enum BusinessTools {
    static let all: [AgentTool] = [projects, requirements, requirement, branches, myCommits, history, equivalent, today]

    private static func schema(_ properties: [String: [String: Any]], required: [String] = []) -> String {
        let object: [String: Any] = ["type": "object", "properties": properties, "required": required]
        return String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
    }
    private static let projectParam: [String: Any] = ["type": "string", "description": "项目名称或编号；不填就是全部项目"]

    static let projects = AgentTool(
        spec: ToolSpec(name: "list_projects", description: "列出工作台里的项目：名称、编号、测试分支、生产分支、是否停用。", schema: schema([:])),
        risk: .read, readsSource: false, label: "看项目"
    ) { context, _ in
        let items = context.projects.map { p -> [String: Any] in
            ["id": p.id, "name": p.name, "test_branch": p.testLine, "prod_branch": p.prodLine, "archived": p.archived]
        }
        return .json(items, summary: "\(items.count) 个项目")
    }

    static let requirements = AgentTool(
        spec: ToolSpec(name: "list_requirements",
                       description: "查需求列表。阶段只有：待开发、开发中、测试中、已上线、已关闭。默认不含已关闭和已上线超过 30 天的。",
                       schema: schema([
                        "project": projectParam,
                        "stage": ["type": "string", "enum": Stage.allCases.map(\.rawValue)],
                        "keyword": ["type": "string", "description": "标题或说明里的关键字"],
                        "include_finished": ["type": "boolean", "description": "是否包含已关闭和早就上线的需求"],
                       ])),
        risk: .read, readsSource: false, label: "查需求"
    ) { context, args in
        let scope = try context.projects(args.string("project"))
        var items = try context.store.requirements(projects: scope)
        let cutoff = Clock.addDays(Clock.dayKey(), -30)
        if let stage = args.string("stage") { items = items.filter { $0.stage.rawValue == stage } }
        else if !args.bool("include_finished") {
            items = items.filter { $0.isOpen || ($0.stage == .shipped && String($0.shippedAt.prefix(10)) >= cutoff) }
        }
        if let keyword = args.string("keyword") {
            items = items.filter { $0.title.localizedCaseInsensitiveContains(keyword) || $0.description.localizedCaseInsensitiveContains(keyword) }
        }
        let rows = items.sorted { $0.releaseDate < $1.releaseDate }.prefix(80).map { r -> [String: Any] in
            ["id": r.id, "title": r.title, "project": r.projectName, "stage": r.stage.rawValue, "stage_reason": r.stageReason,
             "release_date": r.releaseDate, "branch": r.branchName, "is_fix": r.isFix]
        }
        return .json(["count": items.count, "requirements": Array(rows)], summary: "\(items.count) 条需求")
    }

    static let requirement = AgentTool(
        spec: ToolSpec(name: "get_requirement", description: "看一条需求的详情：说明、阶段、分支（含额外关联的分支）、变更记录。",
                       schema: schema(["id": ["type": "string", "description": "需求编号（list_requirements 返回的 id）"]], required: ["id"])),
        risk: .read, readsSource: false, label: "看需求"
    ) { context, args in
        let id = try args.required("id")
        let all = try context.store.requirements(projects: context.projects)
        guard let r = all.first(where: { $0.id == id }) else { throw UserError("没有编号为 \(id) 的需求") }
        let extra = try context.store.db.query("SELECT project_id,branch_name FROM requirement_branches WHERE requirement_id=?", [id]).map { row -> [String: Any] in
            ["project": context.projects.first { $0.id == row.int("project_id") }?.name ?? "", "branch": row.str("branch_name")]
        }
        let events = try context.store.events(for: id).prefix(30).map { ["at": $0.createdAt, "summary": $0.summary] }
        let fixes = all.filter { $0.parentId == id }.map { ["id": $0.id, "title": $0.title, "stage": $0.stage.rawValue] }
        let object: [String: Any] = [
            "id": r.id, "title": r.title, "description": r.description, "project": r.projectName, "stage": r.stage.rawValue,
            "stage_reason": r.stageReason, "release_date": r.releaseDate, "start_date": r.startDate, "branch": r.branchName,
            "branch_explanation": r.branchExplanation, "extra_branches": extra, "created_at": r.createdAt,
            "shipped_at": r.shippedAt, "rework_commits": r.reworkCommits, "fixes": fixes, "events": Array(events),
        ]
        return .json(object, summary: "「\(r.title)」")
    }

    static let branches = AgentTool(
        spec: ToolSpec(name: "list_branches",
                       description: "查分支：分类（可清理、观察中、无主、进行中、保留、正在用、主线）、是否已进测试/生产分支、闲置天数、最后一次提交说明、关联的需求。",
                       schema: schema([
                        "project": projectParam,
                        "category": ["type": "string", "enum": BranchCategory.allCases.map(\.rawValue)],
                        "keyword": ["type": "string", "description": "分支名或关联需求里的关键字"],
                        "limit": ["type": "integer", "description": "最多返回几条，默认 60"],
                       ])),
        risk: .read, readsSource: false, label: "查分支"
    ) { context, args in
        let scope = try context.projects(args.string("project"))
        let scanned = ConcurrentMap.run(scope) { p in Result { try Branches.scan(store: context.store, project: p) } }
        var items: [BranchInfo] = [], errors: [String] = []
        for (p, result) in zip(scope, scanned) {
            switch result {
            case .success(let list): items += list
            case .failure(let error): errors.append("\(p.name)：\(error.localizedDescription)")
            }
        }
        let counts = Dictionary(grouping: items, by: \.category.rawValue).mapValues(\.count)
        if let category = args.string("category") { items = items.filter { $0.category.rawValue == category } }
        if let keyword = args.string("keyword") {
            items = items.filter { $0.name.localizedCaseInsensitiveContains(keyword) || ($0.requirementTitle ?? "").localizedCaseInsensitiveContains(keyword) }
        }
        let limit = args.int("limit", 60, max: 200)
        let rows = items.prefix(limit).map { b -> [String: Any] in
            ["project": b.projectName, "name": b.name, "category": b.category.rawValue, "stage": b.stage.rawValue,
             "in_test": b.inTest.map { $0 as Any } ?? NSNull(), "in_prod": b.inProd.map { $0 as Any } ?? NSNull(),
             "days_idle": b.daysIdle.map { $0 as Any } ?? NSNull(), "last_commit": b.subject, "location": b.location,
             "requirement": b.requirementTitle ?? "", "purpose": b.purpose]
        }
        return .json(["total": items.count, "by_category": counts, "branches": Array(rows), "errors": errors], summary: "\(items.count) 个分支")
    }

    static let myCommits = AgentTool(
        spec: ToolSpec(name: "list_my_commits",
                       description: "查我（当前填写的提交作者）在一段日期内的提交，所有项目的本地和远端分支都算。日期格式 YYYY-MM-DD，默认最近 7 天。",
                       schema: schema([
                        "from": ["type": "string"], "to": ["type": "string"], "project": projectParam,
                        "keyword": ["type": "string", "description": "提交说明里的关键字"],
                       ])),
        risk: .read, readsSource: false, label: "查我的提交"
    ) { context, args in
        guard !context.author.isEmpty else { throw UserError("还没填提交作者名，先在设置里填") }
        let today = Clock.dayKey()
        let to = args.string("to") ?? today
        let from = args.string("from") ?? Clock.addDays(to, -6)
        guard Clock.date(fromKey: from) != nil, Clock.date(fromKey: to) != nil, from <= to else { throw UserError("日期格式不对，要 YYYY-MM-DD") }
        guard (Clock.daysBetween(from, to) ?? 0) <= 92 else { throw UserError("一次最多查 3 个月") }
        let scope = try context.projects(args.string("project"))
        let range = Worklog.range(from: from, through: to, projects: scope, author: context.author)
        var commits = range.commits.sorted { $0.committedAt > $1.committedAt }
        if let keyword = args.string("keyword") { commits = commits.filter { $0.message.localizedCaseInsensitiveContains(keyword) } }
        let rows = commits.prefix(200).map { c -> [String: Any] in
            ["day": c.day, "project": c.projectName, "sha": String(c.sha.prefix(8)), "subject": c.subject, "body": String(c.body.prefix(300))]
        }
        return .json(["from": from, "to": to, "count": commits.count, "commits": Array(rows), "errors": range.errors], summary: "\(commits.count) 次提交")
    }

    static let history = AgentTool(
        spec: ToolSpec(name: "project_history",
                       description: "看一个项目的提交历史（所有人，含远端分支）：可以按文件路径、作者、提交说明关键字、起始日期过滤。只返回提交号、作者、日期、说明，不含代码。",
                       schema: schema([
                        "project": projectParam, "path": ["type": "string", "description": "只看改过这个文件或目录的提交"],
                        "author": ["type": "string"], "keyword": ["type": "string"],
                        "since": ["type": "string", "description": "YYYY-MM-DD"],
                        "limit": ["type": "integer", "description": "默认 30"],
                       ], required: ["project"])),
        risk: .read, readsSource: false, label: "看提交历史"
    ) { context, args in
        let project = try context.project(args.string("project"))
        var command = ["log", "--branches", "--remotes", "-n", String(args.int("limit", 30, max: 200)),
                       "--date=short", "--format=%h%x1f%an%x1f%ad%x1f%s"]
        if let author = args.string("author") { command.append("--author=" + author) }
        if let keyword = args.string("keyword") { command += ["-i", "--grep=" + keyword] }
        if let since = args.string("since"), Clock.date(fromKey: since) != nil { command.append("--since=" + since) }
        if let path = args.string("path") { command += ["--", try CodeTools.relativePath(path)] }
        let output = try Git.output(project.path, command, timeout: 30)
        let rows = output.split(separator: "\n").map { line -> [String: Any] in
            let parts = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            return ["sha": parts[safe: 0] ?? "", "author": parts[safe: 1] ?? "", "date": parts[safe: 2] ?? "", "subject": parts[safe: 3] ?? ""]
        }
        return .json(["project": project.name, "commits": rows], summary: "\(project.name) · \(rows.count) 次提交")
    }

    static let equivalent = AgentTool(
        spec: ToolSpec(name: "get_equivalent", description: "看我本月、本周的估算当量，每天的当量、行数、提交数，各项目分别多少，以及日均目标。",
                       schema: schema([:])),
        risk: .read, readsSource: false, label: "看当量"
    ) { context, _ in
        guard !context.author.isEmpty else { throw UserError("还没填提交作者名，先在设置里填") }
        let summary = Equivalent.summary(projects: context.projects, author: context.author)
        let pace = Today.pace(summary: summary, target: context.store.target)
        let names = Dictionary(uniqueKeysWithValues: context.projects.map { ($0.id, $0.name) })
        let object: [String: Any] = [
            "month": summary.month, "week": summary.week, "daily_target": context.store.target,
            "daily_average": pace.average.map { $0 as Any } ?? NSNull(), "elapsed_workdays": pace.elapsedWorkdays,
            "remaining_workdays": pace.remainingWorkdays, "daily": summary.daily, "daily_lines": summary.dailyLines,
            "daily_commits": summary.dailyCommits, "month_lines": summary.monthLines, "month_commits": summary.monthCommits,
            "projects": summary.projects.map { ["project": names[$0.id] ?? String($0.id), "month": $0.month] },
            "errors": summary.errors,
        ]
        return .json(object, summary: "本月 \(summary.month)")
    }

    static let today = AgentTool(
        spec: ToolSpec(name: "get_today", description: "看今天页上的待办：逾期、快到期、该提测、该发布、该报工的事项，以及今天的提交。",
                       schema: schema([:])),
        risk: .read, readsSource: false, label: "看今天"
    ) { context, _ in
        let active = context.projects.filter { !$0.archived }
        let requirements = try context.store.requirements(projects: active)
        let key = Clock.dayKey()
        let commits = context.author.isEmpty ? [] : Worklog.range(from: key, through: key, projects: active, author: context.author).commits
        let items = Today.items(requirements: requirements, todayCommits: commits.count, worklogCopiedOn: context.store.setting("worklog_copied_date"))
        let object: [String: Any] = [
            "date": key,
            "items": items.map { ["title": $0.title, "detail": $0.detail, "urgent": $0.tone == .urgent, "requirement_id": $0.requirementId ?? ""] },
            "today_commits": commits.map { ["project": $0.projectName, "subject": $0.subject] },
        ]
        return .json(object, summary: "\(items.count) 件事")
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
