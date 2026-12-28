import SwiftUI
import AppKit
import Observation
import QuickLookThumbnailing

// MARK: 环境配色与品牌色板

enum LinkEnvStyle {
    static let testTint = Color(hex: 0x227A7E)
    static let testSoft = Color(hex: 0xE1F0F1)
    static let prodTint = Theme.urgent
    static let prodSoft = Theme.urgentSoft
}

extension LinkColorToken {
    var palette: (tint: Color, soft: Color) {
        switch self {
        case .indigo: return (Theme.accent, Color(hex: 0xE6EBF3))
        case .blue:   return (Theme.slate, Theme.slateSoft)
        case .teal:   return (LinkEnvStyle.testTint, LinkEnvStyle.testSoft)
        case .moss:   return (Theme.moss, Theme.mossSoft)
        case .amber:  return (Theme.amber, Theme.amberSoft)
        case .rose:   return (Theme.urgent, Theme.urgentSoft)
        case .plum:   return (Color(hex: 0x6B518A), Color(hex: 0xEFEAF5))
        case .slate:  return (Color(hex: 0x4D5D73), Color(hex: 0xEBEEF2))
        }
    }

    var label: String {
        switch self {
        case .indigo: return "靛蓝"
        case .blue:   return "海蓝"
        case .teal:   return "青碧"
        case .moss:   return "苔绿"
        case .amber:  return "琥珀"
        case .rose:   return "暗红"
        case .plum:   return "烟紫"
        case .slate:  return "岩灰"
        }
    }
}

enum LinkIconCatalog {
    static let choices = NavigationIcons.choices

    // 站点图标不可用时，为常用产品保留独立的形状和配色。
    private static func productSymbol(_ link: QuickLink) -> String? {
        let name = link.title.lowercased()
        guard !name.contains("仓库"), !link.groupName.contains("仓库") else { return nil }
        if name.contains("claude") { return "sun.max.fill" }
        if name.contains("chatgpt") { return "bubble.left.and.bubble.right.fill" }
        if name.contains("gemini") { return "sparkles" }
        if name.contains("grok") { return "circle.slash" }
        if name.contains("豆包") { return "person.crop.circle.fill" }
        if name.contains("notebooklm") { return "books.vertical.fill" }
        if name.contains("ai studio") { return "wand.and.stars" }
        return nil
    }

    /// 自动匹配内置业务图标：具体业务语义优先于通用「仓库」图标，未命中时返回 nil 交由首字色块回退。
    static func autoIconIfMatched(for link: QuickLink) -> String? {
        if !link.icon.isEmpty { return link.icon }
        if link.title == "报工系统" { return "clock.badge.checkmark" }
        if let symbol = productSymbol(link) { return symbol }
        let title = link.title.lowercased()
        let group = link.groupName.lowercased()
        let url = link.primaryUrl.lowercased()
        let hay = "\(title) \(url)"

        if hay.contains("后端") || hay.contains("server") || hay.contains("backend") { return "server.rack" }
        if hay.contains("中台") { return "square.stack.3d.up.fill" }
        if hay.contains("基础数据") || hay.contains("数据库") || hay.contains("db") || hay.contains("sql") { return "cylinder.split.1x2.fill" }
        if hay.contains("财务") || hay.contains("钱包") || hay.contains("薪") { return "wallet.pass.fill" }
        if hay.contains("库存") || hay.contains("仓储") || hay.contains("物资") { return "shippingbox.fill" }
        if hay.contains("供应") || hay.contains("物流") || hay.contains("配送") || hay.contains("采购") { return "truck.box.fill" }
        if hay.contains("商城") || hay.contains("oms") || hay.contains("订单") { return "cart.fill" }
        if hay.contains("报工") || hay.contains("工时") || hay.contains("打卡") { return "clock.badge.checkmark" }
        if hay.contains("云") || hay.contains("cloud") { return "cloud.fill" }
        if ["claude", "chatgpt", "gemini", "grok", "豆包", "notebooklm", "ai studio", "openai"].contains(where: { hay.contains($0) }) { return "sparkles" }
        if hay.contains("文档") || hay.contains("wiki") || hay.contains("notion") || hay.contains("bpm") || hay.contains("itsm") { return "doc.text.fill" }
        if hay.contains("报表") || hay.contains("统计") || hay.contains("看板") { return "chart.bar.fill" }
        if group.contains("仓库") || title.contains("仓库") || QuickLink.looksLikeRepoURL(url) {
            return "chevron.left.forwardslash.chevron.right"
        }
        if group.contains("业务") || link.isDualEnv { return "building.2.fill" }
        return nil
    }

