#!/usr/bin/env bash
# Bring the exact apk of run 52067290344 out of its artifact, so it can be handed over byte for byte.
# Nothing is installed, nothing is photographed: this only fetches, checks and prints.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/built"
ART=17958833292
WANT=b3cb47828e53b948a084b703233b67ae8df33c5661fa80219696f8572b27ea8b

echo "-- the artifact: $ART"
for tok in "${VUDZY_RW_TOKEN:-}" "${GITHUB_TOKEN:-}"; do
  [ -z "$tok" ] && continue
  code=$(curl -sL -o "$OUT/built.zip" -w '%{http_code}' \
    -H "Authorization: token $tok" -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/mostafamandor558-bit/vudzy-ci/actions/artifacts/$ART/zip")
  echo "-- with a token: http $code, $(stat -c %s "$OUT/built.zip" 2>/dev/null || echo 0) bytes"
  [ "$code" = "200" ] && break
done
if [ ! -s "$OUT/built.zip" ] || ! unzip -t "$OUT/built.zip" >/dev/null 2>&1; then
  echo '-- FAIL: the artifact did not come down as a zip'; head -c 300 "$OUT/built.zip"; exit 1
fi
unzip -o -q "$OUT/built.zip" -d "$OUT/built"
ls -l "$OUT/built" | sed 's/^/   /'
APK=$(find "$OUT/built" -name '*.apk' | head -1)
if [ -z "$APK" ]; then echo '-- FAIL: no apk inside the artifact'; exit 1; fi
GOT=$(sha256sum "$APK" | cut -d' ' -f1)
echo "-- apk: $(stat -c %s "$APK") bytes sha256=$GOT"
if [ "$GOT" != "$WANT" ]; then echo "-- FAIL: this is not the build that was tested ($WANT)"; exit 1; fi
echo "-- MATCH: this is the apk that ran in 52067290344"
base64 -w0 "$APK" | fold -w 200 | sed 's/^/B64APK /'
echo
echo '===== done ====='
