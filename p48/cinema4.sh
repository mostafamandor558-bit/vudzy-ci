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
sleep 3
echo "-- resolution: [$(r wm size | tail -1)]"

say "1: the build"
echo "-- /tmp/ci/app.apk: $(stat -c %s /tmp/ci/app.apk 2>/dev/null) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- removed an older copy' || echo '-- nothing was installed on this device'
echo "-- adb install -r app.apk:"
adb install -r /tmp/ci/app.apk 2>&1 | tail -2 | sed 's/^/   /'
echo "-- installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
r "logcat -c" >/dev/null 2>&1
launch 22
dump D1-home >/dev/null 2>&1
echo "-- the first screen: [$(texts D1-home | cut -c1-500)]"
shot D1-home
bar

say "2: the four tabs, and back from each one"
for pair in "$TX_HOME:Home:^(Home|الرئيسية)$" "$TX_SEARCH:Search:^(Search|بحث)$" "$TX_LIST:MyList:^(My List|MyList|قائمتي)$" "$TX_SET:Settings:^(Settings|الإعدادات)$"; do
  x=$(echo "$pair" | cut -d: -f1); name=$(echo "$pair" | cut -d: -f2); pat=$(echo "$pair" | cut -d: -f3-)
  ensure
  tap_tab "$name" "$pat" "$x"
  dump "D2-$name" >/dev/null 2>&1
  echo "-- $name: [$(texts "D2-$name" | cut -c1-450)]"
  shot "D2-$name"
  watch "D2-$name"
  back
  dump "D3-$name" >/dev/null 2>&1
  echo "-- after back from $name: [$(texts "D3-$name" | cut -c1-200)]"
  [ -z "$(alive)" ] && echo "-- BACK from $name closed the app"
done

say "3: the search, eight queries"
ensure
tap_tab Search '^(Search|بحث)$' "$TX_SEARCH"
dump D4-search >/dev/null 2>&1
echo "-- the search tab: [$(texts D4-search | cut -c1-400)]"
shot D4-search
i=0
for q in 'The%sMatrix' 'batman' 'naruto' 'toy%sstory' '%%%' '!!!' '0123' 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'; do
  i=$((i+1))
  ensure
  adb shell input tap 540 "$FIELD_Y" >/dev/null 2>&1
  sleep 2
  adb shell input text "$q" >/dev/null 2>&1
  sleep 6
  dump "D5-q$i" >/dev/null 2>&1
  echo "-- query $q: [$(texts "D5-q$i" | cut -c1-400)]"
  shot "D5-q$i"
  watch "D5-q$i"
  for d in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
    adb shell input keyevent 67 >/dev/null 2>&1
  done
  sleep 2
done
dump D6-cleared >/dev/null 2>&1
echo "-- after clearing the text: [$(texts D6-cleared | cut -c1-300)]"

say "4: open a title, the seasons, the ratings, and back"
ensure
adb shell input tap 540 "$FIELD_Y" >/dev/null 2>&1; sleep 2
adb shell input text 'naruto' >/dev/null 2>&1; sleep 6
dump D7-results >/dev/null 2>&1
echo "-- the results: [$(texts D7-results | cut -c1-600)]"
shot D7-results
tap_text D7-results 'Naruto|naruto' >/dev/null 2>&1 || { echo '-- no Naruto row, tapping the first result area'; adb shell input tap 540 520 >/dev/null 2>&1; }
sleep 8
dump D8-detail >/dev/null 2>&1
echo "-- the detail screen: [$(texts D8-detail | cut -c1-700)]"
shot D8-detail
watch D8-detail
r "input swipe 540 1600 540 500" >/dev/null 2>&1; sleep 3
r "input swipe 540 1600 540 500" >/dev/null 2>&1; sleep 3
dump D9-detail2 >/dev/null 2>&1
echo "-- the detail scrolled: [$(texts D9-detail2 | cut -c1-700)]"
shot D9-detail2
tap_text D9-detail2 'Rating|rating|Reviews|reviews|Seasons|seasons|Episode' >/dev/null 2>&1 || echo '-- nothing matched on the detail screen'
sleep 6
dump D10-after-tap >/dev/null 2>&1
echo "-- after that tap: [$(texts D10-after-tap | cut -c1-500)]"
shot D10-after-tap
watch D10-after-tap
back
dump D11-back >/dev/null 2>&1
echo "-- after back: [$(texts D11-back | cut -c1-250)]"

say "5: the save sheet"
ensure
tap_text D11-back 'Save|save|Bookmark|bookmark' >/dev/null 2>&1 || tap_text D8-detail 'Save|save|Bookmark|bookmark' >/dev/null 2>&1 || echo '-- no save control found'
sleep 5
dump D12-sheet >/dev/null 2>&1
echo "-- the save sheet: [$(texts D12-sheet | cut -c1-500)]"
shot D12-sheet
watch D12-sheet
tap_text D12-sheet 'Cancel|cancel' >/dev/null 2>&1 || echo '-- no cancel'
sleep 3
dump D13-after-cancel >/dev/null 2>&1
echo "-- after cancel: [$(texts D13-after-cancel | cut -c1-300)]"

