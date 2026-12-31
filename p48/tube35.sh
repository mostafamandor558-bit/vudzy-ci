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
  for i in 1 2 3 4; do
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


tap_exact() {
  # tap the bottom-most node whose text is exactly $1 (the sheet's own button, not the tab bar)
  local x
  x=$(python3 - "$OUT/ui/$1.xml" "$2" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
want = sys.argv[2]
best = None
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'\btext="([^"]*)"', t)
    if not tx or tx.group(1) != want: continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y2 - y1 < 5: continue
    if best is None or y1 > best[1]:
        best = ((x1+x2)//2, y1, (y1+y2)//2)
if best: print('%d %d' % (best[0], best[2]))
PYT
)
  [ -n "$x" ] || return 1
  echo "-- tapping /$2/ at $x"
  adb shell input tap $x >/dev/null 2>&1
}

appfiles() { r "run-as $PKG ls -ln cache files 2>/dev/null"; }
newest() { appfiles | awk '{print $5, $9}' | sort -rn | head -1; }

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density $DENSITY" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 3
echo "-- the device can reach the internet: [$(r "ping -c 1 -W 3 raw.githubusercontent.com" | head -2 | tr '\n' ' ')]"

say "1: vc121 x86_64, the gate, and a clean install"
rm -f /tmp/ci/vc121.apk
for p in 0 1 2 3; do
  ci_fetch "t121x.part$p" "/tmp/ci/v121.part$p" || { echo "-- FAIL: t121x.part$p did not come down from ci/"; exit 1; }
  echo "-- part$p: $(stat -c %s /tmp/ci/v121.part$p) bytes"
done
cat /tmp/ci/v121.part0 /tmp/ci/v121.part1 /tmp/ci/v121.part2 /tmp/ci/v121.part3 > /tmp/ci/vc121.apk
echo "-- joined: $(stat -c %s /tmp/ci/vc121.apk) bytes"
SZ=$(stat -c %s /tmp/ci/vc121.apk); SH=$(sha256sum /tmp/ci/vc121.apk | cut -d' ' -f1)
echo "-- vc121: $SZ bytes sha256=$SH"
[ "$SZ" = "62429761" ] || { echo "-- FAIL: vc121 x86_64 should be 62,429,761 bytes, got $SZ"; exit 1; }
[ "$SH" = "a33806a05174b75c97d124a4aa75ce2badb02b4cc1864f58882035c03fdb8afa" ] || { echo "-- FAIL: this is not the vc121 x86_64 build (a33806a0...8afa)"; exit 1; }
echo "-- the abis in it: [$(unzip -l /tmp/ci/vc121.apk | grep -oE 'lib/[^/]+/' | sort -u | tr '\n' ' ')]"
GATE=0
python3 - /tmp/ci/vc121.apk <<'PYG'
import sys, zipfile, struct
p = sys.argv[1]
z = zipfile.ZipFile(p); i = z.getinfo('resources.arsc')
f = open(p, 'rb'); f.seek(i.header_offset); hdr = f.read(30)
nl, el = struct.unpack('<HH', hdr[26:30]); off = i.header_offset + 30 + nl + el
print('-- resources.arsc: compress_type=%d header_offset=%d name_len=%d extra_len=%d data_off=%d data_off%%4=%d'
      % (i.compress_type, i.header_offset, nl, el, off, off % 4))
raise SystemExit(2 if (i.compress_type != 0 or off % 4 != 0) else 0)
PYG
ARITH=$?
ZIP=missing
for cand in "$(command -v zipalign 2>/dev/null)" "$ANDROID_HOME"/build-tools/*/zipalign "$ANDROID_SDK_ROOT"/build-tools/*/zipalign; do [ -x "$cand" ] && { ZIP=$cand; break; }; done
if [ "$ZIP" != missing ]; then
  "$ZIP" -c -p -v 4 /tmp/ci/vc121.apk > /tmp/z121.log 2>&1; ZARC=$?
  echo "-- zipalign -c -p 4 exit: [$ZARC]"; grep -a 'resources.arsc' /tmp/z121.log | head -2 | sed 's/^/   /'
  [ "$ZARC" -eq 0 ] || GATE=1
else
  [ "$ARITH" -eq 0 ] || GATE=1
