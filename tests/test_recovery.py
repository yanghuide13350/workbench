import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
import storage


class RecoveryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.path = Path(self.temp.name) / 'db.sqlite3'
        self.stamp = '2026-10-10T12:00:00+08:00'
        storage.init_db(self.path, None, None, lambda: self.stamp)
        with storage.connect(self.path) as db:
            db.execute("INSERT INTO projects(id,name,path,created_at) VALUES(1,'p','/repo',?)", (self.stamp,))
            db.execute("INSERT INTO requirements(id,project_id,title,release_date,created_at,updated_at) VALUES('r',1,'req','2026-10-20',?,?)", (self.stamp,self.stamp))
            db.execute("INSERT INTO requirement_events(requirement_id,summary,created_at) VALUES('r','created',?)",(self.stamp,))
    def tearDown(self):
        self.temp.cleanup()
    def test_requirement_survives_until_exact_deadline_then_events_are_removed(self):
        with storage.connect(self.path) as db:
            db.execute("UPDATE requirements SET deleted=1,deleted_at=?",(self.stamp,))
            storage.purge_expired(db,'2026-11-09T11:59:59+08:00')
            self.assertEqual(db.execute('SELECT count(*) FROM requirements').fetchone()[0],1)
            row=storage.recovery_fields(dict(db.execute('SELECT * FROM requirements').fetchone()))
            self.assertEqual(row['recover_until'],'2026-11-09T12:00:00+08:00')
            storage.purge_expired(db,'2026-11-09T04:00:00+00:00')
            self.assertEqual(db.execute('SELECT count(*) FROM requirements').fetchone()[0],0)
            self.assertEqual(db.execute('SELECT count(*) FROM requirement_events').fetchone()[0],0)
            self.assertEqual(db.execute('SELECT count(*) FROM projects').fetchone()[0],1)
    def test_project_expiration_removes_related_records_and_keeps_repository(self):
        repo=Path(self.temp.name)/'repo'
        repo.mkdir()
        (repo/'keep.txt').write_text('keep')
        with storage.connect(self.path) as db:
            db.execute('UPDATE projects SET path=?,deleted=1,deleted_at=?',(str(repo),self.stamp))
            db.execute("INSERT INTO worklogs(project_id,work_date,hours,category,summary,created_at) VALUES(1,'2026-10-10',1,'开发','w',?)",(self.stamp,))
            db.execute("INSERT INTO branch_notes(project_id,branch_name,updated_at) VALUES(1,'feature/a',?)",(self.stamp,))
            db.execute("INSERT INTO branch_workflow(project_id,branch_name,updated_at) VALUES(1,'feature/a',?)",(self.stamp,))
            db.execute("INSERT INTO branch_scan_cache(project_id,payload,scanned_at) VALUES(1,'{}',?)",(self.stamp,))
            storage.purge_expired(db,'2026-11-09T12:00:00+08:00')
            for table in ('projects','requirements','requirement_events','worklogs','branch_notes','branch_workflow','branch_scan_cache'):
                self.assertEqual(db.execute(f'SELECT count(*) FROM {table}').fetchone()[0],0,table)
        self.assertEqual((repo/'keep.txt').read_text(),'keep')
    def test_migration_gives_old_trash_full_window_without_extending_it_again(self):
        with storage.connect(self.path) as db:
            db.execute('UPDATE projects SET deleted=1')
            db.execute('UPDATE requirements SET deleted=1')
        storage.init_db(self.path,None,None,lambda:self.stamp)
        storage.init_db(self.path,None,None,lambda:'2026-10-11T12:00:00+08:00')
        with storage.connect(self.path) as db:
            for table in ('projects','requirements'):
                self.assertEqual(db.execute(f'SELECT deleted_at FROM {table}').fetchone()[0],self.stamp)
