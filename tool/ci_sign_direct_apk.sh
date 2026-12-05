#!/usr/bin/env bash
set -euo pipefail

: "${DIRECT_KEYSTORE_BASE64:?Configure the Direct signing keystore}"
: "${DIRECT_KEYSTORE_PASSWORD:?Configure the Direct signing password}"
: "${DIRECT_KEY_ALIAS:?Configure the Direct signing alias}"

apk=.tmp/direct-build/unsigned.apk
tools="${ANDROID_HOME:?Install Android build tools}/build-tools/36.0.0"
output=".tmp/direct-release/Jellume-${VERSION_NAME:?}-direct-arm64.apk"
expected=$(printf '%s' "${DIRECT_SIGNING_CERT_SHA256:?Configure the expected signing certificate}" | tr -d ':' | tr '[:upper:]' '[:lower:]')
[[ "$expected" =~ ^[0-9a-f]{64}$ ]]

umask 077
scratch=$(mktemp -d "${RUNNER_TEMP:-/tmp}/jellume-direct.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
printf '%s' "$DIRECT_KEYSTORE_BASE64" | base64 --decode > "$scratch/direct.p12"
mkdir -p .tmp/direct-release

"$tools/zipalign" -P 16 -f 4 "$apk" "$scratch/aligned.apk"
"$tools/apksigner" sign --ks "$scratch/direct.p12" --ks-type PKCS12 \
  --ks-key-alias "$DIRECT_KEY_ALIAS" --ks-pass env:DIRECT_KEYSTORE_PASSWORD \
  --key-pass env:DIRECT_KEYSTORE_PASSWORD --out "$output" "$scratch/aligned.apk"
"$tools/zipalign" -c -P 16 4 "$output"
certificate=$("$tools/apksigner" verify --print-certs "$output" | awk '/^Signer #1 certificate SHA-256 digest:/ {print $NF}')
if [[ "$certificate" != "$expected" ]]; then
  echo 'The APK certificate does not match the previous Direct app' >&2
  exit 1
fi

badging=$("$tools/aapt" dump badging "$output")
[[ "$badging" == *"package: name='app.altriayu.jellume' versionCode='${VERSION_CODE:?}' versionName='$VERSION_NAME'"* ]]
[[ "$(awk '/^native-code:/ {print}' <<< "$badging")" == "native-code: 'arm64-v8a'" ]]
aot_sha256=$(unzip -p "$output" lib/arm64-v8a/libapp.so | sha256sum | cut -d' ' -f1)
[[ "$aot_sha256" == "${AOT_SHA256:?Missing verified Dart AOT digest}" ]]
cd .tmp/direct-release
sha256sum "$(basename "$output")" > "$(basename "$output").sha256"
