#!/usr/bin/env bash
# al-Nour pilgrims (com.alnour.mutamers) vc91 x86_64, the attach scenario, with the whole logcat kept.
# Install vc89, add three pilgrims by hand in the UI, export the encrypted backup, pull the file off
# the device and prove both sha256s match. Part B (uninstall + clean install + import + compare)
# runs on the file this one leaves behind.
# Nothing here judges the app's code; it only records what the device does, with the installed sha256.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG="com.alnour.mutamers"
DENSITY=420
PASSW="Test1234Test"
APK_NAME="${ALNOUR_APK:-alnour-mutamers-v2.73-vc98-x86_64-demo-6761f370.apk}"
APK_SHA="${ALNOUR_SHA:-61e2028465ca30da7b8a2ca893ab9f0eaaf66b8681eea9bfe1b3f0f49945dffd}"
APK_SZ="18612252"
VC="98"
BASELINE="${ALNOUR_BASE:-0}"
VLABEL="${ALNOUR_LABEL:-vc98 demo}"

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
# the error from uiautomator is printed, never swallowed: a silent dump failure cost run #95 and #97
dump() {
  local lab=$1 i err
  for i in 1 2 3; do
    err=$(adb shell uiautomator dump /sdcard/d.xml 2>&1 | tr -d '\r')
    adb pull /sdcard/d.xml "$OUT/ui/$lab.xml" >/dev/null 2>&1
    if [ -s "$OUT/ui/$lab.xml" ] && grep -qa '<node' "$OUT/ui/$lab.xml"; then
      [ -n "$err" ] && echo "-- dump $lab worked; uiautomator also said: [$err]"
      return 0
    fi
    echo "-- dump $lab try $i failed; uiautomator said: [$err]"
    sleep 2
  done
  echo "-- dump $lab: FAILED three times"
  return 1
}
texts() {
  [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  { grep -ao 'text="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^text="//; s/"$//'
    grep -ao 'content-desc="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^content-desc="//; s/"$//'; } \
    | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'
}
nodes() {
  python3 - "$OUT/ui/$1.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
i = 0
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    cls = re.search(r'\bclass="([^"]*)"', t)
    cls = cls.group(1) if cls else ''
    tx = re.search(r'\btext="([^"]*)"', t)
    tx = tx.group(1) if tx else ''
    cd = re.search(r'\bcontent-desc="([^"]*)"', t)
    cd = cd.group(1) if cd else ''
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    cx, cy = (x1+x2)//2, (y1+y2)//2
    if 'EditText' in cls:
        print('EDIT %d %d %d hint=[%s] text=[%s]' % (i, cx, cy, cd, tx)); i += 1
PYT
}
tap_text() {
  local lab=$1 pat=$2 xml="$OUT/ui/$1.xml" xy
  [ -s "$xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$xml" "$pat" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
pat = sys.argv[2]
best = None
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    for attr in ('text', 'content-desc'):
        tx = re.search(r'\b%s="([^"]*)"' % attr, t)
        if not tx or not tx.group(1) or not re.search(pat, tx.group(1)): continue
        b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
        if not b: continue
        x1, y1, x2, y2 = (int(v) for v in b.groups())
        if x2 - x1 < 4 or y2 - y1 < 4: continue
        best = ((x1+x2)//2, (y1+y2)//2); break
    if best: break
if not best: raise SystemExit(1)
print('%d %d' % best)
PYT
)
  [ -z "$xy" ] && { echo "-- no node matching /$pat/ on $lab"; return 1; }
  echo "-- tap /$pat/ at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}
# tap the n-th EditText of a dump, clear it, and type
fill_idx() {
  local lab=$1 idx=$2 val=$3 xy
  xy=$(nodes "$lab" | awk -v n="$idx" '$1=="EDIT" && $2==n {print $3, $4}')
  [ -z "$xy" ] && { echo "-- no EditText #$idx on $lab"; return 1; }
  echo "-- field #$idx at $xy <- [$val]"
  adb shell input tap $xy >/dev/null 2>&1; sleep 1
  adb shell input keyevent 123 >/dev/null 2>&1
  for k in $(seq 1 40); do adb shell input keyevent 67 >/dev/null 2>&1; done
  adb shell input text "$val" >/dev/null 2>&1; sleep 1
}

tap_sub_after() {
  local lab=$1 want=$2 xml="$OUT/ui/$1.xml" xy
  [ -s "$xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$xml" "$want" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
want = sys.argv[2]
nodes = list(re.finditer(r'<node\b[^>]*>', xml))
def txt(t):
    m = re.search(r'\btext="([^"]*)"', t)
    return m.group(1) if m else ''
def bnd(t):
    m = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    return tuple(int(v) for v in m.groups()) if m else None
idx = None
for i, m in enumerate(nodes):
    if txt(m.group(0)).strip() == want:
        idx = i; break
if idx is None:
    raise SystemExit(1)
for m in nodes[idx+1:]:
    t = m.group(0)
    tx = txt(t)
    if 'ناقص' in tx or 'تم الإرفاق' in tx:
        b = bnd(t)
        if b:
            print((b[0]+b[2])//2, (b[1]+b[3])//2); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no sub-label under /$want/ on $lab"; return 1; }
  echo "-- the sub-label under /$want/ is at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}


open_pilgrim() {
  local want=$1 i off xy
  for i in 1 2 3 4 5; do
    dump O$i >/dev/null 2>&1
    if texts O$i | grep -qa 'ملف المعتمر'; then echo "-- the pilgrim file is open (try $i)"; return 0; fi
    case $i in 1) off=40 ;; 2) off=-40 ;; 3) off=120 ;; 4) off=0 ;; 5) off=200 ;; esac
    xy=$(python3 - "$OUT/ui/O$i.xml" "$want" "$off" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
want = sys.argv[2]; off = int(sys.argv[3])
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'\btext="([^"]*)"', t)
    if not tx or want not in tx.group(1): continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    print((x1+x2)//2, (y1+y2)//2 + off); raise SystemExit(0)
raise SystemExit(1)
PYT
)
    if [ -z "$xy" ]; then echo "-- /$want/ is not on the list (try $i)"; sleep 3; continue; fi
    echo "-- tapping the row at $xy (try $i)"
    adb shell input tap $xy >/dev/null 2>&1
    sleep 5
  done
  dump Olast >/dev/null 2>&1
  echo "-- the pilgrim file never opened; the screen is: [$(texts Olast | cut -c1-400)]"
  return 1
}

back() { echo "-- back"; adb shell input keyevent 4 >/dev/null 2>&1; sleep 3; }
alive() { r "pidof $PKG" | tr -d ' '; }
fg() { r "dumpsys activity activities" | grep -m1 -E 'mResumedActivity|topResumedActivity' | sed 's/.*u0 //; s/ .*//' | tr -d '}'; }
launch() { adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; sleep ${1:-18}; }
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

say "0: the device, as the work order asks - size, density, locales, printed back"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density $DENSITY" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "settings put system system_locales ar-EG" >/dev/null 2>&1
# every animation off: a screen that never goes idle is why uiautomator dump failed in #97
r "settings put global window_animation_scale 0" >/dev/null 2>&1
r "settings put global transition_animation_scale 0" >/dev/null 2>&1
r "settings put global animator_duration_scale 0" >/dev/null 2>&1
sleep 3
echo "-- wm size:        [$(r 'wm size')]"
echo "-- wm density:     [$(r 'wm density')]"
echo "-- system_locales: [$(r 'settings get system system_locales')]"
echo "-- persist locale: [$(r 'getprop persist.sys.locale')]"
echo "-- animation scales: window=[$(r 'settings get global window_animation_scale')] transition=[$(r 'settings get global transition_animation_scale')] animator=[$(r 'settings get global animator_duration_scale')]"
echo "-- dont-keep-activities, before: [$(r 'settings get global always_finish_activities')]"
r "settings put global always_finish_activities 0" >/dev/null 2>&1
r "settings put secure always_finish_activities 0" >/dev/null 2>&1
sleep 1
echo "-- dont-keep-activities, after:  [$(r 'settings get global always_finish_activities')]  (0 = the system must not destroy an activity just because it left the screen)"

say "1: $VLABEL x86_64 build, the packaging gate, and the install"
rm -f /tmp/ci/app.apk
ci_fetch "$APK_NAME" /tmp/ci/app.apk || { echo "-- FAIL: $APK_NAME did not come down from ci/"; exit 1; }
GOT_SZ=$(stat -c %s /tmp/ci/app.apk); GOT_SHA=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)
echo "-- $VLABEL x86_64: $GOT_SZ bytes sha256=$GOT_SHA"
[ "$GOT_SZ" = "$APK_SZ" ] || { echo "-- FAIL: expected $APK_SZ bytes"; exit 1; }
[ "$GOT_SHA" = "$APK_SHA" ] || { echo "-- FAIL: not the build the builder sent ($APK_SHA)"; exit 1; }
echo "-- the abis in it: [$(unzip -l /tmp/ci/app.apk | grep -oE 'lib/[^/]+/' | sort -u | tr '\n' ' ')]"
GATE=0
python3 - /tmp/ci/app.apk <<'PYG'
import sys, zipfile, struct
p = sys.argv[1]; z = zipfile.ZipFile(p); i = z.getinfo('resources.arsc')
f = open(p, 'rb'); f.seek(i.header_offset); hdr = f.read(30)
nl, el = struct.unpack('<HH', hdr[26:30])
off = i.header_offset + 30 + nl + el
print('-- resources.arsc: compress_type=%d header_offset=%d name_len=%d extra_len=%d data_off=%d data_off%%4=%d'
      % (i.compress_type, i.header_offset, nl, el, off, off % 4))
