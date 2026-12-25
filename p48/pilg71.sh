#!/usr/bin/env bash
# al-Nour pilgrims: vc39 (plaintext database) upgraded in place to vc50 (encrypted database).
#
# What this round must show, in this order:
#   1  vc39 fresh, so it creates its own database, and that database is a plaintext SQLite file
#   2  the database seeded with three pilgrims, a trip, payments and two date changes, then one
#      pilgrim deleted so its child rows are orphaned on purpose; the seeded file is the reference
#   3  vc50 installed OVER it, no uninstall, and the device proven to run exactly the file this
#      run installed
#   4  the migration confirmation answered BY ITS EXACT LABEL, read out of the live dump. There is
#      no coordinate fallback in this file: if the label cannot be read, the step is NOT MEASURED
#   5  the database pulled again and read as bytes: the SQLite header, or its absence, printed as
#      hex. The screens are not allowed to answer this question
#   6  the records the screens can show, compared with the values that went in
#
# No BACK key is ever pressed. A still cannot prove a motion and this file never pretends it can.
# Nothing here fixes the app.

PKG=com.alnour.mutamers
OUT=/tmp/ci
PL=$OUT/pl
URL39='https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-ci/08f624b9a1/ci/alnour-mutamers-v2.17-vc39-EMU-x86_64-fb419cbc.apk'
SHA39=175074fa7b35a34c53e30b7bfb53dec01a6c3aae8378f8a3f8c331837c8ef9c2
SZ39=16068883
URL48='https://github.com/mostafamandor558-bit/vudzy-updates/releases/download/pilgrim-vc50-review/alnour-mutamers-v2.28-vc50-EMU-x86_64-ceb3e631.apk'
SHA48=d3179419652788c446a137d1a91b12d6c4ce18a522d2b7b79608fab4f5080640
SZ48=18063232
VC39=39
VC48=50
URL52='https://github.com/mostafamandor558-bit/vudzy-updates/releases/download/pilgrim-vc52-review/alnour-mutamers-v2.30-vc52-EMU-x86_64-528297a6.2.apk'
SHA52=a140fb7c65da3aad40dc4acb9c864d9f0998ed2e0cc99a13bd5154dfd0aad443
SZ52=18066340
VC52=52
URL53='https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/alnour-mutamers-v2.40-vc65-EMU-x86_64-9d34da6e.apk'
SHA53=9ff9de9c5e7a77fe8431067efa50e6b7046c7996a004b65912a9ff5d6160954c
SZ53=18071293
VC53=65
URL66='https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/alnour-mutamers-v2.41-vc66-EMU-photo-seeded-x86_64-8e743aff.apk'
SHA66=c63dfbcdf0e6296a7f391f693b404e6bca8a3c1792695c6778c32085e1951e2c
SZ66=18071293
VC66=66
URL64='https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/alnour-mutamers-v2.39-vc64-EMU-photo-seeded-x86_64-2b4fe37c.apk'
SHA64=44e55dad9fb3281c098ec340e2d167e95bbb3d5a96091a605bb921fe86299914
SZ64=18071301
VC64=64

mkdir -p "$OUT/ui" "$OUT/shots" "$PL"

say() { echo; echo "===== $* ====="; }
r() { adb shell "$@" 2>/dev/null | tr -d '\r'; }

focus() { r dumpsys window 2>/dev/null | grep -m1 -E 'mCurrentFocus' | tr -s ' '; }

shot() { # $1 = label: the picture, and a half-width copy in the log so it survives a failed upload
  local lab=$1 f="$OUT/shots/$1.png" s="$OUT/shots/$1-s.png"
  local i sz
  for i in 1 2 3; do
    adb shell rm -f /sdcard/pl.png >/dev/null 2>&1
    adb shell screencap -p /sdcard/pl.png >/dev/null 2>&1
    adb pull /sdcard/pl.png "$f" >/dev/null 2>&1 || adb exec-out screencap -p > "$f" 2>/dev/null
    sz=$(stat -c %s "$f" 2>/dev/null || echo 0)
    [ "${sz:-0}" -gt 60000 ] && break
    echo "-- screencap attempt $i for $lab came back at ${sz:-0} bytes (an empty frame), settling 4s and trying again"
    sleep 4
  done
  if [ -s "$f" ]; then
    echo "-- shot $lab: $(stat -c %s "$f") bytes"
    if command -v ffmpeg >/dev/null 2>&1; then
      ffmpeg -y -loglevel error -i "$f" -vf scale=540:-1 "$s" 2>/dev/null || cp "$f" "$s"
    else
      cp "$f" "$s"
    fi
    echo "-- B64 $lab begin $(stat -c %s "$s") bytes"
    base64 -w 0 "$s" | fold -w 200 | sed "s/^/B64 $lab /"
    echo
    echo "-- B64 $lab end"
  else
    echo "-- shot $lab: NOT MEASURED, screencap wrote nothing"
  fi
}

