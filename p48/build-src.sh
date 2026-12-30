#!/usr/bin/env bash
# Build an Android source zip that someone else wrote, sign it with this rig's own key, and report.
#
# Nothing here edits the source: it unpacks it, points it at the SDK, runs the project's own Gradle
# task, and if the build fails it prints the compiler's own words. Fixing the source is not this
# script's job, and it never pretends a failed build is anything else.
set -uo pipefail

PKG_LABEL=${APP_LABEL:-src}
WORK=/tmp/srcwork
OUT=/tmp/ci
KS=$OUT/rig.keystore
ZIP_URL="https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/${SRC_ZIP}"

say() { echo; echo "===== $* ====="; }
mkdir -p "$OUT"

# GitHub's raw host answered 503 for this token twice in a row, so the same file
# is also asked for through the API's raw media type, which lives on another
# host. Two tries each, API first; the first one that returns bytes wins.
ci_fetch() { # $1 = file name inside ci/  $2 = where to put it
  local p=$1
  local o=$2
  local i
  for i in 1 2; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:?}" \
        -H 'Accept: application/vnd.github.raw' -o "$o" \
        "https://api.github.com/repos/mostafamandor558-bit/vudzy-updates/contents/ci/${p}?ref=main"; then
      echo "-- fetched $p through the api: $(stat -c %s "$o") bytes"
      return 0
    fi
    echo "-- api try $i for $p returned $?"
    sleep 3
  done
  for i in 1 2; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:?}" -o "$o" \
        "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/${p}"; then
      echo "-- fetched $p through raw: $(stat -c %s "$o") bytes"
      return 0
    fi
    echo "-- raw try $i for $p returned $?"
    sleep 3
  done
  return 1
}


say "0: the toolchain this runner already has"
echo "-- java: $(java -version 2>&1 | head -1)"
echo "-- ANDROID_HOME: [${ANDROID_HOME:-unset}]  SDK_ROOT: [${ANDROID_SDK_ROOT:-unset}]"
ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools 2>/dev/null | tail -3 | sed 's/^/-- build-tools: /'
echo "-- gradle on PATH: [$(command -v gradle || echo none)]"

if [ "${SRC_ZIP%.apk}" != "$SRC_ZIP" ]; then
  say "1: a prebuilt apk, not a source zip"
  if ! ci_fetch "$SRC_ZIP" "$OUT/${PKG_LABEL}.apk"; then
    echo "-- FAIL: ci/$SRC_ZIP could not be downloaded"; exit 1
  fi
  echo "-- $(stat -c %s "$OUT/${PKG_LABEL}.apk") bytes, sha256=$(sha256sum "$OUT/${PKG_LABEL}.apk" | cut -d' ' -f1)"
  echo "-- nothing was built here: the apk that came down is the one that goes on the emulator"
  exit 0
fi

say "1: the source zip"
rm -rf "$WORK"; mkdir -p "$WORK"
if ! ci_fetch "$SRC_ZIP" /tmp/ci/src.zip; then
  echo "-- FAIL: the zip could not be downloaded from ci/$SRC_ZIP (the api and raw both refused)"; exit 1
fi
echo "-- $(stat -c %s /tmp/ci/src.zip) bytes, sha256=$(sha256sum /tmp/ci/src.zip | cut -d' ' -f1)"
unzip -q -o /tmp/ci/src.zip -d "$WORK" || { echo '-- FAIL: the zip would not unpack'; exit 1; }
echo "-- what arrived (two levels):"
find "$WORK" -maxdepth 2 -mindepth 1 | head -40 | sed 's/^/   /'

MARK=$(find "$WORK" -name settings.gradle -o -name settings.gradle.kts -o -name gradlew | head -1)
if [ -z "$MARK" ]; then
  echo '-- FAIL: no settings.gradle and no gradlew anywhere in the zip, so this is not a Gradle project'
  find "$WORK" -maxdepth 3 | head -60 | sed 's/^/   /'
  exit 1
fi
ROOT=$(dirname "$MARK")
echo "-- project root: $ROOT"

printf 'sdk.dir=%s\n' "${ANDROID_HOME:-/usr/local/lib/android/sdk}" > "$ROOT/local.properties"
echo "-- local.properties written: [$(cat "$ROOT/local.properties")]"

