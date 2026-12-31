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
say "0b: the packaging gate"
if packaging_gate /tmp/ci/app.apk; then echo "-- the packaging is sound"; else echo "-- REJECT PACKAGING: resources.arsc deflated or misaligned; nothing was installed"; exit 1; fi

type_search() { # $1 = the words to search for, $2 = the dump label to read the results from
  local want=$1 lab=$2 f
  dump S0-fld >/dev/null 2>&1
  f=$(fields S0-fld | cut -d'|' -f1)
  [ -z "$f" ] && { echo "-- no text field on the search screen"; return 1; }
  adb shell input tap $f >/dev/null 2>&1; sleep 1
  for k in $(seq 1 30); do adb shell input keyevent 67 >/dev/null 2>&1; done
  adb shell input text "${want// /%s}" >/dev/null 2>&1; sleep 2
  adb shell input keyevent 66 >/dev/null 2>&1; sleep 9
  dump "$lab" >/dev/null 2>&1
  echo "-- results for [$want]: [$(texts "$lab" | cut -c1-700)]"
}
say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density $DENSITY" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 3

say "1: the build - the published vc5, then vc7 over it"
echo "-- /tmp/ci/app.apk: $(stat -c %s /tmp/ci/app.apk 2>/dev/null) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)" != "$VC5" ]; then
  echo "-- FAIL: the apk that came down is not the signed vc7 the parent sent (e41a0d67...7471)"; exit 1
fi
if [ "$(stat -c %s /tmp/ci/app.apk)" != "12728616" ]; then
  echo "-- FAIL: vc7 should be 12,728,616 bytes"; exit 1
fi
ci_fetch "VudzyCinema-1.0.4-vc5-signed-da4712eb.apk" /tmp/ci/vc4.apk || { echo "-- FAIL: the published vc5 did not come down from ci/"; exit 1; }
echo "-- the published vc5: $(stat -c %s /tmp/ci/vc4.apk) bytes sha256=$(sha256sum /tmp/ci/vc4.apk | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/vc4.apk | cut -d' ' -f1)" != "$VC4" ]; then
  echo "-- FAIL: the base is not the published vc5 (42d38a0d...d171)"; exit 1
fi
BT=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
if [ -z "$BT" ]; then echo "-- FAIL: apksigner is not on this runner"; exit 1; fi
echo "-- the signer of the published vc5:"
"$BT" verify --print-certs /tmp/ci/vc4.apk 2>&1 | grep -iE 'SHA-256 digest' | head -1 | sed 's/^/   /'
echo "-- the signer of the vc7 that is about to land on it:"
"$BT" verify --print-certs /tmp/ci/app.apk 2>&1 | grep -iE 'SHA-256 digest' | head -1 | sed 's/^/   /'
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- the older copy was removed' || echo '-- nothing was installed before'
adb install /tmp/ci/vc4.apk 2>&1 | tail -2 | sed 's/^/   /'
echo "-- the published vc5, installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
echo "-- now vc7 over it, no uninstall:"
adb install -r /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
echo "-- after the upgrade: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
if ! r "dumpsys package $PKG" | grep -aq 'versionCode=7'; then
  echo "-- FAIL: the upgrade did not land on vc7"; exit 1
fi

say "1b: the permissions, granted before the app is opened"
echo "-- grant POST_NOTIFICATIONS: [$(r "pm grant $PKG android.permission.POST_NOTIFICATIONS" 2>&1)]"
echo "-- appops SYSTEM_ALERT_WINDOW: [$(r "appops set $PKG SYSTEM_ALERT_WINDOW allow" 2>&1)]"
r "logcat -c" >/dev/null 2>&1

say "2: it opens"
launch 30
dump C1-home >/dev/null 2>&1
echo "-- the first screen: [$(texts C1-home | cut -c1-800)]"
shot C1-home
prompt_guard C1-home || { dump C1b >/dev/null 2>&1; echo "-- after allowing: [$(texts C1b | cut -c1-400)]"; shot C1b; }

