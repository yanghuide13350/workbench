import Foundation

struct ImportCandidate: Identifiable, Hashable, Sendable {
    enum ImportStatus: Hashable, Sendable {
        case new
        case duplicate
        case supplement(existingId: String)
    }

    let id: String
    var title: String
    var groupName: String
    var url: String
    var prodUrl: String
    var color: String
    var icon: String
    var projectIds: [Int]
    var selected: Bool
    var status: ImportStatus
    var conflictTarget: QuickLink?
    var confirmedTarget: QuickLink?

    var isDualEnv: Bool { !url.isEmpty && !prodUrl.isEmpty }
    var primaryUrl: String { url.isEmpty ? prodUrl : url }
    var isDuplicate: Bool {
        if case .duplicate = status { return true }
        return false
    }
    var isSupplement: Bool {
        if case .supplement = status { return true }
        return false
    }

    init(id: String = UUID().uuidString.lowercased(), title: String, groupName: String,
         url: String, prodUrl: String = "", color: String = "", icon: String = "",
         projectIds: [Int] = [], selected: Bool = true, status: ImportStatus = .new) {
        self.id = id
        self.title = title
        self.groupName = groupName
        self.url = url
        self.prodUrl = prodUrl
        self.color = color
        self.icon = icon
        self.projectIds = projectIds
        self.selected = selected
        self.status = status
    }
}

// MARK: 导入解析器

