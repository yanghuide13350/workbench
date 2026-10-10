#!/usr/bin/env python3
"""Local Git workbench. Git writes run through explicit branch creation or deletion actions."""

from __future__ import annotations

import argparse
import base64
import binascii
import csv
import io
import json
import math
import time
import logging
import re
import os
import sys
import storage
import branch_scan
import requirement_service
import report_service
from errors import UserError
from git_ops import git, checked_repo, is_ancestor, delete_local_ref, process_options
import sqlite3
import subprocess
import uuid
from datetime import date, datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse


APP_DIR = Path(__file__).resolve().parent
DB_PATH = Path(os.environ.get("GIT_WORKBENCH_DB", APP_DIR / "data" / "workbench.sqlite3"))
DEFAULT_REPO = Path(os.environ["GIT_WORKBENCH_REPO"]).expanduser() if os.environ.get("GIT_WORKBENCH_REPO") else None
MAX_BODY = 64 * 1024


def connect() -> sqlite3.Connection:
    return storage.connect(DB_PATH)


def init_db() -> None:
    storage.init_db(DB_PATH, DEFAULT_REPO, checked_repo, now)


def now() -> str:
    return datetime.now().astimezone().isoformat(timespec="seconds")


SOURCE_EXTENSIONS = {".c", ".cc", ".cpp", ".cs", ".css", ".go", ".h", ".hpp", ".html", ".java", ".js", ".jsx", ".kt", ".less", ".php", ".py", ".rb", ".rs", ".scss", ".sh", ".sql", ".svelte", ".swift", ".ts", ".tsx", ".vue"}
EXCLUDED_PARTS = {"node_modules", "vendor", "dist", "build", "target", "coverage", ".next", ".nuxt", "out", "docs", ".agents", ".agent", ".trae", ".codex"}
AGENT_SCRIPT_EXTENSIONS = {".py", ".js", ".ts", ".sh"}


def estimated_commit_equivalent(code_additions: int, test_additions: int, agent_additions: int, code_deletions: int) -> int:
    """A sample-calibrated proxy, never the external platform's ELOC algorithm."""
    return round(1.15 * code_additions + 1.3 * test_additions + 2.43 * agent_additions / (1 + agent_additions / 2000) - 0.1 * code_deletions)


def estimate_file_category(path: str):
    file = Path(path.strip('"'))
    if any(part in {"node_modules", "vendor", "dist", "build", "target", "coverage", ".next", ".nuxt", "out", ".codex"} for part in file.parts):
        return None
    if any(part in {".agents", ".trae", ".agent"} for part in file.parts):
        return "agent" if file.suffix.lower() in AGENT_SCRIPT_EXTENSIONS else None
    if not is_source_file(path):
        return None
    lowered = path.lower()
    return "test" if "test" in lowered or ".spec." in lowered else "code"


def is_source_file(path: str) -> bool:
    file = Path(path.strip('"'))
    return file.suffix.lower() in SOURCE_EXTENSIONS and not any(part in EXCLUDED_PARTS for part in file.parts)


def code_equivalent(repo: Path, current: datetime, author_name: str) -> dict:
    """Estimate code equivalent from local origin refs and matching authors."""
    start_week = (current - timedelta(days=current.weekday())).replace(hour=0, minute=0, second=0, microsecond=0)
    start_month = current.replace(day=1, hour=0, minute=0, second=0, microsecond=0)
    earliest = min(start_week, start_month)
    output = git(repo, "-c", "core.quotePath=false", "log", "--remotes=origin", "--no-merges", "--no-renames", f"--since={earliest.isoformat()}", f"--until={current.isoformat()}", "--format=%H%x09%an%x09%cI", "--numstat")
    totals = {"week": 0, "month": 0, "daily": {}}
    commit_date = None
    author = None
    commit = None
    estimate_counts = {"code": 0, "test": 0, "agent": 0, "deleted": 0}

    def add_commit() -> None:
        if not commit_date or author != author_name or not commit:
            return
        estimate = estimated_commit_equivalent(estimate_counts["code"], estimate_counts["test"], estimate_counts["agent"], estimate_counts["deleted"])
        if start_week <= commit_date <= current:
            totals["week"] += estimate
        if start_month <= commit_date <= current:
            totals["month"] += estimate
            day = commit_date.astimezone(current.tzinfo).date().isoformat()
            if estimate:
                totals["daily"][day] = totals["daily"].get(day, 0) + estimate

    for line in output.splitlines():
        parts = line.split("\t", 2)
        if len(parts) == 3 and re.fullmatch(r"[0-9a-f]{40,64}", parts[0]):
            add_commit()
            commit = parts[0]
            estimate_counts = {"code": 0, "test": 0, "agent": 0, "deleted": 0}
            try:
                commit_date = datetime.fromisoformat(parts[2])
            except ValueError:
                commit_date = None
            author = parts[1]
        elif len(parts) == 3 and commit_date and author == author_name and parts[0].isdigit():
            category = estimate_file_category(parts[2])
            if category:
                estimate_counts[category] += int(parts[0])
                if parts[1].isdigit():
                    estimate_counts["deleted"] += int(parts[1])
    add_commit()
    return totals


