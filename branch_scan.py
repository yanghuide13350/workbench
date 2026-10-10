"""Cached Git branch facts and their presentation classifications."""
from __future__ import annotations
import hashlib
import json
import sqlite3
import threading
from pathlib import Path
from datetime import date, datetime


_scan_state_guard = threading.Lock()
_scan_locks: dict[int, threading.Lock] = {}


def scan_lock(project_id: int) -> threading.Lock:
    with _scan_state_guard:
        return _scan_locks.setdefault(project_id, threading.Lock())


def invalidate_scan_cache(app, project_id: int) -> None:
    with scan_lock(project_id):
        with app.connect() as db:
            db.execute("DELETE FROM branch_scan_cache WHERE project_id=?", (project_id,))


def repo_refs_fingerprint(repo: Path, version: int) -> str | None:
    """`.git` 里引用相关文件的状态指纹：任何分支被新建、删除或移动都会变。

    只做 stat，不起 git 进程。`.git` 不是目录（worktree、submodule）时返回 None，此时候选缓存只按 TTL 判断。
    """
    git_dir = repo / ".git"
    if not git_dir.is_dir():
        return None
    entries = []
    for relative in ("HEAD", "packed-refs", "FETCH_HEAD"):
        target = git_dir / relative
        try:
            stat = target.stat()
        except OSError:
            continue
        entries.append(f"{relative}:{stat.st_mtime_ns}:{stat.st_size}")
    for relative in ("refs", "worktrees"):
        root = git_dir / relative
        if not root.is_dir():
            continue
        for path in sorted(root.rglob("*")):
            try:
                stat = path.stat()
            except OSError:
                continue                      # 扫描期间正好被删除：指纹自然与上次不同
            if path.is_file():
                entries.append(f"{path.relative_to(git_dir)}:{stat.st_mtime_ns}:{stat.st_size}")
    return hashlib.sha1((str(version) + "\n" + "\n".join(entries)).encode()).hexdigest()


def cached_branch_facts(app, project: sqlite3.Row, force: bool = False) -> tuple[list[dict], str]:
    """Git 读取结果按项目缓存：引用没变且未过 TTL 才复用，force=True 忽略缓存。备注不参与缓存，始终现算。"""
    project_id = project["id"]
    with scan_lock(project_id):
        fingerprint = app.repo_refs_fingerprint(Path(project["path"]))
        configuration = [str(project[key]) for key in ('path', 'dev_branch', 'test_branch', 'prod_branch')]
        marker = hashlib.sha1(json.dumps([app.SCAN_CACHE_VERSION, configuration, fingerprint]).encode()).hexdigest()
        if not force:
            with app.connect() as db:
                row = db.execute("SELECT payload, scanned_at, marker FROM branch_scan_cache WHERE project_id=?", (project_id,)).fetchone()
            if row:
                try:
                    age = (datetime.now().astimezone() - datetime.fromisoformat(row["scanned_at"])).total_seconds()
                    facts = json.loads(row["payload"])
                except (ValueError, json.JSONDecodeError):
                    pass
                else:
                    if 0 <= age < app.SCAN_TTL_SECONDS and all("missing_baselines" in fact for fact in facts) and marker == row["marker"]:
                        return facts, row["scanned_at"]
        facts = app.collect_branch_facts(project)
        scanned_at = app.now()
        with app.connect() as db:
            db.execute(
                "INSERT INTO branch_scan_cache (project_id,payload,scanned_at,marker) VALUES (?,?,?,?)"
                " ON CONFLICT(project_id) DO UPDATE SET payload=excluded.payload, scanned_at=excluded.scanned_at, marker=excluded.marker",
                (project_id, json.dumps(facts, ensure_ascii=False), scanned_at, marker),
            )
        return facts, scanned_at


