import SwiftUI
import AppKit

enum LinkDragArea: Hashable {
    case tile(String), group(String)
}

private struct LinkFrames: PreferenceKey {
    static let defaultValue: [LinkDragArea: CGRect] = [:]
    static func reduce(value: inout [LinkDragArea: CGRect], nextValue: () -> [LinkDragArea: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension View {
    func linkDragFrame(_ area: LinkDragArea) -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key: LinkFrames.self, value: [area: proxy.frame(in: .named("linkViewport"))])
        })
    }

    func linkDragTile(_ link: QuickLink, drag: LinkDragState) -> some View {
        let target = drag.destination
        return linkDragFrame(.tile(link.id))
            .opacity(drag.source?.id == link.id ? 0.32 : 1)
            .overlay(alignment: target?.after == true ? .trailing : .leading) {
                if let target, target.anchor == link.id {
                    Capsule().fill(Theme.accent).frame(width: 3)
                        .padding(.vertical, 6).offset(x: target.after ? 5 : -5)
                        .allowsHitTesting(false)
                }
            }
    }
}

@Observable final class LinkDragState {
    var source: QuickLink?
    var destination: LinkPlacement?
    var point = CGPoint.zero
    var suppressOpen = false
    @ObservationIgnored var frames = LinkFrames.defaultValue
    @ObservationIgnored var viewport = CGSize.zero
    @ObservationIgnored weak var scroll: NSScrollView?
    @ObservationIgnored var cancelled = false

    func target(at point: CGPoint, links: [QuickLink], hybrid: Bool) -> LinkPlacement? {
        guard let source, CGRect(origin: .zero, size: viewport).contains(point) else { return nil }
        for (index, link) in links.enumerated() {
            guard let rect = frames[.tile(link.id)], rect.insetBy(dx: -5, dy: -5).contains(point) else { continue }
            guard link.id != source.id else { return nil }
            // 混合视图的两种入口分行展示，跨类型只能移到另一组。
            if hybrid && link.isDualEnv != source.isDualEnv {
                return link.groupName == source.groupName ? nil : LinkPlacement(group: link.groupName, anchor: nil, after: true)
            }
            // 瞄准相邻图标中心就能换位，靠近两侧时按明确的插入方向处理。
            let centered = abs(point.x - rect.midX) <= rect.width * 0.22
            let after: Bool
            if centered, source.groupName == link.groupName,
               let origin = links.firstIndex(where: { $0.id == source.id }) {
                after = index > origin
            } else {
                after = point.x >= rect.midX
            }
            return LinkPlacement(group: link.groupName, anchor: link.id, after: after)
        }
        for (area, frame) in frames where frame.contains(point) {
            if case .group(let group) = area {
                return LinkPlacement(group: group, anchor: nil, after: true)
            }
        }
        return nil
    }

    func scrollAtEdge() {
        guard let scroll, CGRect(origin: .zero, size: viewport).contains(point) else { return }
        let clip = scroll.contentView
        let delta = max(0, point.y - viewport.height + 44) - max(0, 44 - point.y)
        guard delta != 0 else { return }
        let bounds = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: delta * 0.32))
        clip.scroll(to: bounds.origin)
        scroll.reflectScrolledClipView(clip)
    }
}

struct LinkScrollProbe: NSViewRepresentable {
    let drag: LinkDragState
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { drag.scroll = view.enclosingScrollView }
    }
}

/// 手势留在滚动容器上，源图标滚出可见区域时仍可继续拖动。松手前不改变列表。
struct LinkReordering: ViewModifier {
    @Environment(AppModel.self) private var model
    let drag: LinkDragState
    let enabled: Bool
    let hybrid: Bool
    @State private var escapeMonitor: Any?

    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: "linkViewport")
            .onGeometryChange(for: CGSize.self) { $0.size } action: { drag.viewport = $0 }
            .onPreferenceChange(LinkFrames.self) { frames in
                drag.frames = frames
                if drag.source != nil { drag.destination = drag.target(at: drag.point, links: model.links, hybrid: hybrid) }
            }
            .simultaneousGesture(gesture, including: enabled ? .all : .subviews)
            .overlay(alignment: .topLeading) {
                if let source = drag.source {
                    LinkBadge(link: source, size: 48, prominent: true)
                        .shadow(color: .black.opacity(0.18), radius: 7, y: 4)
                        .position(drag.point)
                        .allowsHitTesting(false)
                }
            }
            .task(id: drag.source?.id) {
                guard drag.source != nil else { return }
                while !Task.isCancelled {
                    drag.scrollAtEdge()
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                reset()
            }
            .onDisappear { reset() }
    }

    private var gesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("linkViewport"))
            .onChanged { value in
                guard enabled, !drag.cancelled else { return }
                if drag.source == nil {
                    guard let source = model.links.first(where: {
                        drag.frames[.tile($0.id)]?.contains(value.startLocation) == true
                    }) else { return }
                    drag.source = source
                    drag.suppressOpen = true
                    escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                        guard event.keyCode == 53 else { return event }
                        drag.cancelled = true
                        drag.source = nil
                        drag.destination = nil
                        return nil
                    }
                }
                drag.point = value.location
                drag.destination = drag.target(at: value.location, links: model.links, hybrid: hybrid)
            }
            .onEnded { value in
                defer { reset() }
                guard enabled, let source = drag.source, let store = model.store,
                      let target = drag.target(at: value.location, links: model.links, hybrid: hybrid),
                      let reordered = target.moving(source.id, in: model.links) else { return }
                do {
                    try store.saveLinkOrder(reordered.map { ($0.id, $0.groupName) })
                    withAnimation(.easeOut(duration: 0.18)) { model.links = reordered }
                } catch {
                    model.show("排序保存失败：\(error.localizedDescription)", error: true)
                }
            }
    }

    private func reset() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        drag.cancelled = false
        drag.source = nil
        drag.destination = nil
        DispatchQueue.main.async { if drag.source == nil { drag.suppressOpen = false } }
    }
}
