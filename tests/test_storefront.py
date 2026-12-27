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
PYTHON = pathlib.Path(sys.executable)
CODES = {
    "US": "USA", "CN": "CHN", "SG": "SGP", "JP": "JPN",
    "HK": "HKG", "KR": "KOR", "AU": "AUS", "GB": "GBR",
    "DE": "DEU", "FR": "FRA", "CA": "CAN", "TW": "TWN",
}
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


def fields(output):
    return dict(re.findall(r"^([a-z0-9_]+)=(.*)$", output, re.M))


def launch(executable, code=None, flag=False):
    environment = CLEAN.copy()
    arguments = [str(WRAPPER)]
    if code is not None:
        if flag:
            arguments += ["--storefront-country", code]
        else:
            environment["SPOOF_STOREFRONT_COUNTRY_CODE"] = code
    arguments += ["--", str(executable)]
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


def main():
    subprocess.run(["bash", str(ROOT / "gui/build.sh")], check=True,
                   stdout=subprocess.DEVNULL)
    with tempfile.TemporaryDirectory(prefix="dolos-storefront-tests-") as directory:
        executable = build_probe(pathlib.Path(directory))
        baseline = launch(executable)
        assert baseline["storekit2_country"] != "nil", baseline
        assert baseline["storekit1_country"] != "nil", baseline
        assert launch(executable) == baseline, "unconfigured injection changed StoreKit"
        assert launch(executable, "INVALID-STOREFRONT-VALUE") == baseline, \
            "invalid value changed StoreKit"
        for preset, expected in CODES.items():
            result = launch(executable, expected, flag=True)
            assert result["storekit2_country"] == expected, (preset, result)
            assert result["storekit1_country"] == expected, (preset, result)
        print("PASS: launch StoreKit 1/2, 12 presets, fresh processes and unchanged baseline")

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
            assert before != "SGP" and original["storekit2_country"] != "SGP", original
            payload = {
                "pid": target.pid,
                "library": str(ENGINE / "libspoof-attach.dylib"),
                "script": str(ENGINE / "attach.js"),
                "config": {"SPOOF_STOREFRONT_COUNTRY_CODE": "SGP", "SPOOF_VERBOSE": "1"},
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
                    assert rewritten["storekit1_country"] == "SGP", rewritten
                    assert rewritten["storekit2_country"] == "SGP", rewritten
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
            print(f"PASS: attach StoreKit 1/2 changed {before} -> SGP; detach restored both original values")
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