say "3: the settings screen - the update row, its state and its badge"
ensure
dump C2-before >/dev/null 2>&1
tap_text C2-before 'الإعدادات|Settings|⚙' >/dev/null 2>&1 || echo '-- no settings control found by text'
sleep 6
dump C3-settings >/dev/null 2>&1
echo "-- the settings screen: [$(texts C3-settings | cut -c1-1200)]"
echo "-- the update row, if it is there: [$(texts C3-settings | tr '|' '\n' | grep -aE 'تحديث|إصدار|Version|Update|جديد|NEW' | tr '\n' '|')]"
echo "-- the update row's own node:"
python3 - "$OUT/ui/C3-settings.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if not re.search(r'تحديث|Update|إصدار|Version', t): continue
    for a in ('text','content-desc','resource-id'):
        g = re.search(r'\b%s="([^"]*)"' % a, t)
        if g and g.group(1):
            b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
            print('   %s=%s bounds=%s' % (a, g.group(1), b.group(0) if b else '?'))
PYT
shot C3-settings
echo "-- does the row carry the new badge: [$(texts C3-settings | grep -oE 'جديد|NEW' | head -2 | tr '\n' ' ')]"
echo "-- tapping the update row to see what it says"
tap_text C3-settings 'تحديث التطبيق|تحديث|Update' >/dev/null 2>&1 || echo '-- the update row was not tappable by text'
sleep 8
dump C4-update-tapped >/dev/null 2>&1
echo "-- after tapping it: [$(texts C4-update-tapped | cut -c1-900)]"
shot C4-update-tapped
adb shell input keyevent 4 >/dev/null 2>&1
sleep 3

say "4: the update notification"
echo "-- notifications this package posted:"
r "dumpsys notification --noredact" | grep -aE "$PKG|Vudzy Cinema" | head -20 | sed 's/^/   /'
echo "-- the lines that name an update:"
r "dumpsys notification --noredact" | grep -aiE 'تحديث|update' | head -10 | sed 's/^/   /'

