import SwiftUI
import AppKit

/// 开发用：设置 WORKBENCH_SNAPSHOT_DIR 后，刷新完把每个页面的窗口画成 PNG，然后退出。
/// 不需要屏幕录制权限，用来核对界面。
enum SnapshotRunner {
    static var directory: String? { ProcessInfo.processInfo.environment["WORKBENCH_SNAPSHOT_DIR"] }

    @MainActor
    static func run(_ model: AppModel) async {
        guard let directory else { return }
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let selection = ProcessInfo.processInfo.environment["WORKBENCH_SNAPSHOT_REQ"]
        // 窗口拉高，让整页内容都在可视区里，滚动视图外的部分也能画出来
        if let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 500 }) {
            var frame = window.frame
            frame.size.height = 1500
            window.setFrame(frame, display: true)
        }
        for page in Page.allCases {
            model.page = page
            if page == .requirements {
                model.selectedRequirementId = selection ?? model.requirements.first(where: { $0.isOpen })?.id
            }
            try? await Task.sleep(for: .milliseconds(900))
            // 报表、仓库要等数据读完
            for _ in 0..<60 where model.branchesLoading || !model.reportBusy.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
            try? await Task.sleep(for: .milliseconds(page == .worklog ? 2500 : 600))
            capture(to: "\(directory)/\(page.rawValue).png")
        }
        // 助手面板：空状态和最近一段对话
        model.page = .today
        model.agent.showing = true
        try? await Task.sleep(for: .milliseconds(900))
        capture(to: "\(directory)/助手-空.png")
        if let store = model.store, let latest = (try? AgentJournal.conversations(store))?.first {
            model.agent.open(latest.id, store: store)
            try? await Task.sleep(for: .milliseconds(1500))
            capture(to: "\(directory)/助手.png")
        }
        model.agent.showing = false
        // 弹窗只渲染不提交：新建需求表单、发布确认
        model.page = .requirements
        model.showingNewRequirement = true
        try? await Task.sleep(for: .milliseconds(1500))
        captureSheet(to: "\(directory)/新建需求.png")
        model.showingNewRequirement = false
        try? await Task.sleep(for: .milliseconds(600))
        if let testing = model.requirements.first(where: { $0.actions.contains(.release) }) {
            model.confirmRelease(testing, .release)
            try? await Task.sleep(for: .milliseconds(900))
            captureSheet(to: "\(directory)/发布确认.png")
            model.pendingRelease = nil
        }
        if let store = model.store, let note = (try? ReleaseNotes.notes(store: store))?.first {
            model.openReleaseNoteId = note.id
            try? await Task.sleep(for: .milliseconds(1200))
            captureSheet(to: "\(directory)/发版说明.png")
            model.openReleaseNoteId = nil
            try? await Task.sleep(for: .milliseconds(600))
        }
        // 改期弹层单独放进一个窗口里画
        if let requirement = model.requirements.first(where: { $0.isOpen }) {
            let host = NSHostingView(rootView: ReschedulePopover(requirement: requirement, date: .constant(Date())) {}.environment(model))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isReleasedWhenClosed = false
        window.contentView = host
            window.orderFront(nil)
            try? await Task.sleep(for: .milliseconds(600))
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(directory)/改期.png"))
            }
            window.close()
        }
        if let project = model.projects.first {
            await render(ProjectEditor(draft: ProjectDraft(id: project.id, name: project.name, path: project.path, testBranch: project.testLine,
                                                           prodBranch: project.prodLine, baseBranch: project.baseBranch)) {}.environment(model),
                         size: CGSize(width: 560, height: 600), to: "\(directory)/编辑项目.png")
        }
        await render(AISection().card(padding: 26).frame(width: 860).padding(20).background(Theme.paper).environment(model), size: CGSize(width: 900, height: 860), to: "\(directory)/AI配置.png")
        NSApp.terminate(nil)
    }

    @MainActor
    static func render<V: View>(_ view: V, size: CGSize, to path: String) async {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        try? await Task.sleep(for: .milliseconds(1200))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        window.close()
    }

    @MainActor
    static func captureSheet(to path: String) {
        guard let sheet = NSApp.windows.compactMap(\.attachedSheet).first,
              let view = sheet.contentView?.superview ?? sheet.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    @MainActor
    static func capture(to path: String) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 500 }),
              let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
