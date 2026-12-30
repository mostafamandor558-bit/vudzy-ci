#!/usr/bin/env bash
# vudzy-cinema 1.0.0 (build 5c6045bf), third pass. The bottom bar carries a content-desc on every icon,
# so each tab is tapped by its own name. The app is brought back whenever the foreground is not the app:
# a BACK at the root closes the activity while the process stays alive, so pidof is not the test.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.cinema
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
# tube (videosaver) vc122 / 6.0.0 final x86_64 debug. One run, six things: the wifi-receive screen that
# crashed with an NPE in MainActivity.header, the browser tab's start page with a site added and removed,
# both languages and their digits, the palette, touch targets under 48dp, and the crash/ANR count.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.videosaver
DENSITY=420

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density $DENSITY" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 3

say "1: the build"
# vc123 is five parts in ci/; they are joined and checked here, so the build under test is
# the one the parent named and not whatever the workflow happened to hand over
rm -f /tmp/ci/app.apk
for p in 00 01 02 03 04; do
  ci_fetch "t123.part$p" "/tmp/ci/n.part$p" || { echo "-- FAIL: t123.part$p did not come down"; exit 1; }
done
cat /tmp/ci/n.part00 /tmp/ci/n.part01 /tmp/ci/n.part02 /tmp/ci/n.part03 /tmp/ci/n.part04 > /tmp/ci/app.apk
echo "-- vc123 joined: $(stat -c %s /tmp/ci/app.apk) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)" != "2fd9b63ac6124d4b29980d5d460cc761035754fcffcfd3354b4228f2d9a75c4f" ]; then
  echo "-- FAIL: the joined apk is not vc123 (2fd9b63a...5c4f)"; exit 1
fi
# the published vc122, joined from its four parts, goes on first: vc123 has to land on top of it
for p in 00 01 02 03; do
  ci_fetch "tfin.part$p" "/tmp/ci/t.part$p" || { echo "-- FAIL: tfin.part$p did not come down"; exit 1; }
done
cat /tmp/ci/t.part00 /tmp/ci/t.part01 /tmp/ci/t.part02 /tmp/ci/t.part03 > /tmp/ci/vc122.apk
echo "-- vc122 joined: $(stat -c %s /tmp/ci/vc122.apk) bytes sha256=$(sha256sum /tmp/ci/vc122.apk | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/vc122.apk | cut -d' ' -f1)" != "01071e984be35660d8a95de8e146f11acf17288d8b5afe69b40d3ffa85eecb76" ]; then
  echo "-- FAIL: the joined base is not vc122 (01071e98...cb76)"; exit 1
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

adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- the older copy was removed' || echo '-- nothing was installed before'
adb install /tmp/ci/vc122.apk 2>&1 | tail -2 | sed 's/^/   /'
echo "-- the base, installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
echo "-- now vc123 over it, no uninstall:"
adb install -r /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
echo "-- after the upgrade: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
if ! r "dumpsys package $PKG" | grep -aq 'versionCode=123'; then
  echo "-- FAIL: the upgrade did not land on vc123"; exit 1
fi
if ! r "dumpsys package $PKG" | grep -aq versionCode; then
  echo "-- FAIL: $PKG is not installed, so nothing below would mean anything"; exit 1
fi
r "logcat -c" >/dev/null 2>&1

say "2: it opens"
launch 30
dump U1-home >/dev/null 2>&1
echo "-- the first screen: [$(texts U1-home | cut -c1-800)]"
shot U1-home

say "3: the screen that crashed - settings, then receive from the computer over wifi"
ensure
tap_text U1-home 'أنا|Me|حسابي' >/dev/null 2>&1 || echo '-- no Me label on the first screen'
sleep 5
dump U2-me >/dev/null 2>&1
echo "-- Me: [$(texts U2-me | cut -c1-700)]"
shot U2-me
tap_text U2-me 'الإعدادات|الاعدادات|Settings|إعدادات' >/dev/null 2>&1 || echo '-- no settings row found'
sleep 5
dump U3-settings >/dev/null 2>&1
echo "-- settings: [$(texts U3-settings | cut -c1-900)]"
shot U3-settings
tap_text U3-settings 'استقبال من الكمبيوتر|استقبال|واي فاي|Wi-?Fi|Receive' >/dev/null 2>&1 || echo '-- the receive row was not found by text'
sleep 8
echo "-- alive right after the tap: [$(alive)]  foreground: [$(fg)]"
dump U4-receive >/dev/null 2>&1
echo "-- the receive screen: [$(texts U4-receive | cut -c1-900)]"
shot U4-receive
sleep 6
echo "-- alive six seconds later: [$(alive)]  foreground: [$(fg)]"
dump U5-receive-later >/dev/null 2>&1
echo "-- six seconds later: [$(texts U5-receive-later | cut -c1-900)]"
shot U5-receive-later
back 2 >/dev/null 2>&1
sleep 3
echo "-- after BACK: alive [$(alive)]  foreground [$(fg)]"
dump U6-back >/dev/null 2>&1
echo "-- after BACK: [$(texts U6-back | cut -c1-500)]"

