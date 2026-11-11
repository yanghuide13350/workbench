import Foundation

/// 阶段只在这里算：需求、分支、日历、待办全部用它的结果。
/// 规则与 Python 版 project_workflow.state 一致：
/// 有基准提交且没有新提交 → 待开发；进了生产分支 → 已上线；进了测试分支 → 测试中；否则开发中。
struct RefSnapshot: Sendable {
    let repo: String
    let refs: [String: String]           // refname → oid
    let mergedTest: Set<String>?         // 已进测试分支的引用；测试分支不存在时为 nil
    let mergedProd: Set<String>?
}

enum Workflow {
    static func snapshot(_ project: Project) throws -> RefSnapshot {
        let repo = try Git.checkedRepo(project.path)
        let raw = try Git.output(repo, ["for-each-ref", "--format=%(refname) %(objectname)", "refs/heads", "refs/remotes/origin"])
        var refs: [String: String] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            if parts.count == 2 { refs[String(parts[0])] = String(parts[1]) }
        }
        func merged(_ branch: String) throws -> Set<String>? {
            // 远端主线优先：本地主线上没推的提交不算数。
            guard let target = ["refs/remotes/origin/", "refs/heads/"].map({ $0 + branch }).first(where: { refs[$0] != nil }) else { return nil }
            let lines = try Git.output(repo, ["for-each-ref", "--merged=" + target, "--format=%(refname)", "refs/heads", "refs/remotes/origin"])
            return Set(lines.split(separator: "\n").map(String.init))
        }
        return RefSnapshot(repo: repo, refs: refs, mergedTest: try merged(project.testLine), mergedProd: try merged(project.prodLine))
    }

    static func state(_ project: Project, branch name: String, snapshot: RefSnapshot, baseOid: String = "") -> WorkState {
        let candidates = ["refs/heads/" + name, "refs/remotes/origin/" + name].filter { snapshot.refs[$0] != nil }
        guard let first = candidates.first, let oid = snapshot.refs[first] else {
            return WorkState(presence: .missing, stage: .todo, reason: "分支没找到，阶段没法核对")
        }
        let compatible = candidates.allSatisfy { snapshot.refs[$0] == oid || Git.isAncestor(snapshot.repo, snapshot.refs[$0]!, oid) }
        let inTest = snapshot.mergedTest.map { set in candidates.allSatisfy { set.contains($0) } }
        let inProd = snapshot.mergedProd.map { set in candidates.allSatisfy { set.contains($0) } }
        var state = WorkState(presence: .present, stage: .developing, reason: "", oid: oid, inTest: inTest, inProd: inProd)
        if project.mainlines.contains(name) {
            state.isMainline = true
            state.stage = .todo
            state.reason = "这是主线分支"
            return state
        }
        let fresh = !baseOid.isEmpty && candidates.allSatisfy { ref in
            let count = (try? Git.output(snapshot.repo, ["rev-list", "--count", baseOid + ".." + snapshot.refs[ref]!])) ?? "1"
            return count.trimmingCharacters(in: .whitespacesAndNewlines) == "0"
        }
        if fresh {
            state.stage = .todo
            state.reason = "分支建好了，还没有新提交"
        } else if inProd == true {
            state.stage = .shipped
            state.reason = "提交已经合进生产分支 \(project.prodLine)"
        } else if inTest == true {
            state.stage = .testing
            state.reason = "提交已经合进测试分支 \(project.testLine)"
            state.actions = [.release]
        } else {
            state.stage = .developing
            state.reason = "还有提交没合进测试分支 \(project.testLine)"
            if inTest != nil { state.actions = [.submit] }
        }
        var missing: [String] = []
        if inTest == nil { missing.append("测试分支 \(project.testLine)") }
        if inProd == nil { missing.append("生产分支 \(project.prodLine)") }
        if !missing.isEmpty { state.reason += "；" + missing.joined(separator: "、") + " 不存在，合并情况没法核对" }
        if !compatible {
            state.compatible = false
            state.actions = []
            state.reason = "本地分支没包含远端的全部提交，先同步再操作"
        }
        return state
    }
}
