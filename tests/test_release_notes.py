import json
import unittest
from test_branch_release import BranchReleaseTests
import app
import branch_release
import release_notes
from errors import UserError

class ReleaseNoteTests(unittest.TestCase):
    setUp = BranchReleaseTests.setUp
    tearDown = BranchReleaseTests.tearDown

    def production_note(self):
        result = branch_release.release(app,self.payload)
        return release_notes.get(app,result['release_note_id'])

    def test_production_snapshots_only_new_work_and_accurate_repository(self):
        note = self.production_note()
        context = json.loads(note['context_json'])
        self.assertEqual(context['commit_subjects'],['feature'])
        self.assertEqual(context['changed_files'],['feature.txt'])
        self.assertEqual(note['repository_name'],'origin')
        self.assertEqual(note['source_oid'],self.source)
        self.assertEqual(len(release_notes.list_notes(app)['notes']),1)

    def test_ai_preserves_repository_and_prevents_stale_overwrite(self):
        note = self.production_note()
        generated=release_notes.generate(app,{'id':note['id'],'revision':0},completion=lambda *args:'{"items":["优化操作面板中的列表与筛选条件选择"]}')
        self.assertEqual(generated['repository_name'],'origin')
        self.assertEqual(generated['content'],'1. 优化操作面板中的列表与筛选条件选择')
        self.assertNotIn('context_json',generated)
        with self.assertRaises(UserError):release_notes.save(app,{'id':note['id'],'revision':0,'content':'stale'})
        self.assertEqual(release_notes.get(app,note['id'])['content'],generated['content'])

    def test_invalid_ai_does_not_destroy_local_draft(self):
        note=self.production_note()
        with self.assertRaises(UserError):release_notes.generate(app,{'id':note['id'],'revision':0},completion=lambda *args:'not json')
        self.assertEqual(release_notes.get(app,note['id'])['content'],note['content'])

    def test_deleted_project_hides_notes(self):
        note=self.production_note()
        with app.connect() as db:db.execute('UPDATE projects SET deleted=1 WHERE id=1')
        self.assertEqual(release_notes.list_notes(app)['notes'],[])
        with self.assertRaises(UserError):release_notes.get(app,note['id'])