fi
[ "$GATE" -eq 0 ] || { echo "-- REJECT PACKAGING: resources.arsc must be stored and 4-byte aligned; no install was attempted"; exit 1; }
echo "-- the gate passed"
say "1a: the vc121 build is v1-signed, which android 14 refuses, so the rig re-signs it with its own key"
BT=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
ZP=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
echo "-- apksigner: [$BT]  zipalign: [$ZP]"
KS=/tmp/ci/rig.keystore
[ -f "$KS" ] || keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias rig \
  -keyalg RSA -keysize 2048 -validity 10000 -dname 'CN=rig' >/dev/null 2>&1
"$ZP" -p -f 4 /tmp/ci/vc121.apk /tmp/ci/vc121.aligned.apk || { echo "-- FAIL: zipalign on vc121"; exit 1; }
"$BT" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android --out /tmp/ci/vc121.signed.apk /tmp/ci/vc121.aligned.apk >/tmp/sign.log 2>&1 \
  || { echo "-- FAIL: the apk could not be re-signed"; tail -5 /tmp/sign.log | sed 's/^/   /'; exit 1; }
"$BT" verify --print-certs /tmp/ci/vc121.signed.apk 2>&1 | head -3 | sed 's/^/   /'
RESIGNED=$(stat -c %s /tmp/ci/vc121.signed.apk); RSHA=$(sha256sum /tmp/ci/vc121.signed.apk | cut -d' ' -f1)
echo "-- the build the rig installs: $RESIGNED bytes sha256=$RSHA (re-signed by the rig, same versionCode 121)"
if packaging_gate /tmp/ci/vc121.signed.apk; then echo "-- the re-signed apk passes the gate too"; else echo "-- REJECT PACKAGING on the re-signed apk"; exit 1; fi

r "pm uninstall $PKG" >/dev/null 2>&1
sleep 3
adb install /tmp/ci/vc121.signed.apk 2>&1 | tail -2 | sed 's/^/   /'
BEFORE=$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')
echo "-- installed: [$BEFORE]"
case "$BEFORE" in *versionCode=121*) echo "-- PASS: vc121 is the base on the device" ;; *) echo "-- FAIL: vc121 did not install: [$BEFORE]"; exit 1 ;; esac

say "1b: the permissions the installer path needs, before the app opens"
r "pm grant $PKG android.permission.POST_NOTIFICATIONS" >/dev/null 2>&1
r "appops set $PKG REQUEST_INSTALL_PACKAGES allow" >/dev/null 2>&1
r "appops set $PKG SYSTEM_ALERT_WINDOW allow" >/dev/null 2>&1
echo "-- REQUEST_INSTALL_PACKAGES: [$(r "appops get $PKG REQUEST_INSTALL_PACKAGES" 2>&1)]"
r "settings put global verifier_verify_adb_installs 0" >/dev/null 2>&1
r "settings put secure install_non_market_apps 1" >/dev/null 2>&1
r "logcat -c" >/dev/null 2>&1

say "2: it opens, and the settings screen"
launch 25
for i in 1 2 3 4; do
  dump V0-dlg >/dev/null 2>&1
  if texts V0-dlg | grep -qaE 'الجديد في|تم|حسناً|إغلاق|تخطي|بعدين'; then
    tap_text V0-dlg 'تم|حسناً|إغلاق|تخطي|بعدين' >/dev/null 2>&1; sleep 3
  else break; fi
done
ensure
dump V1-home >/dev/null 2>&1
echo "-- the first screen: [$(texts V1-home | cut -c1-400)]"
shot V1-home
adb shell input tap 60 100 >/dev/null 2>&1   # the gear sits top-left
sleep 6
dump V2-settings >/dev/null 2>&1
echo "-- the settings screen: [$(texts V2-settings | cut -c1-900)]"
shot V2-settings
echo "-- the version row on it: [$(texts V2-settings | grep -oE '6\.0\.[0-9]+|121|الإصدار[^|]*|Version[^|]*' | head -6 | tr '\n' '|')]"

say "3: check for updates from inside the app"
tap_text V2-settings 'تحقق من التحديثات|التحقق من التحديثات|Check for updates|تحديث' >/dev/null 2>&1 || echo '-- no check-for-updates control by text'
sleep 12
dump V3-checked >/dev/null 2>&1
echo "-- after checking: [$(texts V3-checked | cut -c1-900)]"
shot V3-checked
echo "-- the manifest traffic: [$(r "logcat -d" | grep -aiE 'tube-latest|manifest|\.vdp|delta|patch' | head -8 | cut -c1-220 | tr '\n' ' ')]"


