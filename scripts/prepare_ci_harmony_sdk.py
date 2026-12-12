#!/usr/bin/env python3
"""Download and install the pinned Linux HarmonyOS SDK for CI."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import urllib.parse
import urllib.request


ROOT = Path(__file__).resolve().parents[1]
LOCK = json.loads((ROOT / 'ci/harmony-sdk.lock.json').read_text(encoding='utf-8'))


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            value.update(chunk)
    return value.hexdigest()


def verified(path):
    return (path.is_file() and path.stat().st_size == LOCK['archiveBytes']
            and digest(path) == LOCK['archiveSha256'])


def download(archive):
    if verified(archive):
        print('Using verified cached HarmonyOS SDK archive')
        return
    archive.parent.mkdir(parents=True, exist_ok=True)
    with urllib.request.urlopen(LOCK['metadataUrl'], timeout=30) as response:
        package = json.load(response)['platforms']['linux-x64']
    url = urllib.parse.urlsplit(package['downloadUrl'])
    if (url.scheme != 'https' or url.hostname != LOCK['downloadHost']
            or Path(url.path).name != LOCK['archive']
            or package['sha256'] != LOCK['archiveSha256']
            or int(package['packageSize']) != LOCK['archiveBytes']):
        raise ValueError('HarmonyOS SDK download metadata does not match the lock')
    partial = archive.with_name(archive.name + '.partial')
    try:
        subprocess.run(['curl', '--fail', '--location', '--silent', '--show-error',
                        '--retry', '3', '--connect-timeout', '30', '--max-time', '1200',
                        '--referer', 'https://developer.huawei.com/', '--user-agent', 'Mozilla/5.0',
                        '--output', str(partial), package['downloadUrl']], check=True)
        if not verified(partial):
            raise ValueError('HarmonyOS SDK archive size or SHA-256 mismatch')
        os.replace(partial, archive)
    finally:
        partial.unlink(missing_ok=True)
    print('Downloaded and verified HarmonyOS SDK archive')


def install(archive, destination):
    if not verified(archive):
        raise ValueError('HarmonyOS SDK archive size or SHA-256 mismatch')
    if destination.exists() and any(destination.iterdir()):
        raise ValueError('HarmonyOS SDK installation directory is not empty')
    destination.mkdir(parents=True, exist_ok=True)
    # The ZIP contains Unix symlinks, including clang. unzip preserves them.
    # Emulator, analyzer and other IDE-only tools are not needed for builds.
    patterns = [f'command-line-tools/{name}/*' for name in ('bin', 'tool', 'sdk', 'hvigor', 'ohpm')]
    subprocess.run(['unzip', '-q', str(archive), *patterns, '-d', str(destination)], check=True)
    tool = destination / 'command-line-tools'
    metadata = json.loads((tool / 'sdk/default/sdk-pkg.json').read_text(encoding='utf-8'))['data']
    if metadata['version'] != LOCK['sdkVersion'] or metadata['apiVersion'] != LOCK['apiVersion']:
        raise ValueError('Installed HarmonyOS SDK version does not match the lock')
    for component in ('native', 'ets', 'toolchains'):
        package = json.loads((tool / 'sdk/default/openharmony' / component / 'oh-uni-package.json')
                             .read_text(encoding='utf-8'))
        if package['version'] != LOCK['sdkVersion'] or package['apiVersion'] != LOCK['apiVersion']:
            raise ValueError(f'HarmonyOS SDK {component} version does not match the lock')
    subprocess.run([tool / 'sdk/default/openharmony/native/llvm/bin/clang', '--version'], check=True)
    subprocess.run([tool / 'bin/hvigorw', '--version'], check=True)
    print(f'Installed HarmonyOS SDK {metadata["version"]} in {tool}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=('download', 'install'))
    parser.add_argument('--archive', type=Path, required=True)
    parser.add_argument('--destination', type=Path)
    args = parser.parse_args()
    if args.action == 'download':
        download(args.archive)
    else:
        if args.destination is None:
            parser.error('install requires --destination')
        install(args.archive, args.destination)


if __name__ == '__main__':
    main()