def branch_recent_commits(project_id: int, branch_name: str) -> dict:
    branch_name = clean_text(branch_name, '分支', 200, True)
    with connect() as db:
        project = project_by_id(db, project_id)
    repo = checked_repo(project['path'])
    git(repo, 'check-ref-format', 'refs/heads/' + branch_name)
    reference = ''
    for candidate in ('refs/heads/' + branch_name, 'refs/remotes/origin/' + branch_name):
        try:
            oid = git(repo, 'rev-parse', '--verify', candidate + '^{commit}').strip()
            reference = candidate
            break
        except UserError:
            continue
    if not reference:
        raise UserError('该分支已不存在，请重新扫描')
    output = git(repo, 'log', '-20', '--date-order', '--format=%H%x00%an%x00%cI%x00%s%x00%b%x00', oid, '--')
    fields = output.split('\0')
    commits = []
    for offset in range(0, len(fields) - 5, 5):
        sha, author, committed_at, subject, body = fields[offset:offset + 5]
        commits.append({'sha': sha.strip(), 'author': author, 'committed_at': committed_at,
                        'subject': subject, 'body': body.strip()})
    return {'branch_name': branch_name, 'reference': reference, 'tip': oid, 'commits': commits}


def git_worklog_month(month: str) -> dict:
    if not re.fullmatch(r"\d{4}-\d{2}", month):
        raise UserError('月份格式应为 YYYY-MM')
    tz = datetime.now().astimezone().tzinfo
    start = datetime.fromisoformat(month + '-01').replace(tzinfo=tz)
    end = (start.replace(day=28) + timedelta(days=4)).replace(day=1)
    with connect() as db:
        projects = [dict(row) for row in db.execute('SELECT id,name,path FROM projects WHERE archived=0 AND deleted=0 ORDER BY sort_order,id')]
        author = db.execute("SELECT value FROM app_settings WHERE key='git_author'").fetchone()[0]
    commits, errors, seen = [], [], set()
    for project in projects:
        try:
            repo = checked_repo(project['path'])
            output = git(repo, 'log', '--branches', '--remotes', '--no-merges',
                         '--since-as-filter=' + start.isoformat(), '--until=' + end.isoformat(),
                         '--format=%H%x00%an%x00%cI%x00%P%x00%B%x00')
            fields = output.split('\0')
            for offset in range(0, len(fields) - 5, 5):
                oid, name, stamp, parents, message = fields[offset:offset + 5]
                oid = oid.strip()
                if name != author:
                    continue
                committed = datetime.fromisoformat(stamp).astimezone(tz)
                key = (str(repo), oid)
                if not start <= committed < end or key in seen:
                    continue
                seen.add(key)
                commits.append({'sha': oid, 'author': name, 'committed_at': committed.isoformat(),
                                'date': committed.date().isoformat(), 'message': message.strip(),
                                'merge': len(parents.split()) > 1,
                                'project_id': project['id'], 'project_name': project['name']})
        except (UserError, ValueError) as exc:
            errors.append({'project_name': project['name'], 'error': str(exc)})
    commits.sort(key=lambda item: (item['committed_at'], item['project_id'], item['sha']), reverse=True)
    daily = {}
    for commit in commits:
        daily[commit['date']] = daily.get(commit['date'], 0) + 1
    return {'month': month, 'author': author, 'commits': commits, 'daily': daily, 'errors': errors,
            'project_count': len(projects), 'available': not errors}


def activity_summary() -> dict:
    current = datetime.now().astimezone()
    with connect() as db:
        projects = [dict(row) for row in db.execute("SELECT id,name,path FROM projects WHERE archived=0 AND deleted=0 ORDER BY sort_order,id")]
        author_name = db.execute("SELECT value FROM app_settings WHERE key='git_author'").fetchone()[0]
    summary = {"week": 0, "month": 0, "daily": {}, "projects": [], "project_count": len(projects), "author": author_name, "available": True, "as_of": current.isoformat(timespec="seconds")}
    for project in projects:
        try:
            totals = code_equivalent(Path(project["path"]), current, author_name)
        except UserError:
            summary["available"] = False
            continue
        summary["week"] += totals["week"]
        summary["month"] += totals["month"]
        summary["projects"].append({"id": project["id"], "name": project["name"], "week": totals["week"], "month": totals["month"]})
        for day, estimate in totals["daily"].items():
            summary["daily"][day] = summary["daily"].get(day, 0) + estimate
    return summary


def project_by_id(db: sqlite3.Connection, project_id: int) -> sqlite3.Row:
    project = db.execute("SELECT * FROM projects WHERE id=? AND deleted=0", (project_id,)).fetchone()
    if project is None:
        raise UserError("项目不存在")
    return project


