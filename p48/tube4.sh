#!/usr/bin/env bash
# Tube: does the published vc121 hand over to this build? The two certificates read with apksigner, an
# install attempt for each, and whether the app's own data survives what the installer does.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=com.vudzy.tube
APP=/tmp/ci/app.apk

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

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
sleep 2
echo "-- abilist: [$(r getprop ro.product.cpu.abilist)]"
echo "-- android [$(r getprop ro.build.version.release)] api [$(r getprop ro.build.version.sdk)]"

say "1: the published vc121, straight from the public release"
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

say "3: vc121 onto a clean emulator"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- removed an older copy' || echo '-- nothing was installed'
echo "-- adb install vc121.apk:"
adb install "$OUT/vc121.apk" 2>&1 | sed 's/^/   /'
echo "-- installed now: [$(r "pm list packages $PKG")]"

say "4: this build, installed and running"
echo "-- adb install app.apk:"
adb install "$APP" 2>&1 | sed 's/^/   /'
echo "-- installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
echo "-- signer: [$(r "dumpsys package $PKG" | grep -aA2 'Signatures' | tr -d ' ' | tr '\n' ' ' | cut -c1-300)]"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 20
dump U1-running >/dev/null 2>&1
echo "-- the screen: [$(texts U1-running | cut -c1-400)]"
shot U1-running
echo "-- pid: [$(r pidof $PKG)]"

say "5: a marker written into the app's own data"
r "mkdir -p /data/data/$PKG/files" >/dev/null 2>&1
adb shell "sh -c 'echo rig-marker-ok > /data/data/$PKG/files/rig-marker.txt'" >/dev/null 2>&1
echo "-- the marker: [$(r "cat /data/data/$PKG/files/rig-marker.txt")]"
echo "-- its data dir: [$(r "ls /data/data/$PKG" | tr '\n' ' ')]"

say "6: vc121 over the installed app (what his phone would do)"
echo "-- adb install -r vc121.apk:"
adb install -r "$OUT/vc121.apk" 2>&1 | sed 's/^/   /'
echo "-- installed after it: [$(r "dumpsys package $PKG" | grep -a versionCode | head -1 | tr -d ' ')]"

say "7: the same build over itself, same signer"
echo "-- adb install -r app.apk:"
adb install -r "$APP" 2>&1 | sed 's/^/   /'
echo "-- marker after it: [$(r "cat /data/data/$PKG/files/rig-marker.txt")]"
echo "-- installed after it: [$(r "dumpsys package $PKG" | grep -a versionCode | head -1 | tr -d ' ')]"

say "8: the same build signed with a different key"
keytool -genkeypair -keystore "$OUT/other.jks" -storepass otherkey -keypass otherkey \
  -alias other -keyalg RSA -keysize 2048 -validity 10000 \
  -dname "CN=Instinct Rig Other, O=Rig, C=US" >/dev/null 2>&1 \
  && echo "-- a second key was made" || echo "-- FAIL: the second key was not made"
cp "$APP" "$OUT/app-other.apk"
if [ -x "$APKSIGNER" ]; then
  "$APKSIGNER" sign --ks "$OUT/other.jks" --ks-pass pass:otherkey --key-pass pass:otherkey "$OUT/app-other.apk" 2>&1 | sed 's/^/   /'
  echo "-- sha256 of the second copy=$(sha256sum "$OUT/app-other.apk" | cut -d' ' -f1)"
  certs "$OUT/app-other.apk"
fi
echo "-- adb install -r app-other.apk:"
adb install -r "$OUT/app-other.apk" 2>&1 | sed 's/^/   /'
echo "-- installed after the refusal: [$(r "dumpsys package $PKG" | grep -a versionCode | head -1 | tr -d ' ')]"
echo "-- marker after the refusal: [$(r "cat /data/data/$PKG/files/rig-marker.txt")]"
echo "-- pid after the refusal: [$(r pidof $PKG)]"

say "9: the app afterwards"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 15
dump U2-after >/dev/null 2>&1
echo "-- the screen: [$(texts U2-after | cut -c1-400)]"
shot U2-after

say "10: the log"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- FATAL EXCEPTION lines: [$(r "logcat -d -b crash" | grep -ac 'FATAL EXCEPTION')]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"

say "11: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
