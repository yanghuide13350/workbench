import json
from contextlib import closing
from pathlib import Path
import socket
import sqlite3
import tempfile
import unittest
from urllib.request import urlopen
from unittest.mock import patch
import app
from desktop_runtime import InstanceLock, LocalService, data_directory, import_database


class DesktopTests(unittest.TestCase):
    def test_platform_data_directories(self):
        self.assertEqual(data_directory('darwin', '/home/me', {}), Path('/home/me/Library/Application Support/GitWorkbench'))
        self.assertEqual(data_directory('win32', '/home/me', {'LOCALAPPDATA': '/users/me/local'}), Path('/users/me/local/GitWorkbench'))

    def test_lock_released_and_duplicate_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            lock = InstanceLock(Path(temp))
            with self.assertRaises(RuntimeError):
                InstanceLock(Path(temp))
            lock.close()
            InstanceLock(Path(temp)).close()

    def test_import_live_snapshot_does_not_overwrite(self):
        with tempfile.TemporaryDirectory() as temp:
            source, target = Path(temp) / 'old.sqlite3', Path(temp) / 'new.sqlite3'
            with patch.object(app, 'DB_PATH', source), patch.object(app, 'DEFAULT_REPO', None):
                app.init_db()
                with app.connect() as db:
                    db.execute("UPDATE app_settings SET value='原用户' WHERE key='git_author'")
                import_database(source, target)
            with closing(sqlite3.connect(target)) as db:
                self.assertEqual(db.execute("SELECT value FROM app_settings WHERE key='git_author'").fetchone()[0], '原用户')
            with self.assertRaises(RuntimeError):
                import_database(source, target)
            self.assertTrue(source.is_file())

    def test_new_install_empty_and_http_lifecycle(self):
        with tempfile.TemporaryDirectory() as temp, patch.object(app, 'DB_PATH', Path(temp) / 'db.sqlite3'), patch.object(app, 'DEFAULT_REPO', None):
            app.init_db()
            service = LocalService(app.Handler)
            service.start()
            port = service.server.server_port
            try:
                with urlopen(service.url + '/api/profile') as response:
                    self.assertEqual(json.load(response)['author'], '')
                with urlopen(service.url + '/api/bootstrap') as response:
                    self.assertEqual(json.load(response)['projects'], [])
                with urlopen(service.url + '/desktop.js') as response:
                    self.assertIn(b'choose_repository', response.read())
            finally:
                service.close()
            with socket.socket() as client:
                client.settimeout(1)
                self.assertNotEqual(client.connect_ex(('127.0.0.1', port)), 0)
