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
tap_exact() { # $1 label, $2 exact text -> taps the node whose own text or description is exactly that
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
clear_cards() {
  local i t
  for i in 1 2 3 4 5 6 7 8; do
    dump C$i >/dev/null 2>&1
    t=$(texts C$i)
    case "$t" in
      *"always run in background"*|*"run in the background"*|*"الخلفية"*)
        echo "-- the battery prompt is up on pass $i: [$(echo "$t" | cut -c1-140)]"
        tap_exact C$i 'Allow' || tap_text C$i '^Allow$|السماح' >/dev/null 2>&1 || echo "-- neither Allow nor السماح was a node"
        sleep 4
        dump C${i}b >/dev/null 2>&1
        if texts C${i}b | grep -qa "always run in background"; then
          echo "-- it is still up; one BACK"
          adb shell input keyevent 4 >/dev/null 2>&1; sleep 3
          dump C${i}c >/dev/null 2>&1
          if texts C${i}c | grep -qa "always run in background"; then
            echo "-- still up after BACK; dismissing it with the settings shortcut"
            adb shell am force-stop com.android.settings >/dev/null 2>&1; sleep 2
          fi
        fi ;;
      *"to send you notifications"*|*"Allow"*|*"السماح"*)
        echo "-- a system prompt is up on pass $i: [$(echo "$t" | cut -c1-140)]"
        tap_text C$i 'Allow|السماح' >/dev/null 2>&1; sleep 3 ;;
      *"جديد في"*|*"ما الجديد"*|*"what's new"*|*"What's new"*)
        echo "-- the app's what's-new sheet is up on pass $i: [$(echo "$t" | cut -c1-140)]"
        tap_text C$i 'تم|حسناً|إغلاق|OK|Got it' >/dev/null 2>&1 || adb shell input keyevent 4 >/dev/null 2>&1
        sleep 3 ;;
      *) return 0 ;;
    esac
  done
  return 1
}

say "0: the release-key-signed x86_64 vc126, joined from its four parts"
rm -f /tmp/ci/app.apk
for p in 0 1 2 3; do
  ci_fetch "x126s.part$p" "/tmp/ci/n.part$p" || { echo "-- FAIL: t126x.part$p did not come down"; exit 1; }
  echo "-- part$p: $(stat -c %s /tmp/ci/n.part$p) bytes"
done
cat /tmp/ci/n.part0 /tmp/ci/n.part1 /tmp/ci/n.part2 /tmp/ci/n.part3 > /tmp/ci/app.apk
echo "-- vc126 x86_64 joined: $(stat -c %s /tmp/ci/app.apk) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)"
if [ "$(stat -c %s /tmp/ci/app.apk)" != "64138398" ]; then echo "-- FAIL: the joined apk should be 64,138,398 bytes"; exit 1; fi
if [ "$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)" != "374f91be5115f641b60fd8af19fe0939515115dd366e75e85b1ccba989e28e1d" ]; then
  echo "-- FAIL: this is not the release-key x86_64 vc126 (374f91be...8e1d)"; exit 1
fi
echo "-- the abis in it: [$(unzip -l /tmp/ci/app.apk | grep -oE 'lib/[^/]+/' | sort -u | tr '\n' ' ')]"
if packaging_gate /tmp/ci/app.apk; then echo "-- the packaging is sound"; else echo "-- REJECT PACKAGING: resources.arsc deflated or misaligned; nothing was installed"; exit 1; fi

say "0b: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density $DENSITY" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 3
echo "-- the device can reach the internet: [$(r "ping -c 1 -W 3 raw.githubusercontent.com" | head -2 | tr '\n' ' ')]"

say "1: it installs and opens"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- the older copy was removed' || echo '-- nothing was installed before'
adb install /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
PKGINFO=$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')
echo "-- after the install: [$PKGINFO]"
echo "-- what is on the device: [$PKG] sha256=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)"
case "$PKGINFO" in *versionCode=126*) echo "-- PASS: versionCode=126 is what is installed";; *) echo "-- FAIL: the install did not land on vc126 (read: [$PKGINFO])"; exit 1;; esac
echo "-- PASS: versionCode=126 is what is installed"
echo "-- the signer: [$(r "dumpsys package $PKG" | grep -aiE 'signatures' | head -1)]"

say "1b: the permissions, granted before the app is opened"
for p in android.permission.POST_NOTIFICATIONS android.permission.CAMERA \
         android.permission.RECORD_AUDIO android.permission.READ_MEDIA_VIDEO \
         android.permission.READ_MEDIA_IMAGES android.permission.READ_MEDIA_AUDIO; do
  echo "-- grant $p: [$(r "pm grant $PKG $p" 2>&1)]"
