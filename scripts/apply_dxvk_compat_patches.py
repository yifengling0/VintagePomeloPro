#!/usr/bin/env python3
"""Apply reviewed OHOS DXVK overlays; fail on drift without resetting sources."""
import argparse
import hashlib
import json
import re
import shutil
import tempfile
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]

def stack_applied(source, patches):
    # Later reviewed overlays may modify earlier hunks. Prove the entire stack
    # in reverse order on only the affected files; never reverse caller sources.
    names = {name for patch in patches for name in
             re.findall(r"^\+\+\+ b/(\S+)", patch.read_text(), re.M)}
    if not all((source / name).is_file() for name in names):
        return False
    with tempfile.TemporaryDirectory(prefix='dxvk-overlay-proof-') as folder:
        proof = Path(folder)
        subprocess.run(['git', 'init', '-q', str(proof)], check=True)
        for name in names:
            target = proof / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source / name, target)
        for patch in reversed(patches):
            if subprocess.run(['git', '-C', str(proof), 'apply', '--reverse', str(patch)],
                              capture_output=True).returncode:
                return False
    return True


def apply(source=None, verify_only=False, gpu_bc_upload=False, modern=False):
    if modern:
        from dxvk_runtime_contract import load_modern_lock, source_digest, validate_modern_source
        source = Path(source or ROOT / 'thirdparty/dxvk-modern').resolve(strict=True)
        pin = load_modern_lock()
        patches = [ROOT / row['path'] for row in pin.get('patches', [])]
        for row, patch in zip(pin.get('patches', []), patches):
            if hashlib.sha256(patch.read_bytes().replace(b'\r\n', b'\n')).hexdigest() != row['sha256']:
                raise ValueError('DXVK overlay digest mismatch: ' + row['path'])
        if not verify_only and patches:
            current = source_digest(source / 'src')
            starts = {row['baseSourceSha256']: i for i, row in enumerate(pin['patches'])
                      if 'baseSourceSha256' in row}
            starts[pin['sourceSha256']] = 0
            if current in starts:
                command = ['git', '-c', 'safe.directory=' + str(source), '-C', str(source), 'apply']
                subprocess.run(command + [str(patch) for patch in patches[starts[current]:]], check=True)
        validate_modern_source(source)
        return pin['patchedSourceSha256']

    source = Path(source or ROOT / 'thirdparty/dxvk').resolve(strict=True)
    pin = json.loads((ROOT / 'docs/graphics/texture-compat-runtime.lock.json').read_text())['runtimes']['legacy']
    patches = [ROOT / row['path'] for row in pin.get('patches', [])]
    # Validate all identities before performing any source mutation.
    for row, patch in zip(pin.get('patches', []), patches):
        if hashlib.sha256(patch.read_bytes().replace(b'\r\n', b'\n')).hexdigest() != row['sha256']:
            raise ValueError('DXVK overlay digest mismatch: ' + row['path'])
    command = ['git', '-c', 'safe.directory=' + str(source), '-C', str(source), 'apply']
    experimental = ROOT / 'patches/experimental/gpu-bc-upload/dxvk-legacy.patch'
    has_experimental = (source / 'src/dxvk/dxvk_meta_bc.cpp').exists()
    if gpu_bc_upload and has_experimental and stack_applied(source, [*patches, experimental]):
        from dxvk_runtime_contract import source_digest
        return source_digest(source / 'src')
    if has_experimental:
        if verify_only:
            raise ValueError('DXVK source does not match the requested overlay stack')
        # The optional overlay sits on top, including when extending an older stack.
        subprocess.run(command + ['--reverse', '--check', str(experimental)], check=True)
        subprocess.run(command + ['--reverse', str(experimental)], check=True)
    pending = [] if stack_applied(source, patches) else patches
    if pending and subprocess.run(command + ['--check', str(pending[0])], capture_output=True).returncode:
        # Later patches can rewrite earlier hunks. Identify the applied prefix
        # by reversing it in a scratch tree before appending the new suffix.
        for length in range(len(patches) - 1, 0, -1):
            if stack_applied(source, patches[:length]):
                pending = patches[length:]
                break
    if gpu_bc_upload:
        pending = [*pending, experimental]
    for patch in pending:
        if subprocess.run(command + ['--reverse', '--check', str(patch)], capture_output=True).returncode == 0:
            continue
        if verify_only:
            raise ValueError('DXVK overlay missing: ' + str(patch.relative_to(ROOT)))
        subprocess.run(command + ['--check', str(patch)], check=True)
        subprocess.run(command + [str(patch)], check=True)
    if gpu_bc_upload:
        from dxvk_runtime_contract import source_digest
        return source_digest(source / 'src')
    return pin.get('patchedSourceSha256', pin['sourceSha256'])

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path)
    parser.add_argument('--verify-only', action='store_true')
    parser.add_argument('--gpu-bc-upload', action='store_true')
    parser.add_argument('--modern', action='store_true')
    args = parser.parse_args()
    apply(args.source, args.verify_only, args.gpu_bc_upload, args.modern)
    print(('Modern' if args.modern else 'Legacy') + ' DXVK managed overlays ready')
