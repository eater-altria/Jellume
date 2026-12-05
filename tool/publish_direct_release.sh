#!/usr/bin/env bash
set -euo pipefail

: "${GITHUB_SHA:?}" "${RELEASE_TAG:?}" "${VERSION_NAME:?}" "${VERSION_CODE:?}"
apk=".tmp/direct-release/Jellume-$VERSION_NAME-direct-arm64.apk"
[[ -s "$apk" && -s "$apk.sha256" ]]

if [[ -n "$(git ls-remote --tags origin "refs/tags/$RELEASE_TAG")" ]]; then
  git fetch --no-tags origin "refs/tags/$RELEASE_TAG"
  [[ "$(git rev-parse 'FETCH_HEAD^')" == "$GITHUB_SHA" ]]
  git show 'FETCH_HEAD:pubspec.yaml' | cmp - .tmp/direct-build/pubspec.yaml
else
  # Tag a release snapshot whose pubspec matches the binary, without pushing to main.
  export GITHUB_OUTPUT=/dev/null
  python3 tool/ci_direct_version.py "$GITHUB_SHA"
  cmp pubspec.yaml .tmp/direct-build/pubspec.yaml
  git add -- pubspec.yaml
  git -c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
    commit -m "$VERSION_NAME+$VERSION_CODE"
  git -c credential.helper= -c 'credential.helper=!gh auth git-credential' \
    push origin "HEAD:refs/tags/$RELEASE_TAG"
fi

if existing=$(gh release view "$RELEASE_TAG" --json isDraft,assets); then
  if [[ "$(jq -r .isDraft <<< "$existing")" == false ]]; then
    jq -e --arg apk "$(basename "$apk")" \
      'any(.assets[]; .name == $apk) and any(.assets[]; .name == ($apk + ".sha256"))' \
      <<< "$existing" >/dev/null
    echo "Direct release $RELEASE_TAG already published"
    exit 0
  fi
else
  gh release create "$RELEASE_TAG" --verify-tag --draft --generate-notes --title "Jellume $VERSION_NAME"
fi

gh release upload "$RELEASE_TAG" "$apk" "$apk.sha256" --clobber
highest_build=$(git ls-remote --tags origin 'refs/tags/direct-v*' | awk -F '[+\t-]' '
  $(NF-1) ~ /^[0-9]+$/ && $(NF-1) > max {max = $(NF-1) + 0}
  END {print max + 0}
')
latest=false
[[ "$highest_build" == "$VERSION_CODE" ]] && latest=true
gh release edit "$RELEASE_TAG" --draft=false --latest="$latest"
