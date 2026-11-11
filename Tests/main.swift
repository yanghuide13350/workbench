import Foundation

// 端到端测试：临时目录里建 bare origin + 克隆，跑完整的 新建需求 → 建分支 → 提测 → 发布，
// 以及各种该停下来的情况。不碰任何真实仓库和真实数据库。

var failures = 0
var passed = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if condition() { passed += 1 } else { failures += 1; print("✗ 第 \(line) 行：\(message)") }
}
func expectError(_ contains: String, _ body: () throws -> Void, line: Int = #line) {
    do { try body(); failures += 1; print("✗ 第 \(line) 行：应该报错（\(contains)），但成功了") }
    catch {
        if error.localizedDescription.contains(contains) { passed += 1 }
        else { failures += 1; print("✗ 第 \(line) 行：错误不对，想要「\(contains)」，实际「\(error.localizedDescription)」") }
    }
}
@discardableResult
func sh(_ repo: String, _ args: String...) -> String {
    let result = Git.run(repo, args)
    if !result.ok { print("  git \(args.joined(separator: " ")) 失败：\(result.error)") }
    return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
}

let root = FileManager.default.temporaryDirectory.appendingPathComponent("wbtest-" + UUID().uuidString).path
try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(atPath: root) }
let origin = root + "/origin.git", work = root + "/work"
_ = Git.run(root, ["init", "--bare", "-b", "master", origin])
_ = Git.run(root, ["clone", origin, work])
sh(work, "config", "user.name", "测试员"); sh(work, "config", "user.email", "t@example.com")
func commit(_ file: String, _ text: String, _ message: String) {
    try? text.write(toFile: work + "/" + file, atomically: true, encoding: .utf8)
    sh(work, "add", file); sh(work, "commit", "-m", message)
}
commit("a.txt", "base\n", "init")
sh(work, "push", "origin", "master")
sh(work, "branch", "dev"); sh(work, "branch", "test")
sh(work, "push", "origin", "dev", "test")

let store = try Store(directory: root + "/data")
try store.db.execute("INSERT INTO projects (name,path,dev_branch,test_branch,prod_branch,base_branch,created_at) VALUES ('测试项目',?,'dev','test','master','test',?)",
                     [URL(fileURLWithPath: work).resolvingSymlinksInPath().path, Clock.stamp()])
try store.setSetting("git_author", "测试员")
let project = try store.projects()[0]
func requirement(_ id: String) throws -> Requirement { try store.requirements(projects: store.projects()).first { $0.id == id }! }

// 1. 新建需求并建分支
let saved = try store.saveRequirement(RequirementDraft(projectId: project.id, title: "导出功能", releaseDate: Clock.addDays(Clock.dayKey(), 5)),
                                      link: .new(name: "feature/export", base: "test"))
check(saved.warning == nil, "建分支不该有警告：\(saved.warning ?? "")")
var req = try requirement(saved.id)
check(req.branchName == "feature/export", "需求关联到新分支")
check(req.baseOid == sh(work, "rev-parse", "test"), "记下了基准提交")
check(req.stage == .todo, "刚建的分支是待开发，实际 \(req.stage)")
check(sh(work, "rev-parse", "--abbrev-ref", "HEAD") == "master", "建分支不切换工作区")
expectError("已经有了") { try store.linkBranch(requirementId: saved.id, .new(name: "feature/export", base: "test"), replacing: "feature/export") }
expectError("已经关联") { try store.linkBranch(requirementId: saved.id, .existing("dev")) }
expectError("不合法") { _ = try store.saveRequirement(RequirementDraft(projectId: project.id, title: "x", releaseDate: Clock.dayKey()), link: .new(name: "bad name", base: "test")).warning.map { throw UserError($0) } }

// 2. 写代码 → 开发中，可提测
sh(work, "checkout", "feature/export"); commit("b.txt", "feature\n", "feat: 导出"); sh(work, "checkout", "master")
req = try requirement(saved.id)
check(req.stage == .developing, "有新提交是开发中，实际 \(req.stage)")
check(req.actions == [.submit], "开发中可以提测")
let tip = sh(work, "rev-parse", "feature/export")

// 3. 各种该停的情况
expectError("新提交") { _ = try Release.run(store: store, project: project, source: "feature/export", target: "dev", expectedOid: String(repeating: "a", count: 40)) }
expectError("只能合进") { _ = try Release.run(store: store, project: project, source: "feature/export", target: "master", expectedOid: tip) }
expectError("功能分支") { _ = try Release.run(store: store, project: project, source: "dev", target: "test", expectedOid: sh(work, "rev-parse", "dev")) }
check(!FileManager.default.fileExists(atPath: work + "/.git/workbench-release.lock"), "失败后锁文件已清掉")