raise SystemExit(2 if (i.compress_type != 0 or off % 4 != 0) else 0)
PYG
ARITH=$?
ZIP=missing
for cand in "$(command -v zipalign 2>/dev/null)" "$ANDROID_HOME"/build-tools/*/zipalign "$ANDROID_SDK_ROOT"/build-tools/*/zipalign; do
  [ -x "$cand" ] && { ZIP=$cand; break; }
done
if [ "$ZIP" != missing ]; then
  "$ZIP" -c -p -v 4 /tmp/ci/app.apk > /tmp/zab.log 2>&1
  ZARC=$?
  echo "-- zipalign -c -p 4 exit: [$ZARC]"
  grep -a 'resources.arsc' /tmp/zab.log | head -2 | sed 's/^/   /'
  [ "$ZARC" -eq 0 ] || GATE=1
else
  echo "-- zipalign not on this runner; judging on the arithmetic"
  [ "$ARITH" -eq 0 ] || GATE=1
fi
if [ "$GATE" -ne 0 ]; then echo "-- REJECT PACKAGING: resources.arsc must be stored and 4-byte aligned; no install was attempted"; exit 1; fi
echo "-- the gate passed"
SIGNER=""
for cand in "$(command -v apksigner 2>/dev/null)" "$ANDROID_HOME"/build-tools/*/apksigner "$ANDROID_SDK_ROOT"/build-tools/*/apksigner; do
  [ -x "$cand" ] && { SIGNER=$cand; break; }
done
if [ -n "$SIGNER" ]; then
  echo "-- apksigner verify:"
  "$SIGNER" verify --print-certs -v /tmp/ci/app.apk 2>&1 | grep -aiE 'verified|Signer #1 certificate DN|SHA-256 digest|v2 scheme|v3 scheme' | head -8 | sed 's/^/   /'
else
  echo "-- apksigner not on this runner; the signature is NOT MEASURED here"
fi
AAPT=""
for cand in "$(command -v aapt 2>/dev/null)" "$ANDROID_HOME"/build-tools/*/aapt "$ANDROID_SDK_ROOT"/build-tools/*/aapt; do
  [ -x "$cand" ] && { AAPT=$cand; break; }
