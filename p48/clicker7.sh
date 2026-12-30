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
# clicker vc92 (1.1.80) over vc90 in one run: the upgrade, the touch targets re-measured with the whole
# node line, the floating bar with the accessibility service on, the arm and double tap, and the colours.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=com.mandor.vudzyclicker
DENSITY=420

targets() { # $1 = dump label: every clickable node under 48dp with its own line and its ancestors
  local xml="$OUT/ui/$1.xml"
  [ -s "$xml" ] || { echo "   <no dump $1>"; return; }
  python3 - "$xml" "$DENSITY" <<'PYT'
import sys, re, xml.etree.ElementTree as ET
path, dens = sys.argv[1], float(sys.argv[2])
root = ET.parse(path).getroot()
parents = {c: p for p in root.iter() for c in p}
def line(e):
    a = e.attrib
    return ('class=%s bounds=%s resource-id=%s content-desc=%s text=%s clickable=%s long-clickable=%s package=%s'
            % (a.get('class'), a.get('bounds'), repr(a.get('resource-id')), repr(a.get('content-desc')),
               repr(a.get('text')), a.get('clickable'), a.get('long-clickable'), a.get('package')))
small = 0
for e in root.iter('node'):
    if e.get('clickable') != 'true': continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', e.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = (int(v) for v in m.groups())
    w, h = x2 - x1, y2 - y1
    if w <= 0 or h <= 0: continue
    dw, dh = w / dens * 160, h / dens * 160
    if dw >= 48 and dh >= 48: continue
    small += 1
    print('   --- %d: %.0fx%.0f dp' % (small, dw, dh))
    print('       NODE    ' + line(e))
    p = parents.get(e); d = 1
    while p is not None and d <= 4:
        print('       PARENT%d %s' % (d, line(p)))
        p = parents.get(p); d += 1
print('   total clickable targets under 48dp: %d' % small)
PYT
}

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density $DENSITY" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 3

say "1: vc94 first, then vc95 over it - an upgrade, not a fresh install"
echo "-- the vc95 apk the run was given: $(stat -c %s /tmp/ci/app.apk 2>/dev/null) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)" != "1f9cd3f6893d5eb366a9df2e0cb4b78fcda28bc0f720415cada20399a3bfcc96" ]; then
  echo "-- FAIL: the apk that came down is not vc95 (1f9cd3f6...cc96)"; exit 1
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

ci_fetch "VudzyClicker-1.1.82-vc94-signed-57e4c955.apk" /tmp/ci/vc94.apk || { echo "-- FAIL: vc94 did not come down from ci/"; exit 1; }
echo "-- vc94: $(stat -c %s /tmp/ci/vc94.apk) bytes sha256=$(sha256sum /tmp/ci/vc94.apk | cut -d' ' -f1)"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- a clean device: the older copy was removed' || echo '-- nothing was installed'
adb install /tmp/ci/vc94.apk 2>&1 | tail -2 | sed 's/^/   /'
echo "-- now installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
echo "-- installing vc95 over it, no uninstall:"
adb install -r /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
echo "-- after the upgrade: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
if ! r "dumpsys package $PKG" | grep -aq 'versionCode=95'; then
  echo "-- FAIL: the upgrade did not land on vc95"; exit 1
fi
echo "-- pre-granting what the app asks for:"
r "appops set $PKG RUN_IN_BACKGROUND allow" >/dev/null 2>&1 && echo "   RUN_IN_BACKGROUND allow"
r "appops set $PKG RUN_ANY_IN_BACKGROUND allow" >/dev/null 2>&1 && echo "   RUN_ANY_IN_BACKGROUND allow"
r "appops set $PKG SYSTEM_ALERT_WINDOW allow" >/dev/null 2>&1 && echo "   SYSTEM_ALERT_WINDOW allow"
r "appops set $PKG REQUEST_INSTALL_PACKAGES allow" >/dev/null 2>&1 && echo "   REQUEST_INSTALL_PACKAGES allow"
r "pm grant $PKG android.permission.POST_NOTIFICATIONS" >/dev/null 2>&1 && echo "   POST_NOTIFICATIONS granted"
echo "-- turning its accessibility service on, the way a user would:"
r "settings put secure enabled_accessibility_services $PKG/$PKG.ClickService" >/dev/null 2>&1
r "settings put secure accessibility_enabled 1" >/dev/null 2>&1
sleep 4
r "settings get secure enabled_accessibility_services" | sed 's/^/   /'
echo "-- the full FATAL EXCEPTION trace, if the accessibility service fell over:"
r "logcat -d -v threadtime" | grep -a -B5 -A40 "FATAL EXCEPTION" | head -70 | sed 's/^/   /'
echo "-- the exception kind and the first app frame, if there is one:"
r "logcat -d -v threadtime" | grep -a -A40 "FATAL EXCEPTION" | grep -aE "Exception|at com.mandor.vudzyclicker|Caused by" | head -8 | sed 's/^/   /'
r "dumpsys accessibility" | grep -aiE 'Enabled services|Bound services|Crashed services|ClickService' | head -8 | sed 's/^/   /'
echo "-- any crash the accessibility service left behind:"
r "logcat -d -b crash" | grep -aiE -A18 'ClickService|vudzyclicker' | head -30 | sed 's/^/   /'
r "logcat -c" >/dev/null 2>&1