// 4. 提测：人正停在 dev 上，照样能提，推完把本地 dev 快进，文件跟着更新
sh(work, "checkout", "dev")
let submitted = try Release.run(store: store, project: project, source: "feature/export", target: "dev", expectedOid: tip)
check(submitted.stage == .testing, "提测后是测试中")
check(Git.isAncestor(work, tip, sh(origin, "rev-parse", "dev")), "origin/dev 里有功能提交")
check(submitted.warning.isEmpty, "停在 dev 上提测不该有警告：\(submitted.warning)")
check(sh(work, "rev-parse", "dev") == submitted.mergedOid, "本地 dev 跟着快进")
check(sh(work, "rev-parse", "--abbrev-ref", "HEAD") == "dev", "提测不切换工作区")
check(FileManager.default.fileExists(atPath: work + "/b.txt") && sh(work, "status", "--porcelain").isEmpty, "工作区文件跟着更新，没留下改动")
sh(work, "checkout", "master")
check(!sh(work, "worktree", "list").contains("workbench-release"), "临时工作区已清理")
req = try requirement(saved.id)
check(req.stage == .testing && req.actions == [.release], "需求变成测试中，可以发布")
let submitEvents = try store.events(for: saved.id)
check(submitEvents.contains { $0.summary.hasPrefix("提测到 dev") }, "变更记录写了提测")
expectError("已经在 dev 里") { _ = try Release.run(store: store, project: project, source: "feature/export", target: "dev", expectedOid: tip) }

// 5. 发布
let shipped = try Release.run(store: store, project: project, source: "feature/export", target: "test", expectedOid: tip)
check(shipped.stage == .shipped, "发布后是已上线")
check(Git.isAncestor(work, tip, sh(origin, "rev-parse", "test")), "origin/test 里有功能提交")
check(shipped.releaseNoteId != nil, "自动存了发版说明")
let notes = try ReleaseNotes.notes(store: store)
check(notes.first?.content == "1. 导出功能", "发版说明用需求标题，实际：\(notes.first?.content ?? "")")
check(notes.first?.repositoryName == "origin", "仓库名取自 origin 地址")
req = try requirement(saved.id)
check(req.stage == .shipped, "需求已上线")
if let note = notes.first {
    try ReleaseNotes.save(store: store, id: note.id, revision: note.revision, content: "1. 新增导出")
    expectError("刚被改过") { try ReleaseNotes.save(store: store, id: note.id, revision: note.revision, content: "旧版本覆盖") }
}

// 5.5 上线封存 + 修复记录：上线后在原分支上继续修，原需求不变成开发中、不算延期
req = try requirement(saved.id)
check(req.shippedOid == tip && !req.shippedAt.isEmpty, "发布时封存在上线提交")
sh(work, "checkout", "feature/export"); commit("b.txt", "feature fix\n", "fix: 导出修复"); sh(work, "checkout", "master")
let fixTip = sh(work, "rev-parse", "feature/export")
req = try requirement(saved.id)
check(req.stage == .shipped && req.actions.isEmpty, "原需求还是已上线，实际 \(req.stage)")
check(req.reworkCommits == 1, "上线后多了 1 个提交：\(req.reworkCommits)")
check(Today.items(requirements: [req], todayCommits: 0, worklogCopiedOn: "").contains { $0.kind == .rework }, "今天页提示记修复")
// 老数据没有封存字段：按工作台记过的发布提交补上
try store.db.execute("UPDATE requirements SET shipped_oid='',shipped_at='' WHERE id=?", [saved.id])
req = try requirement(saved.id)
check(req.shippedOid == tip && req.stage == .shipped, "老数据按发布记录补封存：\(req.shippedOid.prefix(8)) \(req.stage)")
let fixId = try store.createFix(of: req, title: "【修复】导出功能", releaseDate: Clock.addDays(Clock.dayKey(), 2))
var fix = try requirement(fixId)
check(fix.isFix && fix.parentId == saved.id && fix.baseOid == tip && fix.branchName == "feature/export", "修复记录挂在原需求下、从上线提交往后算")
check(fix.stage == .developing && fix.actions == [.submit], "修复有新提交，是开发中、可提测：\(fix.stage)")
expectError("没上线的记录") { try store.createFix(of: req, title: "再来一条", releaseDate: Clock.dayKey()) }
let parentSubmitsBefore = try store.events(for: saved.id).filter { $0.summary.hasPrefix("提测到") }.count
_ = try Release.run(store: store, project: project, source: "feature/export", target: "dev", expectedOid: fixTip)
fix = try requirement(fixId)
check(fix.stage == .testing, "修复提测后是测试中")
let parentSubmitsAfter = try store.events(for: saved.id).filter { $0.summary.hasPrefix("提测到") }.count
check(parentSubmitsAfter == parentSubmitsBefore, "修复的提测不记到原需求上")
_ = try Release.run(store: store, project: project, source: "feature/export", target: "test", expectedOid: fixTip)
fix = try requirement(fixId)
req = try requirement(saved.id)
check(fix.stage == .shipped && fix.shippedOid == fixTip, "修复上线后自己封存")
check(req.shippedOid == tip && req.stage == .shipped, "原需求的封存不被修复覆盖")
check(req.reworkCommits == 0 && fix.reworkCommits == 0, "修复上线后，原需求不再按老上线点数提交：\(req.reworkCommits)")
check(!Today.items(requirements: [req, fix], todayCommits: 0, worklogCopiedOn: "").contains { $0.kind == .rework }, "修复上线后今天页不再提示记修复")
let watching = try Branches.scan(store: store, project: try store.projects()[0]).first { $0.name == "feature/export" }?.category
check(watching == .watching, "刚上线的分支是观察中")

