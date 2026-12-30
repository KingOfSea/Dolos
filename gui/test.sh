#!/bin/bash
set -euo pipefail
# Baselines must not inherit an installed terminal binding's overrides.
for key in "${!SPOOF_@}" "${!DYLD_@}"; do unset "$key"; done
unset DOLOS_CONFIG
GUI_DIR="$(cd "$(dirname "$0")" && pwd)"
ENGINE_DIR="$GUI_DIR/../dist/Dolos.app/Contents/Resources/Engine"
mkdir -p "$GUI_DIR/build"
xcrun swiftc -swift-version 5 -import-objc-header "$GUI_DIR/../region_locale.h" "$GUI_DIR/Model.swift" "$GUI_DIR/CallLog.swift" "$GUI_DIR/FridaEnvironment.swift" "$GUI_DIR/TerminalIntegration.swift" "$GUI_DIR/Controller.swift" "$GUI_DIR/ControllerTests.swift" \
  -framework AppKit -o "$GUI_DIR/build/controller-tests"
"$GUI_DIR/build/controller-tests"
xcrun swiftc -swift-version 5 -import-objc-header "$GUI_DIR/../region_locale.h" "$GUI_DIR/Model.swift" "$GUI_DIR/CallLog.swift" "$GUI_DIR/FridaEnvironment.swift" "$GUI_DIR/TerminalIntegration.swift" "$GUI_DIR/Controller.swift" "$GUI_DIR/Tests.swift" \
  -framework AppKit -o "$GUI_DIR/build/model-tests"
REGION_CONFIG="$GUI_DIR/build/analysis/region-app-config.json"
"$GUI_DIR/build/model-tests" "$ENGINE_DIR" "$REGION_CONFIG"
xcrun swiftc -swift-version 5 -import-objc-header "$GUI_DIR/../region_locale.h" "$GUI_DIR/Model.swift" "$GUI_DIR/FridaEnvironment.swift" "$GUI_DIR/TerminalIntegration.swift" "$GUI_DIR/TerminalTests.swift" \
  -o "$GUI_DIR/build/terminal-tests"
"$GUI_DIR/build/terminal-tests" "$ENGINE_DIR"
python3 "$GUI_DIR/test_terminal.py" "$ENGINE_DIR"
python3 "$GUI_DIR/test_frida_install.py"
"$GUI_DIR/.venv/bin/python3" "$GUI_DIR/test_attach.py" "$ENGINE_DIR"
"$GUI_DIR/.venv/bin/python3" "$GUI_DIR/../tests/test_storefront.py" "$ENGINE_DIR"
bash "$GUI_DIR/../tests/build_region_app.sh"
python3 "$GUI_DIR/../tests/test_region_app.py" "$ENGINE_DIR" "$REGION_CONFIG"
