#!/usr/bin/env python3
"""Allocate Direct release versions and stamp the release snapshot."""
import argparse
import os
from pathlib import Path
import re
import subprocess


PUBSPEC = Path('pubspec.yaml')
RELEASE_VERSION = re.compile(r'^version: (\d+)\.(\d+)\.(\d+)\+(\d+)$', re.MULTILINE)
DIRECT_TAG = re.compile(r'direct-v(\d+)\.(\d+)\.(\d+)\+(\d+)-g([0-9a-f]{12})')
# Last Direct build issued before GitHub Releases, already available locally.
INITIAL_VERSION = (1, 2, 0)
INITIAL_BUILD = 61


def plan(source, pubspec, tags):
    recorded = []
    matching = []
    for tag in tags:
        match = DIRECT_TAG.fullmatch(tag)
        if match is None:
            continue
        version = tuple(map(int, match.group(1, 2, 3)))
        build = int(match.group(4))
        recorded.append((version, build))
        if match.group(5) == source[:12]:
            matching.append((tag, version, build))
    if len(matching) > 1:
        raise ValueError('More than one Direct release tag matches this source commit')
    if matching:
        return matching[0]
    base = RELEASE_VERSION.search(pubspec)
    if base is None:
        raise ValueError('pubspec.yaml must declare a semantic version and Android build number')
    latest = max((version for version, _ in recorded), default=INITIAL_VERSION)
    latest = max(latest, INITIAL_VERSION)
    highest_build = max((build for _, build in recorded), default=INITIAL_BUILD)
    version = max(tuple(map(int, base.group(1, 2, 3))), (*latest[:2], latest[2] + 1))
    build = max(int(base.group(4)), max(highest_build, INITIAL_BUILD) + 1)
    version_name = '.'.join(map(str, version))
    return f'direct-v{version_name}+{build}-g{source[:12]}', version, build


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', help='Main commit used to build the APK')
    args = parser.parse_args()
    if not re.fullmatch(r'[0-9a-f]{40}', args.source):
        parser.error('An exact Git commit is required')
    tags = subprocess.check_output(['git', 'tag', '--list', 'direct-v*'], text=True).splitlines()
    source = PUBSPEC.read_text()
    tag, version, build = plan(args.source, source, tags)
    version_name = '.'.join(map(str, version))
    updated, count = RELEASE_VERSION.subn(f'version: {version_name}+{build}', source)
    if count != 1:
        raise SystemExit('Expected one version entry in pubspec.yaml')
    PUBSPEC.write_text(updated)
    with Path(os.environ['GITHUB_OUTPUT']).open('a') as output:
        print(f'tag={tag}\nversion_name={version_name}\nversion_code={build}', file=output)


if __name__ == '__main__':
    main()
