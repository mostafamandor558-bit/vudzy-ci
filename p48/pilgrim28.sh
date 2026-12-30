#!/usr/bin/env bash
# vc85 demo, fourth pass: kill the image viewer after it is photographed, so the app can come back to the front
# After the backup is restored, does the app actually come back: same numbers, and a pilgrim that opens?
#
# The previous run stopped at the recovery dialog. This one presses «تمام» and reads the home screen behind
# it, so the numbers before and after the corruption can be compared, and opens the pilgrims list after.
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

tap_text() {
  local lab=$1 pat=$2 xml="$OUT/ui/$1.xml" xy
  [ -s "$xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$xml" "$pat" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
pat = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'\btext="([^"]*)"', t)
    if not tx or not re.search(pat, tx.group(1)): continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no node matching /$pat/ on $lab"; return 1; }
  echo "-- tap text /$pat/ at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}

db_dir() { r "ls -l /data/data/$PKG/databases/ 2>/dev/null" | sed 's/^/   /'; }
kill_viewer() {
  local p
  for p in com.google.android.apps.photos com.android.gallery3d com.google.android.apps.photosgo com.android.documentsui; do
    r "am force-stop $p" >/dev/null 2>&1
  done
  r "input keyevent KEYCODE_HOME" >/dev/null 2>&1; sleep 3
  echo "-- the viewer was closed and the home screen is showing: [$(dump _home >/dev/null 2>&1; texts _home | cut -c1-120)]"
}

clear_anr() {
  dump _anr >/dev/null 2>&1
  if texts _anr | grep -qa "isn't responding"; then
    echo "-- an ANR dialog is on screen: [$(texts _anr | cut -c1-120)]"
    tap_text _anr 'Wait' || tap_text _anr 'انتظار' || echo '-- no Wait button'
    sleep 6
    dump _anr >/dev/null 2>&1
    texts _anr | grep -qa "isn't responding" && echo "-- the ANR dialog is still up after Wait"
  fi
}
launch() {
  r "am force-stop $PKG" >/dev/null 2>&1; sleep 2
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep ${1:-18}
  clear_anr
}

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 3
echo "-- resolution: [$(r wm size | tail -1)]"

say "1: the builds"
ci_fetch vc46-2.24-x86_64-unsigned-4dd1288b.apk /tmp/ci/m46-unsigned.apk || { echo '-- FAIL: vc46 did not come down'; exit 1; }
ci_fetch alnour-mutamers-v2.60-vc85-x86_64-demo-fd839b52.apk /tmp/ci/m85-unsigned.apk || { echo '-- FAIL: the demo vc85 did not come down'; exit 1; }
echo "-- vc46 sha256=$(sha256sum /tmp/ci/m46-unsigned.apk | cut -d' ' -f1)"
echo "-- vc85-demo sha256=$(sha256sum /tmp/ci/m85-unsigned.apk | cut -d' ' -f1)"
SDK="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
ZA=$(ls -1 "$SDK"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
BT=$(ls -1 "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
KS=/tmp/ci/rig.keystore
keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias rig \
  -dname "CN=Instinct Rig,O=Instinct,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
  || { echo '-- FAIL: the rig key could not be made'; exit 1; }
for v in 46 85; do
  "$ZA" -p 4 -f "/tmp/ci/m$v-unsigned.apk" "/tmp/ci/mal$v.apk" >/dev/null 2>&1
  "$BT" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android \
    --out "/tmp/ci/m$v-signed.apk" "/tmp/ci/mal$v.apk" >/dev/null 2>&1 \
    || { echo "-- FAIL: vc$v could not be signed"; exit 1; }
  echo "-- vc$v signed sha256=$(sha256sum /tmp/ci/m$v-signed.apk | cut -d' ' -f1)"
done

say "2: vc46 once, then the demo vc85 over it, and the numbers it seeded"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r /tmp/ci/m46-signed.apk 2>&1 | tail -2
launch 16
echo "-- vc46 opened: [$(dump R0-vc46 >/dev/null 2>&1; texts R0-vc46 | cut -c1-200)]"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
adb install -r /tmp/ci/m85-signed.apk 2>&1 | tail -2
r "logcat -c" >/dev/null 2>&1
launch 30
dump R1-home-before >/dev/null 2>&1
echo "-- the home before the corruption: [$(texts R1-home-before | cut -c1-700)]"
if [ -z "$(texts R1-home-before | grep -a 'معتمر')" ]; then
  echo "-- the home never appeared; the crash buffer:"
  r "logcat -d -b crash" | tail -60 | sed 's/^/   /'
  r "logcat -d -v brief" | grep -aE 'AndroidRuntime|FATAL' | tail -30 | sed 's/^/   /'
fi
shot R1-home-before
echo "-- the paper flags before the corruption: the list and one pilgrim"
launch 22
sleep 6
dump R1b-home >/dev/null 2>&1 || { echo "-- the home dump failed once, trying again"; sleep 8; dump R1b-home >/dev/null 2>&1; }
echo "-- home before the visit: [$(texts R1b-home | cut -c1-300)]"
tap_id R1b-home cardPilgrims || { sleep 4; dump R1b-home >/dev/null 2>&1; tap_id R1b-home cardPilgrims; } || echo '-- the pilgrims card was not found'
sleep 8
dump R4b-list-before >/dev/null 2>&1
echo "-- list before: [$(texts R4b-list-before | cut -c1-600)]"
shot R4b-list-before
tap_text R4b-list-before '01849366056' || { sleep 4; dump R4b-list-before >/dev/null 2>&1; tap_text R4b-list-before '01849366056'; } || echo '-- the first row was not found'
sleep 8
dump R5b-pilgrim-before >/dev/null 2>&1
echo "-- pilgrim before: [$(texts R5b-pilgrim-before | cut -c1-500)]"
shot R5b-pilgrim-before
r "input swipe 540 1650 540 450" >/dev/null 2>&1; sleep 3
r "input swipe 540 1650 540 450" >/dev/null 2>&1; sleep 3
dump R5c-pilgrim-before-scrolled >/dev/null 2>&1
echo "-- pilgrim before, scrolled: [$(texts R5c-pilgrim-before-scrolled | cut -c1-800)]"
shot R5c-pilgrim-before-scrolled
echo "-- does a document actually open (before the corruption)"
tap_text R5c-pilgrim-before-scrolled 'صورة جواز السفر' || echo '-- the passport row was not found'
sleep 6
dump R5d-doc-before >/dev/null 2>&1
echo "-- what opened: [$(texts R5d-doc-before | cut -c1-400)]"
shot R5d-doc-before
tap_text R5d-doc-before 'عرض' || echo '-- no view action on the sheet'
sleep 6
dump R5e-doc-view-before >/dev/null 2>&1
echo "-- the viewer itself: [$(texts R5e-doc-view-before | cut -c1-300)]"
shot R5e-doc-view-before
kill_viewer
launch 18
echo "-- the app is back in front: [$(dump R5f-after-viewer >/dev/null 2>&1; texts R5f-after-viewer | cut -c1-200)]"
echo "-- letting it settle and closing it cleanly, so the write-ahead log is folded in and a backup exists:"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 4
launch 20
r "am force-stop $PKG" >/dev/null 2>&1; sleep 5
echo "-- the database size before corrupting: [$(r "stat -c %s /data/data/$PKG/databases/alnour.db" | tr -d ' ')] bytes"
echo "-- the database files before corrupting:"; db_dir
echo "-- the automatic backups it has written (the size matters: a real copy, not 588 bytes of metadata):"
r "ls -l /data/data/$PKG/files/autobackup/ 2>/dev/null" | sed 's/^/   /'
echo "-- what the app logged about the backups:"
r "logcat -d -v brief" | grep -aiE 'backup|alnb|rejected|Backup\.java|AutoBackup|zip' | tail -40 | sed 's/^/   /'
echo "-- the backup file itself, first 700 bytes: [$(r "cat /data/data/$PKG/files/autobackup/auto-*.alnb 2>/dev/null | head -c 700" | tr '\n' ' ')]"
echo "-- its sha256 and size on the device: [$(r "sha256sum /data/data/$PKG/files/autobackup/auto-*.alnb 2>/dev/null")]"
echo "-- the numbers on the home, read again after the clean close:"
launch 18
dump R1b-home >/dev/null 2>&1
echo "-- home: [$(texts R1b-home | cut -c1-700)]"
shot R1b-home

say "3: corrupt, reopen, press تمام, and read the home again"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
SIZE=$(r "stat -c %s /data/data/$PKG/databases/alnour.db" | tr -d ' ')
echo "-- the database is [$SIZE] bytes"
r "head -c $SIZE /dev/urandom > /data/data/$PKG/databases/alnour.db"
echo "-- its first bytes now: [$(r "head -c 16 /data/data/$PKG/databases/alnour.db" | od -An -c | tr -s ' ')]"
r "logcat -c" >/dev/null 2>&1
launch 24
dump R2-dialog >/dev/null 2>&1
echo "-- the dialog: [$(texts R2-dialog | cut -c1-500)]"
shot R2-dialog
tap_pat R2-dialog 'تمام' clickable || echo '-- no تمام button'
sleep 10
dump R3-home-after >/dev/null 2>&1
echo "-- the home after recovery: [$(texts R3-home-after | cut -c1-700)]"
shot R3-home-after
echo "-- the database files after recovery:"; db_dir
echo "-- the unreadable copies left behind:"; r "ls -l /data/data/$PKG/databases/ | grep -a unreadable" | sed 's/^/   /' 
echo "-- every file in databases/, with its size and time:"; db_dir
echo "-- the file name the recovery message gave: [$(texts R2-dialog | grep -ao 'auto-[0-9-]*\.alnb' | head -1)]"
echo "-- the unreadable files actually on disk:"; r "ls /data/data/$PKG/databases/ | grep -a unreadable" | sed 's/^/   /' 

say "4: open the pilgrims list on the restored data"
tap_id R3-home-after cardPilgrims || tap_pat R3-home-after 'معتمر' any || echo '-- the pilgrims card was not found'
sleep 6
dump R4-pilgrims >/dev/null 2>&1
echo "-- the pilgrims list: [$(texts R4-pilgrims | cut -c1-700)]"
shot R4-pilgrims
tap_text R4-pilgrims '01849366056' || echo '-- the first row was not found after the restore'
sleep 6
dump R5-pilgrim >/dev/null 2>&1
echo "-- the pilgrim screen: [$(texts R5-pilgrim | cut -c1-400)]"
r "input swipe 540 1650 540 450" >/dev/null 2>&1; sleep 2
r "input swipe 540 1650 540 450" >/dev/null 2>&1; sleep 2
dump R5b-pilgrim-scrolled >/dev/null 2>&1
echo "-- the pilgrim screen, scrolled: [$(texts R5b-pilgrim-scrolled | cut -c1-700)]"
shot R5b-pilgrim-scrolled
r "input swipe 540 450 540 1650" >/dev/null 2>&1; sleep 3
dump R5c-pilgrim-after-header >/dev/null 2>&1
echo "-- the pilgrim screen after, scrolled back up: [$(texts R5c-pilgrim-after-header | cut -c1-800)]"
shot R5c-pilgrim-after-header
echo "-- does the same document open after the restore"
tap_text R5c-pilgrim-after-header 'صورة جواز السفر' || tap_text R5b-pilgrim-scrolled 'تم الإرفاق' || echo '-- the document row was not found after the restore'
sleep 6
dump R5d-doc-after >/dev/null 2>&1
echo "-- what opened after the restore: [$(texts R5d-doc-after | cut -c1-400)]"
shot R5d-doc-after
tap_text R5d-doc-after 'عرض' || echo '-- no view action on the sheet after the restore'
sleep 6
dump R5e-doc-view-after >/dev/null 2>&1
echo "-- the viewer after the restore: [$(texts R5e-doc-view-after | cut -c1-300)]"
shot R5e-doc-view-after
kill_viewer
launch 18

say "5: the same corruption with no backup at all, to see what the failure message says"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
echo "-- the backups before they are removed:"; r "ls -l /data/data/$PKG/files/autobackup/ 2>/dev/null" | sed 's/^/   /'
echo "-- the backups it wrote before they were removed (size): [$(r "ls -l /data/data/$PKG/files/autobackup/" 2>/dev/null | tr -s ' ' | cut -d' ' -f5,9 | tr '\n' ' ')]"
r "rm -f /data/data/$PKG/files/autobackup/*" >/dev/null 2>&1
echo "-- the backups now: [$(r "ls /data/data/$PKG/files/autobackup/ 2>/dev/null" | tr '\n' ' ')]"
SIZE=$(r "stat -c %s /data/data/$PKG/databases/alnour.db" | tr -d ' ')
if [ -z "$SIZE" ]; then
  echo "-- there is no live alnour.db after the recovery, so one is made first by opening the app"
  launch 22
  r "am force-stop $PKG" >/dev/null 2>&1; sleep 4
  SIZE=$(r "stat -c %s /data/data/$PKG/databases/alnour.db" | tr -d ' ')
fi
echo "-- the database is [$SIZE] bytes"
if [ -z "$SIZE" ] || [ "$SIZE" -lt 1024 ]; then
  echo "-- NOT MEASURED: there is no database file big enough to corrupt, so the no-backup path is not tested here"
else
r "head -c $SIZE /dev/urandom > /data/data/$PKG/databases/alnour.db"
r "logcat -c" >/dev/null 2>&1
launch 26
dump R6-nobackup >/dev/null 2>&1
echo "-- the dialog with no backup: [$(texts R6-nobackup | cut -c1-600)]"
echo "-- the backups it wrote before they were removed (size): [$(r "ls -l /data/data/$PKG/files/autobackup/" 2>/dev/null | tr -s ' ' | cut -d' ' -f5,9 | tr '\n' ' ')]"
shot R6-nobackup
echo "-- is the broken marker there: [$(r "ls /data/data/$PKG/databases/ | grep -a broken" | tr '\n' ' ')]"
tap_pat R6-nobackup 'ابدأ من جديد' clickable || echo '-- no start-over button on the failure screen'
sleep 12
dump R7-after-nobackup >/dev/null 2>&1
echo "-- the screen after pressing start-over: [$(texts R7-after-nobackup | cut -c1-600)]"
echo "-- was a new database made: [$(r "ls -l /data/data/$PKG/databases/" | tr -s ' ' | cut -d' ' -f5,9 | tr '\n' ' ')]"
echo "-- the numbers after start-over: [$(texts R7-after-nobackup | grep -aoE '[٠-٩٬]+' | head -8 | tr '\n' ' ')]"
shot R7-after-nobackup
echo "-- every file kept after the failure:"; db_dir
echo "-- was the corrupted file set aside (a fresh .unreadable- with a later stamp):"; r "ls -l /data/data/$PKG/databases/" | grep -a unreadable | sed 's/^/   /'
echo "-- the unreadable copies it kept:"; r "ls -l /data/data/$PKG/databases/ | grep -a unreadable" | sed 's/^/   /' 
echo "-- does the failure message name a file: [$(texts R6-nobackup | grep -ao 'unreadable[^ |]*' | head -2 | tr '\n' ' ')]"
fi

say "6: what this run saw"
for l in R1-home-before R1b-home R4b-list-before R5b-pilgrim-before R5c-pilgrim-before-scrolled R5d-doc-before R5e-doc-view-before R5f-after-viewer R2-dialog R3-home-after R4-pilgrims R5-pilgrim R5b-pilgrim-scrolled R5c-pilgrim-after-header R5d-doc-after R5e-doc-view-after R6-nobackup R7-after-nobackup; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '===== done ====='
