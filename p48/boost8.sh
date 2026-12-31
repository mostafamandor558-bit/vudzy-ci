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

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1


#!/usr/bin/env bash
# vudzy browser 1.0.62 (vc63). Five things: it installs and runs, the palette, the digits in both
# languages, touch targets under 48dp, and what a tab shows with the network off.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.browser
DENSITY=420

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density $DENSITY" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 3

PKG=app.vd.boost

say "1: the build"
# the workflow's artifact handoff failed twice for this package, so the apk is fetched here instead
rm -f /tmp/ci/app.apk
ci_fetch "VudzyBoost-2.9.3-vc128-signed-ccb06bfb.apk" /tmp/ci/app.apk || { echo "-- FAIL: the boost apk did not come down from ci/"; exit 1; }
echo "-- /tmp/ci/app.apk: $(stat -c %s /tmp/ci/app.apk 2>/dev/null) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)" != "85e16bee14c306f88f14c42e264c9b55bf0d84a9439ea22084e1d4a6f03b584b" ]; then
  echo "-- FAIL: the apk that came down is not Boost vc128 (85e16bee...584b)"; exit 1
fi
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- a clean device: the older copy was removed' || echo '-- nothing was installed before'
adb install /tmp/ci/app.apk 2>&1 | tail -2 | sed 's/^/   /'
# the package name is read back from the device, not assumed
found=$(r "pm list packages -3" | sed 's/^package://' | grep -iE 'boost' | head -1)
if [ -n "$found" ]; then
  PKG=$found
  echo "-- the package on the device is [$PKG]"
else
  echo "-- FAIL: no boost package landed on the device"; r "pm list packages -3" | sed 's/^/   /'; exit 1
fi
# one dumpsys call, kept in a variable: reading it twice let the second read come back empty and
# failed a run whose install had in fact landed
INST=$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')
echo "-- installed: [$INST]"
case "$INST" in
  *versionCode=128*) echo "-- vc128 is on the device" ;;
  *) echo "-- FAIL: vc128 is not installed (read back [$INST]), so nothing below would mean anything"; exit 1 ;;
esac
r "logcat -c" >/dev/null 2>&1


say "1b: the permissions, granted before the app is opened"
echo "-- grant POST_NOTIFICATIONS: [$(r "pm grant $PKG android.permission.POST_NOTIFICATIONS" 2>&1)]"
echo "-- appops SYSTEM_ALERT_WINDOW: [$(r "appops set $PKG SYSTEM_ALERT_WINDOW allow" 2>&1)]"
echo "-- appops RUN_IN_BACKGROUND: [$(r "appops set $PKG RUN_IN_BACKGROUND allow" 2>&1)]"
echo "-- appops RUN_ANY_IN_BACKGROUND: [$(r "appops set $PKG RUN_ANY_IN_BACKGROUND allow" 2>&1)]"
r "logcat -c" >/dev/null 2>&1
prompt_guard() {
  local lab=$1 i t
  for i in 1 2 3 4 5 6; do
    dump _pg >/dev/null 2>&1
    t=$(texts _pg)
    case "$t" in
      *"to send you notifications"*|*"always run in the background"*|*"الإشعارات"*|*"في الخلفية"*)
        echo "-- a system prompt is up on pass $i: [$(echo "$t" | cut -c1-120)]"
        tap_text _pg '^Allow$|Allow|السماح' >/dev/null 2>&1 || adb shell input keyevent 66 >/dev/null 2>&1
        sleep 3 ;;
      *) return 0 ;;
    esac
  done
  dump "$lab" >/dev/null 2>&1
  case "$(texts "$lab")" in
    *"to send you notifications"*|*"always run in the background"*) echo "-- NOT MEASURED: the prompt would not go away on $lab"; return 1 ;;
  esac
  return 0
}
say "2: it opens"
launch 25
prompt_guard B0-dlg || echo "-- the prompts never cleared; the sections below say so themselves"
dump B1-home >/dev/null 2>&1
echo "-- the first screen: [$(texts B1-home | cut -c1-900)]"
echo "-- arabic-indic digits on it: [$(texts B1-home | grep -oE '[٠-٩]+' | head -8 | tr '\n' ' ')]"
echo "-- latin digits on it: [$(texts B1-home | grep -oE '[0-9][0-9.,]*' | head -8 | tr '\n' ' ')]"
shot B1-home
echo "-- alive: [$(alive)]  foreground: [$(fg)]"

