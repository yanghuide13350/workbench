import Foundation

enum NavigationIcons {
    static let choices: [String] = [
        "globe", "chevron.left.forwardslash.chevron.right", "building.2.fill", "cloud.fill",
        "server.rack", "square.stack.3d.up.fill", "cylinder.split.1x2.fill",
        "wallet.pass.fill", "stethoscope", "shippingbox.fill", "truck.box.fill",
        "cart.fill", "doc.text.fill", "clock.badge.checkmark", "sparkles",
        "wrench.and.screwdriver", "chart.bar.fill", "shield.fill", "list.clipboard.fill", "bag.fill"
    ]
}

/// 导航页配色标记：统一映射为低饱和纸面风格色板。
enum LinkColorToken: String, CaseIterable, Sendable {
    case indigo, blue, teal, moss, amber, rose, plum, slate

    var rgb: (r: Double, g: Double, b: Double) {
        switch self {
        case .indigo: return (0x1B / 255.0, 0x33 / 255.0, 0x58 / 255.0)
        case .blue:   return (0x2D / 255.0, 0x62 / 255.0, 0xB8 / 255.0)
        case .teal:   return (0x22 / 255.0, 0x7A / 255.0, 0x7E / 255.0)
        case .moss:   return (0x3D / 255.0, 0x8B / 255.0, 0x5F / 255.0)
        case .amber:  return (0xB8 / 255.0, 0x78 / 255.0, 0x1E / 255.0)
        case .rose:   return (0xB0 / 255.0, 0x45 / 255.0, 0x2E / 255.0)
        case .plum:   return (0x6B / 255.0, 0x51 / 255.0, 0x8A / 255.0)
        case .slate:  return (0x4D / 255.0, 0x5D / 255.0, 0x73 / 255.0)
        }
    }

