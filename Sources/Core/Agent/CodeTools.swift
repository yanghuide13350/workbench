import Foundation

/// 读源码的工具。只在可信接口下注册（见 AgentTools.available），结果都标记为敏感。
/// 只读当前检出的工作区里被 Git 跟踪的文件，路径限定在项目目录内。
enum CodeTools {
    static let all: [AgentTool] = [search, files, read, usages]

    private static func schema(_ properties: [String: [String: Any]], required: [String]) -> String {
        let object: [String: Any] = ["type": "object", "properties": properties, "required": required]
        return String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
    }
    private static let projectParam: [String: Any] = ["type": "string", "description": "项目名称或编号"]

    /// 只认仓库内的相对路径：不能是绝对路径，不能有 ..，不能以 - 开头（防止被当成 git 参数）。
    static func relativePath(_ raw: String) throws -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.hasPrefix("./") { path.removeFirst(2) }
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("-"), !path.hasPrefix("~"),
              !path.split(separator: "/").contains("..") else { throw UserError("路径要写成项目里的相对路径，比如 src/views/a.vue") }
        return path
    }

    private static func branchNote(_ project: Project) -> String {
        Checkout.currentBranch(project.path).map { "按当前检出的分支 \($0)" } ?? "按当前工作区"
    }

    private static func line(_ text: Substring, max: Int = 240) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.count > max ? String(trimmed.prefix(max)) + "…" : trimmed
    }

    static let search = AgentTool(
        spec: ToolSpec(name: "search_code",
                       description: "在项目源码里搜文字（git grep，只搜被 Git 跟踪的文件）。返回 文件:行号: 内容。默认按普通文字匹配、不区分大小写；regex=true 时按扩展正则。",
                       schema: schema([
                        "project": projectParam, "query": ["type": "string"],
                        "regex": ["type": "boolean"], "path": ["type": "string", "description": "只搜这个目录或文件，比如 src/views"],
                        "limit": ["type": "integer", "description": "最多返回几行，默认 80"],
                       ], required: ["project", "query"])),
        risk: .read, readsSource: true, label: "搜代码"
    ) { context, args in
        let project = try context.project(args.string("project"))
        let query = try args.required("query")
        var command = ["grep", "-n", "-I", "-i", "--no-color", args.bool("regex") ? "-E" : "-F", "-e", query]
        if let path = args.string("path") { command += ["--", try relativePath(path)] }
        let result = Git.run(project.path, command, timeout: 30)
        if result.status == 1 { return ToolOutput(text: "没有搜到「\(query)」（\(branchNote(project))）", summary: "没搜到", sensitive: true) }
        guard result.ok else { throw UserError("搜索失败：\(result.error.prefix(200))") }
        let lines = result.output.split(separator: "\n")
        let limit = args.int("limit", 80, max: 300)
        let files = Set(lines.map { $0.split(separator: ":", maxSplits: 1).first ?? "" }).count
        var text = "\(branchNote(project))，\(files) 个文件里共 \(lines.count) 处：\n" + lines.prefix(limit).map { line($0, max: 300) }.joined(separator: "\n")
        if lines.count > limit { text += "\n…还有 \(lines.count - limit) 处没列出，缩小范围再搜" }
        return ToolOutput(text: ToolOutput.clip(text), summary: "\(files) 个文件 · \(lines.count) 处", sensitive: true)
    }

    static let files = AgentTool(
        spec: ToolSpec(name: "list_files",
                       description: "列出项目里被 Git 跟踪的文件。可以限定目录，可以按文件名关键字过滤。",
                       schema: schema([
                        "project": projectParam, "path": ["type": "string", "description": "目录，比如 src/components"],
                        "name": ["type": "string", "description": "文件名里包含的文字"],
                        "limit": ["type": "integer", "description": "默认 300"],
                       ], required: ["project"])),
        risk: .read, readsSource: true, label: "看文件列表"
    ) { context, args in
        let project = try context.project(args.string("project"))
        var command = ["ls-files"]
        if let path = args.string("path") { command += ["--", try relativePath(path)] }
        var paths = try Git.output(project.path, command, timeout: 30).split(separator: "\n").map(String.init)
        if let name = args.string("name") { paths = paths.filter { ($0 as NSString).lastPathComponent.localizedCaseInsensitiveContains(name) } }
        let limit = args.int("limit", 300, max: 1000)
        var text = "\(paths.count) 个文件：\n" + paths.prefix(limit).joined(separator: "\n")
        if paths.count > limit { text += "\n…还有 \(paths.count - limit) 个没列出" }
        return ToolOutput(text: ToolOutput.clip(text), summary: "\(paths.count) 个文件", sensitive: true)
    }

    static let read = AgentTool(
        spec: ToolSpec(name: "read_file",
                       description: "读项目里一个文件的内容，带行号。一次最多 400 行，用 start_line、end_line 分段读。",
                       schema: schema([
                        "project": projectParam, "path": ["type": "string"],
                        "start_line": ["type": "integer"], "end_line": ["type": "integer"],
                       ], required: ["project", "path"])),
        risk: .read, readsSource: true, label: "读文件"
    ) { context, args in
        let project = try context.project(args.string("project"))
        let path = try relativePath(try args.required("path"))
        let text = try readFile(project: project, path: path)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let start = args.int("start_line", 1, max: max(1, lines.count))
        let end = min(lines.count, max(start, (Int(args.string("end_line") ?? "") ?? (start + 299))), start + 399)
        let body = (start...max(start, end)).compactMap { n in lines[safe: n - 1].map { "\(n)\t\($0)" } }.joined(separator: "\n")
        let header = "\(path)（共 \(lines.count) 行，这里是 \(start)–\(end) 行，\(branchNote(project))）\n"
        return ToolOutput(text: ToolOutput.clip(header + body), summary: "\(path) \(start)–\(end) 行", sensitive: true)
    }

    /// 文件必须真的在项目目录里（解析符号链接后再比），不读二进制和超大文件。
    static func readFile(project: Project, path: String) throws -> String {
        let root = URL(fileURLWithPath: project.path).resolvingSymlinksInPath().path
        let full = URL(fileURLWithPath: root).appendingPathComponent(path).resolvingSymlinksInPath().path
        guard full.hasPrefix(root + "/") else { throw UserError("只能读项目目录里的文件") }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: full),
              attributes[.type] as? FileAttributeType == .typeRegular else { throw UserError("文件不存在：\(path)") }
        guard (attributes[.size] as? Int ?? 0) <= 2_000_000 else { throw UserError("文件太大（超过 2MB），用 search_code 搜关键位置") }
        guard let data = FileManager.default.contents(atPath: full) else { throw UserError("读不了：\(path)") }
        guard !data.prefix(8000).contains(0) else { throw UserError("这是二进制文件，读不了") }
        return String(decoding: data, as: UTF8.self)
    }

    /// 组件名的几种写法：ConfirmButton、confirm-button。
    static func nameVariants(_ raw: String) -> [String] {
        var base = (raw as NSString).lastPathComponent
        if let dot = base.firstIndex(of: "."), dot != base.startIndex { base = String(base[..<dot]) }
        if base.lowercased() == "index" { base = ((raw as NSString).deletingLastPathComponent as NSString).lastPathComponent }
        let parts: [String]
        if base.contains("-") || base.contains("_") {
            parts = base.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { $0.lowercased() }
        } else {
            var words: [String] = [], current = ""
            for ch in base {
                if ch.isUppercase, !current.isEmpty { words.append(current); current = "" }
                current.append(ch)
            }
            if !current.isEmpty { words.append(current) }
            parts = words.map { $0.lowercased() }
        }
        let pascal = parts.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        let kebab = parts.joined(separator: "-")
        return Array(Set([base, pascal, kebab].filter { !$0.isEmpty }))
            .filter { $0.range(of: "^[A-Za-z0-9_$-]+$", options: .regularExpression) != nil }.sorted()
    }

    static let usages = AgentTool(
        spec: ToolSpec(name: "find_usages",
                       description: "查一个组件、函数或文件被哪些文件引用：匹配 import/require 和模板里的标签写法（ConfirmButton 和 confirm-button 都算）。路径里有 views、pages 或 page 目录的算页面。只查直接引用；间接引用要对结果里的组件再查一次。",
                       schema: schema([
                        "project": projectParam,
                        "name": ["type": "string", "description": "组件名、函数名或文件路径，比如 ConfirmButton 或 src/components/ConfirmButton.vue"],
                       ], required: ["project", "name"])),
        risk: .read, readsSource: true, label: "查引用"
    ) { context, args in
        let project = try context.project(args.string("project"))
        let raw = try args.required("name")
        let variants = nameVariants(raw)
        guard !variants.isEmpty else { throw UserError("名字只能有字母、数字、下划线和连字符") }
        let names = variants.joined(separator: "|")
        // 标签：<Name 后面跟空白、/、> 或行尾；引用：import / require 那一行里出现名字
        let pattern = "(<(\(names))([[:space:]/>]|$))|((import|require|from).*[^A-Za-z0-9_$-](\(names))([^A-Za-z0-9_$-]|$))"
        let result = Git.run(project.path, ["grep", "-n", "-I", "--no-color", "-E", "-e", pattern], timeout: 30)
        if result.status == 1 { return ToolOutput(text: "没找到引用「\(raw)」的地方（试过：\(variants.joined(separator: "、"))）", summary: "没有引用", sensitive: true) }
        guard result.ok else { throw UserError("查找失败：\(result.error.prefix(200))") }
        var byFile: [String: [String]] = [:]
        let own = raw.contains("/") ? (try? relativePath(raw)) : nil
        for entry in result.output.split(separator: "\n") {
            let parts = entry.split(separator: ":", maxSplits: 2)
            guard parts.count == 3 else { continue }
            let file = String(parts[0])
            if file == own { continue }
            byFile[file, default: []].append("\(parts[1]): \(line(parts[2], max: 160))")
        }
        let isPage = { (path: String) in ["views", "pages", "page"].contains { path.contains("/\($0)/") || path.hasPrefix("\($0)/") } }
        let pages = byFile.keys.filter(isPage).sorted(), others = byFile.keys.filter { !isPage($0) }.sorted()
        func block(_ files: [String]) -> String {
            files.prefix(150).map { file in "\(file)\n" + byFile[file]!.prefix(3).map { "  " + $0 }.joined(separator: "\n") }.joined(separator: "\n")
        }
        let text = """
        \(branchNote(project))，按 \(variants.joined(separator: "、")) 查，\(byFile.count) 个文件直接引用，其中页面 \(pages.count) 个。
        【页面】
        \(pages.isEmpty ? "（无）" : block(pages))
        【其他文件】
        \(others.isEmpty ? "（无）" : block(others))
        """
        return ToolOutput(text: ToolOutput.clip(text), summary: "\(byFile.count) 个文件 · 页面 \(pages.count) 个", sensitive: true)
    }
}
