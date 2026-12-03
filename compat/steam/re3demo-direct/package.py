#!/usr/bin/env python3
"""Package the verified x64 RE3 Demo Direct runtime with its Steam launch profile."""

import argparse
import hashlib
from pathlib import Path
from tempfile import NamedTemporaryFile
import zipfile


PROFILE = Path(__file__).resolve().parent
REPO = PROFILE.parents[2]
INSTALL = "compat-profiles/re3demo-direct"
VERIFIED_DLLS = {
    "d3d11.dll": "f57c177be746d5cc163eaae5abad645293138b5e8f2b4e561e75849d5ae9b9d1",
    "dxgi.dll": "83359aeec2e46f63c06ce1082affb0c731edb2f0ed68d499e23eafcfdf473168",
}


def checked_dll(name: str, path: Path) -> bytes:
    content = path.read_bytes()
    digest = hashlib.sha256(content).hexdigest()
    if digest != VERIFIED_DLLS[name]:
        raise ValueError(f"{path} does not match the verified {name}: {digest}")
    offset = int.from_bytes(content[0x3C:0x40], "little")
    if content[:2] != b"MZ" or content[offset:offset + 6] != b"PE\0\0\x64\x86":
        raise ValueError(f"{path} is not an AMD64 PE file")
    return content


def package(output: Path, d3d11: Path, dxgi: Path) -> None:
    members = {
        "README.md": (PROFILE / "README.md").read_bytes(),
        f"{INSTALL}/launch.cmd": (PROFILE / "launch.cmd").read_bytes(),
        f"{INSTALL}/dxvk.conf": (PROFILE / "dxvk.conf").read_bytes(),
        f"{INSTALL}/x64/d3d11.dll": checked_dll("d3d11.dll", d3d11),
        f"{INSTALL}/x64/dxgi.dll": checked_dll("dxgi.dll", dxgi),
        f"{INSTALL}/DXVK-LICENSE.txt": (REPO / "licenses/third-party/dxvk-legacy/LICENSE").read_bytes(),
    }
    output.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(dir=output.parent, suffix=".partial", delete=False) as stream:
        temporary = Path(stream.name)
    try:
        with zipfile.ZipFile(temporary, "w") as archive:
            for name, data in members.items():
                archive.writestr(zipfile.ZipInfo(name), data, compress_type=zipfile.ZIP_DEFLATED)
        with zipfile.ZipFile(temporary) as archive:
            for name, data in members.items():
                if archive.read(name) != data:
                    raise ValueError(f"Archive verification failed for {name}")
        temporary.replace(output)
    finally:
        temporary.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--d3d11", type=Path, required=True)
    parser.add_argument("--dxgi", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    package(args.output, args.d3d11, args.dxgi)