    static func parse(_ raw: String) -> LinkColorToken? {
        LinkColorToken(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func nearest(hex raw: String) -> LinkColorToken {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 {
            text = text.map { "\($0)\($0)" }.joined()
        }
        guard text.count >= 6, let value = UInt32(text.prefix(6), radix: 16) else {
            return .slate
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        var best: LinkColorToken = .slate
        var bestDist = Double.greatestFiniteMagnitude
        for token in allCases {
            let c = token.rgb
            let dist = pow(r - c.r, 2) + pow(g - c.g, 2) + pow(b - c.b, 2)
            if dist < bestDist {
                bestDist = dist
                best = token
            }
        }
        return best
    }

    static func defaultColor(for seed: String, isRepo: Bool) -> LinkColorToken {
        if isRepo { return .indigo }
        let choices: [LinkColorToken] = [.blue, .teal, .moss, .amber, .plum, .rose, .slate, .indigo]
        let hash = seed.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return choices[abs(hash) % choices.count]
    }

    /// 按业务语义词返回更有辨识度的默认配色；未命中时返回 nil。
    static func businessColor(title: String, url: String = "", group: String = "") -> LinkColorToken? {
        let hay = "\(title) \(url)".lowercased()
        if !group.contains("仓库") {
            let name = title.lowercased()
            if name.contains("claude") { return .amber }
            if name.contains("chatgpt") { return .teal }
            if name.contains("gemini") { return .blue }
            if name.contains("grok") { return .indigo }
            if name.contains("豆包") { return .rose }
            if name.contains("ai studio") { return .moss }
        }
        if hay.contains("后端") || hay.contains("server") || hay.contains("backend") || hay.contains("api") { return .blue }
        if hay.contains("中台") { return .plum }
        if hay.contains("基础数据") || hay.contains("数据库") || hay.contains("db") || hay.contains("sql") { return .indigo }
        if hay.contains("财务") || hay.contains("钱包") || hay.contains("工资") || hay.contains("薪") { return .moss }
        if hay.contains("仓储") || hay.contains("库存") || hay.contains("物资") { return .amber }
        if hay.contains("供应") || hay.contains("物流") || hay.contains("配送") || hay.contains("采购") { return .rose }
        if hay.contains("商城") || hay.contains("oms") || hay.contains("订单") { return .plum }
        if hay.contains("报工") || hay.contains("工时") || hay.contains("打卡") { return .blue }
        if hay.contains("云") || hay.contains("cloud") { return .blue }
        if ["claude", "chatgpt", "gemini", "grok", "豆包", "notebooklm", "ai studio", "openai"].contains(where: { hay.contains($0) }) { return .plum }
        if hay.contains("文档") || hay.contains("wiki") || hay.contains("notion") || hay.contains("bpm") || hay.contains("itsm") { return .slate }
        return nil
    }

    static func smartDefault(title: String, url: String, group: String) -> LinkColorToken {
        if let semantic = businessColor(title: title, url: url, group: group) { return semantic }
        let isRepo = group.contains("仓库") || QuickLink.looksLikeRepoURL(url)
        return defaultColor(for: title, isRepo: isRepo)
    }
}

/// 自定义工作导航条目。支持单地址，也支持「测试 + 生产」双环境卡片。
struct QuickLink: Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var groupName: String
    /// 单地址或测试环境地址。
    var url: String
    /// 生产环境地址（与 url 同时非空时为双环境卡片）。
    var prodUrl: String
    var note: String
    /// 空表示未指定内置图标（按优先级走自定义图标 → favicon → 自动业务图标 → 首字）。
    var icon: String
    /// 自定义上传图标文件名，保存在 `<dataDirectory>/link-icons/` 下。
    var customIcon: String
    /// LinkColorToken 的 rawValue。
    var color: String
    /// 关联的本地项目 ID 列表。
    var projectIds: [Int]
    var pinned: Bool
    var sortOrder: Int
    var createdAt: String
    var updatedAt: String

    var isDualEnv: Bool { !url.isEmpty && !prodUrl.isEmpty }
    var primaryUrl: String { url.isEmpty ? prodUrl : url }
    var colorToken: LinkColorToken {
        LinkColorToken.parse(color) ?? LinkColorToken.defaultColor(for: title, isRepo: groupName.contains("仓库"))
    }

    var displayHost: String {
        QuickLink.compactDisplay(for: primaryUrl, includeRepoPath: groupName.contains("仓库") || QuickLink.looksLikeRepoURL(primaryUrl))
    }

    var firstCharacterMark: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
    }

    static let testSearchKeywords: Set<String> = ["测试", "测试环境", "test", "uat"]
    static let prodSearchKeywords: Set<String> = ["生产", "生产环境", "prod", "线上", "正式"]

    func matches(_ query: String) -> Bool {
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard !tokens.isEmpty else { return true }
        let fields = [title, groupName, url, prodUrl, note].map { $0.lowercased() }
        return tokens.allSatisfy { token in
            if fields.contains(where: { $0.contains(token) }) { return true }
            if isDualEnv && (QuickLink.testSearchKeywords.contains(token) || QuickLink.prodSearchKeywords.contains(token)) {
                return true
            }
            return false
        }
    }

    /// 搜索回车时决定应该打开哪个地址：
    /// - 单地址直接返回 `primaryUrl`
    /// - 双环境明确命中某个环境的 URL 或关键词时返回该环境
    /// - 双环境仅模糊命中标题/分组（有歧义）时返回 nil，避免盲开测试环境
    func preferredURL(forSearch query: String) -> String? {
        let tokens = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return nil }
        guard isDualEnv else { return primaryUrl }

        let prod = tokens.contains(where: Self.prodSearchKeywords.contains)
        let test = tokens.contains(where: Self.testSearchKeywords.contains)
        if prod && test { return nil }
        if prod { return prodUrl }
        if test { return url }

        // 名称恰好出现在某一端的域名中，不能据此推断用户要去的环境。
        let terms = tokens.filter { token in
            ![title, groupName, note].contains { $0.lowercased().contains(token) }
        }
        let testURL = url.lowercased(), prodURL = prodUrl.lowercased()
        let exactTest = terms.contains { $0 == testURL || $0 == URL(string: testURL)?.host }
        let exactProd = terms.contains { $0 == prodURL || $0 == URL(string: prodURL)?.host }
        if exactTest != exactProd { return exactTest ? url : prodUrl }
        let onlyTest = terms.contains { testURL.contains($0) && !prodURL.contains($0) }
        let onlyProd = terms.contains { prodURL.contains($0) && !testURL.contains($0) }
        return onlyTest == onlyProd ? nil : (onlyTest ? url : prodUrl)
    }

    init(row: Row) {
        id = row.str("id")
        title = LinkImporter.decodeNumericEntities(row.str("title"))
        let group = row.str("group_name")
        groupName = group.isEmpty ? "常用工具" : group
        url = row.str("url")
        prodUrl = row.str("prod_url")
        note = row.str("note")
        icon = row.str("icon")
        customIcon = row.str("custom_icon")
        color = row.str("color")
        projectIds = QuickLink.decodeProjectIds(row.str("project_ids"))
        pinned = row.int("pinned") != 0
        sortOrder = row.int("sort_order")
        createdAt = row.str("created_at")
        updatedAt = row.str("updated_at")
    }

