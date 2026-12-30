#!/usr/bin/env bash
# vc75 with real pilgrims in it: add them through the app, upgrade, then destroy the database.
#
# The home screen has exactly one clickable thing: a card with resource-id btnReady. Pilgrims are added from
# the screen behind it, so this run taps the card by its id rather than by a title that is not clickable, and
# prints that screen's controls so a missing add button is visible instead of silent.
set -uo pipefail

OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=com.alnour.mutamers

say() { echo; echo "===== $* ====="; }
r() { adb shell "$@" 2>/dev/null | tr -d '\r'; }

ci_fetch() {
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
  if [ "${sz:-0}" -gt 20000 ]; then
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
numbers() { texts "$1" | tr '|' '\n' | grep -aE 'معتمر|أوراق|محصّل|محصل|متأخر|جنيه|متبقي|رجّعت|رجعت|احتياطي' | tr '\n' '|'; }

tap_id() { # $1 dump label, $2 resource-id (last segment)
  local lab=$1 want=$2 xy
  [ -s "$OUT/ui/$lab.xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$OUT/ui/$lab.xml" "$want" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
want = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    rid = re.search(r'resource-id="([^"]*)"', t)
    if not rid or rid.group(1).split('/')[-1] != want: continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no node with id $want on $lab"; return 1; }
  echo "-- tap id=$want at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}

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

clickables() {
  python3 - "$OUT/ui/$1.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
n = 0
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if 'clickable="true"' not in t: continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    txt = re.search(r'\btext="([^"]*)"', t)
    dsc = re.search(r'\bcontent-desc="([^"]*)"', t)
    cls = re.search(r'class="([^"]*)"', t)
    rid = re.search(r'resource-id="([^"]*)"', t)
    label = (txt.group(1) if txt else '') or (dsc.group(1) if dsc else '')
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    n += 1
    print('   [%d,%d %d,%d] %s id=%s «%s»' % (x1, y1, x2, y2, (cls.group(1) if cls else '?').split('.')[-1],
          (rid.group(1) if rid else '-').split('/')[-1], label.strip()))
    if n >= 30: break
PYT
}

db_dir() { r "ls -l /data/data/$PKG/databases/ 2>/dev/null" | sed 's/^/   /'; }
launch() {
  r "am force-stop $PKG" >/dev/null 2>&1; sleep 2
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep ${1:-18}
}

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 3
echo "-- resolution: [$(r wm size | tail -1)]"

say "1: the builds, signed with the rig key (not the release key)"
ci_fetch vc46-2.24-x86_64-unsigned-4dd1288b.apk /tmp/ci/g46-unsigned.apk || { echo '-- FAIL: vc46 did not come down'; exit 1; }
ci_fetch vc75-2.50-x86_64-unsigned-abdc9674.apk /tmp/ci/g75-unsigned.apk || { echo '-- FAIL: vc75 did not come down'; exit 1; }
echo "-- vc46 unsigned sha256=$(sha256sum /tmp/ci/g46-unsigned.apk | cut -d' ' -f1)"
echo "-- vc75 unsigned sha256=$(sha256sum /tmp/ci/g75-unsigned.apk | cut -d' ' -f1)"
SDK="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
ZA=$(ls -1 "$SDK"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
BT=$(ls -1 "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
KS=/tmp/ci/rig.keystore
keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias rig \
  -dname "CN=Instinct Rig,O=Instinct,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
  || { echo '-- FAIL: the rig key could not be made'; exit 1; }
for v in 46 75; do
  "$ZA" -p 4 -f "/tmp/ci/g$v-unsigned.apk" "/tmp/ci/gal$v.apk" >/dev/null 2>&1
  "$BT" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android \
    --out "/tmp/ci/g$v-signed.apk" "/tmp/ci/gal$v.apk" >/dev/null 2>&1 \
    || { echo "-- FAIL: vc$v could not be signed"; exit 1; }
  echo "-- vc$v signed sha256=$(sha256sum /tmp/ci/g$v-signed.apk | cut -d' ' -f1)"
done

say "2: vc46, and pilgrims added through its own screens"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r /tmp/ci/g46-signed.apk 2>&1 | tail -2
r "logcat -c" >/dev/null 2>&1
launch 18
dump H1-home >/dev/null 2>&1
echo "-- the home: [$(texts H1-home | cut -c1-500)]"
echo "-- the numbers before anything: [$(numbers H1-home)]"
tap_id H1-home btnReady || echo '-- the readiness card was not found'
sleep 6
dump H2-ready >/dev/null 2>&1
echo "-- the readiness screen: [$(texts H2-ready | cut -c1-600)]"
echo "-- its controls:"
clickables H2-ready
shot H2-ready
tap_pat H2-ready 'إضافة|جديد|\+|add' any || echo '-- no add control on the readiness screen'
sleep 5
dump H3-addform >/dev/null 2>&1
echo "-- the add screen: [$(texts H3-addform | cut -c1-600)]"
echo "-- its fields and buttons:"
clickables H3-addform | head -15
shot H3-addform
type_field H3-addform 0 'Ahmed' || true
type_field H3-addform 1 '0100000001' || true
dump H4-filled >/dev/null 2>&1
echo "-- after typing: [$(texts H4-filled | cut -c1-500)]"
tap_pat H4-filled 'حفظ|إضافة|تم|موافق|save' any || echo '-- no save button'
sleep 6
dump H5-after-save >/dev/null 2>&1
echo "-- after saving: [$(texts H5-after-save | cut -c1-500)]"
echo "-- the numbers now: [$(numbers H5-after-save)]"
shot H5-after-save
launch 14
dump H6-home2 >/dev/null 2>&1
echo "-- the home again: [$(texts H6-home2 | cut -c1-500)]"
echo "-- the numbers on the home: [$(numbers H6-home2)]"
shot H6-home2
echo "-- the database files:"; db_dir

say "3: vc75 over that data"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
HASH_BEFORE=$(r "find /data/data/$PKG -type f 2>/dev/null | sort | xargs -r md5sum 2>/dev/null | md5sum" | awk '{print $1}')
adb install -r /tmp/ci/g75-signed.apk 2>&1 | tail -2
HASH_AFTER=$(r "find /data/data/$PKG -type f 2>/dev/null | sort | xargs -r md5sum 2>/dev/null | md5sum" | awk '{print $1}')
echo "-- inventory hash before/after the install: [$HASH_BEFORE] / [$HASH_AFTER]"
[ "$HASH_BEFORE" = "$HASH_AFTER" ] && echo '-- DATA SURVIVED: the same files, byte for byte' || echo '-- DATA CHANGED'
launch 20
dump I1-vc75 >/dev/null 2>&1
echo "-- vc75 after the upgrade: [$(texts I1-vc75 | cut -c1-600)]"
echo "-- the numbers after the upgrade: [$(numbers I1-vc75)]"
shot I1-vc75

say "4: destroy the database on purpose"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
SIZE=$(r "stat -c %s /data/data/$PKG/databases/alnour.db" | tr -d ' ')
echo "-- the database is [$SIZE] bytes"
if [ -z "$SIZE" ] || [ "$SIZE" = "0" ]; then
  echo '-- FAIL: no database to corrupt'
else
  r "head -c $SIZE /dev/urandom > /data/data/$PKG/databases/alnour.db"
  echo "-- its first bytes now: [$(r "head -c 16 /data/data/$PKG/databases/alnour.db" | od -An -c | tr -s ' ')]"
fi

say "5: open it again"
r "logcat -c" >/dev/null 2>&1
launch 22
dump J1-recovered >/dev/null 2>&1
echo "-- what it says: [$(texts J1-recovered | cut -c1-700)]"
echo "-- the recovery line: [$(texts J1-recovered | tr '|' '\n' | grep -aE 'رجّعت|رجعت|احتياطي' | tr '\n' '|')]"
echo "-- the numbers after recovery: [$(numbers J1-recovered)]"
shot J1-recovered
echo "-- the database files after recovery:"; db_dir
echo "-- the unreadable copy left behind: [$(r "ls /data/data/$PKG/databases/ | grep -a unreadable" | tr '\n' ' ')]"

say "6: what this run saw"
for l in H2-ready H3-addform H5-after-save H6-home2 I1-vc75 J1-recovered; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '===== done ====='