    static func autoIcon(for link: QuickLink) -> String {
        autoIconIfMatched(for: link) ?? "globe"
    }

    /// 当旧数据仍是通用默认色（如早期仓库统一填充的 indigo）且命中了更具体的业务色时，自动使用语义色。
    static func effectivePalette(for link: QuickLink) -> (tint: Color, soft: Color) {
        if link.icon.isEmpty && link.customIcon.isEmpty {
            let isDefaultRepoColor = link.color.isEmpty || (link.color == LinkColorToken.indigo.rawValue && (link.groupName.contains("仓库") || QuickLink.looksLikeRepoURL(link.primaryUrl)))
            if isDefaultRepoColor, let semantic = LinkColorToken.businessColor(title: link.title, url: link.primaryUrl, group: link.groupName) {
                return semantic.palette
            }
        }
        return link.colorToken.palette
    }
}

// MARK: 自定义上传图标存储（支持 PNG / ICNS / JPG / WEBP / SVG）

@MainActor
@Observable
final class CustomIconStore {
    static let shared = CustomIconStore()

    private var cache: [String: NSImage] = [:]

    func image(named filename: String, directory: String?) -> NSImage? {
        guard !filename.isEmpty, let directory else { return nil }
        if let cached = cache[filename] { return cached }
        let path = (directory as NSString).appendingPathComponent(filename)
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        cache[filename] = image
        return image
    }

    /// 导入本地图标文件并保存到 `<directory>/<uuid>.<ext>`，返回相对文件名。
    func importIcon(from sourceURL: URL, directory: String) async throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let ext = sourceURL.pathExtension.lowercased()
        let allowed = ["png", "icns", "jpg", "jpeg", "webp", "svg"]
        guard allowed.contains(ext) else {
            throw UserError("仅支持 PNG、SVG、ICNS、JPG 或 WEBP 图标")
        }
        let data = try Data(contentsOf: sourceURL)
        guard data.count <= 2 * 1024 * 1024 else {
            throw UserError("图标文件不能超过 2 MB")
        }

        if let image = NSImage(data: data), image.size.width >= 8, image.size.height >= 8 {
            let filename = UUID().uuidString.lowercased() + "." + (ext == "svg" ? "png" : ext)
            let dest = (directory as NSString).appendingPathComponent(filename)
            if ext == "svg", let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: dest), options: .atomic)
                if let saved = NSImage(data: png) { cache[filename] = saved }
            } else {
                try data.write(to: URL(fileURLWithPath: dest), options: .atomic)
                cache[filename] = image
            }
            return filename
        }

        if ext == "svg" {
            let request = QLThumbnailGenerator.Request(fileAt: sourceURL, size: CGSize(width: 128, height: 128), scale: 2.0, representationTypes: .thumbnail)
            let thumb = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            let nsImage = thumb.nsImage
            guard let tiff = nsImage.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else {
                throw UserError("SVG 图标转换失败，请改用 PNG 或 ICNS")
            }
            let filename = UUID().uuidString.lowercased() + ".png"
            let dest = (directory as NSString).appendingPathComponent(filename)
            try png.write(to: URL(fileURLWithPath: dest), options: .atomic)
            cache[filename] = nsImage
            return filename
        }

        throw UserError("无法读取这个图标文件，请换一张 PNG、SVG 或 ICNS")
    }
}

