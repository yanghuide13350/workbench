import Foundation

/// 当量：按代码行数和语法结构加权估算，系数可以用 tools/calibrate_equivalent.py 按你自己的参考数据标定。
/// 选提交、数行数的规则：origin 上的提交、作者精确匹配、按北京时间的提交日期、合并提交也算、忽略空白、识别改名（挪文件不算行数）。
/// 当量本身是估算：只看非合并提交里新增的语法结构，同一份改动只算一次，单个文件改得越多折扣越大。
enum Equivalent {
    struct ProjectTotal: Identifiable, Sendable {
        let id: Int
        let name: String
        let week: Int
        let month: Int
    }

    struct Summary: Sendable {
        var week = 0
        var month = 0
        var daily: [String: Int] = [:]
        /// 和平台一致的代码行数、提交数（含合并提交）
        var dailyLines: [String: Int] = [:]
        var dailyCommits: [String: Int] = [:]
        var monthLines = 0
        var monthCommits = 0
        var projects: [ProjectTotal] = []
        var available = true
        var errors: [String] = []
        var asOf = Date()
    }

    /// 旧的路径分类，报表的"改了哪些源码"还在用；当量用 PlatformCategory。
    static let sourceExtensions: Set<String> = ["c", "cc", "cpp", "cs", "css", "go", "h", "hpp", "html", "java", "js", "jsx", "kt", "less", "php", "py", "rb", "rs", "scss", "sh", "sql", "svelte", "swift", "ts", "tsx", "vue"]
    static let excludedParts: Set<String> = ["node_modules", "vendor", "dist", "build", "target", "coverage", ".next", ".nuxt", "out", "docs", ".agents", ".agent", ".trae", ".codex"]
    static let generatedParts: Set<String> = ["node_modules", "vendor", "dist", "build", "target", "coverage", ".next", ".nuxt", "out", ".codex"]
    static let agentParts: Set<String> = [".agents", ".trae", ".agent"]
    static let agentExtensions: Set<String> = ["py", "js", "ts", "sh"]

    enum Category { case code, test, agent }

    static func category(_ rawPath: String) -> Category? {
        let path = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        let parts = path.split(separator: "/").map(String.init)
        if parts.contains(where: generatedParts.contains) { return nil }
        let name = parts.last ?? ""
        let ext: String = {
            guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
            return String(name[name.index(after: dot)...]).lowercased()
        }()
        if parts.contains(where: agentParts.contains) { return agentExtensions.contains(ext) ? .agent : nil }
        guard sourceExtensions.contains(ext), !parts.contains(where: excludedParts.contains) else { return nil }
        let lowered = path.lowercased()
        return lowered.contains("test") || lowered.contains(".spec.") ? .test : .code
    }

    static func monthStart(_ now: Date) -> Date {
        Clock.calendar.date(from: Clock.calendar.dateComponents([.year, .month], from: now))!
    }

    static func weekStart(_ now: Date) -> Date {
        let day = Clock.calendar.startOfDay(for: now)
        let weekday = Clock.calendar.component(.weekday, from: day)   // 周日 = 1
        let offset = (weekday + 5) % 7                                // 周一 = 0
        return Clock.calendar.date(byAdding: .day, value: -offset, to: day)!
    }
}

enum ConcurrentMap {
    /// 每个仓库一个线程并行跑 git，按输入顺序返回结果。
    static func run<T, R>(_ items: [T], _ transform: @escaping (T) -> R) -> [R] {
        var results = [R?](repeating: nil, count: items.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: items.count) { index in
            let value = transform(items[index])
            lock.lock(); results[index] = value; lock.unlock()
        }
        return results.map { $0! }
    }
}
