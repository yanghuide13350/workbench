"""Desktop-only data, process and service lifecycle; no GUI imports here."""
from __future__ import annotations
import os
import shutil
import sqlite3
import subprocess
import sys
import threading
from pathlib import Path
from http.server import ThreadingHTTPServer
from contextlib import closing

APP_ID = 'GitWorkbench'
VERSION = '1.1.1'


def data_directory(platform=None, home=None, environ=None):
    platform = platform or sys.platform
    home = Path(home) if home is not None else Path.home()
    environ = os.environ if environ is None else environ
    if platform == 'darwin':
        return home / 'Library' / 'Application Support' / APP_ID
    if platform == 'win32':
        return Path(environ.get('LOCALAPPDATA', home / 'AppData' / 'Local')) / APP_ID
    return Path(environ.get('XDG_DATA_HOME', home / '.local' / 'share')) / APP_ID


def prepare_git():
    # Finder and Windows shortcuts do not inherit a developer shell's PATH.
    extra = ['/opt/homebrew/bin', '/usr/local/bin', '/usr/bin'] if sys.platform == 'darwin' else []
    if sys.platform == 'win32':
        for base in (os.environ.get('ProgramFiles'), os.environ.get('ProgramFiles(x86)'), os.environ.get('LOCALAPPDATA')):
            if base:
                extra.extend([str(Path(base) / 'Git' / 'cmd'), str(Path(base) / 'Programs' / 'Git' / 'cmd')])
    os.environ['PATH'] = os.pathsep.join([*extra, os.environ.get('PATH', '')])
    executable = shutil.which('git')
    if not executable:
        raise RuntimeError('未找到 Git。请安装 Git 后重新打开工作台。Windows 可安装 Git for Windows；Mac 可安装 Git 或 Xcode 命令行工具。')
    options = {'creationflags': subprocess.CREATE_NO_WINDOW} if sys.platform == 'win32' else {}
    result = subprocess.run([executable, '--version'], capture_output=True, text=True, timeout=10, **options)
    if result.returncode:
        raise RuntimeError('Git 无法运行，请检查 Git 安装后重新打开工作台。')
    return result.stdout.strip()


def import_database(source: Path, destination: Path):
    """Copy a live SQLite snapshot, refuse overwrites, never bundle personal data."""
    if destination.exists():
        raise RuntimeError('桌面数据已存在，未覆盖。请先备份并使用新的数据目录导入。')
    if not source.is_file():
        raise RuntimeError('要导入的数据库不存在。')
    destination.parent.mkdir(parents=True, exist_ok=True)
    temporary = destination.with_suffix('.importing')
    try:
        with closing(sqlite3.connect(source.resolve().as_uri() + '?mode=ro', uri=True)) as original:
            if original.execute('PRAGMA quick_check').fetchone()[0] != 'ok':
                raise RuntimeError('原数据库校验失败，未导入。')
            tables = {row[0] for row in original.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            if not {'projects', 'app_settings', 'worklogs'} <= tables:
                raise RuntimeError('请选择工作台数据库。')
            with closing(sqlite3.connect(temporary)) as copied:
                original.backup(copied)
        os.chmod(temporary, 0o600)
        temporary.replace(destination)
    finally:
        temporary.unlink(missing_ok=True)


class InstanceLock:
    """OS lock released on process exit, including a crash; no stale PID locks."""
    def __init__(self, directory):
        directory.mkdir(parents=True, exist_ok=True)
        self.file = (directory / 'desktop.lock').open('a+b')
        try:
            # Windows byte locks deny reads too; inspect size without reading
            # the byte already locked by another instance.
            if os.fstat(self.file.fileno()).st_size == 0:
                self.file.write(b'0')
                self.file.flush()
            self.file.seek(0)
            if sys.platform == 'win32':
                import msvcrt
                msvcrt.locking(self.file.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(self.file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            self.file.close()
            raise RuntimeError('工作台已经打开，请使用已有窗口。') from None

    def close(self):
        self.file.close()


class LocalService:
    def __init__(self, handler, server_type=ThreadingHTTPServer):
        self.server = server_type(('127.0.0.1', 0), handler)
        self.server.desktop = True
        self.url = f'http://127.0.0.1:{self.server.server_port}'
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True, name='workbench-http')

    def start(self):
        self.thread.start()
        return self.url

    def close(self):
        if self.thread.is_alive():
            self.server.shutdown()
            self.thread.join(timeout=5)
        self.server.server_close()
