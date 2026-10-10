"""One workflow for every project: feature development -> dev testing -> test production."""
import subprocess
from errors import UserError

MODE = 'simple'


def configuration(app, body, existing=None):
    current = dict(existing or {})
    base = app.clean_text(body.get('base_branch', current.get('base_branch') or body.get('test_branch', 'test')), '需求基线', 100, True)
    if base.startswith('-') or subprocess.run(['git', 'check-ref-format', 'refs/heads/' + base], capture_output=True).returncode:
        raise UserError('需求基线分支名无效')
    return MODE, base


def snapshot(app, project):
    repo = app.checked_repo(project['path'])
    raw = app.git(repo, 'for-each-ref', '--format=%(refname) %(objectname)', 'refs/heads', 'refs/remotes/origin')
    refs = dict(line.split(' ', 1) for line in raw.splitlines() if ' ' in line)
    merged = {}
    for role in ('dev', 'test'):
        # Prefer the known remote mainline to unpublished local mainline commits.
        target = next((p + project[role + '_branch'] for p in ('refs/remotes/origin/', 'refs/heads/') if p + project[role + '_branch'] in refs), None)
        merged[role] = set(app.git(repo, 'for-each-ref', '--merged=' + target, '--format=%(refname)', 'refs/heads', 'refs/remotes/origin').splitlines()) if target else None
    with app.connect() as db:
        bases = {r['branch_name']: r['base_oid'] for r in db.execute("SELECT branch_name,base_oid FROM requirements WHERE project_id=? AND deleted=0 AND base_oid<>''", (project['id'],))}
    return repo, refs, merged, bases


def state(app, project, name, facts, base_oid=''):
    repo, refs, merged, bases = facts
    base_oid = base_oid or bases.get(name, '')
    candidates = [p + name for p in ('refs/heads/', 'refs/remotes/origin/') if p + name in refs]
    if not candidates:
        return dict(branch_status='missing', workflow_mode=MODE, workflow_actions=[])
    oid = refs[candidates[0]]
    compatible = all(refs[ref] == oid or app.is_ancestor(repo, refs[ref], oid) for ref in candidates)
    in_role = {role: None if target is None else all(ref in target for ref in candidates) for role, target in merged.items()}
    baseline = name in {project[k] for k in ('dev_branch', 'test_branch', 'prod_branch')} or name == dict(project).get('base_branch')
    fresh = bool(base_oid) and all(int(app.git(repo, 'rev-list', '--count', base_oid + '..' + refs[ref]).strip()) == 0 for ref in candidates)
    actions = []
    if baseline:
        stage, reason = '主线分支', '按项目分支配置识别'
    elif fresh:
        stage, reason = '待开发', '创建分支后尚无新增提交'
    elif in_role['test']:
        stage, reason = '已上线', '当前提交已合并到生产分支 ' + project['test_branch']
    elif in_role['dev']:
        stage, reason = '测试中', '当前提交已合并到测试分支 ' + project['dev_branch']
        actions = ['release']
    else:
        stage, reason = '开发中', '当前提交尚未全部合并到测试分支 ' + project['dev_branch']
        actions = ['submit'] if in_role['dev'] is not None else []
    missing = [label + ' ' + project[role + '_branch'] for role, label in (('dev', '测试分支'), ('test', '生产分支')) if in_role[role] is None]
    if missing:
        reason += '；' + '、'.join(missing) + '缺失，相关合并情况暂无法核对'
    if not compatible and not baseline:
        actions = []
        reason = '本地分支未包含远端引用的全部修改，请先同步后再操作'
    return dict(branch_status='present', source_compatible=compatible, stage=stage, stage_reason=reason, stage_source='git',
                workflow_mode=MODE, workflow_actions=actions, workflow_oid=oid,
                has_work_branch=not baseline, in_dev=in_role['dev'], in_test=in_role['test'], in_prod=in_role['test'])


def record(app, project_id, name, field, oid, summary):
    # Existing records are retained, but manual confirmations no longer determine stages.
    if field not in ('submitted_oid', 'delivered_oid'):
        raise UserError('阶段按分支合并情况自动更新，无需人工确认')
    with app.connect() as db:
        stamp = app.now()
        db.execute(f'INSERT INTO branch_workflow (project_id,branch_name,{field},updated_at) VALUES (?,?,?,?) ON CONFLICT(project_id,branch_name) DO UPDATE SET {field}=excluded.{field},updated_at=excluded.updated_at', (project_id, name, oid, stamp))
        if field == 'delivered_oid':
            db.execute("UPDATE requirements SET stage='已上线',progress=100,updated_at=? WHERE project_id=? AND branch_name=? AND deleted=0", (stamp, project_id, name))
        for req in db.execute('SELECT id FROM requirements WHERE project_id=? AND branch_name=? AND deleted=0', (project_id, name)).fetchall():
            db.execute('INSERT INTO requirement_events (requirement_id,summary,created_at) VALUES (?,?,?)', (req['id'], summary + ' · ' + oid[:8], stamp))


def confirm(app, body):
    raise UserError('阶段按 dev/test 合并情况自动更新，无需人工确认')
