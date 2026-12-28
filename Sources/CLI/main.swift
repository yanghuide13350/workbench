import Foundation

/// 对拍用命令行：输出和 mac/tools/parity_python.py 同样结构的 JSON。
/// 用法：WORKBENCH_DATA_DIR=<副本目录> wbctl dump
func dump() throws {
    let store = try Store()
    let projects = try store.projects()
    let now = Date()
    let summary = Equivalent.summary(projects: projects, author: store.author, now: now)
    var branches: [String: [String: [String: String]]] = [:]
    for project in projects {
        guard let snapshot = try? Workflow.snapshot(project) else { continue }
        var states: [String: [String: String]] = [:]
        let names = Set(snapshot.refs.keys.compactMap { ref -> String? in
            if ref.hasPrefix("refs/heads/") { return String(ref.dropFirst(11)) }
            if ref.hasPrefix("refs/remotes/origin/"), ref != "refs/remotes/origin/HEAD" { return String(ref.dropFirst(20)) }
            return nil
        })
        for name in names {
            let state = Workflow.state(project, branch: name, snapshot: snapshot)
            let stage = state.isMainline ? "主线分支" : state.stage.rawValue
            states[name] = ["stage": stage, "in_test": String(describing: state.inTest), "in_prod": String(describing: state.inProd)]
        }
        branches[String(project.id)] = states
    }
    let requirements = try store.requirements(projects: projects).map { ["id": $0.id, "stage": $0.stage.rawValue] }
    let output: [String: Any] = [
        "month": summary.month, "week": summary.week, "daily": summary.daily,
        "projects": Dictionary(uniqueKeysWithValues: summary.projects.map { (String($0.id), $0.month) }),
        "branches": branches, "requirements": requirements,
    ]
    let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys, .prettyPrinted])
    FileHandle.standardOutput.write(data)
}

func report(_ start: String, _ end: String) throws {
    let store = try Store()
    let result = try TaskReport.generate(store: store, start: start, end: end)
    let rows = result.rows.map { ["cells": $0.cells, "title_source": $0.titleSource, "shas": $0.commits.map(\.sha)] as [String: Any] }
    let data = try JSONSerialization.data(withJSONObject: ["rows": rows, "errors": result.errors], options: [.sortedKeys, .prettyPrinted])
    FileHandle.standardOutput.write(data)
}

func timing() throws {
    let store = try Store()
    let projects = try store.projects()
    func time(_ label: String, _ body: () throws -> Void) rethrows {
        let start = Date(); try body(); print(String(format: "%-28@ %.2fs", label as NSString, Date().timeIntervalSince(start)))
    }
    for project in projects {
        try time("scan \(project.name)") { _ = try Branches.scan(store: store, project: project) }
    }
    try time("全部分支扫描（并行）") { _ = ConcurrentMap.run(projects) { p in try? Branches.scan(store: store, project: p) } }
    time("当量（并行）") { _ = Equivalent.summary(projects: projects, author: store.author) }
    time("本月提交（并行）") { _ = Worklog.month(String(Clock.dayKey().prefix(7)), projects: projects, author: store.author) }
    for project in projects {
        time("month \(project.name)") { _ = Worklog.month(String(Clock.dayKey().prefix(7)), projects: [project], author: store.author) }
    }
}

/// 当量标定用：导出一段日期里每次提交、每个文件的结构数，以及按天的估算。
/// 用法：wbctl features 2026-09-01 2026-09-18 > out.json；wbctl days 2026-09-01 2026-09-18
func collectRange(_ start: String, _ end: String) throws -> Equivalent.Collected {
    let store = try Store()
    guard let from = Clock.date(fromKey: start), let last = Clock.date(fromKey: end),
          let to = Clock.calendar.date(byAdding: .day, value: 1, to: last) else { throw UserError("日期格式不对") }
    return Equivalent.collect(projects: try store.projects(includeArchived: true), author: store.author, from: from, to: to)
}

func features(_ start: String, _ end: String) throws {
    let collected = try collectRange(start, end)
    let commits: [[String: Any]] = collected.commits.map { c in
        ["project_id": c.projectId, "sha": c.sha, "day": c.day, "merge": c.merge, "additions": c.additions, "deletions": c.deletions,
         "files": c.files.map { f in
             ["path": f.path, "category": f.category.rawValue, "key": f.key, "additions": f.additions, "deletions": f.deletions,
              "script": f.script, "markup": f.markup] as [String: Any]
         }]
    }
    let data = try JSONSerialization.data(withJSONObject: ["commits": commits, "errors": collected.errors], options: [.sortedKeys])
    FileHandle.standardOutput.write(data)
}

