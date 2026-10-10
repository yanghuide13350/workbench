import tempfile
import unittest
from pathlib import Path
import storage
from errors import UserError


class ProjectOrderTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.path = Path(self.temp.name)/'db.sqlite3'
        storage.init_db(self.path,None,None,lambda:'2026-10-10T14:00:00+08:00')
        with storage.connect(self.path) as db:
            for i in range(1,5):
                db.execute('INSERT INTO projects(id,name,path,created_at,sort_order,deleted,archived) VALUES(?,?,?,?,?,?,?)',(i,str(i),'/repo'+str(i),'now',i,int(i==2),int(i==4)))
    def tearDown(self): self.temp.cleanup()
    def ids(self):
        with storage.connect(self.path) as db:
            return [r[0] for r in db.execute('SELECT id FROM projects WHERE deleted=0 ORDER BY sort_order,id')]
    def test_reorder_persists_across_restart_and_restored_project_keeps_slot(self):
        with storage.connect(self.path) as db:
            storage.reorder_projects(db,[4,1,3],[1,3,4])
        storage.init_db(self.path,None,None,lambda:'2026-10-10T14:01:00+08:00')
        self.assertEqual(self.ids(),[4,1,3])
        with storage.connect(self.path) as db:
            db.execute('UPDATE projects SET deleted=0 WHERE id=2')
        self.assertEqual(self.ids(),[4,2,1,3])
    def test_stale_duplicate_incomplete_and_deleted_ids_are_rejected_atomically(self):
        for ids, expected in [([3,1,4],[3,1,4]),([1,1,4],[1,3,4]),([1,3],[1,3,4]),([1,2,4],[1,3,4]),(['1',3,4],[1,3,4])]:
            with self.assertRaises(UserError),storage.connect(self.path) as db:
                storage.reorder_projects(db,ids,expected)
            self.assertEqual(self.ids(),[1,3,4])
