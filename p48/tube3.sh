#!/usr/bin/env bash
# vudzy Tube vc122 debug (x86_64): a fresh install and a tour of the three tabs, the download tab's
# search and site bar, the play tab's segments and log, the me tab's sections and language, and the
# browser's start page with add/remove of a site. logcat is watched the whole way.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.videosaver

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
dump() {
  local lab=$1 i
  for i in 1 2 3; do
    adb shell uiautomator dump /sdcard/d.xml >/dev/null 2>&1
    adb pull /sdcard/d.xml "$OUT/ui/$lab.xml" >/dev/null 2>&1
    if [ -s "$OUT/ui/$lab.xml" ] && grep -qa '<node' "$OUT/ui/$lab.xml"; then return 0; fi
    sleep 2
  done
  echo "-- dump $lab: FAILED"; return 1
}
texts() {
  [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  grep -ao 'text="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^text="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'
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
  [ -z "$xy" ] && { echo "-- no text matching /$pat/ on $lab"; return 1; }
  echo "-- tap text /$pat/ at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}
tap_edit() {
  local lab=$1 xml="$OUT/ui/$1.xml" xy
  [ -s "$xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    c = re.search(r'\bclass="([^"]*)"', t)
    if not c or 'EditText' not in c.group(1): continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no EditText on $lab"; return 1; }
  echo "-- tap the text field at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}
back() { echo "-- back"; adb shell input keyevent 4 >/dev/null 2>&1; sleep 3; }
alive() { r "pidof $PKG" | tr -d ' '; }
watch() {
  local lab=$1
  [ -z "$(alive)" ] && echo "-- the app is NOT running after $lab"
  if [ -s "$OUT/ui/$lab.xml" ] && texts "$lab" | grep -qa "isn't responding\|keeps stopping"; then
    echo "-- a system dialog about the app is up on $lab: [$(texts "$lab" | cut -c1-160)]"
  fi
}
clear_anr() {
  dump _anr >/dev/null 2>&1
  if texts _anr | grep -qa "isn't responding"; then
    echo "-- an ANR dialog is on screen: [$(texts _anr | cut -c1-140)]"
    tap_text _anr 'Wait' || tap_text _anr 'انتظار' || echo '-- no Wait button'
    sleep 5
  fi
}
launch() {
  r "am force-stop $PKG" >/dev/null 2>&1; sleep 2
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep ${1:-20}
  clear_anr
}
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

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 3
echo "-- resolution: [$(r wm size | tail -1)]"

say "1: the build"
for p in 00 01 02; do
  ci_fetch "tube122d.part$p" "/tmp/ci/tube122.part$p" || { echo "-- FAIL: part $p did not come down"; exit 1; }
done
cat /tmp/ci/tube122.part00 /tmp/ci/tube122.part01 /tmp/ci/tube122.part02 > /tmp/ci/tube.apk
echo "-- assembled: $(stat -c %s /tmp/ci/tube.apk) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/tube.apk | cut -d' ' -f1)"

say "2: a fresh install and the first screen"
r "logcat -c" >/dev/null 2>&1
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r /tmp/ci/tube.apk 2>&1 | tail -3
echo "-- installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
launch 25
dump T1-first >/dev/null 2>&1
echo "-- the first screen: [$(texts T1-first | cut -c1-600)]"
shot T1-first
watch T1-first

say "3: the three tabs, each one and back"
for t in "التحميل|Downloads|Download" "التشغيل|Play|Playing" "أنا|Me|Profile"; do
  tap_text T1-first "$t" >/dev/null 2>&1 || tap_text T2-tab "$t" >/dev/null 2>&1 || echo "-- no tab /$t/"
  sleep 6
  dump T2-tab >/dev/null 2>&1
  echo "-- tab /$t/: [$(texts T2-tab | cut -c1-500)]"
  shot "T2-$(echo "$t" | cut -d'|' -f1)"
  watch T2-tab
  back
  dump T3-back >/dev/null 2>&1
  echo "-- after back from /$t/: [$(texts T3-back | cut -c1-250)]"
done

say "4: the download tab: search, the eight sites, the three tabs"
tap_text T3-back "التحميل|Downloads|Download" >/dev/null 2>&1 || tap_text T1-first "التحميل|Downloads|Download" >/dev/null 2>&1
sleep 6
dump T4-download >/dev/null 2>&1
echo "-- the download tab: [$(texts T4-download | cut -c1-700)]"
shot T4-download
watch T4-download
tap_edit T4-download >/dev/null 2>&1 && { adb shell input text 'naruto' >/dev/null 2>&1; sleep 6; }
dump T5-search >/dev/null 2>&1
echo "-- after searching naruto: [$(texts T5-search | cut -c1-500)]"
shot T5-search
watch T5-search
back
sleep 3
dump T6-after-search >/dev/null 2>&1
echo "-- after back from the search: [$(texts T6-after-search | cut -c1-350)]"
for t in "رائج|Trending" "المواقع|Sites" "اشتراكاتي|My subscriptions|اشتراكاتى"; do
  tap_text T6-after-search "$t" >/dev/null 2>&1 || tap_text T4-download "$t" >/dev/null 2>&1 || echo "-- no tab /$t/"
  sleep 5
  dump T7-dl-tab >/dev/null 2>&1
  echo "-- download tab /$t/: [$(texts T7-dl-tab | cut -c1-450)]"
  shot "T7-$(echo "$t" | cut -d'|' -f1)"
  watch T7-dl-tab
done

say "5: the play tab: the segments and the download log"
tap_text T7-dl-tab "التشغيل|Play" >/dev/null 2>&1 || tap_text T3-back "التشغيل|Play" >/dev/null 2>&1
sleep 6
dump T8-play >/dev/null 2>&1
echo "-- the play tab: [$(texts T8-play | cut -c1-600)]"
shot T8-play
for t in "الكل|All" "جاري|In progress|Ongoing" "منتهي|Finished|Completed"; do
  tap_text T8-play "$t" >/dev/null 2>&1 || tap_text T9-seg "$t" >/dev/null 2>&1 || echo "-- no segment /$t/"
  sleep 5
  dump T9-seg >/dev/null 2>&1
  echo "-- segment /$t/: [$(texts T9-seg | cut -c1-400)]"
  shot "T9-$(echo "$t" | cut -d'|' -f1)"
  watch T9-seg
done
tap_text T9-seg "سجل التحميل|Download log|السجل|History" >/dev/null 2>&1 || echo '-- no download log entry'
sleep 6
dump T10-log >/dev/null 2>&1
echo "-- the download log: [$(texts T10-log | cut -c1-500)]"
shot T10-log
watch T10-log
back
sleep 3

say "6: the me tab: the four sections, the language, the update screen"
tap_text T10-log "أنا|Me|Profile" >/dev/null 2>&1 || tap_text T3-back "أنا|Me|Profile" >/dev/null 2>&1
sleep 6
dump T11-me >/dev/null 2>&1
echo "-- the me tab: [$(texts T11-me | cut -c1-700)]"
shot T11-me
watch T11-me
for n in 1 2; do
  tap_text T11-me "اللغة|Language|عربي|English" >/dev/null 2>&1 || echo '-- no language control'
  sleep 5
  dump "T12-lang$n" >/dev/null 2>&1
  echo "-- language $n: [$(texts "T12-lang$n" | cut -c1-400)]"
  shot "T12-lang$n"
  watch "T12-lang$n"
done
tap_text T12-lang2 "تحديث|Update|التحديثات" >/dev/null 2>&1 || tap_text T11-me "تحديث|Update|التحديثات" >/dev/null 2>&1 || echo '-- no update entry'
sleep 7
dump T13-update >/dev/null 2>&1
echo "-- the update screen: [$(texts T13-update | cut -c1-500)]"
shot T13-update
watch T13-update
back
sleep 3

say "7: the browser: the start page, add a site, remove it"
tap_text T13-update "المتصفح|Browser" >/dev/null 2>&1 || tap_text T11-me "المتصفح|Browser" >/dev/null 2>&1 || tap_text T3-back "المتصفح|Browser" >/dev/null 2>&1 || echo '-- no browser entry'
sleep 7
dump T14-browser >/dev/null 2>&1
echo "-- the browser start page: [$(texts T14-browser | cut -c1-700)]"
shot T14-browser
watch T14-browser
tap_text T14-browser "إضافة|Add|\\+" >/dev/null 2>&1 || echo '-- no add control'
sleep 5
dump T15-add >/dev/null 2>&1
echo "-- the add sheet: [$(texts T15-add | cut -c1-400)]"
shot T15-add
tap_edit T15-add >/dev/null 2>&1 && { adb shell input text 'example.com' >/dev/null 2>&1; sleep 3; }
tap_text T15-add "حفظ|Save|إضافة|Add|موافق|OK" >/dev/null 2>&1 || echo '-- no save button on the add sheet'
sleep 5
dump T16-added >/dev/null 2>&1
echo "-- after adding example.com: [$(texts T16-added | cut -c1-600)]"
shot T16-added
watch T16-added
tap_text T16-added "example.com" >/dev/null 2>&1 && { sleep 3; }
r "input longpress 1 1" >/dev/null 2>&1
tap_text T16-added "حذف|Remove|Delete" >/dev/null 2>&1 || echo '-- no remove control for the site'
sleep 5
dump T17-removed >/dev/null 2>&1
echo "-- after removing it: [$(texts T17-removed | cut -c1-500)]"
shot T17-removed
watch T17-removed
back
sleep 3
dump T18-after-browser >/dev/null 2>&1
echo "-- after back from the browser: [$(texts T18-after-browser | cut -c1-300)]"

say "8: what the log says"
echo "-- the app is running: [$(alive)]"
echo "-- crash buffer entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- FATAL EXCEPTION lines: [$(r "logcat -d -b crash" | grep -ac 'FATAL EXCEPTION')]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- the crash buffer in full:"
r "logcat -d -b crash" | tail -60 | sed 's/^/   /'
echo "-- exceptions and errors this package logged:"
r "logcat -d" | grep -a "$PKG" | grep -aiE 'exception|fatal|error|crash' | tail -30 | sed 's/^/   /'

say "9: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