def worklog_values(body: dict) -> tuple:
    project_id = int(body.get("project_id", 0))
    branch_name = clean_text(body.get("branch_name", ""), "分支", 200)
    work_date = clean_text(body.get("work_date", ""), "日期", 10, True)
    try:
        date.fromisoformat(work_date)
        hours = float(body.get("hours", 0))
    except (ValueError, TypeError) as exc:
        raise UserError("日期或工时格式错误") from exc
    if not 0 < hours <= 24:
        raise UserError("工时应大于 0 且不超过 24")
    category = clean_text(body.get("category", "开发"), "工作类别", 40, True)
    summary = clean_text(body.get("summary", ""), "完成内容", 1000, True)
    return project_id, branch_name, work_date, hours, category, summary


SCAN_TTL_SECONDS = 180
SCAN_CACHE_VERSION = 4


def scan_lock(project_id):
    return branch_scan.scan_lock(project_id)


def invalidate_scan_cache(project_id):
    branch_scan.invalidate_scan_cache(sys.modules[__name__], project_id)


def repo_refs_fingerprint(repo):
    return branch_scan.repo_refs_fingerprint(repo, SCAN_CACHE_VERSION)


def cached_branch_facts(project, force=False):
    return branch_scan.cached_branch_facts(sys.modules[__name__], project, force)


def collect_branch_facts(project):
    return branch_scan.collect_branch_facts(sys.modules[__name__], project)


def scan_project(project, notes, force=False):
    return branch_scan.scan_project(sys.modules[__name__], project, notes, force)


def delete_cleanup_branch(project: sqlite3.Row, notes: dict[str, dict], branch_name: str, scope: str,
                          expected_local_oid: str | None, expected_remote_oid: str | None) -> dict:
    """Delete an eligible branch after matching the previewed refs and keeping a recovery ref."""
    if scope not in {"local", "all"}:
        raise UserError("请选择删除范围")
    repo = checked_repo(project["path"])
    # 删除前强制重扫，不读缓存：README 承诺删除前重新核对候选状态与提交标识
    current = next((item for item in scan_project(project, notes, force=True)["branches"] if item["name"] == branch_name), None)
    if not current or current["attention"] != "核对清理" or current["is_baseline"] or current["checked_out"]:
        raise UserError("分支已不符合核对清理条件，请重新扫描")
    local_oid = current["local"]["oid"] if current["local"] else None
    remote_oid = current["remote"]["oid"] if current["remote"] else None
    if local_oid != expected_local_oid or remote_oid != expected_remote_oid:
        raise UserError("分支提交已变化，请重新扫描后再确认")
    if scope == "local" and not local_oid:
        raise UserError("该分支没有本地分支")
    if scope == "all" and not remote_oid:
        raise UserError("该分支没有远端引用，请选择仅删除本地")

    if local_oid and not current.get("local_safe_to_delete"):
        raise UserError("本地分支包含尚未确认进入测试或生产主线的提交，禁止删除；请先核对本地工作")

    recovery_ref = f"refs/workbench/recovery/{uuid.uuid4().hex}"
    remote_recovery_ref = f"{recovery_ref}-remote" if scope == "all" and remote_oid != local_oid and local_oid else None
    for ref, oid in ((recovery_ref, local_oid or remote_oid), (remote_recovery_ref, remote_oid)):
        if not ref:
            continue
        try:
            backup = subprocess.run(["git", "-C", str(repo), "update-ref", ref, oid],
                                    capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=12, check=False, **process_options())
        except (OSError, subprocess.TimeoutExpired) as exc:
            raise UserError("创建本机恢复点失败，未删除分支") from exc
        if backup.returncode:
            raise UserError("创建本机恢复点失败，未删除分支")

    remote_deleted = False
    if scope == "all":
        env = os.environ.copy()
        env.update({"GIT_TERMINAL_PROMPT": "0", "GCM_INTERACTIVE": "never", "GIT_SSH_COMMAND": "ssh -o BatchMode=yes"})
        try:
            push = subprocess.run(
                ["git", "-C", str(repo), "push", "--porcelain", f"--force-with-lease=refs/heads/{branch_name}:{remote_oid}",
                 "origin", "--delete", f"refs/heads/{branch_name}"],
                capture_output=True, text=True, encoding="utf-8", errors="replace", env=env, timeout=30, check=False, **process_options(),
            )
        except (OSError, subprocess.TimeoutExpired) as exc:
            raise UserError("远端删除未确认完成；请先重新扫描远端状态，本地分支未删除") from exc
        if push.returncode:
            raise UserError("远端删除失败或分支已变化；本地分支未删除，请检查权限和远端状态")
        remote_deleted = True

    local_deleted = False
    if local_oid:
        try:
            delete_local_ref(repo, branch_name, local_oid)
        except UserError as exc:
            return {"local_deleted": False, "remote_deleted": remote_deleted, "recovery_ref": recovery_ref,
                    "remote_recovery_ref": remote_recovery_ref, "warning": str(exc)}
        local_deleted = True
    return {"local_deleted": local_deleted, "remote_deleted": remote_deleted, "recovery_ref": recovery_ref,
            "remote_recovery_ref": remote_recovery_ref}