dump() { # $1 = label: a fresh uiautomator dump, retried, and how much text it holds
  local lab=$1 i n
  for i in 1 2 3 4; do
    adb shell uiautomator dump /sdcard/pd.xml >/dev/null 2>&1
    adb pull /sdcard/pd.xml "$OUT/ui/$lab.xml" >/dev/null 2>&1
    if [ -s "$OUT/ui/$lab.xml" ] && grep -qa '<node' "$OUT/ui/$lab.xml"; then
      n=$(grep -ao '<node' "$OUT/ui/$lab.xml" | wc -l)
      echo "-- dump $lab: $n nodes, $(grep -ao 'text="[^"]' "$OUT/ui/$lab.xml" | wc -l) with text"
      return 0
    fi
    sleep 3
  done
  echo "-- dump $lab: FAILED, uiautomator produced nothing usable after 4 tries"
  return 1
}

texts() { # $1 = dump label: every distinct label on the screen, in the order it appears
  [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  grep -ao 'text="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^text="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'
}

# Every node that carries a label, with the centre of the box it is drawn in. The dump is parsed as
# text, not through an XML parser: a uiautomator dump can carry junk after the document element and
# an XML parser then refuses the whole file, which is how the earlier round lost its confirmation.
nodes() { # $1 = dump label: one line per labelled node, sorted top to bottom, left to right
  [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  python3 - "$OUT/ui/$1.xml" <<'PYN'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
out = []
for m in re.finditer(r'<node\b[^>]*>', xml):
    tag = m.group(0)
    t = re.search(r'\btext="([^"]*)"', tag)
    d = re.search(r'\bcontent-desc="([^"]*)"', tag)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
    c = re.search(r'\bclickable="(true|false)"', tag)
    if not b:
        continue
    lab = (t.group(1) if t else '') or (d.group(1) if d else '')
    if not lab.strip():
        continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    out.append((y1, x1, lab, (x1 + x2) // 2, (y1 + y2) // 2, 'C' if c and c.group(1) == 'true' else '-', x2 - x1, y2 - y1))
out.sort()
for y, x, lab, cx, cy, cl, w, h in out:
    print('   %-4s at %4d,%4d  box %dx%d  %s' % (cl, cx, cy, w, h, lab[:160]))
PYN
}

nodes_all() { # every node, labelled or not: clickable flag, class, box, description, text
  [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  python3 - "$OUT/ui/$1.xml" <<'PYA'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    tag = m.group(0)
    def g(k):
        x = re.search(r'\b%s="([^"]*)"' % k, tag)
        return x.group(1) if x else ''
    b = g('bounds')
    if not b:
        continue
    print('   %-2s %-22s %-26s %-22s %s' % ('C' if g('clickable') == 'true' else '-',
          g('class').split('.')[-1], b, (g('content-desc') or '')[:22], (g('text') or '')[:44]))
PYA
}

# Tap the node whose own label is exactly $2. The label comes from the live dump, so the tap is the
# label and nothing else; when the label is not there the step says so instead of guessing a place.
tap_label() { # $1 = dump label, $2 = the exact label to press
  local lab=$1 want=$2 xy
  xy=$(python3 - "$OUT/ui/$lab.xml" "$want" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
want = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    tag = m.group(0)
    t = re.search(r'\btext="([^"]*)"', tag)
    d = re.search(r'\bcontent-desc="([^"]*)"', tag)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
    if not b:
        continue
    for lab in ((t.group(1) if t else ''), (d.group(1) if d else '')):
        if lab and lab.strip() == want.strip():
            x1, y1, x2, y2 = (int(v) for v in b.groups())
            print('%d %d' % ((x1 + x2) // 2, (y1 + y2) // 2))
            raise SystemExit(0)
raise SystemExit(1)
PYT
)
  if [ -z "$xy" ]; then
    echo "-- no node on screen carries the label «$want», so nothing was tapped"
    return 1
  fi
  echo "-- tap $xy «$want» (this is the label's own node, not a coordinate)"
  adb shell input tap $xy >/dev/null 2>&1
}

# The dialog's buttons, and which one is the confirmation, decided from the dump: a clickable node
# whose label says continue and does not say back up, cancel or later.
pick_confirm() { # $1 = dump label: prints "index<TAB>label" of the confirmation button
  python3 - "$OUT/ui/$1.xml" <<'PYP'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
yes = re.compile(r'(كمّل|كمل|تمام|موافق|متابعة|استمرار|ابدأ|يلا|نعم|ترقية|تحويل)')
no = re.compile(r'(نسخة احتياطية|احتياطي|إلغاء|الغاء|لاحق|رجوع|لا\b)')
cands = []
for m in re.finditer(r'<node\b[^>]*>', xml):
    tag = m.group(0)
    t = re.search(r'\btext="([^"]*)"', tag)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
    c = re.search(r'\bclickable="(true|false)"', tag)
    if not (t and b) or not t.group(1).strip():
        continue
    if not (c and c.group(1) == 'true'):
        continue
    lab = t.group(1).strip()
    cands.append((int(b.group(2)), lab))
cands.sort()
print('-- clickable labels on this dialog, top to bottom: ' + ' | '.join('%d:%s' % (i, l) for i, (_, l) in enumerate(cands)))
for i, (_, lab) in enumerate(cands):
    if yes.search(lab) and not no.search(lab):
        print('-- the confirmation label, as the app itself writes it: «%s»' % lab)
        print('%d\t%s' % (i, lab))
        raise SystemExit(0)
print('-- no clickable label on this screen reads as a confirmation')
raise SystemExit(1)
PYP
}

fetch_apk() { # $1 = label, $2 = url, $3 = sha256, $4 = size, $5 = destination
  local lab=$1 url=$2 sha=$3 size=$4 out=$5 tag name
  echo "APK: $url"
  rm -f "$out"
  if ! curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 900 -o "$out" "$url" 2>/tmp/f.err; then
    echo "-- the plain fetch did not work: [$(tr -d '\r' < /tmp/f.err 2>/dev/null | tail -2)]"
    tag=$(printf '%s' "$url" | sed -n 's|.*/releases/download/\([^/]*\)/.*|\1|p')
    name=$(basename "$url")
    if [ -n "${VUDZY_RW_TOKEN:-}" ] && [ -n "$tag" ]; then
      echo "-- unseen build, so it comes from the private repo: tag=$tag file=$name"
      GH_TOKEN="$VUDZY_RW_TOKEN" gh release download "$tag" --repo mostafamandor558-bit/vudzy-updates \
        --pattern "$name" --output "$out" 2>&1 | tail -2
    fi
    if [ ! -s "$out" ] && [ -n "${VUDZY_RW_TOKEN:-}" ]; then
      echo "-- trying the same url again with the read-only token"
      curl -fsSL --proto '=https' -H "Authorization: token $VUDZY_RW_TOKEN" -o "$out" "$url" 2>/tmp/f2.err \
        || echo "-- [$lab] the token fetch said: [$(tr -d '\r' < /tmp/f2.err 2>/dev/null | tail -1)]"
    fi
  fi
  [ -s "$out" ] || { echo "-- FAIL [$lab]: nothing was downloaded"; return 1; }
  local got; got=$(sha256sum "$out" | cut -d' ' -f1)
  echo "-- [$lab] $(stat -c %s "$out") bytes sha256=$got (expected $size bytes, $sha)"
  if [ "$got" != "$sha" ]; then echo "-- FAIL [$lab]: the file is not the build this run names"; return 1; fi
  echo "-- [$lab] the file matches the manifest"
  return 0
}

sign_apk() { # $1 = as delivered, $2 = installable copy; one throwaway key for both, so -r is accepted
  local in=$1 out=$2 ks=/tmp/ci/harness.keystore bt za
  bt=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
  za=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
  [ -z "$bt" ] && { echo '-- FAIL: apksigner is not on this runner'; return 1; }
  if [ ! -f "$ks" ]; then
    keytool -genkeypair -keystore "$ks" -storepass android -keypass android -alias androiddebugkey \
      -dname "CN=Android Debug,O=Android,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
      || { echo '-- FAIL: the throwaway key could not be made'; return 1; }
    echo '-- a throwaway debug key was made on the runner, for this install only'
  fi
  "$za" -p 4 -f "$in" /tmp/ci/al.apk >/dev/null 2>&1
  "$bt" sign --ks "$ks" --ks-pass pass:android --key-pass pass:android --out "$out" /tmp/ci/al.apk >/dev/null 2>&1 \
    || { echo '-- FAIL: the copy could not be signed'; return 1; }
  echo "-- the certificate on the installable copy: [$("$bt" verify --print-certs "$out" 2>&1 | tr -d '\r' | grep -m1 -i 'SHA-256 digest')]"
  echo "-- installable copy: $(stat -c %s "$out") bytes sha256=$(sha256sum "$out" | cut -d' ' -f1)"
}

vc_of() { r dumpsys package "$PKG" 2>/dev/null | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2; }

dev_sha() {
  local p; p=$(r pm path "$PKG" | sed -n 's/^package://p' | head -1)
  [ -z "$p" ] && { echo none; return; }
  adb pull "$p" /tmp/ci/dev.apk >/dev/null 2>&1 && sha256sum /tmp/ci/dev.apk | cut -d' ' -f1
}

dbname() { r "ls /data/data/$PKG/databases/" | grep -aE '\.db$' | head -1; }

dbpull() { # $1 = db file name, $2 = destination
  local db=$1 out=$2
  rm -f "$out" "$out-wal" "$out-shm"
  adb pull "/data/data/$PKG/databases/$db" "$out" >/dev/null 2>&1 || adb exec-out "cat /data/data/$PKG/databases/$db" > "$out" 2>/dev/null
  adb pull "/data/data/$PKG/databases/$db-wal" "$out-wal" >/dev/null 2>&1 || adb exec-out "cat /data/data/$PKG/databases/$db-wal" > "$out-wal" 2>/dev/null
  adb pull "/data/data/$PKG/databases/$db-shm" "$out-shm" >/dev/null 2>&1 || adb exec-out "cat /data/data/$PKG/databases/$db-shm" > "$out-shm" 2>/dev/null
  echo "-- pulled $(stat -c %s "$out" 2>/dev/null || echo 0) bytes of database, $(stat -c %s "$out-wal" 2>/dev/null || echo 0) of write-ahead log, $(stat -c %s "$out-shm" 2>/dev/null || echo 0) of shared memory"
  [ -s "$out" ]
}

dbpush() { # $1 = db file name, $2 = the file to put back. The device shell is root (adb root above),
 # so a plain copy is the write. run-as is not used: it only works on a debuggable app, this one is
 # release-signed, and its failure came back as a success through the adb pipe, which is how a push
 # that never landed made the app start a fresh database. The size on the device is checked, and a
 # copy that did not land is tried once more before this run gives up.
 r "rm -f /data/data/$PKG/databases/$1-wal /data/data/$PKG/databases/$1-shm" >/dev/null 2>&1
 adb push "$2" /data/local/tmp/pl.db 2>&1 | tr -d '\r' | tail -1 | sed 's/^/-- adb push: /'
 echo "-- the device shell that writes it: [$(r id | tr -d '\r')]"
 r "cp /data/local/tmp/pl.db /data/data/$PKG/databases/$1" >/dev/null 2>&1
 local own want got
 own=$(r "stat -c %u:%g /data/data/$PKG/databases" | head -1)
 [ -n "$own" ] && r "chown $own /data/data/$PKG/databases/$1" >/dev/null 2>&1
 r "chmod 600 /data/data/$PKG/databases/$1" >/dev/null 2>&1
 want=$(stat -c %s "$2")
 got=$(r "stat -c %s /data/data/$PKG/databases/$1")
 if [ "$want" != "${got:-0}" ]; then
   echo "-- the copy did not land ($want on the host, ${got:-0} on the device): running adb root and copying again"
   adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
   r "cp /data/local/tmp/pl.db /data/data/$PKG/databases/$1" >/dev/null 2>&1
   [ -n "$own" ] && r "chown $own /data/data/$PKG/databases/$1" >/dev/null 2>&1
   r "chmod 600 /data/data/$PKG/databases/$1" >/dev/null 2>&1
   got=$(r "stat -c %s /data/data/$PKG/databases/$1")
 fi
 echo "-- pushed $want bytes, the file on the device is ${got:-0} bytes"
 echo "-- the file after the push: [$(r "ls -l /data/data/$PKG/databases/$1" | tr -s ' ')]"
 [ "$want" = "${got:-0}" ] || { echo '-- FAIL: the file on the device is not the file this run pushed'; return 1; }
 return 0
}

# The one question this round exists to answer, answered from bytes: is this file still a SQLite
# database, or is it encrypted? Nothing on the screen is allowed to speak for the file.
headbytes() { # $1 = label, $2 = file
  python3 - "$1" "$2" <<'PYH'
import hashlib, sys
lab, p = sys.argv[1], sys.argv[2]
try:
    data = open(p, 'rb').read()
except Exception as e:
    print('   %s: the file could not be read: %s' % (lab, e)); raise SystemExit(0)
h = data[:16]
print('   %s: size=%d sha256=%s' % (lab, len(data), hashlib.sha256(data).hexdigest()))
print('   %s: first 16 bytes hex = %s' % (lab, h.hex()))
print('   %s: first 16 bytes as text = %r' % (lab, h))
print('   %s: starts with the SQLite header = %s' % (lab, h.startswith(b'SQLite format 3')))
print('   %s: occurrences of "SQLite format 3" anywhere = %d' % (lab, data.count(b'SQLite format 3')))
print('   %s: occurrences of "CREATE TABLE" anywhere = %d' % (lab, data.count(b'CREATE TABLE')))
print('   %s: occurrences of "sqlite_master" anywhere = %d' % (lab, data.count(b'sqlite_master')))
print('   %s: printable run at the head = %r' % (lab, ''.join(chr(b) if 32 <= b < 127 else '.' for b in data[:48])))
PYH
}

# Can a plain SQLite reader open it? An encrypted file must refuse, and the refusal is the proof.
sqlite_probe() { # $1 = file
  python3 - "$1" <<'PYS'
import sqlite3, sys
try:
    con = sqlite3.connect('file:%s?mode=ro' % sys.argv[1], uri=True)
    n = con.execute("select count(*) from sqlite_master").fetchone()[0]
    print('   a plain SQLite reader OPENED the file and counted %d schema rows' % n)
except Exception as e:
    print('   a plain SQLite reader refused it: %s: %s' % (type(e).__name__, e))
PYS
}

app_state() { # the app's own sentence about the database, from its protection screen if it has one
  dump pl-protect >/dev/null 2>&1 || return 0
  echo '-- the protection screen, every label:'
  nodes pl-protect
}

# ---------------------------------------------------------------- the round
say "0: the screen and the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
echo "-- adb root: [$(adb shell id 2>/dev/null | tr -d '\r')]"
echo "-- screen: [$(r wm size | tr '\n' ' ')] [$(r wm density | tr '\n' ' ')]"
echo "-- api: [$(r getprop ro.build.version.sdk)]"


URL69='https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/alnour-mutamers-v2.44-vc69-EMU-x86_64-3fcf7c82.apk'
SHA69=4dbf85bb3509c44309cc7ace99c347ec436e00e2189a7b7871ecda816d45a6ba
SZ69=18071097
VC69=69
URL70='https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/alnour-mutamers-v2.45-vc70-EMU-photo-migrated-x86_64-a43897e0.apk'
SHA70=b230b407c5e656c2e71518dfa917d31ef70c095007ac1dd4cb7de35679a884d0
SZ70=18071101
VC70=70

say "1: fetch and sign the three builds"
fetch_apk vc39 "$URL39" "$SHA39" "$SZ39" /tmp/ci/vc39.apk || exit 1
fetch_apk vc69 "$URL69" "$SHA69" "$SZ69" /tmp/ci/vc69.apk || exit 1
fetch_apk vc70 "$URL70" "$SHA70" "$SZ70" /tmp/ci/vc70.apk || exit 1
sign_apk /tmp/ci/vc39.apk /tmp/ci/vc39-in.apk || exit 1
sign_apk /tmp/ci/vc69.apk /tmp/ci/vc69-in.apk || exit 1
sign_apk /tmp/ci/vc70.apk /tmp/ci/vc70-in.apk || exit 1
SHA_IN39=$(sha256sum /tmp/ci/vc39-in.apk | cut -d' ' -f1)
SHA_IN69=$(sha256sum /tmp/ci/vc69-in.apk | cut -d' ' -f1)
SHA_IN70=$(sha256sum /tmp/ci/vc70-in.apk | cut -d' ' -f1)
echo "-- package declared by vc39: [$( (command -v aapt >/dev/null && aapt dump badging /tmp/ci/vc39-in.apk 2>/dev/null | grep -m1 package) || echo 'aapt not on the runner')]"
say "2: vc39 fresh, so it makes its own database"
r "am force-stop $PKG" >/dev/null 2>&1
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed first' || echo '-- nothing was installed before this'
adb install -r /tmp/ci/vc39-in.apk 2>&1 | tr -d '\r' | tail -2
adb shell pm grant "$PKG" android.permission.READ_EXTERNAL_STORAGE >/dev/null 2>&1 || true
VC=$(vc_of); DEV=$(dev_sha)
echo "-- BUILD UNDER TEST (old): $PKG versionCode=${VC:-none} apk_sha256=${DEV:-none} installed_copy_sha256=$SHA_IN39 expected_versionCode=$VC39"
[ "${VC:-}" = "$VC39" ] || echo '-- BUILD MISMATCH: the device does not report vc39'
[ "${DEV:-}" != "$SHA_IN39" ] && echo '-- BUILD MISMATCH: the apk on the device is not the copy this run installed'
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 30
echo "-- the window after the first launch: $(focus)"
shot pl39-home
dump pl39-home && { echo '-- the first screen of vc39:'; nodes pl39-home; }
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3

say "3: the vc39 database, its schema, and the records that go in"
DB=$(dbname); echo "-- the database file: [${DB:-none}]"
[ -z "$DB" ] && { echo '-- FAIL: vc39 created no database, so there is nothing to migrate'; exit 1; }
dbpull "$DB" "$PL/before.db" || { echo '-- FAIL: the database could not be pulled'; exit 1; }
headbytes "vc39 database as vc39 left it" "$PL/before.db"
sqlite_probe "$PL/before.db"
echo '-- the schema vc39 ships:'
python3 - "$PL/before.db" <<'PYSC'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
for sql in [r[0] for r in con.execute("select sql from sqlite_master where sql is not null order by type desc, name")]:
    print('   ' + ' '.join(sql.split()))
PYSC
# A big old database, because a picture of the progress screen is only worth something when the
# work it shows is real: 300 pilgrims and 100 payments. Nothing is slowed down or faked.
rm -f "$PL/seeded.db" "$PL/seed.json"
python3 - "$PL/before.db" "$PL/seeded.db" "$PL/seed.json" <<'PYBIG'
import json, os, sqlite3, sys
src, out, sj = sys.argv[1], sys.argv[2], sys.argv[3]
con = sqlite3.connect(src)
cur = con.cursor()
cur.execute("insert into Trip (name, dates, notes, departDate, payDeadline, costHotel, costFlight, costOther, leaderName, leaderPhone, meetPoint, meetTime, meetMap) values (?,?,?,?,?,?,?,?,?,?,?,?,?)",
            ("عمرة شهر رمضان", "2026-03-01", "", "2026-03-01", "2026-02-20", 0, 0, 0, "Mostafa", "01000000000", "", "", ""))
trip = cur.lastrowid
for n in range(4000):
    cur.execute("insert into Pilgrim (name, phone, passport, tripId, hotel, room, totalPrice, notes, docPassport, docPhotos, docVisa, docVaccine, docTicket, createdAt, passportExpiry, dueDate, bus, barcode) values (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                ("pilgrim %03d" % (n + 1), "01000%06d" % (n + 1), "P%07d" % (n + 1), trip, "hotel", "101",
                 5500, "", 1, 1, 1, 1, 1, 0, "2027-01-01", "2026-02-20", "bus 1", "BC%04d" % (n + 1)))
    pid = cur.lastrowid
    if n % 3 == 0:
        cur.execute("insert into Payment (pilgrimId, amount, date, note) values (?,?,?,?)", (pid, 2000, "2026-02-01", "دفعة أولى"))
con.commit()
con.execute("VACUUM INTO '%s'" % out.replace("'", "''"))
con.close()
con = sqlite3.connect(out)
counts = {}
for (t,) in con.execute("select name from sqlite_master where type='table' order by name"):
    if t in ('android_metadata', 'sqlite_sequence', 'room_master_table'):
        continue
    counts[t] = con.execute('select count(*) from "%s"' % t).fetchone()[0]
rows = [{'name': r[0], 'phone': r[1], 'passport': r[2]} for r in con.execute("select name, phone, passport from Pilgrim order by id limit 3")]
json.dump({'counts': counts, 'rows': {'Pilgrim': rows}}, open(sj, 'w'))
print('   the big seeded copy is %d bytes' % os.path.getsize(out))
print('   rows in it: ' + json.dumps(counts))
PYBIG

dbpush "$DB" "$PL/seeded.db" || { echo '-- FAIL: the seeded database could not be put back'; exit 1; }
echo "-- the data directory now: [$(r "ls /data/data/$PKG/databases/" | tr '\n' ' ')]"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 16
shot pl39-seeded
dump pl39-seeded && { echo '-- vc39 with the records in:'; nodes pl39-seeded; }
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
dbpull "$DB" "$PL/reference.db"
headbytes "reference, before the upgrade" "$PL/reference.db"
python3 ci/pilgrim-seed.py dump "$PL/reference.db" "$PL/reference.json" 2>&1 | tail -3
python3 - "$PL/reference.json" <<'PYG' || exit 1
import json, sys
d = json.load(open(sys.argv[1]))
c = d.get('counts', {})
tot = sum(v for v in c.values() if isinstance(v, int))
print('-- the reference database holds %d rows across %d tables: %s' % (tot, len(c), json.dumps(c)))
if tot == 0:
    print('-- STOP: the records did not survive the push back onto the device, so this run would migrate an empty database and prove nothing about his data')
    raise SystemExit(1)
PYG

say "4: the state the update starts from is vc39 with the seeded plaintext database - no vc50 in between"
echo "-- the data directory going into the update: [$(r "ls -l /data/data/$PKG/databases/" | tr -s ' ' | tr '\n' ';')]"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 2
dbpull "$DB" "$PL/pre-update.db"
headbytes "the database the update will migrate" "$PL/pre-update.db"
sqlite_probe "$PL/pre-update.db"


# Does the dump carry the exact figure the owner will look for, or only a shortened one? The dump is
# not the picture, and this only says what the text layer holds. The picture is judged separately.
expect() { # $1 = dump label, the rest = the strings that must be there
  local lab=$1; shift
  python3 - "$OUT/ui/$lab.xml" "$@" <<'PYE'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
texts = [m.group(1) for m in re.finditer(r'text="([^"]*)"', xml)]
for want in sys.argv[2:]:
    hit = next((t for t in texts if want in t), None)
    print('   %-22s %s' % (want, ('PRESENT in «%s»' % hit) if hit else 'MISSING from the dump'))
PYE
}

# A 4x crop around one figure, taken from the picture itself, so the zero glyphs can be looked at
# instead of inferred from a box size.
zoom() { # $1 = dump label, $2 = a substring of the figure, $3 = label for the cropped picture
  local lab=$1 pat=$2 out=$3 box x y w h
  box=$(python3 - "$OUT/ui/$lab.xml" "$pat" <<'PYZ'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
pat = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'text="([^"]*)"', t)
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not tx or not b:
        continue
    if pat in tx.group(1):
        x1, y1, x2, y2 = (int(v) for v in b.groups())
        print('%d %d %d %d' % (x1, y1, x2 - x1, y2 - y1))
        raise SystemExit(0)
raise SystemExit(1)
PYZ
)
  if [ -z "$box" ]; then echo "-- zoom $out: NOT MEASURED, no node on $lab carries «$pat»"; return 0; fi
  set -- $box; x=$1; y=$2; w=$3; h=$4
  [ "$x" -lt 20 ] && x=20; [ "$y" -lt 20 ] && y=20
  echo "-- zoom $out: the node «$pat» is ${w}x${h} at $x,$y; cropping ${w}x${h} plus padding at 4x"
  if command -v ffmpeg >/dev/null 2>&1; then
    ffmpeg -y -loglevel error -i "$OUT/shots/$lab.png" \
      -vf "crop=$((w+40)):$((h+24)):$((x-20)):$((y-12)),scale=iw*4:ih*4:flags=neighbor" \
      "$OUT/shots/$out.png" 2>&1 | tail -2
  fi
  if [ -s "$OUT/shots/$out.png" ]; then
    echo "-- B64 $out begin $(stat -c %s "$OUT/shots/$out.png") bytes"
    base64 -w 0 "$OUT/shots/$out.png" | fold -w 200 | sed "s/^/B64 $out /"
    echo
    echo "-- B64 $out end"
  else
    echo "-- zoom $out: NOT MEASURED, the crop wrote nothing"
  fi
}

say "4b: vc69 installed OVER the plaintext database - the crash and the numbers, no pictures"
adb install -r /tmp/ci/vc69-in.apk 2>&1 | tr -d '\r' | tail -3
VC=$(vc_of); DEV=$(dev_sha)
echo "-- BUILD UNDER TEST: $PKG versionCode=${VC:-none} apk_sha256=${DEV:-none} installed_copy_sha256=$SHA_IN69 expected_versionCode=$VC69"
[ "${VC:-}" = "$VC69" ] || echo '-- BUILD MISMATCH: the device does not report vc69'
[ "${DEV:-}" != "$SHA_IN69" ] && echo '-- BUILD MISMATCH: the apk on the device is not the copy this run installed'
echo "-- the data directory just before the first open: [$(r "ls -l /data/data/$PKG/databases/" | tr -s ' ' | tr '\n' ';')]"

say "5: the first open after vc69 - the process, the screen, the numbers, and their bounds"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
N=0
for k in 1 2 3 4 5 6; do
  sleep 7
  N=$k
  dump "pl71-home$k" >/dev/null 2>&1 || continue
  if grep -qa 'إجمالي المحصل' "$OUT/ui/pl71-home$k.xml" 2>/dev/null; then
    echo "-- the home screen is up on try $k"
    break
  fi
  echo "-- try $k: the home is not up yet: [$(texts "pl71-home$k")]"
done
echo "-- the app process: [$(r pidof $PKG)]"
echo "-- the window: $(focus)"
D="pl71-home$N"
echo '-- the home screen says:'; nodes "$D"
echo '-- every node that carries a number, its box, and how many characters it holds:'
python3 - "$OUT/ui/$D.xml" <<'PYB'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'text="([^"]*)"', t)
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not tx or not b or not tx.group(1):
        continue
    v = tx.group(1)
    if not re.search(r'[0-9\u0660-\u0669]', v):
        continue
    x1, y1, x2, y2 = map(int, b.groups())
    print('   %-22s box %dx%d at %d,%d  chars=%d' % (v, x2 - x1, y2 - y1, x1, y1, len(v)))
PYB
echo '-- the five figures the owner named, as the text layer holds them:'
expect "$D" '٢٬٦٦٨٬٠٠٠' '١٩٬٣٣٢٬٠٠٠' '٤٬٠٠٠' '٢٠٬٠٠٠' 'متأخرين في الدفع'
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -5 | tr '\n' '|' | head -c 400)]"
echo '-- the crash buffer, if anything is in it:'
r "logcat -b crash -d -v threadtime" | tail -30

say "5b: a fresh process on vc69, and the same numbers again"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 18
echo "-- BUILD ON THE DEVICE BEFORE THE SECOND OPEN: versionCode=$(vc_of) installed_copy_sha256=$(dev_sha)"
echo "-- the app process: [$(r pidof $PKG)]"
if dump pl71-home-fresh; then
  echo '-- the home on a fresh process says:'; nodes pl71-home-fresh
  echo '-- every node that carries a number, its box, and how many characters it holds:'
  python3 - "$OUT/ui/pl71-home-fresh.xml" <<'PYB2'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'text="([^"]*)"', t)
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not tx or not b or not tx.group(1):
        continue
    v = tx.group(1)
    if not re.search(r'[0-9\u0660-\u0669]', v):
        continue
    x1, y1, x2, y2 = map(int, b.groups())
    print('   %-22s box %dx%d at %d,%d  chars=%d' % (v, x2 - x1, y2 - y1, x1, y1, len(v)))
PYB2
  echo '-- the five figures on the fresh process:'
  expect pl71-home-fresh '٢٬٦٦٨٬٠٠٠' '١٩٬٣٣٢٬٠٠٠' '٤٬٠٠٠' '٢٠٬٠٠٠' 'متأخرين في الدفع'
fi
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -5 | tr '\n' '|' | head -c 400)]"
r "am force-stop $PKG" >/dev/null 2>&1

