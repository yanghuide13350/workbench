#!/usr/bin/env python3
"""Build only on the target OS. Resources are an explicit public asset allowlist."""
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from desktop_runtime import VERSION


def main():
    if sys.platform not in ('darwin', 'win32'):
        raise SystemExit('请在 macOS 或 Windows 上分别构建。')
    # A new checkout can regenerate icons with the same pinned Pillow dependency.
    subprocess.run([sys.executable, str(ROOT / 'scripts' / 'make_icons.py')], check=True)
    args = [sys.executable, '-m', 'PyInstaller', '--noconfirm', '--clean', '--windowed',
            '--onedir', '--name', 'GitWorkbench', '--distpath', str(ROOT / 'dist'),
            '--workpath', str(ROOT / 'build'), '--specpath', str(ROOT / 'build'),
            '--exclude-module', 'PyQt5', '--exclude-module', 'PyQt6', '--exclude-module', 'PySide2',
            '--exclude-module', 'PySide6', '--exclude-module', 'gtk', '--collect-data', 'webview']
    assets = ['release-notes.js', 'release-notes.css', 'controls.js', 'controls.css', 'project-order.js', 'index.html', 'layout.css', 'theme.css', 'workspace.css', 'requirements.css',
              'git-worklogs.css', 'task-reports.css', 'main.js', 'scheduled-scan.js', 'branches.js', 'requirements.js',
              'requirement_planning.js', 'git-worklogs.js', 'task-reports.js', 'desktop.js', 'ai-settings.js',
              'mascot.css', 'mascot.js', 'mascot-mint-open.png', 'mascot-mint-closed.png', 'mascot-mint-body.png',
              'mascot-stretch.png', 'mascot-sleep.png', 'mascot-work.png', 'mascot-think.png', 'mascot-happy.png', 'mascot-sleep-v3.png', 'mascot-think-v3.png', 'mascot-fish-v3.png', 'pet-video.js', 'mascot-fish.mp4']
    # Unfinished generated assets stay disabled in the UI until available.
    assets.extend(name for name in ('mascot-dizzy-v3.png', 'mascot-game-v4.png') if (ROOT / name).is_file())
    assets.extend(['pet-video-profiles.json',*[f'mascot-{action}.mp4' for action in ('sleep','think','work','dizzy','game','butterfly')]])
    for asset in assets:
        args.extend(['--add-data', f'{ROOT / asset}{__import__("os").pathsep}.'])
    if sys.platform == 'darwin':
        args.extend(['--icon', str(ROOT / 'packaging' / 'workbench.icns'),
                     '--osx-bundle-identifier', 'local.gitworkbench.desktop'])
    else:
        args.extend(['--icon', str(ROOT / 'packaging' / 'workbench.ico')])
    args.append(str(ROOT / 'desktop.py'))
    subprocess.run(args, cwd=ROOT, check=True)
    if sys.platform == 'darwin':
        bundle = ROOT / 'dist' / 'GitWorkbench.app'
        import plistlib
        plist = bundle / 'Contents' / 'Info.plist'
        info = plistlib.loads(plist.read_bytes())
        info.update(CFBundleDisplayName='工作台', CFBundleName='工作台', CFBundleShortVersionString=VERSION,
                    CFBundleVersion=VERSION, NSHighResolutionCapable=True,
                    NSHumanReadableCopyright='本地 Git 工作台')
        plist.write_bytes(plistlib.dumps(info))
        subprocess.run(['codesign', '--force', '--deep', '--sign', '-', str(bundle)], check=True)
        with tempfile.TemporaryDirectory() as temp:
            staging = Path(temp)
            shutil.copytree(bundle, staging / '工作台.app', symlinks=True)
            (staging / 'Applications').symlink_to('/Applications')
            shutil.copy2(ROOT / 'packaging' / '安装说明.txt', staging)
            output = ROOT / 'dist' / f'GitWorkbench-{VERSION}-macOS-{platform.machine()}.dmg'
            output.unlink(missing_ok=True)
            subprocess.run(['hdiutil', 'create', '-volname', '工作台', '-srcfolder', str(staging),
                            '-ov', '-format', 'UDZO', str(output)], check=True)
    else:
        shutil.copy2(ROOT / 'packaging' / '安装说明.txt', ROOT / 'dist' / 'GitWorkbench')
        output = ROOT / 'dist' / f'GitWorkbench-{VERSION}-Windows-{platform.machine()}.zip'
        with zipfile.ZipFile(output, 'w', zipfile.ZIP_DEFLATED) as archive:
            for file in (ROOT / 'dist' / 'GitWorkbench').rglob('*'):
                if file.is_file():
                    archive.write(file, file.relative_to(ROOT / 'dist'))
    print(f'已生成：{output}')


if __name__ == '__main__':
    main()