// 6. 冲突：两个分支改同一行，第二个提测时冲突，不推送、不留临时工作区
let other = try store.saveRequirement(RequirementDraft(projectId: project.id, title: "冲突A", releaseDate: Clock.dayKey()), link: .new(name: "feature/a", base: "test"))
let third = try store.saveRequirement(RequirementDraft(projectId: project.id, title: "冲突B", releaseDate: Clock.dayKey()), link: .new(name: "feature/b", base: "test"))
sh(work, "checkout", "feature/a"); commit("c.txt", "A\n", "a"); sh(work, "checkout", "feature/b"); commit("c.txt", "B\n", "b"); sh(work, "checkout", "master")
// 停在 dev 上、还有没提交的修改：远端照推，本地 dev 不动，提示 pull
sh(work, "checkout", "dev")
try "dirty".write(toFile: work + "/a.txt", atomically: true, encoding: .utf8)
let localDevBefore = sh(work, "rev-parse", "dev")
let dirtySubmit = try Release.run(store: store, project: project, source: "feature/a", target: "dev", expectedOid: sh(work, "rev-parse", "feature/a"))
check(dirtySubmit.warning.contains("没提交的修改"), "有修改时提示本地没动：\(dirtySubmit.warning)")
check(sh(origin, "rev-parse", "dev") == dirtySubmit.mergedOid, "远端 dev 推上去了")
check(sh(work, "rev-parse", "dev") == localDevBefore, "本地 dev 没动")
check((try? String(contentsOfFile: work + "/a.txt", encoding: .utf8)) == "dirty", "你的修改原样留着")
sh(work, "checkout", "--", "a.txt"); sh(work, "merge", "--ff-only", "origin/dev"); sh(work, "checkout", "master")
let devBefore = sh(origin, "rev-parse", "dev")
expectError("冲突") { _ = try Release.run(store: store, project: project, source: "feature/b", target: "dev", expectedOid: sh(work, "rev-parse", "feature/b")) }
check(sh(origin, "rev-parse", "dev") == devBefore, "冲突时 origin/dev 没动")
check(!sh(work, "worktree", "list").contains("workbench-release"), "冲突后临时工作区已清理")
_ = other; _ = third

// 7. 本地目标有未推送提交时停下
sh(work, "checkout", "test"); commit("d.txt", "local\n", "local only"); sh(work, "checkout", "master")
expectError("没推送的提交") { _ = try Release.run(store: store, project: project, source: "feature/a", target: "test", expectedOid: sh(work, "rev-parse", "feature/a")) }

// 8. 关联已有分支、手动关闭
let linked = try store.saveRequirement(RequirementDraft(projectId: project.id, title: "复用分支", releaseDate: Clock.dayKey()), link: .existing("feature/b"))
check(linked.warning?.contains("进行中的需求") == true, "进行中需求占用的分支不能再关联：\(linked.warning ?? "无警告")")
try store.close(try requirement(third.id), as: .cancelled)
let closedStage = try requirement(third.id).stage
check(closedStage == .closed, "手动关闭生效")
try store.linkBranch(requirementId: linked.id, .existing("feature/b"))
let relinked = try requirement(linked.id).branchName
check(relinked == "feature/b", "原需求关闭后分支可以再关联")

// 8.5 切分支
check(Checkout.currentBranch(work) == "master", "现在在 master 上")
check((try? Checkout.check(project, branch: "feature/b")) == .ready, "干净的工作区可以直接切")
check((try? Checkout.run(project, branch: "feature/b", stash: false)) == "已切到 feature/b", "切到 feature/b")
check(Checkout.currentBranch(work) == "feature/b", "HEAD 到了 feature/b")
check((try? Checkout.check(project, branch: "feature/b")) == .current, "再点一次是当前分支")
try "改了一半".write(toFile: work + "/a.txt", atomically: true, encoding: .utf8)
check((try? Checkout.check(project, branch: "feature/a")) == .dirty(["a.txt"]), "有修改时先问")
expectError("没提交的修改") { _ = try Checkout.run(project, branch: "feature/a", stash: false) }
check(Checkout.currentBranch(work) == "feature/b", "没同意暂存就不切")
check((try? Checkout.run(project, branch: "feature/a", stash: true))?.contains("stash") == true, "同意后暂存再切")
check(Checkout.currentBranch(work) == "feature/a" && sh(work, "status", "--porcelain").isEmpty, "切过去了，工作区干净")
check(sh(work, "stash", "list").contains("工作台：切到 feature/a 前暂存"), "修改在 stash 里，带说明")
sh(work, "checkout", "feature/b"); sh(work, "stash", "pop")
check((try? String(contentsOfFile: work + "/a.txt", encoding: .utf8)) == "改了一半", "stash 能拿回原来的修改")
sh(work, "checkout", "--", "a.txt"); sh(work, "checkout", "master")
// 只有远端分支：建本地分支跟踪 origin
sh(work, "push", "origin", "feature/a"); sh(work, "branch", "-D", "feature/a")
check((try? Checkout.run(project, branch: "feature/a", stash: false)) == "已切到 feature/a", "远端分支也能切")
check(sh(work, "rev-parse", "--abbrev-ref", "feature/a@{upstream}") == "origin/feature/a", "本地分支跟踪 origin")
sh(work, "checkout", "master")
// 分支在另一个工作区检出了
let otherTree = root + "/tree-b"
sh(work, "worktree", "add", otherTree, "feature/b")
if case .elsewhere(let path)? = try? Checkout.check(project, branch: "feature/b") {
    check(Checkout.resolved(path) == Checkout.resolved(otherTree), "告诉你是哪个目录：\(path)")
} else { check(false, "分支在别的工作区时应该停下") }
expectError("另一个工作区") { _ = try Checkout.run(project, branch: "feature/b", stash: false) }
sh(work, "worktree", "remove", otherTree)
expectError("本机没有") { _ = try Checkout.run(project, branch: "feature/nope", stash: false) }
check(Checkout.currentBranch(work) == "master", "测完回到 master")

