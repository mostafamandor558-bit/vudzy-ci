#!/usr/bin/env bash
# Bring two already-tested apks out of their artifacts, byte for byte, so they can be compared.
# Nothing is installed and nothing is rebuilt here: fetch, check the sha, print the bytes.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/two"

pull() { # $1 = artifact id, $2 = expected sha256, $3 = tag
  local art=$1
  local want=$2
  local tag=$3
  local dir="$OUT/two/$tag" code got apk
  mkdir -p "$dir"
  for tok in "${VUDZY_RW_TOKEN:-}" "${GITHUB_TOKEN:-}"; do
    [ -z "$tok" ] && continue
    code=$(curl -sL -o "$OUT/two/$tag.zip" -w '%{http_code}' \
      -H "Authorization: token $tok" -H "Accept: application/vnd.github+json" \
      "https://api.github.com/repos/mostafamandor558-bit/vudzy-ci/actions/artifacts/$art/zip")
    echo "-- [$tag] artifact $art: http $code, $(stat -c %s "$OUT/two/$tag.zip" 2>/dev/null || echo 0) bytes"
    [ "$code" = "200" ] && break
  done
  if ! unzip -t "$OUT/two/$tag.zip" >/dev/null 2>&1; then
    echo "-- [$tag] FAIL: the artifact did not come down as a zip"; head -c 300 "$OUT/two/$tag.zip"; return 1
  fi
  unzip -o -q "$OUT/two/$tag.zip" -d "$dir"
  for apk in $(find "$dir" -name '*.apk'); do
    got=$(sha256sum "$apk" | cut -d' ' -f1)
    echo "-- [$tag] $(basename "$apk"): $(stat -c %s "$apk") bytes sha256=$got"
    if [ "$got" = "$want" ]; then
      echo "-- [$tag] MATCH: this is the tested build"
      base64 -w0 "$apk" | fold -w 200 | sed "s/^/B64${tag} /"
      echo
      return 0
    fi
  done
  echo "-- [$tag] FAIL: none of the apks in this artifact has sha256 $want"
  return 1
}

say() { echo; echo "===== $* ====="; }
say "1: the anti gravity player3 apk, run 52046091757"
pull 17949943102 c6adfa66e06528f14e1466053aafd09a6a2ccbf23eb074dcacaf5c896e583358 P3

say "2: the anti gravity source zip, ci/p3m2.zip, byte for byte"
Z=/tmp/ci/p3m2.zip
code=$(curl -sL -o "$Z" -w '%{http_code}' -H "Authorization: token ${VUDZY_RW_TOKEN:-}" \
  "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/p3m2.zip")
echo "-- http $code, $(stat -c %s "$Z" 2>/dev/null || echo 0) bytes sha256=$(sha256sum "$Z" 2>/dev/null | cut -d' ' -f1)"
if unzip -t "$Z" >/dev/null 2>&1; then
  echo "-- the zip is intact; its top level:"
  unzip -l "$Z" | head -12 | sed 's/^/   /'
  base64 -w0 "$Z" | fold -w 200 | sed 's/^/B64ZIP /'
  echo
else
  echo "-- FAIL: ci/p3m2.zip did not come down as a zip"; head -c 300 "$Z"
fi
say "done"
