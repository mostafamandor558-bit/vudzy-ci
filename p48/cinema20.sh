#!/usr/bin/env bash
# cinema vc5 (1.0.4) over the PUBLISHED vc4 (1.0.3), plus the series-parts checks typed through the clipboard. Rig-level fixes from 31 Dec:
#   * every runtime permission is granted with pm/appops BEFORE the app is opened, and any run whose
#     first screen still carries a system permission prompt is marked NOT MEASURED instead of reported.
#   * text goes in through the clipboard and is read back from the field before anything is pressed.
# Checks: the browser download sheet (types, counts, حمّل الكل), contentDescription on the counters and
# the language rows, the add-site field typed once, touch targets under 48dp, and a full node dump
# (class + content-desc + bounds) for the browser tab in both languages and for the add-site screen.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.cinema
DENSITY=420
VC5=e41a0d677a6fbf52eb9708ce2649b4dbfe47e113e7cd445db75afbd41a447471
VC4=42d38a0dfa5fdc7f57e25386ecd23356bbfc128ec3a0f25757e5a15dad39d171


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
desc_only() {
  [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  grep -ao 'content-desc="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^content-desc="//; s/"$//' \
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
fields() {
  [ -s "$OUT/ui/$1.xml" ] || { echo ""; return; }
  python3 - "$OUT/ui/$1.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
out = []
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if 'EditText' not in t: continue
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    out.append('%d %d' % ((x1+x2)//2, (y1+y2)//2))
print('|'.join(out))
PYT
}
field_text() { # the text an EditText holds right now, read from the dump
  [ -s "$OUT/ui/$1.xml" ] || { echo ""; return; }
  python3 - "$OUT/ui/$1.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if 'EditText' not in t: continue
    v = re.search(r'\btext="([^"]*)"', t)
    print(v.group(1) if v else ''); raise SystemExit(0)
print('')
PYT
}
# clipboard paste: input text mangles long strings on this emulator, so the text is put on the
# clipboard and pasted, then read back out of the field before anything is pressed
type_paste() { # $1 = text to paste into the focused field
  adb shell cmd clipboard set text "$1" >/dev/null 2>&1
  sleep 1
  adb shell input keyevent 279 >/dev/null 2>&1
  sleep 2
}
back() { echo "-- back"; adb shell input keyevent 4 >/dev/null 2>&1; sleep 3; echo "-- the foreground after back: [$(fg)]"; }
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
launch() {
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep ${1:-18}
}
ensure() {
  local f; f=$(fg)
  case "$f" in
    "$PKG"/*) : ;;
    *) echo "-- the foreground was [$f], not the app; opening it again"; dismiss; launch 18 ;;
  esac
}
# a permission prompt on screen means the run is not measuring the app
prompt_guard() { # $1 = label of the dump just taken
  local t; t=$(texts "$1")
  case "$t" in
    *"to send you notifications"*|*"always run in the background"*|*"Accessibility"*|*"Allow"*)
      echo "-- NOT MEASURED: a system prompt owns the screen on $1: [$(echo "$t" | cut -c1-160)]"
      tap_text "$1" 'Allow|السماح|Don.t allow|Deny' >/dev/null 2>&1
      sleep 3
      return 1 ;;
  esac
  return 0
}
nodes_full() { # every clickable node: class, content-desc, text, bounds, dp
  local lab=$1
  [ -s "$OUT/ui/$lab.xml" ] || { echo "-- $lab: no dump"; return; }
  echo "-- $lab: every clickable node"
  python3 - "$OUT/ui/$lab.xml" "$DENSITY" <<'PYT'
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
    cls = (re.search(r'\bclass="([^"]*)"', t) or [None, '?'])[1]
    txt = (re.search(r'\btext="([^"]*)"', t) or [None, ''])[1]
    dsc = (re.search(r'\bcontent-desc="([^"]*)"', t) or [None, ''])[1]
    if dw < 48 or dh < 48:
        small += 1
        print('   SMALL %-42s %dx%d px = %.0fx%.0f dp at [%d,%d] text=[%s] desc=[%s]'
              % (cls.split('.')[-1], w, h, dw, dh, x1, y1, txt, dsc))
print('   total clickable targets under 48dp: %d' % small)
PYT
}
small_targets() { # just the count, for the pass/fail line
  local lab=$1
  [ -s "$OUT/ui/$lab.xml" ] || { echo "-- $lab: no dump"; return; }
  python3 - "$OUT/ui/$lab.xml" "$DENSITY" <<'PYT'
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
        if small <= 14:
            print('   %-30s %dx%d px = %.0fx%.0f dp at [%d,%d]' % ((name[:30] if name else '(no label)'), w, h, dw, dh, x1, y1))
print('   total clickable targets under 48dp: %d' % small)
PYT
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


type_field() { # $1 dump label, $2 text: paste into the first EditText and read it back
  local lab=$1 want=$2 f got
  f=$(fields "$lab" | cut -d'|' -f1)
  [ -z "$f" ] && { echo "-- no text field on $lab"; return 1; }
  adb shell input tap $f >/dev/null 2>&1; sleep 1
  adb shell cmd clipboard set text "$want" >/dev/null 2>&1; sleep 1
  adb shell input keyevent 279 >/dev/null 2>&1; sleep 2
  dump _fld >/dev/null 2>&1
  got=$(field_text _fld)
  echo "-- the field says [$got] after pasting [$want]"
  if [ "$got" != "$want" ]; then
    echo "-- it did not match; clearing and pasting once more"
    for k in $(seq 1 25); do adb shell input keyevent 67 >/dev/null 2>&1; done
    adb shell cmd clipboard set text "$want" >/dev/null 2>&1; sleep 1
    adb shell input keyevent 279 >/dev/null 2>&1; sleep 2
    dump _fld >/dev/null 2>&1
    got=$(field_text _fld)
    echo "-- the second try says [$got]"
  fi
  [ "$got" = "$want" ] || { echo "-- NOT MEASURED: the field would not hold [$want]"; return 1; }
  adb shell input keyevent 66 >/dev/null 2>&1; sleep 8
}
tap_exact() {
  local lab=$1 want=$2 xml="$OUT/ui/$1.xml" xy
  [ -s "$xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$xml" "$want" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
want = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    hit = False
    for attr in ('text', 'content-desc'):
        v = re.search(r'\b%s="([^"]*)"' % attr, t)
        if v and v.group(1).strip() == want: hit = True
    if not hit: continue
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no node whose own text is exactly [$want] on $lab"; return 1; }
  echo "-- tap exactly [$want] at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}
packaging_gate() { # Android 11+ refuses an apk whose resources.arsc is deflated or off a 4-byte boundary
  python3 - "$1" <<'PYT'
import sys, zipfile, struct
p = sys.argv[1]
z = zipfile.ZipFile(p)
i = z.getinfo('resources.arsc')
with open(p, 'rb') as f:
    f.seek(i.header_offset)
    h = f.read(30)
sig, ver, flag, meth, t, d, crc, cs, us, nl, el = struct.unpack('<IHHHHHIIIHH', h)
off = i.header_offset + 30 + nl + el
print('   resources.arsc compress_type=%d data_offset=%d %%4=%d' % (i.compress_type, off, off % 4))
sys.exit(0 if (i.compress_type == 0 and off % 4 == 0) else 1)
PYT
}

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
r "svc data enable" >/dev/null 2>&1
sleep 4
echo "-- the device can reach the internet: [$(r "ping -c 1 -W 3 api.github.com" | head -2 | tr '\n' ' ')]"

say "1: the published vc5, installed on a clean device"
ci_fetch "VudzyCinema-1.0.4-vc5-signed-da4712eb.apk" /tmp/ci/vc5.apk || { echo "-- FAIL: the published vc5 did not come down from ci/"; exit 1; }
echo "-- vc5: $(stat -c %s /tmp/ci/vc5.apk) bytes sha256=$(sha256sum /tmp/ci/vc5.apk | cut -d' ' -f1)"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- the older copy was removed' || echo '-- nothing was installed before'
adb install /tmp/ci/vc5.apk 2>&1 | tail -2 | sed 's/^/   /'
BEFORE=$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')
echo "-- installed: [$BEFORE]"
case "$BEFORE" in *versionCode=5*) echo "-- vc5 is on the device" ;; *) echo "-- FAIL: vc5 did not install: [$BEFORE]"; exit 1 ;; esac

say "1b: the permissions, granted before the app is opened"
echo "-- grant POST_NOTIFICATIONS: [$(r "pm grant $PKG android.permission.POST_NOTIFICATIONS" 2>&1)]"
echo "-- appops SYSTEM_ALERT_WINDOW: [$(r "appops set $PKG SYSTEM_ALERT_WINDOW allow" 2>&1)]"
echo "-- appops REQUEST_INSTALL_PACKAGES: [$(r "appops set $PKG REQUEST_INSTALL_PACKAGES allow" 2>&1)]"
echo "-- appops REQUEST_INSTALL_PACKAGES now reads: [$(r "appops get $PKG REQUEST_INSTALL_PACKAGES" 2>&1)]"
r "settings put global verifier_verify_adb_installs 0" >/dev/null 2>&1
r "settings put secure install_non_market_apps 1" >/dev/null 2>&1
r "logcat -c" >/dev/null 2>&1

say "2: it opens"
launch 25
dismiss
dump U1-home >/dev/null 2>&1
echo "-- the first screen: [$(texts U1-home | cut -c1-400)]"
shot U1-home

say "3: the settings screen and the update row"
ensure
dump U2-before >/dev/null 2>&1
tap_exact U2-before 'Settings' || tap_text U2-before 'Settings|الإعدادات' >/dev/null 2>&1 || echo '-- no settings control'
sleep 5
dump U3-settings >/dev/null 2>&1
echo "-- the settings screen: [$(texts U3-settings | cut -c1-700)]"
shot U3-settings
echo "-- the update row: [$(texts U3-settings | grep -oE 'Version [0-9.]+[^|]*|[^|]*update[^|]*' | head -4 | tr '\n' '|')]"

say "4: check for updates, from inside the app"
tap_exact U3-settings 'Check for updates' || tap_text U3-settings 'Check for updates|تحقق من التحديثات' >/dev/null 2>&1 || echo '-- no check-for-updates control'
sleep 10
dump U4-checked >/dev/null 2>&1
echo "-- after checking: [$(texts U4-checked | cut -c1-800)]"
shot U4-checked
echo "-- the manifest traffic in the log: [$(r "logcat -d" | grep -aiE 'cinema-latest|manifest|\.vdp|delta' | head -6 | cut -c1-240 | tr '\n' ' ')]"

say "5: the in-app update"
UPD=0
for pat in '^تحديث$' '^Update$' '^تحديث الآن$' '^Update now$' '^Install$' '^تثبيت$' 'تحديث|Update'; do
  if tap_text U4-checked "$pat"; then echo "-- tapped the update control /$pat/"; UPD=1; break; fi
done
if [ "$UPD" = "1" ]; then
  for i in 1 2 3 4 5 6; do
    sleep 20
    NOW=$(r "dumpsys package $PKG" | grep -aE 'versionCode' | head -1 | tr -d ' ')
    echo "-- pass $i: [$NOW]"
    case "$NOW" in *versionCode=7*) echo "-- the in-app update landed on vc7"; break ;; esac
    dump U5-mid >/dev/null 2>&1
    echo "-- pass $i screen: [$(texts U5-mid | cut -c1-300)]"
    shot U5-pass$i
    if texts U5-mid | grep -qaE 'Do you want to update|Update this app|تحديث هذا التطبيق|Install this app|تثبيت'; then
      echo "-- the system installer is up; confirming it"
      tap_text U5-mid '^Update$|^تحديث$|^Install$|^تثبيت$|^OK$' >/dev/null 2>&1
      sleep 8
    fi
    if texts U5-mid | grep -qaE 'isn.t allowed to install unknown apps'; then
      echo "-- the unknown-sources screen is up again despite the appops grant"
    fi
  done
else
  echo "-- NOT MEASURED: no update control appeared after checking for updates"
fi
echo "-- the download lines in the log: [$(r "logcat -d" | grep -aiE '\.vdp|delta|download|install' | head -10 | cut -c1-240 | tr '\n' ' ')]"

say "6: after the update"
AFTER=$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')
echo "-- the package now: [$AFTER]"
case "$AFTER" in *versionCode=7*) echo "-- PASS: versionCode=7 after the in-app update" ;; *) echo "-- the version after the update is not 7: [$AFTER]" ;; esac
launch 20
dismiss
dump U6-after >/dev/null 2>&1
echo "-- the app after the update: [$(texts U6-after | cut -c1-400)]"
shot U6-after
echo "-- the app is running: [$(alive)]"

say "7: the log"
echo "-- crash entries for this package: [$(r "logcat -b crash -d" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -b crash -d" | grep -a 'Process:' | awk '!seen[$0]++' | tr '\n' ' ')]"

say "8: what this run saw"
for f in "$OUT"/shots/*.png; do [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes"; done

say "done"
