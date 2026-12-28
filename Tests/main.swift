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

let validRelease = "2026-12-14"
expectError("请选择所属项目") {
    try store.saveRequirement(RequirementDraft(projectId: 0, title: "未选项目", releaseDate: validRelease))
}
for blocked in ["2026-12-12", "2026-12-13", "2026-10-10", "2027-01-01", "2027-02-08"] {
    expectError("不能安排上线") {
        try store.saveRequirement(RequirementDraft(projectId: project.id, title: "排期校验", releaseDate: blocked))
    }
}
check(WorkCalendar.canRelease(on: Clock.date(fromKey: validRelease)!), "普通周一可上线")

// 1. 新建需求并建分支
let saved = try store.saveRequirement(RequirementDraft(projectId: project.id, title: "导出功能", releaseDate: Clock.dayKey(WorkCalendar.suggestedRelease(afterDays: 5))),
                                      link: .new(name: "feature/export", base: "test"))
check(saved.warning == nil, "建分支不该有警告：\(saved.warning ?? "")")
var req = try requirement(saved.id)
expectError("不能安排上线") { try store.reschedule(req, to: "2026-12-12") }
check(req.branchName == "feature/export", "需求关联到新分支")
check(req.baseOid == sh(work, "rev-parse", "test"), "记下了基准提交")
check(req.stage == .todo, "刚建的分支是待开发，实际 \(req.stage)")
check(sh(work, "rev-parse", "--abbrev-ref", "HEAD") == "master", "建分支不切换工作区")
expectError("已经有了") { try store.linkBranch(requirementId: saved.id, .new(name: "feature/export", base: "test"), replacing: "feature/export") }
expectError("已经关联") { try store.linkBranch(requirementId: saved.id, .existing("dev")) }
expectError("不合法") { _ = try store.saveRequirement(RequirementDraft(projectId: project.id, title: "x", releaseDate: Clock.dayKey(WorkCalendar.suggestedRelease(afterDays: 0))), link: .new(name: "bad name", base: "test")).warning.map { throw UserError($0) } }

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
let heldLock = open(work + "/.git/workbench-release.lock", O_CREAT | O_RDWR, 0o600)
check(heldLock >= 0 && flock(heldLock, LOCK_EX | LOCK_NB) == 0, "测试进程持有发布锁")
expectError("另一个上线操作") { _ = try Release.run(store: store, project: project, source: "feature/export", target: "dev", expectedOid: tip) }
close(heldLock) // 文件仍在，描述符关闭后即可再次提测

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
check(notes.first?.content == "", "首次生成前不把需求标题冒充最终交付")
check(notes.first?.repositoryName == "origin", "仓库名取自 origin 地址")
req = try requirement(saved.id)
check(req.stage == .shipped, "需求已上线")
if let note = notes.first {
    try ReleaseNotes.save(store: store, id: note.id, revision: note.revision, content: "1. 新增导出")
    expectError("刚被改过") { try ReleaseNotes.save(store: store, id: note.id, revision: note.revision, content: "旧版本覆盖") }
}