enum LinkImporter {
    /// 将 Git remote 地址转换为可浏览的 HTTP/HTTPS 仓库网页地址。
    static func webURL(fromGitRemote raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasSuffix(".git") { text.removeLast(4) }

        if text.lowercased().hasPrefix("http://") || text.lowercased().hasPrefix("https://") {
            guard var components = URLComponents(string: text),
                  let host = components.host, !host.isEmpty else { return nil }
            components.user = nil
            components.password = nil
            components.query = nil
            components.fragment = nil
            return components.string
        }

        if text.lowercased().hasPrefix("ssh://") {
            guard let components = URLComponents(string: text),
                  let host = components.host, !host.isEmpty else { return nil }
            let path = components.path.hasPrefix("/") ? components.path : "/" + components.path
            return QuickLink.normalizedURL("https://\(host)\(path)")
        }

        // SCP 风格：git@host:group/repo
        if let atIndex = text.firstIndex(of: "@"), let colonIndex = text[atIndex...].firstIndex(of: ":") {
            let host = String(text[text.index(after: atIndex)..<colonIndex])
            let path = String(text[text.index(after: colonIndex)...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !host.isEmpty, !path.isEmpty else { return nil }
            return QuickLink.normalizedURL("https://\(host)/\(path)")
        }
        return nil
    }

    static func fromProjects(_ projects: [Project]) -> [ImportCandidate] {
        var candidates: [ImportCandidate] = []
        for project in projects {
            guard let remote = try? Git.output(project.path, ["remote", "get-url", "origin"]).trimmingCharacters(in: .whitespacesAndNewlines),
                  let web = webURL(fromGitRemote: remote) else { continue }
            candidates.append(ImportCandidate(
                title: project.name,
                groupName: "代码仓库",
                url: web,
                color: LinkColorToken.smartDefault(title: project.name, url: web, group: "代码仓库").rawValue,
                icon: "",
                projectIds: [project.id]
            ))
        }
        return candidates
    }

    /// 解析 Infinity 备份（.infinity / .json）或通用 JSON 站点数组。
    static func parseInfinity(_ data: Data) -> [ImportCandidate] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var rawItems: [(title: String, url: String, color: String, hintGroup: String?)] = []
        var visited = Set<String>()

        func walk(_ node: Any, folderName: String?) {
            if let array = node as? [Any] {
                for element in array { walk(element, folderName: folderName) }
                return
            }
            guard let dict = node as? [String: Any] else { return }

            if let dataObj = dict["data"] as? [String: Any] {
                if let siteObj = dataObj["site"] as? [String: Any], let sites = siteObj["sites"] {
                    walk(sites, folderName: folderName)
                } else if let sites = dataObj["sites"] {
                    walk(sites, folderName: folderName)
                } else {
                    walk(dataObj, folderName: folderName)
                }
            } else if let siteObj = dict["site"] as? [String: Any], let sites = siteObj["sites"] {
                walk(sites, folderName: folderName)
            } else if let sites = dict["sites"] {
                walk(sites, folderName: folderName)
            }

            let name = (dict["name"] as? String) ?? (dict["title"] as? String) ?? ""
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if let children = dict["children"] as? [Any] {
                walk(children, folderName: cleanName.isEmpty ? folderName : cleanName)
            }

            let type = (dict["type"] as? String)?.lowercased() ?? ""
            if type == "app" || type == "folder" { return }

            let rawURL = (dict["target"] as? String) ?? (dict["url"] as? String) ?? (dict["href"] as? String) ?? ""
            guard let normalized = QuickLink.normalizedURL(rawURL), visited.insert(normalized).inserted else { return }

            let title = cleanName.isEmpty ? QuickLink.compactDisplay(for: normalized) : unescapeHTML(cleanName)
            let bgHex = (dict["bgColor"] as? String) ?? (dict["color"] as? String) ?? ""
            let color = bgHex.isEmpty ? "" : LinkColorToken.nearest(hex: bgHex).rawValue
            rawItems.append((title, normalized, color, folderName))
        }

        walk(root, folderName: nil)
        return rawItems.map { item in
            let group = item.hintGroup.flatMap { $0.isEmpty ? nil : $0 } ?? guessGroup(title: item.title, url: item.url)
            let color = item.color.isEmpty ? LinkColorToken.smartDefault(title: item.title, url: item.url, group: group).rawValue : item.color
            return ImportCandidate(title: item.title, groupName: group, url: item.url, color: color)
        }
    }

    /// 解析浏览器导出的 Netscape HTML 书签文件。
    static func parseBookmarksHTML(_ html: String) -> [ImportCandidate] {
        var candidates: [ImportCandidate] = []
        var visited = Set<String>()
        var folderStack: [String] = []
        var pendingFolder: String?

        let tagPattern = try? NSRegularExpression(pattern: #"(?is)<H3[^>]*>(.*?)</H3>|<A[^>]*HREF\s*=\s*"([^"]+)"[^>]*>(.*?)</A>|<DL>|</DL>"#)
        guard let regex = tagPattern else { return [] }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))

        for match in matches {
            let full = ns.substring(with: match.range).lowercased()
            if full == "<dl>" {
                folderStack.append(pendingFolder ?? "")
                pendingFolder = nil
            } else if full == "</dl>" {
                if !folderStack.isEmpty { folderStack.removeLast() }
            } else if match.range(at: 1).location != NSNotFound {
                let rawFolder = stripTags(ns.substring(with: match.range(at: 1)))
                pendingFolder = unescapeHTML(rawFolder).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if match.range(at: 2).location != NSNotFound {
                let rawURL = unescapeHTML(ns.substring(with: match.range(at: 2)))
                guard let normalized = QuickLink.normalizedURL(rawURL), visited.insert(normalized).inserted else { continue }
                let rawTitle = match.range(at: 3).location != NSNotFound ? stripTags(ns.substring(with: match.range(at: 3))) : ""
                let title = unescapeHTML(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
                let finalTitle = title.isEmpty ? QuickLink.compactDisplay(for: normalized) : title
                let folder = folderStack.last(where: { !$0.isEmpty })
                let group = folder ?? guessGroup(title: finalTitle, url: normalized)
                candidates.append(ImportCandidate(
                    title: finalTitle,
                    groupName: group,
                    url: normalized,
                    color: LinkColorToken.smartDefault(title: finalTitle, url: normalized, group: group).rawValue
                ))
            }
        }
        return candidates
    }

    /// 逐行解析批量粘贴的文本：支持 [标题](URL)、标题 网址、标题：网址、纯 URL。
    static func parseText(_ text: String) -> [ImportCandidate] {
        var candidates: [ImportCandidate] = []
        var visited = Set<String>()
        let markdownRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\((https?://[^\s)]+)\)"#)
        let urlRegex = try? NSRegularExpression(pattern: #"https?://[^\s,，;；\]\)]+"#)

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let ns = line as NSString
            let range = NSRange(location: 0, length: ns.length)

            var parsedTitle = ""
            var parsedURL = ""

            if let md = markdownRegex?.firstMatch(in: line, range: range),
               md.range(at: 1).location != NSNotFound,
               md.range(at: 2).location != NSNotFound {
                parsedTitle = ns.substring(with: md.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                parsedURL = ns.substring(with: md.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let match = urlRegex?.firstMatch(in: line, range: range) {
                parsedURL = ns.substring(with: match.range)
                let before = ns.substring(to: match.range.location)
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":-—–|·：,，\t")))
                let after = ns.substring(from: match.range.location + match.range.length)
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":-—–|·：,，\t")))
                parsedTitle = !before.isEmpty ? before : after
            } else {
                let parts = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                if parts.count >= 2, let lastURL = QuickLink.normalizedURL(parts.last!) {
                    parsedURL = lastURL
                    parsedTitle = parts.dropLast().joined(separator: " ")
                        .trimmingCharacters(in: CharacterSet(charactersIn: ":-—–|·："))
                } else if parts.count == 1, let onlyURL = QuickLink.normalizedURL(parts[0]) {
                    parsedURL = onlyURL
                }
            }

            guard let normalized = QuickLink.normalizedURL(parsedURL), visited.insert(normalized).inserted else { continue }
            let finalTitle = parsedTitle.isEmpty ? QuickLink.compactDisplay(for: normalized) : parsedTitle
            let group = guessGroup(title: finalTitle, url: normalized)
            candidates.append(ImportCandidate(
                title: finalTitle,
                groupName: group,
                url: normalized,
                color: LinkColorToken.smartDefault(title: finalTitle, url: normalized, group: group).rawValue
            ))
        }
        return candidates
    }

    private enum EnvKind { case test, prod }
    private static let testSuffixes = ["（测试）", "(测试)", "（测试环境）", "(测试环境)", "·测试", "-测试", "_测试", " 测试", "测试环境", "-test", "·test", "_test", " test", "·uat", "-uat", " uat", "测试"]
    private static let prodSuffixes = ["（生产）", "(生产)", "（生产环境）", "(生产环境)", "·生产", "-生产", "_生产", " 生产", "生产环境", "-prod", "·prod", "_prod", " prod", "（线上）", "(线上)", "线上", "（正式）", "(正式)", "正式", "生产"]

    private static func detect(_ title: String) -> (base: String, env: EnvKind)? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        for suffix in testSuffixes {
            if lower.hasSuffix(suffix.lowercased()) {
                let base = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·-_/")))
                if !base.isEmpty { return (base, .test) }
            }
        }
        for suffix in prodSuffixes {
            if lower.hasSuffix(suffix.lowercased()) {
                let base = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·-_/")))
                if !base.isEmpty { return (base, .prod) }
            }
        }
        return nil
    }

