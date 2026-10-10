#!/bin/zsh
cd "$(dirname "$0")" || exit 1
workbench_url="http://127.0.0.1:8765"
if python3 - <<'PY'
import json
from datetime import date
from urllib.request import urlopen
try:
    month = date.today().strftime('%Y-%m')
    with urlopen('http://127.0.0.1:8765/api/git-worklogs?month=' + month, timeout=3) as response:
        data = json.load(response)
    assert all(key in data for key in ('commits', 'daily', 'project_count', 'author'))
except Exception:
    raise SystemExit(1)
PY
then
  print "工作台已在运行：$workbench_url"
  open "$workbench_url"
  exit 0
fi
print "工作台浏览器链接：$workbench_url"
exec python3 app.py
