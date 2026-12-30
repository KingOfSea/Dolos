"""Download a compatible Frida 17 wheel with byte-level progress, then install it."""
import hashlib
import json
import os
import pathlib
import platform
import re
import subprocess
import sys
import urllib.request

PYPI_URL = "https://pypi.org/pypi/frida/json"
CHUNK_SIZE = 256 * 1024


def emit(kind, *values):
    print("DOLOS_" + kind, *values, flush=True)


def version_key(version):
    if not re.fullmatch(r"17(?:\.\d+){2,3}", version):
        return None
    return tuple(int(part) for part in version.split("."))


def select_wheel(metadata):
    if platform.machine().lower() not in ("arm64", "aarch64"):
        raise RuntimeError("Dolos 的自动安装目前仅支持 Apple Silicon。")
    candidates = []
    for version, files in metadata.get("releases", {}).items():
        key = version_key(version)
        if key is None:
            continue
        for item in files:
            name = item.get("filename", "")
            if (item.get("packagetype") == "bdist_wheel" and not item.get("yanked", False)
                    and "-cp37-abi3-macosx_" in name and name.endswith("_arm64.whl")):
                candidates.append((key, item))
    if not candidates:
        raise RuntimeError("Frida 官方源没有适用于此 Mac 的 17.x 安装包。")
    return max(candidates, key=lambda candidate: candidate[0])[1]


def download(item, directory):
    directory.mkdir(parents=True, exist_ok=True)
    destination = directory / item["filename"]
    partial = destination.with_name(destination.name + ".part")
    expected_hash = item.get("digests", {}).get("sha256", "")
    digest = hashlib.sha256()
    received = 0
    emit("STEP", "download")
    with urllib.request.urlopen(item["url"], timeout=30) as response, partial.open("wb") as output:
        total = int(response.headers.get("Content-Length") or item.get("size") or 0)
        emit("PROGRESS", received, total)
        while True:
            chunk = response.read(CHUNK_SIZE)
            if not chunk:
                break
            output.write(chunk)
            digest.update(chunk)
            received += len(chunk)
            emit("PROGRESS", received, total)
    if total and received != total:
        raise RuntimeError(f"下载不完整：已接收 {received} 字节，预期 {total} 字节。")
    if expected_hash and digest.hexdigest() != expected_hash:
        raise RuntimeError("Frida 安装包 SHA-256 校验失败，请重试。")
    os.replace(partial, destination)
    return destination


def main():
    if len(sys.argv) != 2:
        raise RuntimeError("缺少安装目录参数。")
    with urllib.request.urlopen(PYPI_URL, timeout=30) as response:
        metadata = json.load(response)
    wheel = download(select_wheel(metadata), pathlib.Path(sys.argv[1]))
    emit("STEP", "install")
    subprocess.run([
        sys.executable, "-m", "pip", "--isolated", "install", "--no-user",
        "--no-deps", str(wheel)
    ], check=True)


if __name__ == "__main__":
    main()