check(BranchCategory.watching.deletable && BranchCategory.cleanable.deletable && !BranchCategory.active.deletable && !BranchCategory.kept.deletable,
      "观察中和可清理能删，进行中和保留不能删")
// 8.6 观察期设成 0，下面测清理
try store.setSetting("branch_watch_days", "0")

// 9. 仓库：分类、删除、回收站、恢复、同步
let freshProject = try store.projects()[0]
var scanned = try Branches.scan(store: store, project: freshProject)
func info(_ name: String) -> BranchInfo? { scanned.first { $0.name == name } }
check(info("test")?.category == .mainline, "test 是主线")
check(info("feature/export")?.category == .cleanable, "已发布的分支可清理，实际 \(info("feature/export")?.category.rawValue ?? "无")")
check(info("feature/a")?.category == .active, "挂着进行中需求的分支是进行中")
check(info("master")?.category == .inUse || info("master")?.category == .mainline, "检出中的 master 不可清理")
let busy = info("feature/a")!
let refused = Branches.delete(store: store, project: freshProject, name: "feature/a", expectedLocal: busy.localOid, expectedRemote: busy.remoteOid, scope: .all)
check(!refused.ok && refused.message.contains("归到「进行中」"), "进行中的分支拒绝删除：\(refused.message)")
sh(work, "checkout", "feature/a")
scanned = try Branches.scan(store: store, project: freshProject)
let parked = Branches.delete(store: store, project: freshProject, name: "feature/a", expectedLocal: info("feature/a")?.localOid, expectedRemote: info("feature/a")?.remoteOid, scope: .all)
check(!parked.ok && parked.message.contains("现在停着的分支") && parked.message.contains("先切到别的分支"), "停在这个分支上时说清楚原因：\(parked.message)")
sh(work, "checkout", "master")
scanned = try Branches.scan(store: store, project: freshProject)
let export = info("feature/export")!
let stale = Branches.delete(store: store, project: freshProject, name: "feature/export", expectedLocal: String(repeating: "b", count: 40), expectedRemote: export.remoteOid, scope: .local)
check(!stale.ok && stale.message.contains("新提交"), "提交对不上时拒绝删除")
let binAfterFail = try Branches.recovery(store: store, projects: [freshProject])
check(binAfterFail.isEmpty, "删除失败不进回收站")
sh(work, "push", "origin", "feature/export")
scanned = try Branches.scan(store: store, project: freshProject)
let pushed = info("feature/export")!
check(pushed.remoteOid != nil, "推送后有远端分支")
let removed = Branches.delete(store: store, project: freshProject, name: "feature/export", expectedLocal: pushed.localOid, expectedRemote: pushed.remoteOid, scope: .all)
check(removed.ok, "删除本地和远端：\(removed.message)")
check(!Git.run(work, ["show-ref", "--verify", "--quiet", "refs/heads/feature/export"]).ok, "本地分支已删")
check(!Git.run(origin, ["show-ref", "--verify", "--quiet", "refs/heads/feature/export"]).ok, "远端分支已删")
let bin = try Branches.recovery(store: store, projects: [freshProject])
check(bin.count == 1 && bin.first?.branchName == "feature/export", "回收站里有刚删的分支，记着名字")
if let item = bin.first {
    try Branches.restore(store: store, project: freshProject, item: item, as: "feature/export")
    check(sh(work, "rev-parse", "feature/export") == pushed.localOid, "恢复出的本地分支指向原提交")
    let binAfterRestore = try Branches.recovery(store: store, projects: [freshProject])
    check(binAfterRestore.isEmpty, "恢复后不再显示在回收站")
    expectError("本地已经有") { try Branches.restore(store: store, project: freshProject, item: item, as: "feature/export") }
}
check(Branches.fetch([freshProject]).isEmpty, "同步远端成功")

// 10. 报表：本地草稿、复制到 Excel
let report = try TaskReport.generate(store: store, start: Clock.addDays(Clock.dayKey(), -3), end: Clock.dayKey())
check(report.errors.isEmpty, "报表没有读取错误：\(report.errors)")
let tsvText = TaskReport.tsv([TaskReport.Row(id: 0, projectId: 1, cells: ["项目", "=危险\n公式", "测试员", "2026-11-01", "2026-11-02", "已上线", "a\tb", ""],
                                         titleSource: "", evidence: "", commits: [], candidateBranches: [], attributionPending: false)])
check(tsvText == "项目\t'=危险 公式\t测试员\t2026-11-01\t2026-11-02\t已上线\ta b\t", "复制到 Excel 时去掉换行、防公式：\(tsvText)")
check(TaskReport.businessScope("feat(登录态): 处理 token") == "登录态", "业务模块别名")
check(TaskReport.groupedTitle("订单", [TaskReport.Commit(sha: "1", date: "2026-11-01", subject: "fix(订单): 修复金额", body: "", files: [], sourceFiles: [])]) == "【订单】修复金额", "单条提交的标题")

