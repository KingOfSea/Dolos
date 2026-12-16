#!/bin/bash
set -euo pipefail
GUI_DIR="$(cd "$(dirname "$0")" && pwd)"
python3 -m venv "$GUI_DIR/.venv"
"$GUI_DIR/.venv/bin/python3" -m pip --isolated install --no-user 'frida>=17,<18'
printf '\n附加功能的 Python 路径：%s/.venv/bin/python3\n' "$GUI_DIR"
