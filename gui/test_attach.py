"""End-to-end attach/detach verification against an owned, ad-hoc-signed probe."""
import json
import hashlib
import frida
import os
import pathlib
import select
import subprocess
import sys
import tempfile
import time
from datetime import datetime

engine = pathlib.Path(sys.argv[1]).resolve()
root = pathlib.Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory(prefix="dolos-attach-tests-") as directory:
    work = pathlib.Path(directory)
    source = work / "loop.c"
    # Include the project's probe, preserving all its actual API checks.
    source.write_text('#define main probe_main\n#include ' + json.dumps(str(root / "probe.c"), ensure_ascii=False) + '''
#undef main
int main(void) {
    char command[32];
    setvbuf(stdout, NULL, _IONBF, 0);
    while (fgets(command, sizeof(command), stdin)) {
        if (command[0] == 'q') return 0;
        probe_main();
        puts("END_PROBE");
    }
    return 0;
}
''')
    target = work / "probe-loop"
    subprocess.run(["xcrun", "clang", str(source), "-o", str(target), "-framework", "IOKit", "-framework", "CoreFoundation"], check=True)
    entitlements = work / "test.plist"
    entitlements.write_text('<?xml version="1.0"?><plist version="1.0"><dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>')
    subprocess.run(["codesign", "--force", "--sign", "-", "--entitlements", str(entitlements), str(target)], check=True, capture_output=True)
    fixture = subprocess.Popen([str(target)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    driver = None
    buffer = b""
    def read_probe():
        global buffer
        fixture.stdin.write(b"p\n")
        fixture.stdin.flush()
        deadline = time.monotonic() + 10
        while b"END_PROBE\n" not in buffer:
            if time.monotonic() >= deadline:
                raise RuntimeError("probe response timed out")
            ready, _, _ = select.select([fixture.stdout], [], [], 0.2)
            if ready:
                data = os.read(fixture.stdout.fileno(), 65536)
                if not data:
                    raise RuntimeError("probe exited unexpectedly; return code " + str(fixture.poll()))
                buffer += data
        result, buffer = buffer.split(b"END_PROBE\n", 1)
        return result.decode()
    try:
        original = read_probe()
        values = {
            "SPOOF_UUID": "7E3A9C10-4B2D-4F58-9A61-0C5D2E8F1B33",
            "SPOOF_SERIAL": "C02TEST123456",
            "SPOOF_MLB": "TESTMLB00000000001",
            "SPOOF_MODEL": "Mac15,7",
            "SPOOF_HOSTNAME": "mac-attach-test",
            "SPOOF_DISK_UUID": "BAAAAAAA-BBBB-4CCC-9DDD-EEEEEEEEEEEE",
            "SPOOF_MAC": "02:11:22:33:44:55",
            "SPOOF_MAC_en0": "06:AA:BB:CC:DD:EE",
            "SPOOF_VERBOSE": "1",
            "SPOOF_CALL_LOG_DIR": str(work / "CallLogs"),
            "SPOOF_CALLER": str(target),
        }
        payload = {"pid": fixture.pid, "library": str(engine / "libspoof-attach.dylib"), "script": str(engine / "attach.js"), "config": values}
        log = work / "driver.log"
        with log.open("wb") as output:
            driver = subprocess.Popen([sys.executable, str(engine / "attach_driver.py")], stdin=subprocess.PIPE, stdout=output, stderr=output)
        driver.stdin.write(json.dumps(payload).encode() + b"\n")
        driver.stdin.flush()
        deadline = time.monotonic() + 25
        while "READY:" not in log.read_text():
            if driver.poll() is not None or time.monotonic() > deadline:
                raise RuntimeError("attach failed: " + log.read_text())
            time.sleep(0.1)
        rewritten = read_probe().upper()
        checks = {
            "iokit_uuid": values["SPOOF_UUID"], "props_uuid": values["SPOOF_UUID"], "gethostuuid": values["SPOOF_UUID"],
            "iokit_serial": values["SPOOF_SERIAL"], "iokit_serial_raw": values["SPOOF_SERIAL"],
            "iokit_mlb": values["SPOOF_MLB"], "iokit_model": values["SPOOF_MODEL"],
            "sysctl_hw_model": values["SPOOF_MODEL"], "sysctl_hw_machine": values["SPOOF_MODEL"],
            "hostname": values["SPOOF_HOSTNAME"], "sysctl_hostname": values["SPOOF_HOSTNAME"],
            "vol_uuid(/)": values["SPOOF_DISK_UUID"],
        }
        lines = rewritten.splitlines()
        for key, value in checks.items():
            assert (key + "=" + value).upper() in lines, "attach mismatch: " + key
        daily_log = work / "CallLogs" / (datetime.now().astimezone().strftime("%Y-%m-%d") + ".jsonl")
        call_records = [json.loads(line) for line in daily_log.read_text().splitlines()]
        assert any(row["pid"] == fixture.pid and row["process"] == "probe-loop" and
                   row["caller"] == str(target) and row["method"] == "IORegistryEntryCreateCFProperty" and
                   row["fingerprint"] == "IOPlatformUUID" and
                   row["value"] == values["SPOOF_UUID"] for row in call_records), "attach call log missing target identity or return value"
        network = [line for line in lines if line.startswith(("GETIFADDRS:", "SYSCTL3:", "SYSCTL6:"))]
        assert network, "no network coverage"
        original_lines = original.upper().splitlines()
        original_network = [line for line in original_lines if line.startswith(("GETIFADDRS:", "SYSCTL3:", "SYSCTL6:"))]
        assert network == original_network, "network API MAC values must remain unchanged"
        protected = ("02:00:00:00:00:00", "00:00:00:00:00:00", "FF:FF:FF:FF:FF:FF")
        original_map = dict(line.split("=", 1) for line in original_lines if "=" in line)
        iokit_macs = [line for line in lines if line.startswith("IOKITMAC_")]
        assert iokit_macs, "no IOKit MAC coverage"
        for line in iokit_macs:
            key, actual = line.split("=", 1)
            baseline = original_map[key]
            name = key.split(":")[1].lower()
            digest = hashlib.sha256(b"dolos/mac/v1\0" + bytes.fromhex("021122334455") + name.encode()).digest()
            derived = ":".join(f"{x:02X}" for x in b"\x02" + digest[1:6])
            expected = baseline if baseline in protected else values["SPOOF_MAC_en0"] if ":EN0:" in key else derived
            assert actual == expected.upper(), "IOKit mismatch: " + key
        driver.stdin.close()
        driver.wait(timeout=10)
        assert driver.returncode == 0, log.read_text()
        assert fixture.poll() is None, "detach killed target"
        restored = read_probe()
        original_values = dict(line.split("=", 1) for line in original.splitlines() if "=" in line)
        restored_values = dict(line.split("=", 1) for line in restored.splitlines() if "=" in line)
        for key in list(checks) + [key for key in original_values if key.startswith(("iokitmac_", "getifaddrs:", "sysctl3:", "sysctl6:"))]:
            assert original_values.get(key) == restored_values.get(key), "detach did not restore " + key
        assert "[spoof]" in log.read_text(), "verbose log did not reach GUI driver"
        assert "[spoof-call]" not in log.read_text() and "[dolos]" not in log.read_text(), "call events leaked into the target console"
        # Verify the standalone example does not retain the old network rewrites.
        legacy_session = frida.attach(fixture.pid)
        legacy_errors = []
        legacy_source = (root / "frida/spoof.js").read_text()
        legacy_source += r"""
setConfig({verbose: false});
rpc.exports = {
    checkpolicy() {
        let count = 0;
        const real = [144,1,2,3,4,5], masked = [2,0,0,0,0,0];
        const cases = [real, masked, [0,0,0,0,0,0], [255,255,255,255,255,255],
            [144,1,2,3,4], [144,1,2,3,4,5,6,7], [6,...real,0], [6,...masked,0]];
        for (const name of ['IOMACAddress','kIOMACAddress','local-mac-address']) {
            const key = CF.createString(ptr(0), Memory.allocUtf8String(name), 0x08000100);
            for (const bytes of cases) {
                const data = Memory.alloc(bytes.length); data.writeByteArray(bytes);
                const value = CF.createData(ptr(0), data, bytes.length);
                const next = macReplacement("en7", name, value, ptr(0));
                const wanted = bytes.slice();
                if (bytes === real) wanted.splice(0,6,...derivedMAC("en7"));
                if (bytes.length === 8 && bytes[0] === 6 && bytes[1] === 144 &&
                    name !== 'local-mac-address') wanted.splice(1,6,...derivedMAC("en7"));
                const actual = Array.from(new Uint8Array(CF.dataBytes(next).readByteArray(CF.dataLength(next))));
                if (JSON.stringify(actual) !== JSON.stringify(wanted)) throw new Error('policy mismatch: ' + name);
                if (!next.equals(value)) CF.release(next);
                CF.release(value); ++count;
            }
            CF.release(key);
        }
        return count;
    }
};
"""
        legacy_script = legacy_session.create_script(legacy_source)
        legacy_script.on("message", lambda message, data: legacy_errors.append(message) if message["type"] == "error" else None)
        try:
            legacy_script.load()
            assert legacy_script.exports_sync.checkpolicy() == 24
            legacy_output = read_probe().upper().splitlines()
            assert [line for line in legacy_output if line.startswith(("GETIFADDRS:", "SYSCTL3:", "SYSCTL6:"))] == original_network
            for line in legacy_output:
                if not line.startswith("IOKITMAC_"):
                    continue
                key, value = line.split("=", 1)
                baseline = original_map[key]
                name = key.split(":")[1].lower()
                digest = hashlib.sha256(b"dolos/mac/v1\0" + bytes.fromhex("021122334455") + name.encode()).digest()
                expected = ":".join(f"{x:02X}" for x in b"\x02" + digest[1:6])
                assert value == (baseline if baseline in protected else expected), "standalone IOKit mismatch: " + key
            assert not legacy_errors, legacy_errors
        finally:
            legacy_session.detach()
        print("PASS: standalone Frida: 24 sentinel/type/length cases, three real IOKit paths and network preservation")
        values["SPOOF_UUID"] = "11111111-2222-4333-8444-555555555555"
        with log.open("wb") as output:
            driver = subprocess.Popen([sys.executable, str(engine / "attach_driver.py")], stdin=subprocess.PIPE, stdout=output, stderr=output)
        driver.stdin.write(json.dumps(payload).encode() + b"\n")
        driver.stdin.flush()
        deadline = time.monotonic() + 25
        while "READY:" not in log.read_text():
            if driver.poll() is not None or time.monotonic() > deadline:
                raise RuntimeError("reattach failed: " + log.read_text())
            time.sleep(0.1)
        assert "iokit_uuid=" + values["SPOOF_UUID"] in read_probe(), "reattach retained stale configuration"
        fixture.stdin.write(b"q\n")
        fixture.stdin.flush()
        fixture.wait(timeout=5)
        driver.wait(timeout=10)
        driver.stdin.close()
        assert driver.returncode == 0, log.read_text()
        assert "DETACHED: process-terminated" in log.read_text(), "target exit not reported"
        print(f"PASS: live attach rewrites {len(checks)} identity paths and {len(iokit_macs)} IOKit MAC properties; preserves {len(network)} network entries; verbose logs, detach restoration, reattach, and target-exit cleanup verified")
    finally:
        if driver and driver.poll() is None:
            driver.terminate()
            driver.wait(timeout=5)
        if fixture.poll() is None:
            fixture.stdin.write(b"q\n")
            fixture.stdin.flush()
            fixture.wait(timeout=5)