def json_body(handler: BaseHTTPRequestHandler) -> dict:
    try:
        length = int(handler.headers.get("Content-Length", "0"))
    except ValueError as exc:
        raise UserError("请求长度无效") from exc
    if length <= 0 or length > MAX_BODY:
        raise UserError("请求内容为空或过大")
    if handler.headers.get("Content-Type", "").split(";")[0] != "application/json":
        raise UserError("仅接受 JSON 请求")
    try:
        value = json.loads(handler.rfile.read(length))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise UserError("JSON 格式错误") from exc
    if not isinstance(value, dict):
        raise UserError("请求内容必须是对象")
    return value


def clean_text(value: object, label: str, limit: int, required: bool = False) -> str:
    if not isinstance(value, str):
        raise UserError(f"{label}格式错误")
    value = value.strip()
    if required and not value:
        raise UserError(f"请填写{label}")
    if len(value) > limit:
        raise UserError(f"{label}不能超过 {limit} 字")
    return value


def csv_safe(value: object) -> str:
    text = str(value)
    return "'" + text if text.lstrip().startswith(("=", "+", "-", "@")) else text


REQ_STAGES = requirement_service.REQ_STAGES


def requirement_save(body):
    return requirement_service.save(sys.modules[__name__], body)


def requirement_branch(body):
    return requirement_service.branch(sys.modules[__name__], body)


