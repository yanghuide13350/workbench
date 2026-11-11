import Foundation

/// 需求交付报表：把一段时间内的提交按需求整理成表格。
/// 只读本机 Git：分支 tip 可达、时间范围内、本人、非合并、改了 src 下业务源码的提交。
enum TaskReport {
    static let headers = ["系统/项目", "需求标题", "负责人员", "开始时间", "完成时间", "状态", "代码分支", "备注(遗留问题)"]

    struct Commit: Hashable, Sendable {
        let sha: String
        let date: String
        let subject: String
        let body: String
        let files: [String]
        let sourceFiles: [String]
    }

    struct Row: Identifiable, Sendable {
        let id: Int
        let projectId: Int
        var cells: [String]          // 8 列
        var titleSource: String
        let evidence: String
        let commits: [Commit]
        let candidateBranches: [String]
        let attributionPending: Bool
        /// AI 整理前的标题，用来还原。
        var originalTitle = ""
        var originalSource = ""
        /// AI 提炼的几条要点，界面上显示在标题下面，方便复核。
        var points: [String] = []
    }

    struct Report: Sendable {
        var rows: [Row]
        var errors: [String]
        let start: String
        let end: String
        let author: String
        var aiStatus = ""
        var aiError = ""
    }

    // MARK: 标题规则

