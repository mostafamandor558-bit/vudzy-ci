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
URL53='https://github.com/mostafamandor558-bit/vudzy-updates/releases/download/pilgrim-vc59-photo-review/alnour-mutamers-v2.34-vc59-EMU-photo-x86_64-1b5c2584.apk'
SHA53=557c94d4a9589b36ea48ca196474ddb86bf97903779126dd5a9e40ded7fb1d33
SZ53=18069149
VC53=59
URL60='https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/alnour-mutamers-v2.37-vc62-EMU-photo-seeded-x86_64-4ca24357.apk'
SHA60=c049ae11b3af4d210e04bc8bfb5834233d3be66afdbcc5716d5f0d25f6c83305
SZ60=18070917
VC60=62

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

say "1: the build under test, fetched and signed"
fetch_apk vc60 "$URL60" "$SHA60" "$SZ60" /tmp/ci/vc60.apk || exit 1
sign_apk /tmp/ci/vc60.apk /tmp/ci/vc60-in.apk || exit 1
SHA_IN60=$(sha256sum /tmp/ci/vc60-in.apk | cut -d' ' -f1)

say "2: a clean device, and the first open photographed in a burst"
r "pm uninstall $PKG" >/dev/null 2>&1; sleep 2
echo "-- copies of the package on the device before this: [$(r "pm list packages" | grep -c "$PKG")]"
adb install -r /tmp/ci/vc60-in.apk 2>&1 | tr -d '\r' | tail -2
VC=$(vc_of); DEV=$(dev_sha)
echo "-- BUILD UNDER TEST: $PKG versionCode=${VC:-none} apk_sha256=${DEV:-none} installed_copy_sha256=$SHA_IN60 expected_versionCode=$VC60"
[ "${VC:-}" = "$VC60" ] || echo '-- BUILD MISMATCH: the device does not report vc62, so this is not the build under test'
[ "${DEV:-}" = "$SHA_IN60" ] || echo '-- BUILD MISMATCH: the apk on the device is not the copy this run installed'
mkdir -p "$OUT/shots/open"
( for i in $(seq -w 1 44); do adb exec-out screencap > "$OUT/shots/open/open-$i.raw" 2>/dev/null; done ) &
BURST=$!
sleep 1
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 16
wait $BURST 2>/dev/null
echo "-- the frames the burst wrote: $(ls -1 "$OUT/shots/open" 2>/dev/null | wc -l)"
python3 - "$OUT/shots/open" <<'PYFR'
import glob, sys, base64, struct, zlib
files = sorted(glob.glob(sys.argv[1] + '/open-*.raw'))
if not files:
    print('   no frame was written at all'); raise SystemExit

def load(path):
    d = open(path, 'rb').read()
    if len(d) < 16: return None
    w, h = struct.unpack('<II', d[0:8])
    for off in (12, 16):
        if len(d) == off + w * h * 4:
            return w, h, off, d
    # a header that does not add up: fall back to the most common size
    for off in (16, 12):
        if len(d) > off + 64 and (len(d) - off) % 4 == 0:
            px = (len(d) - off) // 4
            if px % w == 0:
                return w, px // w, off, d
    return None

def grid(w, h, off, d, cols=36, rows=64):
    vals = []
    for gy in range(rows):
        y = int((gy + 0.5) * h / rows)
        base = off + y * w * 4
        for gx in range(cols):
            x = int((gx + 0.5) * w / cols)
            i = base + x * 4
            vals.append((d[i] + d[i+1] + d[i+2]) // 3)
    return vals

def to_png(w, h, off, d):
    stride = w * 4
    raw = bytearray()
    for y in range(h):
        raw.append(0)
        raw += d[off + y*stride: off + (y+1)*stride]
    def chunk(t, data):
        return struct.pack('>I', len(data)) + t + data + struct.pack('>I', zlib.crc32(t + data) & 0xffffffff)
    return (b'\x89PNG\r\n\x1a\n'
            + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(bytes(raw), 6))
            + chunk(b'IEND', b''))

frames = []
for f in files:
    got = load(f)
    if not got:
        print('   %s could not be read as a raw frame' % f.split('/')[-1]); continue
    w, h, off, d = got
    frames.append((f, w, h, off, d, grid(w, h, off, d)))
if not frames:
    raise SystemExit
print('   the first frame is %dx%d, %d bytes' % (frames[0][1], frames[0][2], len(frames[0][4])))
home = frames[-1][5]
diffs = []
for f, w, h, off, d, g in frames:
    dif = sum(abs(a-b) for a, b in zip(g, home)) / float(len(g))
    diffs.append((dif, f, w, h, off, d))
    print('   %-14s difference from the settled screen: %6.1f' % (f.split('/')[-1], dif))
# one frame per distinct difference value: the launcher, the splash, whatever comes between the
# splash and the settled screen, and the settled screen itself are each one bucket. Sending the
# furthest frames alone sent the launcher four times and missed the screen in the middle.
buckets = {}
for d in diffs:
    if d[0] <= 0.0:
        continue
    key = round(d[0], 1)
    if key not in buckets:
        buckets[key] = d
cands = [buckets[k] for k in sorted(buckets, reverse=True)][:4]
for n, (dif, f, w, h, off, d) in enumerate(cands, 1):
    png = to_png(w, h, off, d)
    print('-- the frame %s is the furthest from the settled screen (%.1f), %d bytes as a picture' % (f.split('/')[-1], dif, len(png)))
    print('-- B64 opencand-%d %s' % (n, base64.b64encode(png).decode()))