class Handler(BaseHTTPRequestHandler):
    server_version = "LocalGitWorkbench/1.0"

    def log_message(self, format: str, *args: object) -> None:
        if sys.stdout is not None:
            print(f"[{self.log_date_time_string()}] {format % args}")

    def _allowed_host(self) -> bool:
        host = self.headers.get("Host", "").split(":")[0]
        return host in {"127.0.0.1", "localhost"}

    def _allowed_origin(self) -> bool:
        origin = self.headers.get("Origin")
        if not origin:
            return True
        parsed = urlparse(origin)
        try:
            return parsed.scheme == "http" and parsed.hostname in {"127.0.0.1", "localhost"} and parsed.port == self.server.server_port
        except ValueError:
            return False

    def send_bytes(self, status: int, body: bytes, content_type: str, filename: str | None = None) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        # pywebview's local JS bridge uses eval; the browser entry keeps its strict CSP.
        scripts = "'self' 'unsafe-eval'" if getattr(self.server, "desktop", False) else "'self'"
        self.send_header("Content-Security-Policy", f"default-src 'self'; script-src {scripts}; style-src 'self'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'self'; frame-ancestors 'none'")
        if filename:
            self.send_header("Content-Disposition", f'attachment; filename="{filename}"')
        self.end_headers()
        self.wfile.write(body)

    def send_json(self, status: int, data: object) -> None:
        self.send_bytes(status, json.dumps(data, ensure_ascii=False).encode(), "application/json; charset=utf-8")

    def do_GET(self) -> None:
        if not self._allowed_host():
            return self.send_json(403, {"error": "只允许本机访问"})
        route = urlparse(self.path).path
        try:
            if route == '/api/release-notes':
                import release_notes
                return self.send_json(200, release_notes.list_notes(sys.modules[__name__]))
            if route in ("/api/bootstrap", "/api/requirements"):
                with connect() as db:
                    storage.purge_expired(db, now())
            if route == '/api/branches/commits':
                query = parse_qs(urlparse(self.path).query)
                return self.send_json(200, branch_recent_commits(int(query.get('project_id', ['0'])[0]), query.get('branch_name', [''])[0]))
            if route == '/api/ai/settings':
                import ai_settings
                return self.send_json(200, ai_settings.public(sys.modules[__name__]))
            if route == "/api/requirements":
                with connect() as db:
                    rows = [dict(r) for r in db.execute('SELECT r.*,p.name AS project_name FROM requirements r JOIN projects p ON p.id=r.project_id WHERE p.deleted=0 ORDER BY release_date,created_at')]
                    projects = [dict(r) for r in db.execute('SELECT * FROM projects WHERE archived=0 AND deleted=0 ORDER BY sort_order,id')]
                    for row in rows:
                        row['history'] = [dict(event) for event in db.execute('SELECT summary,created_at FROM requirement_events WHERE requirement_id=? ORDER BY id DESC LIMIT 8', (row['id'],))]
                import requirement_service
                requirement_service.branch_states(sys.modules[__name__], rows)
                return self.send_json(200, {'requirements': [r for r in rows if not r['deleted']], 'deleted_requirements': [storage.recovery_fields(r) for r in rows if r['deleted']], 'projects': projects})
            if route == "/api/requirements/bases":
                project_id = int(parse_qs(urlparse(self.path).query).get('project_id', ['0'])[0])
                with connect() as db:
                    project = project_by_id(db, project_id)
                refs = git(checked_repo(project['path']), 'for-each-ref', '--format=%(refname)', 'refs/heads', 'refs/remotes/origin').splitlines()
                names = sorted(set(r.removeprefix('refs/heads/').removeprefix('refs/remotes/origin/') for r in refs if not r.endswith('/HEAD')))
                return self.send_json(200, {'branches': names})
            if route == "/api/profile":
                with connect() as db:
                    author_name = db.execute("SELECT value FROM app_settings WHERE key='git_author'").fetchone()[0]
                    avatar_row = db.execute("SELECT value FROM app_settings WHERE key='avatar'").fetchone()
                return self.send_json(200, {"author": author_name, "avatar": avatar_row[0] if avatar_row else ""})
            if route == '/api/git-worklogs':
                month = parse_qs(urlparse(self.path).query).get('month', [date.today().strftime('%Y-%m')])[0]
                return self.send_json(200, git_worklog_month(month))
            if route == "/api/task-reports":
                import task_reports
                query = parse_qs(urlparse(self.path).query)
                today = date.today().isoformat()
                report = task_reports.generate(sys.modules[__name__], query.get("start", [today])[0], query.get("end", [today])[0], query.get("project", ["all"])[0])
                return self.send_json(200, report_service.remember(report, DB_PATH))
            if route == "/api/activity":
                return self.send_json(200, activity_summary())
            if route == "/api/bootstrap":
                force = parse_qs(urlparse(self.path).query).get("force") == ["1"]
                with connect() as db:
                    projects = [dict(row) for row in db.execute("SELECT * FROM projects WHERE deleted=0 ORDER BY sort_order,id")]
                    deleted_projects = [dict(row) for row in db.execute("SELECT id,name,path,deleted_at FROM projects WHERE deleted=1 ORDER BY id DESC")]
                    notes = [dict(row) for row in db.execute("SELECT * FROM branch_notes")]
                    worklogs = [dict(row) for row in db.execute("SELECT w.*, p.name AS project_name FROM worklogs w JOIN projects p ON p.id=w.project_id WHERE p.deleted=0 ORDER BY work_date DESC, w.id DESC")]
                    capacity_snapshots = [dict(row) for row in db.execute("SELECT * FROM capacity_snapshots ORDER BY period_end DESC, period_start DESC")]
                by_project: dict[int, dict[str, dict]] = {}
                for note in notes:
                    by_project.setdefault(note["project_id"], {})[note["branch_name"]] = note
                for project in projects:
                    if project["archived"]:
                        project.update({"branches": [], "archived": True})
                        continue
                    try:
                        project.update(scan_project(project, by_project.get(project["id"], {}), force))
                    except UserError as exc:
                        project.update({"branches": [], "scan_error": str(exc)})
                return self.send_json(200, {"projects": projects, "deleted_projects": [storage.recovery_fields(p) for p in deleted_projects], "worklogs": worklogs, "capacity_snapshots": capacity_snapshots, "local_only": True})
            if route == "/api/worklogs.csv":
                with connect() as db:
                    rows = db.execute("SELECT w.work_date,p.name,w.branch_name,w.category,w.hours,w.summary FROM worklogs w JOIN projects p ON p.id=w.project_id WHERE w.voided=0 AND p.deleted=0 ORDER BY w.work_date,w.id").fetchall()
                output = io.StringIO()
                writer = csv.writer(output)
                writer.writerow(["日期", "项目", "分支", "类别", "工时", "完成内容"])
                writer.writerows([[csv_safe(item) for item in row] for row in rows])
                return self.send_bytes(200, output.getvalue().encode("utf-8-sig"), "text/csv; charset=utf-8", "worklogs.csv")
            static = {"/project-order.js": ("project-order.js", "text/javascript; charset=utf-8"), "/scheduled-scan.js": ("scheduled-scan.js", "text/javascript; charset=utf-8"), "/ai-settings.js": ("ai-settings.js", "text/javascript; charset=utf-8"),"/requirement_planning.js": ("requirement_planning.js", "text/javascript; charset=utf-8"), "/": ("index.html", "text/html; charset=utf-8"), "/layout.css": ("layout.css", "text/css; charset=utf-8"), "/theme.css": ("theme.css", "text/css; charset=utf-8"), "/git-worklogs.js": ("git-worklogs.js", "text/javascript; charset=utf-8"), "/git-worklogs.css": ("git-worklogs.css", "text/css; charset=utf-8"), "/requirements.js": ("requirements.js", "text/javascript; charset=utf-8"), "/requirements.css": ("requirements.css", "text/css; charset=utf-8"), "/main.js": ("main.js", "text/javascript; charset=utf-8")}
            static.update({"/release-notes.js": ("release-notes.js", "text/javascript; charset=utf-8"), "/release-notes.css": ("release-notes.css", "text/css; charset=utf-8"), "/controls.js": ("controls.js", "text/javascript; charset=utf-8"), "/controls.css": ("controls.css", "text/css; charset=utf-8"), "/branches.js": ("branches.js", "text/javascript; charset=utf-8"), "/workspace.css": ("workspace.css", "text/css; charset=utf-8")})
            static["/desktop.js"] = ("desktop.js", "text/javascript; charset=utf-8")
            static.update({"/mascot.js": ("mascot.js", "text/javascript; charset=utf-8"), "/mascot.css": ("mascot.css", "text/css; charset=utf-8")})
            static.update({"/mascot-mint-open.png": ("mascot-mint-open.png", "image/png"), "/mascot-mint-closed.png": ("mascot-mint-closed.png", "image/png")})
            static["/mascot-mint-body.png"] = ("mascot-mint-body.png", "image/png")
            static["/pet-video.js"] = ("pet-video.js", "text/javascript; charset=utf-8")
            static["/mascot-fish.mp4"] = ("mascot-fish.mp4", "video/mp4")
            static["/pet-video-profiles.json"] = ("pet-video-profiles.json", "application/json")
            for action in ('sleep', 'think', 'work', 'dizzy', 'game', 'butterfly'):
                static[f"/mascot-{action}.mp4"] = (f"mascot-{action}.mp4", "video/mp4")
            for pose in ('stretch', 'sleep', 'work', 'think', 'happy', 'sleep-v3', 'think-v3', 'dizzy-v3', 'fish-v3', 'game-v4'):
                static[f"/mascot-{pose}.png"] = (f"mascot-{pose}.png", "image/png")
            static.update({"/task-reports.js": ("task-reports.js", "text/javascript; charset=utf-8"), "/task-reports.css": ("task-reports.css", "text/css; charset=utf-8")})
            if route in static:
                filename, mime = static[route]
                return self.send_bytes(200, (APP_DIR / filename).read_bytes(), mime)
            self.send_json(404, {"error": "页面不存在"})
        except (UserError, ValueError, TypeError, OSError, sqlite3.Error) as exc:
            self.send_json(500, {"error": str(exc)})

    def do_POST(self) -> None:
        if not self._allowed_host() or not self._allowed_origin():
            return self.send_json(403, {"error": "只允许从本机工作台提交"})
        route = urlparse(self.path).path
        try:
            body = json_body(self)
            if route.startswith(("/api/projects", "/api/requirements")):
                with connect() as db:
                    storage.purge_expired(db, now())
            if route.startswith('/api/ai/'):
                import ai_settings, ai_service
                current_app = sys.modules[__name__]
                if route == '/api/ai/settings':
                    return self.send_json(200, ai_settings.save(current_app, body))
                if route == '/api/ai/models':
                    return self.send_json(200, ai_service.list_models(current_app, body))
                if route == '/api/ai/test':
                    ai_service.complete(ai_settings.load(current_app), '请简短回复 OK。', '连接测试')
                    return self.send_json(200, {'ok': True})
                if route == '/api/ai/branch-name':
                    return self.send_json(200, ai_service.suggest_branch(current_app, body))
            if route == '/api/task-reports/ai':
                import task_report_ai
                report_id = clean_text(body.get('report_id'), '草稿编号', 32, required=True)
                report = report_service.recall(report_id, DB_PATH)
                return self.send_json(200, task_report_ai.refine_report(report))
            if route in ('/api/requirements/delete', '/api/requirements/restore', '/api/requirements/postpone', '/api/requirements/reschedule'):
                import requirement_service
                return self.send_json(200, requirement_service.action(sys.modules[__name__], body, route.rsplit('/', 1)[-1]))
            if route == '/api/requirements/save':
                return self.send_json(200, requirement_save(body))
            if route == '/api/requirements/reminder-ack':
                import requirement_service
                return self.send_json(200, requirement_service.acknowledge(sys.modules[__name__], body))
            if route == '/api/requirements/branch':
                return self.send_json(200, requirement_branch(body))
            if route == "/api/avatar":
                avatar = body.get("avatar", "")
                prefix = "data:image/jpeg;base64,"
                if not isinstance(avatar, str) or not avatar.startswith(prefix) or len(avatar) > 48000:
                    raise UserError("头像格式或大小不符合要求")
                try:
                    raw = base64.b64decode(avatar[len(prefix):], validate=True)
                except (ValueError, binascii.Error):
                    raise UserError("头像数据无效")
                if not raw.startswith(b"\xff\xd8\xff") or not raw.endswith(b"\xff\xd9"):
                    raise UserError("请上传有效的 JPEG 头像")
                with connect() as db:
                    db.execute("INSERT INTO app_settings (key,value) VALUES ('avatar',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", (avatar,))
                return self.send_json(200, {"avatar": avatar})
            if route == "/api/profile":
                author_name = clean_text(body.get("author", ""), "Git 提交作者名称", 40, True)
                with connect() as db:
                    db.execute("UPDATE app_settings SET value=? WHERE key='git_author'", (author_name,))
                return self.send_json(200, {"author": author_name})
            if route == '/api/branches/confirm':
                import project_workflow
                return self.send_json(200, project_workflow.confirm(sys.modules[__name__], body))
            if route == "/api/projects/reorder":
                with connect() as db:
                    result = storage.reorder_projects(db, body.get('project_ids'), body.get('expected_order'))
                return self.send_json(200, result)
            if route == "/api/projects":
                path = checked_repo(body.get("path", ""))
                name = clean_text(body.get("name", path.name), "项目名称", 80, True)
                branches = [clean_text(body.get(key, default), label, 100, True) for key, default, label in (("dev_branch", "dev", "开发分支"), ("test_branch", "test", "测试分支"), ("prod_branch", "master", "生产分支"))]
                if len(set(branches)) != 3:
                    raise UserError("三条主线分支不能相同")
                import project_workflow
                workflow, base = project_workflow.configuration(sys.modules[__name__], body)
                with connect() as db:
                    existing = db.execute("SELECT deleted FROM projects WHERE path=?", (str(path),)).fetchone()
                    if existing:
                        raise UserError("这个仓库已移除，请从已移除项目中恢复" if existing["deleted"] else "这个仓库已经添加过了")
                    db.execute("INSERT INTO projects (name,path,dev_branch,test_branch,prod_branch,created_at,workflow_mode,base_branch,sort_order) VALUES (?,?,?,?,?,?,?,?,?)", (name, str(path), *branches, now(), workflow, base, db.execute("SELECT COALESCE(MAX(sort_order),0)+1 FROM projects").fetchone()[0]))
                return self.send_json(201, {"ok": True})
            if route == "/api/projects/update":
                project_id = int(body.get("project_id", 0))
                name = clean_text(body.get("name", ""), "项目名称", 80, True)
                branches = [clean_text(body.get(key, ""), label, 100, True) for key, label in (("dev_branch", "开发分支"), ("test_branch", "测试分支"), ("prod_branch", "生产分支"))]
                if len(set(branches)) != 3:
                    raise UserError("三条主线分支不能相同")
                with connect() as db:
                    existing = project_by_id(db, project_id)
                    raw_path = clean_text(body.get("path", existing["path"]), "仓库路径", 4096, True)
                    path = str(checked_repo(raw_path)) if raw_path != existing["path"] else existing["path"]
                    import project_workflow
                    workflow, base = project_workflow.configuration(sys.modules[__name__], body, existing)
                    db.execute("UPDATE projects SET name=?,path=?,dev_branch=?,test_branch=?,prod_branch=?,workflow_mode=?,base_branch=? WHERE id=?", (name, path, *branches, workflow, base, project_id))
                invalidate_scan_cache(project_id)
                return self.send_json(200, {"ok": True})
            if route == "/api/projects/archive":
                project_id = int(body.get("project_id", 0))
                archived = body.get("archived")
                if type(archived) is not bool:
                    raise UserError("项目停用状态无效")
                with connect() as db:
                    project_by_id(db, project_id)
                    db.execute("UPDATE projects SET archived=? WHERE id=?", (int(archived), project_id))
                invalidate_scan_cache(project_id)
                return self.send_json(200, {"ok": True})
            if route == "/api/projects/delete":
                project_id = int(body.get("project_id", 0))
                with connect() as db:
                    project_by_id(db, project_id)
                    db.execute("UPDATE projects SET deleted=1,deleted_at=? WHERE id=?", (now(), project_id,))
                invalidate_scan_cache(project_id)
                return self.send_json(200, {"ok": True})
            if route == "/api/projects/restore":
                project_id = int(body.get("project_id", 0))
                with connect() as db:
                    project = db.execute("SELECT id FROM projects WHERE id=? AND deleted=1", (project_id,)).fetchone()
                    if project is None:
                        raise UserError("已移除项目不存在")
                    db.execute("UPDATE projects SET deleted=0,deleted_at='' WHERE id=?", (project_id,))
                invalidate_scan_cache(project_id)
                return self.send_json(200, {"ok": True})
            if route == "/api/branches/delete":
                project_id = int(body.get("project_id", 0))
                branch_name = clean_text(body.get("branch_name", ""), "分支", 200, True)
                if body.get("confirm_name") != branch_name:
                    raise UserError("请填写完整分支名称以确认删除")
                scope = body.get("scope")
                local_oid = body.get("expected_local_oid")
                remote_oid = body.get("expected_remote_oid")
                for oid in (local_oid, remote_oid):
                    if oid is not None and (not isinstance(oid, str) or not re.fullmatch(r"[0-9a-f]{40,64}", oid)):
                        raise UserError("分支提交标识无效，请重新扫描")
                with connect() as db:
                    project = project_by_id(db, project_id)
                    notes = {row["branch_name"]: dict(row) for row in db.execute("SELECT * FROM branch_notes WHERE project_id=?", (project_id,))}
                if project["archived"]:
                    raise UserError("项目已停用，请先恢复项目")
                result = delete_cleanup_branch(project, notes, branch_name, scope, local_oid, remote_oid)
                invalidate_scan_cache(project_id)  # 刚扫过的那份还含已删分支，作废让下次重扫
                return self.send_json(200, result)
            if route in ('/api/release-notes/save', '/api/release-notes/ai'):
                import release_notes
                action = release_notes.generate if route.endswith('/ai') else release_notes.save
                return self.send_json(200, action(sys.modules[__name__], body))
            if route == '/api/branches/release':
                import branch_release
                return self.send_json(200, branch_release.release(sys.modules[__name__], body))
            if route == "/api/notes":
                project_id = int(body.get("project_id", 0))
                branch_name = clean_text(body.get("branch_name", ""), "分支", 200, True)
                purpose = clean_text(body.get("purpose", ""), "用途", 500)
                work_stage = clean_text(body.get("work_stage", ""), "人工阶段", 30)
                keep_reason = clean_text(body.get("keep_reason", ""), "保留原因", 300)
                with connect() as db:
                    project = project_by_id(db, project_id)
                    known = {item["name"] for item in scan_project(project, {})["branches"]}
                    if branch_name not in known:
                        raise UserError("该分支当前不在仓库中")
                    db.execute("INSERT INTO branch_notes (project_id,branch_name,purpose,work_stage,keep_reason,updated_at) VALUES (?,?,?,?,?,?) ON CONFLICT(project_id,branch_name) DO UPDATE SET purpose=excluded.purpose,work_stage=excluded.work_stage,keep_reason=excluded.keep_reason,updated_at=excluded.updated_at", (project_id, branch_name, purpose, work_stage, keep_reason, now()))
                return self.send_json(200, {"ok": True})
            if route == "/api/worklogs":
                project_id, branch_name, work_date, hours, category, summary = worklog_values(body)
                with connect() as db:
                    project_by_id(db, project_id)
                    db.execute("INSERT INTO worklogs (project_id,branch_name,work_date,hours,category,summary,created_at) VALUES (?,?,?,?,?,?,?)", (project_id, branch_name, work_date, hours, category, summary, now()))
                return self.send_json(201, {"ok": True})
            if route == "/api/capacity-snapshots":
                start = clean_text(body.get("period_start", ""), "开始日期", 10, True)
                end = clean_text(body.get("period_end", ""), "结束日期", 10, True)
                try:
                    if date.fromisoformat(start) > date.fromisoformat(end):
                        raise UserError("开始日期不能晚于结束日期")
                    raw_total = body.get("total_equivalent", -1)
                    if type(raw_total) is not int:
                        raise ValueError("total_equivalent must be an integer")
                    total = raw_total
                    days = float(body.get("person_days", 0))
                except (ValueError, TypeError) as exc:
                    raise UserError("日期、总当量或总人天数格式错误") from exc
                if total < 0 or not math.isfinite(days) or days <= 0:
                    raise UserError("总当量不能为负数，总人天数应大于 0")
                source = clean_text(body.get("source", "手动录入"), "数据来源", 30, True)
                if source not in {"手动录入", "平台截图"}:
                    raise UserError("数据来源无效")
                with connect() as db:
                    db.execute("INSERT INTO capacity_snapshots (period_start,period_end,total_equivalent,person_days,source,created_at) VALUES (?,?,?,?,?,?) ON CONFLICT(period_start,period_end) DO UPDATE SET total_equivalent=excluded.total_equivalent,person_days=excluded.person_days,source=excluded.source,created_at=excluded.created_at", (start, end, total, days, source, now()))
                return self.send_json(200, {"ok": True})
            if route == "/api/worklogs/update":
                worklog_id = int(body.get("id", 0))
                project_id, branch_name, work_date, hours, category, summary = worklog_values(body)
                with connect() as db:
                    project_by_id(db, project_id)
                    result = db.execute("UPDATE worklogs SET project_id=?,branch_name=?,work_date=?,hours=?,category=?,summary=? WHERE id=? AND voided=0", (project_id, branch_name, work_date, hours, category, summary, worklog_id))
                    if result.rowcount != 1:
                        raise UserError("这条报工记录不存在或已作废")
                return self.send_json(200, {"ok": True})
            if route == "/api/worklogs/void":
                worklog_id = int(body.get("id", 0))
                voided = body.get("voided")
                if type(voided) is not bool:
                    raise UserError("作废状态无效")
                with connect() as db:
                    result = db.execute("UPDATE worklogs SET voided=? WHERE id=?", (int(voided), worklog_id))
                    if result.rowcount != 1:
                        raise UserError("报工记录不存在")
                return self.send_json(200, {"ok": True})
            self.send_json(404, {"error": "接口不存在"})
        except (UserError, ValueError, TypeError, sqlite3.IntegrityError) as exc:
            self.send_json(400, {"error": str(exc)})
        except (OSError, sqlite3.Error) as exc:
            self.send_json(500, {"error": str(exc)})


class WorkbenchServer(ThreadingHTTPServer):
    """Maintain the recycle window even when no page is requesting data."""
    _next_cleanup = 0

    def service_actions(self):
        if time.monotonic() < self._next_cleanup:
            return
        self._next_cleanup = time.monotonic() + 60
        try:
            with connect() as db:
                storage.purge_expired(db, now())
        except (OSError, sqlite3.Error):
            logging.exception('Recycle-bin cleanup failed; will retry in one minute')


def main() -> None:
    parser = argparse.ArgumentParser(description="本地 Git 工作台")
    parser.add_argument("--port", type=int, default=8765, help="本地端口，默认 8765")
    args = parser.parse_args()
    init_db()
    server = WorkbenchServer(("127.0.0.1", args.port), Handler)
    print(f"本地工作台：http://127.0.0.1:{server.server_port}", flush=True)
    print("仅监听本机；不会自动 fetch 或删除分支。仅在执行上线或确认远端删除时连接项目 origin。按 Ctrl+C 停止。", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