def collect_branch_facts(app, project: sqlite3.Row) -> list[dict]:
    """本项目全部分支的 Git 事实；主线归属用 --merged 批量判断，不再逐分支启动 git 进程。"""
    repo = app.checked_repo(project["path"])
    fmt = "%(refname)%00%(objectname)%00%(committerdate:iso8601)%00%(subject)"
    lines = app.git(repo, "for-each-ref", f"--format={fmt}", "refs/heads", "refs/remotes/origin").splitlines()
    refs: dict[str, dict] = {}
    branches: dict[str, dict] = {}
    checked_out = {
        line.removeprefix("branch refs/heads/")
        for line in app.git(repo, "worktree", "list", "--porcelain").splitlines()
        if line.startswith("branch refs/heads/")
    }
    for line in lines:
        parts = line.split("\x00", 3)
        if len(parts) != 4:
            continue
        ref, oid, modified, subject = parts
        if ref == "refs/remotes/origin/HEAD":
            continue
        if ref.startswith("refs/heads/"):
            name, location = ref.removeprefix("refs/heads/"), "local"
        elif ref.startswith("refs/remotes/origin/"):
            name, location = ref.removeprefix("refs/remotes/origin/"), "remote"
        else:
            continue
        entry = {"oid": oid, "modified": modified, "subject": subject}
        refs[ref] = entry
        branches.setdefault(name, {"name": name, "local": None, "remote": None})[location] = entry

    def baseline_ref(name: str) -> str | None:
        for prefix in ("refs/remotes/origin/", "refs/heads/"):
            if f"{prefix}{name}" in refs:
                return f"{prefix}{name}"
        return None

    # --merged=<主线> 一次列出「tip 已在该主线里」的全部引用，等价于逐分支 merge-base --is-ancestor
    contained: dict[str, set[str] | None] = {}
    for role, key in (("dev", "dev_branch"), ("test", "test_branch"), ("prod", "prod_branch")):
        ref = baseline_ref(project[key]) if role != "prod" else None
        contained[role] = set(app.git(repo, "for-each-ref", f"--merged={ref}", "--format=%(refname)", "refs/heads", "refs/remotes/origin").splitlines()) if ref else None

    facts = []
    for name, branch in branches.items():
        latest = branch["remote"] or branch["local"]
        oid = latest["oid"]
        if branch["local"] and branch["remote"]:
            local_oid, remote_oid = branch["local"]["oid"], branch["remote"]["oid"]
            if local_oid == remote_oid:
                sync_status = "本地与远端引用一致"
            elif app.is_ancestor(repo, local_oid, remote_oid):
                sync_status = "本地落后于远端引用"
            elif app.is_ancestor(repo, remote_oid, local_oid):
                sync_status = "本地领先于远端引用"
            else:
                sync_status = "本地与远端引用已分叉"
        elif branch["local"]:
            sync_status = "仅本地存在"
        else:
            sync_status = "仅有远端引用"
        picked = f"refs/remotes/origin/{name}" if branch["remote"] else f"refs/heads/{name}"
        in_dev = picked in contained["dev"] if contained["dev"] is not None else None
        in_test = picked in contained["test"] if contained["test"] is not None else None
        in_prod = picked in contained["prod"] if contained["prod"] is not None else None
        local_ref = f"refs/heads/{name}"
        local_in_test = local_ref in contained["test"] if contained["test"] is not None and branch["local"] else None
        local_in_prod = local_ref in contained["prod"] if contained["prod"] is not None and branch["local"] else None
        try:
            committed = datetime.strptime(latest["modified"], "%Y-%m-%d %H:%M:%S %z").date()
            days_idle = max(0, (date.today() - committed).days)
        except ValueError:
            days_idle = None
        facts.append({
            **branch,
            "sha": oid[:8],
            "modified": latest["modified"],
            "subject": latest["subject"],
            "days_idle": days_idle,
            "sync_status": sync_status,
            "in_dev": in_dev,
            "in_test": in_test,
            "in_prod": in_prod,
            "local_safe_to_delete": not branch["local"] or local_in_test is True or local_in_prod is True,
            "missing_baselines": [role for role, values in contained.items() if values is None],
            "checked_out": name in checked_out,
        })
    return facts


