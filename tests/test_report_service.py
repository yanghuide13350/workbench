from unittest import TestCase
from unittest.mock import patch
import report_service
import storage
from errors import UserError
import tempfile
from pathlib import Path
import sqlite3
import io
import json
import threading
from http.server import ThreadingHTTPServer
from urllib.request import Request, urlopen
import app
import task_report_ai
import ai_service
import task_reports


class ReportSnapshotTests(TestCase):
    def test_http_ai_refines_the_saved_snapshot_and_handles_malformed_titles(self):
        report = {'headers': [], 'errors': [], 'author': '作者', 'rows': [
            {'cells': ['项目', '本地草稿', '', '', '', '', 'feature/a', ''], 'title_source': '提交主题草稿',
             'commits': [{'sha': 'a'*40, 'subject': '新增查询', 'body': '', 'source_files': ['src/a.js']}]}]}
        def transport(request, timeout):
            return io.BytesIO(json.dumps({'content': [{'type': 'text', 'text': '{"titles":[{"id":0,"title":null}]}'}]}).encode())
        server = ThreadingHTTPServer(('127.0.0.1', 0), app.Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            base = f'http://127.0.0.1:{server.server_port}'
            with patch.object(task_reports, 'generate', return_value=report) as generate, \
                 patch.object(task_report_ai, 'provider_config', return_value=('https://example.invalid/v1/messages', 'test-token')), \
                 patch.object(ai_service.urllib.request, 'urlopen', side_effect=transport):
                # Imported urlopen above is the real local HTTP client; the mock
                # applies only to the model transport used inside the handler.
                with urlopen(base+'/api/task-reports?start=2026-09-01&end=2026-09-30') as response:
                    draft = json.load(response)
                request = Request(base+'/api/task-reports/ai', json.dumps({'report_id': draft['report_id']}).encode(),
                                  {'Content-Type': 'application/json'}, method='POST')
                with urlopen(request) as response:
                    refined = json.load(response)
                self.assertEqual(generate.call_count, 1)
                self.assertEqual(refined['ai_status'], 'fallback')
                self.assertEqual(refined['rows'][0]['cells'][1], '本地草稿')
        finally:
            server.shutdown(); server.server_close(); thread.join()

    def test_snapshot_is_immutable_scoped_and_expires(self):
        original = {'rows': [{'cells': ['本地标题']}], 'author': '作者'}
        with patch.object(report_service.time, 'monotonic', return_value=10):
            created = report_service.remember(original, 'test-db')
        original['rows'][0]['cells'][0] = '修改原对象'
        with patch.object(report_service.time, 'monotonic', return_value=11):
            recalled = report_service.recall(created['report_id'], 'test-db')
            self.assertEqual(recalled['rows'][0]['cells'][0], '本地标题')
            recalled['rows'][0]['cells'][0] = '修改返回对象'
            self.assertEqual(report_service.recall(created['report_id'], 'test-db')['rows'][0]['cells'][0], '本地标题')
            with self.assertRaises(UserError):
                report_service.recall(created['report_id'], 'other-db')
        with patch.object(report_service.time, 'monotonic', return_value=10000):
            with self.assertRaises(UserError):
                report_service.recall(created['report_id'], 'test-db')

    def test_storage_context_closes_and_rolls_back(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'private/test.sqlite3'
            with storage.connect(path) as db:
                db.execute('CREATE TABLE sample(value TEXT)')
            with self.assertRaises(sqlite3.ProgrammingError):
                db.execute('SELECT 1')
            with self.assertRaises(ValueError):
                with storage.connect(path) as db:
                    db.execute("INSERT INTO sample VALUES('rollback')")
                    raise ValueError('abort')
            with storage.connect(path) as db:
                self.assertEqual(db.execute('SELECT COUNT(*) FROM sample').fetchone()[0], 0)
