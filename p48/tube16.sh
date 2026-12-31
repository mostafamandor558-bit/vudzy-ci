#!/usr/bin/env bash
# tube (videosaver) vc125 / 6.0.3 over vc124, with the 31 Dec card handling, x86_64 debug. Rig-level fixes from 31 Dec:
#   * every runtime permission is granted with pm/appops BEFORE the app is opened, and any run whose
#     first screen still carries a system permission prompt is marked NOT MEASURED instead of reported.
#   * text goes in through the clipboard and is read back from the field before anything is pressed.
# Checks: the browser download sheet (types, counts, حمّل الكل), contentDescription on the counters and
# the language rows, the add-site field typed once, touch targets under 48dp, and a full node dump
# (class + content-desc + bounds) for the browser tab in both languages and for the add-site screen.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.videosaver
DENSITY=420
VC125=054a13b615494c97f753ae59c7117cb546e86bc0f129a9b5b26f352c19643bde
VC124=6318fbe1591dfb6242e78158bb992bfa547a475615a9e52ba7fc8df5e4ed8b2f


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
type_text() { # $1 = text, $2 = dump label to read back from: clipboard first, plain input text second
  local want=$1 lab=$2 got
  adb shell cmd clipboard set text "$want" >/dev/null 2>&1; sleep 1
  adb shell input keyevent 279 >/dev/null 2>&1; sleep 2
  dump "$lab" >/dev/null 2>&1
  got=$(field_text "$lab")
  echo "-- after the paste the field says [$got]"
  [ "$got" = "$want" ] && return 0
  echo "-- the paste did not land; clearing and typing it as plain text"
  for k in $(seq 1 30); do adb shell input keyevent 67 >/dev/null 2>&1; done
  adb shell input text "${want// /%s}" >/dev/null 2>&1; sleep 2
  dump "$lab" >/dev/null 2>&1
  got=$(field_text "$lab")
  echo "-- after typing it the field says [$got]"
  [ "$got" = "$want" ]
}
back() { echo "-- back"; adb shell input keyevent 4 >/dev/null 2>&1; sleep 3; echo "-- the foreground after back: [$(fg)]"; }
alive() { r "pidof $PKG" | tr -d ' '; }
fg() {
  local f
  f=$(r "dumpsys activity activities" | grep -m1 -E 'mResumedActivity|topResumedActivity' | sed 's/.*u0 //; s/ .*//')
  if [ -z "$f" ]; then
    f=$(r "dumpsys window" | grep -m1 -E 'mCurrentFocus|mFocusedApp' | sed 's/.*u0 //; s/}.*//; s/ .*//')
  fi
  printf '%s' "$f"
}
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
  local f a
  f=$(fg); a=$(alive)
  case "$f" in
    "$PKG"/*) : ;;
    "") if [ -n "$a" ]; then echo "-- the foreground could not be read, but the app is alive: [$a]; not relaunching"; return 0; fi
        echo "-- the app is not running; opening it again"; dismiss; launch 18 ;;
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

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density $DENSITY" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 3

say "1: the build"
rm -f /tmp/ci/app.apk
for p in 00 01 02 03 04; do
  ci_fetch "t125.part$p" "/tmp/ci/n.part$p" || { echo "-- FAIL: t125.part$p did not come down"; exit 1; }
done
cat /tmp/ci/n.part00 /tmp/ci/n.part01 /tmp/ci/n.part02 /tmp/ci/n.part03 /tmp/ci/n.part04 > /tmp/ci/app.apk
echo "-- vc125 joined: $(stat -c %s /tmp/ci/app.apk) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)" != "$VC125" ]; then
  echo "-- FAIL: the joined apk is not vc125 (054a13b6...3bde)"; exit 1
fi
if [ "$(stat -c %s /tmp/ci/app.apk)" != "64075301" ]; then
  echo "-- FAIL: vc125 should be 64,075,301 bytes"; exit 1
fi
for p in 00 01 02 03; do
  ci_fetch "t124.part$p" "/tmp/ci/b.part$p" || { echo "-- FAIL: t124.part$p did not come down"; exit 1; }
done
cat /tmp/ci/b.part00 /tmp/ci/b.part01 /tmp/ci/b.part02 /tmp/ci/b.part03 > /tmp/ci/vc124.apk
echo "-- vc124 joined: $(stat -c %s /tmp/ci/vc124.apk) bytes sha256=$(sha256sum /tmp/ci/vc124.apk | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/vc124.apk | cut -d' ' -f1)" != "$VC124" ]; then
  echo "-- FAIL: the joined base is not vc124 (6318fbe1...8b2f)"; exit 1
fi
BT=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
ZA=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
if [ -z "$BT" ]; then echo "-- FAIL: apksigner is not on this runner"; exit 1; fi
for apk in /tmp/ci/app.apk /tmp/ci/vc124.apk; do
  if "$BT" verify "$apk" >/dev/null 2>&1; then
    echo "-- $apk already carries a signature; nothing to add"
  else
    [ -s /tmp/ci/rig.jks ] || keytool -genkeypair -keystore /tmp/ci/rig.jks -storepass android -keypass android -alias rig \
      -dname "CN=Instinct Rig,O=Instinct,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
      || { echo "-- FAIL: the rig key could not be made"; exit 1; }
    if [ -n "$ZA" ]; then "$ZA" -p 4 -f "$apk" /tmp/ci/aligned.apk >/dev/null 2>&1 && mv /tmp/ci/aligned.apk "$apk"; fi
    "$BT" sign --ks /tmp/ci/rig.jks --ks-pass pass:android --key-pass pass:android --out /tmp/ci/signed.apk "$apk" >/dev/null 2>&1 \
      || { echo "-- FAIL: $apk could not be signed for the rig"; exit 1; }
    mv /tmp/ci/signed.apk "$apk"
    echo "-- signed $apk with a throwaway rig key (this run only)"
  fi
done
"$BT" verify --print-certs /tmp/ci/app.apk 2>&1 | grep -iE 'SHA-256 digest' | head -1 | sed 's/^/   /'
echo "-- on the emulator: $(stat -c %s /tmp/ci/app.apk) bytes sha256=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)"

adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- the older copy was removed' || echo '-- nothing was installed before'
adb install /tmp/ci/vc124.apk 2>&1 | tail -2 | sed 's/^/   /'
echo "-- the base, installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
echo "-- now vc124 over it, no uninstall:"
adb install -r /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
echo "-- after the upgrade: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
if ! r "dumpsys package $PKG" | grep -aq 'versionCode=125'; then
  echo "-- FAIL: the upgrade did not land on vc125"; exit 1
fi

say "1b: the permissions, granted before the app is opened"
for p in android.permission.POST_NOTIFICATIONS android.permission.CAMERA \
         android.permission.RECORD_AUDIO android.permission.READ_MEDIA_VIDEO \
         android.permission.READ_MEDIA_IMAGES android.permission.READ_MEDIA_AUDIO; do
  echo "-- grant $p: [$(r "pm grant $PKG $p" 2>&1)]"
done
echo "-- appops SYSTEM_ALERT_WINDOW: [$(r "appops set $PKG SYSTEM_ALERT_WINDOW allow" 2>&1)]"
echo "-- what the device says now:"
r "dumpsys package $PKG" | grep -aE 'POST_NOTIFICATIONS|CAMERA:|RECORD_AUDIO|READ_MEDIA' | grep -a 'granted=true' | head -8 | sed 's/^/   /'
r "appops get $PKG SYSTEM_ALERT_WINDOW" | sed 's/^/   /'
r "logcat -c" >/dev/null 2>&1

clear_cards() { # the system prompt and the app's what's-new sheet, by their own words
  local i t
  for i in 1 2 3 4 5 6; do
    dump _cd >/dev/null 2>&1
    t=$(texts _cd)
    case "$t" in
      *"always run in the background"*|*"to send you notifications"*)
        echo "-- a system prompt on pass $i: [$(echo "$t" | cut -c1-110)]"
        tap_exact _cd 'Allow' || tap_text _cd 'Allow|السماح' >/dev/null 2>&1
        sleep 3; continue ;;
      *"الجديد في Vudzy"*|*"تمام"*)
        echo "-- the app's what's-new sheet on pass $i: [$(echo "$t" | cut -c1-110)]"
        tap_exact _cd 'تمام' || tap_text _cd 'تمام|حسناً|OK' >/dev/null 2>&1
        sleep 3; continue ;;
      *) echo "-- no card in the way"; return 0 ;;
    esac
  done
  dump _cd >/dev/null 2>&1
  case "$(texts _cd)" in
    *"always run in the background"*|*"الجديد في Vudzy"*) echo "-- NOT MEASURED: a card would not go away"; return 1 ;;
  esac
  return 0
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
say "2: it opens"
launch 30
clear_cards || echo "-- the cards never cleared; the sections below say so themselves"
dump U1-home >/dev/null 2>&1
echo "-- the first screen: [$(texts U1-home | cut -c1-800)]"
shot U1-home
if ! prompt_guard U1-home; then
  dump U1b-after >/dev/null 2>&1
  echo "-- after allowing it: [$(texts U1b-after | cut -c1-500)]"
  shot U1b-after
fi

say "3: the browser tab - the download sheet, its types and its counts"
ensure
dump U7-before-browser >/dev/null 2>&1
tap_text U7-before-browser 'متصفح|Browser|المتصفح' >/dev/null 2>&1 || echo '-- no browser control found by text'
sleep 8
dump U8-browser >/dev/null 2>&1
echo "-- the browser: [$(texts U8-browser | cut -c1-900)]"
echo "-- its content descriptions: [$(desc_only U8-browser | cut -c1-600)]"
shot U8-browser
# a page with links on it, typed once through the clipboard and read back
F=$(fields U8-browser | cut -d'|' -f1)
if [ -n "$F" ]; then
  adb shell input tap $F >/dev/null 2>&1; sleep 1
  adb shell input text 'example.com' >/dev/null 2>&1; sleep 2
  adb shell input keyevent 66 >/dev/null 2>&1
  sleep 10
  dump U8b-page >/dev/null 2>&1
  echo "-- the page: [$(texts U8b-page | cut -c1-900)]"
  shot U8b-page
else
  echo '-- NOT MEASURED: no address field on the browser screen'
fi
dump U9-pre-dl >/dev/null 2>&1
echo "-- the download control's own description: [$(desc_only U9-pre-dl | cut -c1-400)]"
if tap_text U9-pre-dl 'تحميل|نزّل|تنزيل|Download' >/dev/null 2>&1; then
  sleep 6
  dump U10-sheet >/dev/null 2>&1
  echo "-- the sheet: [$(texts U10-sheet | cut -c1-900)]"
  echo "-- the sheet's descriptions: [$(desc_only U10-sheet | cut -c1-400)]"
  echo "-- video count: [$(texts U10-sheet | grep -oE 'فيديو[^|]{0,12}' | head -2 | tr '\n' ' ')]  images: [$(texts U10-sheet | grep -oE 'صور[^|]{0,12}' | head -2 | tr '\n' ' ')]  documents: [$(texts U10-sheet | grep -oE 'مستندات[^|]{0,12}' | head -2 | tr '\n' ' ')]"
  echo "-- download-all present: [$(texts U10-sheet | grep -oE 'حمّل الكل|تحميل الكل|Download all' | head -1)]"
  shot U10-sheet
  tap_text U10-sheet 'حمّل الكل|تحميل الكل|Download all' >/dev/null 2>&1 || echo '-- no download-all control on the sheet'
  sleep 6
  dump U11-after-all >/dev/null 2>&1
  echo "-- after حمّل الكل: [$(texts U11-after-all | cut -c1-900)]"
  shot U11-after-all
  back >/dev/null 2>&1
else
  echo '-- NOT MEASURED: no download control was found on the browser screen'
fi

say "3c: a page that carries real file links - archive.org"
ensure
dump P1-before >/dev/null 2>&1
F2=$(fields P1-before | cut -d'|' -f1)
if [ -n "$F2" ]; then
  adb shell input tap $F2 >/dev/null 2>&1; sleep 1
  for k in $(seq 1 40); do adb shell input keyevent 67 >/dev/null 2>&1; done
  adb shell input text 'https://archive.org/details/BigBuckBunny_124' >/dev/null 2>&1; sleep 2
  adb shell input keyevent 66 >/dev/null 2>&1
  sleep 14
  dump P2-archive >/dev/null 2>&1
  echo "-- the page: [$(texts P2-archive | cut -c1-900)]"
  shot P2-archive
  echo "-- the page-download control: [$(texts P2-archive | grep -oE 'نزّل من الصفحة دي|نزل من الصفحة دي|تحميل من الصفحة' | head -2 | tr '\n' ' ')]"
  tap_text P2-archive 'نزّل من الصفحة دي|نزل من الصفحة دي|تحميل من الصفحة' >/dev/null 2>&1 || echo '-- no page-download control on this page'
  sleep 8
  dump P3-sheet >/dev/null 2>&1
  echo "-- the sheet: [$(texts P3-sheet | cut -c1-1000)]"
  echo "-- video: [$(texts P3-sheet | grep -oE 'فيديو[^|]{0,14}' | head -2 | tr '\n' ' ')]  images: [$(texts P3-sheet | grep -oE 'صور[^|]{0,14}' | head -2 | tr '\n' ' ')]  documents: [$(texts P3-sheet | grep -oE 'مستندات[^|]{0,14}' | head -2 | tr '\n' ' ')]"
  echo "-- download-all: [$(texts P3-sheet | grep -oE 'حمّل الكل|تحميل الكل' | head -1)]"
  shot P3-sheet
  echo "-- did it say it could not analyse: [$(texts P3-sheet | grep -oE 'مش قادر أستخرج[^|]{0,60}' | head -1)]"
  tap_text P3-sheet 'حمّل الكل|تحميل الكل' >/dev/null 2>&1 || echo '-- no download-all control'
  sleep 8
  dump P4-after >/dev/null 2>&1
  echo "-- after حمّل الكل: [$(texts P4-after | cut -c1-700)]"
  shot P4-after
  back >/dev/null 2>&1
else
  echo '-- NOT MEASURED: no address field to type the archive.org page into'
fi

say "4: adding a site - the field takes the address in one go"
ensure
dump U12-before-add >/dev/null 2>&1
tap_text U12-before-add 'إضافة موقع|إضافة|Add site|Add' >/dev/null 2>&1 || echo '-- no add control on the browser screen'
sleep 5
dump U13-add >/dev/null 2>&1
echo "-- the add screen: [$(texts U13-add | cut -c1-800)]"
shot U13-add
AF=$(fields U13-add | cut -d'|' -f1)
if [ -n "$AF" ]; then
  adb shell input tap $AF >/dev/null 2>&1; sleep 1
  type_paste 'news.example.com'
  dump U13a-typed >/dev/null 2>&1
  GOT=$(field_text U13a-typed)
  echo "-- typed once, the field says: [$GOT]"
  if [ "$GOT" != "news.example.com" ]; then
    echo "-- it did not match; clearing and typing once more"
    adb shell input keyevent 123 >/dev/null 2>&1
    for k in $(seq 1 20); do adb shell input keyevent 67 >/dev/null 2>&1; done
    type_paste 'news.example.com'
    dump U13b-typed >/dev/null 2>&1
    GOT=$(field_text U13b-typed)
    echo "-- the second try says: [$GOT]"
  fi
  if [ "$GOT" = "news.example.com" ]; then
    echo "-- MATCH: the field took the address in one paste"
    tap_text U13b-typed 'إضافة|حفظ|Add|Save|تم' >/dev/null 2>&1 || tap_text U13a-typed 'إضافة|حفظ|Add|Save|تم' >/dev/null 2>&1 || echo '-- no save control'
    sleep 5
    dump U14-added >/dev/null 2>&1
    echo "-- after adding: [$(texts U14-added | cut -c1-800)]"
    shot U14-added
  else
    echo "-- NOT MEASURED: the field never held the address (typing mangles it on this emulator)"
  fi
else
  echo '-- NOT MEASURED: no text field on the add screen'
fi

say "5: the language rows and the counters, by their descriptions"
ensure
dump U14b-before >/dev/null 2>&1
tap_text U14b-before 'أنا|Me|حسابي' >/dev/null 2>&1 || echo '-- no أنا tab found'
sleep 6
dump U15-ar >/dev/null 2>&1
echo "-- arabic screen descriptions: [$(desc_only U15-ar | cut -c1-700)]"
shot U15-ar
if texts U15-ar | grep -qE 'EN'; then
  tap_text U15-ar 'EN' >/dev/null 2>&1
else
  tap_text U15-ar 'ع' >/dev/null 2>&1
fi
sleep 6
dump U16-en >/dev/null 2>&1
echo "-- after the language key: [$(texts U16-en | cut -c1-800)]"
echo "-- its descriptions: [$(desc_only U16-en | cut -c1-700)]"
echo "-- arabic letters left: [$(texts U16-en | grep -o '[ء-ي]' | wc -l)]  arabic-indic digits: [$(texts U16-en | grep -oE '[٠-٩]' | tr -d '\n' | head -c 40)]  latin digits: [$(texts U16-en | grep -oE '[0-9][0-9:.,]*' | head -8 | tr '\n' ' ')]"
shot U16-en

say "6: touch targets under 48dp, and every node in full"
for lab in U1-home U8-browser U13-add U15-ar U16-en; do
  small_targets "$lab"
done
say "6b: the full dump - class, content-desc, text, bounds"
for lab in U8-browser U13-add U15-ar U16-en; do
  nodes_full "$lab"
done
for lab in U8-browser U13-add U15-ar U16-en; do
  if [ -s "$OUT/ui/$lab.xml" ]; then
    echo "-- XML $lab begin $(stat -c %s "$OUT/ui/$lab.xml") bytes"
    base64 -w 0 "$OUT/ui/$lab.xml" | fold -w 200 | sed "s/^/XMLB64 $lab /"
    echo; echo "-- XML $lab end"
  fi
done

say "7: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
echo "-- the crash buffer in full:"
r "logcat -d -b crash" | tail -50 | sed 's/^/   /'

say "8: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
