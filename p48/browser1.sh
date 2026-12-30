#!/usr/bin/env bash
# vudzy Browser 1.0.59 (vc60): a fresh install, then every item on the bottom bar tapped by its own name,
# the downloads section and its speed, the settings, the tour counter, and the crash and ANR counts.
# Nothing here guesses a label: the bar is read from the dump and each item is tapped in turn.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.browser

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
fg() { r "dumpsys activity activities" | grep -m1 'mResumedActivity' | sed 's/.*u0 //; s/ .*//'; }
alive() { r "pidof $PKG" | tr -d ' '; }
launch() {
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep ${1:-18}
}
ensure() {
  local f
  f=$(fg)
  case "$f" in
    "$PKG"/*) : ;;
    *) echo "-- the foreground was [$f], not the app; opening it again"; launch 18 ;;
  esac
}
dismiss() {
  dump _dlg >/dev/null 2>&1
  if texts _dlg | grep -qaE "keeps stopping|isn't responding|Not responding"; then
    echo "-- a system dialog is in the way: [$(texts _dlg | cut -c1-120)]"
    adb shell input keyevent 4 >/dev/null 2>&1; sleep 2
  fi
}
# every label in the bottom strip of the screen, in order, as "x<TAB>label"
bar_items() {
  local lab=$1
  [ -s "$OUT/ui/$lab.xml" ] || return 1
  python3 - "$OUT/ui/$lab.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
seen = set()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 < 1650: continue
    lab = None
    for attr in ('content-desc', 'text'):
        v = re.search(r'\b%s="([^"]*)"' % attr, t)
        if v and v.group(1).strip():
            lab = v.group(1).strip(); break
    if not lab: continue
    key = (lab, (x1 + x2) // 2)
    if key in seen: continue
    seen.add(key)
    print('%d\t%s' % ((x1 + x2) // 2, lab))
PYT
}
tap_xy() { adb shell input tap "$1" "$2" >/dev/null 2>&1; sleep 4; }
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
        v = re.search(r'\b%s="([^"]*)"' % attr, t)
        if not v or not v.group(1) or not re.search(pat, v.group(1)): continue
        b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
        if not b: continue
        x1, y1, x2, y2 = (int(v2) for v2 in b.groups())
        print('%d %d' % ((x1 + x2) // 2, (y1 + y2) // 2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no node matching /$pat/ on $lab"; return 1; }
  echo "-- tap /$pat/ at $xy"
  adb shell input tap $xy >/dev/null 2>&1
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

say "2: the first screen"
launch 25
dismiss
dump B1-first >/dev/null 2>&1
echo "-- the first screen: [$(texts B1-first | cut -c1-700)]"
shot B1-first
echo "-- the bottom bar:"
bar_items B1-first | sed 's/^/   x=/'

say "3: every item on the bottom bar, one by one"
n=0
while IFS=$'\t' read -r x label; do
  n=$((n + 1))
  [ "$n" -gt 6 ] && break
  ensure
  echo "-- bar item $n: [$label] at x=$x"
  tap_xy "$x" 1806
  dismiss
  dump "B2-$n" >/dev/null 2>&1
  echo "   screen: [$(texts "B2-$n" | cut -c1-600)]"
  shot "B2-$n"
done < <(bar_items B1-first)

say "4: the downloads section and its speed"
ensure
tap_text B2-1 'Download|تحميل|Downloads' >/dev/null 2>&1 || tap_text B1-first 'Download|تحميل|Downloads' >/dev/null 2>&1 || echo '-- no download label found on the bar or the first screen'
sleep 4
dump B3-downloads >/dev/null 2>&1
echo "-- downloads: [$(texts B3-downloads | cut -c1-700)]"
shot B3-downloads

say "5: the settings"
ensure
tap_text B3-downloads 'Settings|الإعدادات|إعدادات' >/dev/null 2>&1 || tap_text B1-first 'Settings|الإعدادات|إعدادات' >/dev/null 2>&1 || echo '-- no settings label found'
sleep 5
dump B4-settings >/dev/null 2>&1
echo "-- settings: [$(texts B4-settings | cut -c1-900)]"
shot B4-settings
r "input swipe 540 1500 540 700" >/dev/null 2>&1; sleep 3
dump B5-settings2 >/dev/null 2>&1
echo "-- settings scrolled: [$(texts B5-settings2 | cut -c1-900)]"
shot B5-settings2
echo "-- what looks like the ad blocker or the tour counter: [$(texts B5-settings2 | grep -oE '[^|]*(بلوك|إعلان|Ads|Ad block|adblock|جولة|Tour|tour)[^|]*' | head -8 | tr '\n' ' ')]"

say "6: a page, and whether the ad blocker says anything"
ensure
tap_text B5-settings2 'Home|الرئيسية|New tab|تبويب' >/dev/null 2>&1 || adb shell input keyevent 4 >/dev/null 2>&1
sleep 4
dump B6-home >/dev/null 2>&1
echo "-- back on the browser: [$(texts B6-home | cut -c1-500)]"
shot B6-home

say "7: what the log says"
echo "-- the app is running: [$(alive)]"
echo "-- crash buffer entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
echo "-- the app's own error lines:"
r "logcat -d" | grep -a "$PKG" | grep -aiE 'exception|fatal|error' | tail -15 | sed 's/^/   /'

say "8: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