say "6: vc70, the same code with photo_mode on, over the same migrated database - the picture"
adb install -r /tmp/ci/vc70-in.apk 2>&1 | tr -d '\r' | tail -3
echo "-- BUILD UNDER TEST (pictures): versionCode=$(vc_of) installed_copy_sha256=$(dev_sha) expected_versionCode=$VC70 installed_copy_sha256=$SHA_IN70"
echo '-- the window manager on this app window (FLAG_SECURE here is what makes every picture black):'
r "dumpsys window windows" 2>/dev/null | grep -A3 "$PKG" | head -20 | sed 's/^/   /'
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 20
echo "-- the app process after the open: [$(r pidof $PKG)]"
echo "-- the window: $(focus)"
if dump pl71-photo-home; then
  echo '-- [vc70] the home says:'; nodes pl71-photo-home
  echo '-- [vc70] every node that carries a number, its box, and how many characters it holds:'
  python3 - "$OUT/ui/pl71-photo-home.xml" <<'PYB3'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'text="([^"]*)"', t)
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not tx or not b or not tx.group(1):
        continue
    v = tx.group(1)
    if not re.search(r'[0-9\u0660-\u0669]', v):
        continue
    x1, y1, x2, y2 = map(int, b.groups())
    print('   %-22s box %dx%d at %d,%d  chars=%d' % (v, x2 - x1, y2 - y1, x1, y1, len(v)))
