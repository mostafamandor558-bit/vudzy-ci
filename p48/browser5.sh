#!/usr/bin/env bash
# vudzy-cinema 1.0.0 (build 5c6045bf), third pass. The bottom bar carries a content-desc on every icon,
# so each tab is tapped by its own name. The app is brought back whenever the foreground is not the app:
# a BACK at the root closes the activity while the process stays alive, so pidof is not the test.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.cinema
TABY=1806
TX_HOME=134
TX_SEARCH=403
TX_LIST=669
TX_SET=940
FIELD_Y=270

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
  { grep -ao 'text="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^text="//; s/"$//'
    grep -ao 'content-desc="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^content-desc="//; s/"$//'; } \
    | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'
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
    for attr in ('text', 'content-desc'):
        tx = re.search(r'\b%s="([^"]*)"' % attr, t)
        if not tx or not tx.group(1) or not re.search(pat, tx.group(1)): continue
        b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
        if not b: continue
        x1, y1, x2, y2 = (int(v) for v in b.groups())
        print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no node matching /$pat/ on $lab"; return 1; }
  echo "-- tap /$pat/ at $xy"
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
back() {
  echo "-- back"
  adb shell input keyevent 4 >/dev/null 2>&1
  sleep 3
  echo "-- the foreground after back: [$(fg)]"
}
alive() { r "pidof $PKG" | tr -d ' '; }
fg() { r "dumpsys activity activities" | grep -m1 'mResumedActivity' | sed 's/.*u0 //; s/ .*//'; }
dismiss() {
  dump _dlg >/dev/null 2>&1
  if texts _dlg | grep -qaE "keeps stopping|isn't responding|Not responding"; then
    echo "-- a system dialog is in the way: [$(texts _dlg | cut -c1-120)]"
    tap_text _dlg 'Close app|إغلاق|OK' >/dev/null 2>&1 || adb shell input keyevent 4 >/dev/null 2>&1
    sleep 3
  fi
}
watch() {
  local lab=$1
  [ -z "$(alive)" ] && echo "-- the app is NOT running after $lab"
  if [ -s "$OUT/ui/$lab.xml" ] && texts "$lab" | grep -qa "isn't responding\|keeps stopping"; then
    echo "-- a system dialog is up on $lab: [$(texts "$lab" | cut -c1-160)]"
  fi
}
launch() {
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep ${1:-18}
}
ensure() {
  local f
  f=$(fg)
  case "$f" in
    "$PKG"/*) : ;;
    *) echo "-- the foreground was [$f], not the app; opening it again"
       dismiss
       launch 18 ;;
  esac
}
tap_tab() { # $1 = name, $2 = regex for the bottom bar, $3 = fallback x
  local lab="TAB-$1" xy
  dump "$lab" >/dev/null 2>&1
  xy=$(python3 - "$OUT/ui/$lab.xml" "$2" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
pat = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 < 1650: continue
    for attr in ('content-desc', 'text'):
        v = re.search(r'\b%s="([^"]*)"' % attr, t)
        if v and v.group(1) and re.search(pat, v.group(1)):
            print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  if [ -n "$xy" ]; then
    echo "-- tab $1 tapped at $xy by its own name"
    adb shell input tap $xy >/dev/null 2>&1
  else
    echo "-- tab $1: no content-desc in the bottom bar; tapping x=$3 y=$TABY"
    adb shell input tap "$3" "$TABY" >/dev/null 2>&1
  fi
  sleep 5
}
bar() { # what the bottom bar calls itself
  dump BAR >/dev/null 2>&1
  echo "-- the bottom bar's own words: [$(grep -ao 'content-desc="[^"]*"' "$OUT/ui/BAR.xml" 2>/dev/null | sed 's/^content-desc="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|')]"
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


#!/usr/bin/env bash
# vudzy browser 1.0.62 (vc63). Five things: it installs and runs, the palette, the digits in both
# languages, touch targets under 48dp, and what a tab shows with the network off.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.browser
DENSITY=420

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density $DENSITY" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 3

say "1: the build"
# 77,010,839 bytes: five parts, joined and checked here so a short part cannot pass as the build
rm -f /tmp/ci/app.apk
for p in 00 01 02 03 04; do
  ci_fetch "brw63.part$p" "/tmp/ci/b.part$p" || { echo "-- FAIL: brw63.part$p did not come down"; exit 1; }
done
cat /tmp/ci/b.part00 /tmp/ci/b.part01 /tmp/ci/b.part02 /tmp/ci/b.part03 /tmp/ci/b.part04 > /tmp/ci/app.apk
echo "-- joined: $(stat -c %s /tmp/ci/app.apk) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)" != "7383031bfdfddee924bcd8c5de6020a7706b1b9acfd44dc5199c041e69180a8e" ]; then
  echo "-- FAIL: the joined apk is not the one the parent sent (7383031b...0a8e)"; exit 1
fi
adb install -r /tmp/ci/app.apk 2>&1 | tail -2 | sed 's/^/   /'
echo "-- installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
if ! r "dumpsys package $PKG" | grep -aq versionCode; then
  echo "-- FAIL: $PKG is not installed, so nothing below would mean anything"; exit 1
fi
r "logcat -c" >/dev/null 2>&1

say "2: it opens"
# the notification prompt covers the whole app until it is answered, so it is granted here
r "pm grant $PKG android.permission.POST_NOTIFICATIONS" >/dev/null 2>&1 && echo "-- POST_NOTIFICATIONS granted before the launch"
launch 30
for i in 1 2 3 4; do
  dump W1-dlg >/dev/null 2>&1
  if texts W1-dlg | grep -qaE 'notifications|الإشعارات|خلي التحديثات|بعدين|اسمح'; then
    echo "-- the notification prompt is up: [$(texts W1-dlg | cut -c1-200)]"
    tap_text W1-dlg '^بعدين$|^اسمح$|^Allow$|^السماح$|بعدين|اسمح|Allow' >/dev/null 2>&1 || adb shell input keyevent 66 >/dev/null 2>&1
    sleep 4
  else
    break
  fi
done
ensure
dump W1-home >/dev/null 2>&1
echo "-- the first screen: [$(texts W1-home | cut -c1-900)]"
shot W1-home
echo "-- the process: [$(alive)]  the foreground: [$(fg)]"

say "3: the tabs it has"
for t in Downloads History Settings Bookmarks 'التحميلات' 'السجل' 'الإعدادات'; do
  ensure
  tap_text W1-home "$t" >/dev/null 2>&1 || true
  sleep 3
  dump "W2-$t" >/dev/null 2>&1
  if texts "W2-$t" | grep -qaE 'تحميل|Download|سجل|History|إعداد|Settings|إشارة|Bookmark'; then
    echo "-- tab [$t]: [$(texts "W2-$t" | cut -c1-500)]"
    shot "W2-$t"
    tap_text W1-home 'رجوع|Back|الرئيسية|Home' >/dev/null 2>&1 || back 1 >/dev/null 2>&1
    sleep 2
  else
    echo "-- tab [$t]: no such label on this screen"
  fi
done

say "4: the digits, in both languages"
ensure
dump W3-lang-before >/dev/null 2>&1
echo "-- what the screen offers for a language: [$(texts W3-lang-before | grep -oE 'EN|ع|عربي|English|اللغة|Language' | tr '\n' ' ')]"
tap_text W3-lang-before '^EN$|English' >/dev/null 2>&1 && { echo '-- switched to English'; sleep 5; dump W4-en >/dev/null 2>&1; echo "-- English: [$(texts W4-en | cut -c1-600)]"; echo "-- arabic-indic digits left: [$(texts W4-en | grep -oE '[٠-٩]' | tr -d '\n')]"; shot W4-en; }
tap_text W4-en '^ع$|عربي|Arabic' >/dev/null 2>&1 && { echo '-- switched to Arabic'; sleep 5; dump W5-ar >/dev/null 2>&1; echo "-- Arabic: [$(texts W5-ar | cut -c1-600)]"; echo "-- arabic-indic digits: [$(texts W5-ar | grep -oE '[٠-٩][٠-٩٬]*' | head -6 | tr '\n' ' ')]"; shot W5-ar; }

say "5: touch targets under 48dp, from the dump"
for lab in W1-home W4-en W5-ar; do
  [ -s "$OUT/ui/$lab.xml" ] || continue
  echo "-- $lab:"
  python3 - "$OUT/ui/$lab.xml" "$DENSITY" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
dens = float(sys.argv[2])
small = 0
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    cl = re.search(r'\bclickable="(true|false)"', t)
    if not cl or cl.group(1) != 'true': continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    w, h = x2 - x1, y2 - y1
    if w <= 0 or h <= 0: continue
    dw, dh = w / dens * 160, h / dens * 160
    if dw < 48 or dh < 48:
        lab = re.search(r'\b(?:text|content-desc|resource-id)="([^"]*)"', t)
        name = next((g for g in (re.search(r'\b%s="([^"]*)"' % a, t) for a in ('text','content-desc','resource-id')) if g and g.group(1)), None)
        small += 1
        if small <= 14:
            print('   %-28s %dx%d px = %.0fx%.0f dp at [%d,%d]' % ((name.group(1)[:28] if name else '(no label)'), w, h, dw, dh, x1, y1))
print('   total clickable targets under 48dp: %d' % small)
PYT
done

say "6: no network, then network back"
r "svc wifi disable" >/dev/null 2>&1
r "svc data disable" >/dev/null 2>&1
r "settings put global airplane_mode_on 1" >/dev/null 2>&1
r "am broadcast -a android.intent.action.AIRPLANE_MODE --ez state true" >/dev/null 2>&1
sleep 6
ensure
dump W6-offline >/dev/null 2>&1
echo "-- with the network off: [$(texts W6-offline | cut -c1-700)]"
shot W6-offline
tap_text W6-offline 'تاب جديد|New tab|New Tab|\+|الرئيسية|Home' >/dev/null 2>&1 || echo '-- no new-tab control found by text'
sleep 8
dump W7-offline-tab >/dev/null 2>&1
echo "-- a tab opened offline: [$(texts W7-offline-tab | cut -c1-700)]"
shot W7-offline-tab
echo "-- did our own screen show up, or the browser's error: [$(texts W7-offline-tab | grep -oE 'مفيش اتصال|لا يوجد اتصال|No connection|ERR_[A-Z_]+|net::' | tr '\n' ' ')]"

r "settings put global airplane_mode_on 0" >/dev/null 2>&1
r "am broadcast -a android.intent.action.AIRPLANE_MODE --ez state false" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 12
ensure
dump W8-back-online >/dev/null 2>&1
echo "-- network back: [$(texts W8-back-online | cut -c1-600)]"
shot W8-back-online

say "7: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
r "logcat -d -b crash" | tail -40 | sed 's/^/   /'

say "8: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
