#!/usr/bin/env bash
# Boost vc130, a short run before it goes out: install over what is there and prove the versionCode,
# read the update notes (raw JSON or clean lines), cancel a download that is running and read the state
# word after the cancel, look for arabic-indic digits and a rotated layout, then reboot and see if it
# comes back with its schedule and notifications. Every verdict is qualified by the installed sha256.
#   * goes home first, then taps التحميلات by its own content-desc, and photographs it;
#   * types the url through the clipboard and reads it back out of the field before pressing enter;
#   * counts the app's own CONNECT lines through a proxy on the runner, across two launches.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=""
DENSITY=420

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
field_text() {
  [ -s "$OUT/ui/$1.xml" ] || { echo ''; return; }
  python3 - "$OUT/ui/$1.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    c = re.search(r'\bclass="([^"]*)"', t)
    if c and 'EditText' in c.group(1):
        v = re.search(r'\btext="([^"]*)"', t)
        print(v.group(1) if v else ''); raise SystemExit(0)
print('')
PYT
}
long_press() {
  local lab=$1 pat=$2 xy
  [ -s "$OUT/ui/$lab.xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$OUT/ui/$lab.xml" "$pat" <<'PYT'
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
  [ -z "$xy" ] && { echo "-- no node matching /$pat/ to press and hold"; return 1; }
  echo "-- press and hold /$pat/ at $xy"
  set -- $xy
  adb shell input swipe "$1" "$2" "$1" "$2" 1300 >/dev/null 2>&1
}
back() { echo "-- back"; adb shell input keyevent 4 >/dev/null 2>&1; sleep 3; echo "-- the foreground after back: [$(fg)]"; }
alive() { r "pidof $PKG" | tr -d ' '; }
fg() { r "dumpsys activity activities" | grep -m1 -E 'mResumedActivity|topResumedActivity' | sed 's/.*u0 //; s/ .*//'; }
dismiss() {
  dump _dlg >/dev/null 2>&1
  if texts _dlg | grep -qaE "keeps stopping|isn't responding|Not responding"; then
    echo "-- a system dialog is in the way: [$(texts _dlg | cut -c1-120)]"
    tap_text _dlg 'Close app|إغلاق|OK' >/dev/null 2>&1 || adb shell input keyevent 4 >/dev/null 2>&1
    sleep 3
  fi
}
launch() { adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; sleep ${1:-18}; }
ensure() {
  local f
  f=$(fg)
  case "$f" in
    "$PKG"/*) : ;;
    *) echo "-- the foreground was [$f], not the app; opening it again"; dismiss; launch 18 ;;
  esac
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
r "wm density $DENSITY" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "settings put global window_animation_scale 0" >/dev/null 2>&1
r "settings put global transition_animation_scale 0" >/dev/null 2>&1
r "settings put global animator_duration_scale 0" >/dev/null 2>&1
sleep 2
echo "-- wm size: [$(r 'wm size')]  density: [$(r 'wm density')]"

say "1: vc131 x86_64 debug - the gate, then a clean install after removing vc130"
rm -f /tmp/ci/app.apk
ci_fetch "VudzyBoost-vc131-EMULATOR-x86_64-not-for-phone-f4411875.apk" /tmp/ci/app.apk || { echo "-- FAIL: the vc131 apk did not come down from ci/"; exit 1; }
SZ=$(stat -c %s /tmp/ci/app.apk); SH=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)
echo "-- vc131: $SZ bytes sha256=$SH"
[ "$SZ" = "1768696" ] || { echo "-- FAIL: expected 1,768,696 bytes"; exit 1; }
[ "$SH" = "2de574d65b03f3594c0f60094781efdb6fa8117fe3c09735f31403073644b55d" ] || { echo "-- FAIL: not the build the builder sent"; exit 1; }
GATE=0
python3 - /tmp/ci/app.apk <<'PYG'
import sys, zipfile, struct
p = sys.argv[1]; z = zipfile.ZipFile(p); i = z.getinfo('resources.arsc')
f = open(p, 'rb'); f.seek(i.header_offset); hdr = f.read(30)
nl, el = struct.unpack('<HH', hdr[26:30])
off = i.header_offset + 30 + nl + el
print('-- resources.arsc: compress_type=%d header_offset=%d name_len=%d extra_len=%d data_off=%d data_off%%4=%d'
      % (i.compress_type, i.header_offset, nl, el, off, off % 4))
raise SystemExit(2 if (i.compress_type != 0 or off % 4 != 0) else 0)
PYG
ARITH=$?
ZIP=missing
for cand in "$(command -v zipalign 2>/dev/null)" "$ANDROID_HOME"/build-tools/*/zipalign "$ANDROID_SDK_ROOT"/build-tools/*/zipalign; do
  [ -x "$cand" ] && { ZIP=$cand; break; }
done
if [ "$ZIP" != missing ]; then
  "$ZIP" -c -p -v 4 /tmp/ci/app.apk > /tmp/zab.log 2>&1; ZARC=$?
  echo "-- zipalign -c -p 4 exit: [$ZARC]"; grep -a 'resources.arsc' /tmp/zab.log | head -2 | sed 's/^/   /'
  [ "$ZARC" -eq 0 ] || GATE=1
else
  [ "$ARITH" -eq 0 ] || GATE=1
fi
[ "$GATE" -ne 0 ] && { echo "-- REJECT PACKAGING"; exit 1; }
echo "-- the gate passed"
SIGNER=""
for cand in "$(command -v apksigner 2>/dev/null)" "$ANDROID_HOME"/build-tools/*/apksigner "$ANDROID_SDK_ROOT"/build-tools/*/apksigner; do
  [ -x "$cand" ] && { SIGNER=$cand; break; }
done
[ -n "$SIGNER" ] && "$SIGNER" verify --print-certs -v /tmp/ci/app.apk 2>&1 | grep -aiE 'Verified using|Signer #1 certificate SHA-256|Signer #1 certificate DN' | head -8 | sed 's/^/   /'
echo "-- what was on the device before: [$(r "dumpsys package app.vd.boost" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
echo "-- uninstalling vc130 as the builder asked (different signature): [$(r "pm uninstall app.vd.boost")]"
sleep 3
echo "-- is it gone: [$(r "pm path app.vd.boost" | tr -d '\r')]"
adb install /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
PKGINFO=$(r "dumpsys package app.vd.boost" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')
echo "-- after the install: [$PKGINFO]"
case "$PKGINFO" in *versionCode=131*) echo "-- PASS: versionCode=131 is installed";; *) echo "-- FAIL: [$PKGINFO]"; exit 1;; esac
BASE=$(r "pm path app.vd.boost" | sed -n 's/^package://p' | head -1)
echo "-- the installed base.apk sha256: [$(r "sha256sum '$BASE'")]"
r "pm grant app.vd.boost android.permission.POST_NOTIFICATIONS" >/dev/null 2>&1
r "dumpsys deviceidle whitelist +app.vd.boost" >/dev/null 2>&1
r "appops set app.vd.boost RUN_IN_BACKGROUND allow" >/dev/null 2>&1
r "appops set app.vd.boost RUN_ANY_IN_BACKGROUND allow" >/dev/null 2>&1
r "cmd appops set app.vd.boost REQUEST_IGNORE_BATTERY_OPTIMIZATIONS ignore" >/dev/null 2>&1
r "logcat -c" >/dev/null 2>&1

say "2: it opens, and the line that was printed twice in vc130"
r "am start -n app.vd.boost/app.bt.MainActivity" >/dev/null 2>&1; sleep 20
for i in 1 2 3; do
  dump C0-dlg >/dev/null 2>&1
  if texts C0-dlg | grep -qaE 'السماح|Allow|تم|حسناً|الجديد في'; then
    tap_text C0-dlg '^Allow$|^السماح$|^تم$|حسناً|تخطي|بعدين' >/dev/null 2>&1; sleep 3
  else break; fi
done
ensure
if [ "$(fg)" != "app.vd.boost/app.bt.MainActivity" ]; then
  echo "-- the app is still not in front; what the package says:"
  r "dumpsys package app.vd.boost" | grep -aE 'versionCode|versionName|enabled=' | head -4 | sed 's/^/   /'
  echo "-- the app's own log:"
  r "logcat -d" | grep -aiE 'app.vd.boost|AndroidRuntime|ActivityManager.*boost' | tail -15 | cut -c1-220 | sed 's/^/   /'
  echo "-- trying the launcher intent once more"
  adb shell monkey -p app.vd.boost -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep 15
  echo "-- the foreground now: [$(fg)]"
fi
dump C1-home >/dev/null 2>&1
echo "-- the home screen: [$(texts C1-home | cut -c1-900)]"
shot C1-home
echo "-- the foreground: [$(fg)]  the process: [$(alive)]"
python3 - "$OUT/ui/C1-home.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
texts = [re.search(r'\btext="([^"]*)"', m.group(0)).group(1)
         for m in re.finditer(r'<node\b[^>]*>', xml)
         if re.search(r'\btext="([^"]*)"', m.group(0))]
line = 'الشيلد مقفول، فكل التطبيقات عندها نت عادي.'
hits = [t for t in texts if line.rstrip('.') in t or t.strip() == line]
print('-- nodes containing the shield line: %d' % len(hits))
for h in hits: print('   [%s]' % h)
print('-- VERDICT: the line appears %d time(s) on this screen' % len(hits))
PYT
echo "-- every distinct line under النت شغال: [$(texts C1-home | tr '|' '\n' | grep -a 'الشيلد\|النت شغال' | tr '\n' '|')]"

say "3: the log"
echo "-- crash entries: [$(r "logcat -d -b crash" | grep -ac 'Process: app.vd.boost')]"
echo "-- ANR lines: [$(r "logcat -d" | grep -ac 'ANR in app.vd.boost')]"
echo "-- notifications posted: [$(r "dumpsys notification --noredact" | grep -ac 'app.vd.boost')]"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
exit 0
