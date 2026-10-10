"""Produce a source build kit, explicitly distinct from a Windows executable."""
from pathlib import Path
import sys
import zipfile
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from desktop_runtime import VERSION
files = list(ROOT.glob('*.py')) + list(ROOT.glob('*.js')) + list(ROOT.glob('*.css'))
files += [ROOT / name for name in ('index.html', 'README.md', 'requirements-desktop.txt', '打包Windows.bat')]
files += list((ROOT / 'scripts').glob('*.py')) + list((ROOT / 'packaging').glob('*'))
files += [p for p in (ROOT / 'tests').glob('test_*') if p.is_file()]
files += [ROOT / '.github/workflows/desktop-build.yml']
output = ROOT / 'dist' / f'GitWorkbench-{VERSION}-Windows-build-kit.zip'
output.parent.mkdir(exist_ok=True)
with zipfile.ZipFile(output, 'w', zipfile.ZIP_DEFLATED) as archive:
    for file in files:
        if file.is_file():
            archive.write(file, Path('GitWorkbench-Windows-build-kit') / file.relative_to(ROOT))
print(output)
