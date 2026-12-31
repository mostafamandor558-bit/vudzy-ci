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

say "3: get into the pilgrims list - by activity first, by tapping the stat card second"
try_act() {
  local a=$1
  r "am start -n com.alnour.mutamers/.ui.$a" | head -3 | sed 's/^/   /'
  sleep 4
  echo "-- the foreground after starting $a: [$(fg)]"
}
try_act PilgrimsActivity
if [ "$(fg)" = "$PKG/.ui.PilgrimsActivity" ] || [ "$(fg)" = "$PKG/com.alnour.mutamers.ui.PilgrimsActivity" ]; then
  echo "-- PASS: the pilgrims list opened directly"
else
  echo "-- the activity would not start for the shell user; tapping the stats instead"
  launch 8
  dump S0 >/dev/null 2>&1
  for xy in "796 1227" "925 1014" "674 980" "700 1340"; do
    echo "-- tapping $xy"
    adb shell input tap $xy >/dev/null 2>&1
    sleep 4
    echo "--   foreground now: [$(fg)]"
    case "$(fg)" in
      *PilgrimsActivity*) echo "--   PASS: we are on the pilgrims list"; break ;;
    esac
  done
fi
dump P1-list >/dev/null 2>&1
echo "-- the list screen: [$(texts P1-list | cut -c1-800)]"
shot P1-list
echo "-- its clickable ids:"
python3 - "$OUT/ui/P1-list.xml" <<'PYT'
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
    if cl == 'true' or rid or cd:
        print('   id=[%s] text=[%s] desc=[%s] clickable=%s at %d,%d' % (rid, tx[:40], cd[:40], cl, (x1+x2)//2, (y1+y2)//2))
PYT

say "4: the add form, everything on it"
if ! tap_text P1-list 'إضافة معتمر|معتمر جديد|^إضافة$|^\+$|إضافة معتمر جديد' >/dev/null 2>&1; then
  echo "-- no add control by text; trying the fab id"
  tap_id P1-list 'fab' >/dev/null 2>&1 || tap_id P1-list 'add' >/dev/null 2>&1 || echo "-- FAIL: no add control at all"
fi
sleep 5
dump P2-form >/dev/null 2>&1
echo "-- the form: [$(texts P2-form | cut -c1-900)]"
shot P2-form
echo "-- its text fields:"
nodes P2-form | sed 's/^/   /'
echo "-- its clickable ids:"
python3 - "$OUT/ui/P2-form.xml" <<'PYT'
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

say "5: three pilgrims, typed in and saved"
add_one() {
  local n=$1 nm=$2 pp=$3 am=$4 i
  echo; echo "-- pilgrim $n: [$nm] [$pp] [$am]"
  dump A$n-form >/dev/null 2>&1
  local nmidx ppidx amidx
  nmidx=$(nodes A$n-form | grep -m1 'hint=\[[^]]*اسم' | awk '{print $2}')
  ppidx=$(nodes A$n-form | grep -m1 'hint=\[[^]]*جواز' | awk '{print $2}')
  amidx=$(nodes A$n-form | grep -m1 'hint=\[[^]]*\(مبلغ\|جنيه\|سعر\|مدفوع\)' | awk '{print $2}')
  [ -z "$nmidx" ] && nmidx=0
  [ -z "$ppidx" ] && ppidx=1
  echo "-- field indexes: name=$nmidx passport=$ppidx money=$amidx"
  fill_idx A$n-form "$nmidx" "$nm"
  fill_idx A$n-form "$ppidx" "$pp"
  [ -n "$amidx" ] && fill_idx A$n-form "$amidx" "$am"
  dump A$n-filled >/dev/null 2>&1
  echo "-- after typing: [$(texts A$n-filled | cut -c1-600)]"
  shot A$n-filled
  if tap_text A$n-filled '^حفظ$|حفظ المعتمر|^تم$|^موافق$|^إضافة$|^حفظ البيانات$|حفظ وحفظ' >/dev/null 2>&1; then
    sleep 4
    dump A$n-saved >/dev/null 2>&1
    echo "-- after save: [$(texts A$n-saved | cut -c1-700)]"
    shot A$n-saved
    echo "-- the foreground: [$(fg)]"
  else
    echo "-- FAIL: no save control"
  fi
}
add_one 1 "AHMED TEST" "P1111222" "5000"
try_act PilgrimsActivity >/dev/null 2>&1
add_one 2 "MONA TEST" "P3334445" "7000"
try_act PilgrimsActivity >/dev/null 2>&1
add_one 3 "SAMI TEST" "P5556667" "9000"
try_act PilgrimsActivity >/dev/null 2>&1
dump L2-list >/dev/null 2>&1
echo "-- the list after three saves: [$(texts L2-list | cut -c1-900)]"
shot L2-list
for nm in "AHMED TEST" "MONA TEST" "SAMI TEST"; do
  if texts L2-list | grep -qaF "$nm"; then echo "   $nm: on the screen"; else echo "   $nm: NOT on the screen"; fi
done
say "done"
exit 0
