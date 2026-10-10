import os
import subprocess
import tempfile
import threading
import unittest
import json
from datetime import datetime, timezone, timedelta
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest import mock
from urllib.request import Request, urlopen

import app


def run(repo, *args):
    env = os.environ.copy()
    env.update({"GIT_AUTHOR_NAME": "Tester", "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_NAME": "Tester", "GIT_COMMITTER_EMAIL": "test@example.invalid"})
    subprocess.run(["git", "-C", str(repo), *args], env=env, check=True, capture_output=True)


def scan_branches(project, notes=None):
    """测试里总是强制重扫，避开扫描缓存；缓存行为由 test_scan_cache_* 覆盖。"""
    return app.scan_project(project, notes or {}, force=True)["branches"]


class ScanTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.original_db = app.DB_PATH
        app.DB_PATH = Path(self.temp.name) / "workbench.sqlite3"
        self.repo = Path(self.temp.name) / "repo"
        self.repo.mkdir()
        run(self.repo, "init", "-q", "-b", "master")
        run(self.repo, "commit", "--allow-empty", "-qm", "initial")
        run(self.repo, "branch", "dev")
        run(self.repo, "branch", "test")
        run(self.repo, "switch", "-q", "dev")
        run(self.repo, "switch", "-qc", "feature/report")
        run(self.repo, "commit", "--allow-empty", "-qm", "report feature")
        self.project = {"id": 1, "name": "Example", "path": str(self.repo), "dev_branch": "dev", "test_branch": "test", "prod_branch": "master"}
        app.init_db()
        with app.connect() as db:
            db.execute("DELETE FROM projects")
            db.execute("INSERT INTO projects (id,name,path,created_at) VALUES (1,'Example',?,?)", (str(self.repo), app.now()))

    def tearDown(self):
        app.DB_PATH = self.original_db
        self.temp.cleanup()

    def test_branch_starts_unconfirmed_then_reaches_dev(self):
        first = {b["name"]: b for b in scan_branches(self.project)}
        self.assertEqual(first["feature/report"]["stage"], "开发中")
        self.assertIsInstance(first["feature/report"]["days_idle"], int)
        run(self.repo, "switch", "-q", "dev")
        run(self.repo, "merge", "--ff-only", "-q", "feature/report")
        second = {b["name"]: b for b in scan_branches(self.project)}
        self.assertEqual(second["feature/report"]["stage"], "测试中")
        self.assertEqual(second["feature/report"]["attention"], "等待测试")

    def test_repo_root_must_be_selected(self):
        child = self.repo / "src"
        child.mkdir()
        with self.assertRaises(app.UserError):
            app.checked_repo(str(child))

    def test_cleanup_respects_checked_out_and_manual_retention(self):
        run(self.repo, "switch", "-q", "test")
        run(self.repo, "merge", "--ff-only", "-q", "feature/report")
        run(self.repo, "switch", "-q", "feature/report")
        branch = next(b for b in scan_branches(self.project) if b["name"] == "feature/report")
        self.assertEqual(branch["attention"], "正在使用")
        note = {"feature/report": {"keep_reason": "待回归", "work_stage": ""}}
        branch = next(b for b in scan_branches(self.project, note) if b["name"] == "feature/report")
        self.assertEqual(branch["attention"], "人工保留")
        run(self.repo, "switch", "-q", "master")
        branch = next(b for b in scan_branches(self.project) if b["name"] == "feature/report")
        self.assertEqual(branch["attention"], "核对清理")

    def test_scan_cache_reuses_result_while_refs_are_unchanged(self):
        app.scan_project(self.project, {})  # 冷启动：写缓存
        with mock.patch.object(app, "collect_branch_facts", wraps=app.collect_branch_facts) as spy:
            reused = app.scan_project(self.project, {})
            self.assertEqual(spy.call_count, 0)  # 引用没动，直接复用，不再起 git
            self.assertIn("dev", {b["name"] for b in reused["branches"]})
            app.scan_project(self.project, {}, force=True)
            self.assertEqual(spy.call_count, 1)  # force 忽略缓存

    def test_scan_cache_notices_ref_changes_without_force(self):
        app.scan_project(self.project, {})
        run(self.repo, "branch", "cache-probe")
        self.assertIn("cache-probe", {b["name"] for b in app.scan_project(self.project, {})["branches"]})
        run(self.repo, "branch", "-D", "cache-probe")
        self.assertNotIn("cache-probe", {b["name"] for b in app.scan_project(self.project, {})["branches"]})

    def test_scan_cache_expires_with_ttl_and_can_be_invalidated(self):
        app.scan_project(self.project, {})
        original_ttl = app.SCAN_TTL_SECONDS
        app.SCAN_TTL_SECONDS = 0
        try:
            with mock.patch.object(app, "collect_branch_facts", wraps=app.collect_branch_facts) as spy:
                app.scan_project(self.project, {})
            self.assertEqual(spy.call_count, 1)  # TTL 到期，即使引用没变也要重扫
        finally:
            app.SCAN_TTL_SECONDS = original_ttl
        app.invalidate_scan_cache(self.project["id"])
        run(self.repo, "branch", "invalidated-probe")
        self.assertIn("invalidated-probe", {b["name"] for b in app.scan_project(self.project, {})["branches"]})

    def test_scan_cache_tracks_baseline_configuration_even_without_invalidation(self):
        app.scan_project(self.project, {})
        changed = dict(self.project)
        changed['test_branch'] = 'missing-test-baseline'
        with mock.patch.object(app, "collect_branch_facts", wraps=app.collect_branch_facts) as spy:
            result = app.scan_project(changed, {})
        self.assertEqual(spy.call_count, 1)
        self.assertTrue(all(branch['in_test'] is None for branch in result['branches']))

    def test_refs_fingerprint_returns_none_without_git_dir(self):
        plain = Path(self.temp.name) / "not-a-repo"
        plain.mkdir()
        self.assertIsNone(app.repo_refs_fingerprint(plain))

    def test_scan_cache_still_applies_fresh_notes(self):
        app.scan_project(self.project, {})  # 先缓存住这份 Git 事实
        note = {"feature/report": {"keep_reason": "待回归"}}
        branch = next(b for b in app.scan_project(self.project, note)["branches"] if b["name"] == "feature/report")
        self.assertEqual(branch["attention"], "人工保留")

    def test_delete_cleanup_branch_local_and_protect_changed_preview(self):
        run(self.repo, "switch", "-q", "test")
        run(self.repo, "merge", "--ff-only", "-q", "feature/report")
        run(self.repo, "switch", "-q", "master")
        branch = next(b for b in scan_branches(self.project) if b["name"] == "feature/report")
        with self.assertRaises(app.UserError):
            app.delete_cleanup_branch(self.project, {}, branch["name"], "local", "0" * 40, None)
        result = app.delete_cleanup_branch(self.project, {}, branch["name"], "local", branch["local"]["oid"], None)
        self.assertTrue(result["local_deleted"])
        self.assertFalse(result["remote_deleted"])
        self.assertEqual(app.git(self.repo, "rev-parse", result["recovery_ref"]).strip(), branch["local"]["oid"])
        self.assertFalse(any(item["name"] == branch["name"] for item in scan_branches(self.project)))

    def test_delete_cleanup_branch_remote_with_lease(self):
        bare = Path(self.temp.name) / "origin.git"
        bare.mkdir()
        run(bare, "init", "--bare", "-q")
        run(self.repo, "remote", "add", "origin", str(bare))
        run(self.repo, "push", "-q", "origin", "feature/report")
        run(self.repo, "switch", "-q", "test")
        run(self.repo, "merge", "--ff-only", "-q", "feature/report")
        run(self.repo, "switch", "-q", "master")
        branch = next(b for b in scan_branches(self.project) if b["name"] == "feature/report")
        result = app.delete_cleanup_branch(self.project, {}, branch["name"], "all", branch["local"]["oid"], branch["remote"]["oid"])
        self.assertTrue(result["local_deleted"])
        self.assertTrue(result["remote_deleted"])
        self.assertEqual(app.git(self.repo, "rev-parse", result["recovery_ref"]).strip(), branch["local"]["oid"])
        self.assertEqual(app.git(bare, "for-each-ref", "--format=%(refname)", "refs/heads/feature/report"), "")
        self.assertFalse(any(item["name"] == branch["name"] for item in scan_branches(self.project)))

    def test_delete_cleanup_branch_keeps_both_diverged_tips(self):
        bare = Path(self.temp.name) / "origin.git"
        bare.mkdir()
        run(bare, "init", "--bare", "-q")
        run(self.repo, "remote", "add", "origin", str(bare))
        run(self.repo, "push", "-q", "origin", "feature/report")
        run(self.repo, "commit", "--allow-empty", "-qm", "local followup")
        run(self.repo, "switch", "-q", "test")
        run(self.repo, "merge", "--ff-only", "-q", "feature/report")
        run(self.repo, "switch", "-q", "master")
        branch = next(b for b in scan_branches(self.project) if b["name"] == "feature/report")
        self.assertNotEqual(branch["local"]["oid"], branch["remote"]["oid"])
        result = app.delete_cleanup_branch(self.project, {}, branch["name"], "all", branch["local"]["oid"], branch["remote"]["oid"])
        self.assertEqual(app.git(self.repo, "rev-parse", result["recovery_ref"]).strip(), branch["local"]["oid"])
        self.assertEqual(app.git(self.repo, "rev-parse", result["remote_recovery_ref"]).strip(), branch["remote"]["oid"])

    def test_delete_cleanup_branch_rejects_changed_server_tip(self):
        bare = Path(self.temp.name) / "origin.git"
        bare.mkdir()
        run(bare, "init", "--bare", "-q")
        run(self.repo, "remote", "add", "origin", str(bare))
        run(self.repo, "push", "-q", "origin", "feature/report")
        run(self.repo, "switch", "-q", "test")
        run(self.repo, "merge", "--ff-only", "-q", "feature/report")
        run(self.repo, "switch", "-q", "master")
        branch = next(b for b in scan_branches(self.project) if b["name"] == "feature/report")
        run(bare, "update-ref", "refs/heads/feature/report", app.git(self.repo, "rev-parse", "master").strip())
        with self.assertRaises(app.UserError):
            app.delete_cleanup_branch(self.project, {}, branch["name"], "all", branch["local"]["oid"], branch["remote"]["oid"])
        self.assertEqual(app.git(self.repo, "rev-parse", "refs/heads/feature/report").strip(), branch["local"]["oid"])

    def test_missing_baseline_is_unknown(self):
        project = {**self.project, "dev_branch": "missing"}
        branch = next(b for b in scan_branches(project) if b["name"] == "feature/report")
        self.assertIsNone(branch["in_dev"])
        self.assertIn("测试分支 missing缺失", branch["evidence"])

    def test_delete_rejects_unmerged_local_tip(self):
        old = app.git(self.repo, "rev-parse", "HEAD").strip()
        run(self.repo, "update-ref", "refs/remotes/origin/feature/report", old)
        run(self.repo, "update-ref", "refs/heads/test", old)
        run(self.repo, "commit", "--allow-empty", "-qm", "unmerged local work")
        run(self.repo, "switch", "-q", "master")
        branch = next(b for b in scan_branches(self.project) if b["name"] == "feature/report")
        self.assertFalse(branch["local_safe_to_delete"])
        with self.assertRaisesRegex(app.UserError, "本地分支包含"):
            app.delete_cleanup_branch(self.project, {}, branch["name"], "local", branch["local"]["oid"], old)
        self.assertEqual(app.git(self.repo, "rev-parse", "feature/report").strip(), branch["local"]["oid"])

    def test_atomic_delete_rejects_tip_change_at_execution(self):
        run(self.repo, "switch", "-q", "test")
        run(self.repo, "merge", "--ff-only", "-q", "feature/report")
        run(self.repo, "switch", "-q", "master")
        old = app.git(self.repo, "rev-parse", "feature/report").strip()
        run(self.repo, "commit", "--allow-empty", "-qm", "new work")
        new = app.git(self.repo, "rev-parse", "HEAD").strip()
        original = subprocess.run
        def race(args, *a, **kw):
            if "update-ref" in args and "-d" in args:
                original(["git", "-C", str(self.repo), "update-ref", "refs/heads/feature/report", new], check=True, capture_output=True)
            return original(args, *a, **kw)
        with mock.patch.object(app.subprocess, "run", side_effect=race):
            result = app.delete_cleanup_branch(self.project, {}, "feature/report", "local", old, None)
        self.assertFalse(result["local_deleted"])
        self.assertEqual(app.git(self.repo, "rev-parse", "feature/report").strip(), new)
        self.assertFalse((self.repo / ".git" / "HEAD.lock").exists())

    def test_atomic_delete_blocks_concurrent_checkout(self):
        run(self.repo, "switch", "-q", "master")
        old = app.git(self.repo, "rev-parse", "feature/report").strip()
        original = subprocess.run
        attempted = []
        def switch_during_delete(args, *a, **kw):
            if "update-ref" in args and "-d" in args:
                attempted.append(original(["git", "-C", str(self.repo), "switch", "feature/report"], capture_output=True).returncode)
            return original(args, *a, **kw)
        with mock.patch.object(app.subprocess, "run", side_effect=switch_during_delete):
            app.delete_local_ref(self.repo, "feature/report", old)
        self.assertNotEqual(attempted, [0])
        self.assertEqual(len(attempted), 1)
        self.assertFalse((self.repo / ".git" / "HEAD.lock").exists())

    def test_atomic_delete_keeps_existing_git_lock(self):
        run(self.repo, "switch", "-q", "master")
        lock = self.repo / ".git" / "HEAD.lock"
        lock.write_text("owned by another Git process")
        oid = app.git(self.repo, "rev-parse", "feature/report").strip()
        with self.assertRaisesRegex(app.UserError, "正在执行 Git 操作"):
            app.delete_local_ref(self.repo, "feature/report", oid)
        self.assertEqual(lock.read_text(), "owned by another Git process")
        self.assertEqual(app.git(self.repo, "rev-parse", "feature/report").strip(), oid)

    def test_atomic_delete_protects_linked_worktree(self):
        run(self.repo, "switch", "-q", "master")
        linked = Path(self.temp.name) / "linked"
        run(self.repo, "worktree", "add", "-q", str(linked), "feature/report")
        oid = app.git(self.repo, "rev-parse", "feature/report").strip()
        with self.assertRaisesRegex(app.UserError, "正在某个工作区"):
            app.delete_local_ref(self.repo, "feature/report", oid)
        self.assertEqual(app.git(self.repo, "rev-parse", "feature/report").strip(), oid)
        self.assertFalse((self.repo / ".git" / "HEAD.lock").exists())
        self.assertFalse((self.repo / ".git" / "worktrees" / "linked" / "HEAD.lock").exists())

    def test_csv_formula_is_escaped(self):
        self.assertEqual(app.csv_safe("=SUM(1,2)"), "'=SUM(1,2)")

    def test_code_equivalent_uses_author_and_remote_refs_only(self):
        file = self.repo / "code.js"
        for day, lines in (("2026-08-31", 4), ("2026-09-01", 6), ("2026-09-23", 9)):
            file.write_text("\n".join(str(i) for i in range(lines)) + "\n")
            run(self.repo, "add", "code.js")
            if day == "2026-09-23":
                dependency = self.repo / "node_modules" / "vendor.js"
                dependency.parent.mkdir()
                dependency.write_text("dependency\n" * 20)
                run(self.repo, "add", "node_modules/vendor.js")
                tool_script = self.repo / ".agents" / "scripts" / "generated.py"
                tool_script.parent.mkdir(parents=True)
                tool_script.write_text("generated\n" * 10)
                run(self.repo, "add", ".agents/scripts/generated.py")
            env = os.environ.copy()
            env.update({"GIT_AUTHOR_NAME": "杨慧德", "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_NAME": "Tester", "GIT_COMMITTER_EMAIL": "test@example.invalid", "GIT_AUTHOR_DATE": f"{day}T12:00:00+08:00", "GIT_COMMITTER_DATE": f"{day}T12:00:00+08:00"})
            subprocess.run(["git", "-C", str(self.repo), "commit", "-qm", day], env=env, check=True, capture_output=True)
        run(self.repo, "update-ref", "refs/remotes/origin/dev", "HEAD")
        run(self.repo, "update-ref", "refs/remotes/origin/test", "HEAD")
        file.write_text("\n".join(str(i) for i in range(12)) + "\n")
        run(self.repo, "add", "code.js")
        other_env = os.environ.copy()
        other_env.update({"GIT_AUTHOR_NAME": "Tester", "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_NAME": "Tester", "GIT_COMMITTER_EMAIL": "test@example.invalid", "GIT_AUTHOR_DATE": "2026-09-23T13:00:00+08:00", "GIT_COMMITTER_DATE": "2026-09-23T13:00:00+08:00"})
        subprocess.run(["git", "-C", str(self.repo), "commit", "-qm", "another author"], env=other_env, check=True, capture_output=True)
        run(self.repo, "update-ref", "refs/remotes/origin/dev", "HEAD")
        file.write_text("\n".join(str(i) for i in range(15)) + "\n")
        run(self.repo, "add", "code.js")
        env = os.environ.copy()
        env.update({"GIT_AUTHOR_NAME": "杨慧德", "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_NAME": "Tester", "GIT_COMMITTER_EMAIL": "test@example.invalid", "GIT_AUTHOR_DATE": "2026-09-23T14:00:00+08:00", "GIT_COMMITTER_DATE": "2026-09-23T14:00:00+08:00"})
        subprocess.run(["git", "-C", str(self.repo), "commit", "-qm", "not on origin"], env=env, check=True, capture_output=True)
        current = datetime(2026, 9, 24, 12, tzinfo=timezone(timedelta(hours=8)))
        mine = app.code_equivalent(self.repo, current, "杨慧德")
        other = app.code_equivalent(self.repo, current, "Tester")
        first = app.estimated_commit_equivalent(2, 0, 0, 0)
        last = app.estimated_commit_equivalent(3, 0, 10, 0)
        other_value = app.estimated_commit_equivalent(3, 0, 0, 0)
        self.assertEqual(mine, {"week": last, "month": first + last, "daily": {"2026-09-01": first, "2026-09-23": last}})
        self.assertEqual(other, {"week": other_value, "month": other_value, "daily": {"2026-09-23": other_value}})

    def test_code_equivalent_counts_added_lines(self):
        file = self.repo / "code.js"
        file.write_text("const 名 = 1;\n\n  名++;\n")
        run(self.repo, "add", "code.js")
        env = os.environ.copy()
        env.update({"GIT_AUTHOR_NAME": "杨慧德", "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_NAME": "Tester", "GIT_COMMITTER_EMAIL": "test@example.invalid", "GIT_AUTHOR_DATE": "2026-09-23T12:00:00+08:00", "GIT_COMMITTER_DATE": "2026-09-23T12:00:00+08:00"})
        subprocess.run(["git", "-C", str(self.repo), "commit", "-qm", "unicode"], env=env, check=True, capture_output=True)
        run(self.repo, "update-ref", "refs/remotes/origin/dev", "HEAD")
        current = datetime(2026, 9, 24, 12, tzinfo=timezone(timedelta(hours=8)))
        expected = app.estimated_commit_equivalent(3, 0, 0, 0)
        result = app.code_equivalent(self.repo, current, "杨慧德")
        self.assertEqual({key: result[key] for key in ("week", "month", "daily")}, {"week": expected, "month": expected, "daily": {"2026-09-23": expected}})

    def test_code_equivalent_subtracts_deletions(self):
        file = self.repo / "code.js"
        env = os.environ.copy()
        env.update({"GIT_AUTHOR_NAME": "杨慧德", "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_NAME": "Tester", "GIT_COMMITTER_EMAIL": "test@example.invalid"})
        file.write_text("aaaaa\nbbbbb\n")
        run(self.repo, "add", "code.js")
        first_env = {**env, "GIT_AUTHOR_DATE": "2026-09-01T12:00:00+08:00", "GIT_COMMITTER_DATE": "2026-09-01T12:00:00+08:00"}
        subprocess.run(["git", "-C", str(self.repo), "commit", "-qm", "initial"], env=first_env, check=True, capture_output=True)
        file.write_text("a\n")
        run(self.repo, "add", "code.js")
        second_env = {**env, "GIT_AUTHOR_DATE": "2026-09-23T12:00:00+08:00", "GIT_COMMITTER_DATE": "2026-09-23T12:00:00+08:00"}
        subprocess.run(["git", "-C", str(self.repo), "commit", "-qm", "shrink"], env=second_env, check=True, capture_output=True)
        run(self.repo, "update-ref", "refs/remotes/origin/dev", "HEAD")
        current = datetime(2026, 9, 24, 12, tzinfo=timezone(timedelta(hours=8)))
        result = app.code_equivalent(self.repo, current, "杨慧德")
        first = app.estimated_commit_equivalent(2, 0, 0, 0)
        last = app.estimated_commit_equivalent(1, 0, 0, 2)
        self.assertEqual(result, {"week": last, "month": first + last, "daily": {"2026-09-01": first, "2026-09-23": last}})

    def test_estimate_subtracts_deleted_lines(self):
        self.assertLess(app.estimated_commit_equivalent(10, 0, 0, 5), app.estimated_commit_equivalent(10, 0, 0, 0))
        self.assertLess(app.estimated_commit_equivalent(0, 0, 0, 20), 0)

    def test_estimate_counts_agent_scripts_but_not_documentation(self):
        script = self.repo / ".agents" / "skills" / "workflow" / "scripts" / "check.py"
        script.parent.mkdir(parents=True)
        script.write_text("print('one')\nprint('two')\n")
        docs = self.repo / "docs" / "notes.md"
        docs.parent.mkdir()
        docs.write_text("documentation\n" * 100)
        run(self.repo, "add", ".agents/skills/workflow/scripts/check.py", "docs/notes.md")
        env = os.environ.copy()
        env.update({"GIT_AUTHOR_NAME": "杨慧德", "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_NAME": "Tester", "GIT_COMMITTER_EMAIL": "test@example.invalid", "GIT_AUTHOR_DATE": "2026-09-23T12:00:00+08:00", "GIT_COMMITTER_DATE": "2026-09-23T12:00:00+08:00"})
        subprocess.run(["git", "-C", str(self.repo), "commit", "-qm", "tools"], env=env, check=True, capture_output=True)
        run(self.repo, "update-ref", "refs/remotes/origin/dev", "HEAD")
        current = datetime(2026, 9, 24, 12, tzinfo=timezone(timedelta(hours=8)))
        result = app.code_equivalent(self.repo, current, "杨慧德")
        expected = app.estimated_commit_equivalent(0, 0, 2, 0)
        self.assertEqual(result, {"week": expected, "month": expected, "daily": {"2026-09-23": expected}})

    def test_local_http_save_and_export(self):
        original_db = app.DB_PATH
        app.DB_PATH = Path(self.temp.name) / "private" / "workbench.sqlite3"
        app.init_db()
        with app.connect() as db:
            db.execute("DELETE FROM projects")
        server = ThreadingHTTPServer(("127.0.0.1", 0), app.Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        base = f"http://127.0.0.1:{server.server_port}"

        def post(path, data):
            request = Request(base + path, data=json.dumps(data).encode(), headers={"Content-Type": "application/json", "Origin": base}, method="POST")
            with urlopen(request) as response:
                return json.load(response)

        try:
            post("/api/projects", {"path": str(self.repo), "name": "Example", "dev_branch": "dev", "test_branch": "test", "prod_branch": "master"})
            with urlopen(base + "/api/activity") as response:
                activity = json.load(response)
            self.assertEqual(activity["project_count"], 1)
            self.assertEqual(activity["author"], "")
            self.assertTrue(activity["available"])
            self.assertEqual(activity["month"], 0)
            self.assertEqual(len(activity["projects"]), 1)
            self.assertEqual(post("/api/profile", {"author": "张三"})["author"], "张三")
            with urlopen(base + "/api/profile") as response:
                self.assertEqual(json.load(response)["author"], "张三")
            with urlopen(base + "/api/activity") as response:
                self.assertEqual(json.load(response)["author"], "张三")
            with urlopen(base + "/api/bootstrap") as response:
                projects = json.load(response)["projects"]
            post("/api/capacity-snapshots", {"period_start": "2026-09-01", "period_end": "2026-09-18", "total_equivalent": 1000, "person_days": 10, "source": "手动录入"})
            with urlopen(base + "/api/bootstrap") as response:
                capacity = json.load(response)["capacity_snapshots"]
            self.assertEqual(len(capacity), 1)
            self.assertEqual(round(capacity[0]["total_equivalent"] / capacity[0]["person_days"], 2), 100.0)
            project = next(item for item in projects if item["name"] == "Example")
            post("/api/notes", {"project_id": project["id"], "branch_name": "feature/report", "purpose": "报表筛选", "work_stage": "开发中", "keep_reason": ""})
            post("/api/worklogs", {"project_id": project["id"], "branch_name": "feature/report", "work_date": "2026-09-22", "hours": 2.5, "category": "开发", "summary": "实现筛选"})
            with urlopen(base + "/api/bootstrap") as response:
                data = json.load(response)
            saved_project = next(item for item in data["projects"] if item["id"] == project["id"])
            branch = next(item for item in saved_project["branches"] if item["name"] == "feature/report")
            self.assertEqual(branch["note"]["purpose"], "报表筛选")
            self.assertEqual(branch["attention"], "人工保留")
            worklog = next(item for item in data["worklogs"] if item["project_id"] == project["id"])
            self.assertEqual(worklog["hours"], 2.5)
            post("/api/worklogs/update", {"id": worklog["id"], "project_id": project["id"], "branch_name": "feature/report", "work_date": "2026-09-22", "hours": 3, "category": "开发", "summary": "实现并复核筛选"})
            post("/api/worklogs/void", {"id": worklog["id"], "voided": True})
            with urlopen(base + "/api/worklogs.csv") as response:
                self.assertNotIn("实现并复核筛选", response.read().decode("utf-8-sig"))
            post("/api/worklogs/void", {"id": worklog["id"], "voided": False})
            with urlopen(base + "/api/worklogs.csv") as response:
                self.assertIn("实现并复核筛选", response.read().decode("utf-8-sig"))
            post("/api/projects/update", {"project_id": project["id"], "name": "Renamed", "dev_branch": "dev", "test_branch": "test", "prod_branch": "master"})
            with app.connect() as db:
                db.executemany("INSERT INTO worklogs (project_id,branch_name,work_date,hours,category,summary,created_at) VALUES (?,?,?,?,?,?,?)", [(project["id"], "", "2026-09-22", 1, "开发", "批量记录", app.now())] * 501)
            with urlopen(base + "/api/bootstrap") as response:
                data = json.load(response)
            self.assertEqual(len(data["worklogs"]), 502)
            self.assertTrue(any(item["name"] == "Renamed" for item in data["projects"]))
            post("/api/projects/archive", {"project_id": project["id"], "archived": True})
            with urlopen(base + "/api/bootstrap") as response:
                archived = json.load(response)
            self.assertEqual(len(archived["worklogs"]), 502)
            self.assertTrue(next(p for p in archived["projects"] if p["id"] == project["id"])["archived"])
            with urlopen(base + "/api/activity") as response:
                self.assertEqual(json.load(response)["project_count"], 0)
            post("/api/projects/archive", {"project_id": project["id"], "archived": False})
            with urlopen(base + "/api/activity") as response:
                self.assertEqual(json.load(response)["project_count"], 1)
            moved = Path(self.temp.name) / "moved-repo"
            subprocess.run(["git", "clone", "--quiet", "--no-hardlinks", str(self.repo), str(moved)], check=True, capture_output=True)
            post("/api/projects/update", {"project_id": project["id"], "path": str(moved), "name": "Renamed", "dev_branch": "dev", "test_branch": "test", "prod_branch": "master"})
            with app.connect() as db:
                self.assertEqual(db.execute("SELECT path FROM projects WHERE id=?", (project["id"],)).fetchone()[0], str(moved.resolve()))
                self.assertEqual(db.execute("SELECT COUNT(*) FROM worklogs WHERE project_id=?", (project["id"],)).fetchone()[0], 502)
                self.assertEqual(db.execute("SELECT COUNT(*) FROM branch_notes WHERE project_id=?", (project["id"],)).fetchone()[0], 1)
            post("/api/projects/delete", {"project_id": project["id"]})
            with urlopen(base + "/api/bootstrap") as response:
                removed = json.load(response)
            self.assertEqual(removed["projects"], [])
            self.assertEqual(removed["worklogs"], [])
            self.assertEqual(removed["deleted_projects"][0]["id"], project["id"])
            with urlopen(base + "/api/activity") as response:
                self.assertEqual(json.load(response)["project_count"], 0)
            with app.connect() as db:
                self.assertEqual(db.execute("SELECT COUNT(*) FROM worklogs WHERE project_id=?", (project["id"],)).fetchone()[0], 502)
                self.assertEqual(db.execute("SELECT COUNT(*) FROM branch_notes WHERE project_id=?", (project["id"],)).fetchone()[0], 1)
            self.assertTrue(moved.is_dir())
            post("/api/projects/restore", {"project_id": project["id"]})
            with urlopen(base + "/api/bootstrap") as response:
                restored = json.load(response)
            self.assertEqual(len(restored["projects"]), 1)
            self.assertEqual(len(restored["worklogs"]), 502)
            self.assertEqual(restored["deleted_projects"], [])
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=2)
            app.DB_PATH = original_db


if __name__ == "__main__":
    unittest.main()