// MARK: Favicon 异步流式抓取与本地磁盘缓存（限并发、流式限体积、可关闭）

@MainActor
@Observable
final class FaviconCache {
    static let shared = FaviconCache()
    static let autoFetchKey = "links.autoFetchFavicon"
    private static let maxBytes = 512 * 1024
    private static let maxConcurrent = 4

    private var images: [String: NSImage] = [:]
    private var loading: Set<String> = []
    private var retryAfter: [String: Date] = [:]
    private var retries: [String: Task<Void, Never>] = [:]
    private var queue: [(origin: String, diskURL: URL?)] = []
    private var activeCount = 0

    static var autoFetchEnabled: Bool {
        UserDefaults.standard.object(forKey: autoFetchKey) as? Bool ?? true
    }

    // 首帧直接读取已缓存的小图，不等待网络队列，也不在视图求值时发布状态变化。
    @ObservationIgnored private var diskImages: [URL: NSImage] = [:]
    @ObservationIgnored private var checked: Set<URL> = []

    private func diskURL(for origin: String, directory: String?) -> URL? {
        guard let directory else { return nil }
        let safe = origin.replacingOccurrences(of: "[^a-zA-Z0-9._-]", with: "_", options: .regularExpression)
        return URL(fileURLWithPath: directory).appendingPathComponent("favicons").appendingPathComponent("\(safe).img")
    }

    private func cachedImage(at file: URL?) -> NSImage? {
        guard let file else { return nil }
        if let image = diskImages[file] { return image }
        guard checked.insert(file).inserted,
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.maxBytes,
              let data = try? Data(contentsOf: file), data.count <= Self.maxBytes,
              let image = NSImage(data: data), image.size.width >= 12, image.size.height >= 12 else { return nil }
        diskImages[file] = image
        return image
    }

    func image(for rawURL: String, cacheDirectory: String?) -> NSImage? {
        guard Self.autoFetchEnabled, let origin = QuickLink.origin(of: rawURL) else { return nil }
        return images[origin] ?? cachedImage(at: diskURL(for: origin, directory: cacheDirectory))
    }

    func cancelPending() {
        for item in queue {
            loading.remove(item.origin)
        }
        queue.removeAll()
        for retry in retries.values { retry.cancel() }
        retries.removeAll()
        retryAfter.removeAll()
    }

    func loadIfNeeded(for rawURL: String, cacheDirectory: String?) {
        guard Self.autoFetchEnabled,
              let origin = QuickLink.origin(of: rawURL),
              images[origin] == nil,
              !loading.contains(origin),
              retryAfter[origin, default: .distantPast] <= Date() else { return }

        let diskURL = diskURL(for: origin, directory: cacheDirectory)
        guard cachedImage(at: diskURL) == nil else { return }
        loading.insert(origin)
        queue.append((origin, diskURL))
        pumpQueue()
    }

    private func pumpQueue() {
        guard Self.autoFetchEnabled else {
            cancelPending()
            return
        }
        while activeCount < Self.maxConcurrent, !queue.isEmpty {
            let task = queue.removeFirst()
            activeCount += 1
            Task { [weak self] in
                await self?.fetch(origin: task.origin, diskURL: task.diskURL)
                self?.activeCount -= 1
                self?.pumpQueue()
            }
        }
    }

