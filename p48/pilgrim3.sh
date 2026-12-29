#!/usr/bin/env bash
# Why does vc72 refuse the database that vc46 wrote?
#
# Three questions, each answered on the device rather than guessed at:
#   1. does vc72 open on a clean install with no vc46 data at all?
#   2. what exactly did vc46 write: is alnour.db plaintext SQLite or encrypted, and what does crypto.xml say?
#   3. what does the log say at the moment vc72 tries to open it?
set -uo pipefail

OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=com.alnour.mutamers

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
  if [ "${sz:-0}" -gt 20000 ]; then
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
      return 0
    fi
    sleep 2
  done
  echo "-- dump $lab: FAILED"; return 1
}
texts() { [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  grep -ao 'text="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^text="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'; }

db_header() { # first bytes of the database file, the thing that says plaintext or not
  r "head -c 16 /data/data/$PKG/databases/alnour.db 2>/dev/null | od -An -c | tr -s ' '" | head -2
}
db_sizes() { r "ls -l /data/data/$PKG/databases/ 2>/dev/null" | sed 's/^/   /'; }
prefs() { for f in crypto backup seed; do
  echo "-- shared_prefs/$f.xml:"
  r "cat /data/data/$PKG/shared_prefs/$f.xml 2>/dev/null" | head -12 | sed 's/^/   /'
done; }
launch() {
  r "am force-stop $PKG" >/dev/null 2>&1; sleep 2
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep ${1:-16}
}

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 3
echo "-- resolution: [$(r wm size | tail -1)]"

say "1: the two builds, signed with the rig key (not the release key)"
ci_fetch vc46-2.24-x86_64-unsigned-4dd1288b.apk /tmp/ci/d46-unsigned.apk || { echo '-- FAIL: vc46 did not come down'; exit 1; }
ci_fetch vc72-2.47-x86_64-unsigned-5a8b39ce.apk /tmp/ci/d72-unsigned.apk || { echo '-- FAIL: vc72 did not come down'; exit 1; }
echo "-- vc46 unsigned sha256=$(sha256sum /tmp/ci/d46-unsigned.apk | cut -d' ' -f1)"
echo "-- vc72 unsigned sha256=$(sha256sum /tmp/ci/d72-unsigned.apk | cut -d' ' -f1)"
SDK="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
ZA=$(ls -1 "$SDK"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
BT=$(ls -1 "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
KS=/tmp/ci/rig.keystore
keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias rig \
  -dname "CN=Instinct Rig,O=Instinct,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
  || { echo '-- FAIL: the rig key could not be made'; exit 1; }
for v in 46 72; do
  "$ZA" -p 4 -f "/tmp/ci/d$v-unsigned.apk" "/tmp/ci/dal$v.apk" >/dev/null 2>&1
  "$BT" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android \
    --out "/tmp/ci/d$v-signed.apk" "/tmp/ci/dal$v.apk" >/dev/null 2>&1 \
    || { echo "-- FAIL: vc$v could not be signed"; exit 1; }
  echo "-- vc$v signed sha256=$(sha256sum /tmp/ci/d$v-signed.apk | cut -d' ' -f1)"
done

say "2: vc72 alone, on a clean device, with no vc46 data"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r /tmp/ci/d72-signed.apk 2>&1 | tail -2
r "logcat -c" >/dev/null 2>&1
launch 18
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
dump A1-vc72-fresh >/dev/null 2>&1
echo "-- vc72 on clean data: [$(texts A1-vc72-fresh | cut -c1-500)]"
echo "-- its database header: [$(db_header)]"
echo "-- its database files:"; db_sizes
shot A1-vc72-fresh

say "3: vc46 alone, and exactly what it writes"
adb uninstall "$PKG" >/dev/null 2>&1
adb install -r /tmp/ci/d46-signed.apk 2>&1 | tail -2
r "logcat -c" >/dev/null 2>&1
launch 18
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
dump B1-vc46-home >/dev/null 2>&1
echo "-- vc46 home: [$(texts B1-vc46-home | cut -c1-500)]"
echo "-- its database header: [$(db_header)]"
echo "-- its database files:"; db_sizes
prefs
shot B1-vc46-home

say "4: vc72 over that database"
adb install -r /tmp/ci/d72-signed.apk 2>&1 | tail -2
r "logcat -c" >/dev/null 2>&1
launch 18
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
dump C1-vc72-upgrade >/dev/null 2>&1
echo "-- vc72 after the upgrade: [$(texts C1-vc72-upgrade | cut -c1-600)]"
echo "-- the database header now: [$(db_header)]"
echo "-- the database files now:"; db_sizes
shot C1-vc72-upgrade
echo "-- what the app wrote to the log around the failure:"
r "logcat -d" | grep -aiE 'sqlite|crypto|keystore|alnour|SQLiteException|Database' | tail -30 | sed 's/^/   /'

say "5: what this run saw"
for l in A1-vc72-fresh B1-vc46-home C1-vc72-upgrade; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '===== done ====='