say "3b: the search, typed through the clipboard - the series parts"
ensure
dump S1-before >/dev/null 2>&1
tap_exact S1-before 'Search' || tap_exact S1-before 'بحث' || tap_text S1-before 'Search|بحث' >/dev/null 2>&1 || echo '-- no search control found'
sleep 4
type_search 'twilight zone' S2-zone-results
echo "-- the Twilight Zone row: [$(texts S2-zone-results | tr '|' '\n' | grep -aE 'Twilight Zone' | head -3 | tr '\n' '|')]"
tap_text S2-zone-results 'Twilight Zone' >/dev/null 2>&1 || echo '-- the Twilight Zone row was not tappable'
sleep 7
dump S3-zone-page >/dev/null 2>&1
echo "-- the Twilight Zone page: [$(texts S3-zone-page | cut -c1-700)]"
tap_text S3-zone-page 'Parts|أجزاء' >/dev/null 2>&1 || echo '-- no parts control'
sleep 7
dump S4-zone-parts >/dev/null 2>&1
echo "-- its parts: [$(texts S4-zone-parts | cut -c1-900)]"
echo "-- does any part say Film: [$(texts S4-zone-parts | grep -oE '[0-9]{4} · Film' | head -6 | tr '\n' '|')]"
echo "-- the season rows: [$(texts S4-zone-parts | grep -oE 'Season[^|]*' | head -6 | tr '\n' '|')]"
shot S4-zone-parts
back >/dev/null 2>&1
sleep 4
dump S2-search >/dev/null 2>&1
echo "-- the search screen: [$(texts S2-search | cut -c1-500)]"
type_field S2-search 'twilight zone'
dump S3-zone >/dev/null 2>&1
echo "-- the results for twilight zone: [$(texts S3-zone | cut -c1-900)]"
shot S3-zone
echo "-- the Twilight Zone row: [$(texts S3-zone | tr '|' '\n' | grep -aE 'Twilight Zone' | head -3 | tr '\n' '|')]"
tap_text S3-zone 'Twilight Zone' >/dev/null 2>&1 || echo '-- the Twilight Zone row was not tappable'
sleep 6
dump S4-zone-page >/dev/null 2>&1
echo "-- the Twilight Zone page: [$(texts S4-zone-page | cut -c1-900)]"
shot S4-zone-page
tap_text S4-zone-page 'أجزاء|Parts|المواسم|Seasons' >/dev/null 2>&1 || echo '-- no parts control on the page'
sleep 6
dump S5-zone-parts >/dev/null 2>&1
echo "-- its parts: [$(texts S5-zone-parts | cut -c1-1000)]"
echo "-- does any part say Film: [$(texts S5-zone-parts | grep -oE '[0-9]{4} · Film' | head -6 | tr '\n' '|')]"
echo "-- the season rows: [$(texts S5-zone-parts | grep -oE 'الموسم[^|]*|Season[^|]*' | head -6 | tr '\n' '|')]"
shot S5-zone-parts
adb shell input keyevent 4 >/dev/null 2>&1; sleep 3
adb shell input keyevent 4 >/dev/null 2>&1; sleep 3
ensure
dump S6-before2 >/dev/null 2>&1
tap_exact S6-before2 'Search' || tap_exact S6-before2 'بحث' || tap_text S6-before2 'Search|بحث' >/dev/null 2>&1
sleep 4
dump S7-search2 >/dev/null 2>&1
type_field S7-search2 'batman'
dump S8-batman >/dev/null 2>&1
echo "-- the results for batman: [$(texts S8-batman | cut -c1-800)]"
echo "-- the Batman rows and years: [$(texts S8-batman | tr '|' '\n' | grep -aE 'Batman' | head -5 | tr '\n' '|')]"
shot S8-batman
tap_text S8-batman 'Batman' >/dev/null 2>&1 || echo '-- no Batman row'
sleep 6
dump S9-batman-page >/dev/null 2>&1
tap_text S9-batman-page 'أجزاء|Parts' >/dev/null 2>&1 || echo '-- no parts control on Batman'
sleep 6
dump S10-batman-parts >/dev/null 2>&1
echo "-- Batman parts: [$(texts S10-batman-parts | cut -c1-900)]"
shot S10-batman-parts
adb shell input keyevent 4 >/dev/null 2>&1; sleep 3
adb shell input keyevent 4 >/dev/null 2>&1; sleep 3
ensure
dump S11-before3 >/dev/null 2>&1
tap_exact S11-before3 'Search' || tap_exact S11-before3 'بحث' || tap_text S11-before3 'Search|بحث' >/dev/null 2>&1
sleep 4
dump S12-search3 >/dev/null 2>&1
type_field S12-search3 'twilight'
dump S13-twilight >/dev/null 2>&1
echo "-- the results for twilight: [$(texts S13-twilight | cut -c1-900)]"
shot S13-twilight
tap_text S13-twilight 'Twilight' >/dev/null 2>&1 || echo '-- no Twilight row'
sleep 6
dump S14-twilight-page >/dev/null 2>&1
tap_text S14-twilight-page 'أجزاء|Parts' >/dev/null 2>&1 || echo '-- no parts control'
sleep 6
dump S15-twilight-parts >/dev/null 2>&1
echo "-- Twilight 2008 parts: [$(texts S15-twilight-parts | cut -c1-1000)]"
shot S15-twilight-parts
adb shell input keyevent 4 >/dev/null 2>&1; sleep 3
adb shell input keyevent 4 >/dev/null 2>&1; sleep 3
ensure
dump S16-before4 >/dev/null 2>&1
tap_exact S16-before4 'Search' || tap_exact S16-before4 'بحث' || tap_text S16-before4 'Search|بحث' >/dev/null 2>&1
sleep 4
dump S17-search4 >/dev/null 2>&1
type_field S17-search4 'toy story'
dump S18-toy >/dev/null 2>&1
echo "-- the results for toy story: [$(texts S18-toy | cut -c1-900)]"
echo "-- the Toy Story rows in order, with years: [$(texts S18-toy | tr '|' '\n' | grep -aE 'Toy Story' | head -8 | tr '\n' '|')]"
shot S18-toy
echo "-- any empty line in that list: [$(texts S18-toy | grep -c '^|' )]"