say "4: the browser tab - the start page, a site added, the site removed"
ensure
dump U7-before-browser >/dev/null 2>&1
echo "-- what the header offers: [$(texts U7-before-browser | grep -oE 'متصفح|Browser|المتصفح|ويب|Web' | tr '\n' ' ')]"
tap_text U7-before-browser 'متصفح|Browser|المتصفح' >/dev/null 2>&1 || echo '-- no browser control found by text'
sleep 7
dump U8-browser >/dev/null 2>&1
echo "-- the browser: [$(texts U8-browser | cut -c1-900)]"
shot U8-browser
tap_text U8-browser 'إضافة موقع|إضافة|Add site|Add|\\+' >/dev/null 2>&1 || echo '-- no add control on the browser screen'
sleep 5
dump U9-add >/dev/null 2>&1
echo "-- after add: [$(texts U9-add | cut -c1-700)]"
shot U9-add
# the dialog has two fields: the name, then the address. Fill both by their own bounds.
fields=$(python3 - "$OUT/ui/U9-add.xml" <<'PYT'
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
)
echo "-- the dialog's fields: [$fields]"
i=0
for xy in $(echo "$fields" | tr '|' ' '); do
  i=$((i+1))
  adb shell input tap $xy >/dev/null 2>&1
  sleep 1
  if [ $i -eq 1 ]; then adb shell input text 'example' >/dev/null 2>&1; else adb shell input text 'example.com' >/dev/null 2>&1; fi
  sleep 2
done
dump U9b-filled >/dev/null 2>&1
echo "-- the dialog now says: [$(texts U9b-filled | cut -c1-500)]"
tap_text U9b-filled '^إضافة$|^Add$|حفظ|Save|تم' >/dev/null 2>&1 || echo '-- no save control'
sleep 5
dump U10-added >/dev/null 2>&1
echo "-- with the site added: [$(texts U10-added | cut -c1-900)]"
shot U10-added
adb shell input keyevent 111 >/dev/null 2>&1
sleep 2
dump U11-added2 >/dev/null 2>&1
echo "-- the list now: [$(texts U11-added2 | cut -c1-900)]"
shot U11-added2

say "5: the language and the digits"
ensure
dump U12-before-lang >/dev/null 2>&1
echo "-- language controls: [$(texts U12-before-lang | grep -oE 'EN|ع|عربي|English|اللغة|Language' | tr '\n' ' ')]"
# the header key is a single letter that flips the language; press whichever one is showing
if texts U12-before-lang | grep -qE '^EN$|EN'; then
  tap_text U12-before-lang '^EN$|EN' >/dev/null 2>&1
elif texts U12-before-lang | grep -qE '^ع$|ع'; then
  tap_text U12-before-lang '^ع$' >/dev/null 2>&1 || echo '-- the ع key was not found by text'
else
  echo '-- no language key on the header'
fi
sleep 6
dump U13-en >/dev/null 2>&1
echo "-- after pressing the language key: [$(texts U13-en | cut -c1-700)]"
echo "-- arabic letters left: [$(texts U13-en | grep -o '[ء-ي]' | wc -l)]  arabic-indic digits: [$(texts U13-en | grep -oE '[٠-٩]' | tr -d '\n' | head -c 40)]  latin digits: [$(texts U13-en | grep -oE '[0-9][0-9:.,]*' | head -8 | tr '\n' ' ')]"
shot U13-en
if texts U13-en | grep -qE '^EN$|EN'; then
  tap_text U13-en '^EN$|EN' >/dev/null 2>&1
else
  tap_text U13-en '^ع$|ع' >/dev/null 2>&1
fi
sleep 6
dump U14-ar >/dev/null 2>&1
echo "-- after pressing it again: [$(texts U14-ar | cut -c1-700)]"
echo "-- arabic letters: [$(texts U14-ar | grep -o '[ء-ي]' | wc -l)]  arabic-indic digits: [$(texts U14-ar | grep -oE '[٠-٩][٠-٩:٬.,]*' | head -8 | tr '\n' ' ')]"
shot U14-ar

say "6: touch targets under 48dp, from the dump"
for lab in U1-home U3-settings U4-receive U8-browser U13-en U14-ar; do
  [ -s "$OUT/ui/$lab.xml" ] || continue
  echo "-- $lab:"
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
done

say "7: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
echo "-- the crash buffer in full:"
r "logcat -d -b crash" | tail -50 | sed 's/^/   /'
echo "-- any header/wifiReceive trace in the main log:"
r "logcat -d" | grep -aE 'wifiReceive|MainActivity.header|NullPointer' | tail -10 | sed 's/^/   /'

say "8: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