    private func fetch(origin: String, diskURL: URL?) async {
        defer { loading.remove(origin) }
        guard Self.autoFetchEnabled else { return }

        guard let faviconURL = URL(string: origin + "/favicon.ico") else {
            return
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 5
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let candidates = [faviconURL, QuickLink.fallbackIconURL(for: origin)].compactMap { $0 }
        for candidate in candidates {
            guard Self.autoFetchEnabled else { return }
            guard let (data, image) = await download(candidate, session: session) else { continue }
            guard Self.autoFetchEnabled else { return }
            if let diskURL {
                try? FileManager.default.createDirectory(at: diskURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: diskURL, options: .atomic)
            }
            images[origin] = image
            retryAfter.removeValue(forKey: origin)
            return
        }
        guard Self.autoFetchEnabled else { return }
        // 等待时不占用并发槽。连续失败则冷却，避免内网断开时反复请求。
        if retryAfter[origin] != nil {
            retryAfter[origin] = Date().addingTimeInterval(600)
            return
        }
        retryAfter[origin] = Date().addingTimeInterval(15)
        retries[origin] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self else { return }
            self.retries[origin] = nil
            guard Self.autoFetchEnabled, self.images[origin] == nil, self.loading.insert(origin).inserted else { return }
            self.queue.append((origin, diskURL))
            self.pumpQueue()
        }
    }

    private func download(_ url: URL, session: URLSession) async -> (Data, NSImage)? {
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  response.mimeType != "text/html", response.expectedContentLength <= Int64(Self.maxBytes)
            else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard data.count < Self.maxBytes else { return nil }
                if data.count % 4096 == 0 && !Self.autoFetchEnabled { return nil }
                data.append(byte)
            }
            guard let image = NSImage(data: data), image.size.width >= 12, image.size.height >= 12 else { return nil }
            return (data, image)
        } catch { return nil }
    }
}

/// 图标渲染优先级：自定义上传图标 → 网站图标（开启自动抓取时）→ 内置业务图标 → 名称首字色块。
struct LinkBadge: View {
    @Environment(AppModel.self) private var model
    @AppStorage(FaviconCache.autoFetchKey) private var autoFetchFavicon = true
    let link: QuickLink
    var size: CGFloat = 38
    var prominent: Bool = false
    var allowFetch = true
    var cornerRatio: CGFloat?
    var showsShadow = true

    var body: some View {
        let palette = LinkIconCatalog.effectivePalette(for: link)
        let custom = CustomIconStore.shared.image(named: link.customIcon, directory: model.store?.linkIconsDirectory)
        let favicon = (custom == nil && link.usesWebsiteIcon && autoFetchFavicon)
            ? FaviconCache.shared.image(for: link.primaryUrl, cacheDirectory: model.store?.dataDirectory) : nil
        let radius = size * (cornerRatio ?? (prominent ? 0.28 : 0.27))

        Group {
            if let custom {
                Image(nsImage: custom)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(size * 0.12)
                    .frame(width: size, height: size)
                    .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.sheet))
                    .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.ruleSoft))
            } else if let favicon {
                Image(nsImage: favicon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(size * 0.18)
                    .frame(width: size, height: size)
                    .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.sheet))
                    .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.ruleSoft))
            } else if let symbol = LinkIconCatalog.autoIconIfMatched(for: link) {
                IconTile(symbol: symbol, tint: palette.tint, soft: palette.soft, size: size, cornerRatio: cornerRatio ?? 0.3)
                    .overlay(
                        RoundedRectangle(cornerRadius: size * (cornerRatio ?? 0.3), style: .continuous)
                            .strokeBorder(palette.tint.opacity(prominent ? 0.14 : 0.0), lineWidth: 1)
                    )
            } else {
                Text(link.firstCharacterMark)
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(palette.tint)
                    .frame(width: size, height: size)
                    .background(palette.soft, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(palette.tint.opacity(prominent ? 0.14 : 0.0), lineWidth: 1)
                    )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .shadow(color: prominent && showsShadow ? Color.black.opacity(0.06) : .clear, radius: prominent ? 6 : 0, y: prominent ? 2 : 0)
        .task(id: "\(link.primaryUrl)|\(link.usesWebsiteIcon)|\(autoFetchFavicon)") {
            if allowFetch && link.usesWebsiteIcon && autoFetchFavicon {
                FaviconCache.shared.loadIfNeeded(for: link.primaryUrl, cacheDirectory: model.store?.dataDirectory)
            }
        }
    }
}
