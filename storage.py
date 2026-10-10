"""Private SQLite connections, schema initialization and additive migrations."""
import os
import sqlite3
from pathlib import Path
from datetime import datetime, timedelta

RECOVERY_DAYS = 30


def recovery_fields(row):
    if row.get("deleted_at"):
        expires = datetime.fromisoformat(row["deleted_at"]) + timedelta(days=RECOVERY_DAYS)
        row["recover_until"] = expires.isoformat(timespec="seconds")
    return row


def purge_expired(db, stamp):
    """Delete expired workbench records, leaving Git repositories untouched."""
    cutoff = (datetime.fromisoformat(stamp) - timedelta(days=RECOVERY_DAYS)).isoformat()
    db.execute("DELETE FROM requirements WHERE deleted=1 AND deleted_at<>'' AND julianday(deleted_at)<=julianday(?)", (cutoff,))
    expired = [r[0] for r in db.execute("SELECT id FROM projects WHERE deleted=1 AND deleted_at<>'' AND julianday(deleted_at)<=julianday(?)", (cutoff,))]
    for project_id in expired:
        db.execute("DELETE FROM requirements WHERE project_id=?", (project_id,))
        db.execute("DELETE FROM projects WHERE id=?", (project_id,))

from errors import UserError


class Connection(sqlite3.Connection):
    """Commit/rollback and close when leaving a connection context."""
    def __exit__(self, *args):
        try:
            return super().__exit__(*args)
        finally:
            self.close()


def connect(db_path: Path) -> sqlite3.Connection:
    db_path.parent.mkdir(parents=True, exist_ok=True)
    os.chmod(db_path.parent, 0o700)
    db = sqlite3.connect(db_path, timeout=5, factory=Connection)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA foreign_keys = ON")
    return db


