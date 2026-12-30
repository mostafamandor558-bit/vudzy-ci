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
# vudzy cinema 1.0.1 (vc2) - the parts lists the user complained about. Four searches, each opened,
# the parts read off the screen, plus the in-app update check and the crash count.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.cinema
TX_SEARCH=403
TX_SET=940
FIELD_Y=270

parts() { # $1 = dump label: the part rows the screen is showing, in order
  local xml="$OUT/ui/$1.xml"
  [ -s "$xml" ] || { echo "   <no dump>"; return; }
  python3 - "$xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
rows = []
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'\btext="([^"]*)"', t)
    if not tx or not tx.group(1).strip(): continue
    v = tx.group(1).strip()
    rows.append(v)
seen = []
for v in rows:
    if v not in seen: seen.append(v)
print('   ' + ' | '.join(seen))
PYT
}

installed_ok() { # the package manager can lag a second behind a Success install
  local i
  for i in 1 2 3 4 5 6; do
    if r "pm list packages" | grep -aqF "$PKG" || r "dumpsys package $PKG" | grep -aq versionCode; then return 0; fi
    sleep 2
  done
  return 1
}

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
if [ "$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)" != "5dc855b8cd1ddaf6f0cde42a7fed5308bdb8682ed1c72c9dc4f5b6277da4190d" ]; then
  echo "-- FAIL: the apk that came down is not the vc2 the parent sent (5dc855b8...190d)"; exit 1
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
if ! installed_ok; then
  echo "-- FAIL: $PKG is still not in the package list 12s after a Success install"
  echo "-- what the device says: [$(r "pm list packages" | head -3 | tr '\n' ' ')]"
  exit 1
fi
r "logcat -c" >/dev/null 2>&1

say "2: it opens"
launch 30
dump K1-home >/dev/null 2>&1
echo "-- the home screen: [$(texts K1-home | cut -c1-500)]"
echo "-- alive: [$(alive)]  foreground: [$(fg)]"
shot K1-home

say "3: the four searches, each opened"
i=0
for q in batman toy rocky twilight; do
  i=$((i + 1))
  ensure
  adb shell input tap $TX_SEARCH 1806 >/dev/null 2>&1
  sleep 4
  dump "S$i-search" >/dev/null 2>&1
  echo "-- the search screen before typing: [$(texts "S$i-search" | cut -c1-400)]"
  # the field is found by its class, not by a guessed point or a label
  fxy=$(python3 - "$OUT/ui/S$i-search.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if 'EditText' not in t: continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
PYT
)
  if [ -z "$fxy" ]; then
    echo "-- [$q]: no EditText on the search screen; tapping the fixed point instead"
    fxy="540 $FIELD_Y"
  else
    echo "-- [$q]: the field is at $fxy"
  fi
  adb shell input tap $fxy >/dev/null 2>&1
  sleep 2
  # one character at a time: a single input text call gets its letters reordered on this keyboard
  for ch in $(printf '%s' "$q" | fold -w1); do
    adb shell input text "$ch" >/dev/null 2>&1
    sleep 1
  done
  sleep 4
  dump "S$i-typed" >/dev/null 2>&1
  fieldtext=$(python3 - "$OUT/ui/S$i-typed.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if 'EditText' not in t: continue
    tx = re.search(r'\btext="([^"]*)"', t)
    print(tx.group(1) if tx else '')
    raise SystemExit(0)
print('')
PYT
)
  echo "-- [$q]: the field now says [$fieldtext]"
  adb shell input keyevent 111 >/dev/null 2>&1
  sleep 4
  dump "S$i-results" >/dev/null 2>&1
  echo "-- [$q] results: [$(texts "S$i-results" | cut -c1-700)]"
  shot "S$i-results"
  echo "-- [$q] results: [$(texts "S$i-results" | cut -c1-700)]"
  shot "S$i-results"
  # open the first result row
  xy=$(python3 - "$OUT/ui/S$i-results.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
best = None
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    tx = re.search(r'\btext="([^"]*)"', t)
    if not b or not tx or not tx.group(1).strip(): continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 < 250 or y2 > 1750: continue
    if re.search(r'بحث|Search|Home|My List|Settings|الرئيسية', tx.group(1)): continue
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
PYT
)
  if [ -z "$xy" ]; then echo "-- [$q]: no result row found"; continue; fi
  echo "-- [$q]: opening the first row at $xy"
  adb shell input tap $xy >/dev/null 2>&1
  sleep 7
  dump "D$i-detail" >/dev/null 2>&1
  echo "-- [$q] detail: [$(texts "D$i-detail" | cut -c1-500)]"
  shot "D$i-detail"
  # scroll the parts into view and read them
  n=0
  for s in 1 2 3; do
    adb shell input swipe 540 1400 540 600 400 >/dev/null 2>&1
    sleep 3
    n=$((n + 1))
    dump "P$i-$n" >/dev/null 2>&1
    echo "-- [$q] parts screen $n:"
    parts "P$i-$n"
    shot "P$i-$n"
  done
  echo "-- [$q]: the part rows that mention a year or a type:"
  grep -ao 'text="[^"]*"' "$OUT/ui/P$i-1.xml" "$OUT/ui/P$i-2.xml" "$OUT/ui/P$i-3.xml" 2>/dev/null | sed 's/.*text="//; s/"$//' | grep -aE '^[0-9]{4} · (Film|Series)$|· (Film|Series)$' | awk '!seen[$0]++' | sed 's/^/   /'
  echo "-- [$q]: every distinct title on the parts screens:"
  grep -aho 'text="[^"]*"' "$OUT/ui/P$i-1.xml" "$OUT/ui/P$i-2.xml" "$OUT/ui/P$i-3.xml" 2>/dev/null | sed 's/text="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'
  echo
  back 2 >/dev/null 2>&1
  sleep 3
done

say "4: the in-app update check"
ensure
adb shell input tap $TX_SET 1806 >/dev/null 2>&1
sleep 5
dump U1-settings >/dev/null 2>&1
echo "-- settings: [$(texts U1-settings | cut -c1-800)]"
shot U1-settings
echo "-- the update row: [$(texts U1-settings | grep -oE '[^|]*(تحديث|Update|نسخة|version|vc[0-9٠-٩]+)[^|]*' | head -8 | tr '\n' ' ')]"
tap_text U1-settings 'تحقق|Check|تحقق الآن' >/dev/null 2>&1 || echo '-- no check-now control found'
sleep 8
dump U2-checked >/dev/null 2>&1
echo "-- after the check: [$(texts U2-checked | cut -c1-800)]"
shot U2-checked

say "5: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
r "logcat -d -b crash" | tail -30 | sed 's/^/   /'

say "6: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
