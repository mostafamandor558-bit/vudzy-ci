#!/usr/bin/env bash
# vudzy-cinema 1.0.0 (build 5c6045bf), third pass. The bottom bar carries a content-desc on every icon,
# so each tab is tapped by its own name. The app is brought back whenever the foreground is not the app:
# a BACK at the root closes the activity while the process stays alive, so pidof is not the test.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=com.mandor.vudzyclicker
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
tap_xy() { adb shell input tap "$1" "$2" >/dev/null 2>&1; }

bar_items() { # $1 = dump label; prints "<x>	<label>" for each bottom-bar target
  local xml="$OUT/ui/$1.xml"
  [ -s "$xml" ] || return 0
  python3 - "$xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
seen = []
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 < 1650: continue
    name = None
    for a in ('content-desc', 'text'):
        g = re.search(r'\b%s="([^"]*)"' % a, t)
        if g and g.group(1).strip(): name = g.group(1).strip(); break
    if not name: continue
    if any(name == s[1] for s in seen): continue
    seen.append(((x1+x2)//2, name))
for x, n in seen:
    print('%d\t%s' % (x, n))
PYT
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
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- removed the older copy' || echo '-- nothing was installed'
adb install /tmp/ci/app.apk 2>&1 | tail -4 | sed 's/^/   /'
sleep 3
echo "-- in the package list: [$(r "pm list packages" | grep -a vudzyclicker | tr '\n' ' ')]"
echo "-- dumpsys head: [$(r "dumpsys package $PKG" | head -6 | tr '\n' ' ')]"
echo "-- installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
if ! r "pm list packages" | grep -aq "$PKG"; then
  echo "-- FAIL: $PKG is not in the package list after a Success install, so nothing below would mean anything"
  echo "-- the install output again:"
  adb install -r /tmp/ci/app.apk 2>&1 | tail -6 | sed 's/^/   /'
  exit 1
fi
echo "-- pre-granting what this app asks for, so a system prompt cannot sit on top of the walk:"
r "appops set $PKG RUN_IN_BACKGROUND allow" >/dev/null 2>&1 && echo "   RUN_IN_BACKGROUND allow"
r "appops set $PKG RUN_ANY_IN_BACKGROUND allow" >/dev/null 2>&1 && echo "   RUN_ANY_IN_BACKGROUND allow"
r "appops set $PKG SYSTEM_ALERT_WINDOW allow" >/dev/null 2>&1 && echo "   SYSTEM_ALERT_WINDOW allow"
r "appops set $PKG REQUEST_INSTALL_PACKAGES allow" >/dev/null 2>&1 && echo "   REQUEST_INSTALL_PACKAGES allow"
r "pm grant $PKG android.permission.POST_NOTIFICATIONS" >/dev/null 2>&1 && echo "   POST_NOTIFICATIONS granted"
r "logcat -c" >/dev/null 2>&1

say "1b: turning its accessibility service on, the way a user would from Settings"
r "settings put secure enabled_accessibility_services $PKG/$PKG.ClickService" >/dev/null 2>&1
r "settings put secure accessibility_enabled 1" >/dev/null 2>&1
sleep 4
echo "-- the accessibility service as the device reports it:"
r "settings get secure enabled_accessibility_services" | sed 's/^/   /'
r "dumpsys accessibility" | grep -aiE 'ClickService|enabled services|Bound services' | head -6 | sed 's/^/   /'

say "2: the first screen"
echo "-- monkey says: [$(adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 2>&1 | tail -3 | tr '\n' ' ')]"
sleep 8
echo "-- after monkey, the foreground: [$(fg)]  alive: [$(alive)]"
if [ -z "$(alive)" ]; then
  echo "-- the app is not up; starting its activity directly"
  echo "-- am start says: [$(r "am start -W -n $PKG/.MainActivity" | tail -5 | tr '\n' ' ')]"
  sleep 8
  echo "-- after am start, the foreground: [$(fg)]  alive: [$(alive)]"
fi
if [ -z "$(alive)" ]; then
  echo "-- FAIL: the app never started, so no screen below was the app"
  echo "-- the last crash entries: [$(r "logcat -d -b crash" | grep -a "Process: $PKG" | head -3 | tr '\n' ' ')]"
  exit 1
fi
cleardlg() { # tap through a system prompt that is covering the app, up to 3 times
  local i
  for i in 1 2 3; do
    dump DLG >/dev/null 2>&1
    if texts DLG | grep -qaE 'run in background|Allow|Deny|السماح|سماح|موافقة|اسمح'; then
      echo "-- a system prompt is up: [$(texts DLG | cut -c1-180)]"
      shot "DLG-$i"
      tap_text DLG '^Allow$|السماح|اسمح|موافقة|^Deny$|رفض' >/dev/null 2>&1 || adb shell input keyevent 4 >/dev/null 2>&1
      sleep 4
    else
      echo "-- no system prompt is in the way"
      return 0
    fi
  done
}
cleardlg
sleep 2
echo "-- after clearing, the foreground: [$(fg)]  alive: [$(alive)]"
dump C1-first >/dev/null 2>&1
echo "-- the first screen: [$(texts C1-first | cut -c1-700)]"
shot C1-first
echo "-- the bottom bar items:"
bar_items C1-first | sed 's/^/   x=/'
echo "-- every content-desc on the screen: [$(grep -ao 'content-desc="[^"]*"' "$OUT/ui/C1-first.xml" 2>/dev/null | sed 's/^content-desc="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|')]"

say "3: every card on the home screen, one by one"
for lab in 'الهدف الواحد' 'الأهداف المتعددة' 'تعليمات' 'إدارة السكربتات' 'تحديث التطبيق' 'أخرى'; do
  ensure
  dump "W-$lab" >/dev/null 2>&1
  if texts "W-$lab" | grep -qa "$lab"; then
    tap_text "W-$lab" "$lab" >/dev/null 2>&1
    sleep 5
    dump "W2-$lab" >/dev/null 2>&1
    echo "-- [$lab] opened: [$(texts "W2-$lab" | cut -c1-600)]"
    shot "W2-$lab"
    back 2 >/dev/null 2>&1
    sleep 3
  else
    echo "-- [$lab] is not on this screen"
  fi
done

say "4: the settings of the single target, and the language"
ensure
tap_text C1-first 'الإعدادات' >/dev/null 2>&1 || echo '-- the gear label was not found on the home dump'
sleep 5
dump E1-settings >/dev/null 2>&1
echo "-- the single-target settings: [$(texts E1-settings | cut -c1-800)]"
shot E1-settings
tap_text E1-settings 'EN|English|إنجليزي|الإنجليزية|اللغة|Language' >/dev/null 2>&1 || echo '-- no language control on this screen'
sleep 5
dump E2-lang >/dev/null 2>&1
echo "-- after the language control: [$(texts E2-lang | cut -c1-800)]"
echo "-- arabic-indic digits left: [$(texts E2-lang | grep -oE '[٠-٩]' | tr -d '\n')]"
echo "-- latin digits: [$(texts E2-lang | grep -oE '[0-9][0-9:.]*' | head -6 | tr '\n' ' ')]"
shot E2-lang
back 3 >/dev/null 2>&1
sleep 3

say "5: the floating bar - activate it"
ensure
dump F0-home >/dev/null 2>&1
tap_text F0-home '^تفعيل$|تفعيل' >/dev/null 2>&1 || echo '-- no activate button found on the home screen'
sleep 10
echo "-- after activating: alive [$(alive)]  foreground [$(fg)]"
dump F1-active >/dev/null 2>&1
echo "-- the screen: [$(texts F1-active | cut -c1-700)]"
shot F1-active
echo "-- the app's own windows now up:"
r "dumpsys window windows" | grep -aE "Window #|mOwnerUid" | grep -aiE "clicker|overlay|float" | head -8 | sed 's/^/   /'
echo "-- what the notification says: [$(r "dumpsys notification --noredact" | grep -aiE 'clicker|تفعيل|شغال' | head -6 | tr '\n' ' ')]"

say "5b: the session counter before the taps"
dump G0-counter >/dev/null 2>&1
echo "-- the counter before: [$(texts G0-counter | grep -oE 'الدوسات في الجلسة[^|]*|[0-9٠-٩]+ دوسة' | head -3 | tr '\n' ' ')]"

say "6: a long press to arm it, then a quick double tap"
adb shell input swipe 540 960 540 960 700 >/dev/null 2>&1
sleep 3
dump F2-armed >/dev/null 2>&1
echo "-- after a 700ms press at the middle: [$(texts F2-armed | cut -c1-500)]"
shot F2-armed
r "logcat -d" | grep -aiE "arm|clicker|tap" | tail -8 | sed 's/^/   /'
adb shell input tap 540 960 >/dev/null 2>&1
adb shell input tap 540 960 >/dev/null 2>&1
sleep 3
dump F3-doubletap >/dev/null 2>&1
echo "-- after two quick taps: [$(texts F3-doubletap | cut -c1-500)]"
shot F3-doubletap
echo "-- the session counter after the double tap: [$(texts F3-doubletap | grep -oE 'الدوسات في الجلسة[^|]*|[0-9٠-٩]+ دوسة' | head -3 | tr '\n' ' ')]"
echo "-- the app's own lines about arming and firing:"
r "logcat -d" | grep -aiE "vudzyclicker|ClickService" | tail -25 | sed 's/^/   /'
echo "-- what the log says about the two taps:"
r "logcat -d" | grep -aiE "clicker|arm|fire|tap|dossa|دوسة" | tail -12 | sed 's/^/   /'

say "7: touch targets under 48dp, from the dump"
for lab in C1-first E1-settings F1-active; do
  [ -s "$OUT/ui/$lab.xml" ] || continue
  echo "-- $lab:"
  python3 - "$OUT/ui/$lab.xml" 420 <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
dens = float(sys.argv[2]); small = 0
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if not re.search(r'\bclickable="true"', t): continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    w, h = x2 - x1, y2 - y1
    if w <= 0 or h <= 0: continue
    dw, dh = w / dens * 160, h / dens * 160
    if dw < 48 or dh < 48:
        name = None
        for a in ('text', 'content-desc', 'resource-id'):
            g = re.search(r'\b%s="([^"]*)"' % a, t)
            if g and g.group(1): name = g.group(1); break
        small += 1
        if small <= 12:
            print('   %-30s %dx%d px = %.0fx%.0f dp at [%d,%d]' % ((name[:30] if name else '(no label)'), w, h, dw, dh, x1, y1))
print('   total clickable targets under 48dp: %d' % small)
PYT
done

say "8: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
echo "-- the crash buffer in full:"
r "logcat -d -b crash" | tail -40 | sed 's/^/   /'

say "9: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