say "2: it opens, and monkey does not crash it"
echo "-- monkey says: [$(adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 2>&1 | tail -2 | tr '\n' ' ')]"
sleep 10
dump V1-home >/dev/null 2>&1
if texts V1-home | grep -qaE 'run in background|Allow|Deny|السماح'; then
  echo "-- a system prompt is up: [$(texts V1-home | cut -c1-140)]"
  tap_text V1-home '^Allow$|السماح|اسمح|موافقة' >/dev/null 2>&1
  sleep 4
  dump V1-home >/dev/null 2>&1
fi
echo "-- the home screen: [$(texts V1-home | cut -c1-700)]"
echo "-- alive: [$(alive)]  foreground: [$(fg)]"
shot V1-home
echo "-- crash entries right after the launch: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"

say "3: the touch targets, re-measured - every node under 48dp with its whole line"
targets V1-home
echo "-- the small clickable node in full, with its neighbours in the dump:"
python3 - "$OUT/ui/V1-home.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
nodes = re.findall(r'<node\b[^>]*?/?>', xml)
for i, t in enumerate(nodes):
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b:
        continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if (y2 - y1) < 144 and 'clickable="true"' in t:
        print('   SMALL', t[:320])
        for j in range(max(0, i - 3), min(len(nodes), i + 4)):
            print('     ctx[%d]' % j, nodes[j][:240])
PYT
ensure
tap_text V1-home 'الإعدادات' >/dev/null 2>&1 || echo '-- the gear label was not found'
sleep 5
dump V2-settings >/dev/null 2>&1
echo "-- the single-target settings: [$(texts V2-settings | cut -c1-500)]"
shot V2-settings
targets V2-settings
back 2 >/dev/null 2>&1
sleep 3

