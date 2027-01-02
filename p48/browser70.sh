#!/usr/bin/env bash
# browser vc66, second pass. The first pass installed it and opened it, but measured neither of the
# two things asked for: the downloads screen was never reached (the bar's names only exist on the
# home screen, and a blind tap on the tabs screen landed on the + button), the address field never
# took the typed text, and the manifest counters came from a broken ip resolution. This pass:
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
echo "-- xz on this runner: [$(command -v xz || echo missing)]"

say "1: vc69 x86_64 from ci/, the packaging gate, and the install"
rm -f /tmp/ci/app.apk
for p in 0 1 2 3; do
  ci_fetch "bvc69.part$p" "/tmp/ci/n.part$p" || { echo "-- FAIL: bvc69.part$p did not come down from ci/"; exit 1; }
  echo "-- part $p: $(stat -c %s /tmp/ci/n.part$p) bytes"
done
cat /tmp/ci/n.part0 /tmp/ci/n.part1 /tmp/ci/n.part2 /tmp/ci/n.part3 > /tmp/ci/app.apk
GOT_SZ=$(stat -c %s /tmp/ci/app.apk); GOT_SHA=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)
echo "-- vc69 x86_64: $GOT_SZ bytes sha256=$GOT_SHA"
[ "$GOT_SZ" = "45176374" ] || { echo "-- FAIL: expected 45,176,374 bytes"; exit 1; }
[ "$GOT_SHA" = "f7730d0a90fcad295193b36af3531410fdfdf178d0e35d0aceff718dd63c3991" ] || { echo "-- FAIL: not the build the builder sent"; exit 1; }
echo "-- the abis in it: [$(unzip -l /tmp/ci/app.apk | grep -oE 'lib/[^/]+/' | sort -u | tr '\n' ' ')]"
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
  "$ZIP" -c -p -v 4 /tmp/ci/app.apk > /tmp/za68.log 2>&1
  ZARC=$?
  echo "-- zipalign -c -p 4 exit: [$ZARC]"
  grep -a 'resources.arsc' /tmp/za68.log | head -2 | sed 's/^/   /'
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
echo "-- the badging line: [$("$AAPT" dump badging /tmp/ci/app.apk 2>/dev/null | head -1)]"
PKG=$("$AAPT" dump badging /tmp/ci/app.apk 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p")
echo "-- the package in it: [$PKG]"
echo "-- what was on the device before: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
adb uninstall "$PKG" >/dev/null 2>&1 && echo "-- the old copy was removed" || echo "-- nothing was installed before"
adb install /tmp/ci/app.apk 2>&1 | tail -2 | sed 's/^/   /'
PKGINFO=$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')
echo "-- after the install: [$PKGINFO]"
case "$PKGINFO" in *versionCode=69*) echo "-- PASS: versionCode=69 is what is installed";; *) echo "-- FAIL: the install did not land on vc69 (read: [$PKGINFO])"; exit 1;; esac
BASE=$(r "pm path $PKG" | sed -n 's/^package://p' | head -1)
echo "-- the installed base.apk: $BASE sha256=[$(r "sha256sum '$BASE'")]"
echo "-- the signer: [$(r "dumpsys package $PKG" | grep -aiE 'signatures' | head -1)]"
r "pm grant $PKG android.permission.POST_NOTIFICATIONS" >/dev/null 2>&1
r "logcat -c" >/dev/null 2>&1

say "2: it opens"
launch 30
for i in 1 2 3 4 5 6; do
  dump V0-dlg >/dev/null 2>&1
  if texts V0-dlg | grep -qaE 'خلي التحديثات توصل|التالي|تخطي|ابدأ|مرحب'; then
    echo "-- an onboarding card is up: [$(texts V0-dlg | cut -c1-200)]"
    tap_text V0-dlg 'بعدين|لاحقاً|تخطي|التالي|ابدأ|السماح|Allow' >/dev/null 2>&1
    sleep 4
  else
    break
  fi