def init_db(db_path, default_repo, checked_repo, now, default_author="") -> None:
    previous_umask = os.umask(0o077)
    try:
        with connect(db_path) as db:
            db.executescript(
                """
                CREATE TABLE IF NOT EXISTS release_notes (
                    id TEXT PRIMARY KEY, project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                    repository_name TEXT NOT NULL, branch_name TEXT NOT NULL, target_branch TEXT NOT NULL,
                    base_oid TEXT NOT NULL, source_oid TEXT NOT NULL, merged_oid TEXT NOT NULL,
                    context_json TEXT NOT NULL, content TEXT NOT NULL, revision INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL, updated_at TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS projects (
                    id INTEGER PRIMARY KEY,
                    name TEXT NOT NULL,
                    path TEXT NOT NULL UNIQUE,
                    dev_branch TEXT NOT NULL DEFAULT 'dev',
                    test_branch TEXT NOT NULL DEFAULT 'test',
                    prod_branch TEXT NOT NULL DEFAULT 'master',
                    created_at TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS branch_notes (
                    project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                    branch_name TEXT NOT NULL,
                    purpose TEXT NOT NULL DEFAULT '',
                    work_stage TEXT NOT NULL DEFAULT '',
                    keep_reason TEXT NOT NULL DEFAULT '',
                    updated_at TEXT NOT NULL,
                    PRIMARY KEY (project_id, branch_name)
                );
                CREATE TABLE IF NOT EXISTS worklogs (
                    id INTEGER PRIMARY KEY,
                    project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                    branch_name TEXT NOT NULL DEFAULT '',
                    work_date TEXT NOT NULL,
                    hours REAL NOT NULL CHECK (hours > 0 AND hours <= 24),
                    category TEXT NOT NULL,
                    summary TEXT NOT NULL,
                    created_at TEXT NOT NULL,
                    voided INTEGER NOT NULL DEFAULT 0
                );
                CREATE TABLE IF NOT EXISTS capacity_snapshots (
                    id INTEGER PRIMARY KEY,
                    period_start TEXT NOT NULL,
                    period_end TEXT NOT NULL,
                    total_equivalent INTEGER NOT NULL CHECK (total_equivalent >= 0),
                    person_days REAL NOT NULL CHECK (person_days > 0),
                    source TEXT NOT NULL,
                    created_at TEXT NOT NULL,
                    UNIQUE (period_start, period_end)
                );
                CREATE TABLE IF NOT EXISTS requirements (
                    id TEXT PRIMARY KEY,
                    project_id INTEGER NOT NULL REFERENCES projects(id),
                    title TEXT NOT NULL, description TEXT NOT NULL DEFAULT '',
                    release_date TEXT NOT NULL, priority TEXT NOT NULL DEFAULT '普通',
                    stage TEXT NOT NULL DEFAULT '待开发', progress INTEGER NOT NULL DEFAULT 0,
                    blocked TEXT NOT NULL DEFAULT '', branch_name TEXT NOT NULL DEFAULT '',
                    base_branch TEXT NOT NULL DEFAULT '', base_oid TEXT NOT NULL DEFAULT '',
                    created_at TEXT NOT NULL, updated_at TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS app_settings (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS branch_scan_cache (
                    project_id INTEGER PRIMARY KEY REFERENCES projects(id) ON DELETE CASCADE,
                    payload TEXT NOT NULL,
                    scanned_at TEXT NOT NULL,
                    marker TEXT
                );
                """
            )
            db.execute("INSERT OR IGNORE INTO app_settings (key,value) VALUES ('git_author',?)", (default_author,))
            requirement_columns = {row[1] for row in db.execute("PRAGMA table_info(requirements)")}
            if "deleted" not in requirement_columns:
                db.execute("ALTER TABLE requirements ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0")
            if "branch_explanation" not in requirement_columns:
                db.execute("ALTER TABLE requirements ADD COLUMN branch_explanation TEXT NOT NULL DEFAULT ''")
            for field in ('start_date', 'remind_at', 'reminder_ack_for'):
                if field not in requirement_columns:
                    db.execute(f"ALTER TABLE requirements ADD COLUMN {field} TEXT NOT NULL DEFAULT ''")
            db.execute('''CREATE TABLE IF NOT EXISTS requirement_events (
                id INTEGER PRIMARY KEY, requirement_id TEXT NOT NULL REFERENCES requirements(id) ON DELETE CASCADE,
                summary TEXT NOT NULL, created_at TEXT NOT NULL)''')
            columns = {row[1] for row in db.execute("PRAGMA table_info(worklogs)")}
            if "voided" not in columns:
                db.execute("ALTER TABLE worklogs ADD COLUMN voided INTEGER NOT NULL DEFAULT 0")
            project_columns = {row[1] for row in db.execute("PRAGMA table_info(projects)")}
            if "archived" not in project_columns:
                db.execute("ALTER TABLE projects ADD COLUMN archived INTEGER NOT NULL DEFAULT 0")
            if "deleted" not in project_columns:
                db.execute("ALTER TABLE projects ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0")
            if 'sort_order' not in project_columns:
                db.execute("ALTER TABLE projects ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0")
                db.execute("UPDATE projects SET sort_order=id")
            for field, default in (('workflow_mode', 'simple'), ('base_branch', 'test')):
                if field not in project_columns:
                    db.execute(f"ALTER TABLE projects ADD COLUMN {field} TEXT NOT NULL DEFAULT '{default}'")
                    if field == 'base_branch':
                        db.execute('UPDATE projects SET base_branch=test_branch')
            for table, fields in (('projects', project_columns), ('requirements', requirement_columns)):
                if 'deleted_at' not in fields:
                    db.execute(f"ALTER TABLE {table} ADD COLUMN deleted_at TEXT NOT NULL DEFAULT ''")
                # Give legacy trash a complete recovery window from migration time.
                db.execute(f"UPDATE {table} SET deleted_at=? WHERE deleted=1 AND deleted_at=''", (now(),))
            purge_expired(db, now())
            db.execute("UPDATE projects SET workflow_mode='simple' WHERE workflow_mode<>'simple'")
            db.execute("""CREATE TABLE IF NOT EXISTS branch_workflow (
                project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                branch_name TEXT NOT NULL, tested_oid TEXT NOT NULL DEFAULT '',
                deployed_oid TEXT NOT NULL DEFAULT '', submitted_oid TEXT NOT NULL DEFAULT '',
                delivered_oid TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL,
                PRIMARY KEY (project_id, branch_name))""")
            cache_columns = {row[1] for row in db.execute("PRAGMA table_info(branch_scan_cache)")}
            if "marker" not in cache_columns:
                db.execute("ALTER TABLE branch_scan_cache ADD COLUMN marker TEXT")
            count = db.execute("SELECT COUNT(*) FROM projects").fetchone()[0]
            if count == 0 and default_repo is not None and default_repo.is_dir():
                try:
                    path = checked_repo(str(default_repo))
                except UserError:
                    pass
                else:
                    db.execute(
                        "INSERT INTO projects (name,path,created_at) VALUES (?,?,?)",
                        (path.name, str(path), now()),
                    )
    finally:
        os.umask(previous_umask)


def reorder_projects(db, ids, expected):
    if not isinstance(ids, list) or any(type(i) is not int for i in ids):
        raise UserError('项目排序无效')
    db.execute('BEGIN IMMEDIATE')
    rows = db.execute('SELECT id,sort_order FROM projects WHERE deleted=0 ORDER BY sort_order,id').fetchall()
    current = [r['id'] for r in rows]
    if len(ids) != len(current) or len(set(ids)) != len(ids) or set(ids) != set(current):
        raise UserError('项目列表已变化，请重新打开排序面板')
    if expected != current:
        raise UserError('项目顺序已变化，请重新打开排序面板')
    slots = [r['sort_order'] for r in rows]
    db.executemany('UPDATE projects SET sort_order=? WHERE id=?', zip(slots, ids))
    return {'ok': True, 'project_ids': ids}
