import Foundation

/// 当量的统计口径和估算：行数、提交数、文件分类和去重。
extension Equivalent {
    // MARK: 系数（用 tools/calibrate_equivalent.py 按参考数据标定得到的默认值）

    struct Model: Sendable {
        var script = 0.0       // 业务和工具代码：脚本结构
        var markup = 0.0       // 业务和工具代码：模板、样式结构
        var test = 0.0         // 测试代码：全部结构
        var perDay = 0.0       // 每个有提交的日子
        var saturation = 4000.0 // 单个文件结构数 x 按 x/(1+x/saturation) 打折
    }

    static let model = Model(script: 0.601, markup: 0.194, test: 0.311, perDay: 38, saturation: 4000)

    // MARK: 文件分类（和 infer_equivalent.py 的 category 一致）

    enum PlatformCategory: String, Sendable {
        case business, test, tool, config, docs, lock, excluded, other
    }

    private static let configPattern = try! NSRegularExpression(pattern: #"(?:^|[./_-])(?:config|configs|mocks)(?:[./_-]|$)"#)
    private static let testNamePattern = try! NSRegularExpression(pattern: #"\.(spec|test)\."#)

    static func platformCategory(_ path: String) -> PlatformCategory {
        let parts = Set(path.split(separator: "/").map(String.init))
        let name = path.split(separator: "/").last.map(String.init) ?? path
        let suffix: String = {
            guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name.index(after: dot) != name.endIndex else { return "" }
            return String(name[dot...])
        }()
        let lower = suffix.lowercased()
        func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
            regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        if !parts.isDisjoint(with: ["node_modules", "vendor", "dist", "build", "coverage", ".git"]) { return .excluded }
        if ["package-lock.json", "yarn.lock", "pnpm-lock.yaml"].contains(name) { return .lock }
        if [".md", ".txt", ".pdf"].contains(lower) || parts.contains("docs") { return .docs }
        if [".env", ".git", ".babel", ".eslintrc"].contains(where: { name.hasPrefix($0) }) || parts.contains(".runner")
            || matches(configPattern, path) || [".json", ".yaml", ".yml", ".properties"].contains(suffix) { return .config }
        if !parts.isDisjoint(with: [".agents", ".agent", ".trae", "scripts"]) { return .tool }
        if !parts.isDisjoint(with: ["tests", "test", "__tests__"]) || matches(testNamePattern, name) { return .test }
        return [".js", ".jsx", ".ts", ".tsx", ".vue", ".py", ".css", ".scss", ".less", ".java", ".html"].contains(lower) ? .business : .other
    }

    // MARK: 一次提交、一个文件

    struct FileChange: Sendable {
        let path: String
        let category: PlatformCategory
        let key: String          // 改动前后的 blob id：同一份改动只算一次
        var additions = 0
        var deletions = 0
        var script = 0           // 新增的语法结构数
        var markup = 0
    }

    struct CommitRecord: Sendable {
        let projectId: Int
        let sha: String
        let date: Date
        let day: String
        let merge: Bool
        var additions = 0
        var deletions = 0
        var files: [FileChange] = []
        var lines: Int { additions + deletions }
    }

    struct Collected: Sendable {
        var commits: [CommitRecord] = []
        var errors: [String] = []
    }

    struct DayStat: Sendable {
        var equivalent = 0
        var lines = 0
        var commits = 0
    }

    // MARK: 读 Git

    private static func authorPattern(_ author: String) -> String {
        let special = Set("\\.[]*^$")
        return "^" + author.map { special.contains($0) ? "\\\($0)" : String($0) }.joined() + " <"
    }

    /// 一个仓库在 [from, to) 里本人的全部提交（按提交时间）。非合并提交带完整上下文的补丁，用来数语法结构；
    /// 合并提交只要和第一父提交比的行数。
    static func scan(repo: String, projectId: Int, author: String, from: Date, to: Date) throws -> [CommitRecord] {
        let common = ["-c", "core.quotePath=false", "log", "--remotes=origin", "--author=" + authorPattern(author),
                      "--since-as-filter=" + Clock.stamp(from), "--until=" + Clock.stamp(to)]
        let format = "--format=%x01%H%x00%an%x00%cI%x00%P"
        let patches = try Git.output(repo, common + ["--no-merges", "-p", "-w", "-M", "--diff-algorithm=myers",
                                                     "-U100000", "--full-index", "--no-color", "--no-ext-diff", format], timeout: 90)
        let merges = try Git.output(repo, common + ["--merges", "--diff-merges=first-parent", "--numstat", "-w", "--no-renames",
                                                    "--diff-algorithm=myers", format], timeout: 60)
        var records: [CommitRecord] = []
        for chunk in patches.split(separator: "\u{01}", omittingEmptySubsequences: true) {
            guard var record = header(chunk, projectId: projectId, author: author, from: from, to: to, merge: false) else { continue }
            record.files = PatchParser.files(String(chunk))
            record.additions = record.files.reduce(0) { $0 + $1.additions }
            record.deletions = record.files.reduce(0) { $0 + $1.deletions }
            records.append(record)
        }
        for chunk in merges.split(separator: "\u{01}", omittingEmptySubsequences: true) {
            guard var record = header(chunk, projectId: projectId, author: author, from: from, to: to, merge: true) else { continue }
            for line in chunk.split(separator: "\n").dropFirst() {
                let parts = line.split(separator: "\t", maxSplits: 2)
                guard parts.count == 3, let added = Int(parts[0]), let removed = Int(parts[1]) else { continue }
                record.additions += added
                record.deletions += removed
            }
            records.append(record)
        }
        return records
    }

    private static func header(_ chunk: Substring, projectId: Int, author: String, from: Date, to: Date, merge: Bool) -> CommitRecord? {
        let first = chunk.prefix { $0 != "\n" }
        let fields = first.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 3, fields[1] == author, let date = Clock.parseISO(fields[2]), date >= from, date < to else { return nil }
        return CommitRecord(projectId: projectId, sha: fields[0], date: date, day: Clock.dayKey(date), merge: merge)
    }

    /// 所有项目一起收集；停用的项目平台照样统计，所以调用方要把停用项目也传进来。
    static func collect(projects: [Project], author: String, from: Date, to: Date) -> Collected {
        let results = ConcurrentMap.run(projects) { project in
            Result { try scan(repo: project.path, projectId: project.id, author: author, from: from, to: to) }
        }
        var collected = Collected()
        for (project, result) in zip(projects, results) {
            switch result {
            case .success(let list): collected.commits += list
            case .failure(let error):
                // 停用项目的目录可能已经删了，不算错误
                if !project.archived { collected.errors.append("\(project.name)：\(error.localizedDescription)") }
            }
        }
        collected.commits.sort { ($0.date, $0.projectId, $0.sha) < ($1.date, $1.projectId, $1.sha) }
        return collected
    }

    // MARK: 估算

    /// 一个文件对当量的贡献（不含每日底数）。
    static func value(_ file: FileChange, model: Model = model) -> Double {
        let total = Double(file.script + file.markup)
        guard total > 0 else { return 0 }
        let k = 1 / (1 + total / model.saturation)
        switch file.category {
        case .business, .tool: return k * (model.script * Double(file.script) + model.markup * Double(file.markup))
        case .test: return k * model.test * total
        default: return 0
        }
    }

    /// 按天汇总：同一份改动只算第一次（按提交时间先后）。返回每天的当量、行数、提交数，以及每个项目的当量（不含底数）。
    static func days(_ commits: [CommitRecord], model: Model = model) -> (days: [String: DayStat], perProject: [Int: [String: Double]]) {
        var seen = Set<String>()
        var raw: [String: Double] = [:]
        var stats: [String: DayStat] = [:]
        var perProject: [Int: [String: Double]] = [:]
        for commit in commits {
            stats[commit.day, default: DayStat()].lines += commit.lines
            stats[commit.day, default: DayStat()].commits += 1
            guard !commit.merge else { continue }
            for file in commit.files {
                if !file.key.isEmpty, !seen.insert(file.key).inserted { continue }
                let v = value(file, model: model)
                raw[commit.day, default: 0] += v
                perProject[commit.projectId, default: [:]][commit.day, default: 0] += v
            }
        }
        for day in stats.keys {
            stats[day]!.equivalent = Int((model.perDay + (raw[day] ?? 0)).rounded())
        }
        return (stats, perProject)
    }

    static func summary(projects: [Project], author: String, now: Date = Date()) -> Summary {
        var summary = Summary(asOf: now)
        let startWeek = weekStart(now), startMonth = monthStart(now)
        let earliest = min(startWeek, startMonth)
        let collected = collect(projects: projects, author: author, from: earliest, to: now.addingTimeInterval(1))
        summary.errors = collected.errors
        summary.available = collected.errors.isEmpty
        let (days, perProject) = Self.days(collected.commits)
        let weekKey = Clock.dayKey(startWeek), monthKey = Clock.dayKey(startMonth)
        for (day, stat) in days {
            if day >= weekKey { summary.week += stat.equivalent }
            guard day >= monthKey else { continue }
            summary.month += stat.equivalent
            summary.monthLines += stat.lines
            summary.monthCommits += stat.commits
            summary.daily[day] = stat.equivalent
            summary.dailyLines[day] = stat.lines
            summary.dailyCommits[day] = stat.commits
        }
        for project in projects {
            let values = perProject[project.id] ?? [:]
            let week = values.filter { $0.key >= weekKey }.values.reduce(0, +)
            let month = values.filter { $0.key >= monthKey }.values.reduce(0, +)
            summary.projects.append(ProjectTotal(id: project.id, name: project.name, week: Int(week.rounded()), month: Int(month.rounded())))
        }
        return summary
    }
}

// MARK: 补丁解析和结构计数

/// 读 `git log -p -U100000 --full-index` 的输出：每个文件一段，上下文是整份文件，所以 .vue 能分清模板、脚本、样式。
enum PatchParser {
    enum Section { case script, template, style, none }

    static func files(_ text: String) -> [Equivalent.FileChange] {
        var result: [Equivalent.FileChange] = []
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)[...]
        lines = lines.drop { !$0.hasPrefix("diff --git ") }
        var current: Builder?
        var oldLeft = 0, newLeft = 0
        func finish() { if let builder = current, let change = builder.build() { result.append(change) }; current = nil }
        for line in lines {
            if oldLeft > 0 || newLeft > 0 {
                guard let first = line.first else { oldLeft -= 1; newLeft -= 1; current?.line(" ", ""); continue }
                let body = line.dropFirst()
                switch first {
                case "+": newLeft -= 1; current?.line("+", body)
                case "-": oldLeft -= 1; current?.line("-", body)
                case " ": oldLeft -= 1; newLeft -= 1; current?.line(" ", body)
                default: break   // "\ No newline at end of file"
                }
                continue
            }
            if line.hasPrefix("diff --git ") {
                finish()
                current = Builder()
            } else if line.hasPrefix("index ") {
                current?.key = String(line.dropFirst(6).split(separator: " ").first ?? "")
            } else if line.hasPrefix("--- ") {
                current?.oldPath = path(line.dropFirst(4), prefix: "a/")
            } else if line.hasPrefix("+++ ") {
                current?.newPath = path(line.dropFirst(4), prefix: "b/")
            } else if line.hasPrefix("@@ ") {
                (oldLeft, newLeft) = hunkCounts(line)
            } else if line.hasPrefix("Binary files ") {
                current?.binary = true
            }
        }
        finish()
        return result
    }

    private static func path(_ raw: Substring, prefix: String) -> String? {
        var value = String(raw)
        if value == "/dev/null" { return nil }
        if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 { value = String(value.dropFirst().dropLast()) }
        if value.hasPrefix(prefix) { value = String(value.dropFirst(prefix.count)) }
        return value
    }

    private static func hunkCounts(_ line: Substring) -> (Int, Int) {
        // @@ -a,b +c,d @@
        let parts = line.split(separator: " ")
        func count(_ token: Substring) -> Int {
            let pieces = token.dropFirst().split(separator: ",")
            return pieces.count > 1 ? Int(pieces[1]) ?? 0 : 1
        }
        guard parts.count >= 3 else { return (0, 0) }
        return (count(parts[1]), count(parts[2]))
    }

    final class Builder {
        var key = ""
        var oldPath: String?
        var newPath: String?
        var binary = false
        var additions = 0, deletions = 0
        var section: Section = .none
        var kind: Kind?
        var plus: [Section: [String: Int]] = [:]
        var minus: [Section: [String: Int]] = [:]
        // 改动前、改动后各一份词法状态：上下文行两边都走，"-" 只走旧的，"+" 只走新的
        var oldLexer = Lexer(mode: .js)
        var newLexer = Lexer(mode: .js)

        enum Kind { case vue, script, style, python, other }

        var filePath: String { newPath ?? oldPath ?? "" }

        func resolveKind() -> Kind {
            if let kind { return kind }
            let lower = filePath.lowercased()
            let k: Kind
            if lower.hasSuffix(".vue") { k = .vue }
            else if [".js", ".jsx", ".ts", ".tsx", ".mjs", ".cjs", ".mts", ".cts"].contains(where: lower.hasSuffix) { k = .script }
            else if [".css", ".scss", ".less", ".sass"].contains(where: lower.hasSuffix) { k = .style }
            else if lower.hasSuffix(".py") { k = .python }
            else { k = .other }
            kind = k
            let mode: Lexer.Mode = k == .python ? .python : (k == .style ? .css : .js)
            oldLexer = Lexer(mode: mode); newLexer = Lexer(mode: mode)
            return k
        }

        private var counted: Bool?

        func line(_ mark: Character, _ body: Substring) {
            if mark == "+" { additions += 1 } else if mark == "-" { deletions += 1 }
            // 只给算当量的文件分词：node_modules、lock、文档这类只数行数
            if counted == nil { counted = [.business, .test, .tool].contains(Equivalent.platformCategory(filePath)) }
            guard counted == true else { return }
            let kind = resolveKind()
            var target: Section
            switch kind {
            case .vue:
                if !oldLexer.busy && !newLexer.busy, let next = Self.vueBoundary(body) {
                    section = next
                    let mode: Lexer.Mode = next == .style ? .css : .js
                    oldLexer = Lexer(mode: mode); newLexer = Lexer(mode: mode)
                    return
                }
                target = section
            case .script, .python, .other: target = .script
            case .style: target = .style
            }
            guard target != .none else { return }
            if target == .template {
                guard mark != " " else { return }
                record(mark, target, Tokens.templateAtoms(body))
                return
            }
            switch mark {
            case "+": record(mark, target, newLexer.tokens(body))
            case "-": record(mark, target, oldLexer.tokens(body))
            default: _ = oldLexer.tokens(body); _ = newLexer.tokens(body)
            }
        }

        private func record(_ mark: Character, _ target: Section, _ atoms: [String]) {
            guard !atoms.isEmpty else { return }
            if mark == "+" { for atom in atoms { plus[target, default: [:]][atom, default: 0] += 1 } }
            else { for atom in atoms { minus[target, default: [:]][atom, default: 0] += 1 } }
        }

        /// .vue 顶层块：<template> / <script> / <style> 写在行首。
        static func vueBoundary(_ body: Substring) -> Section? {
            guard body.first == "<" else { return nil }
            if body.hasPrefix("<template") { return .template }
            if body.hasPrefix("<script") { return .script }
            if body.hasPrefix("<style") { return .style }
            if body.hasPrefix("</template") || body.hasPrefix("</script") || body.hasPrefix("</style") { return Section.none }
            return nil
        }

        func added(_ section: Section) -> Int {
            let p = plus[section] ?? [:], m = minus[section] ?? [:]
            return p.reduce(0) { $0 + max(0, $1.value - (m[$1.key] ?? 0)) }
        }

        func build() -> Equivalent.FileChange? {
            let path = filePath
            guard !path.isEmpty, !binary else { return nil }
            let category = Equivalent.platformCategory(path)
            var change = Equivalent.FileChange(path: path, category: category, key: key)
            change.additions = additions
            change.deletions = deletions
            if [.business, .test, .tool].contains(category) {
                change.script = added(.script)
                change.markup = added(.template) + added(.style)
            }
            return change
        }
    }
}

/// 逐行的小词法器，状态跨行保留：块注释、跨行字符串（JS 反引号、Python 三引号）里的内容不拆词，
/// 一段字符串只算一个单元，接近语法树里一个字面量节点。
struct Lexer {
    enum Mode { case js, python, css }
    let mode: Mode
    private var inComment = false
    private var openString: [Unicode.Scalar]?