func days(_ start: String, _ end: String) throws {
    let collected = try collectRange(start, end)
    for error in collected.errors { print("出错：" + error) }
    let (days, _) = Equivalent.days(collected.commits)
    var total = DayStatTotal()
    for key in days.keys.sorted() {
        let d = days[key]!
        total.add(d)
        print("\(key)\t当量 \(d.equivalent)\t行数 \(d.lines)\t提交 \(d.commits)")
    }
    print("合计\t当量 \(total.equivalent)\t行数 \(total.lines)\t提交 \(total.commits)")
}

/// 在命令行里问助手一个问题，打印每一步工具调用和最终回答。用来对真实接口做冒烟测试和评测。
/// 用法：WORKBENCH_DATA_DIR=<数据副本> wbctl ask "问题"
func ask(_ question: String) async throws {
    let store = try Store()
    let config = AI.load(store)
    let conversation = try AgentJournal.create(store, title: "命令行：" + question)
    let started = Date()
    try AgentJournal.append(store, conversation: conversation, .user(question))
    print("接口 \(config.host) · 模型 \(config.resolvedAgentModel) · 思考 \(config.agentThinking) · \(config.allowsSource ? "可以读源码" : "不读源码")")
    for await event in AgentRunner.run(config: config, store: store, conversation: conversation,
                                        history: [.user(question)], scene: AgentScene(page: "命令行")) {
        switch event {
        case .delta: break
        case .message(let m) where m.role == .assistant:
            try? AgentJournal.append(store, conversation: conversation, m)
            if !m.reasoning.isEmpty { print("  [思考 \(m.reasoning.count) 字]") }
            for call in m.toolCalls { print("  → \(call.name) \(call.arguments.prefix(160))") }
            if !m.text.isEmpty { print("\n" + m.text + "\n") }
        case .message(let m):
            try? AgentJournal.append(store, conversation: conversation, m)
            print("  ← \(m.failed ? "失败" : "完成")：\(m.summary)\(m.sensitive ? "（含源码）" : "")")
        case .navigation: print("请在纵览台窗口中确认导航调整")
        case .failed(let message): print("出错：" + message)
        }
    }
    print(String(format: "用时 %.1f 秒", Date().timeIntervalSince(started)))
}

struct DayStatTotal {
    var equivalent = 0, lines = 0, commits = 0
    mutating func add(_ d: Equivalent.DayStat) { equivalent += d.equivalent; lines += d.lines; commits += d.commits }
}

do {
    let args = Array(CommandLine.arguments.dropFirst())
    switch args.first {
    case "report": try report(args[1], args[2])
    case "timing": try timing()
    case "dump": try dump()
    case "features": try features(args[1], args[2])
    case "days": try days(args[1], args[2])
    case "reportai":
        // 用法：wbctl reportai 2026-11-09 2026-11-11  —— 生成报表并用 AI 整理，打印前后对比
        let store = try Store()
        let report = try TaskReport.generate(store: store, start: args[1], end: args[2])
        let refined = TaskReport.refine(report, config: AI.load(store))
        print("状态：\(refined.aiStatus) \(refined.aiError)")
        for row in refined.rows {
            print("\n[\(row.cells[0]) · \(row.cells[5])] \(row.cells[1])")
            if !row.originalTitle.isEmpty { print("  原：\(row.originalTitle)") }
            for point in row.points { print("  · \(point)") }
        }
    case "ask":
        let question = args.dropFirst().joined(separator: " ")
        let done = DispatchSemaphore(value: 0)
        Task { do { try await ask(question) } catch { print("出错：" + error.localizedDescription) }; done.signal() }
        done.wait()
    case "releasenote":
        let store = try Store()
        if args.count > 2 && args[2] == "material" { print(try ReleaseNotes.material(store: store, id: args[1]).prefix(3000)) }
        else { print(try ReleaseNotes.generate(store: store, id: args[1])) }
    default: print("用法：wbctl dump")
    }
} catch {
    FileHandle.standardError.write(("出错：" + error.localizedDescription + "\n").data(using: .utf8)!)
    exit(1)
}