done
echo "-- the badging line: [$("$AAPT" dump badging /tmp/ci/app.apk 2>/dev/null | head -1)]"
echo "-- what was on the device before: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
adb install -r /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
PKGINFO=$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')
echo "-- after the install: [$PKGINFO]"
case "$PKGINFO" in *versionCode=$VC*) echo "-- PASS: versionCode=$VC is what is installed";; *) echo "-- FAIL: the install did not land on vc$VC (read: [$PKGINFO])"; exit 1;; esac
BASE=$(r "pm path $PKG" | sed -n 's/^package://p' | head -1)
echo "-- the installed base.apk: $BASE sha256=[$(r "sha256sum '$BASE'")]"
echo "-- the signer on the device: [$(r "dumpsys package $PKG" | grep -aiE 'signatures' | head -1)]"
r "pm grant $PKG android.permission.POST_NOTIFICATIONS" >/dev/null 2>&1
r "logcat -c" >/dev/null 2>&1

say "1b: wipe whatever this emulator already had"
echo "-- before the wipe: [$(r "dumpsys package $PKG" | grep -aE 'versionCode' | head -1)]"
echo "-- pm uninstall: [$(r "pm uninstall $PKG")]"
sleep 3
adb install /tmp/ci/app.apk 2>&1 | tail -2 | sed 's/^/   /'
PKGINFO2=$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')
echo "-- after the clean install: [$PKGINFO2]"
case "$PKGINFO2" in *versionCode=$VC*) echo "-- PASS: vc$VC on a wiped device";; *) echo "-- FAIL: [$PKGINFO2]"; exit 1;; esac
r "pm grant $PKG android.permission.POST_NOTIFICATIONS" >/dev/null 2>&1

say "1c: the autobackup that runs when the app is opened, with the whole alnour log kept"
r "logcat -c" >/dev/null 2>&1
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 25
echo "-- every line tagged alnour since the app was opened:"
r "logcat -d -s alnour:*" | cut -c1-240 | sed 's/^/   /'
echo "-- the backup lines on their own:"
r "logcat -d" | grep -aE 'backup:|auto: |store: ' | cut -c1-240 | sed 's/^/   /'
echo "-- the autobackup dir right now: [$(r "ls -l /data/data/$PKG/files/autobackup" | tr '\n' ' ')]"

say "2: it opens"
launch 30
for i in 1 2 3; do
  dump A0-open >/dev/null 2>&1
  T=$(texts A0-open)
  echo "-- screen $i: [$(echo "$T" | cut -c1-500)]"
  case "$T" in
    *'كلمة السر'*|*'PIN'*|*'رمز'*|*'مرحبا'*|*'أهلا'*|*'التالي'*|*'تخطي'*|*'تخطّي'*)
      tap_text A0-open '^(تمام|حسناً|حسنا|تخطي|تخطّي|التالي|موافق|OK|Got it)$' >/dev/null 2>&1; sleep 3 ;;
    *) break ;;
  esac
done
dump A1-home >/dev/null 2>&1
echo "-- the first screen: [$(texts A1-home | cut -c1-900)]"
shot A1-home
echo "-- the foreground: [$(fg)]  the process: [$(alive)]"
echo "-- every text node on it, with bounds:"
python3 - "$OUT/ui/A1-home.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'\btext="([^"]*)"', t); cd = re.search(r'\bcontent-desc="([^"]*)"', t)
    v = (tx.group(1) if tx else '') or (cd.group(1) if cd else '')
    if not v: continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    print('   [%s] %s' % (b.group(0)[8:-1] if b else '?', v[:90]))
PYT