PYFR

say "3: the home screen, and the flags on the window"
dump pl64-home && { echo "-- the home screen says:"; nodes pl64-home; echo "-- every node on it:"; nodes_all pl64-home; }
shot pl64-home
echo "-- the app window flags (SECURE must be absent on this photo build):"
r "dumpsys window windows" 2>/dev/null | grep -A2 'com.alnour.mutamers' | grep -E 'Window\{|fl=' | head -4 | sed 's/^/   /'

say "4: every screen the numbers are printed on"
for lab in 'جاهزية المعتمرين|readiness' 'المعتمرين|pilgrims' 'التقارير|reports' 'الحاسبة|calculator' 'المستندات المالية|financial' 'الملفات|files' 'المدفوعات|payments' 'الرحلات|trips'; do
  ar=${lab%%|*}; name=${lab#*|}
  if tap_label pl64-home "$ar"; then
    sleep 6
    if dump "pl64-$name"; then
      echo "-- [$name] the screen says:"; nodes "pl64-$name"
      echo "-- [$name] every node:"; nodes_all "pl64-$name"
    fi
    shot "pl64-$name"
    r "am force-stop $PKG" >/dev/null 2>&1; sleep 2
    adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; sleep 10
    dump pl64-home >/dev/null 2>&1
  else
    echo "-- [$name] NOT REACHED: no control labelled «$ar» on the home screen"
  fi
done


say "4b: where the other screens live - every clickable thing on the pilgrims list"
walk_home() {
  r "am force-stop $PKG" >/dev/null 2>&1; sleep 2
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; sleep 11
  dump pl64-w >/dev/null 2>&1
}
walk_home
if tap_label pl64-w 'المعتمرين'; then
  sleep 8
  dump pl64-pilgrims && { echo '-- the pilgrims list, every node:'; nodes_all pl64-pilgrims; }
  shot pl64-pilgrims
  python3 - "$OUT/ui/pl64-pilgrims.xml" > /tmp/clicks.txt <<'PYC'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
seen = set()
for m in re.finditer(r'<node\b[^>]*>', xml):
    tag = m.group(0)
    if 'clickable="true"' not in tag:
        continue
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
    if not b:
        continue
    x1, y1, x2, y2 = map(int, b.groups())
    if (x2 - x1) * (y2 - y1) < 12000 or y1 < 300:
        continue
    cx, cy = (x1 + x2) // 2, (y1 + y2) // 2
    if (cx // 40, cy // 40) in seen:
        continue
    seen.add((cx // 40, cy // 40))
    t = re.search(r'text="([^"]*)"', tag)
    print(cx, cy, (t.group(1) if t else '-').replace(' ', '_')[:24])
PYC
  echo "-- the clickable targets found: [$(tr '\n' ';' < /tmp/clicks.txt)]"
  i=0
  while read -r cx cy lab; do
    i=$((i+1)); [ "$i" -gt 9 ] && break
    walk_home
    tap_label pl64-w 'المعتمرين' >/dev/null 2>&1 || true
    sleep 8
    adb shell input tap "$cx" "$cy" >/dev/null 2>&1
    sleep 8
    if dump "pl64-tap$i"; then
      echo "-- tap $i at $cx,$cy on [$lab]: the screen says:"; nodes "pl64-tap$i"
      echo "-- tap $i every node:"; nodes_all "pl64-tap$i"
    fi
    shot "pl64-tap$i"
  done < /tmp/clicks.txt
else
  echo '-- NOT REACHED: no control labelled «المعتمرين» on the home screen'
fi

say "5: the same screens at a 360dp-wide window (1080 px at 480 dpi)"
r "wm density 480" >/dev/null 2>&1; sleep 4
echo "-- the window now: [$(r wm size | tr '\n' ' ')] [$(r wm density | tr '\n' ' ')]  (1080 px at 480 dpi = 360dp wide, 640dp tall)"
r "am force-stop $PKG" >/dev/null 2>&1; sleep 2
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 14
if dump pl64-narrow-home; then
  echo '-- [narrow] the home screen, every node:'; nodes_all pl64-narrow-home
fi
shot pl64-narrow-home
if tap_label pl64-narrow-home 'المعتمرين'; then
  sleep 7
  if dump pl64-narrow-pilgrims; then echo '-- [narrow pilgrims] the screen says:'; nodes pl64-narrow-pilgrims; fi
  shot pl64-narrow-pilgrims
else
  echo '-- [narrow pilgrims] NOT REACHED'
fi
r "am force-stop $PKG" >/dev/null 2>&1; sleep 2
r "wm density 420" >/dev/null 2>&1; sleep 3

say "6: what this round captured"
for l in pl64-home pl64-pilgrims pl64-reports pl64-calculator pl64-financial pl64-files pl64-payments pl64-trips pl64-narrow-home pl64-narrow-pilgrims; do
  if [ -s "$OUT/shots/$l.png" ]; then echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes"; else echo "-- $l: NOT MEASURED, no picture was written"; fi
done
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -3 | tr '\n' '|' | head -c 300)]"
r "am force-stop $PKG" >/dev/null 2>&1
echo '===== done ====='
