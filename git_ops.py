"""Git process boundary, repository validation and atomic local ref deletion."""
from __future__ import annotations
import os
import re
import subprocess
from pathlib import Path
from contextlib import ExitStack
from errors import UserError


def process_options():
    return {"creationflags": subprocess.CREATE_NO_WINDOW} if os.name == "nt" else {}


def git(repo: Path, *args: str) -> str:
    env = os.environ.copy()
    env.update({"GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0"})
    try:
        result = subprocess.run(
            ["git", "-C", str(repo), *args],
            capture_output=True,
            text=True, encoding="utf-8", errors="replace",
            env=env,
            timeout=12,
            check=False, **process_options(),
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise UserError(f"读取 Git 仓库失败：{exc}") from exc
    if result.returncode:
        raise UserError((result.stderr or "Git 读取失败").strip()[:300])
    return result.stdout


def checked_repo(raw_path: str) -> Path:
    if not isinstance(raw_path, str) or not raw_path.strip():
        raise UserError("请填写本机仓库的绝对路径")
    requested = Path(raw_path.strip()).expanduser()
    if not requested.is_absolute():
        raise UserError("请填写本机仓库的绝对路径")
    path = requested.resolve()
    if not path.is_dir():
        raise UserError("仓库目录不存在")
    root = Path(git(path, "rev-parse", "--show-toplevel").strip()).resolve()
    if root != path:
        raise UserError(f"请选择 Git 仓库根目录：{root}")
    return path


def is_ancestor(repo: Path, candidate: str, target: str) -> bool:
    env = os.environ.copy()
    env.update({"GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0"})
    try:
        result = subprocess.run(
            ["git", "-C", str(repo), "merge-base", "--is-ancestor", candidate, target],
            capture_output=True,
            env=env,
            timeout=12,
            check=False, **process_options(),
        )
    except (OSError, subprocess.TimeoutExpired):
        return False
    return result.returncode == 0


def delete_local_ref(repo: Path, branch_name: str, expected_oid: str) -> None:
    """Protect existing worktree HEADs and atomically compare-and-delete the branch ref."""
    common = Path(git(repo, "rev-parse", "--path-format=absolute", "--git-common-dir").strip())
    heads = [common / "HEAD"]
    worktrees = common / "worktrees"
    if worktrees.is_dir():
        heads.extend(directory / "HEAD"
                     for directory in sorted(worktrees.iterdir()) if directory.is_dir())
    # Git 的常规 checkout/switch 操作必须取得 HEAD.lock。锁住已有工作区，
    # 再用旧 OID 条件删除引用，避免检查后切换或分支提交被更新。
    with ExitStack() as cleanup:
        for path in heads:
            lock = Path(str(path) + ".lock")
            try:
                descriptor = os.open(lock, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            except OSError as exc:
                raise UserError("工作区正在执行 Git 操作，未删除本地分支，请稍后重试") from exc
            os.close(descriptor)
            cleanup.callback(lock.unlink, missing_ok=True)
            try:
                value = path.read_text().strip()
            except OSError as exc:
                raise UserError("无法核对工作区状态，未删除本地分支") from exc
            if value == f"ref: refs/heads/{branch_name}":
                raise UserError("分支正在某个工作区使用，未删除本地分支")
            if not value.startswith("ref: ") and not re.fullmatch(r"[0-9a-f]{40,64}", value):
                raise UserError("工作区 HEAD 状态无效，未删除本地分支")
        current_heads = {directory / "HEAD" for directory in worktrees.iterdir() if directory.is_dir()} if worktrees.is_dir() else set()
        if current_heads != set(heads[1:]):
            raise UserError("工作区列表已变化，未删除本地分支，请重新扫描")
        try:
            result = subprocess.run(["git", "-C", str(repo), "update-ref", "--no-deref", "-d",
                                     f"refs/heads/{branch_name}", expected_oid],
                                    capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=12, check=False, **process_options())
        except (OSError, subprocess.TimeoutExpired) as exc:
            raise UserError("本地删除未确认完成，请重新扫描") from exc
        if result.returncode:
            raise UserError("分支提交已变化或引用被锁定，未删除本地分支，请重新扫描")