    static func encodeProjectIds(_ ids: [Int]) -> String {
        Array(Set(ids.filter { $0 > 0 })).sorted().map(String.init).joined(separator: ",")
    }

    static func decodeProjectIds(_ raw: String) -> [Int] {
        raw.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }.filter { $0 > 0 }
    }

    static func containsCredentials(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let components = URLComponents(string: candidate) else { return false }
        return components.user != nil || components.password != nil
    }

    static func normalizedURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace }) else { return nil }
        let candidate: String
        if trimmed.contains("://") {
            candidate = trimmed
        } else {
            let lower = trimmed.lowercased()
            if lower.hasPrefix("javascript:") || lower.hasPrefix("file:") || lower.hasPrefix("data:") || lower.hasPrefix("mailto:") || lower.hasPrefix("about:") || lower.hasPrefix("chrome:") {
                return nil
            }
            guard let first = lower.split(separator: "/").first, first.contains(".") || first.hasPrefix("localhost") else {
                return nil
            }
            candidate = "https://" + trimmed
        }
        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil,
              components.password == nil else {
            return nil
        }
        return components.string
    }

    /// 备用图标服务只接收域名，绝不拼接原始地址、端口、路径、参数或片段。
    static func fallbackIconURL(for raw: String) -> URL? {
        guard let normalized = normalizedURL(raw), let host = URL(string: normalized)?.host?.lowercased(),
              host.contains("."), host.range(of: #"^[a-z0-9.-]+$"#, options: .regularExpression) != nil,
              host.contains(where: { $0.isLetter }) else { return nil }
        return URL(string: "https://icons.bitwarden.net/\(host)/icon.png")
    }

    // 这些入口需要按业务识别，多个站点可能返回相同的图标。
    static func prefersBusinessIcon(title: String, group: String) -> Bool {
        group.contains("仓库") || title.contains("仓库") || title == "报工系统"
    }

    var usesWebsiteIcon: Bool {
        icon.isEmpty && customIcon.isEmpty && !Self.prefersBusinessIcon(title: title, group: groupName)
    }

    static func origin(of raw: String) -> String? {
        guard let normalized = normalizedURL(raw),
              let components = URLComponents(string: normalized),
              let scheme = components.scheme,
              let host = components.host else { return nil }
        let port = components.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)"
    }

    static func looksLikeRepoURL(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        return ["gitlab", "github", "gitee", "gitea", "coding.net", "codeup", "bitbucket", "git."].contains { lower.contains($0) }
    }

    static func compactDisplay(for raw: String, includeRepoPath: Bool = false) -> String {
        guard let normalized = normalizedURL(raw), let components = URLComponents(string: normalized),
              let host = components.host else { return raw }
        let cleanHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if includeRepoPath {
            let parts = components.path.split(separator: "/").map(String.init)
            if !parts.isEmpty {
                let tail = parts.count > 2 ? parts.suffix(2).joined(separator: "/") : parts.joined(separator: "/")
                return "\(cleanHost)/\(tail)"
            }
        }
        return cleanHost
    }
}

struct QuickLinkDraft: Sendable {
    var id: String? = nil
    var title: String
    var groupName: String
    var url: String
    var prodUrl: String = ""
    var note: String = ""
    var icon: String = ""
    var customIcon: String = ""
    var color: String = ""
    var projectIds: [Int] = []
    var pinned: Bool = false
}

// MARK: Store CRUD 与分组管理

extension Store {
    static let defaultLinkGroups = ["业务系统", "代码仓库", "常用工具"]
    private static let linkGroupOrderKey = "link_group_order"

    var linkIconsDirectory: String {
        (dataDirectory as NSString).appendingPathComponent("link-icons")
    }

