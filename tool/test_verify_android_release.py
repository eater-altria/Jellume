from contextlib import redirect_stdout
import io
from pathlib import Path
import struct
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from zipfile import ZipFile

from verify_android_release import compiled_aot, smb_image, verify


def _test_library(abi, text=b'code', debug=b''):
    arm64 = abi == 'arm64-v8a'
    stride = 64 if arm64 else 40
    data = bytearray(64 + stride)
    data[:6] = b'\x7fELF' + bytes([2 if arm64 else 1, 1])
    struct.pack_into('<H', data, 18, 183 if arm64 else 40)
    struct.pack_into('<Q' if arm64 else '<I', data, 40 if arm64 else 32, 64)
    struct.pack_into('<HH', data, 58 if arm64 else 46, stride, 1)
    struct.pack_into('<IQQQQ' if arm64 else '<IIIII', data, 68,
                     1, 6, 4096, len(data), len(text))
    return bytes(data) + text + debug


class NativeAssetTests(unittest.TestCase):
    def test_stale_or_missing_bridge_rejected_even_with_current_dart(self):
        for suffix, prefix, abi in [
            ('apk', 'lib', 'armeabi-v7a'),
            ('aab', 'base/lib', 'arm64-v8a'),
        ]:
            with self.subTest(suffix=suffix), TemporaryDirectory() as tmp:
                root = Path(tmp)
                archive = root / f'app.{suffix}'
                dart = compiled_aot(root, 'directRelease', abi)
                bridge = (root / 'build/app/intermediates/flutter/directRelease'
                          / 'native_assets/jniLibs/lib' / abi / 'libjellume_dovi.so')
                for path, data in [(dart, b'dart'), (bridge, b'new')]:
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(data)
                smb = bridge.with_name('libdart_smb2.so')
                smb.write_bytes(_test_library(abi, debug=b'symbols'))

                def check(version, smb_version=b'code'):
                    with ZipFile(archive, 'w') as package:
                        package.writestr(f'{prefix}/{abi}/libapp.so', b'dart')
                        if version:
                            package.writestr(f'{prefix}/{abi}/{bridge.name}', version)
                        if smb_version:
                            package.writestr(f'{prefix}/{abi}/{smb.name}', _test_library(abi, smb_version))
                    with patch('verify_android_release.elf_build_id', bytes.hex), \
                            redirect_stdout(io.StringIO()):
                        verify(archive, dart, abi)

                with self.assertRaises(KeyError):
                    check(None)
                with self.assertRaisesRegex(ValueError, 'compiled libdovi'):
                    check(b'old')
                with self.assertRaises(KeyError):
                    check(b'new', None)
                with self.assertRaisesRegex(ValueError, 'compiled SMB'):
                    check(b'new', b'old')
                check(b'new')

    def test_reject_wrong_smb_abi_and_truncated_section(self):
        library = _test_library('arm64-v8a')
        with self.assertRaisesRegex(ValueError, 'ABI'):
            smb_image(library, 'armeabi-v7a')
        for end in (64, len(library) - 1):
            with self.assertRaisesRegex(ValueError, 'Truncated'):
                smb_image(library[:end], 'arm64-v8a')