say "2: the build"
GRADLE_CMD=""
if [ -f "$ROOT/gradlew" ]; then
  chmod +x "$ROOT/gradlew"; GRADLE_CMD="./gradlew"
  echo "-- using the project's own wrapper"
elif command -v gradle >/dev/null 2>&1; then
  GRADLE_CMD="gradle"; echo "-- the zip has no wrapper, so the runner's gradle is used: $(gradle --version 2>&1 | grep -m1 Gradle)"
else
  echo '-- FAIL: the zip has no gradlew and the runner has no gradle'; exit 1
fi

BUILT=0
for task in assembleDebug assembleRelease; do
  echo "-- trying: $GRADLE_CMD $task"
  ( cd "$ROOT" && $GRADLE_CMD "$task" --no-daemon --stacktrace --console=plain 2>&1 ) | tee "$OUT/build-$task.log" | tail -80
  if [ "${PIPESTATUS[0]}" = 0 ]; then BUILT=1; echo "-- $task succeeded"; break; fi
  echo "-- $task failed; the whole log is in build-$task.log ($(wc -l < "$OUT/build-$task.log") lines)"
done
if [ "$BUILT" = 0 ]; then
  say "3: the build failed - these are the compiler's own last words"
  grep -nE '^e: |error:|FAILURE:|What went wrong|Caused by|> Task .* FAILED|Execution failed' "$OUT/build-assembleDebug.log" 2>/dev/null | head -40
  echo '-- end of the log'
  exit 1
fi

say "3: the apk, and this rig's signature on it"
APK=$(find "$ROOT" -path '*/build/outputs/apk/*' -name '*.apk' | head -1)
[ -z "$APK" ] && { echo '-- FAIL: the build succeeded but no apk is under any build/outputs/apk'; exit 1; }
echo "-- built: $APK ($(stat -c %s "$APK") bytes)"

BT=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
ZA=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
[ -z "$BT" ] && { echo '-- FAIL: apksigner is not on this runner'; exit 1; }
if [ ! -f "$KS" ]; then
  keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias rig \
    -dname "CN=Instinct Rig,O=Instinct,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
    || { echo '-- FAIL: the rig key could not be made'; exit 1; }
  echo '-- a rig key was made for this run (it is not any app release key)'
fi
"$ZA" -p 4 -f "$APK" /tmp/aligned.apk >/dev/null 2>&1
"$BT" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android --out "$OUT/$PKG_LABEL.apk" /tmp/aligned.apk >/dev/null 2>&1 \
  || { echo '-- FAIL: the apk could not be signed'; exit 1; }
echo "-- the certificate on the apk we ship to the rig:"
"$BT" verify --print-certs "$OUT/$PKG_LABEL.apk" 2>&1 | grep -iE 'SHA-256 digest|Signer' | sed 's/^/   /'
echo "-- signed apk: $OUT/$PKG_LABEL.apk ($(stat -c %s "$OUT/$PKG_LABEL.apk") bytes) sha256=$(sha256sum "$OUT/$PKG_LABEL.apk" | cut -d' ' -f1)"
echo "-- package and version the apk declares:"
AAPT_BIN=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1)
if [ -n "$AAPT_BIN" ]; then
  "$AAPT_BIN" dump badging "$OUT/$PKG_LABEL.apk" 2>/dev/null | grep -m2 -E "^package|launchable-activity" | sed 's/^/   /'
else
  echo '   (no aapt on this runner, so the apk was not read back)'
fi
say "4: the sample clips, carried in the artifact so the emulator job does not fetch them itself"
fetch_clip() {
  local local_name=$1; shift
  local cand
  for cand in "$@"; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:-}" \
        -o "/tmp/ci/$local_name" "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/$cand"; then
      echo "-- got ci/$cand as $local_name ($(stat -c %s /tmp/ci/$local_name) bytes)"; return 0
    fi
  done
  echo "-- could not fetch $local_name from ci/ (tried: $*)"; return 1
}
fetch_clip sample-aac.mp4 sample-aac.mp4 sample-aac-7f31c8fc.mp4 || true
fetch_clip sample-ac3.mp4 sample-ac3.mp4 sample-ac3-b0bc6ea3.mp4 || true

echo '===== build done ====='
