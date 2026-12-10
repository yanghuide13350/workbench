import Foundation

struct Project: Identifiable, Hashable, Sendable {
    let id: Int
    var name: String
    var path: String
    var devBranch: String
    var testBranch: String
    var prodBranch: String
    var baseBranch: String
    var archived: Bool
    var sortOrder: Int

    /// 所有项目都是同一套流程：需求分支 → 测试分支（库里叫 dev_branch）→ 生产分支（库里叫 test_branch）。
    var testLine: String { devBranch }
    var prodLine: String { testBranch }
    var mainlines: Set<String> { [devBranch, testBranch, prodBranch, baseBranch] }

    init(row: Row) {
        id = row.int("id")
        name = row.str("name").replacingOccurrences(of: "  ", with: " ")
        path = row.str("path")
        devBranch = row.str("dev_branch")
        testBranch = row.str("test_branch")
        prodBranch = row.str("prod_branch")
        let base = row.str("base_branch")
        baseBranch = base.isEmpty ? row.str("test_branch") : base
        archived = row.int("archived") != 0
        sortOrder = row.int("sort_order")
    }
}

/// 需求阶段。v2 统一成这五个词，界面、日历、待办都只用它。
enum Stage: String, CaseIterable, Sendable {
    case todo = "待开发"
    case developing = "开发中"
    case testing = "测试中"
    case shipped = "已上线"
    case closed = "已关闭"
}

enum ClosedState: String, CaseIterable, Sendable {
    case done = "完成", paused = "搁置", cancelled = "取消"
}

enum BranchAction: String, Sendable {
    case submit = "提测"
    case release = "发布"
}

enum BranchPresence: Sendable {
    case present, missing, unlinked, unreadable
}

struct WorkState: Sendable {
    var presence: BranchPresence
    var stage: Stage
    var reason: String
    var actions: [BranchAction] = []
    var oid: String = ""
    var inTest: Bool? = nil
    var inProd: Bool? = nil
    var isMainline = false
    var compatible = true
}

struct Requirement: Identifiable, Hashable, Sendable {
    let id: String
    var projectId: Int
    var projectName: String
    var title: String
    var description: String
    var releaseDate: String
    var startDate: String
    var remindAt: String
    var reminderAck: String
    var branchName: String
    var baseOid: String
    var branchExplanation: String
    var closedState: String
    var closedAt: String
    var createdAt: String
    var updatedAt: String
    /// 库里记下的阶段：分支被清理后，用它作为"上次知道的阶段"。
    var storedStage: String
    /// 上线时封存：记下当时分支的提交和时间，之后分支再怎么变，这个需求都固定是已上线。
    var shippedOid: String
    var shippedAt: String
    /// 修复记录：挂在原需求下面，和原需求共用分支，从原需求上线的那个提交往后算。
    var parentId: String
    var kind: String

    // 由 Git 推算，不入库
    /// 已封存的需求，上线后分支上又多出来的提交数。
    var reworkCommits = 0
    var isFix: Bool { kind == Requirement.fixKind }
    static let fixKind = "修复"

    var stage: Stage = .todo
    var stageReason: String = ""
    var presence: BranchPresence = .unlinked
    var actions: [BranchAction] = []

    static func == (a: Requirement, b: Requirement) -> Bool {
        a.id == b.id && a.updatedAt == b.updatedAt && a.stage == b.stage && a.stageReason == b.stageReason
            && a.reworkCommits == b.reworkCommits && a.shippedOid == b.shippedOid
    }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    func followUpFixes(in requirements: [Requirement]) -> [Requirement] {
        let children = Dictionary(grouping: requirements.filter {
            $0.isFix && $0.projectId == projectId && $0.branchName == branchName
        }, by: \.parentId)
        var pending = [id]
        var visited: Set<String> = [id]
        var result: [Requirement] = []
        while let parent = pending.popLast() {
            for fix in children[parent] ?? [] where visited.insert(fix.id).inserted {
                result.append(fix)
                pending.append(fix.id)
            }
        }
        return result
    }

    var shippedDay: String? {
        guard stage == .shipped, shippedAt.count >= 10 else { return nil }
        return String(shippedAt.prefix(10))
    }

    var effectiveReleaseDate: String { shippedDay ?? releaseDate }

    var isOpen: Bool { stage != .shipped && stage != .closed }

    init(row: Row, projectName: String) {
        id = row.str("id")
        projectId = row.int("project_id")
        self.projectName = projectName
        title = row.str("title")
        description = row.str("description")
        releaseDate = row.str("release_date")
        startDate = row.str("start_date")
        remindAt = row.str("remind_at")
        reminderAck = row.str("reminder_ack_for")
        branchName = row.str("branch_name")
        baseOid = row.str("base_oid")
        branchExplanation = row.str("branch_explanation")
        closedState = row.str("closed_state")
        closedAt = row.str("closed_at")
        createdAt = row.str("created_at")
        updatedAt = row.str("updated_at")
        storedStage = row.str("stage")
        shippedOid = row.str("shipped_oid")
        shippedAt = row.str("shipped_at")
        parentId = row.str("parent_id")
        kind = row.str("kind")
    }
}

struct RequirementEvent: Identifiable, Hashable, Sendable {
    let id: Int
    let summary: String
    let createdAt: String
}

enum Clock {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        calendar.firstWeekday = 2
        return calendar
    }()

    /// 与 Python 版 now() 相同的格式：2026-11-09T17:01:00+08:00
    static func stamp(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = .current
        return formatter.string(from: date)
    }

    static func dayKey(_ date: Date = Date()) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    static func date(fromKey key: String) -> Date? {
        let parts = key.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func parseISO(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        // git 的 iso8601：2026-11-09 16:54:46 +0800
        let fallback = DateFormatter()
        fallback.locale = Locale(identifier: "en_US_POSIX")
        fallback.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return fallback.date(from: text)
    }

    static func daysBetween(_ fromKey: String, _ toKey: String) -> Int? {
        guard let a = date(fromKey: fromKey), let b = date(fromKey: toKey) else { return nil }
        return calendar.dateComponents([.day], from: a, to: b).day
    }

    static func addDays(_ key: String, _ days: Int) -> String {
        guard let date = date(fromKey: key), let next = calendar.date(byAdding: .day, value: days, to: date) else { return key }
        return dayKey(next)
    }
}
