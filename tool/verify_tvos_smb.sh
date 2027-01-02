#!/bin/sh
# Check the packaged result in Xcode, including Archive. flutter-tvos can
# otherwise succeed while a disabled build hook omits the FFI library.
set -eu
bundle=$1
case "$2" in
  appletvsimulator) platform=TVOSSIMULATOR ;;
  appletvos) platform=TVOS ;;
  *) echo "error: Unknown tvOS SDK $2" >&2; exit 1 ;;
esac
framework=libdart_smb2.framework/libdart_smb2
binary="$bundle/Frameworks/$framework"
manifest="$bundle/flutter_assets/NativeAssetsManifest.json"
if ! test -f "$binary" || ! grep -Fq 'package:dart_smb2/libsmb2' "$manifest" ||
    ! grep -Fq "@rpath/$framework" "$manifest"; then
  echo "error: Missing tvOS SMB native asset. Use the pinned flutter-tvos SDK and enable Dart data assets (see README)." >&2
  exit 1
fi
if ! xcrun vtool -show-build "$binary" | grep -Eq "platform +$platform$"; then
  echo "error: Wrong SMB framework for $platform. Use tool/tvos_simulator.py for the simulator only." >&2
  exit 1
fi
echo "SMB native asset OK ($platform)"
