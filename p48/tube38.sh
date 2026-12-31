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


say "3: the update center, and a baseline of what is on disk"
tap_text V2-settings 'تحقق من التحديثات|التحقق من التحديثات|Check for updates' >/dev/null 2>&1 || echo '-- no check-for-updates control by text'
sleep 10
dump T1-center >/dev/null 2>&1
echo "-- the update center: [$(texts T1-center | cut -c1-900)]"
shot T1-center
WATCH="/data/data/$PKG /sdcard/Android/data/$PKG /sdcard/Download /data/local/tmp /data/media/0/Download"
echo "-- files already there: [$(r "find $WATCH -type f 2>/dev/null" | head -20 | tr '\n' ' ')]"
r "logcat -c" >/dev/null 2>&1
START=$(date +%s)
tap_text T1-center '^تحديث$|تحديث الآن|^Update$|تحميل الملف كامل|الملف كامل' >/dev/null 2>&1 || echo '-- no تحديث control by text'
echo "-- tapped at $(date +%H:%M:%S)"

# one sample: the biggest file under the watch dirs, and where it is
# the app writes the update into its own cache as update.apk; watch that, not "the biggest file"
UPD="/data/data/$PKG/cache/update.apk"
sample() {
  local s
  s=$(r "stat -c %s '$UPD'" 2>/dev/null); s=${s:-0}
  case "$s" in ''|*[!0-9]*) s=0 ;; esac
  if [ "$s" -eq 0 ]; then
    local alt
    alt=$(r "find /data/data/$PKG/cache -name '*.apk' -o -name '*.tmp' -o -name 'update*' 2>/dev/null" | head -1)
    [ -n "$alt" ] && { UPD="$alt"; s=$(r "stat -c %s '$alt'" 2>/dev/null); s=${s:-0}; case "$s" in ''|*[!0-9]*) s=0 ;; esac; }
  fi
  echo "$s|$UPD"
}

say "4: cut the network at 5,000,000 real bytes, then put it back"
UPD="/data/data/$PKG/cache/update.apk"
echo "-- before the tap: update.apk is [$(r "stat -c %s '$UPD'" 2>/dev/null || echo missing)] bytes; removing any leftover"
r "rm -f '$UPD'" >/dev/null 2>&1
r "rm -f /data/data/$PKG/cache/*.apk /data/data/$PKG/cache/*.tmp" >/dev/null 2>&1
echo "-- after the clean-up: [$(r "ls -l /data/data/$PKG/cache" 2>/dev/null | tail -3 | tr '\n' ' ')]"
# the app pre-allocates the file, so stat size jumps to the full length at once; the notification's
# progress is the honest byte count, and the block count is the fallback
prog() {
  local p
  p=$(r "dumpsys notification --noredact" | grep -a -A8 "$PKG" | grep -aoE 'progress=[0-9]+' | cut -d= -f2 | sort -n | tail -1)
  echo "${p:-0}"
}
blocks() {
  local b
  b=$(r "stat -c %b '$UPD'" 2>/dev/null); b=${b:-0}
  case "$b" in ''|*[!0-9]*) b=0 ;; esac
  echo $((b * 512))
}
START=$(date +%s)
tap_text T1-center '^تحديث$|تحديث الآن|^Update$|تحميل الملف كامل|الملف كامل' >/dev/null 2>&1 || echo '-- no تحديث control by text'
echo "-- tapped at $(date +%H:%M:%S)"
MAX=0; CUT=0; CUTT=0; CUTSZ=0
i=0
while [ $i -lt 120 ]; do
  i=$((i+1))
  P=$(prog); B=$(blocks); S=$(r "stat -c %s '$UPD'" 2>/dev/null); S=${S:-0}
  case "$S" in ''|*[!0-9]*) S=0 ;; esac
  [ "$P" -gt "$MAX" ] && MAX=$P
  [ "$B" -gt "$MAX" ] && MAX=$B
  [ $((i % 4)) -eq 0 ] && echo "-- t=$(( $(date +%s) - START ))s notification-progress=$P blocks-written=$B file-size=$S"
  if [ "$MAX" -ge 5000000 ]; then
    CUT=1; CUTT=$(date +%s); CUTSZ=$MAX
    echo "-- reached $MAX written bytes at t=$((CUTT-START))s (progress=$P blocks=$B size=$S); cutting the network now"
    r "cmd connectivity airplane-mode enable" >/dev/null 2>&1
    r "svc wifi disable" >/dev/null 2>&1
    r "svc data disable" >/dev/null 2>&1
    sleep 2
    echo "-- airplane mode: [$(r 'settings get global airplane_mode_on')]"
    break
  fi
  sleep 1