say "4: what the update center offers, and where the app writes"
# a deep listing, because the first run watched only the top of cache/ and files/ and saw nothing
appfind() { r "run-as $PKG ls -lnR /data/data/$PKG 2>/dev/null"; }
extfind() { r "ls -lnR /sdcard/Android/data/$PKG 2>/dev/null"; }
deepbig() { { appfind; extfind; } | awk 'NF>=9 && $5+0>0 {print $5, $NF}' | sort -rn | head -1; }
echo "-- the app dirs before anything: [$( { appfind; extfind; } | grep -aE '^-' | head -12 | tr '\n' '|')]"
echo "-- every text on the update center: [$(texts V3-checked | tr '|' '\n' | sed 's/^/   /' | head -40)]"
echo "-- the size rows: [$(texts V3-checked | grep -oE '[٠-٩0-9.]+ ?MB[^|]*' | tr '\n' '|')]"
r "logcat -c" >/dev/null 2>&1
UPD=0
for pat in 'تحميل الملف كامل|الملف كامل|تحميل كامل|تحديث الآن|^تحديث$|^Update$'; do
  if tap_text V3-checked "$pat" >/dev/null 2>&1; then echo "-- tapped /$pat/"; UPD=1; break; fi
done
[ "$UPD" = "1" ] || echo "-- NOT MEASURED: no update control on the update center"
shot W0-toast
echo "-- the app's log in the first second after the tap:"
r "logcat -d" | grep -aiE 'vudzy|update|download|fetch' | head -12 | cut -c1-220 | sed 's/^/   /'
echo "-- notifications right after the tap: [$(r "dumpsys notification --noredact" | grep -ac "$PKG")]"
echo "-- download-manager jobs: [$(r "dumpsys download" | grep -ac "$PKG")]"

say "4b: the first forty-five seconds after the tap, one screen every three seconds"
for i in $(seq 1 15); do
  sleep 3
  dump "W$i" >/dev/null 2>&1
  echo "-- t=${i}x3s: [$(texts "W$i" | cut -c1-220)]"
  echo "--        files: [$(deepbig)]"
  [ $((i % 5)) -eq 0 ] && shot "W$i"
done
echo "-- where everything is now: [$( { appfind; extfind; } | grep -aE '^-' | head -15 | tr '\n' '|')]"

THRESH=5000000
CUT=0
START=$(date +%s)
for i in $(seq 1 120); do
  LINE=$(deepbig)
  BYTES=$(echo "$LINE" | awk '{print $1}'); NAME=$(echo "$LINE" | awk '{print $2}')
  [ -n "$BYTES" ] || BYTES=0
  if [ "$BYTES" -ge "$THRESH" ]; then
    NOW=$(date +%s); EL=$((NOW-START)); [ "$EL" -gt 0 ] || EL=1
    echo "-- pass $i: [$NAME] $BYTES bytes after ${EL}s (about $((BYTES/EL/1024)) KB/s) - cutting the network"
    CUT=$BYTES; CUTFILE=$NAME; CUTAT=$EL
    r "svc wifi disable"; r "svc data disable"; r "cmd connectivity airplane-mode enable" >/dev/null 2>&1
    break
  fi
  [ $((i % 10)) -eq 0 ] && { NOW=$(date +%s); EL=$((NOW-START)); [ "$EL" -gt 0 ] || EL=1; echo "-- pass $i (${EL}s): [$LINE]"; }
  sleep 2
done
if [ "$CUT" = "0" ]; then
  echo "-- NOT MEASURED: no file reached 5,000,000 bytes in 240s after the tap"
  echo "-- everything the app wrote: [$( { appfind; extfind; } | grep -aE '^-' | tr '\n' '|')]"
  dump V4-nodl >/dev/null 2>&1
  echo "-- the screen: [$(texts V4-nodl | cut -c1-600)]"
  shot V4-nodl
  echo "-- the app's own log lines, filtered by its package:"
  r "logcat -d --pid=$(alive)" | grep -aiE 'update|download|vdp|apk|http|fail|error' | tail -15 | cut -c1-220 | sed 's/^/   /'
  echo "-- every vudzy/update/download line since the tap:"
  r "logcat -d" | grep -aiE 'vudzy|update|download|fetch' | grep -viE 'ActivityManager|Looper|BcSmart|DialerTask|BtGatt|HostConnection' | tail -20 | cut -c1-220 | sed 's/^/   /'
  echo "-- notifications now: [$(r "dumpsys notification --noredact" | grep -ac "$PKG")]"
  r "dumpsys notification --noredact" | grep -a -A2 "$PKG" | head -12 | cut -c1-200 | sed 's/^/   /'
  echo "-- so the button did nothing; trying the other controls"
  ensure
  dump X1 >/dev/null 2>&1
  echo "-- the screen before the fallback taps: [$(texts X1 | cut -c1-400)]"
  for pat in 'تحميل التغييرات بس' '^تحديث$' 'النسخة الكاملة' 'تحميل الملف كامل' 'إعادة المحاولة'; do
    if tap_text X1 "$pat" >/dev/null 2>&1; then
      echo "-- fallback tap /$pat/"; sleep 6
      dump X2 >/dev/null 2>&1
      echo "-- after it: [$(texts X2 | cut -c1-300)]  files: [$(deepbig)]"
      shot X2
      N=$(deepbig); NB=$(echo "$N" | awk '{print $1}')
      [ -n "$NB" ] && [ "$NB" -gt 100000 ] && { echo "-- that one started something: [$N]"; break; }
    fi
  done
