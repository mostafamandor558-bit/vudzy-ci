#!/usr/bin/env bash
# Can the published Tube build even install on this emulator?
#
# The published Tube vc121 is an arm64-v8a APK; the review AVD is an x86_64 image. Before planning a walk
# around it, this asks the device two things: what ABIs it advertises, and what the installer says when
# handed the real published file, downloaded from the public release exactly as a user would get it.
set -uo pipefail

OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"

say() { echo; echo "===== $* ====="; }
r() { adb shell "$@" 2>/dev/null | tr -d '\r'; }

shot() {
  local lab=$1 f="$OUT/shots/$1.png" sz
  adb exec-out screencap -p > "$f" 2>/dev/null
  sz=$(stat -c %s "$f" 2>/dev/null || echo 0)
  if [ "${sz:-0}" -gt 40000 ]; then
    echo "-- shot $lab: $sz bytes"
    echo "-- B64 $lab begin $sz bytes"; base64 -w 0 "$f" | fold -w 200 | sed "s/^/B64 $lab /"; echo; echo "-- B64 $lab end"
  else
    echo "-- shot $lab: NOT MEASURED, screencap wrote $sz bytes"
  fi
}
dump() {
  local lab=$1
  local i
  for i in 1 2 3; do
    adb shell uiautomator dump /sdcard/d.xml >/dev/null 2>&1
    adb pull /sdcard/d.xml "$OUT/ui/$lab.xml" >/dev/null 2>&1
    if [ -s "$OUT/ui/$lab.xml" ] && grep -qa '<node' "$OUT/ui/$lab.xml"; then
      echo "-- dump $lab: $(grep -ao '<node' "$OUT/ui/$lab.xml" | wc -l) nodes"; return 0
    fi
    sleep 2
  done
  echo "-- dump $lab: FAILED"; return 1
}
texts() { [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  grep -ao 'text="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^text="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'; }

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 3
echo "-- resolution: [$(r wm size | tail -1)]"
echo "-- the ABIs this device advertises: [$(r getprop ro.product.cpu.abilist)]"
echo "-- the ABI list, 32-bit: [$(r getprop ro.product.cpu.abilist32)]"
echo "-- the ABI list, 64-bit: [$(r getprop ro.product.cpu.abilist64)]"
echo "-- the build: [$(r getprop ro.build.version.sdk)] / [$(r getprop ro.product.cpu.abi)]"
echo "-- any ARM translation on the image: [$(r 'ls /system/lib64/arm64 /system/lib/arm 2>/dev/null' | tr '\n' ' ')]"

say "1: the published Tube apk, exactly as a user gets it"
PUB=https://github.com/mostafamandor558-bit/vudzy-artifacts/releases/download/tube-vc121/VudzyTube-5.12.22-vc121-arm64-signed.apk
APK=/tmp/ci/tube-published.apk
code=$(curl -sL -o "$APK" -w '%{http_code}' "$PUB")
echo "-- fetched: http $code, $(stat -c %s "$APK" 2>/dev/null || echo 0) bytes sha256=$(sha256sum "$APK" 2>/dev/null | cut -d' ' -f1)"
echo "-- expected sha256: 8f3d32cc96e5ef9b713fd8ecaab978573653b7a3165fe1dbb56980f9a70670c8"
SDK="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
AAPT=$(ls -1 "$SDK"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1)
BT=$(ls -1 "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
echo "-- what it declares:"
[ -n "$AAPT" ] && "$AAPT" dump badging "$APK" 2>/dev/null | grep -m4 -E "^package|launchable-activity|native-code" | sed 's/^/   /'
echo "-- the certificate it is signed with:"
"$BT" verify --print-certs "$APK" 2>&1 | grep -iE 'SHA-256 digest|DN:' | sed 's/^/   /'

say "2: install it, unmodified"
adb uninstall app.vd.videosaver >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r "$APK" 2>&1 | tail -4
echo "-- the package now: [$(r dumpsys package app.vd.videosaver | grep -m1 -oE 'versionCode=[0-9]+ versionName=[^ ]+')]"
echo "-- is it listed as installed: [$(r pm list packages app.vd.videosaver)]"

say "3: does it launch"
if [ -n "$(r pm list packages app.vd.videosaver)" ]; then
  adb shell monkey -p app.vd.videosaver -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep 12
  echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  dump 01-home >/dev/null 2>&1
  echo "-- the first screen: [$(texts 01-home | cut -c1-400)]"
  shot 01-home
else
  echo '-- NOT MEASURED: it is not installed, so there is nothing to launch'
fi

say "4: what this run saw"
for l in 01-home; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '===== done ====='