say "4: the floating bar - watch it appear, second by second"
echo "-- the accessibility service as the device has it: [$(r "settings get secure enabled_accessibility_services" | tr -d '\r')] enabled=[$(r "settings get secure accessibility_enabled" | tr -d '\r')]"
r "dumpsys accessibility" | grep -aiE 'Enabled services|Bound services|Crashed services' | head -6 | sed 's/^/   /'
ensure
echo "-- SYSTEM_ALERT_WINDOW as the device has it: [$(r "appops get $PKG SYSTEM_ALERT_WINDOW" | tr '\n' ' ')]"
# it is an appops permission, not a runtime one: pm grant does nothing for it
r "appops set $PKG SYSTEM_ALERT_WINDOW allow" >/dev/null 2>&1
echo "-- after granting: [$(r "appops get $PKG SYSTEM_ALERT_WINDOW" | tr '\n' ' ')]"
# the bar is built when the app arms it, so the app is restarted after the grant
echo "-- restarting the app so it reads the grant on a fresh start"
r "am force-stop $PKG" >/dev/null 2>&1
sleep 3
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 10
dump R1-restarted >/dev/null 2>&1
echo "-- after the restart: [$(texts R1-restarted | cut -c1-400)]  alive: [$(alive)]"
shot R1-restarted
dump F0-home >/dev/null 2>&1
echo "-- the home screen before pressing: [$(texts F0-home | cut -c1-400)]"
for round in 1 2; do
  ensure
  dump "F$round-home" >/dev/null 2>&1
  xy=$(python3 - "$OUT/ui/F$round-home.xml" "$round" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
hits = []
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    tx = re.search(r'\btext="([^"]*)"', t)
    if not b or not tx or 'تفعيل' not in tx.group(1): continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    hits.append(((x1+x2)//2, (y1+y2)//2))
hits.sort(key=lambda p: p[1])
idx = int(sys.argv[2]) - 1
if idx < len(hits):
    print('%d %d' % hits[idx])
PYT
)
  if [ -z "$xy" ]; then echo "-- round $round: no تفعيل button on the screen"; break; fi
  echo "-- round $round: pressing تفعيل at $xy"
  r "logcat -c" >/dev/null 2>&1
  adb shell input tap $xy >/dev/null 2>&1
  sleep 1
  adb shell uiautomator dump /sdcard/d.xml >/dev/null 2>&1
  adb pull /sdcard/d.xml "$OUT/ui/F$round-1s.xml" >/dev/null 2>&1
  adb exec-out screencap -p > "$OUT/shots/F$round-1s.png" 2>/dev/null
  echo "-- one second later the screen is: [$(texts "F$round-1s" | cut -c1-500)]"
  echo "-- one second later the app's windows:"
  r "dumpsys window windows" | grep -aiE "Window #|mOwnerUid" | grep -ai vudzy | head -8 | sed 's/^/   /'
  echo "-- every vudzyacc line after the tap, unfiltered:"
  r "logcat -d -v threadtime" | grep -a 'vudzyacc' | tail -120 | sed 's/^/   /'
  echo "-- the vudzyacc lines that name the package:"
  r "logcat -d -v threadtime" | grep -a 'vudzyacc' | grep -a "$PKG" | tail -60 | sed 's/^/   /'
  echo "-- the log around the tap, for the bar itself:"
  r "logcat -d -v threadtime" | grep -aiE 'vudzyacc|WindowManager|BadToken|TYPE_ACCESSIBILITY|permission denial|Exception' | tail -60 | sed 's/^/   /'
  echo "-- any line naming the package:"
  r "logcat -d -v threadtime" | grep -ai 'com.mandor.vudzyclicker' | tail -30 | sed 's/^/   /'
  echo "-- the windows after the tap, package and overlay only:"
  r "dumpsys window" | grep -aiE 'vudzy|accessibility overlay' | head -20 | sed 's/^/   /'
  echo "-- the toast text, if any:"
  r "logcat -d" | grep -aiE 'Toast|شريط|الشريط|تفعيل' | tail -6 | sed 's/^/   /'
  if texts "F$round-3s" | grep -qaE 'Accessibility|إمكانية الوصول'; then
    echo "-- the app sent us to the system accessibility screen; turning the service on again and coming back"
    r "settings put secure enabled_accessibility_services $PKG/$PKG.ClickService" >/dev/null 2>&1
    r "settings put secure accessibility_enabled 1" >/dev/null 2>&1
    sleep 4
    r "dumpsys accessibility" | grep -aiE 'Enabled services|Bound services|Crashed services' | head -6 | sed 's/^/   /'
    echo "-- the full FATAL EXCEPTION trace after the retry:"
    r "logcat -d -v threadtime" | grep -a -B5 -A40 "FATAL EXCEPTION" | head -70 | sed 's/^/   /'
    r "logcat -d -b crash" | grep -aiE -A18 'ClickService' | head -24 | sed 's/^/   /'
    back 1 >/dev/null 2>&1; sleep 3
    ensure; dump "F$round-back" >/dev/null 2>&1
    echo "-- back in the app: [$(texts "F$round-back" | cut -c1-300)]"
    shot "F$round-back"
  fi
  sleep 3
  dump "F$round-3s" >/dev/null 2>&1
  echo "-- three seconds later: [$(texts "F$round-3s" | cut -c1-500)]"
  shot "F$round-3s"
  echo "-- the windows at three seconds:"
  r "dumpsys window windows" | grep -aiE "Window #" | grep -ai vudzy | head -6 | sed 's/^/   /'
  if r "dumpsys window windows" | grep -ai 'vudzy' | grep -qavE 'MainActivity|ScreenDecor'; then
    echo "-- a second vudzy window is up: the bar is there"
    break
  fi
  echo "-- round $round: no bar window yet; going back and trying the other تفعيل"
  back 2 >/dev/null 2>&1
  sleep 3
done

say "5: if the bar is up, the 700ms press and the quick double tap"
dump G0 >/dev/null 2>&1
echo "-- the counter before: [$(texts G0 | grep -oE 'الدوسات في الجلسة[^|]*|[0-9٠-٩]+ دوسة' | head -3 | tr '\n' ' ')]"
barxy=$(r "dumpsys window windows" | grep -ai vudzy | grep -aiv MainActivity | grep -aoE 'Window\{[^}]*\}' | head -1)
echo "-- the bar window: [$barxy]"
adb shell input swipe 540 960 540 960 700 >/dev/null 2>&1
sleep 2
dump G1-armed >/dev/null 2>&1
echo "-- after the 700ms press: [$(texts G1-armed | cut -c1-400)]"
shot G1-armed
adb shell input tap 540 960 >/dev/null 2>&1
adb shell input tap 540 960 >/dev/null 2>&1
sleep 3
dump G2-double >/dev/null 2>&1
echo "-- after two quick taps: [$(texts G2-double | cut -c1-400)]"
echo "-- the counter after: [$(texts G2-double | grep -oE 'الدوسات في الجلسة[^|]*|[0-9٠-٩]+ دوسة' | head -3 | tr '\n' ' ')]"
shot G2-double
echo "-- the app's own log lines after the taps:"
r "logcat -d" | grep -aiE 'vudzyclicker|ClickService' | tail -20 | sed 's/^/   /'

say "5a: the two lines that matter"
echo "-- arming on connect: [$(r "logcat -d -v threadtime" | grep -a 'vudzyacc' | grep -a 'arming on connect' | tail -2 | sed 's/^/ /')]"
echo "-- bar attached: [$(r "logcat -d -v threadtime" | grep -a 'vudzyacc' | grep -a 'bar attached' | tail -2 | sed 's/^/ /')]"
echo "-- the overlay window in dumpsys: [$(r "dumpsys window" | grep -aiE 'vudzy|overlay' | grep -aiv MainActivity | head -4 | tr '\n' ' ')]"

say "5b: every vudzyacc line this run produced"
r "logcat -d -v threadtime" | grep -a 'vudzyacc' | sed 's/^/   /'
echo "-- how many vudzyacc lines: [$(r "logcat -d -v threadtime" | grep -ac 'vudzyacc')]"

say "6: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
r "logcat -d -b crash" | tail -30 | sed 's/^/   /'

say "7: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