// 11. 报工：多天合并
let range = Worklog.range(from: Clock.addDays(Clock.dayKey(), -2), through: Clock.dayKey(), projects: [freshProject], author: "测试员")
check(range.errors.isEmpty && !range.commits.isEmpty, "按日期范围能查到提交")
let multi = Worklog.reportText(days: Array(Set(range.commits.map(\.day))).sorted(), commits: range.commits)
check(multi.contains("【测试项目】") && multi.contains("周"), "多天报工带日期和项目：\(multi.prefix(40))")

// 12. 项目管理
let second = root + "/second"
_ = Git.run(root, ["clone", origin, second])
let guess = Store.guessBranches(repo: second)
check(guess.test == "dev" && guess.prod == "test", "新仓库自动识别 dev 测试、test 生产：\(guess)")
let missing = try store.saveProject(ProjectDraft(name: "第二个", path: second, testBranch: "dev", prodBranch: "test", baseBranch: "test"))
check(missing.isEmpty, "分支都找得到：\(missing)")
expectError("已经添加过") { try store.saveProject(ProjectDraft(name: "重复", path: second, testBranch: "dev", prodBranch: "test", baseBranch: "test")) }
expectError("不能是同一个") { try store.saveProject(ProjectDraft(name: "x", path: root + "/work", testBranch: "dev", prodBranch: "dev", baseBranch: "dev")) }
expectError("仓库目录不存在") { try store.saveProject(ProjectDraft(name: "x", path: root + "/nope", testBranch: "dev", prodBranch: "test", baseBranch: "test")) }
var all = try store.projects(includeArchived: true)
let added = all.first { $0.name == "第二个" }!
let warn = try store.saveProject(ProjectDraft(id: added.id, name: "第二个项目", path: added.path, testBranch: "dev", prodBranch: "release", baseBranch: "test"))
check(warn == ["release"], "生产分支本机没有时提醒：\(warn)")
all = try store.projects(includeArchived: true)
let edited = all.first { $0.id == added.id }!
check(edited.name == "第二个项目" && edited.prodLine == "release" && !Set([edited.testLine, edited.prodLine]).contains(edited.prodBranch), "编辑后旧字段不和两条主线重名")
try store.setArchived(added.id, true)
let activeAfterArchive = try store.projects()
check(activeAfterArchive.allSatisfy { $0.id != added.id }, "停用后不参与扫描统计")
let withArchived = try store.projects(includeArchived: true)
check(withArchived.contains { $0.id == added.id && $0.archived }, "停用的项目在设置里还能看到")
try store.setArchived(added.id, false)
try store.removeProject(added.id)
let removedList = try store.removedProjects()
check(removedList.first?.id == added.id && removedList.first?.daysLeft == 30, "移除后进已移除列表，剩 30 天")
expectError("移除过") { try store.saveProject(ProjectDraft(name: "再加", path: second, testBranch: "dev", prodBranch: "test", baseBranch: "test")) }
try store.restoreProject(added.id)
let order = try store.projects().map(\.id)
try store.reorderProjects(order.reversed())
let reordered = try store.projects().map(\.id)
check(reordered == order.reversed(), "排序生效")
expectError("变了") { try store.reorderProjects([order[0]]) }

// 当量口径：分类、词法、改名不算行数、合并算提交不算当量、同一份改动只算一次
check(Equivalent.platformCategory("src/views/a.vue") == .business, "业务代码")
check(Equivalent.platformCategory("tests/unit/a.spec.js") == .test, "测试代码")
check(Equivalent.platformCategory(".trae/skills/x/run.py") == .tool, "AI 工具脚本")
check(Equivalent.platformCategory("package-lock.json") == .lock, "lock 文件")
check(Equivalent.platformCategory("node_modules/x/index.js") == .excluded, "node_modules")
check(Equivalent.platformCategory("docs/a.md") == .docs, "文档")
check(Equivalent.platformCategory("vue.config.js") == .config, "配置")
var py = Lexer(mode: .python)
let pyTokens = py.tokens("x = \"\"\"很长的") + py.tokens("说明 一 二 三") + py.tokens("\"\"\"")
check(pyTokens == ["x", "=", "S"], "跨行字符串只算一个单元：\(pyTokens)")
var js = Lexer(mode: .js)
check(js.tokens("const a = 1 // 注释") == ["const", "a", "=", "1"], "行尾注释不算")
check(js.tokens("/* 开始") == [] && js.tokens("还在注释里 */ b()") == ["b", "(", ")"], "块注释跨行")

let eqOrigin = root + "/eq.git", eqWork = root + "/eq"
_ = Git.run(root, ["init", "--bare", "-b", "master", eqOrigin])
_ = Git.run(root, ["clone", eqOrigin, eqWork])
sh(eqWork, "config", "user.name", "测试员"); sh(eqWork, "config", "user.email", "t@example.com")
func eqCommit(_ files: [String: String], _ message: String) {
    for (file, text) in files {
        let url = URL(fileURLWithPath: eqWork + "/" + file)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
        sh(eqWork, "add", file)
    }
    sh(eqWork, "commit", "-m", message)
}
let script = (1...30).map { "export function f\($0)(a, b) { return a + b * \($0) }" }.joined(separator: "\n") + "\n"
eqCommit(["src/a.js": script, "docs/readme.md": "说明\n"], "加功能")
eqCommit(["src/copy/a.js": script], "原样复制一份")
sh(eqWork, "mv", "src/a.js", "src/moved.js"); sh(eqWork, "commit", "-m", "挪文件")
sh(eqWork, "checkout", "-b", "side"); eqCommit(["src/b.js": "export const b = 1\n"], "旁支")
sh(eqWork, "checkout", "master"); sh(eqWork, "merge", "--no-ff", "-m", "合并旁支", "side")
sh(eqWork, "push", "origin", "master")
try store.db.execute("INSERT INTO projects (name,path,dev_branch,test_branch,prod_branch,base_branch,created_at,archived) VALUES ('当量',?,'dev','test','master','test',?,1)",
                     [URL(fileURLWithPath: eqWork).resolvingSymlinksInPath().path, Clock.stamp()])
