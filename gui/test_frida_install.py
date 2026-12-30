"""Offline checks for wheel selection, byte progress and download integrity."""
import contextlib
import hashlib
import importlib.util
import io
import pathlib
import tempfile

spec = importlib.util.spec_from_file_location("frida_install", pathlib.Path(__file__).with_name("frida_install.py"))
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)


def item(version, suffix="_arm64.whl", yanked=False):
    name = f"frida-{version}-cp37-abi3-macosx_11_0{suffix}"
    return {"filename": name, "packagetype": "bdist_wheel", "yanked": yanked}


selected = installer.select_wheel({"releases": {
    "17.9.0": [item("17.9.0")],
    "17.32.3": [item("17.32.3")],
    "17.33.0": [item("17.33.0", yanked=True)],
    "18.0.0": [item("18.0.0")],
    "17.34.0": [item("17.34.0", suffix="_x86_64.whl")],
}})
assert selected["filename"].startswith("frida-17.32.3-"), selected

with tempfile.TemporaryDirectory(prefix="dolos-frida-download-test-") as directory:
    root = pathlib.Path(directory)
    payload = bytes(range(256)) * 4096
    source = root / "wheel"
    source.write_bytes(payload)
    selected.update({
        "url": source.as_uri(),
        "size": len(payload),
        "digests": {"sha256": hashlib.sha256(payload).hexdigest()},
    })
    output = io.StringIO()
    with contextlib.redirect_stdout(output):
        downloaded = installer.download(selected, root / "download")
    assert downloaded.read_bytes() == payload
    lines = output.getvalue().splitlines()
    assert f"DOLOS_PROGRESS 0 {len(payload)}" in lines
    assert f"DOLOS_PROGRESS {len(payload)} {len(payload)}" == lines[-1]
    progress = [line for line in lines if line.startswith("DOLOS_PROGRESS ")]
    assert len(progress) > 2

    selected["digests"] = {"sha256": "0" * 64}
    try:
        installer.download(selected, root / "bad-download")
    except RuntimeError as error:
        assert "SHA-256" in str(error)
    else:
        raise AssertionError("corrupt download was not rejected")

print("PASS: Frida wheel selection, real byte progress and SHA-256 validation")