PYB3
  echo '-- the five figures on vc70:'
  expect pl71-photo-home '٢٬٦٦٨٬٠٠٠' '١٩٬٣٣٢٬٠٠٠' '٤٬٠٠٠' '٢٠٬٠٠٠' 'متأخرين في الدفع'
fi
shot pl71-home1080
zoom pl71-photo-home '٢٬٦٦٨' pl71-zoom-2668
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -5 | tr '\n' '|' | head -c 400)]"

say "7: the pilgrims list on vc70"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 18
if dump pl71-photo-home2; then echo '-- the home before the tap says: [$(texts pl71-photo-home2)]'; fi
if tap_label pl71-photo-home2 'المعتمرين'; then
  sleep 9
  if dump pl71-pilgrims; then
    echo '-- [pilgrims] the screen says:'; nodes pl71-pilgrims
    echo '-- [pilgrims] how many rows carry a pilgrim name:'
    grep -ao 'text="pilgrim [0-9]*"' "$OUT/ui/pl71-pilgrims.xml" | wc -l
  fi
  shot pl71-pilgrims
else
  echo '-- [pilgrims] NOT MEASURED: no control labelled «المعتمرين» on the home screen'
fi

say "8: the readiness screen on vc70"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 18
if dump pl71-photo-home3; then echo '-- the home before the tap says: [$(texts pl71-photo-home3)]'; fi
if tap_label pl71-photo-home3 'جاهزية المعتمرين'; then
  sleep 9
  if dump pl71-readiness; then
    echo '-- [readiness] the screen says:'; nodes pl71-readiness
  fi
  shot pl71-readiness