let eqProject = try store.projects(includeArchived: true).first { $0.name == "当量" }!
let collected = Equivalent.collect(projects: [eqProject], author: "测试员", from: Date().addingTimeInterval(-3600), to: Date().addingTimeInterval(60))
check(collected.errors.isEmpty, "当量收集没报错：\(collected.errors)")
let bySubject = Dictionary(uniqueKeysWithValues: collected.commits.map { c in
    (sh(eqWork, "log", "-1", "--format=%s", c.sha), c)
})
check(collected.commits.count == 5, "5 次提交（含合并），实际 \(collected.commits.count)")
check(bySubject["加功能"]?.lines == 31, "新增行数含文档：\(bySubject["加功能"]?.lines ?? -1)")
check(bySubject["挪文件"]?.lines == 0, "挪文件不算行数：\(bySubject["挪文件"]?.lines ?? -1)")
check(bySubject["合并旁支"]?.merge == true && bySubject["合并旁支"]?.lines == 1, "合并提交按第一父算行数")
let firstScript = bySubject["加功能"]?.files.first { $0.path == "src/a.js" }?.script ?? 0
check(firstScript > 200, "业务代码有结构数：\(firstScript)")
check(bySubject["加功能"]?.files.first { $0.path == "docs/readme.md" }?.script == 0, "文档不算结构")
let (eqDays, _) = Equivalent.days(collected.commits)
let today = eqDays.values.first!
let expected = Equivalent.model.perDay + Equivalent.value(bySubject["加功能"]!.files.first { $0.path == "src/a.js" }!)
    + Equivalent.value(bySubject["旁支"]!.files[0])
check(eqDays.count == 1 && today.commits == 5 && today.equivalent == Int(expected.rounded()), "复制的那份不重复算：\(today.equivalent) vs \(expected)")

// MARK: 助手

// 可信接口：只认本机地址或手动标记过的域名，换了接口地址自动失效
var aiConfig = AIConfig()
aiConfig.baseURL = "https://model.example.com/v1"; aiConfig.apiKey = "k"
check(!aiConfig.allowsSource, "远程接口默认不能读源码")
aiConfig.trustedHost = aiConfig.host
check(aiConfig.allowsSource, "标记后可以读源码")
try AI.save(store, aiConfig)
check(AI.load(store).allowsSource, "标记存下来了")
aiConfig.baseURL = "https://other.example.com/v1"
try AI.save(store, aiConfig)
check(!AI.load(store).allowsSource && AI.load(store).trustedHost.isEmpty, "换了接口地址，标记作废")
var localConfig = AIConfig(); localConfig.baseURL = "http://127.0.0.1:11434/v1"
check(localConfig.allowsSource, "本机接口默认可信")
check(AgentTools.available(aiConfig).allSatisfy { !$0.readsSource }, "不可信接口拿不到读源码的工具")
check(AgentTools.available(localConfig).contains { $0.name == "read_file" }, "可信接口有读文件工具")

// 消息组装：Anthropic 把连续的工具结果合进一条 user；OpenAI 只带回本轮的思考内容
var askAgain = AgentMessage(role: .assistant); askAgain.reasoning = "旧的思考"; askAgain.text = "上一问的回答"
var callTwo = AgentMessage(role: .assistant); callTwo.reasoning = "这轮的思考"
callTwo.toolCalls = [.init(id: "c1", name: "list_projects", arguments: "{}"), .init(id: "c2", name: "get_today", arguments: "{}")]
var r1 = AgentMessage(role: .tool); r1.toolCallId = "c1"; r1.text = "a"
var r2 = AgentMessage(role: .tool); r2.toolCallId = "c2"; r2.text = "b"
let convo = [AgentMessage.user("第一问"), askAgain, AgentMessage.user("第二问"), callTwo, r1, r2]
let anthropicWire = LLMClient.anthropicBody(aiConfig, system: "s", messages: convo, tools: [])["messages"] as? [[String: Any]] ?? []
check(anthropicWire.count == 5 && (anthropicWire.last?["content"] as? [[String: Any]])?.count == 2, "两个工具结果合进一条消息：\(anthropicWire.count)")
var dsConfig = aiConfig; dsConfig.protocolName = "openai"; dsConfig.model = "deepseek-chat"
let openAIWire = LLMClient.openAIBody(dsConfig, system: "s", messages: convo, tools: [])["messages"] as? [[String: Any]] ?? []
let assistants = openAIWire.filter { $0["role"] as? String == "assistant" }
check(assistants.count == 2 && assistants[0]["reasoning_content"] == nil && assistants[1]["reasoning_content"] as? String == "这轮的思考",
      "DeepSeek 只带回当前这一问的思考内容")
check(openAIWire.filter { $0["role"] as? String == "tool" }.count == 2, "工具结果各一条")