swipe_up() { adb shell input swipe 540 1600 540 500 350 >/dev/null 2>&1; sleep 2; }
swipe_down() { adb shell input swipe 540 500 540 1600 350 >/dev/null 2>&1; sleep 2; }
# tap a node by its resource-id, only when it is on screen (uiautomator drops the ones that are not)
tap_id() {
  local lab=$1 id=$2 xy
  [ -s "$OUT/ui/$lab.xml" ] || return 1
  xy=$(python3 - "$OUT/ui/$lab.xml" "$id" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
want = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    rid = re.search(r'\bresource-id="([^"]*)"', t)
    if not rid or want not in rid.group(1): continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y2 <= 0 or y1 >= 1920 or x2 - x1 < 4 or y2 - y1 < 4: continue
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- id /$id/ is not on screen in $lab"; return 1; }
  echo "-- tap id /$id/ at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}
scroll_find_id() {
  local id=$1 i
  for i in 1 2 3 4 5 6 7 8; do
    dump "R$i" >/dev/null 2>&1
    if tap_id "R$i" "$id"; then return 0; fi
    swipe_up
  done
  return 1
}
scroll_find_text() {
  local pat=$1 i
  for i in 1 2 3 4 5 6 7 8; do
    dump "Q$i" >/dev/null 2>&1
    if tap_text "Q$i" "$pat"; then return 0; fi
    swipe_up
  done
  return 1
}
type_into() {
  local lab=$1 id=$2 val=$3
  dump "$lab" >/dev/null 2>&1
  if ! tap_id "$lab" "$id" >/dev/null 2>&1; then echo "-- FAIL: $id not on $lab"; return 1; fi
  sleep 1
  adb shell input keyevent 123 >/dev/null 2>&1
  for k in $(seq 1 30); do adb shell input keyevent 67 >/dev/null 2>&1; done
  adb shell input text "$val" >/dev/null 2>&1
  sleep 1
  adb shell input keyevent 111 >/dev/null 2>&1   # ESC closes the soft keyboard so the layout stops moving
  sleep 2
  return 0
}
save_form() {
  local lab=$1 i
  for i in 1 2 3; do
    dump "$lab" >/dev/null 2>&1
    if tap_id "$lab" btnSave >/dev/null 2>&1; then echo "-- save tapped (btnSave)"; return 0; fi
    if tap_text "$lab" '^حفظ$|^تم$|^موافق$|^حفظ البيانات$' >/dev/null 2>&1; then echo "-- save tapped by text"; return 0; fi
    echo "-- no save control on $lab try $i; scrolling the form"
    adb shell input swipe 540 1600 540 700 350 >/dev/null 2>&1
    sleep 2
  done
  return 1
}
add_pilgrim() {
  local n=$1 nm=$2 pp=$3
  echo; echo "-- pilgrim $n: name=[$nm] passport=[$pp]"
  r "am start -n com.alnour.mutamers/.ui.PilgrimsActivity" >/dev/null 2>&1; sleep 4
  dump L$n >/dev/null 2>&1
  if ! tap_id L$n fabAdd >/dev/null 2>&1; then echo "-- FAIL: fabAdd not on the list"; return 1; fi
  sleep 5
  dump F$n >/dev/null 2>&1
  echo "-- the foreground right after fabAdd: [$(fg)]"
  echo "-- the form: [$(texts F$n | cut -c1-500)]"
  if ! texts F$n | grep -qa 'الاسم بالكامل'; then
    echo "-- FAIL: the add form did not open (the foreground is [$(fg)]); the crash buffer says:"
    r "logcat -d -b crash" | tail -40 | cut -c1-240 | sed 's/^/   /'
    echo "-- every FATAL/exception in the main buffer:"
    r "logcat -d" | grep -aE 'FATAL|AndroidRuntime|Exception' | tail -30 | cut -c1-240 | sed 's/^/   /'
    return 1
  fi
  type_into F$n inputName "$nm"
  type_into F$n inputPassport "$pp"
  dump F${n}b >/dev/null 2>&1
  echo "-- after typing: [$(texts F${n}b | cut -c1-500)]"
  shot F${n}b
  echo "-- every clickable id on the filled form:"
  python3 - "$OUT/ui/F${n}b.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    rid = re.search(r'\bresource-id="([^"]*)"', t); rid = rid.group(1) if rid else ''
    tx = re.search(r'\btext="([^"]*)"', t); tx = tx.group(1) if tx else ''
    cd = re.search(r'\bcontent-desc="([^"]*)"', t); cd = cd.group(1) if cd else ''
    cl = re.search(r'\bclickable="([^"]*)"', t); cl = cl.group(1) if cl else ''
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if cl == 'true' or rid:
        print('   id=[%s] text=[%s] desc=[%s] clickable=%s at %d,%d' % (rid, tx[:40], cd[:30], cl, (x1+x2)//2, (y1+y2)//2))
PYT
  # the app saves on the way out: pressing back brings up its own save prompt (2.4 behaviour)
  echo "-- pressing back to trigger the app's own save prompt"
  adb shell input keyevent 4 >/dev/null 2>&1
  sleep 4
  dump S${n}-prompt >/dev/null 2>&1
  echo "-- the prompt: [$(texts S${n}-prompt | cut -c1-700)]"
  shot S${n}-prompt
  echo "-- its clickable ids:"
  python3 - "$OUT/ui/S${n}-prompt.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    rid = re.search(r'\bresource-id="([^"]*)"', t); rid = rid.group(1) if rid else ''
    tx = re.search(r'\btext="([^"]*)"', t); tx = tx.group(1) if tx else ''
    cl = re.search(r'\bclickable="([^"]*)"', t); cl = cl.group(1) if cl else ''
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if cl == 'true' or rid:
        print('   id=[%s] text=[%s] clickable=%s at %d,%d' % (rid, tx[:45], cl, (x1+x2)//2, (y1+y2)//2))
PYT
  if tap_text S${n}-prompt '^حفظ$|حفظ التغييرات|حفظ المعتمر|^نعم$|^موافق$|^حفظ$|^احفظ$' >/dev/null 2>&1; then
    echo "-- save tapped on the prompt"
  else
    tap_id S${n}-prompt btnSave >/dev/null 2>&1 && echo "-- save tapped by id" || echo "-- FAIL: the prompt had no save control"
  fi
  sleep 5
  dump L${n}after >/dev/null 2>&1
  echo "-- after the save: [$(texts L${n}after | cut -c1-600)]"
  shot L${n}after
  echo "-- the foreground: [$(fg)]"
}
add_pilgrim 1 "AHMED%sDOC" "P9998887"
r "am start -n com.alnour.mutamers/.ui.PilgrimsActivity" >/dev/null 2>&1; sleep 4
dump Lfinal >/dev/null 2>&1
echo "-- the list at the end: [$(texts Lfinal | cut -c1-800)]"
shot Lfinal
for nm in "AHMED" "MONA" "SAMI"; do
  if texts Lfinal | grep -qaF "$nm"; then echo "   $nm: on the screen"; else echo "   $nm: NOT on the screen"; fi
done

say "3b: a document on the pilgrim - does it go into the backup?"
ci_fetch "test-doc.png" /tmp/ci/test-doc.png || { echo "-- FAIL: test-doc.png did not come down from ci/"; exit 1; }
echo "-- the test image: $(stat -c %s /tmp/ci/test-doc.png) bytes sha256=$(sha256sum /tmp/ci/test-doc.png | cut -d' ' -f1)"
adb push /tmp/ci/test-doc.png /sdcard/Download/test-doc.png 2>&1 | tail -1 | sed 's/^/   /'
r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Download/test-doc.png" >/dev/null 2>&1
echo "-- on the device: [$(r "ls -l /sdcard/Download/test-doc.png")]"
r "am start -n com.alnour.mutamers/.ui.PilgrimsActivity" >/dev/null 2>&1; sleep 4
dump D0 >/dev/null 2>&1
echo "-- the list: [$(texts D0 | cut -c1-500)]"
tap_text D0 'AHMED' >/dev/null 2>&1
sleep 5
dump D1 >/dev/null 2>&1
echo "-- the pilgrim screen: [$(texts D1 | cut -c1-900)]"
shot D1
for step in 1 2 3 4; do
  adb shell input swipe 540 1600 540 700 350 >/dev/null 2>&1
  sleep 2
  dump D1-$step >/dev/null 2>&1
  echo "-- scroll $step texts: [$(texts D1-$step | cut -c1-600)]"
  echo "-- scroll $step clickable ids:"
  python3 - "$OUT/ui/D1-$step.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    rid = re.search(r'\bresource-id="([^"]*)"', t); rid = rid.group(1) if rid else ''
    tx = re.search(r'\btext="([^"]*)"', t); tx = tx.group(1) if tx else ''
    cd = re.search(r'\bcontent-desc="([^"]*)"', t); cd = cd.group(1) if cd else ''
    cl = re.search(r'\bclickable="([^"]*)"', t); cl = cl.group(1) if cl else ''
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if cl == 'true' or rid:
        print('     id=[%s] text=[%s] desc=[%s] at %d,%d' % (rid, tx[:40], cd[:30], (x1+x2)//2, (y1+y2)//2))
PYT
done
say "3c: the attach - the whole logcat kept, and the app's own storage looked at"
echo "-- the app uid: [$(r "dumpsys package $PKG" | grep -m1 -a userId)]"
echo "-- dont-keep-activities now: [$(r 'settings get global always_finish_activities')]"
echo "-- shared_prefs/attach.xml before the pick:"
r "cat /data/data/$PKG/shared_prefs/attach.xml" 2>&1 | head -5 | sed 's/^/   /'
echo "-- the app's files before the pick:"
r "ls -lR /data/data/$PKG/files" | head -40 | sed 's/^/   /'
echo "-- databases before the pick: [$(r "ls -l /data/data/$PKG/databases" | tr '\n' ' ')]"
r "logcat -c" >/dev/null 2>&1
PASSPORT_UP=0
for k in 1 2 3 4 5 6; do
  dump A1 >/dev/null 2>&1
  echo "-- papers view $k: [$(texts A1 | cut -c1-500)]"
  if texts A1 | grep -qa 'صورة جواز السفر'; then PASSPORT_UP=1; break; fi
  # scroll UP the content (finger down) to get back to the first paper row
  adb shell input swipe 540 700 540 1300 400 >/dev/null 2>&1; sleep 2
done
if [ "$PASSPORT_UP" -eq 0 ]; then
  echo "-- still not up; two more swipes with a longer throw"
  for k in 7 8; do
    adb shell input swipe 540 600 540 1600 500 >/dev/null 2>&1; sleep 2
    dump A1 >/dev/null 2>&1
    echo "-- papers view $k: [$(texts A1 | cut -c1-500)]"
    if texts A1 | grep -qa 'صورة جواز السفر'; then PASSPORT_UP=1; break; fi
  done
fi
echo "-- is the passport row on screen: [$PASSPORT_UP]"
if [ "$PASSPORT_UP" -eq 1 ]; then
  tap_sub_after A1 'صورة جواز السفر' || echo "-- the passport sub-label was not tappable"
else
  echo "-- the passport row never came on screen; falling back to the first sub-label"
  tap_text A1 'ناقص - اضغط للإرفاق' >/dev/null 2>&1
fi
sleep 5
dump A3 >/dev/null 2>&1
echo "-- the chooser: [$(texts A3 | cut -c1-400)]"
shot A3
tap_text A3 'اختيار من المعرض أو الملفات' >/dev/null 2>&1 && echo "-- picked the gallery/files option"
sleep 7
dump A5 >/dev/null 2>&1
echo "-- the picker: [$(texts A5 | cut -c1-700)]"
shot A5
ROW=$(python3 - "$OUT/ui/A5.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'\btext="([^"]*)"', t)
    if not tx or 'test-doc' not in tx.group(1): continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    print((y1+y2)//2); raise SystemExit(0)
raise SystemExit(1)
PYT
)
echo "-- the image row at y=[$ROW]"
ATTACHED=0
if [ -n "$ROW" ]; then
  adb shell input tap 300 "$ROW" >/dev/null 2>&1
  sleep 2
  dump A5b >/dev/null 2>&1
  echo "-- 2s after the row tap: [$(texts A5b | cut -c1-500)]"
  sleep 12
  dump A6 >/dev/null 2>&1
  echo "-- 14s after the row tap: [$(texts A6 | cut -c1-800)]"
  shot A6
  r "logcat -d" > /tmp/ci/pick.log
  echo "-- the whole log since the tap: $(wc -l < /tmp/ci/pick.log) lines (pick.log)"
  echo "-- every line that names the app, any tag:"
  grep -a 'alnour' /tmp/ci/pick.log | tail -50 | cut -c1-240 | sed 's/^/   /'
  echo "-- a kill, a low-memory event or a crash:"
  grep -aiE 'Killing|Low on memory|lmkd|FATAL EXCEPTION|am_kill|Force finishing|ANR in|Process .* has died' /tmp/ci/pick.log | tail -30 | cut -c1-240 | sed 's/^/   /'
  echo "-- the activity machinery around the pick:"
  grep -aE 'ActivityTaskManager|ActivityManager|ActivityRecord|Start proc|Displayed' /tmp/ci/pick.log | tail -30 | cut -c1-240 | sed 's/^/   /'
  echo "-- a permission, a file or a uri:"
  grep -aiE 'SecurityException|Permission Denial|FileNotFound|EACCES|ENOENT|open failed|Failed to open|content://|FileProvider' /tmp/ci/pick.log | tail -25 | cut -c1-240 | sed 's/^/   /'
  echo "-- the app's files after the pick:"
  r "ls -lR /data/data/$PKG/files" | head -50 | sed 's/^/   /'
  echo "-- the docs tree after the pick, every id dir and every .new:"
  r "ls -laR /data/data/$PKG/files/docs" | head -60 | sed 's/^/   /'
  echo "-- every attach: line the app wrote, unfiltered:"
  grep -a 'attach' /tmp/ci/pick.log | cut -c1-240 | sed 's/^/   /'
  echo "-- the count of lines the app itself logged: [$(grep -acE 'I alnour|W alnour|E alnour' /tmp/ci/pick.log)]"
  echo "-- every file under the app that changed in the last 20 minutes:"
  r "find /data/data/$PKG -type f -mmin -20 -exec ls -l {} +" 2>&1 | head -40 | sed 's/^/   /'
  echo "-- the cache dir:"
  r "ls -laR /data/data/$PKG/cache" 2>&1 | head -30 | sed 's/^/   /' 
  echo "-- shared_prefs/attach.xml after the pick:"
  r "cat /data/data/$PKG/shared_prefs/attach.xml" 2>&1 | head -5 | sed 's/^/   /'
  echo "-- the whole data dir, one level:"
  r "ls -la /data/data/$PKG" 2>&1 | head -20 | sed 's/^/   /'
  echo "-- the encrypted store, if it is anywhere:"
  r "find /data/data/$PKG -name '*barcode*' -o -name '*.enc' -o -name '*.new' 2>/dev/null" | head -20 | sed 's/^/   /'

  echo "-- the databases after the pick: [$(r "ls -l /data/data/$PKG/databases" | tr '\n' ' ')]"
  echo "-- the activity stack now:"
  r "dumpsys activity activities" | grep -aiE 'ActivityRecord|mResumedActivity|topResumedActivity' | head -10 | cut -c1-200 | sed 's/^/   /'
  adb shell input swipe 540 1300 540 700 350 >/dev/null 2>&1; sleep 3
  dump A7 >/dev/null 2>&1
  echo "-- the papers section after the pick: [$(texts A7 | cut -c1-800)]"
  shot A7
  if texts A7 | grep -qa 'تم الإرفاق'; then echo "-- PASS: the screen says the file was attached"; ATTACHED=1; fi
  for k in 1 2 3; do
    adb shell input swipe 540 1600 540 600 350 >/dev/null 2>&1; sleep 2
    dump A7-$k >/dev/null 2>&1
    echo "-- scrolled $k: [$(texts A7-$k | cut -c1-500)]"
    if texts A7-$k | grep -qa 'تم الإرفاق'; then ATTACHED=1; fi
    if tap_text A7-$k '^حفظ$' >/dev/null 2>&1; then echo "-- the save button was tapped"; break; fi
  done
  sleep 5
  dump A8 >/dev/null 2>&1
  echo "-- after the save: [$(texts A8 | cut -c1-700)]"
  echo "-- the papers counter in the list: [$(texts A8 | tr '|' '\n' | grep -a 'الأوراق' | tr '\n' ' ')]"
  shot A8
  if texts A8 | tr '|' '\n' | grep -qa 'الأوراق١/٥'; then echo "-- PASS: the list counts one paper of five"; ATTACHED=1; fi
else
  echo "-- the image is not on the picker: [$(texts A5 | cut -c1-600)]"
fi
if [ "$ATTACHED" -ne 1 ]; then
  say "4: the attach did not land - nothing after this point would mean anything, so it stops here"
  echo "-- the papers section on the last dump: [$(texts A8 2>/dev/null | cut -c1-600)]"
  echo "-- crash entries: [$(r "logcat -d -b crash" | grep -ac "$PKG")]"
  echo "-- ANR lines: [$(r "logcat -d" | grep -ac 'ANR in com.alnour.mutamers')]"
  echo "-- done"
  exit 0
fi
say "4b: the attach landed - the file is in the app, going on with the export"
say "5: the five numbers before anything is removed"
r "am start -n com.alnour.mutamers/.ui.MainActivity" >/dev/null 2>&1; sleep 5
dump N1-home >/dev/null 2>&1
echo "-- the home screen: [$(texts N1-home | cut -c1-900)]"
shot N1-home
python3 - "$OUT/ui/N1-home.xml" > /tmp/five-before.txt <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
nodes = []
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'\btext="([^"]*)"', t)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not tx or not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    nodes.append((y1, (x1+x2)//2, tx.group(1)))
nodes.sort()
for y, cx, tx in nodes:
    print('%5d %4d %s' % (y, cx, tx))
PYT
cat /tmp/five-before.txt | sed 's/^/   /'

say "6: the encrypted backup, exported and pulled off the device"
PASSW="Test1234Test"
if ! scroll_find_id btnBackup; then echo "-- FAIL: btnBackup never came on screen"; fi
sleep 4
dump B1 >/dev/null 2>&1
echo "-- the backup screen: [$(texts B1 | cut -c1-600)]"
shot B1
if ! tap_text B1 'حفظ نسخة مشفرة|نسخة مشفرة' >/dev/null 2>&1; then echo "-- FAIL: no export control"; fi
sleep 5
dump B2 >/dev/null 2>&1
echo "-- the password dialog: [$(texts B2 | cut -c1-600)]"
shot B2
echo "-- its fields:"; nodes B2 | sed 's/^/   /'
fill_idx B2 0 "$PASSW"
sleep 2
dump B2b >/dev/null 2>&1
echo "-- after the first field: [$(texts B2b | cut -c1-400)]"; nodes B2b | sed 's/^/   /'
fill_idx B2b 1 "$PASSW"
sleep 2
dump B3 >/dev/null 2>&1
echo "-- after both fields: [$(texts B3 | cut -c1-400)]"; nodes B3 | sed 's/^/   /'
shot B3
if ! tap_text B3 '^تأكيد$|^تأكيد الكلمة$|^حفظ$|^إنشاء$' >/dev/null 2>&1; then echo "-- FAIL: no confirm control"; fi
sleep 8
dump B4 >/dev/null 2>&1
echo "-- after confirming: [$(texts B4 | cut -c1-700)]"
shot B4
dump B5 >/dev/null 2>&1
if texts B5 | grep -qaE 'SAVE|Save|حفظ|التنزيلات|Downloads|استخدام هذا المجلد'; then
  echo "-- a system dialog: [$(texts B5 | cut -c1-500)]"; shot B5-saf
  tap_text B5 '^SAVE$|^Save$|^حفظ$|^OK$|استخدام هذا المجلد' >/dev/null 2>&1
  sleep 8
  dump B6 >/dev/null 2>&1
  echo "-- after the system dialog: [$(texts B6 | cut -c1-500)]"
fi
sleep 3
dump B7 >/dev/null 2>&1
echo "-- where it ended up: [$(texts B7 | cut -c1-700)]"
shot B7
FOUND=$(r "find /sdcard /data/data/$PKG /data/media -name 'alnour-backup-*' -o -name '*.alnb' 2>/dev/null" | sort -u)
echo "-- files found: [$FOUND]"
EXPORT=""
for f in $FOUND; do
  DSZ=$(r "stat -c %s '$f'"); DSHA=$(r "sha256sum '$f'" | cut -d' ' -f1)
  echo "-- $f: device size=[$DSZ] sha256=[$DSHA]"
  echo "--   size: $DSZ bytes; against the $BASELINE-byte baseline for this build: $((DSZ - BASELINE)) bytes more"
  adb exec-out cat "$f" > /tmp/ci/export.alnb 2>/dev/null
  LSZ=$(stat -c %s /tmp/ci/export.alnb 2>/dev/null || echo 0); LSHA=$(sha256sum /tmp/ci/export.alnb 2>/dev/null | cut -d' ' -f1)
  echo "--   pulled: size=[$LSZ] sha256=[$LSHA]"
  if [ "$DSZ" = "$LSZ" ] && [ "$DSHA" = "$LSHA" ]; then
    echo "--   PASS: both sides match for $f"; EXPORT="$f"
  else
    echo "--   FAIL: the pull does not match the device copy of $f"
  fi
  echo "--   B64 export begin"; base64 -w 0 /tmp/ci/export.alnb | fold -w 200 | sed 's/^/B64 export /'; echo; echo "--   B64 export end"
done
if [ -z "$EXPORT" ]; then echo "-- FAIL: no export file was produced, stopping before the uninstall"; exit 1; fi
echo "-- the backup proof lines for the document:"
r "logcat -d" | grep -aE 'backup: doc |backup: verify|backup: start|backup: docs=' | tail -12 | cut -c1-260 | sed 's/^/   /' 

say "7: uninstall, and all four checks"
r "am force-stop $PKG" >/dev/null 2>&1
echo "-- pm uninstall: [$(r "pm uninstall $PKG")]"
sleep 3
echo "-- check 1 pm path:            [$(r "pm path $PKG" | tr -d '\r')]"
echo "-- check 2 /data/data:         [$(r "ls -d /data/data/$PKG" 2>&1 | tr -d '\r')]"
echo "-- check 3 /sdcard/Android/data: [$(r "ls -d /sdcard/Android/data/$PKG" 2>&1 | tr -d '\r')]"
echo "-- check 4 pm list packages:   [$(r "pm list packages | grep alnour" | tr -d '\r')]"
GONE=1
[ -n "$(r "pm path $PKG")" ] && GONE=0
[ -n "$(r "ls -d /data/data/$PKG" 2>/dev/null)" ] && GONE=0
[ -n "$(r "ls -d /sdcard/Android/data/$PKG" 2>/dev/null)" ] && GONE=0
[ -n "$(r "pm list packages | grep alnour")" ] && GONE=0
if [ "$GONE" -eq 1 ]; then echo "-- PASS: all four checks are clean"; else echo "-- NOTE: something survived the uninstall (see the four lines above)"; fi

say "8: a clean install of the same vc$VC"
adb install /tmp/ci/app.apk 2>&1 | tail -2 | sed 's/^/   /'
PKGINFO=$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')
echo "-- installed: [$PKGINFO]"
case "$PKGINFO" in *versionCode=$VC*) echo "-- PASS: vc$VC is on the wiped device";; *) echo "-- FAIL: [$PKGINFO]"; exit 1;; esac
BASE=$(r "pm path $PKG" | sed -n 's/^package://p' | head -1)
echo "-- base.apk sha256: [$(r "sha256sum '$BASE'")]"
r "pm grant $PKG android.permission.POST_NOTIFICATIONS" >/dev/null 2>&1
r "logcat -c" >/dev/null 2>&1
r "mkdir -p /sdcard/Download" >/dev/null 2>&1
adb push /tmp/ci/export.alnb "/sdcard/Download/$(basename "$EXPORT")" 2>&1 | tail -1 | sed 's/^/   /'
r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Download/$(basename "$EXPORT")" >/dev/null 2>&1
echo "-- the file on the device: [$(r "ls -l '/sdcard/Download/$(basename "$EXPORT")'")]"
launch 25
dump R0 >/dev/null 2>&1
echo "-- the first screen after the clean install: [$(texts R0 | cut -c1-500)]"
shot R0

say "9: import the file back"
r "am start -n com.alnour.mutamers/.ui.MainActivity" >/dev/null 2>&1; sleep 4
if ! scroll_find_id btnBackup; then echo "-- FAIL: btnBackup never came on screen"; fi
sleep 4
dump I1 >/dev/null 2>&1
echo "-- the backup screen: [$(texts I1 | cut -c1-600)]"
if ! tap_text I1 'استعادة من نسخة' >/dev/null 2>&1; then echo "-- FAIL: no restore control"; fi
sleep 6
dump I2 >/dev/null 2>&1
echo "-- the picker: [$(texts I2 | cut -c1-900)]"
shot I2
BASE_NAME=$(basename "$EXPORT")
echo "-- the file we are looking for: [$BASE_NAME]"
ROWY=$(python3 - "$OUT/ui/I2.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'\btext="([^"]*)"', t)
    if not tx or 'alnour-backup' not in tx.group(1): continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    print((y1+y2)//2); raise SystemExit(0)
raise SystemExit(1)
PYT
)
echo "-- the row sits at y=$ROWY"
if [ -n "$ROWY" ]; then
  adb shell input tap 300 "$ROWY" >/dev/null 2>&1
  sleep 5
  dump I2b >/dev/null 2>&1
  echo "-- after the row tap: [$(texts I2b | cut -c1-600)]"
fi
sleep 6
dump I3 >/dev/null 2>&1
echo "-- after picking the file: [$(texts I3 | cut -c1-700)]"
shot I3
echo "-- its fields:"; nodes I3 | sed 's/^/   /'
if [ "$(nodes I3 | grep -c '^EDIT')" -ge 1 ]; then
  fill_idx I3 0 "$PASSW"
  sleep 2
  dump I4 >/dev/null 2>&1
  tap_text I4 '^تأكيد$|^استعادة$|^موافق$|^متابعة$|^حفظ$' >/dev/null 2>&1
  sleep 6
  dump I5 >/dev/null 2>&1
  echo "-- after the password: [$(texts I5 | cut -c1-700)]"
  shot I5
  if texts I5 | grep -qa 'متأكد'; then
    tap_text I5 '^متأكد$|^نعم$|^استعادة$|^موافق$' >/dev/null 2>&1
    sleep 10
  fi
fi
dump I6 >/dev/null 2>&1
echo "-- where the restore ended: [$(texts I6 | cut -c1-800)]"
shot I6

say "10: the five numbers after the restore, side by side"
r "am start -n com.alnour.mutamers/.ui.MainActivity" >/dev/null 2>&1; sleep 5
dump N2-home >/dev/null 2>&1
echo "-- the home screen: [$(texts N2-home | cut -c1-900)]"
shot N2-home
python3 - "$OUT/ui/N2-home.xml" > /tmp/five-after.txt <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
nodes = []
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'\btext="([^"]*)"', t)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not tx or not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    nodes.append((y1, (x1+x2)//2, tx.group(1)))
nodes.sort()
for y, cx, tx in nodes:
    print('%5d %4d %s' % (y, cx, tx))
PYT
echo "-- BEFORE the uninstall:"; sed 's/^/   /' /tmp/five-before.txt
echo "-- AFTER the restore:";   sed 's/^/   /' /tmp/five-after.txt
echo "-- identical text: $(if diff -q /tmp/five-before.txt /tmp/five-after.txt >/dev/null; then echo YES; else echo NO; fi)"
r "am start -n com.alnour.mutamers/.ui.PilgrimsActivity" >/dev/null 2>&1; sleep 4
dump P9 >/dev/null 2>&1
echo "-- the pilgrims list after the restore: [$(texts P9 | cut -c1-900)]"
shot P9
for nm in "AHMED" "MONA" "SAMI"; do
  if texts P9 | grep -qaF "$nm"; then echo "   $nm: on the list"; else echo "   $nm: NOT on the list"; fi
done
echo "-- opening the first pilgrim"
sleep 3
dump P9b >/dev/null 2>&1
echo "-- the list before the tap: [$(texts P9b | cut -c1-500)]"
open_pilgrim 'AHMED DOC' || echo "-- the harness could not open the pilgrim"
dump P10 >/dev/null 2>&1
echo "-- the pilgrim file: [$(texts P10 | cut -c1-900)]"
shot P10
echo "-- the protection line anywhere on this screen: [$(texts P10 | tr '|' '\n' | grep -a 'مشفّر\|مشفرة\|SQLCipher\|مقروء' | tr '\n' '|')]"

say "10b: the document itself after the restore - is the image there, and does it open"
r "ls -laR /data/data/$PKG/files/docs" | head -30 | sed 's/^/   /'
PASS_UP=0
for k in 1 2 3 4 5 6; do
  dump P11 >/dev/null 2>&1
  echo "-- pilgrim view $k: [$(texts P11 | cut -c1-500)]"
  if texts P11 | grep -qa 'صورة جواز السفر'; then PASS_UP=1; break; fi
  adb shell input swipe 540 700 540 1300 400 >/dev/null 2>&1; sleep 2
done
echo "-- the passport row after the restore: [$PASS_UP]"
echo "-- the passport slot as the screen shows it now: [$(texts P11 | tr '|' '\n' | grep -aA1 'صورة جواز السفر' | tr '\n' '|')]"
shot P11
if texts P11 | grep -qa 'تم الإرفاق'; then
  echo "-- PASS: the restored pilgrim still says the file is attached"
  if tap_text P11 'تم الإرفاق - اضغط للعرض أو المشاركة' >/dev/null 2>&1; then
    echo "-- the attached row was tapped"
    sleep 6
    dump P12 >/dev/null 2>&1
    echo "-- what opened: [$(texts P12 | cut -c1-500)]"
    echo "-- the foreground: [$(fg)]"
    shot P12
    echo "-- is there an ImageView on the screen: [$(grep -ao 'class="[^"]*ImageView[^"]*"' "$OUT/ui/P12.xml" | head -3 | tr '\n' ' ')]"
    echo "-- FLAG_SECURE on any window of this app:"
    r "dumpsys window windows" | grep -aiE 'mSecure|isSecure|FLAG_SECURE|secure=' | head -12 | cut -c1-200 | sed 's/^/   /'
    echo "-- every file the app wrote in the last 3 minutes over 50k, with its sha256:"
    r "find /data/data/$PKG -mmin -3 -type f -size +50k -exec sha256sum {} +" 2>&1 | head -20 | sed 's/^/   /'
    echo "-- the original test-doc.png: 101372 bytes sha256=fb34915d9c94d5e173f607bd597bca35845c48ef2d373fc4bc588de25287ac80"
    echo "-- the docs dir after the restore:"
    r "ls -laR /data/data/$PKG/files/docs" | head -25 | sed 's/^/   /'

  else
    echo "-- the attached row did not take a tap"
  fi
else
  echo "-- FAIL: the restored pilgrim does not show the file as attached"
fi

say "11: the log"
echo "-- crash entries: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- the app's own backup/restore lines:"
r "logcat -d" | grep -aiE "alnour|SQLCipher|backup|restore|encrypt" | grep -av AccessibilityNodeInfoDumper | tail -15 | cut -c1-220 | sed 's/^/   /'
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
exit 0
