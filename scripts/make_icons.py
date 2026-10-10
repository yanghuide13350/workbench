"""Export desktop icons from the selected workbench logo."""
from pathlib import Path
from PIL import Image

root = Path(__file__).resolve().parents[1] / 'packaging'
with Image.open(root / 'workbench-transparent.png') as source:
    image = source.convert('RGBA').resize((1024, 1024), Image.Resampling.LANCZOS)
image.save(root / 'workbench.png')
image.save(root / 'workbench.ico', sizes=[(16,16),(32,32),(48,48),(64,64),(128,128),(256,256)])
image.save(root / 'workbench.icns')