// 中途停止留下没结果的工具调用，补上「已停止」
let repairedHistory = AgentRunner.repaired([AgentMessage.user("问"), callTwo, r1])
check(repairedHistory.count == 4 && repairedHistory.last?.toolCallId == "c2" && repairedHistory.last?.failed == true, "补上缺的工具结果")

// 读源码：路径限定在项目里，引用按两种写法都能找到
let codeWork = root + "/code"
_ = Git.run(root, ["init", "-b", "main", codeWork])
sh(codeWork, "config", "user.name", "测试员"); sh(codeWork, "config", "user.email", "t@example.com")
func put(_ path: String, _ text: String) {
    let full = codeWork + "/" + path
    try? FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try? text.write(toFile: full, atomically: true, encoding: .utf8)
}
put("src/components/ConfirmButton.vue", "<template><button v-if=\"visible\">确认</button></template>\n")
put("src/views/order/List.vue", "<template>\n  <confirm-button />\n</template>\n<script>\nimport ConfirmButton from '@/components/ConfirmButton.vue'\n</script>\n")
put("src/views/stock/Detail.vue", "<template><ConfirmButton></ConfirmButton></template>\n")
put("src/components/Panel.vue", "<script>import ConfirmButtonGroup from './ConfirmButtonGroup'</script>\n")
sh(codeWork, "add", "."); sh(codeWork, "commit", "-m", "init")
try? FileManager.default.createSymbolicLink(atPath: codeWork + "/outside", withDestinationPath: root + "/data")
let codeProject = Project(row: ["id": .int(99), "name": .text("代码项目"), "path": .text(URL(fileURLWithPath: codeWork).resolvingSymlinksInPath().path),
                                "dev_branch": .text("dev"), "test_branch": .text("test"), "prod_branch": .text("main"), "base_branch": .text("main")])
let codeContext = ToolContext(store: store, projects: [codeProject], author: "测试员")
expectError("相对路径") { _ = try CodeTools.relativePath("../secret") }
expectError("相对路径") { _ = try CodeTools.relativePath("/etc/passwd") }
expectError("相对路径") { _ = try CodeTools.relativePath("--output=x") }
expectError("项目目录") { _ = try CodeTools.readFile(project: codeProject, path: "outside/workbench.sqlite3") }
let readOut = try CodeTools.read.run(codeContext, ToolArgs("{\"project\":\"代码项目\",\"path\":\"src/views/order/List.vue\",\"start_line\":2,\"end_line\":2}"))
check(readOut.text.contains("2\t  <confirm-button />") && !readOut.text.contains("import") && readOut.sensitive, "按行号读文件")
let searchOut = try CodeTools.search.run(codeContext, ToolArgs("{\"project\":\"99\",\"query\":\"v-if\"}"))
check(searchOut.text.contains("src/components/ConfirmButton.vue:1:"), "搜代码带文件和行号")
check(CodeTools.nameVariants("src/components/ConfirmButton.vue") == ["ConfirmButton", "confirm-button"], "组件名两种写法：\(CodeTools.nameVariants("src/components/ConfirmButton.vue"))")
let usageOut = try CodeTools.usages.run(codeContext, ToolArgs("{\"project\":\"代码项目\",\"name\":\"ConfirmButton\"}"))
check(usageOut.summary == "2 个文件 · 页面 2 个", "两个页面引用，ConfirmButtonGroup 不算：\(usageOut.summary)")

// 不可信接口下，就算模型硬调读源码的工具也不执行
let blocked = AgentRunner.execute(.init(id: "x", name: "read_file", arguments: "{\"project\":\"代码项目\",\"path\":\"src/views/order/List.vue\"}"),
                                  context: codeContext, config: aiConfig, conversation: try AgentJournal.create(store, title: "测试"))
check(blocked.failed && !blocked.text.contains("confirm-button"), "不可信接口不执行读源码")

// 对话记录：存取一致，过了保留期删掉，永久保留不删
let conversationId = try AgentJournal.create(store, title: "上周改了什么")
try AgentJournal.append(store, conversation: conversationId, AgentMessage.user("上周改了什么"))
try AgentJournal.append(store, conversation: conversationId, callTwo)
let loaded = try AgentJournal.messages(store, conversation: conversationId)
check(loaded.count == 2 && loaded[1].toolCalls.count == 2 && loaded[1].reasoning == "这轮的思考", "对话记录存取一致")
let testConversation = try AgentJournal.conversations(store).first { $0.title == "测试" }?.id ?? ""
let blockedSteps = try AgentJournal.steps(store, conversation: testConversation)
check(blockedSteps.count == 1 && blockedSteps[0].ok == false && blockedSteps[0].tool == "read_file", "失败的调用也记了一步")
try store.setSetting(AgentJournal.retentionKey, "0")
check(AgentJournal.purge(store, now: Date().addingTimeInterval(86400 * 400)) == 0, "永久保留不删")
try store.setSetting(AgentJournal.retentionKey, "30")
check(AgentJournal.purge(store, now: Date().addingTimeInterval(86400 * 10)) == 0, "没到 30 天不删")
let purged = AgentJournal.purge(store, now: Date().addingTimeInterval(86400 * 40))
let leftover = try AgentJournal.messages(store, conversation: conversationId)
check(purged >= 2 && leftover.isEmpty, "过了 30 天连消息一起删")

// MARK: 今天页建议

