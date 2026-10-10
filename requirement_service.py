"""Requirement validation, persistence and explicit branch association."""
import sqlite3
import uuid
import project_workflow
import storage
from datetime import date, datetime


REQ_STAGES = ('待开发', '开发中', '测试中', '待上线', '待交付上线', '待生产发布', '已上线')


def automatic_priority(release, stage='待开发', reference=None):
    remaining = (date.fromisoformat(release) - (reference or date.today())).days
    return '普通' if stage == '已上线' or remaining > 7 else '重要' if remaining > 3 else '紧急'


def action(app, body, operation):
    req_id = app.clean_text(body.get('id'), '需求编号', 12, True)
    with app.connect() as cleanup:
        storage.purge_expired(cleanup, app.now())
    with app.connect() as db:
        db.execute('BEGIN IMMEDIATE')
        req = db.execute('SELECT * FROM requirements WHERE id=?', (req_id,)).fetchone()
        if not req or (req['deleted'] and operation != 'restore'):
            raise app.UserError('需求不存在或已删除')
        stamp = app.now()
        if operation in ('delete', 'restore'):
            if operation == 'restore':
                conflicts = [dict(row) for row in db.execute('SELECT * FROM requirements WHERE project_id=? AND branch_name=? AND deleted=0 AND id<>?', (req['project_id'], req['branch_name'], req_id))] if req['branch_name'] else []
                app.project_by_id(db, req['project_id'])
                if any(row['stage'] != '已上线' for row in branch_states(app, conflicts)):
                    raise app.UserError('关联分支已被其他进行中的需求使用，请先解除其关联')
            db.execute('UPDATE requirements SET deleted=?,deleted_at=?,updated_at=? WHERE id=?', (int(operation == 'delete'), stamp if operation == 'delete' else '', stamp, req_id))
            summary = '删除需求（保留关联分支）' if operation == 'delete' else '恢复需求'
        elif operation in ('postpone', 'reschedule'):
            release = app.clean_text(body.get('release_date'), '新的上线日期', 10, True)
            if date.fromisoformat(release).isoformat() != release or release == req['release_date']:
                raise app.UserError('请选择与原计划不同的上线日期')
            if body.get('expected_release_date') != req['release_date']:
                raise app.UserError('排期已变化，请刷新后重试')
            current = branch_states(app, [dict(req)])[0]
            if current['stage'] == '已上线':
                raise app.UserError('生产阶段的需求无需调整期限')
            if req['start_date'] and release < req['start_date']:
                raise app.UserError('上线日期不能早于计划开始日期')
            if req['remind_at'] and release < req['remind_at'][:10]:
                raise app.UserError('上线日期不能早于提醒日期，请先调整提醒')
            db.execute('UPDATE requirements SET release_date=?,priority=?,updated_at=? WHERE id=?', (release, automatic_priority(release, current['stage']), stamp, req_id))
            summary = '调整期限：' + req['release_date'] + ' → ' + release
        else:
            raise app.UserError('需求操作无效')
        db.execute('INSERT INTO requirement_events (requirement_id,summary,created_at) VALUES (?,?,?)', (req_id, summary, stamp))
    return {'ok': True, 'id': req_id}