    init(mode: Mode) { self.mode = mode }

    var busy: Bool { inComment || openString != nil }

    private static func isIdentStart(_ c: Unicode.Scalar) -> Bool {
        c == "_" || c == "$" || CharacterSet.letters.contains(c)
    }
    private static func isIdentPart(_ c: Unicode.Scalar, css: Bool) -> Bool {
        isIdentStart(c) || CharacterSet.decimalDigits.contains(c) || (css && c == "-")
    }

    mutating func tokens(_ line: Substring) -> [String] {
        let chars = Array(line.unicodeScalars)
        var out: [String] = []
        var i = 0
        func starts(_ s: [Unicode.Scalar], at j: Int) -> Bool {
            j + s.count <= chars.count && Array(chars[j..<j + s.count]) == s
        }
        /// 从 j 开始找结束符（跳过转义），返回结束符之后的位置
        func close(_ delim: [Unicode.Scalar], from j: Int) -> Int? {
            var k = j
            while k < chars.count {
                if chars[k] == "\\" { k += 2; continue }
                if starts(delim, at: k) { return k + delim.count }
                k += 1
            }
            return nil
        }
        let blockOpen: [Unicode.Scalar] = ["/", "*"], blockClose: [Unicode.Scalar] = ["*", "/"]
        while i < chars.count {
            if inComment {
                guard let end = close(blockClose, from: i) else { return out }
                inComment = false; i = end; continue
            }
            if let delim = openString {
                guard let end = close(delim, from: i) else { return out }
                openString = nil; i = end; continue
            }
            let c = chars[i]
            if c == " " || c == "\t" || c == "\r" { i += 1; continue }
            if mode != .python && starts(blockOpen, at: i) { inComment = true; i += 2; continue }
            if mode != .python && starts(["/", "/"], at: i) { break }
            if mode == .python && c == "#" { break }
            if mode == .python && (starts(["\"", "\"", "\""], at: i) || starts(["'", "'", "'"], at: i)) {
                let delim = Array(chars[i..<i + 3])
                out.append("S")
                if let end = close(delim, from: i + 3) { i = end } else { openString = delim; return out }
                continue
            }
            if mode == .js && c == "`" {
                out.append("S")
                if let end = close(["`"], from: i + 1) { i = end } else { openString = ["`"]; return out }
                continue
            }
            if c == "\"" || c == "'" {
                let end = close([c], from: i + 1) ?? chars.count
                out.append(String(String.UnicodeScalarView(chars[i..<end])))
                i = end; continue
            }
            if Self.isIdentStart(c) {
                var j = i + 1
                while j < chars.count, Self.isIdentPart(chars[j], css: mode == .css) { j += 1 }
                out.append(String(String.UnicodeScalarView(chars[i..<j]))); i = j; continue
            }
            if CharacterSet.decimalDigits.contains(c) {
                var j = i + 1
                while j < chars.count, CharacterSet.decimalDigits.contains(chars[j]) || chars[j] == "." { j += 1 }
                out.append(String(String.UnicodeScalarView(chars[i..<j]))); i = j; continue
            }
            out.append(String(c)); i += 1
        }
        return out
    }
}

/// 模板的结构单元：标签、属性（连同取值）、插值、文本。
enum Tokens {
    private static let tag = try! NSRegularExpression(pattern: #"<([A-Za-z][\w-]*)"#)
    private static let attribute = try! NSRegularExpression(pattern: #"([:@#]?[A-Za-z_][\w:.@\[\]-]*)\s*=\s*("[^"]*"|'[^']*')"#)
    private static let interpolation = try! NSRegularExpression(pattern: #"\{\{(.*?)\}\}"#)
    private static let markupNoise = try! NSRegularExpression(pattern: #"<[^>]*>?|^[^<]*?>|\{\{.*?\}\}|[:@#]?[A-Za-z_][\w:.@\[\]-]*\s*=\s*("[^"]*"|'[^']*')"#)

    private static func squash(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func templateAtoms(_ body: Substring) -> [String] {
        let text = String(body)
        if text.trimmingCharacters(in: .whitespaces).hasPrefix("<!--") { return [] }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        var atoms: [String] = []
        for m in tag.matches(in: text, range: range) { atoms.append("E|" + ns.substring(with: m.range(at: 1))) }
        for m in attribute.matches(in: text, range: range) {
            atoms.append("A|" + ns.substring(with: m.range(at: 1)) + "|" + squash(ns.substring(with: m.range(at: 2))))
        }
        for m in interpolation.matches(in: text, range: range) { atoms.append("X|" + squash(ns.substring(with: m.range(at: 1)))) }
        let rest = squash(markupNoise.stringByReplacingMatches(in: text, range: range, withTemplate: " "))
        if rest.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) { atoms.append("T|" + rest) }
        return atoms
    }
}
