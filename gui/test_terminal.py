"""Native runner integration tests; all identity values are isolated fixtures."""
import copy
import hashlib
import re
import json
import os
from pathlib import Path
import pty
import select
import signal
import shutil
import subprocess
import sys
import tempfile
import time
from datetime import datetime

for key in list(os.environ):
    if key.startswith(("SPOOF_", "DYLD_")):
        del os.environ[key]

engine = Path(sys.argv[1]).resolve()
runner = engine / "dolos-run"
node_path = shutil.which("node")
if not node_path:
    raise SystemExit("Terminal integration tests require Node in PATH.")
node = Path(node_path)
checks = []

def check(ok, label):
    if not ok:
        raise AssertionError(label)
    checks.append(label)

with tempfile.TemporaryDirectory(prefix="dolos-terminal-") as directory:
    root = Path(directory)
    config = root / "config.json"
    fields = []
    values = [
        ("uuid", "uuid", "D37254A6-8C91-5B20-A7E3-9F160C82D5B4"),
        ("serial", "serial", "C02ABCDEFGH1"),
        ("mlb", "serial", "C027123456789ABCD"),
        ("model", "model", "Mac15,7"),
        ("hostname", "hostname", "test-mac"),
        ("ecid", "ecid", "0123456789ABCDEF"),
        ("disk", "uuid", "7B129E30-5A64-48C2-93D1-E60F4A872B09"),
        ("mac", "mac", "02:11:22:33:44:55"),
        ("interface", "mac", "02:AA:BB:CC:DD:66"),
        ("wifi-mac", "mac", "60:3E:5F:AA:BB:CC"),
        ("bt-mac", "mac", "60:3E:5F:AA:BB:CD"),
        ("ssd", "serial", "0123456789ABCDEF"),
        ("battery", "serial", "ABCDEFGHJKLMNPQRST"),
        ("coverglass", "serial", "ABCDEFGHJKLMNPQRS"),
        ("panel", "serial", "ABCDEFGHJKLMNPQRS"),
        ("als", "serial", "0123456789ABCDEF"),
        ("kbd", "serial", "FM7ABCDEFGHJKL+ARMT"),
        ("touchid", "serial", "0123456789abcdef0123456789abcdef"),
    ]
    for field_id, kind, value in values:
        alphabet = "lowerHex" if field_id == "touchid" else "hex" if field_id in ("ecid", "ssd", "als") else "lowerDigits" if kind == "hostname" else "upperDigits"
        fields.append(dict(id=field_id, title=field_id, subtitle=field_id, kind=kind,
                           enabled=field_id in ("uuid", "serial", "mlb", "model", "hostname", "disk", "mac", "interface"),
                           value=value.upper() if field_id in ("wifi-mac", "bt-mac") else value, interface="en0",
                           rule=dict(length=len(value), prefix="02" if kind == "mac" else "",
                                     suffix="+ARMT" if field_id == "kbd" else "", alphabet=alphabet)))
    for field in fields:
        if field["id"] == "uuid": field["rule"]["prefix"] = "D"
        elif field["id"] == "disk": field["rule"]["prefix"] = "7"
        elif field["id"] == "mlb": field["rule"]["prefix"] = "C027123456789ABCD"[:-1]
        elif field["id"] in ("wifi-mac", "bt-mac"): field["rule"]["prefix"] = "60:3E:5F"
        elif field["id"] == "serial": field["rule"]["prefix"] = "C02"
        elif field["id"] == "battery": field["rule"]["prefix"] = "ABCDEFGHJKLMNPQRST"[:-1]
        elif field["id"] == "coverglass": field["rule"]["prefix"] = "ABCDEFGHJKLMNPQRS"[:-1]
        elif field["id"] == "panel": field["rule"]["prefix"] = "ABCDEFGHJKLMNPQRS"[:-1]
        elif field["id"] == "ssd": field["rule"]["prefix"] = "0123456789ABCDEF"[:-1]
        elif field["id"] == "als": field["rule"]["prefix"] = "0123456789ABCDEF"[:-1]
        elif field["id"] == "touchid": field["rule"]["prefix"] = "0123456789abcdef0123456789abcdef"[:-1]
        elif field["id"] == "kbd": field["rule"]["prefix"] = "FM7"
    data = dict(version=1, fields=fields,
                target=dict(mode="attach", program="/deliberately/invalid", arguments="ignored",
                            directory="/deliberately/invalid", pid="", processName="", python="", verbose=False))
    def save():
        config.write_text(json.dumps(data | {"fields": [f | {"value": f["value"]} for f in fields]}))
    save()
    env = dict(os.environ, DOLOS_CONFIG=str(config))
    def run(program, args=(), custom_env=None):
        return subprocess.run([str(runner), "--", str(program), *args], cwd=root,
                              env=custom_env or env, capture_output=True, text=True, timeout=15)
    before = config.read_bytes()
    keys = ["SPOOF_UUID", "SPOOF_SERIAL", "SPOOF_MLB", "SPOOF_MODEL",
            "SPOOF_HOSTNAME", "SPOOF_DISK_UUID", "SPOOF_MAC", "SPOOF_MAC_en0"]
    js = "console.log(JSON.stringify({env:process.env,args:process.argv.slice(1),cwd:process.cwd()}))"
    special = ["", "space arg", "line1\nline2", "'\"$();*" + chr(96)]
    result = run(node, ["-e", js, "--", *special])
    check(result.returncode == 0, "runner launches native Node")
    output = json.loads(result.stdout)
    check(output["args"] == special, "arguments preserved literally including empty and newline")
    check(Path(output["cwd"]).resolve() == root.resolve(), "calling project directory preserved")
    enabled_values = [value for value in values if value[0] in ("uuid", "serial", "mlb", "model", "hostname", "disk", "mac", "interface")]
    check(all(output["env"][key] == value[2] for key, value in zip(keys, enabled_values)), "all eight saved fields forwarded")
    check("DYLD_INSERT_LIBRARIES" in output["env"], "injection requested for enabled fields")
    check(run(node, ["-e", "process.exit(23)"]).returncode == 23, "target exit status preserved")
    check(run("node", ["--version"]).returncode == 0, "PATH lookup supported")
    baseline_probe = subprocess.check_output([str(engine / "probe")], text=True, env={k:v for k,v in os.environ.items() if not k.startswith(("SPOOF_", "DYLD_"))})
    probe = run(engine / "probe")
    check(probe.returncode == 0, "real engine probe runs")
    daily_log = root / "CallLogs" / (datetime.now().astimezone().strftime("%Y-%m-%d") + ".jsonl")
    call_records = [json.loads(line) for line in daily_log.read_text().splitlines()] if daily_log.exists() else []
    check(any(row["process"] == "probe" and row["caller"] == str(engine / "probe") and
              row["method"] == "IORegistryEntryCreateCFProperty" and row["fingerprint"] == "IOPlatformUUID" and
              row["value"] == values[0][2] and row["pid"] > 0 for row in call_records),
          "terminal launch writes caller, process, API, fingerprint and return value")
    script = root / "zsh caller"
    script.write_text(f"#!/bin/zsh\n{json.dumps(str(engine / 'probe'), ensure_ascii=False)}\n")
    script.chmod(0o755)
    scripted = run(script)
    check(scripted.returncode == 0,
          f"zsh shebang fixture runs: rc={scripted.returncode}, stderr={scripted.stderr!r}, stdout={scripted.stdout!r}")
    call_records = [json.loads(line) for line in daily_log.read_text().splitlines()]
    check(any(row["process"] == "probe" and row["caller"] == str(script) and
              row["value"] == values[0][2] for row in call_records),
          "final caller survives zsh interpretation and child probe execution")

    # Simulate another launcher (for example Dodonai) injecting Codex without
    # SPOOF_CALLER. Shells and system utilities must resolve to their Codex parent.
    parent_source = root / "caller_parent.c"
    parent_source.write_text(r'''
#include <sys/wait.h>
#include <unistd.h>
int main(int argc, char **argv) {
    if (argc != 2) return 64;
    pid_t child = fork();
    if (child < 0) return 70;
    if (child == 0) {
        execl("/bin/bash", "bash", "--noprofile", "--norc", "-i", "-c", argv[1], (char *)0);
        _exit(127);
    }
    int status = 0;
    if (waitpid(child, &status, 0) < 0) return 71;
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
    return 1;
}
''')
    codex = root / "codex"
    subprocess.run(["xcrun", "clang", str(parent_source), "-o", str(codex)],
                   check=True, capture_output=True)
    codex_env = dict(output["env"])
    codex_env.pop("SPOOF_CALLER", None)
    before_calls = len(call_records)
    codex_command = json.dumps(str(engine / "probe"), ensure_ascii=False) + "; /usr/bin/uname -n >/dev/null"
    codex_run = subprocess.run([str(codex), codex_command], cwd=root, env=codex_env,
                               capture_output=True, text=True, timeout=15)
    check(codex_run.returncode == 0,
          f"Codex parent fixture runs: rc={codex_run.returncode}, stderr={codex_run.stderr!r}")
    call_records = [json.loads(line) for line in daily_log.read_text().splitlines()]
    codex_records = call_records[before_calls:]
    codex_path = str(codex.resolve())
    check(any(row["process"] == "bash" and row["caller"] == codex_path for row in codex_records),
          "bash without SPOOF_CALLER resolves its Codex parent: " +
          repr(sorted(set((row["process"], row["caller"], row["pid"]) for row in codex_records))))
    check(any(row["process"] == "probe" and row["caller"] == str(engine / "probe") for row in codex_records),
          "non-shell child probe retains its own executable as caller")
    check(any(row["process"] == "uname" and row["caller"] == codex_path for row in codex_records),
          "system utility without SPOOF_CALLER resolves its Codex parent")

    # Match system_profiler's same-named worker lifecycle: the CLI parent stays
    # alive through library initialization, then exits before the first API call.
    orphan_shell_source = root / "orphan_shell.c"
    orphan_shell_source.write_text(r'''
#include <stdio.h>
#include <unistd.h>
int main(void) {
    char hostname[256];
    usleep(250000);
    if (gethostname(hostname, sizeof(hostname)) != 0) return 70;
    puts(hostname);
    return 0;
}
''')
    orphan_parent_source = root / "orphan_parent.c"
    orphan_parent_source.write_text(r'''
#include <unistd.h>
int main(int argc, char **argv) {
    if (argc != 2) return 64;
    pid_t child = fork();
    if (child < 0) return 70;
    if (child == 0) {
        execl(argv[1], "bash", (char *)0);
        _exit(127);
    }
    usleep(50000);
    return 0;
}
''')
    orphan_bash = root / "bash"
    orphan_parent = root / "codex-orphan"
    subprocess.run(["xcrun", "clang", str(orphan_shell_source), "-o", str(orphan_bash)],
                   check=True, capture_output=True)
    subprocess.run(["xcrun", "clang", str(orphan_parent_source), "-o", str(orphan_parent)],
                   check=True, capture_output=True)
    before_orphan = len(call_records)
    orphan_run = subprocess.run([str(orphan_parent), str(orphan_bash)], cwd=root, env=codex_env,
                                capture_output=True, text=True, timeout=15)
    check(orphan_run.returncode == 0, "orphaned shell fixture completes after its CLI parent exits")
    call_records = [json.loads(line) for line in daily_log.read_text().splitlines()]
    orphan_records = call_records[before_orphan:]
    check(any(row["process"] == "bash" and row["caller"] == str(orphan_parent.resolve())
              for row in orphan_records),
          "caller cached at library load survives parent exit before the first API call")

    check("[spoof-call]" not in probe.stderr and "[dolos]" not in probe.stderr and
          "[spoof] 已注入" not in probe.stderr,
          "terminal console stays silent while JSONL call logs remain available")
    debug_env = dict(codex_env, SPOOF_CALL_CONSOLE="1")
    debug_probe = subprocess.run([str(engine / "probe")], cwd=root, env=debug_env,
                                 capture_output=True, text=True, timeout=15)
    check(debug_probe.returncode == 0 and "[dolos]" in debug_probe.stderr and
          "[spoof-call]" not in debug_probe.stderr,
          "explicit console debugging uses the dolos marker only when requested")
    check(all(value.lower() in probe.stdout.lower() for field_id, _, value in enabled_values if field_id != "mac"), "real API probe sees explicit saved values")
    identity = dict(line.split("=", 1) for line in probe.stdout.splitlines() if line.startswith("iokitmac_"))
    observed = {}
    enabled_map = {value[0]: value[2] for value in enabled_values}
    for key, value in identity.items():
        name = key.split(":")[1]
        digest = hashlib.sha256(b"dolos/mac/v1\0" + bytes.fromhex("021122334455") + name.encode()).digest()
        expected = enabled_map["interface"].lower() if name == "en0" else ":".join(f"{x:02x}" for x in b"\x02" + digest[1:6])
        check(value.lower() == expected, "IOKit uses interface-specific stable MAC: " + key)
        observed[name] = value.lower()
    check(len(observed) >= 6 and len(set(observed.values())) == len(observed), "six or more interfaces have distinct addresses")
    check(run(engine / "probe").stdout == probe.stdout, "derived interface addresses stable across launches")
    network = lambda text: [line for line in text.splitlines() if line.startswith(("getifaddrs:", "sysctl3:", "sysctl6:"))]
    check(network(probe.stdout) == network(baseline_probe), "network API privacy placeholders unchanged")
    second = run(node, ["-e", js])
    check(json.loads(second.stdout)["env"]["SPOOF_UUID"] == values[0][2] and config.read_bytes() == before,
          "repeated launches do not regenerate or modify saved config")
    ifconfig_command = "/sbin/ifconfig"
    direct_baseline = subprocess.check_output([ifconfig_command, "en0"], text=True)
    def ether(text):
        match = re.search(r"\bether\s+([0-9a-f:]+)", text, re.I)
        return match[1].upper() if match else None
    check(ether(run(ifconfig_command, ["en0"]).stdout) == ether(direct_baseline), "ifconfig opt-in defaults off")
    data["target"]["ifconfigMAC"] = True
    save()
    check(ether(run(ifconfig_command, ["en0"]).stdout) == enabled_map["interface"], "ifconfig opt-in displays explicit en0 address")
    child = "process.stdout.write(require('child_process').execFileSync('/sbin/ifconfig',['en0']))"
    shell_child = "process.stdout.write(require('child_process').execSync('/sbin/ifconfig en0'))"
    check(ether(run(node, ["-e", child]).stdout) == enabled_map["interface"], "CLI execFile ifconfig child sees configured en0")
    check(ether(run(node, ["-e", shell_child]).stdout) == enabled_map["interface"], "CLI shell ifconfig child sees configured en0")
    check(network(run(engine / "probe").stdout) == network(baseline_probe), "ifconfig opt-in does not rewrite ordinary process network APIs")
    check(ether(subprocess.check_output([ifconfig_command, "en0"], text=True)) == ether(direct_baseline),
          "system ifconfig outside wrapper remains unchanged")
    data["fields"][0]["value"] = "837254A6-8C91-5B20-A7E3-9F160C82D5B4"
    save()
    check(json.loads(run(node, ["-e", js]).stdout)["env"]["SPOOF_UUID"] == data["fields"][0]["value"],
          "next launch reads newly saved values")
    data["fields"][4]["enabled"] = False
    data["target"]["verbose"] = True
    save()
    inherited = dict(env, SPOOF_HOSTNAME="stale", DYLD_UNUSED_TEST="stale")
    output = json.loads(run(node, ["-e", js], inherited).stdout)
    check("SPOOF_HOSTNAME" not in output["env"] and "DYLD_UNUSED_TEST" not in output["env"],
          "disabled fields and inherited injection settings removed")
    check(output["env"]["SPOOF_VERBOSE"] == "1", "saved verbose setting applied")
    all_enabled = copy.deepcopy(data)
    for field in data["fields"]:
        field["enabled"] = False
    save()
    output = json.loads(run(node, ["-e", js]).stdout)
    check(not any(k.startswith(("SPOOF_", "DYLD_")) for k in output["env"]), "all disabled bypasses injection")
    check(run("/missing/target").returncode != 0, "missing target rejected")
    config.write_text("{broken")
    check(run(node, ["--version"]).returncode != 0 and config.read_text() == "{broken",
          "corrupt config rejected without overwriting")
    config.unlink()
    check(run(node, ["--version"]).returncode != 0 and not config.exists(), "missing config does not generate defaults")
    data = all_enabled
    data["target"]["verbose"] = False
    save()
    pid, master = pty.fork()
    if pid == 0:
        os.chdir(root)
        interactive = "console.log('TTY:'+Boolean(process.stdin.isTTY&&process.stdout.isTTY&&process.stderr.isTTY));process.stdin.on('data',x=>console.log('ECHO:'+x.toString().trim()))"
        os.execve(runner, [str(runner), "--", str(node), "-e", interactive], env)
    status = None
    transcript = b""
    def receive(needle):
        global transcript
        deadline = time.monotonic() + 10
        while needle not in transcript and time.monotonic() < deadline:
            if select.select([master], [], [], 0.2)[0]:
                transcript += os.read(master, 65536)
        return needle in transcript
    try:
        check(receive(b"TTY:true"), "stdin/stdout/stderr remain a real terminal")
        os.write(master, b"terminal-input\n")
        check(receive(b"ECHO:terminal-input"), "interactive keyboard input reaches target")
        os.write(master, b"\x03")
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            waited, result = os.waitpid(pid, os.WNOHANG)
            if waited:
                status = result
                break
            time.sleep(0.05)
        check(status is not None and os.waitstatus_to_exitcode(status) in (-signal.SIGINT, 130),
              "Ctrl-C reaches foreground target and exits")
    finally:
        if status is None:
            os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)
        os.close(master)

print(json.dumps({"passed": len(checks), "checks": checks}, ensure_ascii=False, indent=2))