    static func canSupplement(_ existing: QuickLink, with item: ImportCandidate) -> Bool {
        guard existing.groupName == item.groupName else { return false }
        if existing.title.caseInsensitiveCompare(item.title) == .orderedSame { return true }
        guard let original = detect(existing.title),
              original.base.caseInsensitiveCompare(item.title) == .orderedSame else { return false }
        return existing.primaryUrl == (original.env == .test ? item.url : item.prodUrl)
    }

    /// 将同一分组内成对的「测试 / 生产」条目自动合并成单张双环境卡片；
    /// 严格仅在同分组同名测试与生产各唯一（1 对 1）时合并，且跳过 `blockedURLs` 中的条目。
    static func mergeEnvironmentPairs(_ items: [ImportCandidate], blockedURLs: Set<String> = []) -> [ImportCandidate] {
        func mergedGroup(_ current: String) -> String {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed.isEmpty || trimmed == "常用工具") ? "业务系统" : trimmed
        }

        // 第一遍：统计每个 (groupKey, base) 下的测试与生产数量
        var testCounts: [String: Int] = [:]
        var prodCounts: [String: Int] = [:]
        var detected: [(base: String, env: EnvKind, key: String)?] = []
        for item in items {
            if item.isDualEnv || blockedURLs.contains(item.url) {
                detected.append(nil)
                continue
            }
            guard let (base, env) = detect(item.title) else {
                detected.append(nil)
                continue
            }
            let groupKey = item.groupName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let key = "\(groupKey)|\(base.lowercased())"
            if env == .test { testCounts[key, default: 0] += 1 }
            else { prodCounts[key, default: 0] += 1 }
            detected.append((base, env, key))
        }

