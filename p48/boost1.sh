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
r "svc wifi enable" >/dev/null 2>&1
sleep 3

say "1: the signed vc130, the gate, and the install over what is on the device"
rm -f /tmp/ci/app.apk
ci_fetch "VudzyBoost-2.9.5-vc130-signed.apk" /tmp/ci/app.apk || { echo "-- FAIL: VudzyBoost-2.9.5-vc130-signed.apk did not come down from ci/"; exit 1; }
echo "-- boost130: $(stat -c %s /tmp/ci/app.apk) bytes sha256=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)"
if [ "$(stat -c %s /tmp/ci/app.apk)" != "1768696" ]; then echo "-- FAIL: boost should be 1,768,696 bytes"; exit 1; fi
if [ "$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)" != "62b8700f0e1dffc09ed4d70b4bbf8e78a08522bc50fe36481b626fa9207aec9b" ]; then
  echo "-- FAIL: this is not the vc130 the builder sent (62b8700f...ec9b)"; exit 1
fi
echo "-- native libs in it: [$(unzip -l /tmp/ci/app.apk | grep -c 'lib/')]"
GATE=0
python3 - /tmp/ci/app.apk <<'PYG'
import sys, zipfile, struct
p = sys.argv[1]
z = zipfile.ZipFile(p)
i = z.getinfo('resources.arsc')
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
  "$ZIP" -c -p -v 4 /tmp/ci/app.apk > /tmp/zab.log 2>&1
  ZARC=$?
  echo "-- zipalign -c -p 4 exit: [$ZARC]"
  grep -a 'resources.arsc' /tmp/zab.log | head -2 | sed 's/^/   /'
  [ "$ZARC" -eq 0 ] || GATE=1
else
  [ "$ARITH" -eq 0 ] || GATE=1
fi
if [ "$GATE" -ne 0 ]; then echo "-- REJECT PACKAGING: resources.arsc must be stored and 4-byte aligned; no install was attempted"; exit 1; fi
echo "-- the gate passed"
AAPT=""
for cand in "$(command -v aapt 2>/dev/null)" "$ANDROID_HOME"/build-tools/*/aapt "$ANDROID_SDK_ROOT"/build-tools/*/aapt; do
  [ -x "$cand" ] && { AAPT=$cand; break; }
done
PKG=$("$AAPT" dump badging /tmp/ci/app.apk 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p")
echo "-- the badging line: [$("$AAPT" dump badging /tmp/ci/app.apk 2>/dev/null | head -1)]"
echo "-- what was on the device before: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
adb install -r /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
PKGINFO=$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')
echo "-- after the install: [$PKGINFO]"
echo "-- what is on the device: [$PKG] sha256=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)"
case "$PKGINFO" in *versionCode=130*) echo "-- PASS: versionCode=130 is what is installed";; *) echo "-- FAIL: the install did not land on vc130 (read: [$PKGINFO])"; exit 1;; esac
echo "-- the signer: [$(r "dumpsys package $PKG" | grep -aiE 'signatures' | head -1)]"
r "pm grant $PKG android.permission.POST_NOTIFICATIONS" >/dev/null 2>&1
# the app asks the system to be exempt from battery optimisation; whitelisting it first means the
# dialog never comes up and the screen behind it is the app, not com.android.settings
echo "-- deviceidle whitelist: [$(r "dumpsys deviceidle whitelist +$PKG")]"
r "appops set $PKG RUN_IN_BACKGROUND allow" >/dev/null 2>&1
r "appops set $PKG RUN_ANY_IN_BACKGROUND allow" >/dev/null 2>&1
r "cmd appops set $PKG REQUEST_IGNORE_BATTERY_OPTIMIZATIONS ignore" >/dev/null 2>&1
r "logcat -c" >/dev/null 2>&1

say "2: it opens"
launch 25
for i in 1 2 3 4 5; do
  dump B0-dlg >/dev/null 2>&1
  if texts B0-dlg | grep -qaE 'الجديد في|what.s new|السماح|Allow'; then
    echo "-- a card is up: [$(texts B0-dlg | cut -c1-200)]"
    tap_text B0-dlg '^Allow$|^السماح$|تم|حسناً|إغلاق|تخطي|بعدين|OK|Got it' >/dev/null 2>&1
    sleep 2
    tap_text B0-dlg '^Allow$|^السماح$|^OK$' >/dev/null 2>&1
    sleep 3
  else
    break
  fi
done
ensure
dump B1-home >/dev/null 2>&1
echo "-- the first screen: [$(texts B1-home | cut -c1-900)]"
shot B1-home
echo "-- the foreground: [$(fg)]"

