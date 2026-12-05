#!/usr/bin/env bash
set -euo pipefail

device="${ANDROID_SERIAL:?Start the CI Android emulator first}"
mkdir -p .tmp
node tool/fixture_server.cjs > .tmp/android-native-fixture.log 2>&1 &
fixture_pid=$!

cleanup() {
  adb -s "$device" reverse --remove tcp:5277 >/dev/null 2>&1 || true
  kill "$fixture_pid" 2>/dev/null || true
}
trap cleanup EXIT

if ! curl --fail --silent --show-error --retry 15 --retry-connrefused --retry-delay 1 \
    http://127.0.0.1:5277/fixture/events >/dev/null; then
  cat .tmp/android-native-fixture.log
  exit 1
fi
adb -s "$device" reverse tcp:5277 tcp:5277

flutter drive --flavor direct --debug --driver=test_driver/integration_test.dart \
  --target=integration_test/webdav_restore_native_test.dart -d "$device"
flutter drive --flavor direct --debug --driver=test_driver/integration_test.dart \
  --target=integration_test/dlna_native_test.dart -d "$device"
