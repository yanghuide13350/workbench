import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import app
from errors import UserError
from test_app import run

class BranchCommitTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.repo=Path(self.temp.name)/'repo';self.repo.mkdir()
        run(self.repo,'init','-q','-b','test');run(self.repo,'commit','--allow-empty','-qm','initial')
        run(self.repo,'switch','-qc','feature/提交记录')
        run(self.repo,'commit','--allow-empty','-qm','新增列表搜索\n\n支持按关键字筛选\n保留多行说明')
        self.patch=patch.object(app,'DB_PATH',Path(self.temp.name)/'db.sqlite3');self.patch.start();app.init_db()
        with app.connect() as db:
            db.execute('INSERT INTO projects (id,name,path,created_at) VALUES (1,?,?,?)',('History',str(self.repo),app.now()))
    def tearDown(self):self.patch.stop();self.temp.cleanup()
    def test_reads_selected_branch_messages_and_preserves_checkout_and_dirty_files(self):
        source=app.git(self.repo,'rev-parse','HEAD').strip()
        run(self.repo,'switch','-q','test')
        (self.repo/'uncommitted.txt').write_text('keep')
        result=app.branch_recent_commits(1,'feature/提交记录')
        self.assertEqual(result['tip'],source)
        self.assertEqual(result['reference'],'refs/heads/feature/提交记录')
        self.assertEqual(result['commits'][0]['subject'],'新增列表搜索')
        self.assertEqual(result['commits'][0]['body'],'支持按关键字筛选\n保留多行说明')
        self.assertEqual(result['commits'][0]['author'],'Tester')
        self.assertEqual(app.git(self.repo,'branch','--show-current').strip(),'test')
        self.assertEqual((self.repo/'uncommitted.txt').read_text(),'keep')
        self.assertEqual(len(app.branch_recent_commits(1,'test')['commits']),1)
    def test_supports_remote_only_reference_and_caps_results(self):
        for index in range(22):run(self.repo,'commit','--allow-empty','-qm',f'commit-{index}')
        source=app.git(self.repo,'rev-parse','HEAD').strip()
        run(self.repo,'update-ref','refs/remotes/origin/feature/remote',source)
        result=app.branch_recent_commits(1,'feature/remote')
        self.assertEqual(len(result['commits']),20)
        self.assertEqual(result['reference'],'refs/remotes/origin/feature/remote')
        self.assertEqual(result['commits'][0]['subject'],'commit-21')
        self.assertEqual(result['commits'][-1]['subject'],'commit-2')
    def test_invalid_missing_and_revision_expressions_are_rejected(self):
        for name in ('missing','--all','feature/提交记录~1','test..HEAD',''):
            with self.subTest(name=name),self.assertRaises(UserError):app.branch_recent_commits(1,name)
        with self.assertRaises(UserError):app.branch_recent_commits(999,'test')
