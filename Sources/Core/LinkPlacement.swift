import Foundation

/// 以稳定的目标 ID 表示插入位置，移除源项后再查下标，避免向右拖时偏移一位。
struct LinkPlacement: Equatable {
    let group: String
    let anchor: String?
    let after: Bool

    func moving(_ id: String, in links: [QuickLink]) -> [QuickLink]? {
        guard id != anchor, let source = links.firstIndex(where: { $0.id == id }) else { return nil }
        var result = links
        var moved = result.remove(at: source)
        moved.groupName = group
        if let anchor {
            guard let index = result.firstIndex(where: { $0.id == anchor && $0.groupName == group }) else { return nil }
            result.insert(moved, at: index + (after ? 1 : 0))
        } else {
            guard let last = result.lastIndex(where: { $0.groupName == group }) else { return nil }
            result.insert(moved, at: last + 1)
        }
        return result == links ? nil : result
    }
}
