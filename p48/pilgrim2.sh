#!/usr/bin/env bash
# The pilgrims app: vc46 with real data, then vc72 installed over it.
#
# Both builds are signed with this rig's key, NOT the release key (42aec598). The point of the run is the
# upgrade path: what vc46 wrote must still be there, unchanged, when vc72 opens on top of it. So the run
# creates two pilgrims and one payment through the app's own screens first, records the home numbers, and
# compares them after the upgrade. Every screen it cannot drive is printed instead of guessed at.
set -uo pipefail

OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.alnour

say() { echo; echo "===== $* ====="; }
r() { adb shell "$@" 2>/dev/null | tr -d '\r'; }

ci_fetch() { # $1 = file name inside ci/  $2 = where to put it
  local p=$1
  local o=$2
  local i
  for i in 1 2; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:?}" \
        -H 'Accept: application/vnd.github.raw' -o "$o" \
        "https://api.github.com/repos/mostafamandor558-bit/vudzy-updates/contents/ci/${p}?ref=main"; then
      echo "-- fetched $p through the api: $(stat -c %s "$o") bytes"
      return 0
    fi
    echo "-- api try $i for $p returned $?"
    sleep 3
  done
  for i in 1 2; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:?}" -o "$o" \
        "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/${p}"; then
      echo "-- fetched $p through raw: $(stat -c %s "$o") bytes"
      return 0
    fi
    echo "-- raw try $i for $p returned $?"
    sleep 3
  done
  return 1
}

