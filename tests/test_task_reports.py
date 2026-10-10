import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import subprocess
from datetime import date, timedelta
import app
import task_reports

class TaskReportTests(unittest.TestCase):
    def test_tip_evidence_author_and_week(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / 'repo'; repo.mkdir()
            def git(*args):
                return subprocess.run(['git','-C',str(repo),*args],check=True,capture_output=True,text=True).stdout.strip()
            git('init','-q','-b','master'); git('config','user.name','杨慧德'); git('config','user.email','test@example.invalid')
            (repo/'src/views/items').mkdir(parents=True)
            file = repo/'src/views/items/index.vue'; file.write_text('initial')
            git('add','.'); git('commit','-qm','chore: initial')
            git('branch','dev'); git('branch','test'); git('switch','-qc','列表管理')
            file.write_text('feature'); git('commit','-qam','feat: 新增列表搜索')
            git('switch','-q','master'); git('switch','-qc','other')
            file.write_text('unrelated'); git('commit','-qam','fix: 其他分支独有修改')
            git('switch','-q','dev'); git('merge','--ff-only','-q','列表管理')
            with patch.object(app,'DB_PATH',Path(tmp)/'private/db.sqlite3'), patch.object(app,'DEFAULT_REPO',Path(tmp)/'missing'):
                app.init_db()
                with app.connect() as db:
                    db.execute("UPDATE app_settings SET value='杨慧德' WHERE key='git_author'")
                    db.execute('INSERT INTO projects(name,path,created_at) VALUES(?,?,?)',('测试项目',str(repo),app.now()))
                today = date.today()
                week_start = today - timedelta(days=today.weekday())
                week_end = week_start + timedelta(days=6)
                result = task_reports.generate(app,week_start.isoformat(),week_end.isoformat())
                row = next(r for r in result['rows'] if r['cells'][6] == '列表管理')
                self.assertEqual(row['cells'][5],'已进开发分支')
                self.assertEqual(row['cells'][0], '测试项目')
                self.assertEqual(row['cells'][1], '新增列表搜索')
                self.assertEqual([c['subject'] for c in row['commits']],['feat: 新增列表搜索'])
                self.assertEqual(result['period_start'], week_start.isoformat())
                self.assertEqual(result['period_end'], week_end.isoformat())
                self.assertEqual(len(task_reports.generate(app,today.isoformat(),today.isoformat())['rows']), 2)
                month_start = today.replace(day=1)
                next_month = (month_start.replace(day=28) + timedelta(days=4)).replace(day=1)
                month_end = next_month - timedelta(days=1)
                self.assertEqual(len(task_reports.generate(app,month_start.isoformat(),month_end.isoformat())['rows']), 2)
                git('switch','-q','test'); git('merge','--ff-only','-q','列表管理')
                tested = task_reports.generate(app,week_start.isoformat(),week_end.isoformat())
                self.assertEqual(next(r for r in tested['rows'] if r['cells'][6]=='列表管理')['cells'][5], '已进测试分支')
                git('switch','-q','master'); git('merge','--ff-only','-q','列表管理')
                released = task_reports.generate(app,week_start.isoformat(),week_end.isoformat())
                self.assertEqual(next(r for r in released['rows'] if r['cells'][6]=='列表管理')['cells'][5], '已进生产分支')
                previous_week = (week_start - timedelta(days=7)).isoformat()
                previous_end = (week_start - timedelta(days=1)).isoformat()
                self.assertEqual(task_reports.generate(app,previous_week,previous_end)['rows'], [])
                with app.connect() as db:
                    db.execute("UPDATE app_settings SET value='其他人' WHERE key='git_author'")
                self.assertEqual(task_reports.generate(app,week_start.isoformat(),week_end.isoformat())['rows'],[])
    def test_invalid_filter(self):
        for start, end in [('2026-13-01','2026-09-30'),('bad','2026-09-30'),('2026-09-01','2026-09-99'),('2026-9-1','2026-09-30'),('2026-10-01','2026-09-30')]:
            with self.assertRaises((ValueError, app.UserError)):
                task_reports.generate(app,start,end)

    def test_nested_backend_source_survives_merge_tip(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / 'backend'; repo.mkdir()
            def git(*args):
                return subprocess.run(['git','-C',str(repo),*args],check=True,capture_output=True,text=True).stdout.strip()
            git('init','-q','-b','master')
            git('config','user.name','杨慧德'); git('config','user.email','test@example.invalid')
            source = repo/'module/src/main/java/Service.java'
            source.parent.mkdir(parents=True)
            source.write_text('class Service {}')
            git('add','.'); git('commit','-qm','chore: initial')
            git('branch','dev'); git('branch','test')
            git('switch','-qc','file-feature')
            source.write_text('class Service { int count; }')
            git('commit','-am','修复文件数量','-m','统一分组详情取值口径。')
            source.write_text('class Service { int count; int total; }')
            git('commit','-am','补齐汇总字段')
            git('switch','-q','master'); git('switch','-qc','documentation')
            (repo/'README.md').write_text('documentation')
            git('add','.'); git('commit','-qm','docs: update')
            git('switch','-q','file-feature'); git('merge','--no-ff','-q','-m','merge documentation','documentation')
            with patch.object(app,'DB_PATH',Path(tmp)/'private/db.sqlite3'), patch.object(app,'DEFAULT_REPO',Path(tmp)/'missing'):
                app.init_db()
                with app.connect() as db:
                    db.execute("UPDATE app_settings SET value='杨慧德' WHERE key='git_author'")
                    db.execute('INSERT INTO projects(name,path,created_at) VALUES(?,?,?)',('后端',str(repo),app.now()))
                day = date.today().isoformat()
                result = task_reports.generate(app,day,day)
                rows = [r for r in result['rows'] if r['cells'][6] == 'file-feature']
                self.assertCountEqual([r['cells'][1] for r in rows], ['修复文件数量', '补齐汇总字段'])
                row = next(r for r in rows if r['cells'][1] == '修复文件数量')
                self.assertEqual(row['title_source'], '提交主题草稿')
                self.assertEqual([c['subject'] for c in row['commits']], ['修复文件数量'])
                self.assertEqual(row['commits'][0]['body'], '统一分组详情取值口径。')
                self.assertIn('module/src/main/java/Service.java', row['commits'][0]['files'])
                self.assertEqual(len(row['commits'][0]['sha']), 40)
                self.assertIn('module/src/main/java', row['evidence'])
                self.assertFalse(any(r['cells'][6] == 'documentation' for r in result['rows']))
                with app.connect() as db:
                    project_id = db.execute("SELECT id FROM projects WHERE name='后端'").fetchone()[0]
                    db.execute('INSERT INTO requirements(id,project_id,title,release_date,branch_name,created_at,updated_at) VALUES(?,?,?,?,?,?,?)',
                               ('files',project_id,'文件数量修复',day,'file-feature',app.now(),app.now()))
                grouped = [r for r in task_reports.generate(app,day,day)['rows'] if r['cells'][6] == 'file-feature']
                self.assertEqual(len(grouped), 1)
                self.assertEqual(grouped[0]['cells'][1], '文件数量修复')
                self.assertEqual(grouped[0]['title_source'], '关联需求')
                self.assertEqual(len(grouped[0]['commits']), 2)

    def test_subject_title_preserves_work_without_git_prefix(self):
        self.assertEqual(task_reports.subject_title('feat(自定义配置): 新增界面布局与显示配置'), '自定义配置：新增界面布局与显示配置')
        self.assertEqual(task_reports.subject_title('fix(文件管理): 行内下载表单改调按分组专用接口'), '文件管理：行内下载表单改调按分组专用接口')
        self.assertEqual(task_reports.subject_title('修复分组详情列表行文件数取值口径'), '修复分组详情列表行文件数取值口径')

    def test_same_business_scope_groups_distinct_scope_stays_separate(self):
        commits = [
            {'sha': '1', 'subject': 'fix(文件管理): 调整分组下载'},
            {'sha': '2', 'subject': 'feat(文件): 补齐导入限制'},
            {'sha': '3', 'subject': 'fix(登录态): 修复外部跳转'},
        ]
        groups = task_reports.group_work(commits)
        self.assertEqual([len(g['commits']) for g in groups], [2, 1])
        self.assertEqual(groups[0]['scope'], '文件管理')
        title = task_reports.grouped_title(groups[0]['scope'], groups[0]['commits'])
        self.assertIn('调整分组下载', title)
        self.assertIn('补齐导入限制', title)

    def test_login_task_combines_legacy_subjects_and_router_alias(self):
        subjects = [
            'fix: token失效及退出登录时关闭当前浏览器标签页，不再跳转workspaceHome',
            'fix(路由登录态): 修复外部跳转复用失效 token',
            'fix: 添加页面刷新检测，防止重复使用旧 token',
            'fix(界面显示配置): 修正显示模式输入提示文案',
            'fix: 更新授权相关的cookie处理，统一使用accessPage',
            'fix(登录态): 支持测试环境安全跳转本地开发页',
            "fix: 更新跳转路径，将登录后的重定向和token失效后的重定向改为'/workspaceHome'",
            'fix(登录页样式): 调整背景',
            'fix: 更新 CSRF token 校验',
        ]
        groups = task_reports.group_work([
            {'sha': str(index), 'subject': subject} for index, subject in enumerate(subjects)
        ])
        self.assertEqual([len(g['commits']) for g in groups], [5, 1, 1, 1, 1])
        self.assertEqual(groups[0]['scope'], '登录态')
        self.assertNotIn('条提交', task_reports.grouped_title('登录态', groups[0]['commits']))

class ReportAttributionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.repo = Path(self.temp.name) / 'repo'
        self.repo.mkdir()
        self.git('init', '-q', '-b', 'master')
        self.git('config', 'user.name', '审查作者')
        self.git('config', 'user.email', 'audit@example.invalid')
        (self.repo / 'src').mkdir()
        self.source = self.repo / 'src/a.js'
        self.commit('base', 'chore: initial')
        self.git('branch', 'dev'); self.git('branch', 'test')
        self.db_patch = patch.object(app, 'DB_PATH', Path(self.temp.name) / 'private/db.sqlite3')
        self.repo_patch = patch.object(app, 'DEFAULT_REPO', Path(self.temp.name) / 'missing')
        self.db_patch.start(); self.repo_patch.start()
        app.init_db()
        with app.connect() as db:
            db.execute('INSERT INTO projects(id,name,path,created_at) VALUES(1,?,?,?)', ('审查项目', str(self.repo), app.now()))
            db.execute("UPDATE app_settings SET value='审查作者' WHERE key='git_author'")
        self.day = date.today().isoformat()

    def tearDown(self):
        self.db_patch.stop(); self.repo_patch.stop(); self.temp.cleanup()

    def git(self, *args):
        return subprocess.run(['git', '-C', str(self.repo), *args], check=True, capture_output=True, text=True).stdout.strip()

    def commit(self, content, subject):
        self.source.write_text(content)
        self.git('add', '.'); self.git('commit', '-qm', subject)
        return self.git('rev-parse', 'HEAD')

    def report(self):
        return task_reports.generate(app, self.day, self.day)

    def link(self, branch, title, base=''):
        with app.connect() as db:
            db.execute('INSERT INTO requirements(id,project_id,title,release_date,branch_name,base_oid,created_at,updated_at) VALUES(?,1,?,?,?,?,?,?)',
                       (branch, title, self.day, branch, base, app.now(), app.now()))

    def test_shared_commit_is_once_and_does_not_take_an_arbitrary_requirement_title(self):
        self.git('switch', '-qc', 'feature/one')
        oid = self.commit('one', 'feat(列表): 新增列表搜索')
        self.git('branch', 'feature/two')
        self.link('feature/one', '需求甲'); self.link('feature/two', '需求乙')
        result = self.report()
        self.assertEqual(result['errors'], [])
        self.assertEqual(len(result['rows']), 1)
        row = result['rows'][0]
        self.assertTrue(row['attribution_pending'])
        self.assertCountEqual(row['candidate_branches'], ['feature/one', 'feature/two'])
        self.assertEqual([commit['sha'] for commit in row['commits']], [oid])
        self.assertNotIn(row['cells'][1], ['需求甲', '需求乙'])

    def test_recorded_base_excludes_inherited_work_but_keeps_delivered_work(self):
        self.git('switch', '-qc', 'feature/one')
        first = self.commit('one', 'feat(列表): 新增列表搜索')
        self.git('switch', '-q', 'master'); self.git('merge', '-q', '--ff-only', 'feature/one')
        self.git('switch', '-qc', 'feature/two')
        second = self.commit('two', 'feat(文件): 新增分组下载')
        self.link('feature/two', '文件下载需求', first)
        result = self.report()
        self.assertEqual(result['errors'], [])
        self.assertEqual(len(result['rows']), 2)
        first_row = next(row for row in result['rows'] if row['cells'][6] == 'feature/one')
        second_row = next(row for row in result['rows'] if row['cells'][6] == 'feature/two')
        self.assertEqual(first_row['cells'][5], '已进生产分支')
        self.assertEqual([commit['sha'] for commit in second_row['commits']], [second])
        self.assertEqual(second_row['cells'][1], '文件下载需求')
        all_shas = [commit['sha'] for row in result['rows'] for commit in row['commits']]
        self.assertEqual(len(all_shas), len(set(all_shas)))

    def test_many_branches_read_history_once_and_reuse_scan_cache(self):
        self.git('switch', '-qc', 'feature/one')
        self.commit('one', 'feat: 新增列表搜索')
        for number in range(30):
            self.git('branch', f'feature/copy-{number}')
        self.report()  # Warm the branch cache.
        with patch.object(app, 'git', wraps=app.git) as calls, patch.object(app, 'collect_branch_facts', wraps=app.collect_branch_facts) as scans:
            result = self.report()
        self.assertEqual(scans.call_count, 0)
        log_calls = [call for call in calls.call_args_list if 'log' in call.args]
        self.assertEqual(len(log_calls), 1)
        self.assertEqual(len(result['rows']), 1)

    def test_refs_changed_during_contains_query_do_not_produce_partial_wrong_rows(self):
        self.git('switch', '-qc', 'feature/one')
        self.commit('one', 'feat: 新增列表搜索')
        original_git = app.git
        def change_refs(repo, *args):
            if any(arg.startswith('--contains=') for arg in args):
                self.git('branch', 'feature/moved-during-report')
            return original_git(repo, *args)
        with patch.object(app, 'git', side_effect=change_refs):
            result = self.report()
        self.assertEqual(result['rows'], [])
        self.assertIn('引用发生变化', result['errors'][0]['error'])
