#!/usr/bin/env bash
set -euo pipefail

: "${DIRECT_KEYSTORE_BASE64:?Configure the Direct signing keystore}"
: "${DIRECT_KEYSTORE_PASSWORD:?Configure the Direct signing password}"
: "${DIRECT_KEY_ALIAS:?Configure the Direct signing alias}"
: "${VERSION_NAME:?}" "${VERSION_CODE:?}"
: "${AOT_SHA256_ARM64:?Missing verified ARM64 Dart AOT digest}"
: "${AOT_SHA256_ARMV7:?Missing verified ARMv7 Dart AOT digest}"

tools="${ANDROID_HOME:?Install Android build tools}/build-tools/36.0.0"
expected=$(printf '%s' "${DIRECT_SIGNING_CERT_SHA256:?Configure the expected signing certificate}" | tr -d ':' | tr '[:upper:]' '[:lower:]')
[[ "$expected" =~ ^[0-9a-f]{64}$ ]]

umask 077
scratch=$(mktemp -d "${RUNNER_TEMP:-/tmp}/jellume-direct.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
printf '%s' "$DIRECT_KEYSTORE_BASE64" | base64 --decode > "$scratch/direct.p12"
mkdir -p .tmp/direct-release

for arch in arm64 armv7; do
  case "$arch" in
    arm64) abi=arm64-v8a; expected_aot=$AOT_SHA256_ARM64 ;;
    armv7) abi=armeabi-v7a; expected_aot=$AOT_SHA256_ARMV7 ;;
  esac
  apk=".tmp/direct-build/unsigned-$arch.apk"
  name="Jellume-$VERSION_NAME-direct-$arch.apk"
  output=".tmp/direct-release/$name"

  "$tools/zipalign" -P 16 -f 4 "$apk" "$scratch/aligned.apk"
  "$tools/apksigner" sign --ks "$scratch/direct.p12" --ks-type PKCS12 \
    --ks-key-alias "$DIRECT_KEY_ALIAS" --ks-pass env:DIRECT_KEYSTORE_PASSWORD \
    --key-pass env:DIRECT_KEYSTORE_PASSWORD --out "$output" "$scratch/aligned.apk"
  "$tools/zipalign" -c -P 16 4 "$output"
  certificate=$("$tools/apksigner" verify --print-certs "$output" | awk '/^Signer #1 certificate SHA-256 digest:/ {print $NF}')
  if [[ "$certificate" != "$expected" ]]; then
    echo "The $arch APK certificate does not match the previous Direct app" >&2
    exit 1
  fi

  badging=$("$tools/aapt" dump badging "$output")
  [[ "$badging" == *"package: name='app.altriayu.jellume' versionCode='$VERSION_CODE' versionName='$VERSION_NAME'"* ]]
  [[ "$(awk '/^native-code:/ {print}' <<< "$badging")" == "native-code: '$abi'" ]]
  aot_sha256=$(unzip -p "$output" "lib/$abi/libapp.so" | sha256sum | cut -d' ' -f1)
  [[ "$aot_sha256" == "$expected_aot" ]]
  (cd .tmp/direct-release && sha256sum "$name" > "$name.sha256")
done
