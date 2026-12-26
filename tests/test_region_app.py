"""Run an owned native WebKit app through Dolos and inspect its real web view."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time

engine = Path(sys.argv[1]).resolve()
root = engine.parents[4]
app = root / "dist/RegionTest.app"
program = app / "Contents/MacOS/RegionTest"
output = root / "gui/build/analysis/region-app-result.json"
output.parent.mkdir(parents=True, exist_ok=True)
output.unlink(missing_ok=True)
config = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else None
environment = dict(os.environ)
if config:
    environment["DOLOS_CONFIG"] = str(config)
runner = engine / "dolos-run"
log = root / "gui/build/analysis/region-app.log"
process = subprocess.Popen([str(runner), "--", str(program), "--result", str(output), "--web-hook"], env=environment,
                           stdout=log.open("w"), stderr=subprocess.STDOUT, text=True)
try:
    deadline = time.monotonic() + 20
    while not output.exists() and time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError("region app exited: " + log.read_text())
        time.sleep(0.1)
    assert output.exists(), "native WebKit result timed out: " + log.read_text()
    data = json.loads(output.read_text())
    native, browser = data["native"], data["browser"]
    checks = {
        "native_locale": native["locale"] == "en_US",
        "native_languages": native["languages"] == ["en-US", "zh-Hans-US"],
        "native_timezone": native["timeZone"] == "America/New_York",
        "native_cf_locale": native["cfLocale"] == "en_US",
        "native_cf_timezone": native["cfTimeZone"] == "America/New_York",
        "native_global_defaults_locale": native["globalDefaultsLocale"] == "en_US",
        "native_global_defaults_languages": native["globalDefaultsLanguages"] == ["en-US", "zh-Hans-US"],
        "native_enumerated_defaults_locale": native["enumeratedDefaultsLocale"] == "en_US",
        "native_timezone_link": native["timeZoneLink"].endswith("/America/New_York"),
        "native_posix_matches": native["posixOffset"] == native["offset"],
        "web_locale": browser["locale"] == "en-US",
        "web_languages": browser["languages"] == ["en-US", "zh-Hans-US"],
        "web_timezone": browser["timeZone"] == "America/New_York",
        "web_offset": browser["offset"] in (300, 240),
        "web_date_has_new_york_time": any(name in browser["dateString"] for name in ("EST", "EDT", "GMT-0500", "GMT-0400")),
    }
    failures = [name for name, passed in checks.items() if not passed]
    print(json.dumps({"checks": checks, "failures": failures, "native": native, "browser": browser}, ensure_ascii=False, indent=2))
    assert not failures, "region app coverage failures: " + ", ".join(failures)
    print("PASS: native Foundation/CoreFoundation/POSIX and real WebKit JavaScript use the configured region")
finally:
    process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=5)