func fakeBranch(_ name: String, category: BranchCategory = .active, idle: Int?, local: Bool = true, remote: Bool = true) -> BranchInfo {
    BranchInfo(projectId: 1, projectName: "示例项目", name: name, localOid: local ? "a" : nil, remoteOid: remote ? "b" : nil,
               modified: nil, subject: "", daysIdle: idle, sync: "", checkedOut: false, inTest: false, inProd: false,
               stage: .developing, isMainline: false, category: category, purpose: "", keepReason: "", workStage: "", requirementTitle: nil)
}
func fakeRequirement(_ id: String, stage: Stage, release: String, branch: String = "") -> Requirement {
    var r = Requirement(row: ["id": .text(id), "project_id": .int(1), "title": .text("需求" + id), "release_date": .text(release), "branch_name": .text(branch)],
                        projectName: "示例项目")
    r.stage = stage
    return r
}
let suggestionDay = "2026-11-11"
let suggested = Suggestions.make(requirements: [
    fakeRequirement("a", stage: .developing, release: "2026-11-17", branch: "feature/a"),   // 6 天后上线，分支 5 天没动
    fakeRequirement("b", stage: .developing, release: "2026-11-13", branch: "feature/b"),   // 2 天后：待办已经提醒，这里不重复
    fakeRequirement("c", stage: .todo, release: "2026-11-16"),                              // 5 天后上线还没开始
    fakeRequirement("d", stage: .developing, release: "2026-11-18", branch: "feature/d"),   // 昨天还有提交，不算停滞
], branches: [
    fakeBranch("feature/a", idle: 5), fakeBranch("feature/b", idle: 6), fakeBranch("feature/d", idle: 1),
    fakeBranch("feature/local", idle: 2, remote: false), fakeBranch("old/x", category: .cleanable, idle: 40),
    fakeBranch("old/y", category: .cleanable, idle: 60, remote: false),
], today: suggestionDay)
let suggestedIds = suggested.map(\.id)
check(suggestedIds == ["stalled-a", "notstarted-c", "unpushed", "cleanable"], "建议按规则挑出 4 条：\(suggestedIds)")
check(suggested.first { $0.id == "unpushed" }?.title.hasPrefix("1 个分支") == true, "可清理的本地分支不算没推")
check(suggested.first { $0.id == "cleanable" }?.action == .branches(.cleanable), "可清理跳到仓库页的可清理分类")

// MARK: 报表 AI 合并

func reportRow(_ id: Int, _ project: String, _ title: String, _ status: String, _ start: String, _ end: String, _ branch: String) -> TaskReport.Row {
    TaskReport.Row(id: id, projectId: id, cells: [project, title, "测试员", start, end, status, branch, ""], titleSource: "关联需求",
                   evidence: "e\(id)", commits: [TaskReport.Commit(sha: "s\(id)", date: start, subject: title, body: "", files: [], sourceFiles: [])],
                   candidateBranches: [branch], attributionPending: false)
}
let reportRows = [reportRow(0, "前端", "打包优化", "已上线", "2026-11-02", "2026-11-03", "chore/a"),
                  reportRow(1, "前端", "对账查询", "已上线", "2026-11-03", "2026-11-03", "feature/b"),
                  reportRow(2, "后端", "构建提速", "测试中", "2026-11-04", "2026-11-06", "chore/c"),
                  reportRow(3, "前端", "没被选中", "开发中", "2026-11-05", "2026-11-05", "feature/d")]
let (mergedRows, mergedDone) = TaskReport.apply([
    .init(ids: [0, 2], title: "【打包优化】按需引入组件并提速构建", points: ["要点"]),
    .init(ids: [1, 0], title: "【对账管理】查询增加筛选", points: []),          // 0 已经用过，只算 1
    .init(ids: [3], title: "【不该动】没选中", points: []),
], to: reportRows, candidates: [0, 1, 2])
check(mergedDone == 3 && mergedRows.map(\.id) == [0, 1, 3], "合并后剩 3 行，按原位置排：\(mergedRows.map(\.id))")
let packed = mergedRows[0]
check(packed.cells[0] == "前端/后端" && packed.cells[3] == "2026-11-02" && packed.cells[4] == "2026-11-06", "项目用 / 拼，起止取最早最晚：\(packed.cells)")
check(packed.cells[5] == "测试中" && packed.cells[6] == "chore/a、chore/c" && packed.commits.count == 2, "状态取靠前的阶段，分支和提交合在一起")
check(packed.titleSource.contains("合并 2 行") && packed.mergedFrom.count == 2, "记下了原来的两行")
check(mergedRows[2].cells[1] == "没被选中", "没选中的行不动")
let split = TaskReport.restore(packed)
check(split.map(\.id) == [0, 2] && split[1].cells[0] == "后端" && split[0].cells[1] == "打包优化", "拆开还原成原来的两行")
let single = TaskReport.restore(mergedRows[1])
check(single.count == 1 && single[0].cells[1] == "对账查询" && single[0].titleSource == "关联需求", "单行还原原标题和来源")
let (badRows, badDone) = TaskReport.apply([.init(ids: [1], title: "没有模块括号", points: [])], to: reportRows, candidates: [1])
check(badDone == 0 && badRows[1].cells[1] == "对账查询", "标题不合格就不改")

print(failures == 0 ? "全部通过：\(passed) 项" : "失败 \(failures) 项，通过 \(passed) 项")
exit(failures == 0 ? 0 : 1)
