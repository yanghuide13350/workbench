import Foundation

/// 切到需求分支：在项目的主工作区里 git switch，点一下就能开始写代码。
/// - 已经在这个分支上 → 什么都不做
/// - 分支在另一个工作区检出了 → 停，告诉你是哪个目录
/// - 已跟踪文件有没提交的修改 → 先问；同意了就 stash 再切，切失败把 stash 放回去
/// - 只有远端分支 → 建本地分支跟踪 origin
enum Checkout {
    enum Check: Sendable, Equatable {
        case current
        case ready
        case dirty([String])
        case elsewhere(String)
    }

    static func currentBranch(_ repo: String) -> String? {
        let result = Git.run(repo, ["symbolic-ref", "--quiet", "--short", "HEAD"])
        guard result.ok else { return nil }
        let name = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// 每个工作区的路径和检出的分支（分离 HEAD 时分支为 nil）。
    static func worktrees(_ repo: String) throws -> [(path: String, branch: String?)] {
        var items: [(path: String, branch: String?)] = []
        var path: String?, branch: String?
        for line in try Git.output(repo, ["worktree", "list", "--porcelain"]).split(separator: "\n") {
            if line.hasPrefix("worktree ") {
                if let path { items.append((path, branch)) }
                path = String(line.dropFirst(9)); branch = nil
            } else if line.hasPrefix("branch refs/heads/") {
                branch = String(line.dropFirst(18))
            }
        }
        if let path { items.append((path, branch)) }
        return items
    }

    static func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }

    /// 已跟踪文件里没提交的修改（未跟踪的新文件会跟着走，不算）。
    static func changes(_ repo: String) throws -> [String] {
        try Git.output(repo, ["status", "--porcelain", "--untracked-files=no"]).split(separator: "\n").map { String($0.dropFirst(3)) }
    }

    static func check(_ project: Project, branch: String) throws -> Check {
        guard Git.validBranchName(branch) else { throw UserError("分支名不合法：\(branch)") }
        let repo = try Git.checkedRepo(project.path)
        if currentBranch(repo) == branch { return .current }
        if let other = try worktrees(repo).first(where: { $0.branch == branch && resolved($0.path) != repo }) {
            return .elsewhere(other.path)
        }
        let dirty = try changes(repo)
        return dirty.isEmpty ? .ready : .dirty(dirty)
    }

    /// 切过去，返回给人看的一句话。stash 为 true 才会暂存修改。
    static func run(_ project: Project, branch: String, stash: Bool) throws -> String {
        let state = try check(project, branch: branch)
        switch state {
        case .current: return "已经在 \(branch) 上了"
        case .elsewhere(let path): throw UserError("\(branch) 在另一个工作区里用着：\(path)")
        case .dirty where !stash: throw UserError("工作区有没提交的修改，先提交或暂存")
        default: break
        }
        let repo = try Git.checkedRepo(project.path)
        let refs = Set(try Git.output(repo, ["for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes/origin"])
            .split(separator: "\n").map(String.init))
        let args: [String]
        if refs.contains("refs/heads/" + branch) {
            args = ["switch", "--no-guess", branch]
        } else if refs.contains("refs/remotes/origin/" + branch) {
            args = ["switch", "--no-guess", "--track", "-c", branch, "origin/" + branch]
        } else {
            throw UserError("本机没有 \(branch)，同步一下远端再试")
        }

        var stashed = false
        if case .dirty = state {
            let before = Git.run(repo, ["rev-parse", "--quiet", "--verify", "refs/stash"]).output
            let push = Git.run(repo, ["stash", "push", "-m", "工作台：切到 \(branch) 前暂存"], timeout: 60)
            guard push.ok else { throw UserError("暂存没成功，没切分支：" + firstLine(push.error)) }
            stashed = Git.run(repo, ["rev-parse", "--quiet", "--verify", "refs/stash"]).output != before
        }
        let result = Git.run(repo, args, timeout: 60)
        guard result.ok else {
            if stashed { _ = Git.run(repo, ["stash", "pop", "--index"], timeout: 60) }
            throw UserError("没切过去：" + firstLine(result.error))
        }
        return stashed ? "已切到 \(branch)，原来的修改暂存在 stash 里" : "已切到 \(branch)"
    }

    private static func firstLine(_ text: String) -> String {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let useful = lines.first { !$0.isEmpty && !$0.hasPrefix("hint:") } ?? "Git 报错了"
        return String(useful.replacingOccurrences(of: "error: ", with: "").replacingOccurrences(of: "fatal: ", with: "").prefix(200))
    }
}
