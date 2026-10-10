import unittest
import test_branch_release
from test_app import run
import app
import branch_release
import project_workflow
import requirement_service


class ProjectWorkflowTests(unittest.TestCase):
    setUp = test_branch_release.BranchReleaseTests.setUp
    tearDown = test_branch_release.BranchReleaseTests.tearDown

    def project(self):
        run(self.repo, 'branch', 'dev', 'master')
        run(self.repo, 'push', '-q', 'origin', 'dev', 'master')
        with app.connect() as db:
            return dict(db.execute('SELECT * FROM projects WHERE id=1').fetchone())

    def current(self, project):
        return project_workflow.state(app, project, 'feature/release', project_workflow.snapshot(app, project))

    def test_all_legacy_profiles_use_the_same_three_stages_without_confirmation(self):
        project = self.project()
        req = app.requirement_save({'project_id':1,'title':'需求','release_date':'2026-10-20'})
        app.requirement_branch({**req,'mode':'existing','branch_name':'feature/release'})
        for mode in ('standard','legacy-custom','simple'):
            project['workflow_mode']=mode
            self.assertEqual(self.current(project)['stage'], '开发中')
        branch_release.release(app, {**self.payload,'target_branch':'dev'})
        self.assertEqual(self.current(project)['stage'], '测试中')
        self.assertEqual(self.current(project)['workflow_actions'], ['release'])
        branch_release.release(app, self.payload)
        self.assertEqual(self.current(project)['stage'], '已上线')
        self.assertEqual(self.current(project)['workflow_actions'], [])
        with app.connect() as db:
            saved = dict(db.execute('SELECT * FROM requirements WHERE id=?', (req['id'],)).fetchone())
            record = dict(db.execute('SELECT * FROM branch_workflow').fetchone())
            self.assertEqual(record['submitted_oid'],self.source)
            self.assertEqual(record['delivered_oid'],self.source)
            self.assertEqual(record['tested_oid'],'')
            self.assertEqual(record['deployed_oid'],'')
        self.assertEqual(requirement_service.branch_states(app, [saved])[0]['stage'], '已上线')

    def test_master_does_not_determine_stages_and_is_not_a_merge_target(self):
        project=self.project()
        run(self.repo,'update-ref','refs/remotes/origin/master',self.source)
        self.assertEqual(self.current(project)['stage'],'开发中')
        run(self.repo,'branch','-D','master')
        run(self.repo,'update-ref','-d','refs/remotes/origin/master')
        self.assertEqual(self.current(project)['stage'],'开发中')
        for target in ('master','other'):
            with self.assertRaises(app.UserError): branch_release.release(app,{**self.payload,'target_branch':target})
        with self.assertRaises(app.UserError): project_workflow.confirm(app,{**self.payload,'operation':'tested'})

    def test_new_local_commit_returns_to_development_until_merged_again(self):
        project=self.project()
        branch_release.release(app,{**self.payload,'target_branch':'dev'})
        branch_release.release(app,self.payload)
        run(self.repo,'update-ref','refs/remotes/origin/feature/release',self.source)
        run(self.repo,'commit','--allow-empty','-qm','new changes')
        updated=app.git(self.repo,'rev-parse','HEAD').strip()
        self.assertEqual(self.current(project)['stage'],'开发中')
        branch_release.release(app,{**self.payload,'target_branch':'dev','expected_oid':updated})
        self.assertEqual(self.current(project)['stage'],'测试中')
        branch_release.release(app,{**self.payload,'expected_oid':updated})
        self.assertEqual(self.current(project)['stage'],'已上线')

    def test_testing_requirement_with_new_unmerged_commit_requires_resubmission(self):
        project=self.project()
        req=app.requirement_save({'project_id':1,'title':'新增修改','release_date':'2026-10-20'})
        app.requirement_branch({**req,'mode':'existing','branch_name':'feature/release'})
        branch_release.release(app,{**self.payload,'target_branch':'dev'})
        run(self.repo,'commit','--allow-empty','-qm','more work after testing')
        with app.connect() as db:
            saved=dict(db.execute('SELECT * FROM requirements WHERE id=?',(req['id'],)).fetchone())
        current=requirement_service.branch_states(app,[saved])[0]
        self.assertEqual(current['stage'],'开发中')
        self.assertEqual(current['workflow_actions'],['submit'])

    def test_unpublished_local_mainline_does_not_override_known_remote(self):
        project=self.project()
        run(self.repo,'update-ref','refs/heads/test',self.source)
        self.assertEqual(self.current(project)['stage'],'开发中')

    def test_fresh_branch_is_development_instead_of_production(self):
        project=self.project()
        req=app.requirement_save({'project_id':1,'title':'new','release_date':'2026-10-20'})
        app.requirement_branch({**req,'branch_name':'feature/fresh'})
        current=project_workflow.state(app,project,'feature/fresh',project_workflow.snapshot(app,project))
        self.assertEqual(current['stage'],'待开发')
        self.assertEqual(current['workflow_actions'],[])

    def test_migration_unifies_all_projects_and_preserves_branch_names(self):
        self.project()
        with app.connect() as db:
            db.execute("UPDATE projects SET workflow_mode='legacy-custom',dev_branch='testing',test_branch='testNew' WHERE id=1")
        app.init_db(); app.init_db()
        with app.connect() as db:
            row=db.execute('SELECT * FROM projects WHERE id=1').fetchone()
            self.assertEqual((row['workflow_mode'],row['dev_branch'],row['test_branch']),('simple','testing','testNew'))
            self.assertEqual(db.execute('PRAGMA quick_check').fetchone()[0],'ok')

    def test_remote_ahead_source_must_be_synchronized_before_merge(self):
        project=self.project()
        run(self.repo,'commit','--allow-empty','-qm','remote-only work')
        remote_oid=app.git(self.repo,'rev-parse','HEAD').strip()
        run(self.repo,'update-ref','refs/remotes/origin/feature/release',remote_oid)
        run(self.repo,'update-ref','refs/remotes/origin/dev',remote_oid)
        run(self.repo,'reset','--hard',self.source)
        self.assertEqual(self.current(project)['workflow_actions'],[])
        with self.assertRaises(app.UserError): branch_release.release(app,self.payload)