    func linkGroups() -> [String] {
        var result: [String] = []
        let raw = setting(Self.linkGroupOrderKey)
        if !raw.isEmpty, let data = raw.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            result = decoded
        } else {
            result = Self.defaultLinkGroups
        }
        var seen = Set<String>()
        var ordered: [String] = []
        for name in result {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted {
                ordered.append(trimmed)
            }
        }
        if let rows = try? db.query("SELECT DISTINCT group_name FROM quick_links ORDER BY sort_order, created_at") {
            for row in rows {
                let name = row.str("group_name").trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty && seen.insert(name).inserted {
                    ordered.append(name)
                }
            }
        }
        return ordered.isEmpty ? Self.defaultLinkGroups : ordered
    }

    func saveLinkGroups(_ groups: [String]) throws {
        var seen = Set<String>()
        let cleaned = groups.compactMap { raw -> String? in
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 30, seen.insert(name).inserted else { return nil }
            return name
        }
        let finalGroups = cleaned.isEmpty ? Self.defaultLinkGroups : cleaned
        let data = try JSONEncoder().encode(finalGroups)
        guard let json = String(data: data, encoding: .utf8) else { throw UserError("分组保存失败") }
        try setSetting(Self.linkGroupOrderKey, json)
    }

    func renameLinkGroup(from oldName: String, to rawNewName: String) throws {
        let newName = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty else { throw UserError("分组名不能为空") }
        guard newName.count <= 30 else { throw UserError("分组名不能超过 30 个字") }
        guard newName != oldName else { return }
        var groups = linkGroups()
        guard !groups.contains(newName) else { throw UserError("已有同名分组「\(newName)」") }
        try db.transaction {
            try db.execute("UPDATE quick_links SET group_name=?, updated_at=? WHERE group_name=?", [newName, Clock.stamp(), oldName])
            if let idx = groups.firstIndex(of: oldName) {
                groups[idx] = newName
            } else {
                groups.append(newName)
            }
            try saveLinkGroups(groups)
        }
    }

    func deleteLinkGroup(_ name: String, moveTo fallbackRaw: String) throws {
        let groups = linkGroups()
        let remaining = groups.filter { $0 != name }
        guard !remaining.isEmpty else { throw UserError("至少保留一个分组") }
        let fallback = remaining.contains(fallbackRaw) ? fallbackRaw : remaining[0]
        try db.transaction {
            try db.execute("UPDATE quick_links SET group_name=?, updated_at=? WHERE group_name=?", [fallback, Clock.stamp(), name])
            try saveLinkGroups(remaining)
        }
    }

    func links() throws -> [QuickLink] {
        try db.query("SELECT * FROM quick_links ORDER BY sort_order, created_at").map(QuickLink.init(row:))
    }

    @discardableResult
    func saveLink(_ draft: QuickLinkDraft, placement: LinkPlacement? = nil, validating proposal: NavigationChange? = nil) throws -> String {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw UserError("请填写网站名称") }
        guard title.count <= 80 else { throw UserError("网站名称不能超过 80 个字") }
        let group = draft.groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalGroup = group.isEmpty ? "常用工具" : group
        guard finalGroup.count <= 30 else { throw UserError("分组名不能超过 30 个字") }

        let rawPrimary = draft.url.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawProd = draft.prodUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if QuickLink.containsCredentials(rawPrimary) || QuickLink.containsCredentials(rawProd) {
            throw UserError("网址不能包含明文账号密码，请去掉 @ 前的凭据后再保存")
        }

        var cleanPrimary = ""
        if !rawPrimary.isEmpty {
            guard let normalized = QuickLink.normalizedURL(rawPrimary) else {
                throw UserError("网址格式不正确，请输入 http:// 或 https:// 地址")
            }
            cleanPrimary = normalized
        }
        var cleanProd = ""
        if !rawProd.isEmpty {
            guard let normalized = QuickLink.normalizedURL(rawProd) else {
                throw UserError("生产环境网址格式不正确，请输入 http:// 或 https:// 地址")
            }
            cleanProd = normalized
        }
        guard !cleanPrimary.isEmpty || !cleanProd.isEmpty else { throw UserError("请至少填写一个网址") }

        // 防止产生仅含 prodUrl 的半残记录，导致二次编辑丢失地址
        if cleanPrimary.isEmpty && !cleanProd.isEmpty {
            cleanPrimary = cleanProd
            cleanProd = ""
        }

        let note = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard note.count <= 200 else { throw UserError("备注不能超过 200 个字") }
        let icon = draft.icon.trimmingCharacters(in: .whitespacesAndNewlines)
        let customIcon = draft.customIcon.trimmingCharacters(in: .whitespacesAndNewlines)
        let color = draft.color.trimmingCharacters(in: .whitespacesAndNewlines)
        let encodedProjects = QuickLink.encodeProjectIds(draft.projectIds)
        let stamp = Clock.stamp()
        let id = draft.id ?? String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12))
        var oldCustomIcon = ""

        try db.transaction {
            if let proposal {
                try proposal.validate(links())
                guard linkGroups().contains(finalGroup) else { throw UserError("分组已变化，请重新选择") }
            }
            if let existingId = draft.id,
               let row = try db.query("SELECT custom_icon FROM quick_links WHERE id=?", [existingId]).first {
                oldCustomIcon = row.str("custom_icon")
                try db.execute("""
                    UPDATE quick_links
                    SET title=?, group_name=?, url=?, prod_url=?, note=?, icon=?, custom_icon=?, color=?, project_ids=?, pinned=?, updated_at=?
                    WHERE id=?
                    """, [title, finalGroup, cleanPrimary, cleanProd, note, icon, customIcon, color, encodedProjects, draft.pinned ? 1 : 0, stamp, existingId])
            } else {
                let order = (try db.query("SELECT COALESCE(MAX(sort_order),0)+1 AS n FROM quick_links").first?.int("n")) ?? 1
                try db.execute("""
                    INSERT INTO quick_links (id, title, group_name, url, prod_url, note, icon, custom_icon, color, project_ids, pinned, sort_order, created_at, updated_at)
                    VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                    """, [id, title, finalGroup, cleanPrimary, cleanProd, note, icon, customIcon, color, encodedProjects, draft.pinned ? 1 : 0, order, stamp, stamp])
            }
            if let placement {
                let current = try links()
                guard placement.group == finalGroup else { throw UserError("分组与放置位置不一致") }
                if let ref = placement.anchor {
                    guard let anchor = current.first(where: { $0.id == ref }), ref != id,
                          anchor.groupName == finalGroup, anchor.isDualEnv == !cleanProd.isEmpty else {
                        throw UserError("参照入口已变化，请重新选择位置")
                    }
                }
                if let ordered = placement.moving(id, in: current) {
                    for (index, item) in ordered.enumerated() where item.sortOrder != index + 1 {
                        try db.execute("UPDATE quick_links SET sort_order=? WHERE id=?", [index + 1, item.id])
                    }
                }
            }
            var groups = linkGroups()
            if !groups.contains(finalGroup) {
                groups.append(finalGroup)
                try saveLinkGroups(groups)
            }
        }
        if !oldCustomIcon.isEmpty && oldCustomIcon != customIcon {
            cleanupUnusedCustomIcon(oldCustomIcon)
        }
        return id
    }

    @discardableResult
    func importLinks(_ candidates: [ImportCandidate]) throws -> Int {
        let selected = candidates.filter(\.selected)
        guard !selected.isEmpty else { return 0 }
        let existing = try links()
        var existingURLs = Set(existing.flatMap { [$0.url, $0.prodUrl].filter { !$0.isEmpty } })
        var order = (try db.query("SELECT COALESCE(MAX(sort_order),0) AS n FROM quick_links").first?.int("n")) ?? 0
        var groups = linkGroups()
        var added = 0
        let stamp = Clock.stamp()

        try db.transaction {
            for item in selected {
                if item.isDuplicate { continue }
                let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                var cleanPrimary = item.url.isEmpty ? "" : (QuickLink.normalizedURL(item.url) ?? "")
                var cleanProd = item.prodUrl.isEmpty ? "" : (QuickLink.normalizedURL(item.prodUrl) ?? "")
                if cleanPrimary.isEmpty && !cleanProd.isEmpty {
                    cleanPrimary = cleanProd
                    cleanProd = ""
                }
                guard !title.isEmpty, !cleanPrimary.isEmpty else { continue }

                if case .supplement(let existingId) = item.status {
                    guard let row = try db.query("SELECT * FROM quick_links WHERE id=?", [existingId]).first else {
                        throw UserError("原网址已删除，请重新预览")
                    }
                    let current = QuickLink(row: row)
                    let missing = current.primaryUrl == cleanPrimary ? cleanProd : cleanPrimary
                    guard !current.isDualEnv, !cleanProd.isEmpty, cleanPrimary != cleanProd,
                          [cleanPrimary, cleanProd].contains(current.primaryUrl), !existingURLs.contains(missing),
                          LinkImporter.canSupplement(current, with: item) || item.confirmedTarget == current else {
                        throw UserError("网址或分组已变化，请重新预览后确认补充环境")
                    }
                    let finalPrimary = cleanPrimary, finalProd = cleanProd
                    let mergedTitle = item.confirmedTarget == nil ? String(title.prefix(80)) : current.title
                    let mergedProjects = QuickLink.encodeProjectIds(QuickLink.decodeProjectIds(row.str("project_ids")) + item.projectIds)
                    try db.execute("UPDATE quick_links SET title=?, url=?, prod_url=?, project_ids=?, updated_at=? WHERE id=?",
                                   [mergedTitle, finalPrimary, finalProd, mergedProjects, stamp, existingId])
                    existingURLs.insert(finalPrimary)
                    existingURLs.insert(finalProd)
                    added += 1
                    continue
                }

                let urls = [cleanPrimary, cleanProd].filter { !$0.isEmpty }
                guard !urls.contains(where: { existingURLs.contains($0) }) else { continue }
                for u in urls { existingURLs.insert(u) }

                let group = item.groupName.trimmingCharacters(in: .whitespacesAndNewlines)
                let finalGroup = group.isEmpty ? "常用工具" : String(group.prefix(30))
                order += 1
                let id = String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12))
                let encodedProjects = QuickLink.encodeProjectIds(item.projectIds)
                try db.execute("""
                    INSERT INTO quick_links (id, title, group_name, url, prod_url, note, icon, custom_icon, color, project_ids, pinned, sort_order, created_at, updated_at)
                    VALUES (?,?,?,?,?,'',?,'',?,?,0,?,?,?)
                    """, [id, String(title.prefix(80)), finalGroup, cleanPrimary, cleanProd, item.icon, item.color, encodedProjects, order, stamp, stamp])
                if !groups.contains(finalGroup) { groups.append(finalGroup) }
                added += 1
            }
            if added > 0 { try saveLinkGroups(groups) }
        }
        return added
    }

    func setLinkPinned(_ id: String, pinned: Bool) throws {
        try db.execute("UPDATE quick_links SET pinned=?, updated_at=? WHERE id=?", [pinned ? 1 : 0, Clock.stamp(), id])
    }

    func deleteLink(_ id: String, expected: QuickLink? = nil) throws {
        try deleteEntries([(id, expected)])
    }

    func deleteLinks(_ entries: [QuickLink]) throws {
        try deleteEntries(entries.map { ($0.id, $0) })
    }

    private func deleteEntries(_ entries: [(String, QuickLink?)]) throws {
        let icons = try db.transaction { () -> Set<String> in
            var icons = Set<String>()
            for (id, expected) in entries {
                guard let row = try db.query("SELECT * FROM quick_links WHERE id=?", [id]).first else {
                    throw UserError("网址已不存在")
                }
                if let expected, !expected.sameEntry(as: QuickLink(row: row)) { throw UserError("原入口已变化，请重新确认") }
                try db.execute("DELETE FROM quick_links WHERE id=?", [id])
                icons.insert(row.str("custom_icon"))
            }
            return icons
        }
        for icon in icons where !icon.isEmpty { cleanupUnusedCustomIcon(icon) }
    }

    func moveLinks(_ entries: [QuickLink], to group: String) throws {
        try db.transaction {
            guard linkGroups().contains(group) else { throw UserError("目标分组已不存在") }
            let current = try links()
            let byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
            var order = current.map(\.sortOrder).max() ?? 0
            for entry in entries where entry.groupName != group {
                guard let live = byID[entry.id], entry.sameEntry(as: live) else { throw UserError("原入口已变化，请重新选择") }
                order += 1
                try db.execute("UPDATE quick_links SET group_name=?, sort_order=?, updated_at=? WHERE id=?",
                               [group, order, Clock.stamp(), entry.id])
            }
        }
    }

    func reorderLinks(inGroup group: String, ids: [String]) throws {
        try db.transaction {
            for (index, id) in ids.enumerated() {
                try db.execute("UPDATE quick_links SET sort_order=? WHERE id=? AND group_name=?", [index + 1, id, group])
            }
        }
    }

    /// 原子保存全部链接的分组与顺序（用于同组和跨组拖拽排序）。
    func saveLinkOrder(_ ordered: [(id: String, groupName: String)]) throws {
        let stamp = Clock.stamp()
        try db.transaction {
            for (index, item) in ordered.enumerated() {
                try db.execute("UPDATE quick_links SET group_name=?, sort_order=?, updated_at=? WHERE id=?",
                               [item.groupName, index + 1, stamp, item.id])
            }
        }
    }

    private func cleanupUnusedCustomIcon(_ filename: String) {
        let count = (try? db.query("SELECT COUNT(*) AS n FROM quick_links WHERE custom_icon=?", [filename]).first?.int("n")) ?? 0
        guard count == 0 else { return }
        let path = (linkIconsDirectory as NSString).appendingPathComponent(filename)
        try? FileManager.default.removeItem(atPath: path)
    }
}
