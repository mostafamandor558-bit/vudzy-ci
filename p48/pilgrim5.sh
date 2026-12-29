#!/usr/bin/env bash
# vc74, the build that ships: upgrade over vc46, then a deliberately corrupted database.
#
# Two things have to hold. First, installing vc74 over vc46 must keep the data and open the app with no
# migration screen. Second, when the database file is destroyed on purpose, the app must recover from its
# own backup, say so, and leave the broken file on disk under alnour.db.unreadable-<time> instead of
# quietly wiping it.
set -uo pipefail

OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=com.alnour.mutamers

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

say "1: the builds, signed with the rig key (not the release key 42aec598)"
ci_fetch vc46-2.24-x86_64-unsigned-4dd1288b.apk /tmp/ci/f46-unsigned.apk || { echo '-- FAIL: vc46 did not come down'; exit 1; }
ci_fetch vc74-2.49-x86_64-unsigned-e3ae382c.apk /tmp/ci/f74-unsigned.apk || { echo '-- FAIL: vc74 did not come down'; exit 1; }
echo "-- vc46 unsigned sha256=$(sha256sum /tmp/ci/f46-unsigned.apk | cut -d' ' -f1) (expected 75108a8a3c35dc84b7afa856931f408dc50ba5a54c199ee24db83de4367ebc89)"
echo "-- vc74 unsigned sha256=$(sha256sum /tmp/ci/f74-unsigned.apk | cut -d' ' -f1) (expected 8bcd9d5f9a2195a202adaea2f6faf12cac365bfe4cf55cb410d2253c2dc463d7)"
SDK="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
ZA=$(ls -1 "$SDK"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
BT=$(ls -1 "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
AAPT=$(ls -1 "$SDK"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1)
KS=/tmp/ci/rig.keystore
keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias rig \
  -dname "CN=Instinct Rig,O=Instinct,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
  || { echo '-- FAIL: the rig key could not be made'; exit 1; }
for v in 46 74; do
  "$ZA" -p 4 -f "/tmp/ci/f$v-unsigned.apk" "/tmp/ci/fal$v.apk" >/dev/null 2>&1
  "$BT" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android \
    --out "/tmp/ci/f$v-signed.apk" "/tmp/ci/fal$v.apk" >/dev/null 2>&1 \
    || { echo "-- FAIL: vc$v could not be signed"; exit 1; }
  echo "-- vc$v signed sha256=$(sha256sum /tmp/ci/f$v-signed.apk | cut -d' ' -f1)"
  [ -n "$AAPT" ] && "$AAPT" dump badging "/tmp/ci/f$v-signed.apk" 2>/dev/null | grep -m1 -E "^package" | sed 's/^/   /'
done
echo "-- the certificate:"
"$BT" verify --print-certs /tmp/ci/f74-signed.apk 2>&1 | grep -iE 'SHA-256 digest' | sed 's/^/   /'

say "2: vc46, opened and read"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r /tmp/ci/f46-signed.apk 2>&1 | tail -2
r "logcat -c" >/dev/null 2>&1
launch 18
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
dump B1-vc46-home >/dev/null 2>&1
echo "-- vc46 home: [$(texts B1-vc46-home | cut -c1-600)]"
echo "-- the numbers before the upgrade: [$(numbers B1-vc46-home)]"
echo "-- what is clickable on it:"
clickables B1-vc46-home
shot B1-vc46-home
echo "-- trying to add a pilgrim through the app's own screen:"
tap_pat B1-vc46-home 'إضافة|معتمر|جديد|\+' any || echo '-- no add control on the home screen'
sleep 4
dump B2-add >/dev/null 2>&1
echo "-- the screen after that tap: [$(texts B2-add | cut -c1-500)]"
clickables B2-add | head -12
type_field B2-add 0 'Ahmed' || true
type_field B2-add 1 '0100000001' || true
dump B3-filled >/dev/null 2>&1
tap_pat B3-filled 'حفظ|إضافة|تم|موافق|save' any || echo '-- no save button'
sleep 5
dump B4-after-save >/dev/null 2>&1
echo "-- the numbers after trying to add: [$(numbers B4-after-save)]"
shot B4-after-save
echo "-- the database files before the upgrade:"; db_dir

say "3: vc74 over it"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
HASH_BEFORE=$(r "find /data/data/$PKG -type f 2>/dev/null | sort | xargs -r md5sum 2>/dev/null | md5sum" | awk '{print $1}')
adb install -r /tmp/ci/f74-signed.apk 2>&1 | tail -2
HASH_AFTER=$(r "find /data/data/$PKG -type f 2>/dev/null | sort | xargs -r md5sum 2>/dev/null | md5sum" | awk '{print $1}')
echo "-- the inventory hash before/after the install: [$HASH_BEFORE] / [$HASH_AFTER]"
[ "$HASH_BEFORE" = "$HASH_AFTER" ] && echo '-- DATA SURVIVED: the same files, byte for byte' || echo '-- DATA CHANGED: the inventories differ'
r "logcat -c" >/dev/null 2>&1
launch 20
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
dump C1-vc74-after >/dev/null 2>&1
echo "-- vc74 after the upgrade: [$(texts C1-vc74-after | cut -c1-600)]"
echo "-- the numbers after the upgrade: [$(numbers C1-vc74-after)]"
shot C1-vc74-after

say "4: corrupt the database on purpose"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
SIZE=$(r "stat -c %s /data/data/$PKG/databases/alnour.db" | tr -d ' ')
echo "-- the database is [$SIZE] bytes"
if [ -z "$SIZE" ] || [ "$SIZE" = "0" ]; then
  echo '-- FAIL: no database to corrupt, so the recovery path cannot be measured'
else
  r "head -c $SIZE /dev/urandom > /data/data/$PKG/databases/alnour.db"
  echo "-- the first bytes now: [$(r "head -c 16 /data/data/$PKG/databases/alnour.db" | od -An -c | tr -s ' ')]"
  echo "-- the database files right after corrupting:"; db_dir
fi

say "5: open it again, on the corrupted database"
r "logcat -c" >/dev/null 2>&1
launch 22
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
dump D1-vc74-recovered >/dev/null 2>&1
echo "-- what it says now: [$(texts D1-vc74-recovered | cut -c1-700)]"
echo "-- the recovery line: [$(texts D1-vc74-recovered | tr '|' '\n' | grep -aE 'رجّعت|رجعت|احتياطي|backup' | tr '\n' '|')]"
echo "-- the numbers after recovery: [$(numbers D1-vc74-recovered)]"
shot D1-vc74-recovered
echo "-- the database files after recovery:"; db_dir
echo "-- is there an unreadable copy left behind: [$(r "ls /data/data/$PKG/databases/ | grep -a unreadable" | tr '\n' ' ')]"

say "6: what this run saw"
for l in B1-vc46-home B4-after-save C1-vc74-after D1-vc74-recovered; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '===== done ====='
