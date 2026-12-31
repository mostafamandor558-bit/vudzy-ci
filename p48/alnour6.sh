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

#!/usr/bin/env bash
# al-nour mutamers 2.61 (vc86), the rig x86_64 demo build. Four things: the app opens in Arabic,
# the EN key turns everything English with Latin digits and a left-to-right layout, the ع key brings
# Arabic and Arabic-Indic digits back, and the choice survives a cold start.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=com.alnour.mutamers

installed_ok() { # the package manager can lag a second behind a Success install
  local i
  for i in 1 2 3 4 5 6; do
    if r "pm list packages" | grep -aqF "$PKG" || r "dumpsys package $PKG" | grep -aq versionCode; then return 0; fi
    sleep 2
  done
  return 1
}

desc_only() {
  [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  grep -ao 'content-desc="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^content-desc="//; s/"$//' \
    | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'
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
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 3

say "1: the build"
echo "-- /tmp/ci/app.apk: $(stat -c %s /tmp/ci/app.apk 2>/dev/null) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)" != "e68e54eb2444d7e095fc42e5c4056c2d8731a2139faf13b1fd73512f44070671" ]; then
  echo "-- FAIL: the apk that came down is not vc88 the parent sent (e68e54eb...0671)"; exit 1
fi
if [ "$(stat -c %s /tmp/ci/app.apk)" != "18513489" ]; then
  echo "-- FAIL: vc88 should be 18,513,489 bytes"; exit 1
fi
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- the older copy was removed' || echo '-- nothing was installed before'
r "pm list packages" | grep -a "$PKG" | sed 's/^/   still there: /' || true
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

ci_fetch "alnour-mutamers-v2.60-vc85-x86_64-demo-fd839b52.apk" /tmp/ci/vc85.apk || { echo "-- FAIL: the published vc85 did not come down from ci/"; exit 1; }
echo "-- the published vc85: $(stat -c %s /tmp/ci/vc85.apk) bytes sha256=$(sha256sum /tmp/ci/vc85.apk | cut -d' ' -f1)"
echo "-- the signer of the published vc85:"
"$BT" verify --print-certs /tmp/ci/vc85.apk 2>&1 | grep -iE 'SHA-256 digest' | head -1 | sed 's/^/   /'
# the vc85 demo build in ci/ came down with no certificate at all, so it is signed here with the same
# throwaway rig key as the vc88 under test: that is the only way the upgrade path can be exercised
if "$BT" verify /tmp/ci/vc85.apk >/dev/null 2>&1; then
  echo "-- the vc85 base already carries a signature"
else
  [ -s /tmp/ci/rig.jks ] || keytool -genkeypair -keystore /tmp/ci/rig.jks -storepass android -keypass android -alias rig \
    -dname "CN=Instinct Rig,O=Instinct,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1
  if [ -n "$ZA" ]; then "$ZA" -p 4 -f /tmp/ci/vc85.apk /tmp/ci/a85.apk >/dev/null 2>&1 && mv /tmp/ci/a85.apk /tmp/ci/vc85.apk; fi
  "$BT" sign --ks /tmp/ci/rig.jks --ks-pass pass:android --key-pass pass:android --out /tmp/ci/s85.apk /tmp/ci/vc85.apk >/dev/null 2>&1 \
    || { echo "-- FAIL: the vc85 base could not be signed for the rig"; exit 1; }
  mv /tmp/ci/s85.apk /tmp/ci/vc85.apk
  echo "-- the vc85 base was unsigned as it came; signed here with the rig key so the upgrade can be exercised"
fi
echo "-- the signer of the vc85 base now:"
"$BT" verify --print-certs /tmp/ci/vc85.apk 2>&1 | grep -iE 'SHA-256 digest' | head -1 | sed 's/^/   /'
echo "-- the signer of the vc88 under test (its own key 42aec598..., on purpose not 0a14e688):"
"$BT" verify --print-certs /tmp/ci/app.apk 2>&1 | grep -iE 'SHA-256 digest' | head -1 | sed 's/^/   /'
adb install /tmp/ci/vc85.apk 2>&1 | tail -2 | sed 's/^/   /'
echo "-- the published vc85, installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
echo "-- now vc88 over it, no uninstall:"
adb install -r /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
echo "-- after the upgrade: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
echo "-- the raw line: [$(r "dumpsys package $PKG" | grep -aE 'versionCode' | head -1)]"
if ! r "dumpsys package $PKG" | grep -a 'versionCode=88' >/dev/null; then
  echo "-- FAIL: the upgrade did not land on vc88"; exit 1
fi

say "1b: the permissions, granted before the app is opened"
echo "-- grant POST_NOTIFICATIONS: [$(r "pm grant $PKG android.permission.POST_NOTIFICATIONS" 2>&1)]"
echo "-- grant CAMERA: [$(r "pm grant $PKG android.permission.CAMERA" 2>&1)]"
echo "-- location is DENIED on purpose, the way a user who refuses would leave it:"
echo "--   fine: [$(r "appops set $PKG COARSE_LOCATION deny" 2>&1)]  [$(r "appops set $PKG FINE_LOCATION deny" 2>&1)]"
echo "--   [$(r "appops get $PKG COARSE_LOCATION" 2>&1)]"
prompt_guard() {
  local lab=$1 i t
  for i in 1 2 3 4 5; do
    dump _pg >/dev/null 2>&1
    t=$(texts _pg)
    case "$t" in
      *"to send you notifications"*|*"always run in the background"*|*"الإشعارات"*)
        echo "-- a system prompt is up on pass $i: [$(echo "$t" | cut -c1-120)]"
        tap_text _pg '^Allow$|Allow|السماح' >/dev/null 2>&1 || adb shell input keyevent 66 >/dev/null 2>&1
        sleep 3 ;;
      *) return 0 ;;
    esac
  done
  dump "$lab" >/dev/null 2>&1
  case "$(texts "$lab")" in
    *"to send you notifications"*|*"always run in the background"*) echo "-- NOT MEASURED: the prompt would not go away on $lab"; return 1 ;;
  esac
  return 0
}
r "logcat -c" >/dev/null 2>&1