def save(app, body):
    title = app.clean_text(body.get('title'), '需求标题', 120, True)
    description = app.clean_text(body.get('description', ''), '需求描述', 4000)
    release = app.clean_text(body.get('release_date'), '上线日期', 10, True)
    if date.fromisoformat(release).isoformat() != release:
        raise app.UserError('上线日期格式无效')
    stage = body.get('stage', '待开发')
    priority = automatic_priority(release, stage)
    progress = int(body.get('progress', 0))
    if stage not in REQ_STAGES or priority not in ('普通', '重要', '紧急') or not 0 <= progress <= 100:
        raise app.UserError('需求状态或进度无效')
    if stage == '已上线':
        progress = 100
    blocked = app.clean_text(body.get('blocked', ''), '阻塞原因', 500)
    explanation = app.clean_text(body.get('branch_explanation', ''), '分支解释', 500)
    start = app.clean_text(body.get('start_date', ''), '开始日期', 10)
    remind = app.clean_text(body.get('remind_at', ''), '提醒时间', 16)
    if start and (date.fromisoformat(start).isoformat() != start or start > release):
        raise app.UserError('开始日期不能晚于上线日期')
    if remind and (datetime.strptime(remind, '%Y-%m-%dT%H:%M').strftime('%Y-%m-%dT%H:%M') != remind or remind[:10] > release):
        raise app.UserError('提醒时间不能晚于上线日期')
    values = dict(title=title, description=description, release_date=release, priority=priority,
                  stage=stage, progress=progress, blocked=blocked, branch_explanation=explanation,
                  start_date=start, remind_at=remind)
    labels = dict(title='标题', description='需求说明', release_date='计划上线', priority='重要性',
                  stage='阶段', progress='进度', blocked='阻塞', branch_explanation='分支解释',
                  start_date='计划开始', remind_at='提醒时间', project_id='所属项目')
    with app.connect() as db:
        req_id = body.get('id')
        existing = db.execute('SELECT * FROM requirements WHERE id=?', (req_id,)).fetchone() if req_id else None
        if req_id and (not existing or existing['deleted']):
            raise app.UserError('需求不存在')
        project_id = int(body.get('project_id', existing['project_id'] if existing else 0))
        if not existing or project_id != existing['project_id']:
            project = app.project_by_id(db, project_id)
            if project['archived']:
                raise app.UserError('请先恢复项目')
            if existing and existing['branch_name']:
                raise app.UserError('已关联分支的需求不能转移项目')
        values['project_id'] = project_id
        stamp = app.now()
        if existing:
            def display(key, value):
                if key == 'project_id':
                    project_name = db.execute('SELECT name FROM projects WHERE id=?', (value,)).fetchone()
                    return project_name['name'] if project_name else str(value)
                if key == 'progress':
                    return f'{value}%'
                return str(value) if value != '' else '未设置'
            changes = [f"{labels[k]}：{display(k, existing[k])} → {display(k, v)}"
                       for k, v in values.items() if existing[k] != v]
            if changes:
                db.execute('UPDATE requirements SET ' + ','.join(k+'=?' for k in values) + ',updated_at=? WHERE id=?', (*values.values(), stamp, req_id))
                if existing['remind_at'] != remind or (existing['stage'] == '已上线' and stage != '已上线'):
                    db.execute("UPDATE requirements SET reminder_ack_for='' WHERE id=?", (req_id,))
        else:
            req_id = uuid.uuid4().hex[:12]
            db.execute('INSERT INTO requirements (id,' + ','.join(values) + ',created_at,updated_at) VALUES (' + ','.join('?' for _ in range(len(values)+3)) + ')', (req_id, *values.values(), stamp, stamp))
            changes = ['创建需求']
        if changes:
            db.execute('INSERT INTO requirement_events (requirement_id,summary,created_at) VALUES (?,?,?)', (req_id, '；'.join(changes), stamp))
    return {'id': req_id}


def branch_states(app, rows):
    """Derive requirement stage from linked tips, without changing stored business data."""
    with app.connect() as db:
        projects = {p['id']: dict(p) for p in db.execute('SELECT * FROM projects WHERE deleted=0')}
    workflow_facts = {}
    for row in rows:
        row['priority'] = automatic_priority(row['release_date'], row['stage'])
        row['stage_source'] = 'git'
        name = row['branch_name']
        if not name:
            row.update(branch_status='unlinked', workflow_mode='simple', workflow_actions=[], stage='待开发', stage_reason='尚未关联开发分支')
            continue
        project_id = row['project_id']
        project = projects.get(project_id)
        if project:
            try:
                if project_id not in workflow_facts:
                    workflow_facts[project_id] = project_workflow.snapshot(app, project)
                row.update(project_workflow.state(app, project, name, workflow_facts[project_id], row.get('base_oid', '')))
                if row['stage'] == '主线分支':
                    row.update(stage='待开发', stage_reason='关联的是主线分支，请更换为需求分支')
                if row['branch_status'] == 'missing':
                    row.update(stage_source='unavailable', stage_reason='关联分支未找到，阶段暂无法核对')
                if row['stage'] == '已上线':
                    row['progress'] = 100
            except (app.UserError, OSError, ValueError):
                row.update(branch_status='unknown', stage_source='unavailable', stage_reason='仓库读取失败，阶段暂无法核对', workflow_actions=[])
            continue
    for row in rows:
        row['priority'] = automatic_priority(row['release_date'], row['stage'])
    return rows