say "3: the double tap - the second press under 600ms"
dump B2-before >/dev/null 2>&1
xy=$(python3 - "$OUT/ui/B2-before.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
rows = []
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if 'clickable="true"' not in t:
        continue
    tx = re.search(r'\btext="([^"]*)"', t)
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not tx or not tx.group(1).strip() or not b:
        continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    rows.append(((y1 + y2) // 2, tx.group(1)[:40], (x1 + x2) // 2))
rows.sort()
for y, label, x in rows[1:4]:
    print('%d %d' % (x, y))
    break
PYT
)
if [ -z "$xy" ]; then
  echo "-- no app row found to double tap"
else
  echo "-- the row: [$xy]"
  set -- $xy
  r "logcat -c" >/dev/null 2>&1
  adb shell input tap $1 $2 >/dev/null 2>&1
  sleep 0.2
  adb shell input tap $1 $2 >/dev/null 2>&1
  sleep 3
  dump B3-double >/dev/null 2>&1
  echo "-- after the double tap: [$(texts B3-double | cut -c1-700)]"
  echo "-- the lines that name the shield or a restart:"
  r "logcat -d" | grep -aiE 'vudzyboost|shield|restart' | tail -20 | sed 's/^/   /'
  shot B3-double
fi

say "4: the rotation while it measures"
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 1" >/dev/null 2>&1
sleep 4
dump B4-rot >/dev/null 2>&1
echo "-- after the rotation: [$(texts B4-rot | cut -c1-700)]"
echo "-- does it still say it measures: [$(texts B4-rot | grep -oE 'بيقس[^|]*|measur[^|]*' | head -3 | tr '\n' ' ')]"
shot B4-rot
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 4
dump B5-back >/dev/null 2>&1
echo "-- back upright: [$(texts B5-back | cut -c1-700)]"
shot B5-back

say "5: the screen off and on"
adb shell input keyevent 26 >/dev/null 2>&1
sleep 3
adb shell input keyevent 26 >/dev/null 2>&1
sleep 3
ensure
dump B6-wake >/dev/null 2>&1
echo "-- after the screen came back: [$(texts B6-wake | cut -c1-700)]"
shot B6-wake

say "5c: the job and the alarm, after the app is stopped and started again"
echo "-- the jobscheduler lines before: [$(r "dumpsys jobscheduler" | grep -ac "$PKG")]"
r "dumpsys jobscheduler" | grep -a -A3 "$PKG" | head -12 | sed 's/^/   /'
r "am force-stop $PKG" >/dev/null 2>&1
sleep 3
launch 20
sleep 6
echo "-- the jobscheduler lines after the restart: [$(r "dumpsys jobscheduler" | grep -ac "$PKG")]"
r "dumpsys jobscheduler" | grep -a -A3 "$PKG" | head -12 | sed 's/^/   /'
echo "-- the alarms the app registered: [$(r "dumpsys alarm" | grep -ac "$PKG")]"
r "dumpsys alarm" | grep -a -A2 "$PKG" | head -8 | sed 's/^/   /'
dump B9-restart >/dev/null 2>&1
echo "-- after the restart the app says: [$(texts B9-restart | cut -c1-600)]"
shot B9-restart

say "5d: the pin-to-max-refresh button"
tap_text B9-restart 'أعلى معدل|معدل التحديث|Refresh rate|Max' >/dev/null 2>&1 || echo '-- no refresh-rate control found by text'
sleep 4
dump B10-refresh >/dev/null 2>&1
echo "-- what it answered: [$(texts B10-refresh | cut -c1-700)]"
echo "-- the toast or dialog text:"
r "logcat -d" | grep -aiE 'Toast|refresh|معدل' | tail -8 | sed 's/^/   /'
shot B10-refresh

say "6: the update card, the empty states, the colours"
tap_text B6-wake 'تحديث|Update|الإصدار' >/dev/null 2>&1 || echo '-- no update row found by text'
sleep 5
dump B7-update >/dev/null 2>&1
echo "-- the update card: [$(texts B7-update | cut -c1-700)]"
echo "-- the no-notes line: [$(texts B7-update | grep -oE 'مفيش ملاحظات[^|]*|No notes[^|]*' | head -2 | tr '\n' ' ')]"
shot B7-update
back 2 >/dev/null 2>&1
sleep 3
tap_text B7-update 'جلسات|Sessions|السجل' >/dev/null 2>&1 || echo '-- no sessions tab found by text'
sleep 4
dump B8-sessions >/dev/null 2>&1
echo "-- the sessions screen: [$(texts B8-sessions | cut -c1-700)]"
shot B8-sessions

say "7: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
r "logcat -d -b crash" | tail -30 | sed 's/^/   /'

say "8: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
