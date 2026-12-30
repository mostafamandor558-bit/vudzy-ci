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


say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "settings put secure spell_checker_enabled 0" >/dev/null 2>&1
sleep 3
echo "-- resolution: [$(r wm size | tail -1)]"

say "1: a clean install"
echo "-- /tmp/ci/app.apk: $(stat -c %s /tmp/ci/app.apk 2>/dev/null) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- removed the older copy' || echo '-- nothing was installed'
echo "-- adb install app.apk:"
adb install /tmp/ci/app.apk 2>&1 | tail -2 | sed 's/^/   /'
echo "-- installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
r "logcat -c" >/dev/null 2>&1

say "2: the start, which must be Home"
launch 22
dump H1-start >/dev/null 2>&1
echo "-- start: [$(texts H1-start | cut -c1-400)]"
shot H1-start

say "3: BACK from Search"
tap_tab Search '^(Search|بحث)$' "$TX_SEARCH"
dump H2-search >/dev/null 2>&1
echo "-- on Search: [$(texts H2-search | cut -c1-300)]"
shot H2-search
back
sleep 3
dump H3-after >/dev/null 2>&1
echo "-- after BACK from Search: [$(texts H3-after | cut -c1-400)]"
echo "-- still installed and alive: pid [$(alive)]"
shot H3-after

say "4: BACK from My List"
tap_tab MyList '^(My List|MyList|قائمتي)$' "$TX_LIST"
dump H4-mylist >/dev/null 2>&1
echo "-- on My List: [$(texts H4-mylist | cut -c1-300)]"
back
sleep 3
dump H5-after >/dev/null 2>&1
echo "-- after BACK from My List: [$(texts H5-after | cut -c1-400)]"
shot H5-after

say "5: BACK from Settings"
tap_tab Settings '^(Settings|الإعدادات)$' "$TX_SET"
dump H6-settings >/dev/null 2>&1
echo "-- on Settings: [$(texts H6-settings | cut -c1-300)]"
back
sleep 3
dump H7-after >/dev/null 2>&1
echo "-- after BACK from Settings: [$(texts H7-after | cut -c1-400)]"
shot H7-after

say "6: BACK from Home, which should leave the app"
tap_tab Home '^(Home|الرئيسية)$' "$TX_HOME"
dump H8-home >/dev/null 2>&1
echo "-- on Home: [$(texts H8-home | cut -c1-300)]"
back
sleep 4
dump H9-after >/dev/null 2>&1
echo "-- after BACK from Home: [$(texts H9-after | cut -c1-400)]"
echo "-- the process after it: [$(alive)]"
shot H9-after

say "7: a title, then BACK back to Home"
launch 20
tap_tab Search '^(Search|بحث)$' "$TX_SEARCH"
adb shell input tap 540 "$FIELD_Y" >/dev/null 2>&1; sleep 2
adb shell input text 'batman' >/dev/null 2>&1; sleep 8
adb shell input keyevent 111 >/dev/null 2>&1; sleep 3
dump H10-results >/dev/null 2>&1
echo "-- the results: [$(texts H10-results | cut -c1-400)]"
tap_text H10-results '^Batman$|Batman' >/dev/null 2>&1 || { echo '-- no row matched; tapping the first row'; adb shell input tap 540 600 >/dev/null 2>&1; }
sleep 9
dump H11-detail >/dev/null 2>&1
echo "-- the title screen: [$(texts H11-detail | cut -c1-500)]"
shot H11-detail
back
sleep 4
dump H12-after >/dev/null 2>&1
echo "-- after BACK from the title: [$(texts H12-after | cut -c1-400)]"
echo "-- the process after it: [$(alive)]"
shot H12-after

say "8: the save sheet, then BACK"
if texts H12-after | grep -qa 'Batman'; then
  tap_text H12-after '^Batman$|Batman' >/dev/null 2>&1 || adb shell input tap 540 600 >/dev/null 2>&1
  sleep 8
fi
dump H13-detail2 >/dev/null 2>&1
tap_text H13-detail2 'Save|حفظ' >/dev/null 2>&1 || echo '-- no save control'
sleep 5
dump H14-sheet >/dev/null 2>&1
echo "-- the sheet: [$(texts H14-sheet | cut -c1-400)]"
shot H14-sheet
back
sleep 4
dump H15-after >/dev/null 2>&1
echo "-- after BACK from the sheet: [$(texts H15-after | cut -c1-400)]"
echo "-- the process after it: [$(alive)]"
shot H15-after

say "9: My List with an inner list open, then BACK"
tap_tab MyList '^(My List|MyList|قائمتي)$' "$TX_LIST"
dump H16-mylist >/dev/null 2>&1
echo "-- My List: [$(texts H16-mylist | cut -c1-300)]"
tap_text H16-mylist 'Watch Later Films|Watched Series|Watched Films' >/dev/null 2>&1 || echo '-- no inner list'
sleep 4
dump H17-inner >/dev/null 2>&1
echo "-- the inner list: [$(texts H17-inner | cut -c1-300)]"
shot H17-inner
back
sleep 4
dump H18-after >/dev/null 2>&1
echo "-- after BACK from the inner list: [$(texts H18-after | cut -c1-400)]"
shot H18-after
back
sleep 4
dump H19-after2 >/dev/null 2>&1
echo "-- after a second BACK: [$(texts H19-after2 | cut -c1-400)]"

say "10: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"

say "11: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