def branch(app, body):
    req_id = app.clean_text(body.get('id'), '需求编号', 12, True)
    mode = body.get('mode', 'new')
    if mode not in ('new', 'existing', 'unlink'):
        raise app.UserError('分支操作无效')
    # BEGIN IMMEDIATE serializes repeated clicks and keeps the requirement association atomic.
    with app.connect() as db:
        db.execute('BEGIN IMMEDIATE')
        req = db.execute('SELECT * FROM requirements WHERE id=?', (req_id,)).fetchone()
        if not req or req['deleted']:
            raise app.UserError('需求不存在')
        previous = req['branch_name']
        replacing = body.get('replace') is True
        if mode == 'unlink' or replacing:
            if body.get('expected_branch_name') != previous:
                raise app.UserError('分支关联已变化，请刷新后重试')
        elif previous:
            raise app.UserError('这个需求已经创建了分支')
        stamp = app.now()
        if mode == 'unlink':
            if previous:
                db.execute("UPDATE requirements SET branch_name='',base_branch='',base_oid='',updated_at=? WHERE id=?", (stamp, req_id))
                db.execute('INSERT INTO requirement_events (requirement_id,summary,created_at) VALUES (?,?,?)',
                           (req_id, '解除分支关联：' + previous + ' → 未关联', stamp))
            return {'ok': True, 'branch_name': ''}
        branch = app.clean_text(body.get('branch_name'), '分支名称', 160, True)
        if previous == branch:
            raise app.UserError('请选择与当前关联不同的分支')
        project = app.project_by_id(db, req['project_id'])
        if project['archived']:
            raise app.UserError('请先恢复项目')
        repo = app.checked_repo(project['path'])
        app.git(repo, 'check-ref-format', 'refs/heads/' + branch)
        if branch.startswith('-'):
            raise app.UserError('分支名不能以减号开头')
        refs = app.git(repo, 'for-each-ref', '--format=%(refname)', 'refs/heads', 'refs/remotes/origin').splitlines()
        if mode == 'existing':
            if 'refs/heads/' + branch not in refs and 'refs/remotes/origin/' + branch not in refs:
                raise app.UserError('分支不存在，请重新选择本机已有分支')
            conflicts = [dict(row) for row in db.execute('SELECT * FROM requirements WHERE project_id=? AND branch_name=? AND deleted=0 AND id<>?',
                                  (req['project_id'], branch, req_id))]
            conflict = next((row for row in branch_states(app, conflicts) if row['stage'] != '已上线'), None)
            if conflict:
                raise app.UserError('这个分支已关联进行中的需求：' + conflict['title'])
            db.execute("UPDATE requirements SET branch_name=?,base_branch='',base_oid='',updated_at=? WHERE id=?", (branch, stamp, req_id))
            summary = '更换分支关联：' + previous + ' → ' + branch if previous else '关联已有分支：' + branch
            db.execute('INSERT INTO requirement_events (requirement_id,summary,created_at) VALUES (?,?,?)', (req_id, summary, stamp))
            return {'ok': True, 'branch_name': branch}
        if 'refs/heads/' + branch in refs or 'refs/remotes/origin/' + branch in refs:
            raise app.UserError('分支名称已存在，请换一个名称')
        base = app.clean_text(body.get('base_branch', dict(project).get('base_branch') or 'test'), '基准分支', 160, True)
        base_ref = 'refs/heads/' + base
        if base_ref not in refs:
            base_ref = 'refs/remotes/origin/' + base
        if base_ref not in refs:
            raise app.UserError('基准分支不存在，请选择本机已有分支')
        oid = app.git(repo, 'rev-parse', '--verify', base_ref + '^{commit}').strip()
        app.git(repo, 'branch', '--', branch, oid)
        try:
            db.execute('UPDATE requirements SET branch_name=?,base_branch=?,base_oid=?,updated_at=? WHERE id=?', (branch, base, oid, stamp, req_id))
            summary = '创建并更换分支关联：' + previous + ' → ' + branch if previous else '创建并关联分支：' + branch
            db.execute('INSERT INTO requirement_events (requirement_id,summary,created_at) VALUES (?,?,?)', (req_id, summary, stamp))
            db.commit()
        except sqlite3.Error:
            app.git(repo, 'update-ref', '-d', 'refs/heads/' + branch, oid)
            raise
    app.invalidate_scan_cache(req['project_id'])
    return {'ok': True, 'branch_name': branch}




def acknowledge(app, body):
    with app.connect() as db:
        req = db.execute('SELECT * FROM requirements WHERE id=?', (body.get('id'),)).fetchone()
        if not req or req['deleted']:
            raise app.UserError('需求不存在')
        if not req['remind_at'] or body.get('remind_at') != req['remind_at']:
            raise app.UserError('提醒时间已更新，请刷新后重试')
        if req['stage'] == '已上线' or datetime.now().strftime('%Y-%m-%dT%H:%M') < req['remind_at']:
            raise app.UserError('这个提醒尚未到期')
        if req['reminder_ack_for'] != req['remind_at']:
            db.execute('UPDATE requirements SET reminder_ack_for=? WHERE id=?', (req['remind_at'], req['id']))
            db.execute('INSERT INTO requirement_events (requirement_id,summary,created_at) VALUES (?,?,?)', (req['id'], '已处理上线提醒', app.now()))
    return {'ok': True}
