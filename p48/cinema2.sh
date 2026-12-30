#!/usr/bin/env bash
# vudzy-cinema 1.0.0 (build 5c6045bf), third pass. The bottom bar carries a content-desc on every icon,
# so each tab is tapped by its own name. The app is brought back whenever the foreground is not the app:
# a BACK at the root closes the activity while the process stays alive, so pidof is not the test.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.cinema
TABY=1806
TX_HOME=134
TX_SEARCH=403
TX_LIST=669
TX_SET=940
FIELD_Y=270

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
  { grep -ao 'text="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^text="//; s/"$//'
    grep -ao 'content-desc="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^content-desc="//; s/"$//'; } \
    | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'
}
tap_text() {
  local lab=$1 pat=$2 xml="$OUT/ui/$1.xml" xy
  [ -s "$xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$xml" "$pat" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
pat = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    for attr in ('text', 'content-desc'):
        tx = re.search(r'\b%s="([^"]*)"' % attr, t)
        if not tx or not tx.group(1) or not re.search(pat, tx.group(1)): continue
        b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
        if not b: continue
        x1, y1, x2, y2 = (int(v) for v in b.groups())
        print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no node matching /$pat/ on $lab"; return 1; }
  echo "-- tap /$pat/ at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}
tap_edit() {
  local lab=$1 xml="$OUT/ui/$1.xml" xy
  [ -s "$xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    c = re.search(r'\bclass="([^"]*)"', t)
    if not c or 'EditText' not in c.group(1): continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no EditText on $lab"; return 1; }
  echo "-- tap the text field at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}
back() {
  echo "-- back"
  adb shell input keyevent 4 >/dev/null 2>&1
  sleep 3
  echo "-- the foreground after back: [$(fg)]"
}
alive() { r "pidof $PKG" | tr -d ' '; }
fg() { r "dumpsys activity activities" | grep -m1 'mResumedActivity' | sed 's/.*u0 //; s/ .*//'; }
dismiss() {
  dump _dlg >/dev/null 2>&1
  if texts _dlg | grep -qaE "keeps stopping|isn't responding|Not responding"; then
    echo "-- a system dialog is in the way: [$(texts _dlg | cut -c1-120)]"
    tap_text _dlg 'Close app|إغلاق|OK' >/dev/null 2>&1 || adb shell input keyevent 4 >/dev/null 2>&1
    sleep 3
  fi
}
watch() {
  local lab=$1
  [ -z "$(alive)" ] && echo "-- the app is NOT running after $lab"
  if [ -s "$OUT/ui/$lab.xml" ] && texts "$lab" | grep -qa "isn't responding\|keeps stopping"; then
    echo "-- a system dialog is up on $lab: [$(texts "$lab" | cut -c1-160)]"
  fi
}
launch() {
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep ${1:-18}
}
ensure() {
  local f
  f=$(fg)
  case "$f" in
    "$PKG"/*) : ;;
    *) echo "-- the foreground was [$f], not the app; opening it again"
       dismiss
       launch 18 ;;
  esac
}
tap_tab() { # $1 = name, $2 = regex for the bottom bar, $3 = fallback x
  local lab="TAB-$1" xy
  dump "$lab" >/dev/null 2>&1
  xy=$(python3 - "$OUT/ui/$lab.xml" "$2" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
pat = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 < 1650: continue
    for attr in ('content-desc', 'text'):
        v = re.search(r'\b%s="([^"]*)"' % attr, t)
        if v and v.group(1) and re.search(pat, v.group(1)):
            print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  if [ -n "$xy" ]; then
    echo "-- tab $1 tapped at $xy by its own name"
    adb shell input tap $xy >/dev/null 2>&1
  else
    echo "-- tab $1: no content-desc in the bottom bar; tapping x=$3 y=$TABY"
    adb shell input tap "$3" "$TABY" >/dev/null 2>&1
  fi
  sleep 5
}
bar() { # what the bottom bar calls itself
  dump BAR >/dev/null 2>&1
  echo "-- the bottom bar's own words: [$(grep -ao 'content-desc="[^"]*"' "$OUT/ui/BAR.xml" 2>/dev/null | sed 's/^content-desc="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|')]"
}

#!/usr/bin/env bash
# vudzy cinema 1.0.1 (vc2): the in-app updater. The settings row must be there with its version line,
# both languages must read right, BACK from settings must land on Home, and a first launch with no
# published manifest must not crash or hang.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.cinema

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 3

say "1: the build"
echo "-- /tmp/ci/app.apk: $(stat -c %s /tmp/ci/app.apk 2>/dev/null) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)" != "4f80635209fdfe8d27c9a0ce4e5589b05469e892b3ddcd8f1960d4b3001189bc" ]; then
  echo "-- FAIL: the apk that came down is not the vc2 the parent sent (4f806352...89bc)"; exit 1
fi
# an apk that came down unsigned cannot install: it is signed here with a throwaway rig key.
# the sha256 the parent sent is checked BEFORE this, so the build under test is still the one he named.
BT=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
ZA=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
if [ -z "$BT" ]; then echo "-- FAIL: apksigner is not on this runner"; exit 1; fi
if "$BT" verify /tmp/ci/app.apk >/dev/null 2>&1; then
  echo "-- the apk already carries a signature; nothing to add"
else
  keytool -genkeypair -keystore /tmp/ci/rig.jks -storepass android -keypass android -alias rig \
    -dname "CN=Instinct Rig,O=Instinct,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
    || { echo "-- FAIL: the rig key could not be made"; exit 1; }
  if [ -n "$ZA" ]; then "$ZA" -p 4 -f /tmp/ci/app.apk /tmp/ci/aligned.apk >/dev/null 2>&1 && mv /tmp/ci/aligned.apk /tmp/ci/app.apk; fi
  "$BT" sign --ks /tmp/ci/rig.jks --ks-pass pass:android --key-pass pass:android --out /tmp/ci/signed.apk /tmp/ci/app.apk >/dev/null 2>&1 \
    || { echo "-- FAIL: the apk could not be signed for the rig"; exit 1; }
  mv /tmp/ci/signed.apk /tmp/ci/app.apk
  echo "-- signed with a throwaway rig key (this run only)"
fi
"$BT" verify --print-certs /tmp/ci/app.apk 2>&1 | grep -iE 'SHA-256 digest' | head -1 | sed 's/^/   /'
echo "-- on the emulator: $(stat -c %s /tmp/ci/app.apk) bytes sha256=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)"

adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- the older copy was removed' || echo '-- nothing was installed before'
adb install /tmp/ci/app.apk 2>&1 | tail -2 | sed 's/^/   /'
echo "-- installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
if ! r "dumpsys package $PKG" | grep -aq versionCode; then
  echo "-- FAIL: $PKG is not installed, so nothing below would mean anything"; exit 1
fi
r "logcat -c" >/dev/null 2>&1

say "2: a first launch with no manifest published"
launch 35
dump C1-home >/dev/null 2>&1
echo "-- the home screen: [$(texts C1-home | cut -c1-700)]"
echo "-- the process: [$(alive)]  foreground: [$(fg)]"
shot C1-home
sleep 10
echo "-- ten seconds in, still alive: [$(alive)]  foreground: [$(fg)]"
dump C1b-home >/dev/null 2>&1
echo "-- ten seconds in: [$(texts C1b-home | cut -c1-500)]"

say "3: the settings, and the update row"
ensure
tap_text C1b-home 'الإعدادات|الاعدادات|Settings|إعدادات' >/dev/null 2>&1 || tap_tab Settings 'Settings|الإعدادات|إعدادات' 940 >/dev/null 2>&1
sleep 5
dump C2-settings >/dev/null 2>&1
echo "-- the settings list: [$(texts C2-settings | cut -c1-900)]"
shot C2-settings
echo "-- the update row and its version line: [$(texts C2-settings | grep -oE '[^|]*(تحديث|Update|نسخة|version|v[0-9]+\.[0-9]+)[^|]*' | head -6 | tr '\n' ' ')]"
echo "-- any new badge: [$(texts C2-settings | grep -oE 'جديد|NEW|New' | head -3 | tr '\n' ' ')]"

say "4: the language, both ways"
tap_text C2-settings '^EN$|English|الإنجليزية' >/dev/null 2>&1 && { sleep 5; dump C3-en >/dev/null 2>&1; echo "-- English: [$(texts C3-en | cut -c1-800)]"; echo "-- arabic-indic digits left: [$(texts C3-en | grep -oE '[٠-٩]' | tr -d '\n')]"; shot C3-en; }
tap_text C3-en '^ع$|عربي|Arabic' >/dev/null 2>&1 && { sleep 5; dump C4-ar >/dev/null 2>&1; echo "-- Arabic: [$(texts C4-ar | cut -c1-800)]"; echo "-- arabic-indic digits: [$(texts C4-ar | grep -oE '[٠-٩][٠-٩٬.]*' | head -6 | tr '\n' ' ')]"; shot C4-ar; }

say "5: BACK from settings"
ensure
back 2 >/dev/null 2>&1
sleep 4
dump C5-after-back >/dev/null 2>&1
echo "-- after BACK: [$(texts C5-after-back | cut -c1-600)]"
echo "-- alive: [$(alive)]  foreground: [$(fg)]"
shot C5-after-back
echo "-- is this the Home screen: [$(texts C5-after-back | grep -oE 'الرئيسية|Home|0 watched|اتفرجت' | head -3 | tr '\n' ' ')]"

say "6: the log"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
r "logcat -d -b crash" | tail -40 | sed 's/^/   /'
echo "-- anything the updater said:"
r "logcat -d" | grep -aiE 'update|manifest|version' | tail -12 | sed 's/^/   /'

say "7: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