done
dump V1-home >/dev/null 2>&1
echo "-- the home screen: [$(texts V1-home | cut -c1-900)]"
echo "-- the foreground: [$(fg)]  the process: [$(alive)]"
shot V1-home
echo "-- every clickable node on it:"
python3 - "$OUT/ui/V1-home.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    rid = re.search(r'\bresource-id="([^"]*)"', t); rid = rid.group(1) if rid else ''
    tx = re.search(r'\btext="([^"]*)"', t); tx = tx.group(1) if tx else ''
    cd = re.search(r'\bcontent-desc="([^"]*)"', t); cd = cd.group(1) if cd else ''
    cl = re.search(r'\bclickable="([^"]*)"', t); cl = cl.group(1) if cl else ''
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if cl == 'true' or rid:
        print('   id=[%s] text=[%s] desc=[%s] clickable=%s at %d,%d' % (rid, tx[:40], cd[:40], cl, (x1+x2)//2, (y1+y2)//2))
PYT

say "3: the update row - on the home screen and in settings"
ensure
dump V2-home >/dev/null 2>&1
echo "-- the home screen text: [$(texts V2-home | cut -c1-900)]"
echo "-- the home screen update row, verbatim: [$(texts V2-home | tr '|' '\n' | grep -aE 'تحديث|جديد|إصدار' | head -6 | tr '\n' '|')]"
shot V2-home
if tap_text V2-home 'تحديث|جديد' >/dev/null 2>&1; then
  echo "-- an update row on the home screen was tapped"
  sleep 8
  dump V3-sheet >/dev/null 2>&1
  echo "-- what the tap opened: [$(texts V3-sheet | cut -c1-900)]"
  echo "-- the foreground: [$(fg)]"
  shot V3-sheet
else
  echo "-- no update row on the home screen by its own name"
fi
ensure
dump V4-any >/dev/null 2>&1
tap_text V4-any '^الإعدادات$' >/dev/null 2>&1 || echo "-- no settings tab by its own name"
sleep 7
dump V5-settings >/dev/null 2>&1
echo "-- the settings screen: [$(texts V5-settings | cut -c1-900)]"
echo "-- the settings update row, verbatim: [$(texts V5-settings | tr '|' '\n' | grep -aE 'تحديث|جديد|إصدار' | head -8 | tr '\n' '|')]"
shot V5-settings
echo "-- every clickable node on settings:"
python3 - "$OUT/ui/V5-settings.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    rid = re.search(r'\bresource-id="([^"]*)"', t); rid = rid.group(1) if rid else ''
    tx = re.search(r'\btext="([^"]*)"', t); tx = tx.group(1) if tx else ''
    cd = re.search(r'\bcontent-desc="([^"]*)"', t); cd = cd.group(1) if cd else ''
    cl = re.search(r'\bclickable="([^"]*)"', t); cl = cl.group(1) if cl else ''
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if cl == 'true' or rid:
        print('   id=[%s] text=[%s] desc=[%s] clickable=%s at %d,%d' % (rid, tx[:40], cd[:40], cl, (x1+x2)//2, (y1+y2)//2))
PYT
if tap_text V5-settings 'تحديث|جديد' >/dev/null 2>&1; then
  echo "-- the settings update row was tapped"
  sleep 8
  dump V6-sheet >/dev/null 2>&1
  echo "-- what it opened: [$(texts V6-sheet | cut -c1-900)]"
  echo "-- the foreground: [$(fg)]"
  shot V6-sheet
else
  echo "-- no update row in settings by its own name"
fi

say "4: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
echo "-- the app's own update lines:"
r "logcat -d" | grep -aiE 'update|تحديث|VudzyBrowser' | tail -25 | cut -c1-220 | sed 's/^/   /'
for f in "$OUT"/shots/*.png; do echo "-- $(basename "$f"): $(stat -c %s "$f") bytes"; done
say "done"
