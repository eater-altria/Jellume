#!/usr/bin/env bash
set -euo pipefail

aab=${1:?Pass the verified Play AAB}
: "${PLAY_UPLOAD_KEYSTORE_BASE64:?Configure the dedicated Play upload keystore}"
: "${PLAY_UPLOAD_STORE_PASSWORD:?Configure the Play keystore password}"
: "${PLAY_UPLOAD_KEY_PASSWORD:?Configure the Play key password}"
: "${PLAY_UPLOAD_KEY_ALIAS:?Configure the Play key alias}"

normalize() { tr -d ':' | tr '[:upper:]' '[:lower:]'; }
expected=$(printf '%s' "${PLAY_UPLOAD_CERT_SHA256:?Configure the Play certificate fingerprint}" | normalize)
direct=$(printf '%s' "${DIRECT_SIGNING_CERT_SHA256:?Configure the Direct certificate fingerprint}" | normalize)
if [[ ! "$expected" =~ ^[0-9a-f]{64}$ || ! "$direct" =~ ^[0-9a-f]{64}$ || "$expected" == "$direct" ]]; then
  echo 'Configure a dedicated Play upload certificate distinct from Direct signing' >&2
  exit 1
fi

umask 077
keystore=$(mktemp "${RUNNER_TEMP:-/tmp}/play-keystore.XXXXXX")
trap 'rm -f "$keystore"' EXIT
printf '%s' "$PLAY_UPLOAD_KEYSTORE_BASE64" | base64 --decode > "$keystore"

certificate_sha256() {
  keytool -J-Duser.language=en -J-Duser.country=US -printcert "$@" | awk '$1=="SHA256:" {print $2}' | normalize
}
fingerprint=$(keytool -J-Duser.language=en -J-Duser.country=US -list -v -keystore "$keystore" \
  -storepass:env PLAY_UPLOAD_STORE_PASSWORD -alias "$PLAY_UPLOAD_KEY_ALIAS" | awk '$1=="SHA256:" {print $2}' | normalize)
[[ "$fingerprint" == "$expected" ]]
jarsigner -keystore "$keystore" -storepass:env PLAY_UPLOAD_STORE_PASSWORD \
  -keypass:env PLAY_UPLOAD_KEY_PASSWORD "$aab" "$PLAY_UPLOAD_KEY_ALIAS"
jarsigner -verify "$aab"
[[ "$(certificate_sha256 -jarfile "$aab")" == "$expected" ]]
for abi in armeabi-v7a arm64-v8a; do
  python3 tool/verify_android_release.py --flavor play --aab "$aab" --abi "$abi"
done