do {
    var dated = req
    dated.stage = .shipped
    dated.releaseDate = "2026-12-10"
    dated.shippedAt = "2026-12-08T09:30:00+08:00"
    check(dated.shippedDay == "2026-12-08" && dated.effectiveReleaseDate == "2026-12-08", "已上线以真实上线日归档")
    dated.stage = .testing
    check(dated.shippedDay == nil && dated.effectiveReleaseDate == dated.releaseDate, "进行中按计划日显示")
    dated.stage = .shipped
    dated.shippedAt = ""
    check(dated.shippedDay == nil && dated.effectiveReleaseDate == dated.releaseDate, "缺少上线时间的历史需求回退到计划日")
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
do {
    var history = req
    let sealed = try history.commits(in: work)
    check(sealed.map(\.hash) == [tip] && sealed.first?.subject == "feat: 导出", "封存时间线只显示基准到上线点的提交")
    history.branchName = "feature/removed"
    let removed = try history.commits(in: work)
    check(removed.map(\.hash) == [tip], "原分支删除仍可读取封存历史")
    history.shippedOid = ""
    sh(work, "update-ref", "refs/remotes/origin/feature/removed", tip)
    let remote = try history.commits(in: work)
    check(remote.map(\.hash) == [tip], "本地分支缺失时读取 origin 跟踪分支")
    sh(work, "update-ref", "refs/heads/feature/removed", fixTip)
    let local = try history.commits(in: work)
    check(local.map(\.hash) == [fixTip, tip], "本地分支优先且未封存时读取最新提交")
    history.baseOid = ""
    history.createdAt = Clock.stamp(Date().addingTimeInterval(86400))
    let older = try history.commits(in: work)
    check(older.isEmpty, "关联已有分支时排除需求创建以前的提交")
    sh(work, "update-ref", "-d", "refs/heads/feature/removed")
    sh(work, "update-ref", "-d", "refs/remotes/origin/feature/removed")
}
// 老数据没有封存字段：按工作台记过的发布提交补上
try store.db.execute("UPDATE requirements SET shipped_oid='',shipped_at='' WHERE id=?", [saved.id])
req = try requirement(saved.id)
check(req.shippedOid == tip && req.stage == .shipped, "老数据按发布记录补封存：\(req.shippedOid.prefix(8)) \(req.stage)")
let fixId = try store.createFix(of: req, title: "【修复】导出功能", releaseDate: Clock.dayKey(WorkCalendar.suggestedRelease(afterDays: 2)))
var fix = try requirement(fixId)
check(fix.isFix && fix.parentId == saved.id && fix.baseOid == tip && fix.branchName == "feature/export", "修复记录挂在原需求下、从上线提交往后算")
check(fix.stage == .developing && fix.actions == [.submit], "修复有新提交，是开发中、可提测：\(fix.stage)")
expectError("没上线的记录") { try store.createFix(of: req, title: "再来一条", releaseDate: Clock.dayKey(WorkCalendar.suggestedRelease(afterDays: 0))) }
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

// 从已上线的修复继续修，原需求也要识别这笔修复的状态和上线点。
sh(work, "checkout", "feature/export"); commit("b.txt", "second fix\n", "fix: 导出再修复"); sh(work, "checkout", "master")
let secondFixTip = sh(work, "rev-parse", "feature/export")
let unreleased = try Branches.scan(store: store, project: project).first { $0.name == "feature/export" }!
check(!unreleased.category.deletable, "观察期间的新提交移出可清理范围")
let denied = Branches.delete(store: store, project: project, name: unreleased.name, expectedLocal: unreleased.localOid, expectedRemote: unreleased.remoteOid, scope: .local)
check(!denied.ok && sh(work, "rev-parse", unreleased.name) == secondFixTip, "删除时复核并保留未上线提交")
let secondFixId = try store.createFix(of: fix, title: "导出再修复", releaseDate: Clock.dayKey(WorkCalendar.suggestedRelease(afterDays: 2)))
var secondFix = try requirement(secondFixId)
req = try requirement(saved.id)
check(req.reworkCommits == 1 && secondFix.isOpen, "分支上有一笔正在处理的后续修复")
check(!Today.items(requirements: [req, fix, secondFix], todayCommits: 0, worklogCopiedOn: "").contains { $0.kind == .rework }, "后续修复进行中时，首页不重复提示")
try store.db.execute("CREATE TEMP TRIGGER reject_workflow BEFORE INSERT ON branch_workflow BEGIN SELECT RAISE(ABORT,'test'); END")
let interruptedRecord = try Release.run(store: store, project: project, source: "feature/export", target: "dev", expectedOid: secondFixTip)
try store.db.execute("DROP TRIGGER reject_workflow")
check(interruptedRecord.warning.contains("本地发布记录写入失败") && interruptedRecord.mergedOid == sh(origin, "rev-parse", "dev"), "远端已推送、本地记账失败时明确提示")
expectError("已经在 dev 里") { _ = try Release.run(store: store, project: project, source: "feature/export", target: "dev", expectedOid: secondFixTip) }
_ = try Release.run(store: store, project: project, source: "feature/export", target: "test", expectedOid: secondFixTip)
secondFix = try requirement(secondFixId)
req = try requirement(saved.id)
check(secondFix.shippedOid == secondFixTip && req.shippedOid == tip && req.reworkCommits == 0, "后续修复上线后，原需求保留上线点并忽略已上线的提交")
check(!Today.items(requirements: [req, fix, secondFix], todayCommits: 0, worklogCopiedOn: "").contains { $0.kind == .rework }, "后续修复上线后，首页不再提示记修复")
sh(work, "checkout", "feature/export"); commit("b.txt", "third fix\n", "fix: 导出新增修复"); sh(work, "checkout", "master")
req = try requirement(saved.id)
check(req.reworkCommits == 1 && Today.items(requirements: [req, fix, secondFix], todayCommits: 0, worklogCopiedOn: "").contains { $0.kind == .rework }, "后续修复上线后的新提交仍会提示")
sh(work, "branch", "-f", "feature/export", secondFixTip)

// 6. 冲突：两个分支改同一行，第二个提测时冲突，不推送、不留临时工作区
let other = try store.saveRequirement(RequirementDraft(projectId: project.id, title: "冲突A", releaseDate: Clock.dayKey(WorkCalendar.suggestedRelease(afterDays: 0))), link: .new(name: "feature/a", base: "test"))
let third = try store.saveRequirement(RequirementDraft(projectId: project.id, title: "冲突B", releaseDate: Clock.dayKey(WorkCalendar.suggestedRelease(afterDays: 0))), link: .new(name: "feature/b", base: "test"))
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
let existingDraft = RequirementDraft(projectId: project.id, title: "复用分支", releaseDate: Clock.dayKey(WorkCalendar.suggestedRelease(afterDays: 0)))
let eventsBeforeConflict = try store.db.query("SELECT COUNT(*) AS total FROM requirement_events").first?.int("total")
expectError("进行中的需求") {
    try store.saveRequirement(existingDraft, link: .existing("feature/b"))
}
let failedDraftRows = try store.db.query("SELECT id FROM requirements WHERE title=?", [existingDraft.title])
let eventsAfterConflict = try store.db.query("SELECT COUNT(*) AS total FROM requirement_events").first?.int("total")
check(failedDraftRows.isEmpty && eventsAfterConflict == eventsBeforeConflict, "关联冲突时回滚需求与创建记录")
try store.close(try requirement(third.id), as: .cancelled)
let closedStage = try requirement(third.id).stage
check(closedStage == .closed, "手动关闭生效")
let linked = try store.saveRequirement(existingDraft, link: .existing("feature/b"))
expectError("其他进行中的需求") { try store.reopen(try requirement(third.id)) }
let blockedReopen = try requirement(third.id)
check(blockedReopen.stage == .closed, "重开冲突后保留关闭状态")
let relinked = try requirement(linked.id).branchName
check(linked.warning == nil && relinked == "feature/b", "原需求关闭后可以新建需求并关联该分支")
expectError("进行中的需求") {
    try store.saveRequirement(existingDraft, link: .existing("feature/b"))
}
let linkedRows = try store.db.query("SELECT id FROM requirements WHERE title=?", [existingDraft.title])
check(linkedRows.map { $0.str("id") } == [linked.id], "重试新建只保留已关联的需求")

// 8.2 已关闭满 7 天彻底删除（级联清理变更记录，不影响进行中和已上线）
do {
    let temp = try store.saveRequirement(RequirementDraft(projectId: project.id, title: "即将清理的关闭需求", releaseDate: Clock.dayKey(WorkCalendar.suggestedRelease(afterDays: 0))))
    try store.close(try requirement(temp.id), as: .paused)
    let hasReq = !(try store.db.query("SELECT 1 FROM requirements WHERE id=?", [temp.id])).isEmpty
    let hasEvents = !(try store.db.query("SELECT 1 FROM requirement_events WHERE requirement_id=?", [temp.id])).isEmpty
    check(hasReq && hasEvents, "刚关闭的需求和变更记录存在")
    let freshRemoved = try store.pruneExpiredClosed(days: 7)
    let stillExists = !(try store.db.query("SELECT 1 FROM requirements WHERE id=?", [temp.id])).isEmpty
    check(freshRemoved == 0 && stillExists, "未满 7 天的已关闭需求保留")
    let oldStamp = Clock.stamp(Clock.calendar.date(byAdding: .day, value: -8, to: Date())!)
    try store.db.execute("UPDATE requirements SET closed_at=? WHERE id=?", [oldStamp, temp.id])
    let removed = try store.pruneExpiredClosed(days: 7)
    let reqGone = (try store.db.query("SELECT 1 FROM requirements WHERE id=?", [temp.id])).isEmpty
    let eventsGone = (try store.db.query("SELECT 1 FROM requirement_events WHERE requirement_id=?", [temp.id])).isEmpty
    let openKept = !(try store.db.query("SELECT 1 FROM requirements WHERE id=?", [linked.id])).isEmpty
    let shippedKept = !(try store.db.query("SELECT 1 FROM requirements WHERE id=?", [saved.id])).isEmpty
    check(removed >= 1 && reqGone && eventsGone && openKept && shippedKept, "满 7 天的已关闭需求及记录彻底删除，其他需求保留")
}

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
let historyLog = Worklog.history(projects: [freshProject], author: "测试员")
check(Set(range.commits).isSubset(of: Set(historyLog.commits)) && historyLog.errors.isEmpty, "历史搜索与按天读取的提交一致")
let searchItem = Worklog.Commit(sha: "abc12345", committedAt: Date(), day: "2026-11-26",
    message: "feat(运维详情): 新增状态、优化排版\n\n- 同步状态（statusDesc）\n- 补充测试",
    projectId: 1, projectName: "测试  b2b")
let searchIndex = Worklog.SearchIndex([searchItem] + historyLog.commits)
check(searchIndex.matches("【【测试 b2b】\nfeat(运维详情)：新增状态、优化排版\n- 同步状态（statusDesc）\n- 补充测试】") == [searchItem], "整条报工可跨行搜索，忽略格式差异")
check(searchIndex.matches("STATUSdesc 运维详情") == [searchItem], "标题和正文可组合搜索")
check(searchIndex.matches("ABC12345").contains(searchItem), "按提交号查找")
check(searchIndex.matches("【】 - ").isEmpty && searchIndex.matches("运维详情 不存在的关键词").isEmpty, "空查询和未命中不返回提交")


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
    .init(ids: [2, 0, 2], title: "【打包优化】按需引入组件并提速构建", points: ["要点"]),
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

// 发版说明缓存按具体上线点匹配，同分支修复不覆盖原需求。
do {
    let original = try requirement(saved.id)
    let id = try ReleaseNotes.open(store: store, requirement: original)
    check(id == shipped.releaseNoteId, "同一上线点复用已编辑说明")
    let note = try ReleaseNotes.notes(store: store, id: id)[0]
    check(note.copyText == "仓库：origin\n1. 新增导出", "复制包含实际仓库名和已保存正文")
    check(ReleaseNotes.formattedItems("员工信息支持维护科室。") == "员工信息支持维护科室。", "单项直接写一句")
    check(ReleaseNotes.formattedItems("1. 支持红冲\n\n- 支持上传资料") == "1. 支持红冲\n2. 支持上传资料", "多项统一编号")
    check(ReleaseNotes.formattedItems("体验优化\n按钮调整") == nil && ReleaseNotes.formattedItems("甲\n乙\n丙\n丁\n戊") == nil, "拒绝分类和冗长清单")
    try store.db.execute("UPDATE release_notes SET content='',detail_content='旧稿' WHERE id=?", [id])
    let legacy = try ReleaseNotes.notes(store: store, id: id)[0]
    check(legacy.content == "旧稿", "仅存详细正文时仍可编辑旧稿")
    try ReleaseNotes.save(store: store, id: id, revision: legacy.revision, content: "仓库：origin\n新稿")
    let edited = try ReleaseNotes.notes(store: store, id: id)[0]
    check(edited.copyText == "仓库：origin\n新稿", "手动带仓库名时不重复复制")
    try store.db.execute("UPDATE release_notes SET updated_at=datetime('now','-15 days') WHERE id=?", [id])
    let expired = try ReleaseNotes.notes(store: store, id: id)
    check(expired.isEmpty, "过期缓存即刻对查询不可见")
    try ReleaseNotes.pruneExpired(store: store)
    let deleted = try store.db.query("SELECT 1 FROM release_notes WHERE id=?", [id]).isEmpty
    check(deleted, "14天过期缓存物理清理")
    let newId = try ReleaseNotes.open(store: store, requirement: original)
    let evidence = try ReleaseNotes.material(store: store, id: newId)
    check(newId != id && evidence.contains("【最终代码差异】") && evidence.contains("+feature"), "原需求过期后从原始交付恢复差异")
    let metadata = try ReleaseNotes.evidence(store: store, id: newId, allowsSource: false)
    check(metadata.fallback && metadata.text.contains(original.title) && !metadata.text.contains("+feature"), "未授权源码时，即使差异存在也仅使用需求记录")
    let fixNote = try ReleaseNotes.open(store: store, requirement: fix)
    check(fixNote != newId, "同名分支的修复匹配自己的缓存")
    try store.db.execute("UPDATE release_notes SET base_oid=?,merged_oid=? WHERE id=?", [String(repeating: "0", count: 40), tip, newId])
    let fallback = try ReleaseNotes.material(store: store, id: newId)
    check(fallback.contains(original.title) && fallback.contains("【变更记录】") && !fallback.contains("【最终代码差异】"), "提交丢失时仅提供对应需求材料")
}

// 取消时的例外只作用于已取消需求的独占分支；仍核对远端租约并建立恢复点。
do {
    let name = "feature/cancel-only"
    let created = try store.saveRequirement(RequirementDraft(projectId: project.id, title: "取消并回收", releaseDate: "2026-12-14"), link: .new(name: name, base: "test"))
    sh(work, "checkout", name); commit("only.txt", "sample", "临时功能"); sh(work, "checkout", "master")
    sh(work, "push", "origin", name)
    let r = try requirement(created.id)
    let candidate = try Branches.cancellationBranch(store: store, requirement: r, project: project)!
    check(candidate.inProd == false && !candidate.checkedOut, "独占未合并分支可以选择回收")
    let other = try store.saveRequirement(RequirementDraft(projectId: project.id, title: "共用校验", releaseDate: "2026-12-14"))
    try store.db.execute("INSERT INTO requirement_branches(requirement_id,project_id,branch_name,created_at) VALUES(?,?,?,?)", [other.id, project.id, name, Clock.stamp()])
    let shared = try Branches.cancellationBranch(store: store, requirement: r, project: project)
    check(shared == nil, "共用分支跳过删除选项")
    try store.close(r, as: .cancelled)
    let protected = Branches.deleteAfterCancellation(store: store, project: project, branch: candidate, scope: .all, requirementId: r.id)
    check(!protected.ok && Git.run(work, ["show-ref","--verify","refs/heads/" + name]).ok, "确认后新增关联也会拒删")
    try store.db.execute("DELETE FROM requirement_branches WHERE requirement_id=?", [other.id])
    sh(work, "checkout", name)
    let current = Branches.deleteAfterCancellation(store: store, project: project, branch: candidate, scope: .all, requirementId: r.id)
    check(!current.ok, "取消后仍禁止删除已检出分支")
    sh(work, "checkout", "master")
    let result = Branches.deleteAfterCancellation(store: store, project: project, branch: candidate, scope: .all, requirementId: r.id)
    check(result.ok && !Git.run(origin, ["show-ref","--verify","refs/heads/" + name]).ok, "独占未合并分支的本地和远端均已回收")
    let records = try Branches.recovery(store: store, projects: [project])
    if let found = records.first(where: { $0.branchName == name }) {
        try Branches.restore(store: store, project: project, item: found, as: name)
        check(sh(work, "rev-parse", name) == candidate.localOid, "未合并提交可从回收站完整恢复")
    } else { check(false, "取消后存在可恢复记录") }
    let closed = try requirement(r.id)
    check(closed.closedState == ClosedState.cancelled.rawValue, "删除与恢复不影响已取消状态")
}

// 本地单删保留远端；只有远端时回收的对象仍可恢复为本地分支。
for remoteOnly in [false, true] {
    let name = remoteOnly ? "feature/cancel-remote" : "feature/cancel-local"
    let draft = RequirementDraft(projectId: project.id, title: name, releaseDate: "2026-12-14")
    let saved = try store.saveRequirement(draft, link: .new(name: name, base: "test"))
    sh(work, "push", "origin", name)
    if remoteOnly { sh(work, "branch", "-D", name) }
    let item = try requirement(saved.id)
    let branch = try Branches.cancellationBranch(store: store, requirement: item, project: project)!
    try store.close(item, as: .cancelled)
    let result = Branches.deleteAfterCancellation(store: store, project: project, branch: branch, scope: remoteOnly ? .all : .local, requirementId: item.id)
    let onRemote = Git.run(origin, ["show-ref", "--verify", "--quiet", "refs/heads/" + name]).ok
    let recoverable = try Branches.recovery(store: store, projects: [project]).contains { $0.branchName == name }
    check(result.ok && onRemote == !remoteOnly && recoverable, "按取消范围删除并留恢复点：" + name)
}

// 中途添加又撤回的能力，即使提交标题提到，也不能出现在给生成模型的材料里。
do {
    let base = sh(work, "rev-parse", "HEAD")
    sh(work, "checkout", "-b", "feature/net-delivery")
    commit("net.txt", "临时群聊分享", "临时群聊分享")
    commit("net.txt", "导出订单", "导出订单")
    let tip = sh(work, "rev-parse", "HEAD")
    let id = try ReleaseNotes.create(store: store, project: project, repo: work, source: "feature/net-delivery", base: base, sourceOid: tip, merged: tip)
    let material = try ReleaseNotes.material(store: store, id: id)
    check(material.contains("导出订单") && !material.contains("临时群聊分享"), "历史提交中的撤回功能不会送给模型")
    sh(work, "checkout", "master")
}

do {
    var stored = AIConfig()
    stored.baseURL = "https://internal.example/v1"
    stored.apiKey = "fixture"
    var draft = stored
    draft.apiKey = ""
    check(AI.resolvingKey(draft, stored: stored).apiKey == "fixture", "同域名可复用已有密钥")
    draft.baseURL = "https://different.example"
    check(AI.resolvingKey(draft, stored: stored).apiKey.isEmpty, "更换域名禁止复用原密钥")
    draft.baseURL = "http://external.example"
    draft.apiKey = "fixture"
    expectError("HTTPS") { _ = try AI.models(draft) }
    draft.baseURL = "bad address"
    expectError("接口地址不对") { _ = try AI.request(draft) }
}

// 自定义工作导航：URL 校验、Git remote 转换、Infinity/书签/文本导入、测试生产自动合并、Store CRUD
do {
    check(QuickLink.normalizedURL("example.com/a") == "https://example.com/a", "无协议域名自动补 https")
    check(QuickLink.normalizedURL("http://127.0.0.1:8080/home") == "http://127.0.0.1:8080/home", "保留 http 和端口")
    check(QuickLink.normalizedURL("javascript:alert(1)") == nil && QuickLink.normalizedURL("file:///etc/passwd") == nil, "拒绝危险协议")
    check(QuickLink.normalizedURL("https://user:pass@example.com") == nil && QuickLink.normalizedURL("https://user@example.com") == nil, "拒绝包含明文账号密码的网址")
    check(QuickLink.containsCredentials("https://user:pass@example.com") && !QuickLink.containsCredentials("https://example.com"), "准确识别明文凭据")

    check(LinkImporter.webURL(fromGitRemote: "git@git.example.com:team/web-app.git") == "https://git.example.com/team/web-app", "SCP SSH remote 转网页地址")
    check(LinkImporter.webURL(fromGitRemote: "ssh://git@git.example.com:2222/team/api.git") == "https://git.example.com/team/api", "ssh:// remote 转网页地址")
    check(LinkImporter.webURL(fromGitRemote: "https://user:token@git.example.com/team/core.git") == "https://git.example.com/team/core", "HTTPS remote 去除账号和密码")

    let infinityJSON = """
    {"data":{"site":{"sites":[[
        {"name":"运营（测试）","target":"https://ops-test.example.com","bgColor":"#f97316","type":"web"},
        {"name":"运营（生产）","target":"https://ops.example.com","bgColor":"#f97316","type":"web"},
        {"name":"Portal·测试","target":"https://portal-test.example.com","type":"web"},
        {"name":"Portal·生产","target":"https://portal.example.com","type":"web"},
        {"name":"应用商店","target":"chrome://apps","type":"app"},
        {"name":"前端仓库","children":[{"name":"示例仓库","target":"https://git.example.com/team/sample","type":"web"}]}
    ]]}}}
    """.data(using: .utf8)!
    let parsedInfinity = LinkImporter.parseInfinity(infinityJSON)
    check(parsedInfinity.count == 5, "Infinity 解析提取合法站点并忽略非 http app")
    let mergedInfinity = LinkImporter.mergeEnvironmentPairs(parsedInfinity)
    check(mergedInfinity.count == 3, "成对测试/生产自动合并为双环境")
    let ops = mergedInfinity.first { $0.title == "运营" }
    check(ops?.isDualEnv == true && ops?.url == "https://ops-test.example.com" && ops?.prodUrl == "https://ops.example.com", "合并保留测试与生产地址")

    let html = """
    <DL><H3>研发平台</H3><DL>
      <DT><A HREF="https://ci.example.com/?a=1&amp;b=2">持续集成 &amp; 部署</A>
    </DL></DL>
    """
    let bookmarks = LinkImporter.parseBookmarksHTML(html)
    check(bookmarks.count == 1 && bookmarks[0].groupName == "研发平台" && bookmarks[0].title == "持续集成 & 部署" && bookmarks[0].url == "https://ci.example.com/?a=1&b=2", "HTML 书签保留目录并反转义实体")

    let textSample = """
    [报工系统](https://worklog.example.com)
    监控面板：https://monitor.example.com
    https://wiki.example.com
    """
    let textItems = LinkImporter.parseText(textSample)
    check(textItems.count == 3 && textItems[0].title == "报工系统" && textItems[1].title == "监控面板", "文本批量解析支持 Markdown / 冒号 / 纯 URL")

    let savedId = try store.saveLink(QuickLinkDraft(title: "报工入口", groupName: "常用工具", url: "https://worklog.example.com", pinned: true))
    let linksAfterCreate = try store.links()
    check(linksAfterCreate.contains { $0.id == savedId && $0.pinned }, "新建网址并置顶持久化")
    try store.setLinkPinned(savedId, pinned: false)
    let linksAfterUnpin = try store.links()
    check(linksAfterUnpin.first { $0.id == savedId }?.pinned == false, "取消置顶生效")
    let marked = LinkImporter.markDuplicates(textItems, existing: linksAfterUnpin)
    check(marked.first { $0.url == "https://worklog.example.com" }?.isDuplicate == true, "重复网址自动标记")
    let importedCount = try store.importLinks(marked)
    check(importedCount == 2, "批量导入跳过重复项")
    try store.renameLinkGroup(from: "常用工具", to: "日常入口")
    let linksAfterRename = try store.links()
    check(linksAfterRename.first { $0.id == savedId }?.groupName == "日常入口" && store.linkGroups().contains("日常入口"), "分组重命名同步更新组内网址")

    // 生产在前、测试在后也能正确合并，且保留原始自定义分组
    let reversedMerged = LinkImporter.mergeEnvironmentPairs([
        ImportCandidate(title: "云控制台·生产", groupName: "示例分组", url: "https://cloud.example.com"),
        ImportCandidate(title: "云控制台·测试", groupName: "示例分组", url: "https://cloud-test.example.com"),
    ])
    check(reversedMerged.count == 1 && reversedMerged[0].isDualEnv && reversedMerged[0].groupName == "示例分组"
          && reversedMerged[0].url == "https://cloud-test.example.com" && reversedMerged[0].prodUrl == "https://cloud.example.com",
          "生产在前时也能合并成双环境并保留原分组")

    // 不同分组的同名系统禁止误合并
    let crossGroup = LinkImporter.mergeEnvironmentPairs([
        ImportCandidate(title: "运营（测试）", groupName: "公司甲", url: "https://a-test.example.com"),
        ImportCandidate(title: "运营（生产）", groupName: "公司乙", url: "https://b-prod.example.com"),
    ])
    check(crossGroup.count == 2, "不同分组的同名系统不会误合并")

    // 库里已有单环境地址时，导入包含该地址的双环境条目应标记为补充环境，执行导入后补全缺失的一端
    let prodOnlyId = try store.saveLink(QuickLinkDraft(title: "仅生产规范化", groupName: "业务系统", url: "", prodUrl: "https://only-prod.example.com", projectIds: [project.id]))
    let afterProdOnly = try store.links().first { $0.id == prodOnlyId }
    check(afterProdOnly?.url == "https://only-prod.example.com" && afterProdOnly?.prodUrl.isEmpty == true && afterProdOnly?.projectIds == [project.id],
          "仅填生产地址自动规范化到主地址并保存项目关联")
    let dupDual = LinkImporter.markDuplicates([
        ImportCandidate(title: "仅生产规范化", groupName: "业务系统", url: "https://only-prod-test.example.com", prodUrl: "https://only-prod.example.com")
    ], existing: try store.links())
    check(dupDual.first?.isSupplement == true && dupDual.first?.selected == true, "双环境仅一端存在时标记为补充环境")
    var other = dupDual[0]
    other.groupName = "另一家公司"
    var conflict = LinkImporter.markDuplicates([other], existing: try store.links())[0]
    check(!conflict.selected && conflict.conflictTarget?.id == prodOnlyId, "跨分组补充环境必须单独确认")
    conflict.selected = true
    expectError("重新预览") { _ = try store.importLinks([conflict]) }
    let otherPreview = LinkImporter.markDuplicates([ImportCandidate(title: "另一个系统", groupName: "业务系统", url: other.url, prodUrl: other.prodUrl)], existing: try store.links())
    check(!otherPreview[0].selected, "同分组不同系统不自动补充")
    let suppCount = try store.importLinks(dupDual)
    let afterSupp = try store.links().first { $0.id == prodOnlyId }
    check(suppCount == 1 && afterSupp?.isDualEnv == true && afterSupp?.url == "https://only-prod-test.example.com" && afterSupp?.prodUrl == "https://only-prod.example.com",
          "补充环境导入后原单地址升级为双环境且保持测试/生产槽位正确")
    try store.deleteLink(prodOnlyId)

    let confirmId = try store.saveLink(QuickLinkDraft(title: "系统乙", groupName: "乙", url: "https://shared.example"))
    let incoming = ImportCandidate(title: "系统甲", groupName: "甲", url: "https://shared.example", prodUrl: "https://prod.example")
    var explicit = LinkImporter.markDuplicates([incoming], existing: try store.links())[0]
    explicit.selected = true
    explicit.confirmedTarget = explicit.conflictTarget
    let confirmedCount = try store.importLinks([explicit])
    let confirmed = try store.links().first { $0.id == confirmId }
    check(confirmedCount == 1 && confirmed?.title == "系统乙" && confirmed?.groupName == "乙" && confirmed?.prodUrl == incoming.prodUrl,
          "单独确认补充环境后保留原名称和分组")
    try store.deleteLink(confirmId)

    // 同分组存在多个同名测试（2 测 + 1 产）有歧义时禁止自动配对
    let ambiguousMerged = LinkImporter.mergeEnvironmentPairs([
        ImportCandidate(title: "运营（测试）", groupName: "业务系统", url: "https://ops-test-a.example.com"),
        ImportCandidate(title: "运营（测试）", groupName: "业务系统", url: "https://ops-test-b.example.com"),
        ImportCandidate(title: "运营（生产）", groupName: "业务系统", url: "https://ops-prod.example.com"),
    ])
    check(ambiguousMerged.count == 3, "同分组多条同名测试有歧义时不误合并")

    // blockedURLs 可阻止用户勾选/分组不一致的条目被强行合并
    let blockedMerged = LinkImporter.mergeEnvironmentPairs([
        ImportCandidate(title: "系统X（测试）", groupName: "业务系统", url: "https://x-test.example.com"),
        ImportCandidate(title: "系统X（生产）", groupName: "业务系统", url: "https://x-prod.example.com"),
    ], blockedURLs: ["https://x-test.example.com", "https://x-prod.example.com"])
    check(blockedMerged.count == 2, "冲突条目的 blockedURLs 阻止自动合并")

    let asymmetric = QuickLink(row: ["title": .text("Portal"), "url": .text("https://uat.example"), "prod_url": .text("https://portal.example")])
    check(asymmetric.preferredURL(forSearch: "Portal 测试") == asymmetric.url, "测试指令优先于名称命中的生产域名")
    check(asymmetric.preferredURL(forSearch: "Portal") == nil && asymmetric.preferredURL(forSearch: "Portal 生产 测试") == nil, "名称和冲突指令均不自动打开")
    check(asymmetric.preferredURL(forSearch: "Portal prod") == asymmetric.prodUrl, "显式生产关键词")
    let encoded = LinkImporter.parseBookmarksHTML(#"<A HREF="https://example.com">Lovart: World&#x27;s &#128640;</A>"#)
    check(encoded.first?.title == "Lovart: World's 🚀", "书签解码十六进制和十进制字符")
    check(QuickLink(row: ["title": .text("World&#X27;s &#xD800;")]).title == "World's &#xD800;", "兼容旧标题并保留无效字符实体")

    // 搜索过滤与回车环境匹配规则一致性
    let dualId = try store.saveLink(QuickLinkDraft(title: "云控制台", groupName: "业务系统", url: "https://cloud-test.example.com", prodUrl: "https://cloud-prod.example.com"))
    if let dualItem = try store.links().first(where: { $0.id == dualId }) {
        check(dualItem.matches("云控制台 生产") && dualItem.matches("生产") && dualItem.matches("云控制台 测试") && dualItem.matches("cloud prod"),
              "环境关键词与分词能正确命中双环境卡片")
        check(dualItem.preferredURL(forSearch: "云控制台 生产") == "https://cloud-prod.example.com", "搜「云控制台 生产」回车直达生产")
        check(dualItem.preferredURL(forSearch: "云控制台 测试") == "https://cloud-test.example.com", "搜「云控制台 测试」回车直达测试")
        check(dualItem.preferredURL(forSearch: "cloud-prod") == "https://cloud-prod.example.com", "搜生产域名返回生产地址")
        check(dualItem.preferredURL(forSearch: "cloud-test") == "https://cloud-test.example.com", "搜测试域名返回测试地址")
        check(dualItem.preferredURL(forSearch: "生产") == "https://cloud-prod.example.com", "搜生产关键词返回生产地址")
        check(dualItem.preferredURL(forSearch: "云控制台") == nil, "双环境仅模糊命中标题时不盲开测试")
    }
    try store.deleteLink(dualId)

    let tiles = ["a", "b", "c", "d"].map { id in
        QuickLink(row: ["id": .text(id), "group_name": .text(id == "d" ? "工具" : "仓库")])
    }
    let afterB = LinkPlacement(group: "仓库", anchor: "b", after: true)
    check(afterB.moving("a", in: tiles)?.map(\.id) == ["b", "a", "c", "d"], "小图标右移插入目标后侧")
    check(LinkPlacement(group: "仓库", anchor: "a", after: false).moving("c", in: tiles)?.map(\.id) == ["c", "a", "b", "d"], "左移插入目标前侧")
    check(afterB.moving("b", in: tiles) == nil && afterB.moving("c", in: tiles) == nil, "原位及无变化时不写库")
    let moved = afterB.moving("d", in: tiles)
    check(moved?[2].id == "d" && moved?[2].groupName == "仓库" && tiles[3].groupName == "工具", "小图标跨组插入且不污染原始顺序")
    check(LinkPlacement(group: "工具", anchor: nil, after: true).moving("a", in: tiles)?.last?.id == "a", "拖至组末尾")
    check(LinkPlacement(group: "工具", anchor: "a", after: false).moving("b", in: tiles) == nil, "过期落点不移动")

    // 拖拽排序持久化：同组调序 + 跨组移动
    let allBeforeOrder = try store.links()
    let reordered = allBeforeOrder.reversed().enumerated().map { idx, item in
        (id: item.id, groupName: idx == 0 ? "业务系统" : item.groupName)
    }
    try store.saveLinkOrder(reordered)
    let allAfterOrder = try store.links()
    check(allAfterOrder.first?.id == reordered.first?.id && allAfterOrder.first?.groupName == "业务系统", "拖拽排序与跨组移动持久化")

    try store.deleteLink(savedId)
    let linksAfterDelete = try store.links()
    check(!linksAfterDelete.contains { $0.id == savedId }, "删除网址生效")
}

// 助手只做预览，用户确认后才写数据库。
do {
    let nav = try Store(directory: root + "/nav-agent")
    let group = nav.linkGroups()[0]
    let first = try nav.saveLink(.init(title: "甲", groupName: group, url: "https://first.invalid/private?key=hidden", note: "私有备注", pinned: true))
    let second = try nav.saveLink(.init(title: "乙", groupName: group, url: "https://second.invalid"))
    let context = ToolContext(store: nav, projects: [], author: "")
    let catalog = try NavigationTools.list.run(context, ToolArgs("{}"))
    check(catalog.text.contains(first) && !catalog.text.contains("first.invalid") && !catalog.text.contains("私有备注"), "助手排布不泄露已有地址和备注")
    func proposal(_ obj: [String: Any]) throws -> NavigationChange {
        let json = try JSONSerialization.data(withJSONObject: obj)
        return try NavigationChange.prepare(ToolArgs(String(decoding: json, as: UTF8.self)), store: nav)
    }
    let add = try proposal(["action":"add","title":"丙","url":"third.invalid","anchor_id":first,"position":"after"])
    let before = try nav.links()
    check(before.count == 2, "助手拟定新增不直接落库")
    try add.apply(to: nav)
    let after = try nav.links()
    check(after.map(\.title) == ["甲","丙","乙"], "AI 新增插入到指定入口之后")
    expectError("已存在") { try add.apply(to: nav) }
    let move = try proposal(["action":"move","id":second,"anchor_id":first,"position":"before"])
    try move.apply(to: nav)
    let moved = try nav.links()
    check(moved.map(\.title) == ["乙","甲","丙"], "指定图标前移")
    let remove = try proposal(["action":"delete","id":first])
    try proposal(["action":"edit","id":first,"title":"甲改"]).apply(to: nav)
    let edited = try nav.links()
    check(edited[1].title == "甲改" && edited[1].pinned && edited[1].note == "私有备注" && edited[1].url == before[0].url, "修改保留地址、备注、置顶和位置")
    expectError("已变化") { try remove.apply(to: nav) }
    try proposal(["action":"delete","id":first]).apply(to: nav)
    let deleted = try nav.links()
    check(deleted.map(\.title) == ["乙","丙"], "确认后只删除指定网址")
    expectError("有效") { _ = try proposal(["action":"add","title":"错误","url":"file:///tmp"]) }
    expectError("同类型") { _ = try proposal(["action":"add","title":"双环境","url":"a.invalid","prod_url":"b.invalid","anchor_id":second]) }
    let hint = NavigationTools.Suggestion(title:"丁", group:group, position:"before", anchor_id:second)
    let position = try hint.placement(links: deleted, groups: nav.linkGroups(), dual: false)
    try nav.saveLink(.init(title:"丁",groupName:group,url:"d.invalid"), placement:position)
    let final = try nav.links()
    check(final.map(\.title) == ["丁","乙","丙"], "手动新增与 AI 建议共用位置规则")
    expectError("参照") { try nav.saveLink(.init(title:"戊",groupName:group,url:"e.invalid"), placement: .init(group:group,anchor:first,after:true)) }
    let rolledBack = try nav.links()
    check(rolledBack == final, "过期锚点回滚整次新增")
    let gpt = try proposal(["action":"add","title":"GPT","group":group,"website_icon":true])
    check(gpt.draft?.title == "ChatGPT" && gpt.draft?.url == "https://chatgpt.com", "按产品别名补全 ChatGPT 官网")
    try gpt.apply(to: nav)
    let gptID = try nav.links().first { $0.title == "ChatGPT" }!.id
    let brandArgs: [String:Any] = ["action":"add","title":"Claude","position":"before","anchor_id":gptID,"website_icon":true]
    try proposal(brandArgs).apply(to: nav)
    let reuse = try proposal(brandArgs)
    check(reuse.original?.url == "https://claude.ai" && reuse.websiteIcon, "已有 Claude 复用原入口")
    try reuse.apply(to: nav)
    let brandRows = try nav.links()
    check(brandRows.suffix(2).map(\.title) == ["Claude","ChatGPT"] && brandRows.filter { $0.title == "Claude" }.count == 1, "Claude 排在 ChatGPT 前且不重复")
    check(QuickLink.fallbackIconURL(for: "https://abc.example:1234/a?token=private#s")?.absoluteString == "https://icons.bitwarden.net/abc.example/icon.png", "备用服务仅接收域名")
    check(QuickLink.fallbackIconURL(for: "http://127.0.0.1") == nil && QuickLink.fallbackIconURL(for: "https://user:pwd@host.example") == nil, "不向备用服务发送 IP 或账号密码")
    check(!QuickLink(row:["title":.text("前端仓库")]).usesWebsiteIcon && !QuickLink(row:["icon":.text("globe")]).usesWebsiteIcon, "保留业务和指定图标")

    expectError("相同") { _ = try proposal(["action":"edit","id":gptID,"website_icon":true]) }
    expectError("图案") { _ = try proposal(["action":"edit","id":gptID,"icon":"missing"]) }
    expectError("颜色") { _ = try proposal(["action":"edit","id":gptID,"icon":"cart.fill","color":"bad"]) }
    expectError("同时") { _ = try proposal(["action":"edit","id":gptID,"icon":"cart.fill","website_icon":true]) }
    expectError("染色") { _ = try proposal(["action":"edit","id":gptID,"color":"blue"]) }
    let styleArgs = ["action":"edit","id":gptID,"icon":"list.clipboard.fill","color":"blue"]
    let style = try proposal(styleArgs)
    let pending = try nav.links()
    check(pending == brandRows && style.iconPreview?.icon == "list.clipboard.fill" && style.iconPreview?.color == "blue", "图标预览不写入")
    try style.apply(to: nav)
    var expected = brandRows
    expected[expected.count-1].icon = "list.clipboard.fill"
    expected[expected.count-1].color = "blue"
    let styled = try nav.links()
    expected[expected.count-1].updatedAt = styled.last!.updatedAt
    check(styled == expected, "确认只改变图案和颜色")
    let info = try NavigationTools.list.run(context, ToolArgs("{}"))
    check(info.text.contains("list.clipboard.fill") && info.text.contains("blue") && !info.text.contains("chatgpt.com"), "助手能读取图案和颜色")
    expectError("相同") { _ = try proposal(styleArgs) }
    let tint = try proposal(["action":"edit","id":gptID,"color":"amber"])
    check(tint.iconPreview?.icon == "list.clipboard.fill" && tint.iconPreview?.color == "amber", "仅修改颜色保留图案")
    try tint.apply(to: nav)
    expectError("已变化") { try style.apply(to: nav) }

    let report = QuickLink(row: ["title":.text("报工系统"), "color":.text("plum")])
    check(!report.usesWebsiteIcon && report.colorToken == .plum, "报工系统保留业务图标和原配色")
    check(QuickLink(row:["title":.text("OMS")]).usesWebsiteIcon, "其他入口仍能显示网站图标")
    let reportID = try nav.saveLink(.init(title:"报工系统", groupName:group, url:"report.invalid"))
    expectError("业务图标") { _ = try proposal(["action":"edit","id":reportID,"website_icon":true]) }
    let manual = try proposal(["action":"edit","id":reportID,"icon":"doc.text.fill","color":"blue"])
    check(manual.iconPreview?.icon == "doc.text.fill", "手选图案可以覆盖报工默认图标")

    let destination = "测试目标组"
    try nav.saveLinkGroups(nav.linkGroups() + [destination])
    let batch = Array(try nav.links().prefix(2))
    try nav.moveLinks(batch, to: destination)
    let relocated = try nav.links().filter { $0.groupName == destination }
    check(relocated.map(\.id) == batch.map(\.id) && relocated.map(\.url) == batch.map(\.url), "批量换组保留顺序和网址")
    expectError("已变化") { try nav.deleteLinks([relocated[0], batch[1]]) }
    let unchanged = try nav.links()
    check(unchanged.suffix(2).map(\.id) == batch.map(\.id), "删除遇到过期条目全部回滚")
    expectError("已不存在") { try nav.moveLinks(relocated, to: "无此分组") }
    try nav.deleteLinks(relocated)
    let remaining = try nav.links()
    check(remaining == Array(unchanged.dropLast(2)), "批量删除仅影响选中项")

}

// 助手通用回复格式，不依赖模型或真实项目。
do {
    let parse = { (text: String) in ReplyBlocks.parse(text) }
    check(parse("简单回答。") == [.paragraph("简单回答。")], "短消息保留自然段")
    check(parse("### 标题\n1. 处理\n  - 核对\n> 注意") == [.heading("标题", level: 3), .numbered("1.", "处理", depth: 0), .bullet("核对", depth: 1), .quote("注意")], "标题、步骤、嵌套要点及引用")
    check(parse("3.14 是近似值") == [.paragraph("3.14 是近似值")], "小数不拆成编号")
    check(parse("| 名称 | 命令 |\n| :--- | ---: |\n| 查看 | `a|b` |") == [.table([["名称","命令"],["查看","`a|b`"]])], "表格中的代码竖线不分列")
    check(parse("甲 | 乙\n--- | ---\n1 | 2\n继续") == [.table([["甲","乙"],["1","2"]]),.paragraph("继续")], "无外框表格之后可继续正文")
    check(parse("```js\r\n  x = 1\r\n```") == [.code("  x = 1", language:"js")], "保留代码缩进并兼容 CRLF")
    check(parse("```\n### 标题\n:::details 注释") == [.code("### 标题\n:::details 注释", language:"")], "流式代码不解释内部标记")
    check(parse(":::details 依据\n- 数据\n:::\n结果") == [.details("依据",[.bullet("数据",depth:0)]),.paragraph("结果")], "可折叠的补充材料")
    check(parse(":::details 依据\n未完") == [.heading("依据",level:3),.paragraph("未完")], "未闭合详情不吞内容")
    check(parse("### [登录修复](requirement:a123)") == [.requirement("登录修复",id:"a123")], "需求引用匹配标题和编号")
    check(parse("```\n### [登录修复](requirement:a123)\n```") == [.code("### [登录修复](requirement:a123)",language:"")], "代码示例不产生操作入口")
}

print(failures == 0 ? "全部通过：\(passed) 项" : "失败 \(failures) 项，通过 \(passed) 项")
exit(failures == 0 ? 0 : 1)