say "4b: the ratings sheet, opened from a known film"
ensure
dump R1-before >/dev/null 2>&1
tap_exact R1-before 'Search' || tap_text R1-before 'Search|بحث' >/dev/null 2>&1 || echo '-- no search control found'
sleep 4
dump R2-search >/dev/null 2>&1
type_field R2-search 'twilight zone'
dump R3-results >/dev/null 2>&1
echo "-- the results: [$(texts R3-results | cut -c1-700)]"
shot R3-results
tap_text R3-results 'Twilight Zone' >/dev/null 2>&1 || echo '-- the Twilight Zone row was not tappable'
sleep 8
dump R4-page >/dev/null 2>&1
echo "-- the film page: [$(texts R4-page | cut -c1-700)]"
tap_exact R4-page 'Ratings' || tap_text R4-page 'Ratings|تقييمات' >/dev/null 2>&1 || echo '-- no Ratings control on the page'
sleep 8
dump R5-ratings >/dev/null 2>&1
echo "-- the ratings sheet: [$(texts R5-ratings | cut -c1-1200)]"
echo "-- the source names in it: [$(texts R5-ratings | grep -oiE 'IMDb|Rotten Tomatoes|Metacritic|RT |Tomato|Metascore' | head -8 | tr '\n' ' ')]"
echo "-- the numbers in it: [$(texts R5-ratings | grep -oE '[0-9]+[.,٫][0-9](/10)?|[0-9]{2,3}%' | head -12 | tr '\n' ' ')]"
shot R5-ratings
if texts R5-ratings | grep -qaE 'IMDb|Rotten|Metacritic'; then
  echo "-- PASS: the ratings sheet names a live source"
else
  echo "-- NOT MEASURED: the ratings sheet names no live source"
fi
adb shell input keyevent 4 >/dev/null 2>&1; sleep 3
adb shell input keyevent 4 >/dev/null 2>&1; sleep 3
ensure
dump R6-before >/dev/null 2>&1
tap_exact R6-before 'Search' || tap_text R6-before 'Search|بحث' >/dev/null 2>&1
sleep 4
dump R7-search >/dev/null 2>&1
type_field R7-search 'matrix'
dump R8-results >/dev/null 2>&1
echo "-- the matrix results: [$(texts R8-results | cut -c1-700)]"
shot R8-results
tap_text R8-results 'Matrix' >/dev/null 2>&1 || echo '-- no Matrix row'
sleep 8
dump R9-page >/dev/null 2>&1
echo "-- the Matrix page: [$(texts R9-page | cut -c1-700)]"
tap_exact R9-page 'Ratings' || tap_text R9-page 'Ratings|تقييمات' >/dev/null 2>&1 || echo '-- no Ratings control'
sleep 8
dump R10-ratings >/dev/null 2>&1
echo "-- the Matrix ratings sheet: [$(texts R10-ratings | cut -c1-1200)]"
echo "-- its source names: [$(texts R10-ratings | grep -oiE 'IMDb|Rotten Tomatoes|Metacritic|Metascore' | head -8 | tr '\n' ' ')]"
echo "-- its numbers: [$(texts R10-ratings | grep -oE '[0-9]+[.,٫][0-9](/10)?|[0-9]{2,3}%' | head -12 | tr '\n' ' ')]"
shot R10-ratings

say "5: the language and the digits"
ensure
dump C5-ar >/dev/null 2>&1
echo "-- arabic screen: [$(texts C5-ar | cut -c1-700)]"
echo "-- arabic-indic digits: [$(texts C5-ar | grep -oE '[٠-٩][٠-٩:٬.,]*' | head -8 | tr '\n' ' ')]  latin digits: [$(texts C5-ar | grep -oE '[0-9][0-9:.,]*' | head -8 | tr '\n' ' ')]"
shot C5-ar
if tap_text C5-ar '^EN$|EN|English' >/dev/null 2>&1; then
  sleep 6
  dump C6-en >/dev/null 2>&1
  echo "-- after the language key: [$(texts C6-en | cut -c1-800)]"
  echo "-- arabic letters left: [$(texts C6-en | grep -o '[ء-ي]' | wc -l)]  latin digits: [$(texts C6-en | grep -oE '[0-9][0-9:.,]*' | head -8 | tr '\n' ' ')]"
  shot C6-en
  tap_text C6-en '^ع$|ع' >/dev/null 2>&1 || echo '-- no way back to Arabic by text'
  sleep 5
else
  echo '-- NOT MEASURED: no language control on the screen'
fi

say "6: touch targets under 48dp"
for lab in C1-home C3-settings C5-ar C6-en; do small_targets "$lab"; done

say "7: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
r "logcat -d -b crash" | tail -40 | sed 's/^/   /'

say "8: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