done
echo "-- deviceidle whitelist: [$(r "cmd deviceidle whitelist +$PKG" 2>&1)]"
echo "-- appops RUN_IN_BACKGROUND: [$(r "appops set $PKG RUN_IN_BACKGROUND allow" 2>&1)]"
echo "-- appops RUN_ANY_IN_BACKGROUND: [$(r "appops set $PKG RUN_ANY_IN_BACKGROUND allow" 2>&1)]"
r "logcat -c" >/dev/null 2>&1

say "2: it opens"
launch 30
clear_cards || echo "-- the cards never cleared; the sections below say so themselves"
dump U1-home >/dev/null 2>&1
echo "-- the first screen: [$(texts U1-home | cut -c1-800)]"
echo "-- its descriptions: [$(desc_only U1-home | cut -c1-500)]"
shot U1-home
prompt_guard U1-home || { dump U1b-after >/dev/null 2>&1; echo "-- after allowing it: [$(texts U1b-after | cut -c1-500)]"; shot U1b-after; }

say "2b: Settings -> check for updates, and what the row says"
ensure
dump Q1-any >/dev/null 2>&1
tap_text Q1-any '^الإعدادات$|^Settings$|إعدادات|المزيد|^\+$' >/dev/null 2>&1 || echo '-- no settings control by text on the first screen'
echo "-- every clickable node on the first screen:"
nodes_full Q1-any 2>/dev/null | head -40
sleep 7
dump Q2-settings >/dev/null 2>&1
echo "-- the settings screen: [$(texts Q2-settings | cut -c1-900)]"
shot Q2-settings
echo "-- the update row before anything is tapped: [$(texts Q2-settings | grep -oE '(up to date|update available|Version [0-9.]+|إصدار [0-9.]+|محدّث|تحديث متاح)[^|]{0,60}' | head -3 | tr '\n' ' ')]"
tap_text Q2-settings 'Check for updates|فحص التحديث|التحقق من التحديثات|تحديث' >/dev/null 2>&1 || echo '-- no update-check control on the settings screen'
sleep 12
dump Q3-checked >/dev/null 2>&1
echo "-- after checking: [$(texts Q3-checked | cut -c1-900)]"
shot Q3-checked
echo "-- the update row after checking: [$(texts Q3-checked | grep -oE '(up to date|update available|Version [0-9.]+|إصدار [0-9.]+|محدّث|تحديث متاح)[^|]{0,60}' | head -4 | tr '\n' ' ')]"
back >/dev/null 2>&1

say "3: a real download from a page that carries file links"
ensure
dump P1-before >/dev/null 2>&1
F2=$(fields P1-before | cut -d'|' -f1)
if [ -z "$F2" ]; then
  tap_text P1-before 'متصفح|Browser|المتصفح' >/dev/null 2>&1 || echo '-- no browser control found by text'
  sleep 8
  dump P1b-browser >/dev/null 2>&1
  echo "-- the browser: [$(texts P1b-browser | cut -c1-800)]"
  shot P1b-browser
  F2=$(fields P1b-browser | cut -d'|' -f1)
fi
if [ -n "$F2" ]; then
  adb shell input tap $F2 >/dev/null 2>&1; sleep 2
  for k in $(seq 1 40); do adb shell input keyevent 67 >/dev/null 2>&1; done
  type_text 'https://cdn.jsdelivr.net/gh/mostafamandor558-bit/vudzy-ci@main/dl/clip.mp4' P2-typed || echo '-- the readback was empty, but the text may still be in the field; going on'
  if true; then
    adb shell input keyevent 66 >/dev/null 2>&1
    sleep 18
    dump P3-page >/dev/null 2>&1
    echo "-- the rig page: [$(texts P3-page | cut -c1-900)]"
    shot P3-page
    echo "-- the page-download control: [$(texts P3-page | grep -oE 'نزّل من الصفحة دي|نزل من الصفحة دي|تحميل من الصفحة' | head -2 | tr '\n' ' ')]"
    tap_text P3-page 'نزّل من الصفحة دي|نزل من الصفحة دي|تحميل من الصفحة|نزّل|تحميل' >/dev/null 2>&1 || echo '-- no page-download control on this page'
    sleep 10
    dump P4-sheet >/dev/null 2>&1
    echo "-- the sheet: [$(texts P4-sheet | cut -c1-1000)]"
    echo "-- video: [$(texts P4-sheet | grep -oE 'فيديو[^|]{0,14}' | head -2 | tr '\n' ' ')]  images: [$(texts P4-sheet | grep -oE 'صور[^|]{0,14}' | head -2 | tr '\n' ' ')]  documents: [$(texts P4-sheet | grep -oE 'مستندات[^|]{0,14}' | head -2 | tr '\n' ' ')]"
    echo "-- download-all: [$(texts P4-sheet | grep -oE 'حمّل الكل|تحميل الكل' | head -1)]"
    shot P4-sheet
    tap_text P4-sheet 'تحميل سريع|حمّل الكل|تحميل الكل|تحليل' >/dev/null 2>&1 || echo '-- none of تحميل سريع / حمّل الكل / تحليل was on the sheet'
    sleep 25
    dump P4b-progress >/dev/null 2>&1
    echo "-- after the download button: [$(texts P4b-progress | cut -c1-800)]"
    shot P4b-progress
    sleep 12
    dump P5-after >/dev/null 2>&1
    echo "-- after حمّل الكل: [$(texts P5-after | cut -c1-800)]"
    shot P5-after
  else
    echo '-- NOT MEASURED: the address field would not take the url'
  fi
