#!/usr/bin/env python3
"""Fetch the pinned Gamescope and X11 extension source archives."""
import json
from pathlib import Path

from locked_download import fetch

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / 'build/gamescope/cache'


def main():
    CACHE.mkdir(parents=True, exist_ok=True)
    gamescope = json.loads((ROOT / 'components/gamescope-source.lock.json').read_text())
    deps = json.loads((ROOT / 'components/gamescope-ohos-deps.lock.json').read_text())
    groups = ((gamescope['sources'], gamescope['origins']),
              (deps['sources'], ('https://www.x.org', 'https://xorg.freedesktop.org')))
    for sources, origins in groups:
        for source in sources:
            archive = source['archive']
            if Path(archive).name != archive:
                raise ValueError('Archive must be a basename: ' + archive)
            fetch(source['url'], source['bytes'], source['sha256'], CACHE / archive,
                  origins=origins)
            print('Verified', archive, flush=True)


if __name__ == '__main__':
    main()