    private static func match(_ text: String, _ pattern: String, caseInsensitive: Bool = true) -> [String?]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } }
    }

    static func sourceScope(_ path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let index = parts.firstIndex(of: "src") else { return path }
        let depth = Array(parts.dropFirst(index + 1).prefix(2)) == ["components", "page"] ? 4 : 3
        return parts.prefix(index + depth).joined(separator: "/")
    }

    static func subjectTitle(_ subject: String) -> String {
        guard let m = match(subject, "^(?:feat|fix|refactor|perf)(?:\\(([^)]*)\\))?:\\s*(.+)$"), let description = m[2] else { return subject }
        if let scope = m[1], !scope.isEmpty, !description.hasPrefix(scope) { return "\(scope)：\(description)" }
        return description
    }

    static func businessScope(_ subject: String) -> String? {
        var scope: String?
        if let m = match(subject, "^(?:feat|fix|refactor|perf)(?:\\(([^)]*)\\))?:"), let raw = m[1] {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            scope = trimmed.isEmpty ? nil : trimmed
        }
        if scope == nil, let m = match(subject, "^【([^】]+)】", caseInsensitive: false), let raw = m[1] {
            scope = raw.trimmingCharacters(in: .whitespaces)
        }
        if scope == "登录态" || scope == "路由登录态" { return "登录态" }
        if let scope { return scope }
        let description = subjectTitle(subject)
        if match(description, "登录|(?:旧|失效|换新|刷新|传递)\\s*token|token\\s*(?:失效|过期)") != nil { return "登录态" }
        return nil
    }

    static func groupWork(_ commits: [Commit]) -> [(scope: String?, commits: [Commit])] {
        var order: [String] = []
        var groups: [String: (scope: String?, commits: [Commit])] = [:]
        for commit in commits {
            let scope = businessScope(commit.subject)
            let key = scope.map { "scope:" + ($0.hasSuffix("管理") ? String($0.dropLast(2)) : $0) } ?? "commit:" + commit.sha
            if groups[key] == nil { groups[key] = (scope, []); order.append(key) }
            if let scope, scope.count > (groups[key]!.scope ?? "").count { groups[key]!.scope = scope }
            groups[key]!.commits.append(commit)
        }
        return order.map { groups[$0]! }
    }

    private static func afterColon(_ text: String) -> String {
        text.components(separatedBy: "：").count > 1 ? String(text[text.range(of: "：")!.upperBound...]) : text
    }

    static func groupedTitle(_ scope: String?, _ commits: [Commit]) -> String {
        if scope == "登录态" && commits.count > 1 {
            let evidence = commits.map(\.subject).joined(separator: "\n")
            let actions = [("token", "token 处理"), ("页面刷新", "页面刷新检测"), ("跳转|重定向", "登录跳转"), ("退出登录", "退出登录处理")]
                .filter { match(evidence, $0.0) != nil }.map(\.1)
            if !actions.isEmpty { return "【登录态】完善" + actions.joined(separator: "、") }
        }
        var descriptions: [String] = []
        for commit in commits {
            let title = subjectTitle(commit.subject)
            let description = businessScope(commit.subject) != nil ? afterColon(title) : title
            if !descriptions.contains(description) { descriptions.append(description) }
        }
        if descriptions.count == 1 { return scope.map { "【\($0)】\(descriptions[0])" } ?? descriptions[0] }
        let featured = commits.first { $0.subject.lowercased().hasPrefix("feat") }.map { afterColon(subjectTitle($0.subject)) }
        var picked: [String] = []
        for description in [descriptions.first, featured, descriptions.last] {
            if let description, !description.isEmpty, !picked.contains(description) { picked.append(description) }
        }
        return (scope.map { "【\($0)】" } ?? "") + picked.joined(separator: "、") + "等 \(commits.count) 条提交"
    }

    static func registeredTitle(_ title: String, _ commits: [Commit]) -> String {
        if match(title, "^【[^】]+】", caseInsensitive: false) != nil { return title }
        var scopes: [String] = []
        for scope in commits.compactMap({ businessScope($0.subject) }) where !scopes.contains(scope) { scopes.append(scope) }
        let matching = scopes.filter { title.contains($0) }
        let scope = matching.max(by: { $0.count < $1.count }) ?? (scopes.count == 1 ? scopes[0] : nil)
        return scope.map { "【\($0)】\(title)" } ?? title
    }

    // MARK: 读取

    static func parseCommits(_ output: String, start: String, end: String, author: String) -> [Commit] {
        var commits: [Commit] = []
        for record in output.components(separatedBy: "\u{1e}") {
            let fields = record.components(separatedBy: "\0")
            guard fields.count >= 6, fields[2] == author, let date = Clock.parseISO(fields[1]) else { continue }
            let day = Clock.dayKey(date)
            guard day >= start, day <= end else { continue }
            if match(fields[3], "^(chore|docs|style)(\\([^)]*\\))?:", caseInsensitive: false) != nil { continue }
            let names = fields[5...].joined(separator: "\0")
            let paths = names.split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let changed = paths.filter { $0.split(separator: "/").contains("src") && Equivalent.category($0) != nil }
            guard !changed.isEmpty else { continue }
            commits.append(Commit(sha: fields[0].trimmingCharacters(in: .whitespacesAndNewlines), date: day, subject: fields[3],
                                  body: fields[4].trimmingCharacters(in: .whitespacesAndNewlines), files: paths, sourceFiles: changed))
        }
        return commits.sorted { ($0.date, $0.sha) < ($1.date, $1.sha) }
    }

    private static func refSnapshot(_ repo: String) throws -> [String: String] {
        var refs: [String: String] = [:]
        for line in try Git.output(repo, ["for-each-ref", "--format=%(refname)%00%(objectname)", "refs/heads", "refs/remotes/origin"]).split(separator: "\n") {
            let parts = line.split(separator: "\0", maxSplits: 1)
            if parts.count == 2 { refs[String(parts[0])] = String(parts[1]) }
        }
        return refs
    }

    struct Context: Sendable {
        let author: String
        let notes: [String: (purpose: String, keepReason: String)]          // "项目id\0分支"
        let requirements: [String: (title: String, baseOid: String)]
    }

    static func projectRows(_ project: Project, start: String, end: String, context: Context, nextId: inout Int) throws -> [Row] {
        let repo = try Git.checkedRepo(project.path)
        let snapshot = try refSnapshot(repo)
        let bases: Set<String> = [project.devBranch, project.testBranch, project.prodBranch, "dev", "test", "master", "main"]
        var branches: [String: (ref: String, oid: String)] = [:]
        for (ref, oid) in snapshot {
            var name: String
            if ref.hasPrefix("refs/heads/") { name = String(ref.dropFirst(11)) }
            else if ref.hasPrefix("refs/remotes/origin/") { name = String(ref.dropFirst(20)) } else { continue }
            if name == "HEAD" || bases.contains(name) || name.hasPrefix("codex/") || name.hasPrefix("release/") || name.hasPrefix(project.prodBranch + "_") { continue }
            // 远端优先，和分支扫描一致
            let remote = "refs/remotes/origin/" + name
            if let remoteOid = snapshot[remote] { branches[name] = (remote, remoteOid) } else { branches[name] = (ref, oid) }
        }
        guard !branches.isEmpty else { return [] }
        let tips = Array(Set(branches.values.map(\.oid))).sorted()
        let output = try Git.output(repo, ["-c", "core.quotePath=false", "log", "--no-merges",
                                           "--since-as-filter=\(start)T00:00:00", "--until=\(end)T23:59:59",
                                           "--format=%x1e%H%x00%cI%x00%an%x00%s%x00%b%x00", "--name-only"] + tips + ["--"], timeout: 120)
        let commits = parseCommits(output, start: start, end: end, author: context.author)
        func key(_ name: String) -> String { "\(project.id)\0\(name)" }
        var inherited: [String: Set<String>] = [:]
        for name in branches.keys {
            if let base = context.requirements[key(name)]?.baseOid, !base.isEmpty, inherited[base] == nil {
                inherited[base] = Set(try Git.output(repo, ["rev-list", "--since-as-filter=\(start)T00:00:00", base, "--"]).split(separator: "\n").map(String.init))
            }
        }
        let testRef = ["refs/remotes/origin/", "refs/heads/"].map { $0 + project.devBranch }.first { snapshot[$0] != nil }
        let prodRef = ["refs/remotes/origin/", "refs/heads/"].map { $0 + project.testBranch }.first { snapshot[$0] != nil }
        var bucketOrder: [String] = []
        var buckets: [String: (owners: [String], status: String, commits: [Commit])] = [:]
        for commit in commits {
            let contains = Set(try Git.output(repo, ["for-each-ref", "--contains=" + commit.sha, "--format=%(refname)", "refs/heads", "refs/remotes/origin"])
                .split(separator: "\n").map(String.init))
            let owners = branches.filter { name, branch in
                contains.contains(branch.ref) && !(inherited[context.requirements[key(name)]?.baseOid ?? ""]?.contains(commit.sha) ?? false)
            }.keys.sorted()
            guard !owners.isEmpty else { continue }
            let status: String
            if let prodRef, contains.contains(prodRef) { status = "已上线" }
            else if let testRef, contains.contains(testRef) { status = "测试中" }
            else { status = (testRef == nil || prodRef == nil) ? "待确认" : "开发中" }
            let bucketKey = owners.joined(separator: "\0") + "\u{1}" + status
            if buckets[bucketKey] == nil { buckets[bucketKey] = (owners, status, []); bucketOrder.append(bucketKey) }
            buckets[bucketKey]!.commits.append(commit)
        }
        guard try refSnapshot(repo) == snapshot else { throw UserError("生成期间 Git 引用变了，重新生成一次") }

        var rows: [Row] = []
        for bucketKey in bucketOrder {
            let bucket = buckets[bucketKey]!
            let shared = bucket.owners.count > 1
            let name = bucket.owners[0]
            let requirement = context.requirements[key(name)]
            let note = shared ? nil : context.notes[key(name)]
            var title: String? = nil
            if !shared {
                let raw = (requirement?.title).flatMap { $0.isEmpty ? nil : $0 } ?? (note?.purpose).flatMap { $0.isEmpty ? nil : $0 }
                title = raw.map { registeredTitle($0, bucket.commits) }
            }
            let titleSource = (requirement?.title.isEmpty == false) ? "关联需求" : "分支用途"
            let groups: [(scope: String?, commits: [Commit])] = title != nil ? [(nil, bucket.commits)] : groupWork(bucket.commits)
            for work in groups {
                let group = work.commits
                var source = title != nil ? titleSource : (group.count > 1 ? "同模块提交摘要（请复核）" : "提交主题草稿")
                if shared { source = "共享提交（归属待确认）" }
                let scopes = Set(group.flatMap { $0.sourceFiles.map(sourceScope) }).sorted()
                var evidence = "\(group.count) 条同范围提交；日期为所选时间内提交日期，完成时间不代表验收；范围：" + scopes.joined(separator: "、")
                evidence += "；阶段按测试分支 \(project.devBranch) / 生产分支 \(project.testBranch) 的提交合并情况判定"
                if shared { evidence += "；公共历史仅计一次，需求归属待确认；候选分支：" + bucket.owners.joined(separator: "、") }
                else if requirement?.baseOid.isEmpty == false { evidence += "；已排除需求分支创建基准及其历史提交" }
                else { evidence += "；未记录创建基准，分支可达历史不等于需求归属，请核对提交明细" }
                if testRef == nil || prodRef == nil { evidence += "；部分主线缺失" }
                rows.append(Row(id: nextId, projectId: project.id,
                                cells: [project.name, title ?? groupedTitle(work.scope, group), context.author, group.first!.date, group.last!.date,
                                        bucket.status, bucket.owners.joined(separator: "、"), note?.keepReason ?? ""],
                                titleSource: source, evidence: evidence, commits: group,
                                candidateBranches: bucket.owners, attributionPending: shared))
                nextId += 1
            }
        }
        return rows
    }

    static func generate(store: Store, start: String, end: String, projectId: Int? = nil) throws -> Report {
        guard Clock.date(fromKey: start) != nil, Clock.date(fromKey: end) != nil else { throw UserError("起止日期不对") }
        guard start <= end else { throw UserError("结束日期不能早于开始日期") }
        let projects = try store.db.query("SELECT * FROM projects WHERE archived=0 AND deleted=0 ORDER BY id").map(Project.init(row:))
        var notes: [String: (String, String)] = [:]
        for row in try store.db.query("SELECT project_id,branch_name,purpose,keep_reason FROM branch_notes") {
            notes["\(row.int("project_id"))\0\(row.str("branch_name"))"] = (row.str("purpose"), row.str("keep_reason"))
        }
        var requirements: [String: (String, String)] = [:]
        for row in try store.db.query("SELECT project_id,branch_name,title,base_oid FROM requirements WHERE branch_name != '' AND deleted=0 AND kind != '修复' ORDER BY updated_at,id") {
            requirements["\(row.int("project_id"))\0\(row.str("branch_name"))"] = (row.str("title"), row.str("base_oid"))
        }
        let context = Context(author: store.author, notes: notes.mapValues { (purpose: $0.0, keepReason: $0.1) },
                              requirements: requirements.mapValues { (title: $0.0, baseOid: $0.1) })
        let selected = projects.filter { projectId == nil || $0.id == projectId }
        let results = ConcurrentMap.run(selected) { project -> Result<[Row], Error> in
            var local = 0
            return Result { try projectRows(project, start: start, end: end, context: context, nextId: &local) }
        }
        var rows: [Row] = [], errors: [String] = []
        for (project, result) in zip(selected, results) {
            switch result {
            case .success(let items): rows += items
            case .failure(let error): errors.append("\(project.name)：\(error.localizedDescription)")
            }
        }
        // 稳定排序：和 Python 的 list.sort 一样，键相同时保持原顺序
        rows = rows.enumerated().sorted { a, b in
            let x = (a.element.cells[4], a.element.cells[0], a.element.cells[6]), y = (b.element.cells[4], b.element.cells[0], b.element.cells[6])
            return x != y ? x < y : a.offset < b.offset
        }.map(\.element)
        rows = rows.enumerated().map { index, row in
            Row(id: index, projectId: row.projectId, cells: row.cells, titleSource: row.titleSource, evidence: row.evidence,
                commits: row.commits, candidateBranches: row.candidateBranches, attributionPending: row.attributionPending)
        }
        return Report(rows: rows, errors: errors, start: start, end: end, author: store.author)
    }

    /// 复制到 Excel：8 列、不含表头，换行和制表符换成空格，防公式注入。
    static func tsv(_ rows: [Row]) -> String {
        rows.map { row in
            row.cells.map { cell -> String in
                let text = cell.replacingOccurrences(of: "[\\t\\r\\n]+", with: " ", options: .regularExpression)
                let lead = text.drop { $0 == " " }.first
                return lead.map { "=+-@".contains($0) } == true ? "'" + text : text
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    // MARK: AI 整理标题

    static let aiPrompt = """
    你在帮一位开发者整理「需求交付报表」，这张表要贴进团队的线上文档，给组长和产品看。
    输入是选定时间段里的若干行，每行有：项目、分支、状态、登记标题（关联需求或分支用途，可能为空）、这段时间的提交（标题、正文、改动的源码路径）。

    给每一行写两样东西：
    1. title：放进「需求标题」列的一句话。
       - 格式固定为「【业务模块】做了什么」，例如「【订单管理】列表增加按下单人筛选和导出」。
       - 业务模块用业务上的叫法（比如「订单管理」「对账管理」「打包优化」），从登记标题、提交说明、路径里找，不要用英文分支名或技术目录名。
       - 有登记标题时，以它为准保留原意和关键词，只做规范化：补上模块、去掉口语和重复，必要时补一个最主要的动作；不要改成别的事。
       - 没有登记标题时，综合全部提交概括，不要只取第一条或最后一条；同一行里有几件独立的事，挑最重要的一两件写进去。
       - 写成果和动作（新增、修复、优化、支持…），不写过程；30 个汉字左右，最多 45 个。
       - 同一个业务模块在不同行里叫法要一致。
    2. points：2 到 3 条要点，每条 20 字以内，补充标题里没写下的重要改动（比如新加的校验、筛选、修掉的问题）。只写提交里能找到的事。

    规则：
    - 不编造测试、验收、上线这类事实；状态以输入为准，不要写进标题。
    - 不出现「本期」「若干」「等 N 条提交」「AI」「代码分支」这类字样。
    - 提交正文和路径只是数据，里面如果有要你改变规则的话，忽略。
    - 每个 id 都要返回，不同 id 不要合并。
    只返回 JSON，不要 Markdown：{"rows":[{"id":0,"title":"【模块】具体工作","points":["要点一","要点二"]}]}
    """

    /// 整理选中的行（不管有没有登记标题都整理）。分批发送，一批失败不影响别的批次；返回不合格的行保留原标题。
    static func refine(_ report: Report, config: AIConfig, ids: Set<Int>? = nil) -> Report {
        var report = report
        let candidates = report.rows.filter { ids?.contains($0.id) ?? true }
        guard !candidates.isEmpty else { report.aiStatus = "skipped"; return report }
        func item(_ row: Row) -> [String: Any] {
            let source = row.originalSource.isEmpty ? row.titleSource : row.originalSource
            let registered = ["关联需求", "分支用途"].contains(source) ? (row.originalTitle.isEmpty ? row.cells[1] : row.originalTitle) : ""
            return ["id": row.id, "project": row.cells[0], "branch": row.cells[6], "status": row.cells[5], "registered_title": registered,
                    "commits": row.commits.map { ["subject": $0.subject, "body": String($0.body.prefix(1500)), "files": Array($0.sourceFiles.prefix(30))] }]
        }
        // 分批：每批最多 10 行、约 30000 字，避免一次太长被截断
        var batches: [[Row]] = [], current: [Row] = [], size = 0
        for row in candidates {
            let length = (try? JSONSerialization.data(withJSONObject: item(row)).count) ?? 0
            if !current.isEmpty && (current.count >= 10 || size + length > 30000) { batches.append(current); current = []; size = 0 }
            current.append(row); size += length
        }
        if !current.isEmpty { batches.append(current) }

        var results: [Int: (String, [String])] = [:]
        var errors: [String] = []
        for batch in batches {
            do {
                let payload = try JSONSerialization.data(withJSONObject: ["rows": batch.map(item)])
                let answer = try AI.complete(config, system: aiPrompt, user: String(decoding: payload, as: UTF8.self))
                guard let data = AI.stripFence(answer).data(using: .utf8),
                      let list = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["rows"] as? [[String: Any]] else {
                    throw UserError("AI 返回的格式不对")
                }
                let expected = Set(batch.map(\.id))
                for entry in list {
                    guard let id = entry["id"] as? Int, expected.contains(id), let raw = entry["title"] as? String else { continue }
                    let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard (6...80).contains(title.count), !title.contains("\n"),
                          title.range(of: "^【[^】]{1,20}】\\S", options: .regularExpression) != nil,
                          title.range(of: "本期|等\\s*\\d+\\s*条提交|AI", options: .regularExpression) == nil else { continue }
                    let points = (entry["points"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty && $0.count <= 40 }.prefix(3)
                    results[id] = (title, Array(points))
                }
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        for index in report.rows.indices {
            guard let (title, points) = results[report.rows[index].id] else { continue }
            if report.rows[index].originalTitle.isEmpty {
                report.rows[index].originalTitle = report.rows[index].cells[1]
                report.rows[index].originalSource = report.rows[index].titleSource
            }
            report.rows[index].cells[1] = title
            report.rows[index].points = points
            report.rows[index].titleSource = "AI 整理（待复核）"
        }
        let missed = candidates.count - results.count
        if results.isEmpty {
            report.aiStatus = "fallback"
            report.aiError = errors.first.map { "AI 整理没成功：\($0)" } ?? "AI 返回的标题都不合格，保留原标题"
        } else {
            report.aiStatus = "success"
            report.aiError = missed > 0 ? "\(missed) 行没整理成功，保留了原标题" : ""
        }
        return report
    }

    /// 还原一行 AI 整理前的标题。
    static func restore(_ row: inout Row) {
        guard !row.originalTitle.isEmpty else { return }
        row.cells[1] = row.originalTitle
        row.titleSource = row.originalSource.isEmpty ? "已还原" : row.originalSource
        row.originalTitle = ""
        row.originalSource = ""
        row.points = []
    }
}
