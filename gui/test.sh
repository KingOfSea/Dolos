#!/bin/bash
set -euo pipefail
GUI_DIR="$(cd "$(dirname "$0")" && pwd)"
ENGINE_DIR="$GUI_DIR/../dist/Dolos.app/Contents/Resources/Engine"
mkdir -p "$GUI_DIR/build"
xcrun swiftc -swift-version 5 "$GUI_DIR/Model.swift" "$GUI_DIR/TerminalIntegration.swift" "$GUI_DIR/Controller.swift" "$GUI_DIR/Tests.swift" \
  -framework AppKit -o "$GUI_DIR/build/model-tests"
"$GUI_DIR/build/model-tests" "$ENGINE_DIR"
xcrun swiftc -swift-version 5 "$GUI_DIR/Model.swift" "$GUI_DIR/TerminalIntegration.swift" "$GUI_DIR/TerminalTests.swift" \
  -o "$GUI_DIR/build/terminal-tests"
"$GUI_DIR/build/terminal-tests" "$ENGINE_DIR"
python3 "$GUI_DIR/test_terminal.py" "$ENGINE_DIR"
"$GUI_DIR/.venv/bin/python3" "$GUI_DIR/test_attach.py" "$ENGINE_DIR"