def scan_project(app, project: sqlite3.Row, notes: dict[str, dict], force: bool = False) -> dict:
    """在缓存的分支事实上叠加最新备注与人工判断，得到界面用的完整分支清单。"""
    facts, scanned_at = app.cached_branch_facts(project, force)
    baselines = {project["dev_branch"], project["test_branch"], project["prod_branch"]}
    results = []
    import project_workflow
    workflow_facts = project_workflow.snapshot(app, project)
    for fact in facts:
        name = fact["name"]
        if name == project["dev_branch"]:
            stage, evidence = "开发主线", "按项目配置识别"
        elif name == project["test_branch"]:
            stage, evidence = "测试主线", "按项目配置识别"
        elif name == project["prod_branch"]:
            stage, evidence = "生产主线", "按项目配置识别；不代表已部署成功"
        elif fact["in_prod"] and fact["in_test"]:
            stage, evidence = "提交已在测试及生产分支", "Git 提交祖先关系；测试结论与部署仍需另行确认"
        elif fact["in_prod"]:
            stage, evidence = "提交已在生产分支", "Git 提交祖先关系；部署仍需另行确认"
        elif fact["in_test"]:
            stage, evidence = "提交已在测试分支", "Git 提交祖先关系；不代表测试通过或已上线"
        elif fact["in_dev"]:
            stage, evidence = "提交已在开发分支", "Git 提交祖先关系；尚未确认进入测试"
        else:
            stage, evidence = "待确认", "未从当前提交关系确认进入主线；squash/cherry-pick 可能无法识别"
        if fact.get("missing_baselines"):
            labels = {"dev": "开发", "test": "测试", "prod": "生产"}
            missing = "、".join(labels[role] for role in fact["missing_baselines"])
            evidence += f"；{missing}主线缺失，相关状态无法判断，请检查项目设置"
            if not any(fact[key] for key in ("in_dev", "in_test", "in_prod")) and name not in baselines:
                stage = "主线缺失，待确认"
        is_release_archive = name.startswith(f"{project['prod_branch']}_") or name.startswith("release/")
        note = notes.get(name, {})
        if name in baselines:
            attention = "主线分支"
        elif note.get("keep_reason") or note.get("work_stage") in {"开发中", "测试中", "待发布", "保留"}:
            attention = "人工保留"
        elif fact["checked_out"]:
            attention = "正在使用"
        elif is_release_archive:
            attention = "发布留档"
        elif fact["in_test"] or fact["in_prod"]:
            attention = "核对清理"
        elif fact["days_idle"] is not None and fact["days_idle"] >= 60:
            attention = "长期未更新"
        elif fact["in_dev"]:
            attention = "等待测试"
        else:
            attention = "核对用途"
        result = {**fact, "stage": stage, "evidence": evidence, "attention": attention, "is_baseline": name in baselines, "note": note}
        if workflow_facts:
            result.update(project_workflow.state(app, project, name, workflow_facts))
            result['evidence'] = result.get('stage_reason', evidence)
            result['is_baseline'] = result['is_baseline'] or name == dict(project).get('base_branch')
        results.append(result)
    priority = {"开发": 0, "测试": 1, "生产": 2, "核对清理": 0, "等待测试": 1, "长期未更新": 2, "核对用途": 3, "正在使用": 4, "人工保留": 5, "发布留档": 6, "主线分支": 7}
    results.sort(key=lambda b: (priority.get(b["attention"], 8), -(b["days_idle"] or 0), b["name"]))
    return {"branches": results, "scanned_at": scanned_at, "remote_hint": "远端信息来自本机已有的 origin/* 引用；不会自动 fetch，可能不是服务器最新状态。"}
