"""Read-only task report drafts based on branch tips and their changed file scope."""
import re
from datetime import date, datetime
from pathlib import Path

HEADERS = ['系统/项目', '需求标题', '负责人员', '开始时间', '完成时间', '状态', '代码分支', '备注(遗留问题)']


def source_scope(path):
    parts = path.split('/')
    index = parts.index('src')
    depth = 4 if parts[index + 1:index + 3] == ['components', 'page'] else 3
    return '/'.join(parts[:index + depth])


def subject_title(subject):
    """Keep the commit's work description, without Git notation in the title."""
    match = re.match(r'^(?:feat|fix|refactor|perf)(?:\(([^)]*)\))?:\s*(.+)$', subject, re.I)
    if not match:
        return subject
    scope, description = match.groups()
    return f'{scope}：{description}' if scope and not description.startswith(scope) else description


def business_scope(subject):
    match = re.match(r'^(?:feat|fix|refactor|perf)(?:\(([^)]*)\))?:', subject, re.I)
    scope = match.group(1).strip() if match and match.group(1) else None
    if not scope:
        marked = re.match(r'^【([^】]+)】', subject)
        scope = marked.group(1).strip() if marked else None
    # Technical subscopes can describe the same business task. Keep the alias
    # explicit: substring matching would also merge unrelated login features.
    if scope in {'登录态', '路由登录态'}:
        return '登录态'
    if scope:
        return scope
    description = subject_title(subject)
    # Unscoped legacy commits still carry business evidence in their subjects.
    # Restrict token matching to authentication context to avoid CSRF/design tokens.
    if re.search(r'登录|(?:旧|失效|换新|刷新|传递)\s*token|token\s*(?:失效|过期)', description, re.I):
        return '登录态'
    return None


def group_work(commits):
    """Group a business task, including known aliases and legacy subject evidence."""
    groups = {}
    for commit in commits:
        scope = business_scope(commit['subject'])
        key = ('scope', scope.removesuffix('管理')) if scope else ('commit', commit['sha'])
        group = groups.setdefault(key, {'scope': scope, 'commits': []})
        if scope and len(scope) > len(group['scope'] or ''):
            group['scope'] = scope
        group['commits'].append(commit)
    return list(groups.values())


def grouped_title(scope, commits):
    if scope == '登录态' and len(commits) > 1:
        evidence = '\n'.join(c['subject'] for c in commits)
        actions = [label for pattern, label in (
            (r'token', 'token 处理'),
            (r'页面刷新', '页面刷新检测'),
            (r'跳转|重定向', '登录跳转'),
            (r'退出登录', '退出登录处理'),
        ) if re.search(pattern, evidence, re.I)]
        if actions:
            return '【登录态】完善' + '、'.join(actions)
    descriptions = []
    for commit in commits:
        title = subject_title(commit['subject'])
        description = title.split('：', 1)[-1] if business_scope(commit['subject']) else title
        if description not in descriptions:
            descriptions.append(description)
    if len(descriptions) == 1:
        return f'【{scope}】{descriptions[0]}' if scope else descriptions[0]
    featured = next((subject_title(c['subject']).split('：', 1)[-1] for c in commits
                     if c['subject'].lower().startswith('feat')), None)
    picked = []
    for description in (descriptions[0], featured, descriptions[-1]):
        if description and description not in picked:
            picked.append(description)
    prefix = f'【{scope}】' if scope else ''
    return prefix + '、'.join(picked) + f'等 {len(commits)} 条提交'


def parse_commits(app, output, start, end, author):
    commits = []
    for record in output.split('\x1e'):
        fields = record.split('\x00', 5)
        if len(fields) != 6 or fields[2] != author:
            continue
        committed = datetime.fromisoformat(fields[1]).astimezone().date()
        if not start <= committed <= end or re.match(r'^(chore|docs|style)(\([^)]*\))?:', fields[3]):
            continue
        all_paths = [path for path in fields[5].splitlines() if path.strip()]
        changed = [path for path in all_paths if 'src' in path.split('/') and app.estimate_file_category(path)]
        if changed:
            commits.append({'sha': fields[0].strip(), 'date': committed.isoformat(), 'subject': fields[3],
                            'body': fields[4].strip(), 'files': all_paths, 'source_files': changed})
    return sorted(commits, key=lambda commit: (commit['date'], commit['sha']))


def ref_snapshot(app, repo):
    output = app.git(repo, 'for-each-ref', '--format=%(refname)%00%(objectname)',
                     'refs/heads', 'refs/remotes/origin')
    return dict(line.split('\x00', 1) for line in output.splitlines())


