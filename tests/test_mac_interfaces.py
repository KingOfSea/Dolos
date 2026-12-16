"""Real IOKit/network regression; reports counts without exposing baseline identifiers."""
import hashlib, os, re, subprocess
from pathlib import Path
root = Path(__file__).resolve().parent.parent
env = {k:v for k,v in os.environ.items() if not k.startswith(("SPOOF_", "DYLD_"))}
seed = "02:11:22:33:44:55"
explicit = "06:aa:bb:cc:dd:ee"
def parse(args):
    result = subprocess.check_output(args, cwd=root, env=env, text=True)
    return dict(line.split("=",1) for line in result.splitlines() if "=" in line)
def derived(name, prefix=1):
    raw = bytes.fromhex(seed.replace(":",""))
    digest = hashlib.sha256(b"dolos/mac/v1\0" + raw + name.encode()).digest()
    return ":".join(f"{b:02x}" for b in raw[:prefix] + digest[prefix:6])
baseline = parse(["./probe"])
wrapped = ["./spoofwrap", "-m", seed, "-i", "en0=" + explicit]
actual = parse(wrapped + ["--", "./probe"])
again = parse(wrapped + ["--", "./probe"])
network = [key for key in baseline if key.startswith(("getifaddrs:", "sysctl3:", "sysctl6:"))]
assert network and all(actual.get(key) == baseline[key] for key in network)
protected = {"02:00:00:00:00:00","00:00:00:00:00:00","ff:ff:ff:ff:ff:ff"}
seen = {}
keys = [key for key in baseline if key.startswith("iokitmac_")]
assert keys
for key in keys:
    name = key.split(":")[1]
    expected = baseline[key] if baseline[key].lower() in protected else explicit if name == "en0" else derived(name)
    assert actual[key].lower() == expected.lower(), "wrong IOKit MAC: " + key
    assert actual[key] == again[key], "unstable MAC: " + key
    if baseline[key].lower() not in protected:
        seen[name] = actual[key]
assert len(seen) >= 6 and len(seen) == len(set(seen.values())), "interfaces share an address"
# No explicit interface is needed to get stable distinct defaults.
defaults = parse(["./spoofwrap","-m",seed,"--","./probe"])
assert all(defaults[k].lower() == (baseline[k].lower() if baseline[k].lower() in protected else derived(k.split(":")[1])) for k in keys)
# Explicit-only mode does not assign a fake address to unrelated interfaces.
only = parse(["./spoofwrap","-i","en0="+explicit,"--","./probe"])
assert all(only[k].lower() == (explicit if ":en0:" in k and baseline[k].lower() not in protected else baseline[k].lower()) for k in keys)
print(f"PASS: {len(keys)} IOKit properties; {len(seen)} distinct stable interfaces; {len(network)} network records preserved; explicit-only scope verified")
