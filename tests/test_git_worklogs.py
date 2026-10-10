import os
import subprocess
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from unittest.mock import patch
import app
from test_app import run

class GitWorklogTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.repo = Path(self.temp.name) / 'repo'
        self.repo.mkdir()
        run(self.repo, 'init', '-q', '-b', 'test')
        self.db = patch.object(app, 'DB_PATH', Path(self.temp.name) / 'db.sqlite3')
        self.db.start()
        app.init_db()
        with app.connect() as db:
            db.execute('DELETE FROM projects')
            db.execute('INSERT INTO projects (id,name,path,created_at) VALUES (1,?,?,?)', ('Test', str(self.repo), app.now()))
            db.execute("UPDATE app_settings SET value='Tester' WHERE key='git_author'")
        self.commit('initial', '2026-08-01T10:00:00+08:00')
    def tearDown(self):
        self.db.stop()
        self.temp.cleanup()
    def commit(self, message, stamp, author='Tester'):
        # Month boundaries are local wall time, independent of the CI host's zone.
        stamp = datetime.fromisoformat(stamp).replace(tzinfo=None).astimezone().isoformat()
        env = {**os.environ, 'GIT_AUTHOR_NAME':author, 'GIT_AUTHOR_EMAIL':'test@example.invalid', 'GIT_COMMITTER_NAME':author, 'GIT_COMMITTER_EMAIL':'test@example.invalid','GIT_AUTHOR_DATE':stamp,'GIT_COMMITTER_DATE':stamp}
        subprocess.run(['git','-C',str(self.repo),'commit','--allow-empty','-qm',message],env=env,check=True,capture_output=True)
    def test_all_refs_deduplicate_and_exact_author(self):
        self.commit('功能完成\n\n支持中文与多行描述', '2026-09-10T11:00:00+08:00')
        run(self.repo,'branch','feature/shared')
        run(self.repo,'update-ref','refs/remotes/origin/test','HEAD')
        self.commit('其他人的提交','2026-09-10T12:00:00+08:00','Tester Other')
        self.commit('本地未推送','2026-09-11T09:00:00+08:00')
        result = app.git_worklog_month('2026-09')
        self.assertEqual(len(result['commits']),2)
        self.assertEqual(result['daily'],{'2026-09-11':1,'2026-09-10':1})
        self.assertIn('支持中文与多行描述',result['commits'][1]['message'])
    def test_month_boundary_and_failed_project_are_explicit(self):
        self.commit('九月末','2026-09-30T23:59:59+08:00')
        self.commit('十月初','2026-10-01T00:00:00+08:00')
        result = app.git_worklog_month('2026-09')
        self.assertEqual([c['message'] for c in result['commits']],['九月末'])
        with app.connect() as db:
            db.execute('INSERT INTO projects (id,name,path,created_at) VALUES (2,?,?,?)',('Missing',str(self.repo/'missing'),app.now()))
        result = app.git_worklog_month('2026-09')
        self.assertFalse(result['available'])
        self.assertEqual(result['errors'][0]['project_name'],'Missing')
        self.assertEqual(len(result['commits']),1)
    def test_merge_commits_are_excluded_from_entries_and_daily_counts(self):
        run(self.repo, 'switch', '-q', '-c', 'feature')
        self.commit('功能完成', '2026-09-10T11:00:00+08:00')
        run(self.repo, 'switch', '-q', 'test')
        self.commit('主线修复', '2026-09-10T12:00:00+08:00')
        stamp = datetime(2026, 9, 11, 15, 45, 43).astimezone().isoformat()
        env = {**os.environ, 'GIT_AUTHOR_NAME': 'Tester', 'GIT_AUTHOR_EMAIL': 'test@example.invalid',
               'GIT_COMMITTER_NAME': 'Tester', 'GIT_COMMITTER_EMAIL': 'test@example.invalid',
               'GIT_AUTHOR_DATE': stamp, 'GIT_COMMITTER_DATE': stamp}
        subprocess.run(['git', '-C', str(self.repo), 'merge', '--no-ff', '-qm',
                        "Merge branch 'feature' into test", 'feature'],
                       env=env, check=True, capture_output=True)
        result = app.git_worklog_month('2026-09')
        self.assertEqual({c['message'] for c in result['commits']}, {'功能完成', '主线修复'})
        self.assertEqual(result['daily'], {'2026-09-10': 2})

    def test_invalid_month(self):
        for value in ['bad','2026-13','2026-9']:
            with self.assertRaises((app.UserError,ValueError)):
                app.git_worklog_month(value)
