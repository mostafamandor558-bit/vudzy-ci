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
if [ "$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)" != "110997992460ce5058520d9e7da55c0ff97bafa1c2dcb1cfeff2501d0c19a7f6" ]; then
  echo "-- FAIL: the apk that came down is not vc88 the parent sent (11099799...a7f6)"; exit 1
fi
if [ "$(stat -c %s /tmp/ci/app.apk)" != "18521681" ]; then
  echo "-- FAIL: vc88 should be 18,521,681 bytes"; exit 1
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

ci_fetch "alnour-mutamers-v2.60-vc85-x86_64-signed-a79d599b.apk" /tmp/ci/vc85.apk || { echo "-- FAIL: the published vc85 did not come down from ci/"; exit 1; }
echo "-- the published vc85: $(stat -c %s /tmp/ci/vc85.apk) bytes sha256=$(sha256sum /tmp/ci/vc85.apk | cut -d' ' -f1)"
echo "-- the signer of the published vc85:"
"$BT" verify --print-certs /tmp/ci/vc85.apk 2>&1 | grep -iE 'SHA-256 digest' | head -1 | sed 's/^/   /'
echo "-- the signer of the vc85 base now:"
"$BT" verify --print-certs /tmp/ci/vc85.apk 2>&1 | grep -iE 'SHA-256 digest' | head -1 | sed 's/^/   /'
echo "-- the signer of the vc88 under test (its own key 42aec598..., on purpose not 0a14e688):"
"$BT" verify --print-certs /tmp/ci/app.apk 2>&1 | grep -iE 'SHA-256 digest' | head -1 | sed 's/^/   /'
adb install /tmp/ci/vc85.apk 2>&1 | tail -2 | sed 's/^/   /'
echo "-- the published vc85, installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
echo "-- now vc88 over it, no uninstall:"
adb install -r /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
echo "-- after the upgrade: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
INST=$(r "dumpsys package $PKG" | grep -aE 'versionCode' | head -1)
echo "-- the raw line: [$INST]"
case "$INST" in
  *versionCode=88*) echo "-- vc88 is on the device" ;;
  *) echo "-- FAIL: the upgrade did not land on vc88 (read back [$INST])"; exit 1 ;;
esac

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
prompt_guard A1-home || true
dump A1-home >/dev/null 2>&1
echo "-- the home screen: [$(texts A1-home | cut -c1-500)]"

say "3: the manifest - how many location permissions it asks for"
AAPT=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -1)
if [ -n "$AAPT" ]; then
  "$AAPT" dump permissions /tmp/ci/app.apk 2>/dev/null | sed 's/^/   /' | head -20
  echo "-- location permissions in the manifest: [$("$AAPT" dump permissions /tmp/ci/app.apk 2>/dev/null | grep -acE 'ACCESS_FINE_LOCATION|ACCESS_COARSE_LOCATION|ACCESS_BACKGROUND_LOCATION')]"
else
  echo "-- aapt2 is not on this runner; falling back to the strings in the binary manifest"
  unzip -p /tmp/ci/app.apk AndroidManifest.xml 2>/dev/null | strings | grep -acE 'ACCESS_FINE_LOCATION|ACCESS_COARSE_LOCATION' | sed 's/^/   location strings: /'
fi

