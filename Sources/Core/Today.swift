import Foundation

/// "今天"页的数据：当量进度和待办队列。规则都在这里，界面只负责画。
enum Today {
    struct Pace: Sendable {
        let year: Int, month: Int, day: Int
        let total: Int
        let elapsedWorkdays: Int        // 分母：今天没结束又没提交时不算今天
        let remainingWorkdays: Int      // 今天之后（今天还没提交时含今天）到月底
        let target: Double
        var average: Double? { elapsedWorkdays > 0 ? Double(total) / Double(elapsedWorkdays) : nil }
        var monthTarget: Double { target * Double(elapsedWorkdays + remainingWorkdays) }
        /// 剩下每个工作日要做到多少，月底日均才能到目标。
        var neededPerDay: Double? {
            guard remainingWorkdays > 0 else { return nil }
            return max(0, (monthTarget - Double(total)) / Double(remainingWorkdays))
        }
    }

    static func pace(summary: Equivalent.Summary, target: Double, now: Date = Date()) -> Pace {
        let c = Clock.calendar.dateComponents([.year, .month, .day], from: now)
        let year = c.year!, month = c.month!, day = c.day!
        let todayKey = Clock.dayKey(now)
        let todayCounts = WorkCalendar.isWorkday(todayKey) && (summary.daily[todayKey] ?? 0) != 0
        let before = WorkCalendar.workdays(year: year, month: month, from: 1, through: day - 1)
        let elapsed = before + (todayCounts ? 1 : 0)
        let last = WorkCalendar.daysInMonth(year: year, month: month)
        let remaining = WorkCalendar.workdays(year: year, month: month, from: todayCounts ? day + 1 : day, through: last)
        return Pace(year: year, month: month, day: day, total: summary.month, elapsedWorkdays: elapsed,
                    remainingWorkdays: remaining, target: target)
    }

    static func greeting(_ now: Date = Date()) -> String {
        let hour = Clock.calendar.component(.hour, from: now)
        return hour < 11 ? "早上好" : hour < 14 ? "中午好" : hour < 19 ? "下午好" : "晚上好"
    }

    static func number(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }

    static func integer(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: value.rounded())) ?? String(Int(value))
    }

    /// 一句话，像同事说话：数字照实写，不喊口号。
    static func hello(author: String, now: Date = Date()) -> String {
        "\(greeting(now))，\(author.isEmpty ? "你好" : author)"
    }

    /// 不带问候的那半句：首页大标题用它，问候单独放一行。
    static func status(pace: Pace?) -> String {
        guard let pace, let average = pace.average else { return "这个月还没开工。" }
        let target = integer(pace.target)
        if average >= pace.target { return "这个月日均 \(number(average))，\(target) 那条线已经过了。" }
        let gap = number(pace.target - average)
        guard let needed = pace.neededPerDay else { return "这个月日均 \(number(average))，比 \(target) 少 \(gap)，这个月就到这儿了。" }
        return "日均 \(number(average))，比 \(target) 少 \(gap)。剩 \(pace.remainingWorkdays) 个工作日，每天做到 \(integer(needed)) 能追上。"
    }

    static func headline(author: String, pace: Pace?, now: Date = Date()) -> String {
        "\(hello(author: author, now: now))，\(status(pace: pace))"
    }

    // MARK: 待办

    enum Tone: Sendable { case urgent, action, info }

    enum Kind: Sendable, Hashable {
        case overdue, dueSoon, reminder, submit, release, worklog, unreadable, rework
    }

    struct Item: Identifiable, Sendable {
        let id: String
        let kind: Kind
        let tone: Tone
        let title: String
        let detail: String
        let requirementId: String?
    }

    static func items(requirements: [Requirement], todayCommits: Int, worklogCopiedOn: String, now: Date = Date()) -> [Item] {
        let today = Clock.dayKey(now)
        let nowStamp = Clock.stamp(now)
        var items: [Item] = []
        for req in requirements where req.isOpen {
            let days = Clock.daysBetween(today, req.releaseDate) ?? 0
            let branchNote: String = {
                switch req.presence {
                case .missing: return "，关联分支没找到"
                case .unreadable: return "，仓库读不了"
                default: return ""
                }
            }()
            if days < 0 {
                items.append(Item(id: "overdue-\(req.id)", kind: .overdue, tone: .urgent, title: req.title,
                                  detail: "逾期 \(-days) 天，还在\(req.stage.rawValue)\(branchNote)", requirementId: req.id))
                continue
            }
            if req.actions.contains(.release) {
                let when = days == 0 ? "今天上线" : "\(days) 天后上线"
                items.append(Item(id: "release-\(req.id)", kind: .release, tone: .action, title: req.title,
                                  detail: "已经在测试分支，\(when)", requirementId: req.id))
            } else if req.actions.contains(.submit) {
                items.append(Item(id: "submit-\(req.id)", kind: .submit, tone: days <= 3 ? .urgent : .action, title: req.title,
                                  detail: "有提交还没进测试分支，\(days == 0 ? "今天" : "\(days) 天后")上线", requirementId: req.id))
            } else if days <= 3 && (req.stage == .todo || req.stage == .developing) {
                items.append(Item(id: "soon-\(req.id)", kind: .dueSoon, tone: .urgent, title: req.title,
                                  detail: "\(days == 0 ? "今天" : "\(days) 天后")上线，还在\(req.stage.rawValue)\(branchNote)", requirementId: req.id))
            } else if req.presence == .missing || req.presence == .unreadable {
                items.append(Item(id: "unreadable-\(req.id)", kind: .unreadable, tone: .info, title: req.title,
                                  detail: String(branchNote.dropFirst()), requirementId: req.id))
            }
            // remind_at 存的是 16 位本地时间 YYYY-MM-DDTHH:MM，和 stamp 前 16 位直接比较
            let remind = req.remindAt.replacingOccurrences(of: " ", with: "T")
            if !remind.isEmpty, remind <= String(nowStamp.prefix(16)), req.reminderAck != req.remindAt {
                items.append(Item(id: "remind-\(req.id)", kind: .reminder, tone: .info, title: req.title,
                                  detail: "提醒时间到了（\(req.remindAt.replacingOccurrences(of: "T", with: " ").prefix(16))）", requirementId: req.id))
            }
        }
        // 已上线的需求，分支上又有新提交、还没记修复：问一句是不是在修问题
        for req in requirements where req.stage == .shipped && req.reworkCommits > 0 && !req.shippedOid.isEmpty
            && !requirements.contains(where: { $0.parentId == req.id && $0.isOpen }) {
            items.append(Item(id: "rework-\(req.id)", kind: .rework, tone: .action, title: req.title,
                              detail: "上线后分支上又有 \(req.reworkCommits) 个提交，在修问题的话记一笔修复", requirementId: req.id))
        }
        let hour = Clock.calendar.component(.hour, from: now)
        if hour >= 17 && todayCommits > 0 && worklogCopiedOn != today {
            items.append(Item(id: "worklog-\(today)", kind: .worklog, tone: .action, title: "今天的报工",
                              detail: "今天 \(todayCommits) 次提交，还没复制报工", requirementId: nil))
        }
        let order: [Kind: Int] = [.overdue: 0, .dueSoon: 1, .release: 2, .submit: 3, .reminder: 4, .worklog: 5, .rework: 6, .unreadable: 7]
        return items.sorted { (order[$0.kind] ?? 9, $0.title) < (order[$1.kind] ?? 9, $1.title) }
    }
}
