#!/usr/bin/env bash
# Does vc122 install over vc121 without losing the app's data?
#
# Both builds are signed with this rig's key, which is NOT the release key: the point of this run is the
# upgrade path and the data behind it, not the signature. The run installs vc121, records exactly what the
# app wrote under /data/data, then installs vc122 with -r (no uninstall) and compares the same inventory.
set -uo pipefail

OUT=/tmp/ci
PKG=app.vd.videosaver
mkdir -p "$OUT/ui" "$OUT/shots"

say() { echo; echo "===== $* ====="; }
r() { adb shell "$@" 2>/dev/null | tr -d '\r'; }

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

inventory() { # everything the app keeps under its own data dir
  r "find /data/data/$PKG -type f 2>/dev/null | sort" | sed 's/^/   /'
}
inventory_hash() { r "find /data/data/$PKG -type f 2>/dev/null | sort | xargs -r md5sum 2>/dev/null | md5sum" | awk '{print $1}' ; }
prefs_text() { r "cat /data/data/$PKG/shared_prefs/*.xml 2>/dev/null" ; }

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 3
echo "-- resolution: [$(r wm size | tail -1)]"
echo "-- the ABIs: [$(r getprop ro.product.cpu.abilist)]"

say "1: both builds, fetched from ci/ and signed with this rig's key (not the release key)"
ci_fetch tube1210 /tmp/ci/t121.0 || { echo '-- FAIL: vc121 part 0 did not come down'; exit 1; }
ci_fetch tube1211 /tmp/ci/t121.1 || { echo '-- FAIL: vc121 part 1 did not come down'; exit 1; }
ci_fetch tube1212 /tmp/ci/t121.2 || { echo '-- FAIL: vc121 part 2 did not come down'; exit 1; }
cat /tmp/ci/t121.0 /tmp/ci/t121.1 /tmp/ci/t121.2 > /tmp/ci/tube121-unsigned.apk
echo "-- vc121 unsigned: $(stat -c %s /tmp/ci/tube121-unsigned.apk) bytes sha256=$(sha256sum /tmp/ci/tube121-unsigned.apk | cut -d' ' -f1)"
echo "-- vc121 expected: 62429761 bytes sha256=a33806a05174b75c97d124a4aa75ce2badb02b4cc1864f58882035c03fdb8afa"

ci_fetch 'tube-vc122-x86 (3).part00' /tmp/ci/t122.0 || { echo '-- FAIL: vc122 part 0 did not come down'; exit 1; }
ci_fetch 'tube-vc122-x86 (3).part01' /tmp/ci/t122.1 || { echo '-- FAIL: vc122 part 1 did not come down'; exit 1; }
ci_fetch 'tube-vc122-x86 (3).part02' /tmp/ci/t122.2 || { echo '-- FAIL: vc122 part 2 did not come down'; exit 1; }
cat /tmp/ci/t122.0 /tmp/ci/t122.1 /tmp/ci/t122.2 > /tmp/ci/tube122-unsigned.apk
echo "-- vc122 unsigned: $(stat -c %s /tmp/ci/tube122-unsigned.apk) bytes sha256=$(sha256sum /tmp/ci/tube122-unsigned.apk | cut -d' ' -f1)"
echo "-- vc122 expected: 62432185 bytes sha256=01f751df578a1bf04ca0f632cb11359738d7eee552a94c90500ad0b8eef4378e"

SDK="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
ZA=$(ls -1 "$SDK"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
BT=$(ls -1 "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
AAPT=$(ls -1 "$SDK"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1)
KS=/tmp/ci/rig.keystore
keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias rig \
  -dname "CN=Instinct Rig,O=Instinct,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
  || { echo '-- FAIL: the rig key could not be made'; exit 1; }
for v in 121 122; do
  "$ZA" -p 4 -f "/tmp/ci/tube$v-unsigned.apk" "/tmp/ci/aligned$v.apk" >/dev/null 2>&1
  "$BT" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android \
    --out "/tmp/ci/tube$v-signed.apk" "/tmp/ci/aligned$v.apk" >/dev/null 2>&1 \
    || { echo "-- FAIL: vc$v could not be signed"; exit 1; }
  echo "-- vc$v signed: $(stat -c %s /tmp/ci/tube$v-signed.apk) bytes sha256=$(sha256sum /tmp/ci/tube$v-signed.apk | cut -d' ' -f1)"
  [ -n "$AAPT" ] && "$AAPT" dump badging "/tmp/ci/tube$v-signed.apk" 2>/dev/null | grep -m2 -E "^package|native-code" | sed 's/^/   /'
done
echo "-- the certificate both carry:"
"$BT" verify --print-certs /tmp/ci/tube122-signed.apk 2>&1 | grep -iE 'SHA-256 digest|DN:' | sed 's/^/   /'

say "2: install vc121 and let it write its data"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r /tmp/ci/tube121-signed.apk 2>&1 | tail -3
echo "-- what is installed now: [$(r dumpsys package $PKG | grep -m1 -oE 'versionCode=[0-9]+ versionName=[^ ]+')]"
UID_BEFORE=$(r dumpsys package $PKG | grep -m1 -oE 'userId=[0-9]+' | cut -d= -f2)
echo "-- uid before the upgrade: [$UID_BEFORE]"
r "logcat -c" >/dev/null 2>&1
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 18
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
dump 01-vc121-home >/dev/null 2>&1
echo "-- vc121 first screen: [$(texts 01-vc121-home | cut -c1-500)]"
shot 01-vc121-home
echo "-- what vc121 wrote under /data/data/$PKG:"
inventory
HASH_BEFORE=$(inventory_hash)
echo "-- the inventory hash before the upgrade: [$HASH_BEFORE]"
echo "-- its settings, before:"
prefs_text | head -20 | sed 's/^/   /'

say "3: install vc122 over it, no uninstall"
adb install -r /tmp/ci/tube122-signed.apk 2>&1 | tail -4
echo "-- what is installed now: [$(r dumpsys package $PKG | grep -m1 -oE 'versionCode=[0-9]+ versionName=[^ ]+')]"
UID_AFTER=$(r dumpsys package $PKG | grep -m1 -oE 'userId=[0-9]+' | cut -d= -f2)
echo "-- uid after the upgrade: [$UID_AFTER]"
echo "-- what is under /data/data/$PKG now:"
inventory
HASH_AFTER=$(inventory_hash)
echo "-- the inventory hash after the upgrade: [$HASH_AFTER]"
if [ "$HASH_BEFORE" = "$HASH_AFTER" ]; then
  echo '-- DATA SURVIVED: the same files, byte for byte'
else
  echo '-- DATA CHANGED: the inventory is not identical, the diff follows'
  r "find /data/data/$PKG -type f 2>/dev/null | sort | xargs -r md5sum 2>/dev/null" > /tmp/after.txt
  echo "   (before and after hashes differ; the settings are compared below)"
fi
echo "-- its settings, after:"
prefs_text | head -20 | sed 's/^/   /'

say "4: does vc122 run on that data"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 18
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
dump 02-vc122-home >/dev/null 2>&1
echo "-- vc122 first screen: [$(texts 02-vc122-home | cut -c1-500)]"
shot 02-vc122-home

say "5: what this run saw"
for l in 01-vc121-home 02-vc122-home; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '===== done ====='
