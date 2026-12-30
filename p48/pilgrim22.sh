#!/usr/bin/env bash
# vc83 demo crashed on launch: this run only collects the crash reason and the state it left behind.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=com.alnour.mutamers
say() { echo; echo "===== $* ====="; }
r() { adb shell "$@" 2>/dev/null | tr -d '\r'; }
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
shot() { local f="$OUT/shots/$1.png" sz; adb exec-out screencap -p > "$f" 2>/dev/null
  sz=$(stat -c %s "$f" 2>/dev/null || echo 0)
  if [ "${sz:-0}" -gt 15000 ]; then echo "-- shot $1: $sz bytes"; echo "-- B64 $1 begin $sz bytes"; base64 -w 0 "$f" | fold -w 200 | sed "s/^/B64 $1 /"; echo; echo "-- B64 $1 end"; else echo "-- shot $1: NOT MEASURED, $sz bytes"; fi; }
dump() { local lab=$1 i; for i in 1 2 3; do adb shell uiautomator dump /sdcard/d.xml >/dev/null 2>&1
    adb pull /sdcard/d.xml "$OUT/ui/$lab.xml" >/dev/null 2>&1
    if [ -s "$OUT/ui/$lab.xml" ] && grep -qa '<node' "$OUT/ui/$lab.xml"; then return 0; fi; sleep 2; done
  echo "-- dump $lab: FAILED"; return 1; }
texts() { [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  grep -ao 'text="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^text="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'; }

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1; r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 3
echo "-- resolution: [$(r wm size | tail -1)]"

say "1: the builds"
ci_fetch vc46-2.24-x86_64-unsigned-4dd1288b.apk /tmp/ci/m46-unsigned.apk || { echo '-- FAIL: vc46 did not come down'; exit 1; }
ci_fetch alnour-mutamers-v2.58-vc83-x86_64-demo-fb95d9f1.apk /tmp/ci/m83-unsigned.apk || { echo '-- FAIL: vc83 did not come down'; exit 1; }
echo "-- vc46 sha256=$(sha256sum /tmp/ci/m46-unsigned.apk | cut -d' ' -f1)"
echo "-- vc83-demo sha256=$(sha256sum /tmp/ci/m83-unsigned.apk | cut -d' ' -f1)"
SDK="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
ZA=$(ls -1 "$SDK"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
BT=$(ls -1 "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
KS=/tmp/ci/rig.keystore
keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias rig \
  -dname "CN=Instinct Rig,O=Instinct,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
  || { echo '-- FAIL: the rig key could not be made'; exit 1; }
for v in 46 83; do
  "$ZA" -p 4 -f "/tmp/ci/m$v-unsigned.apk" "/tmp/ci/mal$v.apk" >/dev/null 2>&1
  "$BT" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android \
    --out "/tmp/ci/m$v-signed.apk" "/tmp/ci/mal$v.apk" >/dev/null 2>&1 \
    || { echo "-- FAIL: vc$v could not be signed"; exit 1; }
  echo "-- vc$v signed sha256=$(sha256sum /tmp/ci/m$v-signed.apk | cut -d' ' -f1)"
done
echo "-- the rig certificate:"
"$BT" verify --print-certs /tmp/ci/m83-signed.apk 2>/dev/null | grep -ai 'SHA-256' | head -2

say "2: a full wipe, vc46 once, then the vc83 demo"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r /tmp/ci/m46-signed.apk 2>&1 | tail -2
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 16
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
adb install -r /tmp/ci/m83-signed.apk 2>&1 | tail -2
r "logcat -c" >/dev/null 2>&1
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 25
dump C1-screen >/dev/null 2>&1
echo "-- what is on screen 25 s after launch: [$(texts C1-screen | cut -c1-400)]"
shot C1-screen

say "3: the crash buffer"
echo "-- logcat -b crash:"
r "logcat -d -b crash" | tail -80 | sed 's/^/   /'
echo "-- AndroidRuntime and alnour lines:"
r "logcat -d -v brief" | grep -aE 'AndroidRuntime|FATAL|alnour' | tail -60 | sed 's/^/   /'

say "4: what it left on disk"
echo "-- the data directory:"; r "du -a /data/data/$PKG 2>/dev/null | sort -k2 | head -30" | sed 's/^/   /'
echo "-- the database files:"; r "ls -l /data/data/$PKG/databases/ 2>/dev/null" | sed 's/^/   /'
echo "-- the automatic backups:"; r "ls -l /data/data/$PKG/files/autobackup/ 2>/dev/null" | sed 's/^/   /'

say "5: a second launch, to see whether it crashes the same way"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
r "logcat -c" >/dev/null 2>&1
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 20
dump C2-screen >/dev/null 2>&1
echo "-- what is on screen on the second launch: [$(texts C2-screen | cut -c1-400)]"
shot C2-screen
echo "-- the crash buffer on the second launch:"
r "logcat -d -b crash" | tail -60 | sed 's/^/   /'

say "6: what this run saw"
for l in C1-screen C2-screen; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- every fatal line: [$(r "logcat -d -v brief" | grep -a 'FATAL EXCEPTION' | head -3 | tr '\n' ' ')]"
say "done"