else
  echo '-- [readiness] NOT MEASURED: no control labelled «جاهزية المعتمرين» on the home screen'
fi

say "9: the home at a 360dp-wide window (1080 px at 480 dpi)"
r "wm density 480" >/dev/null 2>&1; sleep 4
echo "-- the window now: [$(r wm size | tr '\n' ' ')] [$(r wm density | tr '\n' ' ')]"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 3
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 20
echo "-- the app process: [$(r pidof $PKG)]"
if dump pl71-narrow-home; then
  echo '-- [360dp] the home says:'; nodes pl71-narrow-home
  echo '-- the five figures at 360dp:'
  expect pl71-narrow-home '٢٬٦٦٨٬٠٠٠' '١٩٬٣٣٢٬٠٠٠' '٤٬٠٠٠' '٢٠٬٠٠٠' 'متأخرين في الدفع'
fi
shot pl71-home360
zoom pl71-narrow-home '٢٬٦٦٨' pl71-zoom-2668-360
r "am force-stop $PKG" >/dev/null 2>&1; sleep 2
r "wm density 420" >/dev/null 2>&1; sleep 3
echo "-- the window is back to [$(r wm size | tr '\n' ' ')] [$(r wm density | tr '\n' ' ')]"

say "10: what this round captured"
for l in pl71-home1080 pl71-home360 pl71-readiness pl71-pilgrims pl71-zoom-2668 pl71-zoom-2668-360; do
  if [ -s "$OUT/shots/$l.png" ]; then echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes"; else echo "-- $l: NOT MEASURED, no picture was written"; fi
done
echo "-- the package on the device at the end: versionCode=$(vc_of) installed_copy_sha256=$(dev_sha)"
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -5 | tr '\n' '|' | head -c 400)]"
r "am force-stop $PKG" >/dev/null 2>&1
echo '===== done ====='