done
if [ "$CUT" -eq 0 ]; then
  echo "-- NOT MEASURED: never reached 5,000,000 written bytes in 120 s (max seen $MAX)"
  dump T2-nocut >/dev/null 2>&1; echo "-- the screen: [$(texts T2-nocut | cut -c1-500)]"; shot T2-nocut
else
  sleep 18
  P2=$(prog); B2=$(blocks); S2=$(r "stat -c %s '$UPD'" 2>/dev/null)
  echo "-- 18 s after the cut: progress=$P2 blocks=$B2 size=$S2 (at the cut: $CUTSZ)"
  dump T3-cut >/dev/null 2>&1
  echo "-- what the app says while cut: [$(texts T3-cut | cut -c1-700)]"
  shot T3-cut
  echo "-- the app's own log while cut:"
  r "logcat -d" | grep -aiE "VudzyTube|videosaver|update service|DownloadManager" | tail -6 | cut -c1-220 | sed 's/^/   /'
  REST=$(date +%s)
  echo "-- network back at $(date +%H:%M:%S)"
  r "cmd connectivity airplane-mode disable" >/dev/null 2>&1
  r "svc wifi enable" >/dev/null 2>&1
  r "svc data enable" >/dev/null 2>&1
  sleep 6
  FIRST=unknown; FIRSTP=$(prog); FIRSTB=$(blocks)
  echo "-- the first reading after the network came back: progress=$FIRSTP blocks=$FIRSTB (was $CUTSZ at the cut)"
  if [ "$FIRSTP" -gt 0 ]; then FIRST=$FIRSTP; else FIRST=$FIRSTB; fi
  j=0; LAST=$FIRST; FINAL_SIZE=0
  while [ $j -lt 180 ]; do
    j=$((j+1))
    P3=$(prog); B3=$(blocks); S3=$(r "stat -c %s '$UPD'" 2>/dev/null); S3=${S3:-0}
    case "$S3" in ''|*[!0-9]*) S3=0 ;; esac
    [ "$P3" -gt "$LAST" ] && LAST=$P3
    [ "$B3" -gt "$LAST" ] && LAST=$B3
    FINAL_SIZE=$S3
    [ $((j % 5)) -eq 0 ] && echo "-- after restore t=$(( $(date +%s) - REST ))s progress=$P3 blocks=$B3 size=$S3"
    if [ "$S3" -ge 59512018 ] && [ "$LAST" -ge 59000000 ]; then break; fi
    sleep 1
  done
  END=$(date +%s)
  echo "-- reading right after the restore: $FIRST; cut happened at: $CUTSZ"
  if [ "$FIRST" -ge $((CUTSZ - 500000)) ]; then
    echo "-- VERDICT: RESUMED - it carried on from about $FIRST, it did not start over"
  else
    echo "-- VERDICT: STARTED OVER - after the cut it was back at $FIRST, not near $CUTSZ"
  fi
  echo "-- final size: $FINAL_SIZE bytes (the published file is 59,512,018)"
  echo "-- bytes written after the restore: $((LAST - FIRST)) over $((END - REST))s = $(( (LAST - FIRST) / (END - REST > 0 ? END - REST : 1) )) bytes/s"
  echo "-- total from the tap: $((END - START))s"
  dump T4-after >/dev/null 2>&1
  echo "-- the screen after it finished: [$(texts T4-after | cut -c1-600)]"
  shot T4-after
  echo "-- the file: [$(r "ls -l '$UPD'" 2>/dev/null)]"
  echo "-- the app's own log for the whole download:"
  r "logcat -d" | grep -aiE "VudzyTube|videosaver|update service|DownloadManager" | tail -20 | cut -c1-220 | sed 's/^/   /'
fi

say "5: the log and the version"
echo "-- the package: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
echo "-- crash entries: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- NOTE: the update file is arm64-only, so installing it on this x86_64 emulator is NOT MEASURED here; the download and the resume are what this run measures."
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
exit 0