        // 第二遍：严格仅在 testCount == 1 && prodCount == 1 时自动合并
        var result: [ImportCandidate] = []
        var testIndexByKey: [String: Int] = [:]
        var prodIndexByKey: [String: Int] = [:]

        for (index, item) in items.enumerated() {
            guard let info = detected[index],
                  testCounts[info.key] == 1,
                  prodCounts[info.key] == 1 else {
                result.append(item)
                continue
            }
            switch info.env {
            case .test:
                if let existingIdx = prodIndexByKey[info.key] {
                    let existingProd = result[existingIdx].url
                    result[existingIdx].title = info.base
                    result[existingIdx].groupName = mergedGroup(result[existingIdx].groupName)
                    result[existingIdx].url = item.url
                    result[existingIdx].prodUrl = existingProd
                    result[existingIdx].projectIds = Array(Set(result[existingIdx].projectIds + item.projectIds)).sorted()
                    prodIndexByKey.removeValue(forKey: info.key)
                } else {
                    let idx = result.count
                    result.append(item)
                    testIndexByKey[info.key] = idx
                }
            case .prod:
                if let existingIdx = testIndexByKey[info.key] {
                    result[existingIdx].title = info.base
                    result[existingIdx].groupName = mergedGroup(result[existingIdx].groupName)
                    result[existingIdx].prodUrl = item.url
                    result[existingIdx].projectIds = Array(Set(result[existingIdx].projectIds + item.projectIds)).sorted()
                    testIndexByKey.removeValue(forKey: info.key)
                } else {
                    let idx = result.count
                    result.append(item)
                    prodIndexByKey[info.key] = idx
                }
            }
        }
        return result
    }

    /// 识别每个候选项的三态：新增 / 重复跳过 / 补充缺失环境。
    static func markDuplicates(_ items: [ImportCandidate], existing: [QuickLink]) -> [ImportCandidate] {
        var existingByURL: [String: QuickLink] = [:]
        var ambiguous = Set<String>()
        for link in existing {
            for url in Set([link.url, link.prodUrl]) where !url.isEmpty {
                if existingByURL.updateValue(link, forKey: url) != nil { ambiguous.insert(url) }
            }
        }
        return items.map { item in
            var copy = item
            if item.isDualEnv {
                let testMatch = existingByURL[item.url]
                let prodMatch = existingByURL[item.prodUrl]
                if (testMatch != nil && prodMatch != nil) || ambiguous.contains(item.url) || ambiguous.contains(item.prodUrl) {
                    copy.status = .duplicate
                    copy.selected = false
                } else if let match = testMatch ?? prodMatch, !match.isDualEnv {
                    copy.status = .supplement(existingId: match.id)
                    copy.selected = canSupplement(match, with: item)
                    if !copy.selected { copy.conflictTarget = match }
                } else if testMatch != nil || prodMatch != nil {
                    copy.status = .duplicate
                    copy.selected = false
                } else {
                    copy.status = .new
                }
            } else {
                if existingByURL[item.primaryUrl] != nil {
                    copy.status = .duplicate
                    copy.selected = false
                } else {
                    copy.status = .new
                }
            }
            return copy
        }
    }

    static func guessGroup(title: String, url: String) -> String {
        let lowerTitle = title.lowercased()
        if lowerTitle.contains("仓库") || QuickLink.looksLikeRepoURL(url) {
            return "代码仓库"
        }
        if lowerTitle.contains("测试") || lowerTitle.contains("生产") || lowerTitle.contains("uat") || lowerTitle.contains("prod") {
            return "业务系统"
        }
        return "常用工具"
    }

    private static func stripTags(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    }

    static func decodeNumericEntities(_ text: String) -> String {
        guard text.contains("&#") else { return text }
        return text.replacing(#/&#([xX][0-9a-fA-F]+|[0-9]+);/#) { match in
            let digits = match.1
            let hex = digits.first == "x" || digits.first == "X"
            guard let n = UInt32(digits.dropFirst(hex ? 1 : 0), radix: hex ? 16 : 10),
                  let scalar = UnicodeScalar(n), !CharacterSet.controlCharacters.contains(scalar)
            else { return String(match.0) }
            return String(scalar)
        }
    }

    private static func unescapeHTML(_ text: String) -> String {
        decodeNumericEntities(text).replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
    }
}