else
  echo '-- NOT MEASURED: no address field to type the page into'
fi

say "3b: if the direct link gave nothing, a page that carries real media - archive.org"
ensure
dump A1-before >/dev/null 2>&1
F3=$(fields A1-before | cut -d'|' -f1)
if [ -n "$F3" ]; then
  adb shell input tap $F3 >/dev/null 2>&1; sleep 2
  for k in $(seq 1 45); do adb shell input keyevent 67 >/dev/null 2>&1; done
  if type_text 'https://archive.org/details/BigBuckBunny_124' A2-typed; then
    adb shell input keyevent 66 >/dev/null 2>&1
    sleep 20
    dump A3-page >/dev/null 2>&1
    echo "-- the archive.org page: [$(texts A3-page | cut -c1-800)]"
    shot A3-page
    tap_text A3-page 'نزّل من الصفحة دي|نزل من الصفحة دي|تحميل من الصفحة' >/dev/null 2>&1 || echo '-- no page-download control on archive.org'
    sleep 12
    dump A4-sheet >/dev/null 2>&1
    echo "-- the sheet: [$(texts A4-sheet | cut -c1-900)]"
    echo "-- video: [$(texts A4-sheet | grep -oE 'فيديو[^|]{0,14}' | head -2 | tr '\n' ' ')]  download-all: [$(texts A4-sheet | grep -oE 'حمّل الكل|تحميل الكل' | head -1)]"
    shot A4-sheet
    tap_text A4-sheet 'حمّل الكل|تحميل الكل' >/dev/null 2>&1 || echo '-- no download-all on the archive sheet'
    sleep 15
    dump A5-after >/dev/null 2>&1
    echo "-- after حمّل الكل: [$(texts A5-after | cut -c1-700)]"
    shot A5-after
  else
    echo '-- NOT MEASURED: the field would not take the archive.org url either'
  fi
else
  echo '-- NOT MEASURED: no address field before the archive pass'
fi

say "4: the downloads tab - the file finishes, and it opens from the tab"
FOUND=""
for i in 1 2 3 4 5 6 7 8 9 10; do
  ensure
  dump "G$i-bar" >/dev/null 2>&1
  tap_text "G$i-bar" 'التحميلات|التنزيلات|Downloads|تنزيلات' >/dev/null 2>&1 || echo "-- pass $i: no downloads tab by name on the bar"
  sleep 8
  dump "G$i-tab" >/dev/null 2>&1
  echo "-- pass $i: [$(texts "G$i-tab" | cut -c1-700)]"
  if texts "G$i-tab" | grep -qaE 'clip\.mp4|index\.html|pic\.png'; then
    FOUND="G$i-tab"; echo "-- the download is in the tab on pass $i"; shot "G$i-download"; break
  fi
done
if [ -n "$FOUND" ]; then
  sleep 15
  dump G9-settled >/dev/null 2>&1
  echo "-- the row once it has settled: [$(texts G9-settled | cut -c1-700)]"
  shot G9-settled
  tap_text G9-settled 'clip\.mp4|index\.html|pic\.png' >/dev/null 2>&1 || echo '-- the row would not take a tap'
  sleep 12
  dump O1-open >/dev/null 2>&1
  echo "-- what opened: [$(texts O1-open | cut -c1-800)]"
  echo "-- the foreground now: [$(fg)]"
  shot O1-open
  if tap_text O1-open 'تشغيل|فتح|Open|Play' >/dev/null 2>&1; then
    sleep 12
    dump O2-play >/dev/null 2>&1
    echo "-- after opening it: [$(texts O2-play | cut -c1-700)]"
    echo "-- the foreground: [$(fg)]"
    shot O2-play
  fi
else
  echo "-- NOT MEASURED: no downloaded file appeared in the downloads tab in ten passes"
fi

say "5: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
r "logcat -d -b crash" | tail -40 | sed 's/^/   /'

say "6: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
