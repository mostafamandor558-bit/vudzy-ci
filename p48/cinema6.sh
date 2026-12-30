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
    if y1 < 900: continue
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
echo "-- the keyboard on this device: [$(r "ime list -s" | tr '\n' ' ')]"

say "1: the build"
echo "-- /tmp/ci/app.apk: $(stat -c %s /tmp/ci/app.apk 2>/dev/null) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- removed an older copy' || echo '-- nothing was installed on this device'
adb install -r /tmp/ci/app.apk 2>&1 | tail -2 | sed 's/^/   /'
echo "-- installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
r "logcat -c" >/dev/null 2>&1

say "2: one clean search with the keyboard out of the way"
for ime in $(r "ime list -s"); do r "ime disable $ime" >/dev/null 2>&1; echo "-- disabled $ime"; done
launch 22
tap_tab Search '^(Search|بحث)$' "$TX_SEARCH"
dump F1-search >/dev/null 2>&1
echo "-- the search tab: [$(texts F1-search | cut -c1-300)]"
adb shell input tap 540 "$FIELD_Y" >/dev/null 2>&1; sleep 2
adb shell input text 'The%sMatrix' >/dev/null 2>&1; sleep 7
adb shell input keyevent 4 >/dev/null 2>&1; sleep 3
dump F2-results >/dev/null 2>&1
echo "-- the results: [$(texts F2-results | cut -c1-600)]"
shot F2-results
for ime in $(r "ime list -s"); do r "ime enable $ime" >/dev/null 2>&1; done

say "3: the title, its ratings, and the save"
tap_text F2-results '^The Matrix$|The Matrix' >/dev/null 2>&1 || { echo '-- no row matched by text; tapping the first row'; adb shell input tap 540 600 >/dev/null 2>&1; }
sleep 10
dump F3-detail >/dev/null 2>&1
echo "-- the detail: [$(texts F3-detail | cut -c1-900)]"
shot F3-detail
r "input swipe 540 1600 540 600" >/dev/null 2>&1; sleep 3
dump F4-detail2 >/dev/null 2>&1
echo "-- scrolled: [$(texts F4-detail2 | cut -c1-900)]"
shot F4-detail2
r "input swipe 540 1600 540 600" >/dev/null 2>&1; sleep 3
dump F5-detail3 >/dev/null 2>&1
echo "-- scrolled further: [$(texts F5-detail3 | cut -c1-900)]"
shot F5-detail3

say "4: the save control and the sheet"
tap_text F3-detail 'Save|حفظ|Watch Later|قائمة' >/dev/null 2>&1 || tap_text F5-detail3 'Save|حفظ|Watch Later|قائمة' >/dev/null 2>&1 || echo '-- no save control found on the detail'
sleep 5
dump F6-sheet >/dev/null 2>&1
echo "-- the sheet: [$(texts F6-sheet | cut -c1-700)]"
shot F6-sheet
tap_text F6-sheet 'Watch Later Films|Watch Later|Watched Films|حفظ' >/dev/null 2>&1 || echo '-- no list option on the sheet'
sleep 5
dump F7-saved >/dev/null 2>&1
echo "-- after choosing: [$(texts F7-saved | cut -c1-500)]"
shot F7-saved

say "5: My List after the save"
tap_tab MyList '^(My List|MyList|قائمتي)$' "$TX_LIST"
dump F8-mylist >/dev/null 2>&1
echo "-- My List: [$(texts F8-mylist | cut -c1-700)]"
shot F8-mylist
tap_text F8-mylist 'Watch Later Films' >/dev/null 2>&1 && { sleep 4; dump F9-mylist2 >/dev/null 2>&1; echo "-- Watch Later Films: [$(texts F9-mylist2 | cut -c1-700)]"; shot F9-mylist2; }

say "6: the two languages"
tap_tab Settings '^(Settings|الإعدادات)$' "$TX_SET"
dump F10-settings >/dev/null 2>&1
echo "-- settings: [$(texts F10-settings | cut -c1-400)]"
tap_text F10-settings '^العربية$' >/dev/null 2>&1 && { echo '-- tapped العربية'; sleep 7; dump F11-ar >/dev/null 2>&1; echo "-- in Arabic: [$(texts F11-ar | cut -c1-900)]"; shot F11-ar; }
tap_text F11-ar 'English' >/dev/null 2>&1 && { echo '-- tapped English'; sleep 7; dump F12-en >/dev/null 2>&1; echo "-- back in English: [$(texts F12-en | cut -c1-600)]"; shot F12-en; }

say "7: rotation on each tab"
for name in Home Search MyList Settings; do
  case "$name" in
    Home) tap_tab Home '^(Home|الرئيسية)$' "$TX_HOME" ;;
    Search) tap_tab Search '^(Search|بحث)$' "$TX_SEARCH" ;;
    MyList) tap_tab MyList '^(My List|MyList|قائمتي)$' "$TX_LIST" ;;
    Settings) tap_tab Settings '^(Settings|الإعدادات)$' "$TX_SET" ;;
  esac
  dump "F13-before-$name" >/dev/null 2>&1
  echo "-- $name upright: [$(texts "F13-before-$name" | cut -c1-260)]"
  r "settings put system user_rotation 1" >/dev/null 2>&1
  sleep 5
  dump "F14-rot-$name" >/dev/null 2>&1
  echo "-- $name landscape: [$(texts "F14-rot-$name" | cut -c1-260)]"
  shot "F14-rot-$name"
  r "settings put system user_rotation 0" >/dev/null 2>&1
  sleep 4
done

say "8: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"

say "9: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
