#!/usr/bin/env python3
"""Native Mac/Windows entry. The browser entry remains python app.py."""
from __future__ import annotations
import argparse
import html
import json
import logging
from logging.handlers import RotatingFileHandler
import os
from pathlib import Path
import sys
import threading
from urllib.request import urlopen
from desktop_runtime import VERSION, InstanceLock, LocalService, data_directory, import_database, prepare_git


class DesktopAPI:
    def __init__(self):
        self._window = None

    def choose_repository(self):
        import webview
        result = self._window.create_file_dialog(webview.FileDialog.FOLDER)
        return result[0] if result else None

    def copy_text(self, text):
        if not isinstance(text, str) or len(text) > 4_000_000:
            raise ValueError('复制内容无效或过长')
        import pyperclip
        pyperclip.copy(text)
        return True


def configure_logging(directory):
    directory.mkdir(parents=True, exist_ok=True)
    handler = RotatingFileHandler(directory / 'desktop.log', maxBytes=1_000_000, backupCount=2, encoding='utf-8')
    logging.basicConfig(handlers=[handler], level=logging.INFO, format='%(asctime)s %(levelname)s %(message)s')
    # PyInstaller windowed mode sets stdout/stderr to None; pywebview also prints.
    if sys.stdout is None or sys.stderr is None:
        output = (directory / 'console.log').open('w', encoding='utf-8', buffering=1)
        sys.stdout = sys.stderr = output


def main():
    parser = argparse.ArgumentParser(description='本地 Git 工作台桌面版')
    parser.add_argument('--data-dir', type=Path, help='独立数据目录（用于测试或自定义部署）')
    parser.add_argument('--import-db', type=Path, help='首次启动时导入旧工作台数据库，不覆盖已有数据')
    parser.add_argument('--smoke-test', type=Path, help='验证打包后的资源、数据库和本地 API，并保存 JSON 结果')
    parser.add_argument('--ui-smoke-test', type=Path, help='验证原生 WebView 加载和桥接后退出')
    args = parser.parse_args()
    directory = (args.data_dir or data_directory()).expanduser().resolve()
    configure_logging(directory)
    lock = service = None
    try:
        lock = InstanceLock(directory)
        git_version = prepare_git()
        database = directory / 'workbench.sqlite3'
        if args.import_db:
            import_database(args.import_db, database)
        import app
        app.DB_PATH = database
        app.DEFAULT_REPO = None
        app.init_db()
        service = LocalService(app.Handler, server_type=app.WorkbenchServer)
        url = service.start()
        logging.info('Started version=%s url=%s database=%s', VERSION, url, database)
        if args.smoke_test:
            results = {}
            for route in ('/', '/desktop.js', '/workspace.css', '/api/profile', '/api/requirements', '/api/bootstrap'):
                with urlopen(url + route, timeout=30) as response:
                    body = response.read()
                    results[route] = {'status': response.status, 'bytes': len(body)}
                    if route == '/api/profile':
                        results['profile'] = json.loads(body)
            args.smoke_test.write_text(json.dumps({'version': VERSION, 'git': git_version, 'url': url, 'checks': results}, ensure_ascii=False, indent=2), encoding='utf-8')
            return 0
        import webview
        webview.settings['ALLOW_DOWNLOADS'] = True
        webview.settings['ALLOW_FILE_URLS'] = False
        api = DesktopAPI()
        window = webview.create_window('工作台', url, js_api=api, width=1440, height=920,
                                       min_size=(1000, 700), text_select=True, background_color='#f5f5f5')
        api._window = window
        smoke_success = threading.Event()
        if args.ui_smoke_test:
            def check_ui():
                try:
                    if not window.events.loaded.wait(30):
                        raise RuntimeError('WebView load timed out')
                    result = window.evaluate_js("({title: document.title, navigation: document.querySelectorAll('.sidebar .nav-item').length, bridge: typeof window.pywebview.api.choose_repository, pickerVisible: !document.querySelector('#choose-project-folder').hidden, scripts: Array.from(document.scripts).map(s => s.src), bodyWidth: document.body.scrollWidth, viewport: innerWidth})")
                    if result['navigation'] != 6 or result['bridge'] != 'function' or not result['pickerVisible']:
                        raise RuntimeError(f'Invalid UI: {result}')
                    result['controls'] = window.evaluate_js("""({
                        selects: Array.from(document.querySelectorAll('select')).map(el => ({
                            id: el.id || el.name,
                            appearance: getComputedStyle(el).getPropertyValue('-webkit-appearance'),
                            arrow: getComputedStyle(el).backgroundImage,
                            paddingRight: getComputedStyle(el).paddingRight
                        })),
                        scrollbar: getComputedStyle(document.documentElement).scrollbarWidth
                    })""")
                    if result['title'] != '工作台' or any(
                        item['appearance'] != 'none' or item['arrow'] == 'none'
                        for item in result['controls']['selects']
                    ):
                        raise RuntimeError(f'Invalid control styles: {result}')
                    # Exercise the actual native clipboard bridge with Chinese multiline text.
                    import pyperclip
                    previous_clipboard = pyperclip.paste()
                    try:
                        api.copy_text('工作台复制验证\n中文内容\t八列报表')
                        result['clipboard'] = pyperclip.paste() == '工作台复制验证\n中文内容\t八列报表'
                    finally:
                        pyperclip.copy(previous_clipboard)
                    if not result['clipboard']:
                        raise RuntimeError('Clipboard verification failed')
                    args.ui_smoke_test.write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding='utf-8')
                    smoke_success.set()
                except Exception:
                    logging.exception('UI smoke failed')
                finally:
                    window.destroy()
            webview.start(check_ui, gui='edgechromium' if sys.platform == 'win32' else None)
            return 0 if smoke_success.is_set() else 1
        webview.start(gui='edgechromium' if sys.platform == 'win32' else None)
        return 0
    except Exception as exc:
        logging.exception('Desktop startup failed')
        if args.smoke_test or args.ui_smoke_test:
            return 1
        try:
            import webview
            webview.create_window('工作台启动提示', html='<html><meta charset="utf-8"><body><h2>工作台暂时无法启动</h2><p>' + html.escape(str(exc)) + '</p><p>日志：' + html.escape(str(directory / 'desktop.log')) + '</p></body></html>', width=640, height=300)
            webview.start(gui='edgechromium' if sys.platform == 'win32' else None)
        except Exception:
            if sys.platform == 'win32':
                import ctypes
                ctypes.windll.user32.MessageBoxW(0, str(exc), '工作台启动提示', 0x10)
            elif sys.platform == 'darwin':
                import subprocess
                subprocess.run(['/usr/bin/osascript', '-e', 'on run argv', '-e', 'display alert "工作台启动失败" message (item 1 of argv)', '-e', 'end run', str(exc)], check=False)
        return 1
    finally:
        if service:
            service.close()
        if lock:
            lock.close()
        logging.info('Stopped')


if __name__ == '__main__':
    raise SystemExit(main())
