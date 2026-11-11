import Foundation

/// 今天页「助手看过了」：每次扫描完，用规则把需求和分支过一遍，挑出待办里没有的几件事。
/// 全部用现有数据算，不调模型：准、快、不花钱。每条带一个跳转，可选一句话交给助手接着查。
enum Suggestions {
    struct Item: Identifiable, Hashable, Sendable {
        enum Action: Hashable, Sendable {
            case branches(BranchCategory?)
            case requirement(String)
        }
        let id: String
        let symbol: String
        let title: String
        let detail: String
        let action: Action
        let actionLabel: String
        /// 点「问助手」时发出去的问题；nil 表示不需要。
        let question: String?
    }

    static func make(requirements: [Requirement], branches: [BranchInfo], today: String = Clock.dayKey()) -> [Item] {
        var items: [Item] = []
        let branchIndex = Dictionary(branches.map { ("\($0.projectId)\u{0}\($0.name)", $0) }, uniquingKeysWith: { a, _ in a })

        // 1. 进行中的需求，分支好几天没动、上线日又不远（3 天内的待办里已经提醒了，这里看 4–10 天）
        for req in requirements where req.isOpen && req.stage == .developing {
            guard let days = Clock.daysBetween(today, req.releaseDate), (4...10).contains(days),
                  let branch = branchIndex["\(req.projectId)\u{0}\(req.branchName)"], let idle = branch.daysIdle, idle >= 3 else { continue }
            items.append(Item(id: "stalled-\(req.id)", symbol: "hourglass", title: req.title,
                              detail: "分支 \(idle) 天没有新提交，\(days) 天后上线", action: .requirement(req.id), actionLabel: "看需求",
                              question: "「\(req.title)」最近几天没动，按现在的进度能按时上线吗？还差什么？"))
        }

        // 2. 还没开始的需求，一周内要上线
        for req in requirements where req.isOpen && req.stage == .todo && !req.isFix {
            guard let days = Clock.daysBetween(today, req.releaseDate), (4...7).contains(days) else { continue }
            items.append(Item(id: "notstarted-\(req.id)", symbol: "flag", title: req.title,
                              detail: "\(days) 天后上线，还没建分支", action: .requirement(req.id), actionLabel: "去建分支", question: nil))
        }

        // 3. 最近改过、只在本地的分支：电脑出问题就丢了
        let unpushed = branches.filter { !$0.isMainline && $0.localOid != nil && $0.remoteOid == nil && ($0.daysIdle ?? 99) <= 14 && $0.category != .cleanable }
        if !unpushed.isEmpty {
            let names = unpushed.prefix(3).map(\.name).joined(separator: "、") + (unpushed.count > 3 ? " 等" : "")
            items.append(Item(id: "unpushed", symbol: "icloud.slash", title: "\(unpushed.count) 个分支只在本地，还没推到远端",
                              detail: names, action: .branches(nil), actionLabel: "看分支", question: nil))
        }

        // 4. 可清理的分支
        let cleanable = branches.filter { $0.category == .cleanable }
        if !cleanable.isEmpty {
            let projects = Set(cleanable.map(\.projectName)).sorted()
            items.append(Item(id: "cleanable", symbol: "scissors", title: "\(cleanable.count) 个分支可以清理了",
                              detail: "已经上线、过了观察期 · " + projects.prefix(3).joined(separator: "、") + (projects.count > 3 ? " 等" : ""),
                              action: .branches(.cleanable), actionLabel: "去清理",
                              question: "可清理的分支里，有没有最近还有提交、或者看起来不该删的？"))
        }
        return items
    }
}