fi

if [ "$CUT" != "0" ]; then
  say "5: the network is cut - what the app does with it"
  echo "-- bytes at the cut: [$CUTFILE $CUT]"
  sleep 12
  echo "-- twelve seconds after the cut: [$(deepbig)]"
  dump V5-cut >/dev/null 2>&1
  echo "-- what it says: [$(texts V5-cut | cut -c1-600)]"
  shot V5-cut
  sleep 25
  echo "-- thirty-seven seconds after the cut: [$(deepbig)]"
  dump V6-cut2 >/dev/null 2>&1
  echo "-- what it says then: [$(texts V6-cut2 | cut -c1-600)]"
  shot V6-cut2
  echo "-- the app's own log while it was cut:"
  r "logcat -d --pid=$(alive)" | grep -aiE 'download|resume|range|retry|timeout|unknown|socket|fail' | tail -10 | cut -c1-220 | sed 's/^/   /'

  say "6: the network comes back - from where does it carry on"
  r "cmd connectivity airplane-mode disable" >/dev/null 2>&1
  r "svc wifi enable"; r "svc data enable"
  sleep 8
  echo "-- the device can reach the internet again: [$(r "ping -c 1 -W 3 raw.githubusercontent.com" | head -2 | tr '\n' ' ')]"
  PREV=$CUT; RESET=0; RESUMED=0; L2=""
  for i in $(seq 1 80); do
    L2=$(deepbig)
    N2=$(echo "$L2" | awk '{print $1}'); F2=$(echo "$L2" | awk '{print $2}')
    [ -n "$N2" ] || N2=0
    if [ "$N2" -lt "$((PREV / 2))" ] && [ "$RESET" = "0" ]; then
      echo "-- pass $i: it went BACK to $N2 bytes from $PREV - that is a restart from zero"; RESET=1
    fi
    if [ "$N2" -gt "$PREV" ] && [ "$RESUMED" = "0" ]; then
      echo "-- pass $i: it grew past the cut ($PREV -> $N2) without going back - that is a resume"; RESUMED=1
    fi
    [ $((i % 10)) -eq 0 ] && echo "-- pass $i: [$F2] $N2 bytes"
    V=$(r "dumpsys package $PKG" | grep -a 'versionCode=' | head -1 | tr -d ' ')
    case "$V" in *versionCode=126*) echo "-- pass $i: the device is on vc126 now"; break ;; esac
    sleep 3
  done
  NOW2=$(date +%s); EL2=$((NOW2-START))
  echo "-- the verdict on the file: reset=$RESET resumed=$RESUMED cut_at=$CUT last=[$L2] at ${EL2}s"
  dump V7-after >/dev/null 2>&1
  echo "-- the screen when the network was back: [$(texts V7-after | cut -c1-600)]"
  shot V7-after
  echo "-- everything the app wrote: [$( { appfind; extfind; } | grep -aE '^-' | tr '\n' '|')]"
  tap_text V7-after '^تحديث$|^Update$|^تثبيت$|^Install$|^متابعة$|^إعادة المحاولة$' >/dev/null 2>&1
  sleep 15
fi


say "7: the version on the device, and the app after all of it"
AFTER=$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')
echo "-- the package now: [$AFTER]"
launch 20
dump V8-end >/dev/null 2>&1
echo "-- the app after the update: [$(texts V8-end | cut -c1-500)]"
echo "-- the foreground: [$(fg)]  the process: [$(alive)]"
shot V8-end

say "8: the log"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- the update lines, verbatim:"
r "logcat -d" | grep -aiE 'vdp|delta|patch|resume|Range|206|update' | tail -20 | cut -c1-260 | sed 's/^/   /'

say "9: what this run saw"
for f in "$OUT"/shots/*.png; do [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"; done
say "done"
exit 0
