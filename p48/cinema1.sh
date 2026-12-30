#!/usr/bin/env bash
# A full interactive tour of vudzy-cinema 1.0.0 on the emulator, watching logcat for crashes and ANRs.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.cinema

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
tap_xy() { echo "-- tap $1 $2"; adb shell input tap "$1" "$2" >/dev/null 2>&1; }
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
  echo "-- tap the search field at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}
back() { echo "-- back"; adb shell input keyevent 4 >/dev/null 2>&1; sleep 3; }
alive() { r "pidof $PKG" | tr -d ' '; }
crash_watch() {
  local lab=$1 p
  p=$(alive)
  if [ -z "$p" ]; then echo "-- the app is NOT running after $lab"; fi
  if texts "$lab" 2>/dev/null | grep -qa "isn't responding\|keeps stopping\|تم إيقاف"; then
    echo "-- a system dialog about the app is up on $lab: [$(texts "$lab" | cut -c1-140)]"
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
ci_fetch vudzy-cinema-1.0.0-f36d3d11.apk /tmp/ci/cinema-unsigned.apk || { echo '-- FAIL: the cinema apk did not come down'; exit 1; }
echo "-- the apk as it came: sha256=$(sha256sum /tmp/ci/cinema-unsigned.apk | cut -d' ' -f1)"
SDK="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
ZA=$(ls -1 "$SDK"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
BT=$(ls -1 "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
KS=/tmp/ci/rig.keystore
keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias rig \
  -dname "CN=Instinct Rig,O=Instinct,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
  || { echo '-- FAIL: the rig key could not be made'; exit 1; }
"$ZA" -p 4 -f /tmp/ci/cinema-unsigned.apk /tmp/ci/cinema-aligned.apk >/dev/null 2>&1
"$BT" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android \
  --out /tmp/ci/cinema-signed.apk /tmp/ci/cinema-aligned.apk >/dev/null 2>&1 \
  || { echo '-- FAIL: the apk could not be signed'; exit 1; }
echo "-- signed for the rig: sha256=$(sha256sum /tmp/ci/cinema-signed.apk | cut -d' ' -f1)"
"$BT" verify --print-certs /tmp/ci/cinema-signed.apk 2>/dev/null | grep -ai 'SHA-256' | head -2

say "2: install and open"
r "logcat -c" >/dev/null 2>&1
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r /tmp/ci/cinema-signed.apk 2>&1 | tail -3
echo "-- installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
launch 25
dump C1-home >/dev/null 2>&1
echo "-- the first screen: [$(texts C1-home | cut -c1-600)]"
shot C1-home
crash_watch C1-home

say "2: the four tabs, each one and back"
for t in "الرئيسية|Home|الرئيسيه" "بحث|Search" "My List|قائمتي|قائمتى|قائمتي" "الإعدادات|Settings"; do
  tap_text C1-home "$t" >/dev/null 2>&1 || tap_text C2-home "$t" >/dev/null 2>&1
  sleep 6
  dump C2-home >/dev/null 2>&1
  echo "-- tab /$t/: [$(texts C2-home | cut -c1-400)]"
  shot "C2-tab-$(echo "$t" | cut -d'|' -f1)"
  crash_watch C2-home
  back
  dump C3-home >/dev/null 2>&1
  echo "-- after back: [$(texts C3-home | cut -c1-250)]"
done

say "3: search"
tap_text C3-home "بحث|Search" >/dev/null 2>&1 || tap_text C1-home "بحث|Search" >/dev/null 2>&1
sleep 5
dump C4-search >/dev/null 2>&1
echo "-- the search screen: [$(texts C4-search | cut -c1-400)]"
shot C4-search
i=0
for q in 'The%sMatrix' 'batman' 'naruto' 'toy%sstory' '%%%' '!!!' '٠١٢٣' 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'; do
  i=$((i+1))
  tap_edit C4-search >/dev/null 2>&1
  adb shell input text "$q" >/dev/null 2>&1
  sleep 5
  dump "C5-q$i" >/dev/null 2>&1
  echo "-- query $q: [$(texts "C5-q$i" | cut -c1-350)]"
  shot "C5-q$i"
  crash_watch "C5-q$i"
  back
  sleep 2
  dump C4-search >/dev/null 2>&1
done

say "4: open a title, look at the seasons, open the ratings, come back"
tap_text C4-search "بحث|Search" >/dev/null 2>&1
sleep 3
dump C6-search >/dev/null 2>&1
tap_edit C6-search >/dev/null 2>&1
adb shell input text 'naruto' >/dev/null 2>&1
sleep 6
dump C6-results >/dev/null 2>&1
echo "-- the results: [$(texts C6-results | cut -c1-500)]"
shot C6-results
tap_text C6-results 'Naruto|ناروتو' >/dev/null 2>&1 || echo '-- no title matched Naruto'
sleep 7
dump C7-detail >/dev/null 2>&1
echo "-- the detail screen: [$(texts C7-detail | cut -c1-600)]"
shot C7-detail
crash_watch C7-detail
r "input swipe 540 1600 540 500" >/dev/null 2>&1; sleep 3
r "input swipe 540 1600 540 500" >/dev/null 2>&1; sleep 3
dump C8-detail-scrolled >/dev/null 2>&1
echo "-- the detail scrolled: [$(texts C8-detail-scrolled | cut -c1-600)]"
shot C8-detail-scrolled
tap_text C8-detail-scrolled 'تقييم|Rating|التقييمات' >/dev/null 2>&1 || echo '-- no ratings button'
sleep 6
dump C9-ratings >/dev/null 2>&1
echo "-- the ratings: [$(texts C9-ratings | cut -c1-400)]"
shot C9-ratings
crash_watch C9-ratings
back
dump C10-back >/dev/null 2>&1
echo "-- after back from the ratings: [$(texts C10-back | cut -c1-300)]"

say "5: the save sheet"
tap_text C10-back 'حفظ|Save|إضافة|Add' >/dev/null 2>&1 || echo '-- no save button'
sleep 5
dump C11-sheet >/dev/null 2>&1
echo "-- the save sheet: [$(texts C11-sheet | cut -c1-500)]"
shot C11-sheet
crash_watch C11-sheet
tap_text C11-sheet 'Cancel|إلغاء' >/dev/null 2>&1 || echo '-- no cancel'
sleep 3
tap_text C10-back 'حفظ|Save|إضافة|Add' >/dev/null 2>&1
sleep 5
dump C12-sheet2 >/dev/null 2>&1
echo "-- the sheet again: [$(texts C12-sheet2 | cut -c1-500)]"
tap_text C12-sheet2 'Remove|إزالة|حذف' >/dev/null 2>&1 || echo '-- no remove'
sleep 4
dump C13-sheet3 >/dev/null 2>&1
echo "-- after remove: [$(texts C13-sheet3 | cut -c1-400)]"
shot C13-sheet3
back

say "6: My List"
back
dump C14-home >/dev/null 2>&1
tap_text C14-home 'My List|قائمتي|قائمتى' >/dev/null 2>&1 || echo '-- no My List tab'
sleep 6
dump C15-mylist >/dev/null 2>&1
echo "-- My List: [$(texts C15-mylist | cut -c1-500)]"
shot C15-mylist
crash_watch C15-mylist
back
sleep 2
tap_text C14-home 'My List|قائمتي|قائمتى' >/dev/null 2>&1
sleep 5
dump C16-mylist2 >/dev/null 2>&1
echo "-- My List again: [$(texts C16-mylist2 | cut -c1-400)]"

say "7: settings: import without a URL, and the language four times"
tap_text C16-mylist2 'الإعدادات|Settings' >/dev/null 2>&1 || tap_text C14-home 'الإعدادات|Settings' >/dev/null 2>&1
sleep 5
dump C17-settings >/dev/null 2>&1
echo "-- the settings: [$(texts C17-settings | cut -c1-600)]"
shot C17-settings
tap_text C17-settings 'استيراد|Import' >/dev/null 2>&1 || echo '-- no import button'
sleep 6
dump C18-import >/dev/null 2>&1
echo "-- import without a url: [$(texts C18-import | cut -c1-500)]"
shot C18-import
crash_watch C18-import
back
sleep 3
dump C19-settings2 >/dev/null 2>&1
for n in 1 2 3 4; do
  tap_text C19-settings2 'اللغة|Language|عربي|English' >/dev/null 2>&1 || tap_text C17-settings 'اللغة|Language|عربي|English' >/dev/null 2>&1 || echo '-- no language control'
  sleep 4
  dump "C20-lang$n" >/dev/null 2>&1
  echo "-- language $n: [$(texts "C20-lang$n" | cut -c1-300)]"
  shot "C20-lang$n"
  crash_watch "C20-lang$n"
done

say "8: offline: every screen with the network off"
r "svc wifi disable" >/dev/null 2>&1
r "svc data disable" >/dev/null 2>&1
r "settings put global airplane_mode_on 1" >/dev/null 2>&1
r "am broadcast -a android.intent.action.AIRPLANE_MODE --ez state true" >/dev/null 2>&1
sleep 4
for t in "الرئيسية|Home" "بحث|Search" "My List|قائمتي|قائمتى" "الإعدادات|Settings"; do
  dump C21-off >/dev/null 2>&1
  tap_text C21-off "$t" >/dev/null 2>&1 || tap_text C20-lang4 "$t" >/dev/null 2>&1 || echo "-- offline: no tab /$t/"
  sleep 6
  dump C22-off >/dev/null 2>&1
  echo "-- offline /$t/: [$(texts C22-off | cut -c1-350)]"
  shot "C22-off-$(echo "$t" | cut -d'|' -f1)"
  crash_watch C22-off
done
r "settings put global airplane_mode_on 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
r "svc data enable" >/dev/null 2>&1
sleep 5
echo "-- the network is back: [$(r "dumpsys connectivity" | grep -am1 'Active default network')]"

say "9: rotation on every tab"
for rot in 1 0; do
  r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
  r "settings put system user_rotation $rot" >/dev/null 2>&1
  sleep 4
  for t in "الرئيسية|Home" "بحث|Search" "My List|قائمتي|قائمتى" "الإعدادات|Settings"; do
    dump C23-rot >/dev/null 2>&1
    tap_text C23-rot "$t" >/dev/null 2>&1 || echo "-- rotation $rot: no tab /$t/"
    sleep 4
    dump C24-rot >/dev/null 2>&1
    echo "-- rotation $rot /$t/: [$(texts C24-rot | cut -c1-250)]"
    shot "C24-rot$rot-$(echo "$t" | cut -d'|' -f1)"
    crash_watch C24-rot
  done
done
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 3

say "10: thirty fast taps on the tabs, then background, then a cold start"
for n in $(seq 1 30); do
  adb shell input tap 540 1800 >/dev/null 2>&1
  adb shell input tap 810 1800 >/dev/null 2>&1
done
sleep 6
dump C25-storm >/dev/null 2>&1
echo "-- after the storm: [$(texts C25-storm | cut -c1-300)]"
shot C25-storm
crash_watch C25-storm
r "input keyevent KEYCODE_HOME" >/dev/null 2>&1; sleep 4
dump C26-bg >/dev/null 2>&1
echo "-- in the background: [$(texts C26-bg | cut -c1-150)]"
launch 20
dump C27-reopen >/dev/null 2>&1
echo "-- reopened: [$(texts C27-reopen | cut -c1-300)]"
shot C27-reopen
crash_watch C27-reopen
launch 25
dump C28-cold >/dev/null 2>&1
echo "-- cold start: [$(texts C28-cold | cut -c1-300)]"
shot C28-cold
crash_watch C28-cold

say "11: what the log says"
echo "-- the app is running: [$(alive)]"
echo "-- crash buffer entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- FATAL EXCEPTION lines: [$(r "logcat -d -b crash" | grep -ac 'FATAL EXCEPTION')]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- the crash buffer in full:"
r "logcat -d -b crash" | tail -60 | sed 's/^/   /'
echo "-- exceptions and errors this package logged:"
r "logcat -d" | grep -a "$PKG" | grep -aiE 'exception|fatal|error|crash' | tail -30 | sed 's/^/   /'
echo "-- every fatal line: [$(r "logcat -d" | grep -a 'FATAL EXCEPTION' | head -3 | tr '\n' ' ')]"

say "12: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
