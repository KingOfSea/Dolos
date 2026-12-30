#!/usr/bin/env python3
"""Real StoreKit launch/attach tests; never loads an .storekit test session."""
import json
import os
import pathlib
import queue
import re
import subprocess
import sys
import tempfile
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
ENGINE = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ROOT).resolve()
WRAPPER = ENGINE / "spoofwrap"
LIBRARY = ENGINE / "libspoof.dylib"
RUNNER = ENGINE / "dolos-run"
PYTHON = pathlib.Path(sys.executable)
CODES = {
    "US": "USA", "CN": "CHN", "SG": "SGP", "JP": "JPN",
    "HK": "HKG", "KR": "KOR", "AU": "AUS", "GB": "GBR",
    "DE": "DEU", "FR": "FRA", "CA": "CAN", "TW": "TWN",
}
STORE_IDS = {
    "US": "143441", "CN": "143465", "SG": "143464", "JP": "143462",
    "HK": "143463", "KR": "143466", "AU": "143460", "GB": "143444",
    "DE": "143443", "FR": "143442", "CA": "143455", "TW": "143470",
}


def check_store(result, preset):
    assert result["storekit2_country"] == result["storekit1_country"] == CODES[preset], (preset, result)
    assert result["storekit2_id"] == STORE_IDS[preset], (preset, result)
    assert result["storekit1_id"].split("-", 1)[0] == STORE_IDS[preset], (preset, result)


CLEAN = {key: value for key, value in os.environ.items()
         if not key.startswith(("SPOOF_", "DYLD_"))}


def build_probe(directory):
    app = directory / "StorefrontProbe.app"
    executable = app / "Contents/MacOS/StorefrontProbe"
    executable.parent.mkdir(parents=True)
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5",
        str(ROOT / "tests/storefront_probe.swift"), "-o", str(executable),
        "-framework", "StoreKit",
    ], check=True, capture_output=True, text=True)
    plist = {
        "CFBundleIdentifier": "local.dolos.storefront-probe",
        "CFBundleExecutable": "StorefrontProbe",
        "CFBundlePackageType": "APPL",
    }
    import plistlib
    with (app / "Contents/Info.plist").open("wb") as file:
        plistlib.dump(plist, file)
    subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return executable


def build_config_writer(directory):
    executable = directory / "storefront-config"
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5",
        "-import-objc-header", str(ROOT / "region_locale.h"),
        str(ROOT / "gui/Model.swift"), str(ROOT / "gui/TerminalIntegration.swift"),
        str(ROOT / "tests/storefront_config.swift"), "-o", str(executable),
    ], check=True, capture_output=True, text=True)
    return executable


def fields(output):
    return dict(re.findall(r"^([a-z0-9_]+)=(.*)$", output, re.M))


def execute(arguments, environment):
    process = subprocess.Popen(arguments, env=environment, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, text=True)
    try:
        stdout, stderr = process.communicate(timeout=20)
    except subprocess.TimeoutExpired:
        process.terminate()
        stdout, stderr = process.communicate(timeout=5)
        raise AssertionError("StoreKit launch timed out: " + stdout + stderr)
    result = subprocess.CompletedProcess(arguments, process.returncode, stdout, stderr)
    assert result.returncode == 0, result.stderr
    assert "END_STOREFRONT" in result.stdout, result.stdout
    return fields(result.stdout)


def launch(executable, code=None, flag=False):
    environment = CLEAN.copy()
    arguments = [str(WRAPPER)]
    if code is not None:
        if flag:
            arguments += ["--storefront-country", code]
        else:
            environment["SPOOF_STOREFRONT_COUNTRY_CODE"] = code
    arguments += ["--", str(executable)]
    return execute(arguments, environment)


def launch_via_cli(executable, writer, config, preset):
    # Use a fresh config per preset. No real GUI configuration is read or saved.
    subprocess.run([str(writer), str(ENGINE), str(config), preset],
                   env=CLEAN, check=True, capture_output=True, text=True)
    environment = dict(CLEAN, DOLOS_CONFIG=str(config))
    return execute([str(RUNNER), "--", str(executable)], environment)