def project_rows(app, project, start, end, author, notes, requirements):
    repo = app.checked_repo(project['path'])
    facts, _ = app.cached_branch_facts(project)
    snapshot = ref_snapshot(app, repo)
    bases = {project[key] for key in ('dev_branch', 'test_branch', 'prod_branch')} | {'dev', 'test', 'master', 'main'}
    branches = {}
    for branch in facts:
        name = branch['name']
        if name in bases or name.startswith(('codex/', 'release/', project['prod_branch'] + '_')):
            continue
        prefix = 'refs/remotes/origin/' if branch['remote'] else 'refs/heads/'
        ref = prefix + name
        oid = (branch['remote'] or branch['local'])['oid']
        if snapshot.get(ref) != oid:
            raise app.UserError('分支引用已变化，请重新扫描后生成报表')
        branches[name] = {**branch, 'ref': ref, 'oid': oid}
    if not branches:
        return []

    # Read the union once: Git emits each SHA once, regardless of branch count.
    tips = sorted({branch['oid'] for branch in branches.values()})
    output = app.git(repo, '-c', 'core.quotePath=false', 'log', '--no-merges',
                     f'--since-as-filter={start.isoformat()}T00:00:00',
                     f'--until={end.isoformat()}T23:59:59',
                     '--format=%x1e%H%x00%cI%x00%an%x00%s%x00%b%x00', '--name-only', *tips, '--')
    commits = parse_commits(app, output, start, end, author)
    inherited = {}
    for name in branches:
        base = requirements.get((project['id'], name), {}).get('base_oid')
        if base and base not in inherited:
            # A recorded creation base is immutable evidence. Do not subtract the
            # current mainline: that would discard delivered/merged work.
            inherited[base] = set(app.git(repo, 'rev-list',
                                         f'--since-as-filter={start.isoformat()}T00:00:00', base, '--').splitlines())

    baseline_refs = {}
    for role, key in (('dev', 'dev_branch'), ('test', 'test_branch'), ('prod', 'prod_branch')):
        baseline_refs[role] = next((prefix + project[key] for prefix in ('refs/remotes/origin/', 'refs/heads/')
                                    if prefix + project[key] in snapshot), None)
    buckets = {}
    for commit in commits:
        contains = set(app.git(repo, 'for-each-ref', '--contains=' + commit['sha'], '--format=%(refname)',
                               'refs/heads', 'refs/remotes/origin').splitlines())
        owners = tuple(sorted(name for name, branch in branches.items() if branch['ref'] in contains
                             and commit['sha'] not in inherited.get(
                                 requirements.get((project['id'], name), {}).get('base_oid'), set())))
        if not owners:
            continue
        status = next((label for role, label in (('prod', '已进生产分支'), ('test', '已进测试分支'), ('dev', '已进开发分支'))
                       if baseline_refs[role] in contains),
                      '待确认' if any(ref is None for ref in baseline_refs.values()) else '开发中')
        buckets.setdefault((owners, status), []).append(commit)

    # Contains queries read live refs; reject a moving snapshot rather than
    # silently dropping or misassigning commits if another Git tool updates refs.
    if ref_snapshot(app, repo) != snapshot:
        raise app.UserError('生成期间 Git 引用发生变化，请重新生成报表')

    rows = []
    for (owners, status), bucket in buckets.items():
        shared = len(owners) > 1
        name = owners[0]
        requirement = requirements.get((project['id'], name), {})
        note = notes.get((project['id'], name), {}) if not shared else {}
        title = (requirement.get('title') or note.get('purpose')) if not shared else None
        title_source = '关联需求' if requirement.get('title') else '分支用途'
        groups = [{'scope': None, 'commits': bucket}] if title else group_work(bucket)
        for work in groups:
            group = work['commits']
            row_source = title_source if title else ('同模块提交摘要（请复核）' if len(group) > 1 else '提交主题草稿')
            if shared:
                row_source = '共享提交（归属待确认）'
            scopes = sorted({source_scope(path) for commit in group for path in commit['source_files']})
            evidence = f"{len(group)} 条同范围提交；日期为所选时间内提交日期，完成时间不代表验收；范围：" + '、'.join(scopes)
            if shared:
                evidence += '；公共历史仅计一次，需求归属待确认；候选分支：' + '、'.join(owners)
            elif requirement.get('base_oid'):
                evidence += '；已排除需求分支创建基准及其历史提交'
            else:
                evidence += '；未记录创建基准，分支可达历史不等于需求归属，请核对提交明细'
            if any(ref is None for ref in baseline_refs.values()):
                evidence += '；部分主线缺失'
            rows.append({'project_id': project['id'],
                         'cells': [project['name'], title or grouped_title(work['scope'], group),
                                   author, group[0]['date'], group[-1]['date'], status, '、'.join(owners), note.get('keep_reason', '')],
                         'title_source': row_source, 'evidence': evidence, 'commits': group,
                         'candidate_branches': list(owners), 'attribution_pending': shared})
    return rows


def generate(app, start_date, end_date, project_id='all'):
    if not all(isinstance(value, str) and re.fullmatch(r'\d{4}-\d{2}-\d{2}', value) for value in (start_date, end_date)):
        raise app.UserError('请选择有效的起止日期')
    try:
        start, end = date.fromisoformat(start_date), date.fromisoformat(end_date)
    except ValueError as exc:
        raise app.UserError('请选择有效的起止日期') from exc
    if start > end:
        raise app.UserError('结束日期不能早于开始日期')
    with app.connect() as db:
        projects = [dict(project) for project in db.execute('SELECT * FROM projects WHERE archived=0 AND deleted=0 ORDER BY id')]
        author = db.execute("SELECT value FROM app_settings WHERE key='git_author'").fetchone()[0]
        notes = {(row['project_id'], row['branch_name']): dict(row) for row in db.execute('SELECT * FROM branch_notes')}
        requirements = {(row['project_id'], row['branch_name']): dict(row) for row in db.execute(
            "SELECT * FROM requirements WHERE branch_name != '' ORDER BY updated_at,id")}
    rows, errors = [], []
    for project in projects:
        if project_id != 'all' and str(project['id']) != project_id:
            continue
        try:
            rows.extend(project_rows(app, project, start, end, author, notes, requirements))
        except app.UserError as exc:
            errors.append({'project': project['name'], 'error': str(exc)})
    rows.sort(key=lambda row: (row['cells'][4], row['cells'][0], row['cells'][6]), reverse=True)
    return {'headers': HEADERS, 'rows': rows, 'errors': errors, 'period_start': start.isoformat(),
            'period_end': end.isoformat(), 'author': author}