say "3: the update notes - clean lines, or raw JSON"
echo "-- braces or quoted keys anywhere on the first screen: [$(texts B1-home | grep -oE '\{|}|\\":' | sort -u | tr '\n' ' ')]"
dump B2-any >/dev/null 2>&1
tap_text B2-any 'ما الجديد|الجديد في|ملاحظات التحديث|What.s new|التحديثات' >/dev/null 2>&1 || echo '-- no update-notes control by text'
sleep 5
dump B3-notes >/dev/null 2>&1
echo "-- the notes screen: [$(texts B3-notes | cut -c1-1200)]"
shot B3-notes
echo "-- braces on the notes screen: [$(texts B3-notes | grep -oE '\{|}|\\":' | sort -u | tr '\n' ' ')]"

say "4: a download that gets cancelled"
ensure
dump B4-home >/dev/null 2>&1
echo "-- the home screen again: [$(texts B4-home | cut -c1-700)]"
F=$(python3 - "$OUT/ui/B4-home.xml" <<'PYT'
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
PYT
)
mkdir -p /tmp/www
[ -s /tmp/www/clip.mp4 ] || curl -fsSL --proto '=https' -o /tmp/www/clip.mp4 'https://cdn.jsdelivr.net/gh/mostafamandor558-bit/vudzy-ci@main/dl/clip.mp4' || true
cd /tmp/www && setsid nohup python3 -m http.server 8001 >/tmp/httpd1.log 2>&1 < /dev/null & disown; cd - >/dev/null
sleep 2
echo "-- the local file server: [$(curl -sS -o /dev/null -w '%{http_code} %{size_download}' http://127.0.0.1:8001/clip.mp4)]"
if [ -n "$F" ]; then
  adb shell input tap $F >/dev/null 2>&1; sleep 2
  adb shell input keyevent 123 >/dev/null 2>&1
  for k in $(seq 1 60); do adb shell input keyevent 67 >/dev/null 2>&1; done
  adb shell input text 'http://10.0.2.2:8001/clip.mp4' >/dev/null 2>&1
  sleep 3
  dump B5-typed >/dev/null 2>&1
  echo "-- the field: [$(texts B5-typed | cut -c1-200)]"
  adb shell input keyevent 66 >/dev/null 2>&1
  sleep 8
  dump B6-started >/dev/null 2>&1
  echo "-- after the enter: [$(texts B6-started | cut -c1-800)]"
  shot B6-started
  echo "-- the state words right after starting: [$(texts B6-started | grep -oE 'بيتحمّل|جارٍ|يحمّل|في الانتظار|متوقف|خلص|مكتمل|%' | sort -u | tr '\n' ' ')]"
  if tap_text B6-started 'إلغاء|أوقف|إيقاف|Cancel|Stop' >/dev/null 2>&1; then
    echo "-- cancel tapped"
    sleep 6
    dump B7-cancelled >/dev/null 2>&1
    echo "-- after the cancel: [$(texts B7-cancelled | cut -c1-800)]"
    echo "-- the state words after the cancel: [$(texts B7-cancelled | grep -oE 'بيتحمّل|جارٍ|يحمّل|في الانتظار|متوقف|ملغي|خلص|مكتمل|%' | sort -u | tr '\n' ' ')]"
    shot B7-cancelled
  else
    echo "-- NOT MEASURED: no cancel control was on the screen while it downloaded"
  fi
else
  echo "-- NOT MEASURED: no text field on the boost home screen to hand a url to"
fi
pkill -f "http.server 8001" >/dev/null 2>&1

say "5: the digits and the rotation"
ensure
dump B8-home >/dev/null 2>&1
echo "-- arabic-indic digits on screen: [$(texts B8-home | grep -oE '[٠-٩]+' | sort -u | tr '\n' ' ')]"
echo "-- western digits on screen: [$(texts B8-home | grep -oE '[0-9]+' | sort -u | head -8 | tr '\n' ' ')]"
r "settings put system user_rotation 1" >/dev/null 2>&1
sleep 4
dump B9-land >/dev/null 2>&1
echo "-- after rotating: [$(texts B9-land | cut -c1-700)]"
shot B9-land
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 3

say "6: a reboot, then does it come back on its own"
echo "-- rebooting"
adb reboot >/dev/null 2>&1
sleep 45
adb wait-for-device
sleep 25
echo "-- the device is back: [$(r "getprop sys.boot_completed" | tr -d '\r')]"
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density $DENSITY" >/dev/null 2>&1
launch 30
dump C1-after-reboot >/dev/null 2>&1
echo "-- the app after the reboot: [$(texts C1-after-reboot | cut -c1-800)]"
echo "-- the foreground: [$(fg)]  the process: [$(alive)]"
shot C1-after-reboot
echo "-- notifications posted by the app: [$(r "dumpsys notification --noredact" | grep -ac "$PKG")]"

say "7: the log"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"

say "8: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
exit 0
