#!/usr/bin/env python3
"""Assemble a Windows Steam import ZIP from one Valve client-update manifest."""

import argparse
from contextlib import ExitStack
import hashlib
import json
from pathlib import Path
import re
import stat
import struct
from zipfile import ZIP_DEFLATED, ZipFile

from prepare_windows_steam_offline import PRIVATE, file_hash

MANIFEST = 'steam_client_win64'
REQUIRED = ('steam.exe', 'steamclient.dll', 'steamclient64.dll', 'steamui.dll',
            'steam/games/platformmenu.vdf', 'bin/cef/cef.win64/steamwebhelper.exe',
            'bin/cef/cef.win64/libcef.dll')


def package_entries(manifest):
    text = manifest.decode('utf-8')
    build = re.search(r'^\s*"version"\s+"([0-9]{10})"', text, re.M)
    if not text.startswith('"win64"') or not build:
        raise ValueError('Expected a Windows x64 client manifest')
    packages = {}
    for block in re.findall(r'\{([^{}]*)\}', text):
        fields = dict(re.findall(r'"([^"]+)"\s+"([^"]*)"', block))
        if 'file' not in fields:
            continue
        name = fields['file']
        digest = fields['sha2']
        if not re.fullmatch(r'[a-z0-9_]+\.zip\.[0-9a-f]{40}', name):
            raise ValueError(f'Invalid client package name {name}')
        if name in packages or not re.fullmatch(r'[0-9a-f]{64}', digest):
            raise ValueError(f'Invalid client package identity {name}')
        packages[name] = (int(fields['size']), digest)
    if not packages:
        raise ValueError('Manifest contains no client packages')
    return build[1], packages


def client_members(packages, source, stack):
    members = {}
    for name, (size, digest) in packages.items():
        path = source / name
        if not path.is_file() or path.stat().st_size != size or file_hash(path) != digest:
            raise ValueError(f'Valve package identity mismatch: {name}')
        archive = stack.enter_context(ZipFile(path))
        for item in archive.infolist():
            if item.is_dir():
                continue
            relative = item.filename
            segments = relative.casefold().split('/')
            if ('\\' in relative or ':' in relative or any(ord(c) < 32 for c in relative) or
                    any(not s or s.endswith(('.', ' ')) for s in segments) or
                    stat.S_ISLNK(item.external_attr >> 16)):
                raise ValueError(f'Unsafe Valve package member {relative}')
            if any(part in PRIVATE or part.startswith('ssfn') for part in segments):
                raise ValueError(f'Unexpected private data in distribution {relative}')
            key = '/'.join(segments)
            if key in members:
                old = members[key][1]
                with members[key][0].open(old) as left, archive.open(item) as right:
                    if hashlib.file_digest(left, 'sha256').digest() != hashlib.file_digest(right, 'sha256').digest():
                        raise ValueError(f'Conflicting Valve package member {relative}')
            else:
                members[key] = (archive, item)
    missing = set(REQUIRED) - members.keys()
    if missing:
        raise ValueError(f'Missing Windows Steam files: {sorted(missing)}')
    return members


def machine(archive, member):
    with archive.open(member) as stream:
        header = stream.read(64)
        if header[:2] != b'MZ':
            raise ValueError(f'Not a PE file: {member.filename}')
        stream.seek(struct.unpack_from('<I', header, 60)[0])
        signature, value = struct.unpack('<4sH', stream.read(6))
        if signature != b'PE\0\0':
            raise ValueError(f'Missing PE signature: {member.filename}')
        return value


def build(source, output):
    manifest = (source / MANIFEST).read_bytes()
    version, packages = package_entries(manifest)
    destination = output / f'Steam-Windows-x64-{version}-offline.zip'
    output.mkdir(parents=True, exist_ok=True)
    with ExitStack() as stack:
        members = client_members(packages, source, stack)
        for name, expected in (('steam.exe', 0x8664), ('steamclient.dll', 0x14c),
                               ('steamclient64.dll', 0x8664), ('bin/cef/cef.win64/steamwebhelper.exe', 0x8664)):
            if machine(*members[name]) != expected:
                raise ValueError(f'Unexpected PE architecture: {name}')
        pending = destination.with_suffix('.pending')
        try:
            checksums = {}
            with ZipFile(pending, 'w', ZIP_DEFLATED, compresslevel=1) as result:
                receipt = dict(build=version, channel='win64', manifestSha256=hashlib.sha256(manifest).hexdigest(),
                               packages={name: digest for name, (_, digest) in packages.items()})
                extra = {'package/' + MANIFEST + '.manifest': manifest,
                         'steam.cfg': b'BootStrapperInhibitAll=Enable\r\nBootStrapperForceSelfUpdate=False\r\n'}
                for name, data in extra.items():
                    if name.casefold() in members:
                        raise ValueError(f'Valve package already includes generated path {name}')
                    result.writestr('Steam/' + name, data)
                    checksums[name] = hashlib.sha256(data).hexdigest()
                for key in sorted(members):
                    archive, member = members[key]
                    digest = hashlib.sha256()
                    with archive.open(member) as reader, result.open('Steam/' + member.filename, 'w') as writer:
                        for block in iter(lambda: reader.read(1024 * 1024), b''):
                            digest.update(block)
                            writer.write(block)
                    checksums[member.filename] = digest.hexdigest()
                result.writestr('Steam/SHA256SUMS.txt', ''.join(
                    f'{digest}  {name}\n' for name, digest in sorted(checksums.items())))
            with ZipFile(pending) as package:
                for name, expected in checksums.items():
                    with package.open('Steam/' + name) as stream:
                        if hashlib.file_digest(stream, 'sha256').hexdigest() != expected:
                            raise ValueError(f'ZIP member failed integrity verification: {name}')
                receipt.update(files=len(package.infolist()), expandedBytes=sum(i.file_size for i in package.infolist()))
            receipt.update(fileName=destination.name, bytes=pending.stat().st_size, sha256=file_hash(pending))
            pending.replace(destination)
            destination.with_suffix('.json').write_text(json.dumps(receipt, indent=2) + '\n', encoding='utf-8')
        finally:
            pending.unlink(missing_ok=True)
    return destination


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('package_directory', type=Path)
    parser.add_argument('output_directory', type=Path)
    args = parser.parse_args()
    print(build(args.package_directory, args.output_directory))
