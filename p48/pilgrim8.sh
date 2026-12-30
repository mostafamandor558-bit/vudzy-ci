#!/usr/bin/env bash
# The demo-seeded vc75: does a corrupted database come back, with the numbers intact?
#
# The seed build exists so this run has real pilgrims and payments to lose. The sequence is the shipping
# one: vc46 first, the new build installed over it, the numbers read, one pilgrim added through the app's
# own documented path, then the database destroyed on purpose and the app opened again.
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
  if [ "${sz:-0}" -gt 15000 ]; then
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

tap_id() {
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
ci_fetch vc46-2.24-x86_64-unsigned-4dd1288b.apk /tmp/ci/k46-unsigned.apk || { echo '-- FAIL: vc46 did not come down'; exit 1; }
ci_fetch vc75-2.50-x86_64-unsigned-demo-382f1188.apk /tmp/ci/k75-unsigned.apk || { echo '-- FAIL: the demo vc75 did not come down'; exit 1; }
echo "-- vc46 unsigned sha256=$(sha256sum /tmp/ci/k46-unsigned.apk | cut -d' ' -f1)"
echo "-- vc75-demo unsigned sha256=$(sha256sum /tmp/ci/k75-unsigned.apk | cut -d' ' -f1) (expected bb37217efb029f4f00278f1fcbfe107cd611352311ac9c8464c98dc776e8d1e8)"
SDK="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
ZA=$(ls -1 "$SDK"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
BT=$(ls -1 "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
KS=/tmp/ci/rig.keystore
keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias rig \
  -dname "CN=Instinct Rig,O=Instinct,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
  || { echo '-- FAIL: the rig key could not be made'; exit 1; }
for v in 46 75; do
  "$ZA" -p 4 -f "/tmp/ci/k$v-unsigned.apk" "/tmp/ci/kal$v.apk" >/dev/null 2>&1
  "$BT" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android \
    --out "/tmp/ci/k$v-signed.apk" "/tmp/ci/kal$v.apk" >/dev/null 2>&1 \
    || { echo "-- FAIL: vc$v could not be signed"; exit 1; }
  echo "-- vc$v signed sha256=$(sha256sum /tmp/ci/k$v-signed.apk | cut -d' ' -f1)"
done

say "2: vc46 installed and opened once, then the demo build over it"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r /tmp/ci/k46-signed.apk 2>&1 | tail -2
launch 16
dump P1-vc46 >/dev/null 2>&1
echo "-- vc46: [$(texts P1-vc46 | cut -c1-400)]"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
adb install -r /tmp/ci/k75-signed.apk 2>&1 | tail -2
echo "-- installed now: [$(r dumpsys package $PKG | grep -m1 -oE 'versionName=[^ ]+' )]"
r "logcat -c" >/dev/null 2>&1
launch 26
dump P2-vc75-seeded >/dev/null 2>&1
echo "-- the demo build's home: [$(texts P2-vc75-seeded | cut -c1-700)]"
echo "-- the numbers it seeded: [$(numbers P2-vc75-seeded)]"
echo "-- what is clickable:"; clickables P2-vc75-seeded
shot P2-vc75-seeded

say "3: one pilgrim added through the app's own path"
tap_id P2-vc75-seeded btnPilgrims || tap_id P2-vc75-seeded cardPilgrims || echo '-- no pilgrims card on the home'
sleep 6
dump P3-pilgrims >/dev/null 2>&1
echo "-- the pilgrims screen: [$(texts P3-pilgrims | cut -c1-600)]"
echo "-- its controls:"; clickables P3-pilgrims
shot P3-pilgrims
tap_id P3-pilgrims fabAdd || echo '-- no fabAdd on the pilgrims screen'
sleep 5
dump P4-edit >/dev/null 2>&1
echo "-- the edit screen: [$(texts P4-edit | cut -c1-500)]"
type_field P4-edit 0 'Ahmed' || true
type_field P4-edit 1 '0100000001' || true
tap_id P4-edit btnSave || tap_pat P4-edit 'حفظ' any || echo '-- no save control'
sleep 6
dump P5-saved >/dev/null 2>&1
echo "-- after saving: [$(texts P5-saved | cut -c1-500)]"
shot P5-saved
launch 16
dump P6-home >/dev/null 2>&1
echo "-- the home after adding: [$(texts P6-home | cut -c1-700)]"
echo "-- the numbers before the corruption: [$(numbers P6-home)]"
shot P6-home
echo "-- the database files:"; db_dir

say "4: destroy the database"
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
launch 24
dump Q1-recovered >/dev/null 2>&1
echo "-- what it says: [$(texts Q1-recovered | cut -c1-800)]"
echo "-- the recovery line: [$(texts Q1-recovered | tr '|' '\n' | grep -aE 'رجّعت|رجعت|احتياطي' | tr '\n' '|')]"
echo "-- the numbers after recovery: [$(numbers Q1-recovered)]"
shot Q1-recovered
echo "-- the database files after recovery:"; db_dir
echo "-- the unreadable copy left behind: [$(r "ls /data/data/$PKG/databases/ | grep -a unreadable" | tr '\n' ' ')]"

say "6: what this run saw"
for l in P2-vc75-seeded P3-pilgrims P5-saved P6-home Q1-recovered; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '===== done ====='