say "6: My List"
ensure
tap_tab MyList '^(My List|MyList|قائمتي)$' "$TX_LIST"
dump D14-mylist >/dev/null 2>&1
echo "-- My List: [$(texts D14-mylist | cut -c1-500)]"
shot D14-mylist
watch D14-mylist
back
sleep 2
ensure
tap_tab MyList '^(My List|MyList|قائمتي)$' "$TX_LIST"
dump D15-mylist2 >/dev/null 2>&1
echo "-- My List again: [$(texts D15-mylist2 | cut -c1-400)]"

say "7: the settings: import without a url, the language"
ensure
tap_tab Settings '^(Settings|الإعدادات)$' "$TX_SET"
dump D16-settings >/dev/null 2>&1
echo "-- the settings: [$(texts D16-settings | cut -c1-700)]"
shot D16-settings
tap_text D16-settings 'Import|import|استيراد' >/dev/null 2>&1 || echo '-- no import control'
sleep 6
dump D17-import >/dev/null 2>&1
echo "-- import with no url: [$(texts D17-import | cut -c1-500)]"
shot D17-import
watch D17-import
back
sleep 3
dump D18-settings2 >/dev/null 2>&1
for n in 1 2 3 4; do
  tap_text D18-settings2 'Language|language|العربية|English|عربي' >/dev/null 2>&1 || tap_text D16-settings 'Language|language|العربية|English|عربي' >/dev/null 2>&1 || echo '-- no language control'
  sleep 5
  dump "D19-lang$n" >/dev/null 2>&1
  echo "-- language $n: [$(texts "D19-lang$n" | cut -c1-400)]"
  shot "D19-lang$n"
  watch "D19-lang$n"
done

say "8: offline: every tab with the network off"
r "svc wifi disable" >/dev/null 2>&1
r "svc data disable" >/dev/null 2>&1
r "settings put global airplane_mode_on 1" >/dev/null 2>&1
r "am broadcast -a android.intent.action.AIRPLANE_MODE --ez state true" >/dev/null 2>&1
sleep 4
for pair in "$TX_HOME:Home:^(Home|الرئيسية)$" "$TX_SEARCH:Search:^(Search|بحث)$" "$TX_LIST:MyList:^(My List|MyList|قائمتي)$" "$TX_SET:Settings:^(Settings|الإعدادات)$"; do
  x=$(echo "$pair" | cut -d: -f1); name=$(echo "$pair" | cut -d: -f2); pat=$(echo "$pair" | cut -d: -f3-)
  ensure
  tap_tab "$name" "$pat" "$x"
  dump "D20-off-$name" >/dev/null 2>&1
  echo "-- offline $name: [$(texts "D20-off-$name" | cut -c1-400)]"
  shot "D20-off-$name"
  watch "D20-off-$name"
done
ensure
adb shell input tap 540 "$FIELD_Y" >/dev/null 2>&1; sleep 2
adb shell input text 'matrix' >/dev/null 2>&1; sleep 7
dump D21-off-search >/dev/null 2>&1
echo "-- an offline search: [$(texts D21-off-search | cut -c1-500)]"
shot D21-off-search
watch D21-off-search
r "settings put global airplane_mode_on 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
r "svc data enable" >/dev/null 2>&1
sleep 6

say "9: rotation on every tab"
for rot in 1 0; do
  r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
  r "settings put system user_rotation $rot" >/dev/null 2>&1
  sleep 4
  for pair in "$TX_HOME:Home" "$TX_SEARCH:Search" "$TX_LIST:MyList" "$TX_SET:Settings"; do
    x=${pair%%:*}; name=${pair##*:}
    ensure
    tap_tab "$name" "$pat" "$x"
    dump "D22-rot$rot-$name" >/dev/null 2>&1
    echo "-- rotation $rot $name: [$(texts "D22-rot$rot-$name" | cut -c1-300)]"
    shot "D22-rot$rot-$name"
    watch "D22-rot$rot-$name"
  done
done
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 3

say "10: thirty fast taps, the background, a cold start"
for n in $(seq 1 30); do
  adb shell input tap "$TX_SEARCH" "$TABY" >/dev/null 2>&1
  adb shell input tap "$TX_SET" "$TABY" >/dev/null 2>&1
done
sleep 6
dump D23-storm >/dev/null 2>&1
echo "-- after the storm: [$(texts D23-storm | cut -c1-300)]"
shot D23-storm
watch D23-storm
r "input keyevent KEYCODE_HOME" >/dev/null 2>&1; sleep 4
dump D24-bg >/dev/null 2>&1
echo "-- in the background: [$(texts D24-bg | cut -c1-150)]"
launch 20
dump D25-reopen >/dev/null 2>&1
echo "-- reopened: [$(texts D25-reopen | cut -c1-300)]"
shot D25-reopen
watch D25-reopen
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
launch 25
dump D26-cold >/dev/null 2>&1
echo "-- cold start: [$(texts D26-cold | cut -c1-300)]"
shot D26-cold
watch D26-cold

say "11: what the log says"
echo "-- the app is running: [$(alive)]"
echo "-- crash buffer entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process in the crash buffer: [$(r "logcat -d -b crash" | grep -a 'Process: ' | sed 's/.*Process: //' | sort -u | tr '\n' ' ')]"
echo "-- exceptions this package logged:"
r "logcat -d" | grep -a "$PKG" | grep -aiE 'exception|fatal|error|crash' | tail -25 | sed 's/^/   /'
echo "-- the app's own last lines:"
r "logcat -d" | grep -a "$PKG" | tail -15 | sed 's/^/   /'

say "12: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