say "2: it opens in Arabic"
launch 25
dump A1-home >/dev/null 2>&1
echo "-- the home screen: [$(texts A1-home | cut -c1-800)]"
echo "-- arabic letters on it: [$(texts A1-home | grep -o '[ء-ي]' | head -1 | wc -l)]"
echo "-- arabic-indic digits on it: [$(texts A1-home | grep -oE '[٠-٩]' | tr -d '\n' | head -c 60)]"
shot A1-home
prompt_guard A1-home || true

say "3: the drawer"
tap_text A1-home 'القايمة|القائمة|قائمة|menu|Menu|☰' >/dev/null 2>&1 || echo '-- no drawer control found by text'
sleep 4
dump A2-drawer >/dev/null 2>&1
echo "-- the drawer: [$(texts A2-drawer | cut -c1-700)]"
shot A2-drawer
back 2 >/dev/null 2>&1

say "4: the EN key"
ensure
dump A3-before-en >/dev/null 2>&1
echo "-- the header controls: [$(texts A3-before-en | grep -oE 'EN|en|ع|عربي|English' | tr '\n' ' ')]"
tap_text A3-before-en '^EN$|^En$|EN' >/dev/null 2>&1 || echo '-- the EN key was not found by text'
sleep 6
dump A4-english >/dev/null 2>&1
echo "-- in English: [$(texts A4-english | cut -c1-800)]"
echo "-- arabic letters left on it: [$(texts A4-english | grep -o '[ء-ي]' | wc -l)]"
echo "-- arabic-indic digits left on it: [$(texts A4-english | grep -oE '[٠-٩]' | tr -d '\n' | head -c 40)]"
echo "-- latin digits on it: [$(texts A4-english | grep -oE '[0-9][0-9,٬.]*' | head -6 | tr '\n' ' ')]"
shot A4-english
echo "-- a mutamer card, as the dump has it:"
python3 - "$OUT/ui/A4-english.xml" <<'PYT'
import re,sys
xml=open(sys.argv[1],encoding='utf-8',errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t=m.group(0)
    tx=re.search(r'\btext="([^"]*)"',t)
    if tx and re.search(r'(المحص|المتبق|Collected|Remaining|paid|due|SAR|ر\.س)', tx.group(1), re.I):
        print('   ', tx.group(1)[:160])
PYT
echo "-- the direction, from the dump: [$(grep -ao 'bounds="\[[0-9]*,[0-9]*\]\[[0-9]*,[0-9]*\]"' "$OUT/ui/A4-english.xml" | head -1)]"

say "4b: the pilgrims list and a card, still in English"
ensure
dump A4a-home >/dev/null 2>&1
# the list lives behind the bottom tab whose label is المعتمرين
tap_text A4a-home '^المعتمرين$|^Pilgrims$' >/dev/null 2>&1 || adb shell input tap 540 1800 >/dev/null 2>&1
sleep 6
dump A4a-list >/dev/null 2>&1
echo "-- after the pilgrims tab: [$(texts A4a-list | cut -c1-900)]"
shot A4a-list
# the first row that carries a name opens the card
xy=$(python3 - "$OUT/ui/A4a-list.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if 'clickable="true"' not in t:
        continue
    tx = re.search(r'\btext="([^"]*)"', t)
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not tx or not tx.group(1).strip() or not b:
        continue
    if not re.search(r'[A-Za-zء-ي]{4,}', tx.group(1)):
        continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 < 300:
        continue
    print('%d %d' % (540, (y1 + y2) // 2))
    break
PYT
)
if [ -n "$xy" ]; then
  echo "-- opening the pilgrim at $xy"
  adb shell input tap $xy >/dev/null 2>&1
  sleep 6
  dump A4e-card >/dev/null 2>&1
  echo "-- the pilgrim card: [$(texts A4e-card | cut -c1-900)]"
  echo "-- arabic letters on the card: [$(texts A4e-card | grep -oE '[ء-ي]+' | head -5 | tr '\n' ' ')]"
  shot A4e-card
  echo "-- the print and QR controls: [$(texts A4e-card | grep -oE 'PDF|QR|طباعة|كارت|مشاركة|Print|Share|بطاقة' | sort -u | tr '\n' ' ')]"
  tap_text A4e-card 'PDF|QR|طباعة|بطاقة|Print|Share' >/dev/null 2>&1 || echo '-- no print control on the card'
  sleep 6
  dump A4f-print >/dev/null 2>&1
  echo "-- the print data: [$(texts A4f-print | cut -c1-900)]"
  echo "-- arabic letters in the print data: [$(texts A4f-print | grep -oE '[ء-ي]+' | head -8 | tr '\n' ' ')]"
  shot A4f-print
  back 1 >/dev/null 2>&1
  sleep 2
else
  echo "-- no pilgrim row to open on this screen"
fi
back 1 >/dev/null 2>&1
sleep 2

say "4c: the pilgrims list and a card, still in English"
ensure
dump A4b-list >/dev/null 2>&1
tap_text A4b-list 'المعتمر|Mutamer|Pilgrim|قائمة|List' >/dev/null 2>&1 || echo '-- no list control found by text'
sleep 5
dump A4b-list2 >/dev/null 2>&1
echo "-- the list in English: [$(texts A4b-list2 | cut -c1-700)]"
echo "-- arabic letters left in the list: [$(texts A4b-list2 | grep -o '[ء-ي]' | wc -l)]"
shot A4b-list2
tap_text A4b-list2 'تفاصيل|Details|فتح|Open' >/dev/null 2>&1 || echo '-- no card control found by text'
sleep 5
dump A4c-card >/dev/null 2>&1
echo "-- the card in English: [$(texts A4c-card | cut -c1-700)]"
echo "-- arabic letters on the card: [$(texts A4c-card | grep -o '[ء-ي]' | wc -l)]"
echo "-- latin digits on the card: [$(texts A4c-card | grep -oE '[0-9][0-9,.]*' | head -6 | tr '\n' ' ')]"
shot A4c-card
echo "-- the print and QR controls on the card: [$(texts A4c-card | grep -oE 'PDF|QR|طباعة|كارت|مشاركة|Print|Share' | sort -u | tr '\n' ' ')]"
tap_text A4c-card 'PDF|QR|طباعة|كارت|Print' >/dev/null 2>&1 || echo '-- no print control found'
sleep 6
dump A4d-print >/dev/null 2>&1
echo "-- the print data, which must stay Arabic: [$(texts A4d-print | cut -c1-700)]"
echo "-- arabic letters in the print data: [$(texts A4d-print | grep -o '[ء-ي]' | wc -l)]"
shot A4d-print
back 2 >/dev/null 2>&1
sleep 3

say "5: the ع key"
tap_text A4-english '^ع$|ع|عربي|Arabic' >/dev/null 2>&1 || echo '-- the ع key was not found by text'
sleep 6
dump A5-arabic >/dev/null 2>&1
echo "-- back in Arabic: [$(texts A5-arabic | cut -c1-800)]"
echo "-- arabic-indic digits: [$(texts A5-arabic | grep -oE '[٠-٩][٠-٩٬]*' | head -8 | tr '\n' ' ')]"
shot A5-arabic

say "6: a cold start keeps the choice"
r "am force-stop $PKG" >/dev/null 2>&1
sleep 3
launch 25
dump A6-coldstart >/dev/null 2>&1
echo "-- after closing it from recents and opening it again: [$(texts A6-coldstart | cut -c1-700)]"
echo "-- arabic letters: [$(texts A6-coldstart | grep -o '[ء-ي]' | wc -l)], arabic-indic digits: [$(texts A6-coldstart | grep -oE '[٠-٩]' | tr -d '\n' | head -c 40)]"
shot A6-coldstart

say "6b: a trip file - the attach button and what it offers"
ensure
dump A6-before-file >/dev/null 2>&1
echo "-- the screen before the attach: [$(texts A6-before-file | cut -c1-700)]"
tap_text A6-before-file 'الرحل|رحلة|Trip|ملف|File|مستند' >/dev/null 2>&1 || echo '-- no trip/file control found by text'
sleep 5
dump A7-trip >/dev/null 2>&1
echo "-- the trip screen: [$(texts A7-trip | cut -c1-900)]"
shot A7-trip
echo "-- the attach control: [$(desc_only A7-trip | cut -c1-300)]"
tap_text A7-trip 'إرفاق|مرفق|أرفق|Attach|إضافة ملف|صورة|كاميرا' >/dev/null 2>&1 || echo '-- no attach control found by text'
sleep 5
dump A8-choices >/dev/null 2>&1
echo "-- what the attach button offers: [$(texts A8-choices | cut -c1-700)]"
echo "-- does it ask for the camera and the files: [$(texts A8-choices | grep -oE 'التقاط بالكاميرا|اختيار من الملفات|الكاميرا|الملفات' | tr '\n' ' ')]"
shot A8-choices
echo "-- tapping the camera choice"
tap_text A8-choices 'التقاط بالكاميرا|الكاميرا|Camera' >/dev/null 2>&1 || echo '-- no camera choice'
sleep 8
dump A9-camera >/dev/null 2>&1
echo "-- the foreground after the camera choice: [$(fg)]"
echo "-- what is on screen: [$(texts A9-camera | cut -c1-500)]"
shot A9-camera
adb shell input keyevent 4 >/dev/null 2>&1; sleep 3
adb shell input keyevent 4 >/dev/null 2>&1; sleep 3

say "6c: the attendance map"
ensure
dump A10-before-map >/dev/null 2>&1
tap_text A10-before-map 'الحضور|حضور|Attendance' >/dev/null 2>&1 || echo '-- no attendance control found by text'
sleep 6
dump A11-attendance >/dev/null 2>&1
echo "-- the attendance screen: [$(texts A11-attendance | cut -c1-900)]"
shot A11-attendance
tap_text A11-attendance 'خريطة الحضور|الخريطة|خريطة|Map' >/dev/null 2>&1 || echo '-- no map control found by text'
sleep 6
dump A12-map >/dev/null 2>&1
echo "-- the attendance map: [$(texts A12-map | cut -c1-1200)]"
echo "-- the place groups and their counts: [$(texts A12-map | tr '|' '\n' | grep -aE 'مكان|موقع|عدد|أول|آخر|:' | head -12 | tr '\n' '|')]"
echo "-- the map button: [$(texts A12-map | grep -oE 'افتح على الخريطة|افتح الخريطة|Open map' | head -2 | tr '\n' ' ')]"
shot A12-map
echo "-- what the location denial produced, if anything: [$(texts A12-map | grep -oE 'الموقع|إذن|صلاحية|location' | head -4 | tr '\n' ' ')]"
tap_text A12-map 'افتح على الخريطة|افتح الخريطة|Open map' >/dev/null 2>&1 || echo '-- the map button was not found'
sleep 8
dump A13-opened >/dev/null 2>&1
echo "-- after opening it: the foreground [$(fg)]  on screen [$(texts A13-opened | cut -c1-500)]"
shot A13-opened
echo "-- any location permission dialog: [$(texts A13-opened | grep -oE 'While using the app|Only this time|Don|السماح|رفض' | head -4 | tr '\n' ' ')]"
adb shell input keyevent 4 >/dev/null 2>&1; sleep 3

say "7: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
r "logcat -d -b crash" | tail -30 | sed 's/^/   /'

say "8: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
