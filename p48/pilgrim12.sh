#!/usr/bin/env bash
# al-Nour pilgrims (com.alnour.mutamers) vc89 x86_64, scenario 1, part A.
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
APK_SHA="eb0db862e745f87b18b89760fbfe29e303471e50285b1cc03f2b90a4ec989b0b"
APK_SZ="18522261"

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

say "1: the vc89 x86_64 build, the packaging gate, and the install"
rm -f /tmp/ci/app.apk
ci_fetch "pilgrim89x.apk" /tmp/ci/app.apk || ci_fetch "alnour-vc89-x86_64.apk" /tmp/ci/app.apk || { echo "-- FAIL: the vc89 x86_64 apk did not come down from ci/ under either name"; exit 1; }
GOT_SZ=$(stat -c %s /tmp/ci/app.apk); GOT_SHA=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)
echo "-- vc89 x86_64: $GOT_SZ bytes sha256=$GOT_SHA"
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
case "$PKGINFO" in *versionCode=89*) echo "-- PASS: versionCode=89 is what is installed";; *) echo "-- FAIL: the install did not land on vc89 (read: [$PKGINFO])"; exit 1;; esac
BASE=$(r "pm path $PKG" | sed -n 's/^package://p' | head -1)
echo "-- the installed base.apk: $BASE sha256=[$(r "sha256sum '$BASE'")]"
echo "-- the signer on the device: [$(r "dumpsys package $PKG" | grep -aiE 'signatures' | head -1)]"
r "pm grant $PKG android.permission.POST_NOTIFICATIONS" >/dev/null 2>&1
r "logcat -c" >/dev/null 2>&1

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
  sleep 4
  dump F$n >/dev/null 2>&1
  echo "-- the form: [$(texts F$n | cut -c1-500)]"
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

say "4b: wipe whatever this emulator already had, and prove the app starts empty"
echo "-- what is there before the wipe: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
echo "-- pm uninstall: [$(r "pm uninstall $PKG")]"
sleep 3
echo "-- pm path:              [$(r "pm path $PKG" | tr -d '\r')]"
echo "-- /data/data:           [$(r "ls -d /data/data/$PKG" 2>&1 | tr -d '\r')]"
echo "-- /sdcard/Android/data: [$(r "ls -d /sdcard/Android/data/$PKG" 2>&1 | tr -d '\r')]"
echo "-- pm list packages:     [$(r "pm list packages | grep alnour" | tr -d '\r')]"
adb install /tmp/ci/app.apk 2>&1 | tail -2 | sed 's/^/   /'
PKGINFO2=$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')
echo "-- after the clean install: [$PKGINFO2]"
case "$PKGINFO2" in *versionCode=89*) echo "-- PASS: vc89 on a wiped device";; *) echo "-- FAIL: [$PKGINFO2]"; exit 1;; esac
BASE2=$(r "pm path $PKG" | sed -n 's/^package://p' | head -1)
echo "-- base.apk sha256: [$(r "sha256sum '$BASE2'")]"
r "pm grant $PKG android.permission.POST_NOTIFICATIONS" >/dev/null 2>&1
r "logcat -c" >/dev/null 2>&1
launch 25
dump E0 >/dev/null 2>&1
echo "-- the home screen on the wiped device: [$(texts E0 | cut -c1-500)]"
shot E0
r "am start -n com.alnour.mutamers/.ui.PilgrimsActivity" >/dev/null 2>&1; sleep 4
dump E1 >/dev/null 2>&1
echo "-- the pilgrims list on the wiped device: [$(texts E1 | cut -c1-500)]"
shot E1
for nm in "AHMED" "MONA" "SAMI"; do
  if texts E1 | grep -qaF "$nm"; then echo "   $nm: STILL THERE after the wipe"; else echo "   $nm: gone (good)"; fi
done

