#!/usr/bin/env python3
"""Stage source-built Gamescope libraries and verify their build receipts."""
import hashlib
import json
from pathlib import Path
import shutil

from source_build_contract import GAMESCOPE_RUNTIME, validate_binary

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / 'build/gamescope/arm64-v8a'
DEST = ROOT / 'entry/libs/arm64-v8a'


def sha(data):
    return hashlib.sha256(data).hexdigest()


def main():
    core = json.loads((WORK / 'native-build.json').read_text())
    deps = json.loads((WORK / 'deps/deps-build.json').read_text())
    if (core['platform'] != 'aarch64-linux-ohos' or deps['platform'] != 'aarch64-linux-ohos'
            or core['sourceReceiptSha256'] != sha((WORK / 'source-receipt.json').read_bytes())):
        raise ValueError('Gamescope source or platform receipt mismatch')
    records = [core] + deps['libraries']
    expected = {Path(name).name for name in GAMESCOPE_RUNTIME}
    if {Path(record['library']).name for record in records} != expected or len(records) != len(expected):
        raise ValueError('Unexpected Gamescope library inventory')
    DEST.mkdir(parents=True, exist_ok=True)
    for record in records:
        source = Path(record['library'])
        expected_dir = WORK / ('install/lib' if source.name == 'libgamescope_core.so' else 'deps/usr/lib')
        if source.parent.resolve() != expected_dir.resolve():
            raise ValueError('Unexpected Gamescope build output: ' + str(source))
        data = source.read_bytes()
        if sha(data) != record['sha256'] or ('bytes' in record and len(data) != record['bytes']):
            raise ValueError('Gamescope build identity mismatch: ' + source.name)
        validate_binary('libs/arm64-v8a/' + source.name, data)
        shutil.copyfile(source, DEST / source.name)
        print('Staged', source.name, record['sha256'], flush=True)


if __name__ == '__main__':
    main()