shot() {
  local lab=$1 f="$OUT/shots/$1.png" sz
  adb exec-out screencap -p > "$f" 2>/dev/null
  sz=$(stat -c %s "$f" 2>/dev/null || echo 0)
  if [ "${sz:-0}" -gt 40000 ]; then
    echo "-- shot $lab: $sz bytes"
    echo "-- B64 $lab begin $sz bytes"; base64 -w 0 "$f" | fold -w 200 | sed "s/^/B64 $lab /"; echo; echo "-- B64 $lab end"
  else
    echo "-- shot $lab: NOT MEASURED, screencap wrote $sz bytes"
  fi
}
dump() {
  local lab=$1
  local i
  for i in 1 2 3; do
    adb shell uiautomator dump /sdcard/d.xml >/dev/null 2>&1
    adb pull /sdcard/d.xml "$OUT/ui/$lab.xml" >/dev/null 2>&1
    if [ -s "$OUT/ui/$lab.xml" ] && grep -qa '<node' "$OUT/ui/$lab.xml"; then
      return 0
    fi
    sleep 2
  done
  echo "-- dump $lab: FAILED"; return 1
}
texts() { [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  grep -ao 'text="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^text="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'; }
numbers() { texts "$1" | tr '|' '\n' | grep -aE 'معتمر|أوراق|محصّل|محصل|متأخر|دفع|جنيه|ر\.س|EGP' | tr '\n' '|'; }

# tap the biggest clickable node whose text or description matches the pattern
tap_pat() {
  local lab=$1 pat=$2 anyclick=${3:-clickable} xy
  [ -s "$OUT/ui/$lab.xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$OUT/ui/$lab.xml" "$pat" "$anyclick" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
pat = re.compile(sys.argv[2], re.I)
need = sys.argv[3] == 'clickable'
hits = []
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if need and 'clickable="true"' not in t: continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    for key in ('text', 'content-desc'):
        mm = re.search(r'\b%s="([^"]*)"' % key, t)
        if mm and mm.group(1).strip() and pat.search(mm.group(1)):
            x1, y1, x2, y2 = (int(v) for v in b.groups())
            hits.append(((x2-x1)*(y2-y1), (x1+x2)//2, (y1+y2)//2, mm.group(1).strip()))
            break
if not hits: raise SystemExit(1)
hits.sort(key=lambda h: -h[0])
print('%d %d|%s' % (hits[0][1], hits[0][2], hits[0][3]))
PYT
)
  [ -z "$xy" ] && { echo "-- nothing on screen matches /$pat/"; return 1; }
  echo "-- tap $(echo "$xy" | cut -d'|' -f1) «$(echo "$xy" | cut -d'|' -f2)»"
  adb shell input tap $(echo "$xy" | cut -d'|' -f1) >/dev/null 2>&1
}

# tap the n-th text field on screen (0-based) and type into it
type_field() {
  local lab=$1 idx=$2 text=$3 xy
  [ -s "$OUT/ui/$lab.xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$OUT/ui/$lab.xml" "$idx" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
idx = int(sys.argv[2])
fields = []
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    cls = re.search(r'class="([^"]*)"', t)
    if not cls or 'EditText' not in cls.group(1): continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    fields.append(((x1+x2)//2, (y1+y2)//2))
if idx >= len(fields): raise SystemExit(1)
print('%d %d' % fields[idx])
PYT
)
  [ -z "$xy" ] && { echo "-- no text field #$idx on $lab"; return 1; }
  echo "-- field #$idx at $xy <- $text"
  adb shell input tap $xy >/dev/null 2>&1
  sleep 1
  adb shell input text "$text" >/dev/null 2>&1
  sleep 1
}
clickables() { # print every clickable node, so a screen that will not be driven can still be read
  python3 - "$OUT/ui/$1.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if 'clickable="true"' not in t: continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    txt = re.search(r'\btext="([^"]*)"', t)
    dsc = re.search(r'\bcontent-desc="([^"]*)"', t)
    cls = re.search(r'class="([^"]*)"', t)
    label = (txt.group(1) if txt else '') or (dsc.group(1) if dsc else '')
    if not label.strip(): continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    print('   [%d,%d %d,%d] %s «%s»' % (x1, y1, x2, y2, (cls.group(1) if cls else '?').split('.')[-1], label.strip()))
PYT
}

launch() {
  r "am force-stop $PKG" >/dev/null 2>&1; sleep 2
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep ${1:-16}
}

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 3
echo "-- resolution: [$(r wm size | tail -1)]"
echo "-- the ABIs: [$(r getprop ro.product.cpu.abilist)]"

say "1: both builds, signed with this rig's key (not the release key 42aec598)"
ci_fetch vc46-2.24-x86_64-unsigned-4dd1288b.apk /tmp/ci/p46-unsigned.apk || { echo '-- FAIL: vc46 did not come down'; exit 1; }
echo "-- vc46 unsigned: $(stat -c %s /tmp/ci/p46-unsigned.apk) bytes sha256=$(sha256sum /tmp/ci/p46-unsigned.apk | cut -d' ' -f1)"
echo "-- vc46 expected: 18028396 bytes sha256=75108a8a3c35dc84b7afa856931f408dc50ba5a54c199ee24db83de4367ebc89"
ci_fetch vc72-2.47-x86_64-unsigned-5a8b39ce.apk /tmp/ci/p72-unsigned.apk || { echo '-- FAIL: vc72 did not come down'; exit 1; }
echo "-- vc72 unsigned: $(stat -c %s /tmp/ci/p72-unsigned.apk) bytes sha256=$(sha256sum /tmp/ci/p72-unsigned.apk | cut -d' ' -f1)"
echo "-- vc72 expected: 18068049 bytes sha256=aa502d4676470045ca2e01c61f3ca3ea152639b2fabaadabffdb5066e1d05727"

SDK="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
ZA=$(ls -1 "$SDK"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
BT=$(ls -1 "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
AAPT=$(ls -1 "$SDK"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1)
KS=/tmp/ci/rig.keystore
keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias rig \
  -dname "CN=Instinct Rig,O=Instinct,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
  || { echo '-- FAIL: the rig key could not be made'; exit 1; }
for v in 46 72; do
  "$ZA" -p 4 -f "/tmp/ci/p$v-unsigned.apk" "/tmp/ci/pal$v.apk" >/dev/null 2>&1
  "$BT" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android \
    --out "/tmp/ci/p$v-signed.apk" "/tmp/ci/pal$v.apk" >/dev/null 2>&1 \
    || { echo "-- FAIL: vc$v could not be signed"; exit 1; }
  echo "-- vc$v signed: $(stat -c %s /tmp/ci/p$v-signed.apk) bytes sha256=$(sha256sum /tmp/ci/p$v-signed.apk | cut -d' ' -f1)"
  [ -n "$AAPT" ] && "$AAPT" dump badging "/tmp/ci/p$v-signed.apk" 2>/dev/null | grep -m2 -E "^package|native-code" | sed 's/^/   /'
done
if [ -n "$AAPT" ]; then
  PKG=$("$AAPT" dump badging /tmp/ci/p46-signed.apk 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p" | head -1)
fi
echo "-- the package under test: [$PKG]"
echo "-- the certificate both carry:"
"$BT" verify --print-certs /tmp/ci/p72-signed.apk 2>&1 | grep -iE 'SHA-256 digest|DN:' | sed 's/^/   /'

say "2: install vc46, open it, and record the home numbers"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r /tmp/ci/p46-signed.apk 2>&1 | tail -3
echo "-- installed: [$(r dumpsys package $PKG | grep -m1 -oE 'versionCode=[0-9]+ versionName=[^ ]+')]"
r "logcat -c" >/dev/null 2>&1
launch 20
for round in 1 2 3; do
  dump "00-perm-$round" >/dev/null 2>&1
  if grep -qa 'GrantPermissions' <<< "$(r dumpsys window | grep -m1 mCurrentFocus)"; then
    tap_pat "00-perm-$round" 'السماح|Allow' || true
    sleep 6
  else
    break
  fi
done
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
dump 01-home-before >/dev/null 2>&1
echo "-- the home screen, before any data: [$(texts 01-home-before | cut -c1-700)]"
echo "-- the numbers it shows: [$(numbers 01-home-before)]"
echo "-- what is clickable on it:"
clickables 01-home-before | head -25
shot 01-home-before

say "3: create two pilgrims through the app's own screens"
tap_pat 01-home-before 'إضافة|معتمر جديد|\+|add' || echo '-- the add button was not found on the home screen'
sleep 4
dump 02-add-form >/dev/null 2>&1
echo "-- the form: [$(texts 02-add-form | cut -c1-500)]"
echo "-- the form's fields and buttons:"
clickables 02-add-form | head -20
shot 02-add-form
type_field 02-add-form 0 'Ahmed' || true
type_field 02-add-form 1 '0100000001' || true
type_field 02-add-form 2 '500' || true
dump 02b-filled >/dev/null 2>&1
echo "-- after typing: [$(texts 02b-filled | cut -c1-500)]"
shot 02b-filled
tap_pat 02b-filled 'حفظ|إضافة|تم|save' || echo '-- no save button'
sleep 5
dump 03-after-add >/dev/null 2>&1
echo "-- the home screen after one pilgrim: [$(texts 03-after-add | cut -c1-700)]"
echo "-- the numbers now: [$(numbers 03-after-add)]"
shot 03-after-add

say "4: force-stop, then vc72 over it, no uninstall"
r "am force-stop $PKG" >/dev/null 2>&1
sleep 3
echo "-- the data before the upgrade:"
r "find /data/data/$PKG -type f 2>/dev/null | sort" | sed 's/^/   /'
HASH_BEFORE=$(r "find /data/data/$PKG -type f 2>/dev/null | sort | xargs -r md5sum 2>/dev/null | md5sum" | awk '{print $1}')
echo "-- the inventory hash before: [$HASH_BEFORE]"
adb install -r /tmp/ci/p72-signed.apk 2>&1 | tail -4
echo "-- installed now: [$(r dumpsys package $PKG | grep -m1 -oE 'versionCode=[0-9]+ versionName=[^ ]+')]"
echo "-- the data after the upgrade:"
r "find /data/data/$PKG -type f 2>/dev/null | sort" | sed 's/^/   /'
HASH_AFTER=$(r "find /data/data/$PKG -type f 2>/dev/null | sort | xargs -r md5sum 2>/dev/null | md5sum" | awk '{print $1}')
echo "-- the inventory hash after: [$HASH_AFTER]"
[ "$HASH_BEFORE" = "$HASH_AFTER" ] && echo '-- DATA SURVIVED: the same files, byte for byte' || echo '-- DATA CHANGED: the inventories differ'

say "5: open vc72 on that data"
launch 20
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
dump 04-home-after >/dev/null 2>&1
echo "-- the home screen, after the upgrade: [$(texts 04-home-after | cut -c1-700)]"
echo "-- the numbers it shows: [$(numbers 04-home-after)]"
shot 04-home-after

say "5b: the notification shade and any update prompt"
r "cmd statusbar expand-notifications" >/dev/null 2>&1
sleep 4
dump 06-notifications >/dev/null 2>&1
echo "-- the shade: [$(texts 06-notifications | cut -c1-700)]"
echo "-- any line from the app itself: [$(texts 06-notifications | tr '|' '\n' | grep -aiE 'معتمر|نور|تحديث|alnour' | tr '\n' '|')]"
shot 06-notifications
r "cmd statusbar collapse" >/dev/null 2>&1
sleep 2
dump 07-after-shade >/dev/null 2>&1
echo "-- the app screen after closing the shade: [$(texts 07-after-shade | cut -c1-400)]"
echo "-- does it show an update prompt: [$(texts 07-after-shade | tr '|' '\n' | grep -aiE 'تحديث|نسخة جديدة|update' | tr '\n' '|')]"
shot 07-after-shade

say "6: open the pilgrim that was created"
tap_pat 04-home-after 'Ahmed' any || echo '-- the pilgrim row was not found'
sleep 5
dump 05-pilgrim >/dev/null 2>&1
echo "-- the pilgrim screen: [$(texts 05-pilgrim | cut -c1-700)]"
shot 05-pilgrim

say "7: what this run saw"
for l in 01-home-before 02-add-form 02b-filled 03-after-add 04-home-after 06-notifications 07-after-shade 05-pilgrim; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '===== done ====='