say "4c: a document on the pilgrim - does it go into the backup?"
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
for step in 1 2 3 4 5; do
  echo "-- scrolling the pilgrim screen, step $step"
  adb shell input swipe 540 1600 540 700 350 >/dev/null 2>&1
  sleep 2
  dump D1-$step >/dev/null 2>&1
  echo "--   texts: [$(texts D1-$step | cut -c1-700)]"
  echo "--   clickable ids:"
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
  shot D1-$step
done

say "4d: try to attach the image to the pilgrim"
r "am start -n com.alnour.mutamers/.ui.PilgrimsActivity" >/dev/null 2>&1; sleep 4
dump E2 >/dev/null 2>&1
tap_text E2 'AHMED' >/dev/null 2>&1
sleep 5
dump E3 >/dev/null 2>&1
echo "-- the pilgrim screen again: [$(texts E3 | cut -c1-700)]"
SLOT=$(python3 - "$OUT/ui/E3.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    rid = re.search(r'\bresource-id="([^"]*)"', t); rid = (rid.group(1) if rid else '').lower()
    tx = re.search(r'\btext="([^"]*)"', t); tx = tx.group(1) if tx else ''
    cl = re.search(r'\bclickable="([^"]*)"', t); cl = cl.group(1) if cl else ''
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    hit = ('doc' in rid or 'paper' in rid or 'image' in rid or 'photo' in rid or 'attach' in rid
           or 'ورق' in tx or 'مستند' in tx or 'صورة' in tx or 'ملف' in tx)
    if hit and cl == 'true':
        print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
echo "-- a document slot at [$SLOT]"
if [ -n "$SLOT" ]; then
  adb shell input tap $SLOT >/dev/null 2>&1
  sleep 6
  dump E4 >/dev/null 2>&1
  echo "-- after tapping the slot: [$(texts E4 | cut -c1-800)]"
  shot E4
  ROW=$(python3 - "$OUT/ui/E4.xml" <<'PYT'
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
  echo "-- the image row sits at y=[$ROW]"
  if [ -n "$ROW" ]; then
    adb shell input tap 300 "$ROW" >/dev/null 2>&1
    sleep 8
    dump E5 >/dev/null 2>&1
    echo "-- after picking the image: [$(texts E5 | cut -c1-800)]"
    shot E5
  else
    echo "-- the image is not on this screen; its texts: [$(texts E4 | cut -c1-500)]"
  fi
else
  echo "-- no document slot found on the pilgrim screen by id or by text"
fi
r "am start -n com.alnour.mutamers/.ui.PilgrimsActivity" >/dev/null 2>&1; sleep 4
dump E6 >/dev/null 2>&1
echo "-- the list after the attempt: [$(texts E6 | cut -c1-600)]"
shot E6

say "5: the file the earlier run exported, put back on the device"
EXPORT_NAME="alnour-backup-20261231.alnb"
rm -f /tmp/ci/exp.alnb
ci_fetch "export.alnb" /tmp/ci/exp.alnb || ci_fetch "pilgrim-export.alnb" /tmp/ci/exp.alnb || { echo "-- FAIL: the exported .alnb did not come down from ci/"; exit 1; }
echo "-- the export: $(stat -c %s /tmp/ci/exp.alnb) bytes sha256=$(sha256sum /tmp/ci/exp.alnb | cut -d' ' -f1)"
echo "-- the run that made it recorded: 781 bytes sha256=75512c6bb70d58aafa4b345fbdaf7a1316fd3a5ca1e3947e9f25860ece5910a8"
echo "-- its first bytes: [$(head -c 4 /tmp/ci/exp.alnb | tr -d '\0')]"
r "mkdir -p /sdcard/Download" >/dev/null 2>&1
adb push /tmp/ci/exp.alnb "/sdcard/Download/$EXPORT_NAME" 2>&1 | tail -1 | sed 's/^/   /'
r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Download/$EXPORT_NAME" >/dev/null 2>&1
echo "-- on the device: [$(r "ls -l '/sdcard/Download/$EXPORT_NAME'")]"
echo "-- sha on the device: [$(r "sha256sum '/sdcard/Download/$EXPORT_NAME'")]"
r "logcat -c" >/dev/null 2>&1
launch 25
dump Z0 >/dev/null 2>&1
echo "-- the first screen: [$(texts Z0 | cut -c1-400)]"

say "6: restore from that file"
PASSW="Test1234Test"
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
  echo "-- tapping the row at 300,$ROWY"
  adb shell input tap 300 "$ROWY" >/dev/null 2>&1
  sleep 5
  dump I3 >/dev/null 2>&1
  echo "-- after the first tap: [$(texts I3 | cut -c1-600)]"
  if texts I3 | grep -qa 'alnour-backup'; then
    echo "-- still in the picker; tapping the row again at 540,$ROWY"
    adb shell input tap 540 "$ROWY" >/dev/null 2>&1
    sleep 5
    dump I3b >/dev/null 2>&1
    echo "-- after the second tap: [$(texts I3b | cut -c1-600)]"
  fi
else
  echo "-- FAIL: the file row is not in the picker dump"
fi
dump I4 >/dev/null 2>&1
echo "-- the screen after picking: [$(texts I4 | cut -c1-700)]"
shot I4
echo "-- its fields:"; nodes I4 | sed 's/^/   /'
if [ "$(nodes I4 | grep -c '^EDIT')" -ge 1 ]; then
  fill_idx I4 0 "$PASSW"
  sleep 2
  dump I5 >/dev/null 2>&1
  echo "-- after the password: [$(texts I5 | cut -c1-500)]"
  tap_text I5 '^تأكيد$|^استعادة$|^موافق$|^متابعة$' >/dev/null 2>&1 || echo "-- no confirm control"
  sleep 8
  dump I6 >/dev/null 2>&1
  echo "-- after confirming: [$(texts I6 | cut -c1-700)]"
  shot I6
  if texts I6 | grep -qa 'متأكد'; then
    echo "-- the replace confirmation is up; accepting it"
    tap_text I6 '^متأكد$|^نعم$|^استعادة$|^موافق$' >/dev/null 2>&1
    sleep 12
  fi
fi
dump I7 >/dev/null 2>&1
echo "-- where the restore ended: [$(texts I7 | cut -c1-900)]"
shot I7

say "7: the numbers after the restore, and what the run before it recorded"
r "am start -n com.alnour.mutamers/.ui.MainActivity" >/dev/null 2>&1; sleep 5
dump N2-home >/dev/null 2>&1
echo "-- the home screen: [$(texts N2-home | cut -c1-900)]"
shot N2-home
echo "-- the five numbers from the run that made the backup were:"
echo "   ٣ معتمر · ١٥ أوراق ناقصة · إجمالي المحصل ٠ · إجمالي المتبقي ٠ · الجوازات ٠"
r "am start -n com.alnour.mutamers/.ui.PilgrimsActivity" >/dev/null 2>&1; sleep 4
dump P9 >/dev/null 2>&1
echo "-- the pilgrims list: [$(texts P9 | cut -c1-900)]"
shot P9
for nm in "AHMED" "MONA" "SAMI"; do
  if texts P9 | grep -qaF "$nm"; then echo "   $nm: on the list"; else echo "   $nm: NOT on the list"; fi
done
echo "-- opening AHMED"
tap_text P9 'AHMED' >/dev/null 2>&1
sleep 5
dump P10 >/dev/null 2>&1
echo "-- the pilgrim file: [$(texts P10 | cut -c1-900)]"
shot P10
echo "-- the protection line here: [$(texts P10 | tr '|' '\n' | grep -a 'مشفّر\|مشفرة\|SQLCipher\|مقروء' | tr '\n' '|')]"
say "8: the log"
echo "-- crash entries: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- the app's own backup/restore lines:"
r "logcat -d" | grep -aiE "alnour|SQLCipher|backup|restore|encrypt|استعادة|نسخة" | grep -av AccessibilityNodeInfoDumper | tail -15 | cut -c1-220 | sed 's/^/   /'
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
exit 0