say "4: the trip files - home, الرحلات, the trip row, the round FAB"
ensure
dump T1-home >/dev/null 2>&1
tap_nav T1-home 'الرحلات|Trips'
sleep 6
dump T2-trips >/dev/null 2>&1
echo "-- the trips screen: [$(texts T2-trips | cut -c1-700)]"
shot T2-trips
# the trip row itself, not the edit control
python3 - "$OUT/ui/T2-trips.xml" > /tmp/rowxy <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
best = None
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if not re.search(r'\bclickable="true"', t): continue
    txt = (re.search(r'\btext="([^"]*)"', t) or [None, ''])[1]
    if not txt or len(txt) < 3: continue
    if re.search(r'تعديل|حذف|Edit|Delete', txt): continue
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    best = '%d %d' % ((x1+x2)//2, (y1+y2)//2)
    print(best); break
PYT
ROW=$(head -1 /tmp/rowxy)
if [ -n "$ROW" ]; then
  echo "-- tapping the trip row at $ROW"
  adb shell input tap $ROW >/dev/null 2>&1
  sleep 7
  dump T3-trip >/dev/null 2>&1
  echo "-- the trip screen: [$(texts T3-trip | cut -c1-800)]"
  shot T3-trip
  echo "-- the files control: [$(desc_only T3-trip | cut -c1-400)]"
  tap_text T3-trip 'ملفات الرحلة|Trip files|الملفات|Files' >/dev/null 2>&1 || echo '-- no files control'
  sleep 6
  dump T4-files >/dev/null 2>&1
  echo "-- the files screen: [$(texts T4-files | cut -c1-800)]"
  echo "-- its descriptions: [$(desc_only T4-files | cut -c1-400)]"
  shot T4-files
  echo "-- the add FAB, by its contentDescription"
  tap_text T4-files 'إضافة ملفات|Add files' >/dev/null 2>&1 || {
    echo "-- not found by description; tapping the round FAB by coordinates"
    adb shell input tap 960 1720 >/dev/null 2>&1
  }
  sleep 6
  dump T5-dialog >/dev/null 2>&1
  echo "-- what the add button offers: [$(texts T5-dialog | cut -c1-600)]"
  echo "-- camera and files: [$(texts T5-dialog | grep -oE 'التقاط بالكاميرا|Take with the camera|اختيار من الملفات|Choose from files' | tr '\n' '|')]"
  shot T5-dialog
  tap_text T5-dialog 'التقاط بالكاميرا|Take with the camera' >/dev/null 2>&1 || echo '-- no camera choice'
  sleep 9
  dump T6-camera >/dev/null 2>&1
  echo "-- after the camera choice: the foreground [$(fg)]  on screen [$(texts T6-camera | cut -c1-400)]"
  shot T6-camera
  adb shell input keyevent 4 >/dev/null 2>&1; sleep 3
else
  echo '-- NOT MEASURED: no trip row found on the trips screen'
fi

say "5: the attendance board, a check-in, and the map"
ensure
dump H1-home >/dev/null 2>&1
tap_text H1-home 'لوحة الحضور|Attendance board' >/dev/null 2>&1 || echo '-- no attendance board control'
sleep 7
dump H2-board >/dev/null 2>&1
echo "-- the board: [$(texts H2-board | cut -c1-800)]"
shot H2-board
echo "-- a pilgrim square, long-pressed to record attendance"
python3 - "$OUT/ui/H2-board.xml" > /tmp/sqx <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    txt = (re.search(r'\btext="([^"]*)"', t) or [None, ''])[1]
    dsc = (re.search(r'\bcontent-desc="([^"]*)"', t) or [None, ''])[1]
    if not txt and not dsc: continue
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 < 300 or y2 > 1600: continue
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); break
PYT
SQ=$(head -1 /tmp/sqx)
if [ -n "$SQ" ]; then
  echo "-- long-press at $SQ"
  adb shell input swipe $SQ $SQ 1200 >/dev/null 2>&1
  sleep 6
  dump H3-checked >/dev/null 2>&1
  echo "-- after the long press: [$(texts H3-checked | cut -c1-800)]"
  shot H3-checked
  echo "-- the map button in the header: [$(texts H3-checked | grep -oE 'خريطة الحضور|Attendance map' | head -1)]"
  tap_text H3-checked 'خريطة الحضور|Attendance map' >/dev/null 2>&1 || echo '-- no map control in the header'
  sleep 8
  dump H4-map >/dev/null 2>&1
  echo "-- the attendance map: [$(texts H4-map | cut -c1-1200)]"
  echo "-- per-place counts and times: [$(texts H4-map | grep -oE 'عدد التسجيلات[^|]{0,30}|[0-9٠-٩]+ · [0-9٠-٩:]+ ?— ?[0-9٠-٩:]+' | head -6 | tr '\n' '|')]"
  echo "-- open-on-map buttons: [$(texts H4-map | grep -oE 'افتح على الخريطة|Open on the map' | head -3 | tr '\n' '|')]"
  echo "-- disabled places: [$(texts H4-map | grep -oE 'مفيش إحداثيات للمكان ده[^|]{0,30}' | head -2 | tr '\n' '|')]"
  shot H4-map
else
  echo '-- NOT MEASURED: no square to long-press on the board'
fi

say "6: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"

say "7: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
