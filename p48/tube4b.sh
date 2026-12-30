#!/usr/bin/env bash
# Tube: does vc121 hand over to this build? The published vc121 (arm64, as shipped) and its certificate,
# the same vc121 rebuilt for x86_64 and signed with this rig's key, this run's vc122 installed over it,
# and what the installer does to the app's data.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.videosaver
APP=/tmp/ci/app.apk
V121X=/tmp/ci/vc121x.apk

say() { echo; echo "===== $* ====="; }
r() { adb shell "$@" 2>/dev/null | tr -d '\r'; }
shot() {
  local lab=$1 f="$OUT/shots/$1.png" sz
  adb exec-out screencap -p > "$f" 2>/dev/null
  sz=$(stat -c %s "$f" 2>/dev/null || echo 0)
  if [ "${sz:-0}" -gt 15000 ]; then
    echo "-- shot $lab: $sz bytes"
    echo "-- B64 $lab begin $sz bytes"; base64 -w 0 "$f" | fold -w 200 | sed "s/^/B64 $lab /"; echo; echo "-- B64 $lab end"
  else
    echo "-- shot $lab: NOT MEASURED, screencap wrote $sz bytes"
  fi
}
dump() {
  local lab=$1 i
  for i in 1 2 3; do
    adb shell uiautomator dump /sdcard/d.xml >/dev/null 2>&1
    adb pull /sdcard/d.xml "$OUT/ui/$lab.xml" >/dev/null 2>&1
    if [ -s "$OUT/ui/$lab.xml" ] && grep -qa '<node' "$OUT/ui/$lab.xml"; then return 0; fi
    sleep 2
  done
  echo "-- dump $lab: FAILED"; return 1
}
texts() {
  [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  grep -ao 'text="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^text="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'
}
BT=$(ls -d ${ANDROID_HOME:-/usr/local/lib/android/sdk}/build-tools/* 2>/dev/null | sort -V | tail -1)
APKSIGNER="$BT/apksigner"
AAPT="$BT/aapt"
echo "-- build-tools: $BT"
certs() {
  echo "-- apksigner --print-certs $1"
  if [ -x "$APKSIGNER" ]; then "$APKSIGNER" verify --print-certs "$1" 2>&1 | sed 's/^/   /'
  else echo "   NOT MEASURED: apksigner missing at $APKSIGNER"; fi
}
badging() {
  echo "-- aapt badging $1"
  if [ -x "$AAPT" ]; then "$AAPT" dump badging "$1" 2>/dev/null | grep -aE "^package:|sdkVersion|targetSdkVersion|native-code" | sed 's/^/   /'
  else echo "   NOT MEASURED: aapt missing at $AAPT"; fi
}
ci_fetch() {
  local p=$1 o=$2 i
  for i in 1 2; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:?}" \
        -H 'Accept: application/vnd.github.raw' -o "$o" \
        "https://api.github.com/repos/mostafamandor558-bit/vudzy-updates/contents/ci/${p}?ref=main"; then
      echo "-- fetched $p through the api: $(stat -c %s "$o") bytes"; return 0
    fi
    echo "-- api try $i for $p returned $?"; sleep 3
  done
  for i in 1 2; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:?}" -o "$o" \
        "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/${p}"; then
      echo "-- fetched $p through raw: $(stat -c %s "$o") bytes"; return 0
    fi
    echo "-- raw try $i for $p returned $?"; sleep 3
  done
  return 1
}

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
sleep 2
echo "-- abilist: [$(r getprop ro.product.cpu.abilist)]"
echo "-- android [$(r getprop ro.build.version.release)] api [$(r getprop ro.build.version.sdk)]"

say "1: the published vc121, exactly as it ships (arm64)"
curl -fsSL --proto '=https' -o "$OUT/vc121.apk" \
  "https://github.com/mostafamandor558-bit/vudzy-artifacts/releases/download/tube-vc121/VudzyTube-5.12.22-vc121-arm64-signed.apk" \
  && echo "-- downloaded $(stat -c %s "$OUT/vc121.apk") bytes" || echo "-- FAIL: the vc121 download did not come"
echo "-- sha256=$(sha256sum "$OUT/vc121.apk" 2>/dev/null | cut -d' ' -f1)"
certs "$OUT/vc121.apk"
badging "$OUT/vc121.apk"

say "2: the build this run put on the emulator"
echo "-- $APP: $(stat -c %s "$APP" 2>/dev/null) bytes"
echo "-- sha256=$(sha256sum "$APP" 2>/dev/null | cut -d' ' -f1)"
certs "$APP"
badging "$APP"

say "3: the same vc121 source, rebuilt for x86_64, signed with this rig's key"
# part01 was committed with a space and parentheses in its name (github renamed the collision),
# so each part is tried under both names before it counts as missing.
for p in 00 01 02 03; do
  if ! ci_fetch "tube121x.part$p" "$OUT/t121.part$p"; then
    if ci_fetch "tube121x%20(2).part$p" "$OUT/t121.part$p"; then
      echo "-- part $p came down under the renamed copy"
    else
      echo "-- FAIL: part $p did not come down under either name"; exit 1
    fi
  fi
done
cat "$OUT"/t121.part00 "$OUT"/t121.part01 "$OUT"/t121.part02 "$OUT"/t121.part03 > "$V121X"
echo "-- assembled: $(stat -c %s "$V121X") bytes"
echo "-- sha256=$(sha256sum "$V121X" | cut -d' ' -f1)"
keytool -genkeypair -keystore "$OUT/rig.jks" -storepass rigkey -keypass rigkey \
  -alias rig -keyalg RSA -keysize 2048 -validity 10000 \
  -dname "CN=Instinct Rig, O=Rig, C=US" >/dev/null 2>&1 \
  && echo "-- the rig key was made" || echo "-- FAIL: the rig key was not made"
if [ -x "$APKSIGNER" ]; then
  "$APKSIGNER" sign --ks "$OUT/rig.jks" --ks-pass pass:rigkey --key-pass pass:rigkey "$V121X" 2>&1 | sed 's/^/   /'
  echo "-- sha256 after signing=$(sha256sum "$V121X" | cut -d' ' -f1)"
  certs "$V121X"
fi
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- removed an older copy' || echo '-- nothing was installed'
echo "-- adb install vc121 x86_64:"
adb install "$V121X" 2>&1 | sed 's/^/   /'
echo "-- installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 25
dump V1-vc121 >/dev/null 2>&1
echo "-- vc121 first screen: [$(texts V1-vc121 | cut -c1-400)]"
shot V1-vc121
echo "-- pid: [$(r pidof $PKG)]"

say "4: a marker written into vc121's own data"
r "mkdir -p /data/data/$PKG/files" >/dev/null 2>&1
adb shell "sh -c 'echo rig-marker-ok > /data/data/$PKG/files/rig-marker.txt'" >/dev/null 2>&1
echo "-- the marker: [$(r "cat /data/data/$PKG/files/rig-marker.txt")]"
echo "-- its data dir: [$(r "ls /data/data/$PKG" | tr '\n' ' ')]"

say "5: this run's vc122 over the installed vc121"
echo "-- adb install -r app.apk:"
adb install -r "$APP" 2>&1 | sed 's/^/   /'
echo "-- installed after it: [$(r "dumpsys package $PKG" | grep -a versionCode | head -1 | tr -d ' ')]"
echo "-- marker after it: [$(r "cat /data/data/$PKG/files/rig-marker.txt")]"
echo "-- pid after it: [$(r pidof $PKG)]"

say "6: the same build over itself (control: same signer)"
echo "-- adb install -r app.apk again:"
adb install -r "$APP" 2>&1 | sed 's/^/   /'
echo "-- marker after it: [$(r "cat /data/data/$PKG/files/rig-marker.txt")]"
echo "-- installed after it: [$(r "dumpsys package $PKG" | grep -a versionCode | head -1 | tr -d ' ')]"

say "7: the published arm64 vc121 on this emulator"
echo "-- adb install vc121.apk (arm64):"
adb install "$OUT/vc121.apk" 2>&1 | sed 's/^/   /'
echo "-- installed after it: [$(r "dumpsys package $PKG" | grep -a versionCode | head -1 | tr -d ' ')]"

say "8: the app afterwards"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 15
dump V2-after >/dev/null 2>&1
echo "-- the screen: [$(texts V2-after | cut -c1-400)]"
shot V2-after

say "9: the log"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- FATAL EXCEPTION lines: [$(r "logcat -d -b crash" | grep -ac 'FATAL EXCEPTION')]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- installer lines:"
r "logcat -d" | grep -aiE 'PackageManager|PackageInstaller' | grep -aiE 'vc121|app.vd.videosaver|INSTALL_' | tail -20 | sed 's/^/   /'

say "10: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
