import tempfile
import sqlite3
import unittest
from pathlib import Path
from unittest.mock import patch
import app
import requirement_service
from test_app import run

class RequirementTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.repo = Path(self.temp.name) / 'repo'
        self.repo.mkdir()
        run(self.repo, 'init', '-q', '-b', 'test')
        run(self.repo, 'commit', '--allow-empty', '-qm', 'initial')
        run(self.repo, 'switch', '-qc', 'working')
        run(self.repo, 'commit', '--allow-empty', '-qm', 'work in progress')
        self.db = patch.object(app, 'DB_PATH', Path(self.temp.name) / 'db.sqlite3')
        self.db.start()
        app.init_db()
        with app.connect() as db:
            db.execute('DELETE FROM projects')
            db.execute('INSERT INTO projects (id,name,path,created_at) VALUES (1,?,?,?)', ('Test', str(self.repo), app.now()))
        self.payload = {'project_id':1,'title':'中文需求','release_date':'2026-10-10'}
    def tearDown(self):
        self.db.stop()
        self.temp.cleanup()
    def test_create_branch_preserves_head_and_records_exact_base(self):
        req = app.requirement_save(self.payload)
        app.requirement_branch({**req,'branch_name':'feature/requirement','base_branch':'test'})
        self.assertEqual(app.git(self.repo,'branch','--show-current').strip(),'working')
        with app.connect() as db:
            r = db.execute('SELECT * FROM requirements WHERE id=?',(req['id'],)).fetchone()
            self.assertEqual(r['branch_name'],'feature/requirement')
            self.assertEqual(r['base_oid'], app.git(self.repo,'rev-parse','test').strip())
        with self.assertRaises(app.UserError):
            app.requirement_branch({**req,'branch_name':'feature/again','base_branch':'test'})
    def test_invalid_base_and_duplicate_do_not_associate(self):
        req = app.requirement_save(self.payload)
        for branch, base in [('working','test'),('feature/new','missing'),('bad..name','test')]:
            with self.assertRaises(app.UserError):
                app.requirement_branch({**req,'branch_name':branch,'base_branch':base})
        with app.connect() as db:
            self.assertEqual(db.execute('SELECT branch_name FROM requirements WHERE id=?',(req['id'],)).fetchone()[0],'')
    def test_progress_validation_and_release_confirmation(self):
        with self.assertRaises(app.UserError):
            app.requirement_save({**self.payload,'progress':101})
        req = app.requirement_save(self.payload)
        app.requirement_save({**self.payload,**req,'stage':'已上线','progress':70})
        with app.connect() as db:
            self.assertEqual(db.execute('SELECT progress FROM requirements WHERE id=?',(req['id'],)).fetchone()[0],100)

    def test_link_existing_branch_keeps_head_and_explanation(self):
        req = app.requirement_save({**self.payload, 'branch_explanation': '修复文件数量统计'})
        original = app.git(self.repo, 'rev-parse', 'HEAD').strip()
        app.requirement_branch({**req, 'mode': 'existing', 'branch_name': 'working'})
        with app.connect() as db:
            row = db.execute('SELECT * FROM requirements WHERE id=?', (req['id'],)).fetchone()
            self.assertEqual(row['branch_name'], 'working')
            self.assertEqual(row['branch_explanation'], '修复文件数量统计')
            self.assertEqual(row['base_branch'], '')
        self.assertEqual(app.git(self.repo, 'rev-parse', 'HEAD').strip(), original)
        self.assertEqual(app.git(self.repo, 'branch', '--show-current').strip(), 'working')

    def test_missing_or_already_linked_branch_is_rejected(self):
        first = app.requirement_save(self.payload)
        with self.assertRaises(app.UserError):
            app.requirement_branch({**first, 'mode': 'existing', 'branch_name': 'missing'})
        app.requirement_branch({**first, 'mode': 'existing', 'branch_name': 'working'})
        second = app.requirement_save({**self.payload, 'title': '另一项需求'})
        with self.assertRaises(app.UserError):
            app.requirement_branch({**second, 'mode': 'existing', 'branch_name': 'working'})
        with app.connect() as db:
            self.assertEqual(db.execute('SELECT branch_name FROM requirements WHERE id=?', (second['id'],)).fetchone()[0], '')

    def test_planning_dates_history_and_noop_save(self):
        import requirement_service
        payload = {**self.payload, 'start_date':'2026-10-01', 'remind_at':'2026-10-07T09:00'}
        req = app.requirement_save(payload)
        app.requirement_save({**payload, **req, 'stage':'开发中', 'progress':45})
        app.requirement_save({**payload, **req, 'stage':'开发中', 'progress':45})
        with app.connect() as db:
            row = db.execute('SELECT * FROM requirements WHERE id=?', (req['id'],)).fetchone()
            self.assertEqual(row['start_date'], '2026-10-01')
            events = db.execute('SELECT summary FROM requirement_events WHERE requirement_id=? ORDER BY id', (req['id'],)).fetchall()
            self.assertEqual(len(events), 2)
            self.assertIn('待开发 → 开发中', events[1]['summary'])
            self.assertIn('45%', events[1]['summary'])
        for extra in [{'start_date':'2026-10-11'}, {'remind_at':'2026-10-11T09:00'}, {'remind_at':'bad'}]:
            with self.assertRaises((app.UserError, ValueError)):
                app.requirement_save({**payload, **extra})

    def test_reminder_ack_is_persistent_idempotent_and_schedule_specific(self):
        import requirement_service
        payload = {**self.payload, 'remind_at':'2020-01-01T09:00'}
        req = app.requirement_save(payload)
        body = {**req, 'remind_at':payload['remind_at']}
        requirement_service.acknowledge(app, body)
        requirement_service.acknowledge(app, body)
        with app.connect() as db:
            self.assertEqual(db.execute('SELECT reminder_ack_for FROM requirements WHERE id=?',(req['id'],)).fetchone()[0], payload['remind_at'])
            self.assertEqual(db.execute('SELECT COUNT(*) FROM requirement_events WHERE requirement_id=?',(req['id'],)).fetchone()[0], 2)
        app.requirement_save({**payload, **req, 'remind_at':'2020-01-02T09:00'})
        with self.assertRaises(app.UserError):
            requirement_service.acknowledge(app, body)
        with app.connect() as db:
            self.assertEqual(db.execute('SELECT reminder_ack_for FROM requirements WHERE id=?',(req['id'],)).fetchone()[0], '')
        app.requirement_save({**payload, **req, 'remind_at':'2099-01-01T09:00', 'release_date':'2099-01-02'})
        with self.assertRaises(app.UserError):
            requirement_service.acknowledge(app, {**req, 'remind_at':'2099-01-01T09:00'})

    def test_transfer_project_requires_unlinked_requirement(self):
        with app.connect() as db:
            db.execute('INSERT INTO projects (id,name,path,created_at) VALUES (2,?,?,?)', ('Other',str(self.repo)+'-other',app.now()))
        req=app.requirement_save(self.payload)
        app.requirement_save({**self.payload, **req, 'project_id':2})
        app.requirement_save({**self.payload, **req, 'project_id':1})
        app.requirement_branch({**req,'mode':'existing','branch_name':'working'})
        with self.assertRaises(app.UserError):
            app.requirement_save({**self.payload, **req, 'project_id':2})

    def read_requirement(self, req):
        with app.connect() as db:
            return dict(db.execute('SELECT * FROM requirements WHERE id=?', (req['id'],)).fetchone())

    def test_missing_branch_keeps_requirement_and_read_failure_is_unknown(self):
        req = app.requirement_save({**self.payload, 'stage':'开发中', 'progress':45})
        app.requirement_branch({**req, 'branch_name':'feature/old', 'base_branch':'test'})
        run(self.repo, 'branch', '-D', 'feature/old')
        row = self.read_requirement(req)
        requirement_service.branch_states(app, [row])
        self.assertEqual(row['branch_status'], 'missing')
        self.assertEqual((row['stage'], row['progress'], row['branch_name']), ('开发中',45,'feature/old'))
        with patch.object(app, 'checked_repo', side_effect=app.UserError('读取失败')):
            requirement_service.branch_states(app, [row])
        self.assertEqual(row['branch_status'], 'unknown')
        self.assertEqual(self.read_requirement(req)['progress'],45)

    def test_local_origin_tracking_ref_counts_as_present_without_fetch(self):
        req = app.requirement_save(self.payload)
        run(self.repo, 'update-ref', 'refs/remotes/origin/remote-only', 'HEAD')
        app.requirement_branch({**req,'mode':'existing','branch_name':'remote-only'})
        row = self.read_requirement(req)
        requirement_service.branch_states(app, [row])
        self.assertEqual(row['branch_status'],'present')
        unlinked = {**row,'branch_name':''}
        requirement_service.branch_states(app, [unlinked])
        self.assertEqual(unlinked['branch_status'],'unlinked')

    def test_replace_records_old_name_clears_old_base_and_preserves_business_fields(self):
        req = app.requirement_save({**self.payload,'stage':'测试中','progress':80,'blocked':'等待验收','start_date':'2026-10-01'})
        app.requirement_branch({**req,'branch_name':'feature/old','base_branch':'test'})
        before = self.read_requirement(req)
        app.requirement_branch({**req,'mode':'existing','branch_name':'working','replace':True,'expected_branch_name':'feature/old'})
        after = self.read_requirement(req)
        for field in ('title','description','stage','progress','blocked','release_date','start_date'):
            self.assertEqual(after[field],before[field])
        self.assertEqual((after['branch_name'],after['base_branch'],after['base_oid']),('working','',''))
        self.assertIn('feature/old',app.git(self.repo,'branch','--list','feature/old'))
        self.assertEqual(app.git(self.repo,'branch','--show-current').strip(),'working')
        with app.connect() as db:
            event = db.execute('SELECT summary FROM requirement_events WHERE requirement_id=? ORDER BY id DESC',(req['id'],)).fetchone()[0]
        self.assertEqual(event,'更换分支关联：feature/old → working')

    def test_failed_or_stale_replace_keeps_original_association(self):
        req = app.requirement_save(self.payload)
        app.requirement_branch({**req,'branch_name':'feature/old','base_branch':'test'})
        other = app.requirement_save({**self.payload,'title':'另一个需求'})
        app.requirement_branch({**other,'mode':'existing','branch_name':'working'})
        for name in ('missing','working'):
            with self.assertRaises(app.UserError):
                app.requirement_branch({**req,'mode':'existing','branch_name':name,'replace':True,'expected_branch_name':'feature/old'})
        with self.assertRaises(app.UserError):
            app.requirement_branch({**req,'mode':'existing','branch_name':'test','replace':True,'expected_branch_name':'outdated'})
        self.assertEqual(self.read_requirement(req)['branch_name'],'feature/old')

    def test_unlink_works_without_repository_and_stale_unlink_cannot_clear_new_link(self):
        req = app.requirement_save(self.payload)
        app.requirement_branch({**req,'mode':'existing','branch_name':'working'})
        with patch.object(app,'checked_repo',side_effect=AssertionError('unlink must not read Git')):
            app.requirement_branch({**req,'mode':'unlink','expected_branch_name':'working'})
        after=self.read_requirement(req)
        self.assertEqual((after['branch_name'],after['base_branch'],after['base_oid']),('','',''))
        app.requirement_branch({**req,'mode':'existing','branch_name':'test'})
        with self.assertRaises(app.UserError):
            app.requirement_branch({**req,'mode':'unlink','expected_branch_name':'working'})
        self.assertEqual(self.read_requirement(req)['branch_name'],'test')
        self.assertIn('working',app.git(self.repo,'branch','--list','working'))

    def test_create_replacement_records_new_base_and_rolls_back_on_database_failure(self):
        req = app.requirement_save(self.payload)
        app.requirement_branch({**req,'mode':'existing','branch_name':'working'})
        with app.connect() as db:
            db.execute("CREATE TRIGGER reject_link BEFORE UPDATE OF branch_name ON requirements WHEN NEW.branch_name='feature/rejected' BEGIN SELECT RAISE(ABORT,'rejected'); END")
        with self.assertRaises(sqlite3.IntegrityError):
            app.requirement_branch({**req,'mode':'new','branch_name':'feature/rejected','base_branch':'test','replace':True,'expected_branch_name':'working'})
        self.assertEqual(self.read_requirement(req)['branch_name'],'working')
        self.assertEqual(app.git(self.repo,'branch','--list','feature/rejected').strip(),'')
        app.requirement_branch({**req,'mode':'new','branch_name':'feature/replacement','base_branch':'test','replace':True,'expected_branch_name':'working'})
        after=self.read_requirement(req)
        self.assertEqual(after['base_oid'],app.git(self.repo,'rev-parse','test').strip())
        self.assertEqual(after['branch_name'],'feature/replacement')

    def test_stage_follows_new_work_and_merge_targets_without_mutating_record(self):
        run(self.repo, 'branch', 'dev', 'test'); run(self.repo, 'branch', 'master', 'test')
        run(self.repo, 'update-ref', 'refs/remotes/origin/dev', 'test')
        req = app.requirement_save(self.payload)
        app.requirement_branch({**req, 'branch_name':'feature/lifecycle', 'base_branch':'test'})
        def stage():
            return requirement_service.branch_states(app, [self.read_requirement(req)])[0]['stage']
        self.assertEqual(stage(), '待开发')
        run(self.repo, 'switch', '-q', 'feature/lifecycle')
        run(self.repo, 'commit', '--allow-empty', '-qm', 'implement requirement')
        self.assertEqual(stage(), '开发中')
        run(self.repo, 'switch', '-q', 'dev'); run(self.repo, 'merge', '--ff-only', 'feature/lifecycle')
        run(self.repo, 'update-ref', 'refs/remotes/origin/dev', 'dev')
        self.assertEqual(stage(), '测试中')
        run(self.repo, 'switch', '-q', 'master'); run(self.repo, 'merge', '--ff-only', 'feature/lifecycle')
        self.assertEqual(stage(), '测试中')
        run(self.repo, 'switch', '-q', 'test'); run(self.repo, 'merge', '--ff-only', 'feature/lifecycle')
        self.assertEqual(stage(), '已上线')
        self.assertEqual(self.read_requirement(req)['stage'], '待开发')
        # A stale remote tip does not hide new local work.
        run(self.repo, 'update-ref', 'refs/remotes/origin/feature/lifecycle', 'feature/lifecycle')
        run(self.repo, 'switch', '-q', 'feature/lifecycle')
        run(self.repo, 'commit', '--allow-empty', '-qm', 'additional local work')
        self.assertEqual(stage(), '开发中')

    def test_automatic_priority_boundaries_and_ignores_manual_value(self):
        from datetime import date, timedelta
        reference = date(2026, 10, 9)
        for offset, expected in [(-1, '紧急'), (0, '紧急'), (3, '紧急'), (4, '重要'), (7, '重要'), (8, '普通')]:
            self.assertEqual(requirement_service.automatic_priority((reference + timedelta(days=offset)).isoformat(), reference=reference), expected)
        req = app.requirement_save({**self.payload, 'release_date': (date.today() + timedelta(days=2)).isoformat(), 'priority': '普通'})
        with app.connect() as db:
            self.assertEqual(db.execute('SELECT priority FROM requirements WHERE id=?', (req['id'],)).fetchone()[0], '紧急')
        self.assertEqual(requirement_service.automatic_priority(reference.isoformat(), '已上线', reference), '普通')

    def test_delete_restore_preserve_branch_and_history(self):
        req = app.requirement_save(self.payload)
        app.requirement_branch({**req, 'mode':'existing', 'branch_name':'working'})
        before = app.git(self.repo, 'rev-parse', 'working').strip()
        requirement_service.action(app, req, 'delete')
        with app.connect() as db:
            self.assertEqual(db.execute('SELECT deleted FROM requirements WHERE id=?', (req['id'],)).fetchone()[0], 1)
            self.assertGreater(db.execute('SELECT COUNT(*) FROM requirement_events WHERE requirement_id=?', (req['id'],)).fetchone()[0], 1)
        self.assertEqual(app.git(self.repo, 'rev-parse', 'working').strip(), before)
        with self.assertRaises(app.UserError):
            app.requirement_save({**self.payload, **req})
        requirement_service.action(app, req, 'restore')
        with app.connect() as db:
            restored = db.execute('SELECT * FROM requirements WHERE id=?', (req['id'],)).fetchone()
            self.assertEqual(restored['deleted'], 0)
            self.assertEqual(restored['branch_name'], 'working')

    def test_postpone_is_persistent_recalculates_priority_and_rejects_stale_date(self):
        from datetime import date, timedelta
        old = (date.today() + timedelta(days=1)).isoformat()
        later = (date.today() + timedelta(days=14)).isoformat()
        req = app.requirement_save({**self.payload, 'release_date': old})
        requirement_service.action(app, {**req,'expected_release_date':old,'release_date':later}, 'postpone')
        with app.connect() as db:
            saved = db.execute('SELECT * FROM requirements WHERE id=?', (req['id'],)).fetchone()
            self.assertEqual(saved['release_date'], later)
            self.assertEqual(saved['priority'], '普通')
        for next_date in (old, later):
            with self.assertRaises(app.UserError):
                requirement_service.action(app, {**req,'expected_release_date':old,'release_date':next_date}, 'postpone')

    def test_reschedule_allows_earlier_date_and_checks_start_and_reminder(self):
        req = app.requirement_save({**self.payload, 'release_date':'2026-10-20', 'start_date':'2026-10-01', 'remind_at':'2026-10-05T09:00'})
        requirement_service.action(app, {**req, 'expected_release_date':'2026-10-20','release_date':'2026-10-10'}, 'reschedule')
        self.assertEqual(self.read_requirement(req)['release_date'],'2026-10-10')
        for earlier in ('2026-09-30','2026-10-04','2026-10-10'):
            with self.assertRaises(app.UserError):
                requirement_service.action(app, {**req, 'expected_release_date':'2026-10-10','release_date':earlier}, 'reschedule')

    def test_expired_requirement_cannot_be_restored(self):
        req = app.requirement_save(self.payload)
        requirement_service.action(app, req, 'delete')
        with app.connect() as db:
            db.execute("UPDATE requirements SET deleted_at='2000-01-01T00:00:00+08:00' WHERE id=?",(req['id'],))
        with self.assertRaises(app.UserError):
            requirement_service.action(app, req, 'restore')
        with app.connect() as db:
            self.assertIsNone(db.execute('SELECT id FROM requirements WHERE id=?',(req['id'],)).fetchone())

    def test_restore_rejects_branch_claimed_by_active_requirement(self):
        req = app.requirement_save(self.payload)
        app.requirement_branch({**req,'mode':'existing','branch_name':'working'})
        requirement_service.action(app, req, 'delete')
        other = app.requirement_save({**self.payload,'title':'另一个需求'})
        app.requirement_branch({**other,'mode':'existing','branch_name':'working'})
        with self.assertRaises(app.UserError):
            requirement_service.action(app, req, 'restore')
