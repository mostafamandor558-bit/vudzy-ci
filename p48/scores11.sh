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
sig() { texts "$1" 2>/dev/null | md5sum | cut -d' ' -f1; }
tap_nav() { # $1 = dump label, $2 = regex: tap it, and if nothing changes, scroll down and try again
  local lab=$1 pat=$2 before after
  dump "$lab" >/dev/null 2>&1; before=$(sig "$lab")
  tap_text "$lab" "$pat" >/dev/null 2>&1 || echo "-- no node matching /$pat/ on $lab"
  sleep 6; dump "$lab" >/dev/null 2>&1; after=$(sig "$lab")
  if [ "$before" = "$after" ]; then
    echo "-- the tap on /$pat/ changed nothing; scrolling down and trying once more"
    adb shell input swipe 540 1450 540 700 400 >/dev/null 2>&1; sleep 3
    dump "$lab" >/dev/null 2>&1
    tap_text "$lab" "$pat" >/dev/null 2>&1
    sleep 6; dump "$lab" >/dev/null 2>&1
    [ "$before" = "$(sig "$lab")" ] && echo "-- still unchanged after the scroll"
  fi
  echo "-- the screen after tapping /$pat/: [$(texts "$lab" | cut -c1-300)]"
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
  local f a
  f=$(fg); a=$(alive)
  case "$f" in
    "$PKG"/*) : ;;
    "") if [ -n "$a" ]; then echo "-- the foreground could not be read, but the app is alive: [$a]; not relaunching"; return 0; fi
        echo "-- the app is not running; opening it again"; dismiss; launch 18 ;;
    *) echo "-- the foreground was [$f], not the app; opening it again"; dismiss; launch 18 ;;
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
# vudzy scores 1.8.0 (vc90), the first build written from scratch: a smoke walk of every screen,
# both languages, an empty search and a tab with the network off.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.scores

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
r "svc wifi enable" >/dev/null 2>&1
sleep 3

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
say "0b: the packaging gate, before anything is installed"
if packaging_gate /tmp/ci/app.apk; then
  echo "-- the packaging is sound"
else
  echo "-- REJECT PACKAGING: resources.arsc is deflated or not 4-byte aligned; Android 11+ will refuse this apk, so nothing was installed"
  exit 1
fi

say "1: vc93 first, then vc94 over it"
echo "-- /tmp/ci/app.apk: $(stat -c %s /tmp/ci/app.apk 2>/dev/null) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)" != "f40d0ec49ba82a69e8f34ea6cecaea1bbd9d292d21cac0967246bd3d289658d6" ]; then
  echo "-- FAIL: the apk that came down is not vc94 the parent sent (372a9458...c0d6)"; exit 1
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

# the published vc89 first, then vc92 over it with -r: an upgrade, not a fresh install
ci_fetch "VudzyScores-1.8.3-vc93-signed-fe8c9a9a.apk" /tmp/ci/vc93.apk || { echo "-- FAIL: the published vc93 did not come down"; exit 1; }
echo "-- the published vc93: $(stat -c %s /tmp/ci/vc93.apk) bytes sha256=$(sha256sum /tmp/ci/vc93.apk | cut -d' ' -f1)"
adb install /tmp/ci/vc93.apk 2>&1 | tail -2 | sed 's/^/   /'
echo "-- vc93 installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
echo "-- now vc94 over it, no uninstall:"
adb install -r /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
echo "-- after the upgrade: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
if ! r "dumpsys package $PKG" | grep -a 'versionCode=94' >/dev/null; then echo "-- FAIL: the upgrade did not land on vc94"; exit 1; fi
r "logcat -c" >/dev/null 2>&1

say "1b: the permissions, granted before the app is opened"
echo "-- grant POST_NOTIFICATIONS: [$(r "pm grant $PKG android.permission.POST_NOTIFICATIONS" 2>&1)]"
r "logcat -c" >/dev/null 2>&1

say "2: it opens"
launch 30
dump S1-home >/dev/null 2>&1
echo "-- the first screen: [$(texts S1-home | cut -c1-900)]"
echo "-- the process: [$(alive)]  the foreground: [$(fg)]"
shot S1-home

say "3: the matches screen, the day strip, the chips"
echo "-- the day strip and chips: [$(texts S1-home | grep -oE 'الكل|مباشر|اليوم|أمس|غدا|غداً|[٠-٩]+/[٠-٩]+|[0-9]+/[0-9]+|All|Live' | tr '\n' ' ')]"
tap_text S1-home '^مباشر$|^Live$' >/dev/null 2>&1 && { sleep 4; dump S2-live >/dev/null 2>&1; echo "-- live: [$(texts S2-live | cut -c1-600)]"; shot S2-live; }
tap_text S2-live '^الكل$|^All$' >/dev/null 2>&1 || tap_text S1-home '^الكل$|^All$' >/dev/null 2>&1
sleep 3
dump S3-all >/dev/null 2>&1
echo "-- all: [$(texts S3-all | cut -c1-600)]"
shot S3-all

say "4: a match, and the tabs inside it"
ensure
dump S4-before-match >/dev/null 2>&1
python3 - "$OUT/ui/S4-before-match.xml" <<'PYT' > /tmp/matchxy
import re,sys
xml=open(sys.argv[1],encoding='utf-8',errors='replace').read()
best=None
for m in re.finditer(r'<node\b[^>]*>', xml):
    t=m.group(0)
    cl=re.search(r'\bclickable="true"', t)
    b=re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not cl or not b: continue
    x1,y1,x2,y2=(int(v) for v in b.groups())
    if y2-y1 < 90 or y2-y1 > 420: continue
    if y1 < 200 or y1 > 1500: continue
    tx=re.search(r'\btext="([^"]*)"', t)
    if tx and tx.group(1).strip() and re.search(r'[A-Za-zء-ي]{3,}', tx.group(1)):
        print('%d %d' % (540,(y1+y2)//2)); raise SystemExit(0)
PYT
xy=$(cat /tmp/matchxy)
if [ -n "$xy" ]; then
  echo "-- opening the match at $xy"
  adb shell input tap $xy >/dev/null 2>&1
  sleep 6
  dump S5-match >/dev/null 2>&1
  echo "-- the match screen: [$(texts S5-match | cut -c1-900)]"
  shot S5-match
  echo "-- the tabs inside the match: [$(texts S5-match | grep -oE 'ملخص|تشكيل|إحصائيات|أحداث|ترتيب|Summary|Lineups|Stats|Events' | tr '\n' ' ')]"
  for tab in 'ملخص' 'تشكيل' 'إحصائيات' 'أحداث'; do
    tap_text S5-match "^$tab$|$tab" >/dev/null 2>&1 || { echo "-- tab [$tab] not on this screen"; continue; }
    sleep 4
    dump "S5-$tab" >/dev/null 2>&1
    echo "-- tab [$tab]: [$(texts "S5-$tab" | cut -c1-500)]"
    shot "S5-$tab"
  done
else
  echo "-- no match row found on this screen"
fi

say "4c: the live line, twice, four seconds apart"
ensure
dump L1 >/dev/null 2>&1
echo "-- the update line now: [$(texts L1 | grep -oE 'آخر تحديث[^|]*|بيتحدث[^|]*' | head -2 | tr '\n' ' ')]"
sleep 4
dump L2 >/dev/null 2>&1
echo "-- the update line four seconds later: [$(texts L2 | grep -oE 'آخر تحديث[^|]*|بيتحدث[^|]*' | head -2 | tr '\n' ' ')]"
echo "-- the two lines differ: [$( [ "$(texts L1 | grep -oE 'آخر تحديث[^|]*')" != "$(texts L2 | grep -oE 'آخر تحديث[^|]*')" ] && echo yes || echo no )]"
echo "-- the score rows on the first dump: [$(texts L1 | grep -oE '[٠-٩]+' | head -12 | tr '\n' ' ')]"
shot L2

say "5: the league, the team, the settings"
ensure
adb shell input keyevent 4 >/dev/null 2>&1
sleep 3
dump S9-home-again >/dev/null 2>&1
tap_nav S9-home-again 'الإعدادات|Settings'
sleep 5
dump S9-settings >/dev/null 2>&1
echo "-- the settings tab: [$(texts S9-settings | cut -c1-700)]"
shot S9-settings
ensure
tap_text S5-match 'الدوري|League|ترتيب|Table' >/dev/null 2>&1 || echo '-- no league control on the match screen'
sleep 5
dump S6-league >/dev/null 2>&1
echo "-- the league: [$(texts S6-league | cut -c1-700)]"
shot S6-league
tap_text S6-league 'هدافين|Scorers|Top scorers' >/dev/null 2>&1 && { sleep 4; dump S7-scorers >/dev/null 2>&1; echo "-- scorers: [$(texts S7-scorers | cut -c1-600)]"; shot S7-scorers; }
ensure
tap_text S6-league 'الإعدادات|Settings|إعدادات' >/dev/null 2>&1 || echo '-- no settings control found'
sleep 5
dump S8-settings >/dev/null 2>&1
echo "-- the settings: [$(texts S8-settings | cut -c1-700)]"
shot S8-settings

say "6: the language"
ensure
tap_text S8-settings '^EN$|English|الإنجليزية' >/dev/null 2>&1 && { sleep 5; dump S9-en >/dev/null 2>&1; echo "-- English: [$(texts S9-en | cut -c1-700)]"; echo "-- arabic-indic digits left: [$(texts S9-en | grep -oE '[٠-٩]' | tr -d '\n')]"; echo "-- latin digits: [$(texts S9-en | grep -oE '[0-9][0-9:/-]*' | head -6 | tr '\n' ' ')]"; shot S9-en; }
tap_text S9-en '^ع$|عربي|Arabic' >/dev/null 2>&1 && { sleep 5; dump S10-ar >/dev/null 2>&1; echo "-- back to Arabic: [$(texts S10-ar | cut -c1-700)]"; echo "-- arabic-indic digits: [$(texts S10-ar | grep -oE '[٠-٩][٠-٩:/٬]*' | head -6 | tr '\n' ' ')]"; shot S10-ar; }

say "7: an empty search, then the network off"
ensure
tap_text S10-ar 'بحث|Search' >/dev/null 2>&1 || tap_text S9-en 'بحث|Search' >/dev/null 2>&1 || echo '-- no search control found'
sleep 4
dump S11-search >/dev/null 2>&1
tap_edit S11-search 'بحث|Search' 'zzzqx' >/dev/null 2>&1 || adb shell input text 'zzzqx' >/dev/null 2>&1
sleep 5
dump S12-empty >/dev/null 2>&1
echo "-- an empty search: [$(texts S12-empty | cut -c1-600)]"
shot S12-empty

r "svc wifi disable" >/dev/null 2>&1
r "settings put global airplane_mode_on 1" >/dev/null 2>&1
r "am broadcast -a android.intent.action.AIRPLANE_MODE --ez state true" >/dev/null 2>&1
sleep 6
ensure
dump S13-offline >/dev/null 2>&1
echo "-- with the network off: [$(texts S13-offline | cut -c1-700)]"
shot S13-offline
r "settings put global airplane_mode_on 0" >/dev/null 2>&1
r "am broadcast -a android.intent.action.AIRPLANE_MODE --ez state false" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1

say "7b: the notifications, as the device recorded them"
echo "-- notification records for this package: [$(r "dumpsys notification --noredact" | grep -ac "$PKG")]"
echo "-- registration lines:"
r "logcat -d" | grep -aiE 'Firebase|FCM|registration|registerForRemoteNotifications|notification.*(fail|error)' | tail -12 | sed 's/^/   /'
echo "-- posted notifications: [$(r "dumpsys notification --noredact" | grep -aA3 "$PKG" | grep -acE 'NotificationRecord')]"

say "9: sixty seconds with the app open, watching for a crash or an ANR"
ensure
r "logcat -c" >/dev/null 2>&1
dump S0 >/dev/null 2>&1
echo "-- the line as the watch starts: [$(texts S0 | tr '|' '\n' | grep -aE 'آخر تحديث' | head -1)]"
for i in 1 2 3 4 5 6; do
  sleep 10
  echo "-- +$((i*10))s: alive [$(alive)]  foreground [$(fg)]  crashes [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]  ANRs [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
done
dump S1 >/dev/null 2>&1
echo "-- the line after sixty seconds: [$(texts S1 | tr '|' '\n' | grep -aE 'آخر تحديث' | head -1)]"
L1=$(texts S0 | tr '|' '\n' | grep -aE 'آخر تحديث' | head -1); L2=$(texts S1 | tr '|' '\n' | grep -aE 'آخر تحديث' | head -1)
echo "-- the two lines are the same: [$([ "$L1" = "$L2" ] && echo yes || echo no)]"
echo "-- what the screen says about live: [$(texts S1 | grep -aoE 'مباشر[^|]{0,40}|مفيش مباريات[^|]{0,60}|بيتحدث كل [^|•]{0,20}' | head -4 | tr '\n' '|')]"
shot S1
say "9b: the settings, from the bottom bar"
tap_exact S1 'الإعدادات' || tap_text S1 'الإعدادات|Settings' >/dev/null 2>&1 || echo '-- the settings tab was not found'
sleep 6
dump S2 >/dev/null 2>&1
echo "-- the foreground after tapping settings: [$(fg)]"
echo "-- the settings screen: [$(texts S2 | cut -c1-900)]"
shot S2
echo "-- the crash buffer in full:"
r "logcat -d -b crash" | tail -30 | sed 's/^/   /'

say "8: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
r "logcat -d -b crash" | tail -40 | sed 's/^/   /'

say "9: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
