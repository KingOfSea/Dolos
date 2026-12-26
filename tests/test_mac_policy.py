
import os, pathlib, re, subprocess, tempfile
root = pathlib.Path(__file__).resolve().parent.parent
source = (root / "spoof.c").read_text()
assert "ifconfig_view_enabled()" in source, "network rewrites must be gated to ifconfig"
source = re.sub(r"^DYLD_INTERPOSE\(.*$", "", source, flags=re.M)
for original, replacement in [
    ("IORegistryEntryCreateCFProperty", "mock_create"),
    ("IORegistryEntrySearchCFProperty", "mock_search"),
    ("IORegistryEntryCreateCFProperties", "mock_properties"),
    ("sysctl", "mock_sysctl"),
]:
    source = re.sub(r"\b" + original + r"(?=\()", replacement, source)
declarations = """
static CFTypeRef mock_create(io_registry_entry_t, CFStringRef, CFAllocatorRef, IOOptionBits);
static CFTypeRef mock_search(io_registry_entry_t, const io_name_t, CFStringRef, CFAllocatorRef, IOOptionBits);
static kern_return_t mock_properties(io_registry_entry_t, CFMutableDictionaryRef *, CFAllocatorRef, IOOptionBits);
static int mock_sysctl(int *, u_int, void *, size_t *, void *, size_t);
"""
marker = source.index("/* ------------------------------------------------------------------ 配置")
source = source[:marker] + declarations + source[marker:]
with tempfile.TemporaryDirectory(prefix="dolos-mac-policy-") as directory:
    work = pathlib.Path(directory)
    (work / "policy.c").write_text(source + (root / "tests/mac_policy.c").read_text())
    subprocess.run(["xcrun", "clang", "-Wall", "-Wextra", "-fsanitize=address,undefined", "-g", str(work / "policy.c"),
                    "-o", str(work / "policy"), "-framework", "IOKit", "-framework", "CoreFoundation"], check=True)
    clean = {k: v for k, v in os.environ.items() if not k.startswith(("SPOOF_", "DYLD_"))}
    subprocess.run([str(work / "policy")], check=True, env=clean)
