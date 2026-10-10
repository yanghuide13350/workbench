"""Merge a pinned source into the latest origin target in an isolated worktree."""
import os
import re
import subprocess
import tempfile
import uuid
from contextlib import ExitStack
from pathlib import Path
from errors import UserError
import project_workflow
from git_ops import git, checked_repo, is_ancestor, process_options


def command(repo, *args, timeout=90):
    env = {**os.environ, 'GIT_TERMINAL_PROMPT': '0', 'GIT_MERGE_AUTOEDIT': 'no'}
    try:
        return subprocess.run(['git', '-C', str(repo), *args], capture_output=True,
                              text=True, encoding='utf-8', errors='replace', env=env,
                              timeout=timeout, **process_options())
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise UserError('Git 操作未确认完成，请检查远端和本机分支状态后重试') from exc


def checked_out(repo, target):
    return f'branch refs/heads/{target}' in git(repo, 'worktree', 'list', '--porcelain').splitlines()


def update_local(repo, target, oid, old):
    common = Path(git(repo, 'rev-parse', '--path-format=absolute', '--git-common-dir').strip())
    heads = [common / 'HEAD']
    worktrees = common / 'worktrees'
    if worktrees.exists():
        heads += [p / 'HEAD' for p in worktrees.iterdir() if p.is_dir()]
    with ExitStack() as stack:
        for head in heads:
            lock = Path(str(head) + '.lock')
            fd = os.open(lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            os.close(fd); stack.callback(lock.unlink, missing_ok=True)
            if head.read_text().strip() == f'ref: refs/heads/{target}':
                raise UserError('目标分支已被工作区检出')
        if checked_out(repo, target):
            raise UserError('目标分支已被工作区检出')
        git(repo, 'update-ref', f'refs/heads/{target}', oid, old or '0' * len(oid))


def release(app, body):
    project_id = int(body.get('project_id', 0))
    source = app.clean_text(body.get('branch_name'), '来源分支', 200, True)
    target = app.clean_text(body.get('target_branch'), '目标分支', 100, True)
    expected = body.get('expected_oid')
    if not isinstance(expected, str) or not re.fullmatch(r'[0-9a-f]{40,64}', expected):
        raise UserError('分支提交标识无效，请重新扫描')
    with app.connect() as db:
        project = dict(app.project_by_id(db, project_id))
    if target not in (project['dev_branch'], project['test_branch']):
        raise UserError('只允许合并到测试或生产分支，master 不参与此流程')
    current = project_workflow.state(app, project, source, project_workflow.snapshot(app, project))
    if current.get('workflow_oid') != expected:
        raise UserError('来源分支已变化，请重新扫描')
    if not current.get('source_compatible', True):
        raise UserError('本地分支未包含远端引用的全部修改，请先同步')
    if current.get('stage') == '已上线':
        raise UserError('当前分支提交已在目标分支中，无需重复上线')
    if project['archived']:
        raise UserError('项目已停用，请先恢复项目')
    if source == target or source in {project['dev_branch'], project['test_branch'], project['prod_branch']}:
        raise UserError('请选择一个功能分支上线，来源和目标不能相同')
    repo = checked_repo(project['path'])
    for name in (source, target):
        git(repo, 'check-ref-format', 'refs/heads/' + name)
    common = Path(git(repo, 'rev-parse', '--path-format=absolute', '--git-common-dir').strip())
    lock = common / 'workbench-release.lock'
    try:
        fd = os.open(lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    except OSError as exc:
        raise UserError('该仓库正在执行上线操作，请稍后重试') from exc
    os.close(fd)
    try:
        local_ref = 'refs/heads/' + source
        local_source = command(repo, 'show-ref', '--verify', '--hash', local_ref, timeout=12)
        source_ref = local_ref if local_source.returncode == 0 else 'refs/remotes/origin/' + source
        if git(repo, 'rev-parse', '--verify', source_ref + '^{commit}').strip() != expected:
            raise UserError('来源分支已变化，请重新扫描后上线')
        if checked_out(repo, target):
            raise UserError(f'{target} 正在某个工作区使用，请先切换到其他分支再上线')
        if git(repo, 'status', '--porcelain').strip():
            raise UserError('当前工作区有未提交修改，请先提交或暂存后再上线')
        refs = [f'+refs/heads/{target}:refs/remotes/origin/{target}']
        if local_source.returncode != 0:
            refs.append(f'+refs/heads/{source}:refs/remotes/origin/{source}')
        if command(repo, 'fetch', '--no-tags', 'origin', *refs).returncode:
            raise UserError('拉取目标分支失败，请检查 origin、网络和访问权限')
        if git(repo, 'rev-parse', source_ref).strip() != expected:
            raise UserError('远端来源分支已变化，请重新扫描后上线')
        base = git(repo, 'rev-parse', 'refs/remotes/origin/' + target).strip()
        if is_ancestor(repo, expected, base):
            raise UserError('当前分支提交已在目标分支中，无需重复上线')
        local = command(repo, 'show-ref', '--verify', '--hash', 'refs/heads/' + target, timeout=12)
        old = local.stdout.strip() if local.returncode == 0 else None
        if old and not is_ancestor(repo, old, base):
            raise UserError(f'本地 {target} 有未推送提交或已分叉，请先同步，避免遗漏本地工作')
        with tempfile.TemporaryDirectory(prefix='workbench-release-') as folder:
            worktree = Path(folder) / 'merge'
            hooks = Path(folder) / 'hooks'; hooks.mkdir()
            if command(repo, '-c', f'core.hooksPath={hooks}', 'worktree', 'add', '--detach', str(worktree), base).returncode:
                raise UserError('无法创建合并工作区，请检查 Git 工作区状态')
            try:
                result = command(worktree, '-c', f'core.hooksPath={hooks}', '-c', 'commit.gpgsign=false', 'merge', '--no-edit', expected)
                if result.returncode:
                    files = git(worktree, 'diff', '--name-only', '--diff-filter=U').strip()
                    raise UserError('合并冲突，未推送，原工作区保持不变：' + files[:500] if files else '合并失败，未推送；请检查 Git 用户姓名、邮箱和合并条件')
                merged = git(worktree, 'rev-parse', 'HEAD').strip()
                if git(repo, 'rev-parse', source_ref).strip() != expected:
                    raise UserError('来源分支在合并期间已变化，未推送，请重新扫描')
                recovery = 'refs/workbench/releases/' + uuid.uuid4().hex
                git(repo, 'update-ref', recovery, merged)
                try:
                    pushed = command(repo, '-c', f'core.hooksPath={hooks}', 'push', '--porcelain', 'origin', f'{merged}:refs/heads/{target}')
                    if pushed.returncode:
                        raise UserError('推送失败：目标分支可能已更新或没有推送权限，请重新扫描后重试。合并提交已保留：' + merged[:8])
                except UserError:
                    confirmed = command(repo, 'ls-remote', '--heads', 'origin', 'refs/heads/' + target)
                    if confirmed.returncode or not confirmed.stdout.startswith(merged + '\t'):
                        raise
                warning = ''
                try:
                    update_local(repo, target, merged, old)
                except (UserError, OSError):
                    warning = f'远端推送已成功，本地 {target} 状态已变化，请手动同步。'
                stage = '测试中' if target == project['dev_branch'] else '已上线'
                field = 'submitted_oid' if target == project['dev_branch'] else 'delivered_oid'
                summary = ('提测到 ' if target == project['dev_branch'] else '发布到生产分支 ') + target
                project_workflow.record(app, project_id, source, field, expected, summary)
                with app.connect() as db:
                    db.execute('INSERT INTO branch_notes (project_id,branch_name,work_stage,updated_at) VALUES (?,?,?,?) ON CONFLICT(project_id,branch_name) DO UPDATE SET work_stage=excluded.work_stage,updated_at=excluded.updated_at', (project_id, source, stage, app.now()))
                note_id = None
                if stage == '已上线':
                    try:
                        import release_notes
                        note_id = release_notes.create(app, project, source, base, expected, merged)
                    except Exception:
                        import logging
                        logging.exception('Production push succeeded; release-note capture failed')
                        warning += '生产分支推送已成功，但发版说明未保存。'
                return {'ok': True, 'target_branch': target, 'commit': merged, 'stage': stage, 'warning': warning, 'release_note_id': note_id}
            finally:
                removed = command(repo, 'worktree', 'remove', '--force', '--force', str(worktree), timeout=12)
                if removed.returncode:
                    # Only remove the registration belonging to our disposable worktree.
                    registrations = common / 'worktrees'
                    if registrations.exists():
                        import shutil
                        for registration in registrations.iterdir():
                            gitdir = registration / 'gitdir'
                            if gitdir.is_file() and Path(gitdir.read_text().strip()).parent == worktree:
                                shutil.rmtree(registration)

    finally:
        lock.unlink(missing_ok=True)
        app.invalidate_scan_cache(project_id)
