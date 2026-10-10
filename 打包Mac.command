#!/bin/zsh
set -e
cd "$(dirname "$0")"
if [[ ! -x .venv-desktop/bin/python ]]; then
  PYTHON_BIN="${GIT_WORKBENCH_PYTHON:-python3.11}"
  "$PYTHON_BIN" -c 'import sys; assert sys.version_info >= (3, 11), "构建需要 Python 3.11 或以上版本"'
  "$PYTHON_BIN" -m venv .venv-desktop
fi
.venv-desktop/bin/python -m pip install -r requirements-desktop.txt
.venv-desktop/bin/python scripts/build_desktop.py
open dist