def main():
    subprocess.run(["bash", str(ROOT / "gui/build.sh")], check=True,
                   stdout=subprocess.DEVNULL)
    with tempfile.TemporaryDirectory(prefix="dolos-storefront-tests-") as directory:
        executable = build_probe(pathlib.Path(directory))
        config_writer = build_config_writer(pathlib.Path(directory))
        cli_config = pathlib.Path(directory) / "cli-config.json"
        baseline = launch(executable)
        assert baseline["storekit2_country"] != "nil", baseline
        assert baseline["storekit1_country"] != "nil", baseline
        assert launch(executable) == baseline, "unconfigured injection changed StoreKit"
        assert launch(executable, "INVALID-STOREFRONT-VALUE") == baseline, \
            "invalid value changed StoreKit"
        for preset, expected in CODES.items():
            result = launch(executable, expected, flag=True)
            check_store(result, preset)
            assert result["storekit1_id"][6:] == baseline["storekit1_id"][6:], result
            cli_result = launch_via_cli(executable, config_writer, cli_config, preset)
            check_store(cli_result, preset)
            assert cli_result == result, (preset, result, cli_result)
            saved = cli_config.read_bytes()
            diagnostic = execute([str(RUNNER), "--storefront"], dict(CLEAN, DOLOS_CONFIG=str(cli_config)))
            check_store(diagnostic, preset)
            assert diagnostic["configured_region"] == preset, diagnostic
            assert diagnostic["configured_country"] == expected, diagnostic
            assert diagnostic["configured_id"] == STORE_IDS[preset], diagnostic
            assert saved == cli_config.read_bytes(), "diagnostic changed the saved config"
        for disabled in ("master", "region"):
            config = json.loads(saved)
            (config if disabled == "master" else config["region"])["enabled"] = False
            cli_config.write_text(json.dumps(config))
            diagnostic = execute([str(RUNNER), "--storefront"], dict(CLEAN, DOLOS_CONFIG=str(cli_config)))
            assert diagnostic["configured_region"] == "disabled", diagnostic
            assert all(diagnostic[k] == v for k, v in baseline.items()), diagnostic
        print("PASS: dolos-run --storefront, 12 presets, both switches and read-only config")
        print("PASS: launch and CLI StoreKit 1/2 country and ID, 12 presets, fresh processes and unchanged baseline")

        target = subprocess.Popen(["stdbuf", "-i0", "-o0", "-e0", str(executable), "--interactive"],
                                  env=CLEAN, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, text=True, bufsize=1)
        output_queue = queue.Queue()
        reader = threading.Thread(target=lambda: [output_queue.put(line.strip()) for line in target.stdout], daemon=True)
        reader.start()
        error_queue = queue.Queue()
        error_reader = threading.Thread(target=lambda: [error_queue.put(line.strip()) for line in target.stderr], daemon=True)
        error_reader.start()
        log = pathlib.Path(directory) / "attach.log"
        driver = None
        try:
            def read_probe():
                target.stdin.write("p\n")
                target.stdin.flush()
                values = []
                deadline = time.monotonic() + 20
                while True:
                    try:
                        line = output_queue.get(timeout=0.2)
                    except queue.Empty:
                        line = ""
                    assert time.monotonic() < deadline, values
                    assert target.poll() is None, (values, target.returncode)
                    if line:
                        values.append(line)
                    if line == "END_STOREFRONT":
                        return fields("\n".join(values))

            original = read_probe()
            before = original["storekit1_country"]
            assert original["storekit2_country"] != "nil", original
            assert before != "nil", original
            preset = "JP" if before == "SGP" else "SG"
            payload = {
                "pid": target.pid,
                "library": str(ENGINE / "libspoof-attach.dylib"),
                "script": str(ENGINE / "attach.js"),
                "config": {"SPOOF_STOREFRONT_COUNTRY_CODE": CODES[preset], "SPOOF_VERBOSE": "1"},
            }
            with log.open("w") as output:
                driver = subprocess.Popen([
                    str(PYTHON), str(ENGINE / "attach_driver.py"),
                ], env=CLEAN, stdin=subprocess.PIPE, stdout=output, stderr=output)
                try:
                    driver.stdin.write(json.dumps(payload).encode() + b"\n")
                    driver.stdin.flush()
                    deadline = time.monotonic() + 25
                    while "READY:" not in log.read_text():
                        assert driver.poll() is None, log.read_text()
                        assert time.monotonic() < deadline, log.read_text()
                        time.sleep(0.1)
                    rewritten = read_probe()
                    check_store(rewritten, preset)
                    driver.stdin.close()
                    driver.wait(timeout=10)
                    assert driver.returncode == 0, log.read_text()
                    assert target.poll() is None, "attach or detach terminated target"
                    assert "STOPPED:" in log.read_text(), log.read_text()
                    restored = read_probe()
                    assert restored == original, (original, restored)
                finally:
                    if driver.poll() is None:
                        driver.terminate()
                        driver.wait(timeout=10)
            print(f"PASS: attach StoreKit 1/2 country and ID changed {before} -> {CODES[preset]}; detach restored original values")
        finally:
            if driver and driver.poll() is None:
                driver.terminate()
                driver.wait(timeout=10)
            target.terminate()
            target.wait(timeout=10)
            errors = list(error_queue.queue)
        assert not errors, errors


if __name__ == "__main__":
    main()
