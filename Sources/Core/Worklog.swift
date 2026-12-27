import Foundation

/// 本人提交：本地和远端跟踪分支都算，按提交时间归到本机日期。与 Python 版 git_worklog_month 对应。
enum Worklog {
    struct Commit: Identifiable, Hashable, Sendable {
        var id: String { "\(projectId)-\(sha)" }
        let sha: String
        let committedAt: Date
        let day: String
        let message: String
        let projectId: Int
        let projectName: String
        var subject: String { message.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? "" }
        var body: String {
            let parts = message.split(separator: "\n", maxSplits: 1)
            return parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        }
    }

    struct Month: Sendable {
        var key: String
        var commits: [Commit] = []
        var daily: [String: Int] = [:]
        var errors: [String] = []
        func commits(on day: String) -> [Commit] { commits.filter { $0.day == day } }
    }

    static func month(_ key: String, projects: [Project], author: String) -> Month {
        guard let start = Clock.date(fromKey: key + "-01"),
              let next = Clock.calendar.date(byAdding: .month, value: 1, to: start) else { return Month(key: key) }
        return range(from: key + "-01", through: Clock.addDays(Clock.dayKey(next), -1), projects: projects, author: author, label: key)
    }

    /// 任意日期范围（含首尾两天）里本人的提交，所有项目一起查。
    static func range(from startKey: String, through endKey: String, projects: [Project], author: String, label: String? = nil) -> Month {
        let result = Month(key: label ?? "\(startKey)~\(endKey)")
        guard let start = Clock.date(fromKey: startKey), let last = Clock.date(fromKey: endKey),
              let end = Clock.calendar.date(byAdding: .day, value: 1, to: last) else { return result }
        return read(projects: projects, author: author, key: result.key, start: start, end: end)
    }

    static func history(projects: [Project], author: String) -> Month {
        read(projects: projects, author: author, key: "history", start: nil,
             end: Clock.calendar.date(byAdding: .day, value: 1, to: Clock.calendar.startOfDay(for: Date()))!)
    }

    private static func read(projects: [Project], author: String, key: String, start: Date?, end: Date) -> Month {
        var result = Month(key: key)
        let since = start.map { ["--since-as-filter=" + Clock.stamp($0)] } ?? []
        let outputs = ConcurrentMap.run(projects) { project -> Result<String, Error> in
            Result {
                try Git.output(project.path, ["log", "--branches", "--remotes", "--no-merges",
                                              "--fixed-strings", "--author=" + author, "--until=" + Clock.stamp(end),
                                              "--format=%H%x00%an%x00%ct%x00%B%x00"] + since, timeout: 60)
            }
        }
        var seen = Set<String>()
        for (project, output) in zip(projects, outputs) {
            switch output {
            case .failure(let error):
                result.errors.append("\(project.name)：\(error.localizedDescription)")
            case .success(let text):
                let fields = text.components(separatedBy: "\0")
                var offset = 0
                while offset + 4 <= fields.count - 1 {
                    let sha = fields[offset].trimmingCharacters(in: .whitespacesAndNewlines)
                    let name = fields[offset + 1], stamp = fields[offset + 2], message = fields[offset + 3]
                    offset += 4
                    guard name == author, let seconds = TimeInterval(stamp) else { continue }
                    let date = Date(timeIntervalSince1970: seconds)
                    guard date >= (start ?? .distantPast), date < end else { continue }
                    guard seen.insert(project.path + sha).inserted else { continue }
                    result.commits.append(Commit(sha: sha, committedAt: date, day: Clock.dayKey(date),
                                                 message: message.trimmingCharacters(in: .whitespacesAndNewlines),
                                                 projectId: project.id, projectName: project.name))
                }
            }
        }
        result.commits.sort { ($0.committedAt, $0.projectId, $0.sha) > ($1.committedAt, $1.projectId, $1.sha) }
        for commit in result.commits { result.daily[commit.day, default: 0] += 1 }
        return result
    }

    struct SearchIndex: Sendable {
        private let entries: [(Commit, String)]

        init(_ commits: [Commit]) {
            entries = commits.map { ($0, Self.normalize($0.projectName + " " + $0.message) + " " + $0.sha) }
        }

        // 从报工系统粘贴时，项目名空格、换行和列表符号可能发生变化。
        private static func normalize(_ text: String) -> String {
            String(text.lowercased().filter { $0.isLetter || $0.isNumber })
        }

        func matches(_ query: String) -> [Commit] {
            let terms = query.split(whereSeparator: { $0.isWhitespace }).map { Self.normalize(String($0)) }.filter { !$0.isEmpty }
            guard !terms.isEmpty else { return [] }
            return entries.compactMap { commit, content in
                terms.allSatisfy { content.contains($0) } ? commit : nil
            }
        }
    }

    /// 一天的报工文本：和旧版格式一样，按项目分组，每条是完整的提交信息。
    static func reportText(_ commits: [Commit]) -> String {
        var groups: [(String, [Commit])] = []
        for commit in commits.sorted(by: { $0.committedAt > $1.committedAt }) {
            if let index = groups.firstIndex(where: { $0.0 == commit.projectName }) { groups[index].1.append(commit) }
            else { groups.append((commit.projectName, [commit])) }
        }
        return groups.map { name, items in
            "【\(name)】\n" + items.map(\.message).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// 多天的报工：每天一段，标明日期，方便攒几天一起报。
    static func reportText(days: [String], commits: [Commit]) -> String {
        days.compactMap { day -> String? in
            let items = commits.filter { $0.day == day }
            guard !items.isEmpty else { return nil }
            return "\(dayTitle(day))\n" + reportText(items)
        }.joined(separator: "\n\n")
    }

    static func dayTitle(_ day: String) -> String {
        guard let date = Clock.date(fromKey: day) else { return day }
        let names = ["日", "一", "二", "三", "四", "五", "六"]
        return "\(day) 周\(names[Clock.calendar.component(.weekday, from: date) - 1])"
    }
}
