#!/usr/bin/env python3
"""Reject an APK or AAB containing a stale Dart AOT image."""
import argparse
import hashlib
from pathlib import Path
import struct
from zipfile import ZipFile


def elf_build_id(data):
    """Read GNU build-id notes; stripping debug sections preserves this ID."""
    if data[:6] != b'\x7fELF\x02\x01':
        raise ValueError('Expected a little-endian ELF64 library')
    section_offset = struct.unpack_from('<Q', data, 40)[0]
    entry_size, count = struct.unpack_from('<HH', data, 58)
    for index in range(count):
        section = section_offset + index * entry_size
        if struct.unpack_from('<I', data, section + 4)[0] != 7:
            continue
        offset, size = struct.unpack_from('<QQ', data, section + 24)
        end = offset + size
        while offset + 12 <= end:
            name_size, value_size, kind = struct.unpack_from('<III', data, offset)
            offset += 12
            name = data[offset:offset + name_size].rstrip(b'\0')
            offset += (name_size + 3) & ~3
            value = data[offset:offset + value_size]
            offset += (value_size + 3) & ~3
            if offset > end:
                raise ValueError('Truncated ELF note')
            if name == b'GNU' and kind == 3 and value:
                return value.hex()
    raise ValueError('Dart AOT image has no GNU build ID')


def compiled_aot(root, variant):
    # Compare to flutter assemble's output, before Gradle copies and strips it.
    return root / 'build/app/intermediates/flutter' / variant / 'arm64-v8a/app.so'


def verify(archive, compiled):
    is_bundle = archive.suffix.lower() == '.aab'
    kind = 'AAB' if is_bundle else 'APK'
    lib_prefix = 'base/lib' if is_bundle else 'lib'
    current_id = elf_build_id(compiled.read_bytes())
    with ZipFile(archive) as package:
        packaged = package.read(f'{lib_prefix}/arm64-v8a/libapp.so')
    packaged_id = elf_build_id(packaged)
    if packaged_id != current_id:
        raise ValueError(
            f'STALE {kind}: compiled Dart build ID {current_id}, '
            f'packaged {packaged_id}. Do not distribute this archive.'
        )
    print(f'Dart AOT build ID matches: {current_id}')
    print(f'Packaged libapp.so SHA-256: {hashlib.sha256(packaged).hexdigest()}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--flavor', choices=['direct', 'play'], default='direct')
    archive = parser.add_mutually_exclusive_group()
    archive.add_argument('--apk', type=Path)
    archive.add_argument('--aab', type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    path = args.aab or args.apk or root / f'build/app/outputs/flutter-apk/app-{args.flavor}-release.apk'
    compiled = compiled_aot(root, f'{args.flavor}Release')
    try:
        verify(path, compiled)
    except (ValueError, OSError, KeyError, struct.error) as error:
        parser.exit(1, f'{error}\n')


if __name__ == '__main__':
    main()
