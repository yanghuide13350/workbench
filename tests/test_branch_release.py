import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import app
import branch_release
from errors import UserError
from test_app import run

class BranchReleaseTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.repo = self.root / 'repo'; self.repo.mkdir()
        self.remote = self.root / 'origin.git'; self.remote.mkdir()
        run(self.remote, 'init', '--bare', '-q')
        run(self.repo, 'init', '-q', '-b', 'test')
        run(self.repo, 'config', 'user.name', 'Tester')
        run(self.repo, 'config', 'user.email', 'test@example.invalid')
        (self.repo/'base.txt').write_text('base\n')
        run(self.repo, 'add', '.'); run(self.repo, 'commit', '-qm', 'initial')
        run(self.repo, 'remote', 'add', 'origin', str(self.remote))
        run(self.repo, 'push', '-q', 'origin', 'test')
        run(self.repo, 'branch', 'master')
        run(self.repo, 'switch', '-qc', 'feature/release')
        (self.repo/'feature.txt').write_text('feature\n')
        run(self.repo, 'add', '.'); run(self.repo, 'commit', '-qm', 'feature')
        self.source = app.git(self.repo, 'rev-parse', 'HEAD').strip()
        self.patch = patch.object(app, 'DB_PATH', self.root/'db.sqlite3'); self.patch.start(); app.init_db()
        with app.connect() as db:
            db.execute('INSERT INTO projects (id,name,path,created_at) VALUES (1,?,?,?)', ('Release fixture', str(self.repo), app.now()))
        self.payload = {'project_id':1,'branch_name':'feature/release','target_branch':'test','expected_oid':self.source}
    def tearDown(self):
        self.patch.stop(); self.temp.cleanup()
    def advance_remote(self, conflict=False):
        path=self.root/'other'; run(self.root,'clone','-q','-b','test',str(self.remote),str(path))
        (path/('base.txt' if conflict else 'remote.txt')).write_text('remote change\n')
        run(path,'add','.');run(path,'commit','-qm','remote update');run(path,'push','-q','origin','test')
        return app.git(path,'rev-parse','HEAD').strip()
    def test_fetches_latest_target_merges_pushes_and_preserves_current_checkout(self):
        latest=self.advance_remote()
        with app.connect() as db:
            db.execute("INSERT INTO branch_notes (project_id,branch_name,purpose,keep_reason,updated_at) VALUES (1,'feature/release','保留用途','保留原因','2026-10-08')")
        result=branch_release.release(app,self.payload)
        merged=app.git(self.remote,'rev-parse','refs/heads/test').strip()
        self.assertEqual(merged,result['commit'])
        self.assertTrue(app.is_ancestor(self.remote,latest,merged))
        self.assertTrue(app.is_ancestor(self.remote,self.source,merged))
        self.assertEqual(app.git(self.repo,'rev-parse','test').strip(),merged)
        self.assertEqual(app.git(self.repo,'rev-parse','HEAD').strip(),self.source)
        self.assertEqual(app.git(self.repo,'branch','--show-current').strip(),'feature/release')
        self.assertFalse(app.git(self.repo,'status','--porcelain').strip())
        self.assertEqual(len(app.git(self.repo,'worktree','list','--porcelain').split('worktree '))-1,1)
        with app.connect() as db:
            note=db.execute('SELECT * FROM branch_notes WHERE project_id=1').fetchone()
            self.assertEqual((note['work_stage'],note['purpose'],note['keep_reason']),('已上线','保留用途','保留原因'))
    def test_conflict_does_not_push_or_leave_merge_state(self):
        (self.repo/'base.txt').write_text('feature change\n');run(self.repo,'add','.');run(self.repo,'commit','-qm','conflict')
        self.payload['expected_oid']=app.git(self.repo,'rev-parse','HEAD').strip()
        latest=self.advance_remote(conflict=True)
        with self.assertRaisesRegex(UserError,'合并冲突'):
            branch_release.release(app,self.payload)
        self.assertEqual(app.git(self.remote,'rev-parse','test').strip(),latest)
        self.assertFalse(app.git(self.repo,'status','--porcelain').strip())
        self.assertEqual(app.git(self.repo,'rev-parse','HEAD').strip(),self.payload['expected_oid'])
        with app.connect() as db:self.assertEqual(db.execute('SELECT COUNT(*) FROM branch_notes').fetchone()[0],0)
    def test_rejected_push_keeps_original_local_target_and_readiness(self):
        initial=app.git(self.repo,'rev-parse','test').strip()
        hook=self.remote/'hooks'/'pre-receive';hook.write_text('#!/bin/sh\nexit 1\n');hook.chmod(0o755)
        with self.assertRaisesRegex(UserError,'推送失败'):
            branch_release.release(app,self.payload)
        self.assertEqual(app.git(self.repo,'rev-parse','test').strip(),initial)
        self.assertEqual(app.git(self.remote,'rev-parse','test').strip(),initial)
        self.assertTrue(app.git(self.repo,'for-each-ref','--format=%(objectname)','refs/workbench/releases').strip())
        with app.connect() as db:self.assertEqual(db.execute('SELECT COUNT(*) FROM branch_notes').fetchone()[0],0)
    def test_dirty_stale_checked_out_and_diverged_target_are_rejected(self):
        (self.repo/'uncommitted.txt').write_text('keep me')
        with self.assertRaisesRegex(UserError,'未提交修改'):branch_release.release(app,self.payload)
        (self.repo/'uncommitted.txt').unlink()
        with self.assertRaisesRegex(UserError,'来源分支已变化'):
            branch_release.release(app,{**self.payload,'expected_oid':'a'*40})
        run(self.repo,'switch','-q','test')
        with self.assertRaisesRegex(UserError,'正在某个工作区使用'):branch_release.release(app,self.payload)
        run(self.repo,'commit','--allow-empty','-qm','local only');run(self.repo,'switch','-q','feature/release')
        with self.assertRaisesRegex(UserError,'未推送提交或已分叉'):branch_release.release(app,self.payload)
    def test_source_and_target_names_are_validated(self):
        for target in ('feature/release','--all','bad..name'):
            with self.assertRaises(UserError):branch_release.release(app,{**self.payload,'target_branch':target})
        self.assertFalse((self.repo/'.git/workbench-release.lock').exists())

    def test_concurrent_remote_update_rejects_push_without_overwriting_it(self):
        original=branch_release.command
        latest=[]
        def command(repo,*args,**kwargs):
            if 'push' in args:
                latest.append(self.advance_remote())
            return original(repo,*args,**kwargs)
        with patch.object(branch_release,'command',side_effect=command), self.assertRaisesRegex(UserError,'推送失败'):
            branch_release.release(app,self.payload)
        self.assertEqual(app.git(self.remote,'rev-parse','test').strip(),latest[0])
        self.assertEqual(app.git(self.repo,'rev-parse','HEAD').strip(),self.source)

    def test_successful_remote_push_with_local_update_failure_reports_warning(self):
        with patch.object(branch_release,'update_local',side_effect=UserError('changed')):
            result=branch_release.release(app,self.payload)
        self.assertIn('远端推送已成功',result['warning'])
        self.assertEqual(app.git(self.remote,'rev-parse','test').strip(),result['commit'])

    def test_timeout_after_push_is_confirmed_by_reading_remote(self):
        original=branch_release.command
        def command(repo,*args,**kwargs):
            result=original(repo,*args,**kwargs)
            if 'push' in args: raise UserError('timeout')
            return result
        with patch.object(branch_release,'command',side_effect=command):
            result=branch_release.release(app,self.payload)
        self.assertTrue(result['ok'])
        self.assertEqual(app.git(self.remote,'rev-parse','test').strip(),result['commit'])

    def test_master_and_old_manual_notes_do_not_determine_production(self):
        run(self.repo,'branch','-f','master',self.source)
        with app.connect() as db:
            db.execute("INSERT INTO branch_notes (project_id,branch_name,work_stage,updated_at) VALUES (1,'feature/release','已发布','2026-10-08')")
        result = branch_release.release(app,self.payload)
        self.assertTrue(result['ok'])
        self.assertEqual(result['stage'],'已上线')

    def test_same_target_cannot_be_released_twice(self):
        result=branch_release.release(app,self.payload)
        with self.assertRaisesRegex(UserError,'已在目标分支中'):
            branch_release.release(app,self.payload)
        self.assertEqual(app.git(self.remote,'rev-parse','test').strip(),result['commit'])
