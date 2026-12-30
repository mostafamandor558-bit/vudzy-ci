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
# vudzy cinema 1.0.2 (vc3): the franchise fixes. Twilight Zone must have seasons and no films,
# toy must list Toy Story 1..5, twilight must find the 2008 film with 5 parts, batman must give the
# 1989 film with 9 live-action parts, and the updater must see vc3.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.cinema
TX_SEARCH=403
TX_SET=940

KEYCODE() { # $1 = a-z or space -> the keyevent number, typed one letter at a time
  case "$1" in
    a) echo 29;; b) echo 30;; c) echo 31;; d) echo 32;; e) echo 33;; f) echo 34;; g) echo 35;;
    h) echo 36;; i) echo 37;; j) echo 38;; k) echo 39;; l) echo 40;; m) echo 41;; n) echo 42;;
    o) echo 43;; p) echo 44;; q) echo 45;; r) echo 46;; s) echo 47;; t) echo 48;; u) echo 49;;
    v) echo 50;; w) echo 51;; x) echo 52;; y) echo 53;; z) echo 54;; ' ') echo 62;; *) echo "";;
  esac
}

typestr() { # $1 = lowercase ascii word
  local w=$1 ch code
  for ch in $(printf '%s' "$w" | fold -w1); do
    code=$(KEYCODE "$ch")
    [ -n "$code" ] && adb shell input keyevent "$code" >/dev/null 2>&1
    sleep 0.6
  done
}

fieldtext() { # $1 = dump label: what the search field holds
  python3 - "$OUT/ui/$1.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if 'EditText' not in t: continue
    tx = re.search(r'\btext="([^"]*)"', t)
    print(tx.group(1) if tx else '')
    raise SystemExit(0)
print('')
PYT
}

fieldxy() {
  python3 - "$OUT/ui/$1.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if 'EditText' not in t: continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
PYT
}

searchfor() { # $1 = tag, $2 = word; leaves the results on screen
  local tag=$1 word=$2 xy
  ensure
  adb shell input tap $TX_SEARCH 1806 >/dev/null 2>&1
  sleep 4
  dump "R$tag-empty" >/dev/null 2>&1
  xy=$(fieldxy "R$tag-empty")
  if [ -z "$xy" ]; then
    echo "-- [$word]: no field yet; going back to the search tab and trying again"
    adb shell input keyevent 4 >/dev/null 2>&1
    sleep 2
    ensure
    adb shell input tap $TX_SEARCH 1806 >/dev/null 2>&1
    sleep 5
    dump "R$tag-empty2" >/dev/null 2>&1
    xy=$(fieldxy "R$tag-empty2")
  fi
  [ -z "$xy" ] && { echo "-- [$word]: no field on the search screen"; return 1; }
  echo "-- [$word]: the field is at $xy"
  adb shell input tap $xy >/dev/null 2>&1
  sleep 2
  typestr "$word"
  sleep 4
  dump "R$tag-typed" >/dev/null 2>&1
  echo "-- [$word]: the field now says [$(fieldtext "R$tag-typed")]"
  adb shell input keyevent 111 >/dev/null 2>&1
  sleep 4
  dump "R$tag-results" >/dev/null 2>&1
  n=0
  while texts "R$tag-results" | grep -qa 'Loading'; do
    n=$((n+1)); [ $n -gt 6 ] && break
    echo "-- the results still say Loading; waiting ($n)"
    sleep 4
    dump "R$tag-results" >/dev/null 2>&1
  done
  echo "-- [$word] results: [$(texts "R$tag-results" | cut -c1-800)]"
  shot "R$tag-results"
}

openyear() { # $1 = dump label, $2 = the year line of the row to open
  local xy
  xy=$(python3 - "$OUT/ui/$1.xml" "$2" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
want = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'\btext="([^"]*)"', t)
    if not tx or want not in tx.group(1):
        continue
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b:
        continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    print('%d %d' % (400, (y1 + y2) // 2))
    break
PYT
)
  [ -z "$xy" ] && return 1
  echo "-- opening the row whose year line is [$2] at $xy"
  adb shell input tap $xy >/dev/null 2>&1
  sleep 6
  dump "$3" >/dev/null 2>&1
}

openrow() { # $1 = dump label, $2 = regex for the row title, $3 = tag for the next dump
  local xy
  xy=$(python3 - "$OUT/ui/$1.xml" "$2" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
pat = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    tx = re.search(r'\btext="([^"]*)"', t)
    if not b or not tx or not re.search(pat, tx.group(1)): continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 < 250 or y2 > 1750: continue
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
PYT
)
  if [ -z "$xy" ]; then echo "-- no row matching [$2] on screen"; return 1; fi
  echo "-- opening [$2] at $xy"
  adb shell input tap $xy >/dev/null 2>&1
  sleep 7
  dump "$3" >/dev/null 2>&1
  echo "-- the page: [$(texts "$3" | cut -c1-700)]"
  shot "$3"
}

readparts() { # $1 = tag: scroll the page and print every part row it shows
  local tag=$1 n
  for n in 1 2 3 4; do
    adb shell input swipe 540 1400 540 600 400 >/dev/null 2>&1
    sleep 3
    dump "P$tag-$n" >/dev/null 2>&1
    echo "-- parts screen $n:"
    python3 - "$OUT/ui/P$tag-$n.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
seen = []
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'\btext="([^"]*)"', t)
    if not tx or not tx.group(1).strip(): continue
    v = tx.group(1).strip()
    if v in seen: continue
    seen.append(v)
print('   ' + ' | '.join(seen))
PYT
    shot "P$tag-$n"
  done
}

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 3

say "1: vc3 first, then vc4 over it"
echo "-- /tmp/ci/app.apk: $(stat -c %s /tmp/ci/app.apk 2>/dev/null) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)" != "991a95195d0bc9a59e43a9c070ea8fd9efa3e435523eed27476616b3100a4e1e" ]; then
  echo "-- FAIL: the apk that came down is not vc4 (991a9519...4e1e)"; exit 1
fi
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- a clean device: the older copy was removed' || echo '-- nothing was installed'
ci_fetch "cinema-vc3.apk" /tmp/ci/vc3.apk || { echo "-- FAIL: vc3 did not come down from ci/"; exit 1; }
echo "-- vc3: $(stat -c %s /tmp/ci/vc3.apk) bytes sha256=$(sha256sum /tmp/ci/vc3.apk | cut -d' ' -f1)"
adb install /tmp/ci/vc3.apk 2>&1 | tail -2 | sed 's/^/   /'
sleep 4
echo "-- installed first: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
echo "-- now vc4 over it, no uninstall:"
adb install -r /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
sleep 4
echo "-- after: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
if ! r "dumpsys package $PKG" | grep -aq 'versionCode=4'; then echo "-- FAIL: the upgrade did not land on vc4"; exit 1; fi
r "logcat -c" >/dev/null 2>&1

say "2: it opens"
echo "-- monkey says: [$(adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 2>&1 | tail -2 | tr '\n' ' ')]"
sleep 15
dump K1-home >/dev/null 2>&1
echo "-- the home screen: [$(texts K1-home | cut -c1-500)]  alive: [$(alive)]"
shot K1-home

say "3: The Twilight Zone 1959 - seasons, and no films"
searchfor zone 'zone'
openrow "Rzone-results" 'Twilight Zone' Z1-page || echo "-- the Twilight Zone row was not on the results"
readparts Z1
echo "-- does any part say Film: [$(grep -aho 'text="[^"]*Film[^"]*"' "$OUT/ui"/PZ1-*.xml 2>/dev/null | sed 's/text="//; s/"$//' | awk '!seen[$0]++' | tr '\n' '|')]"
echo "-- what the season rows say: [$(grep -aho 'text="[^"]*Season[^"]*"' "$OUT/ui"/PZ1-*.xml 2>/dev/null | sed 's/text="//; s/"$//' | awk '!seen[$0]++' | head -12 | tr '\n' '|')]"

say "4: toy - Toy Story 1..5 in year order, and no empty line"
searchfor toy 'toy'
echo "-- is the no-results line on screen: [$(texts Rtoy-results | grep -oE 'No results for[^|]*|مفيش نتايج[^|]*' | head -2 | tr '\n' ' ')]"
adb shell input swipe 540 1400 540 700 400 >/dev/null 2>&1
sleep 3
dump Rtoy-scrolled >/dev/null 2>&1
echo "-- the toy list after one scroll: [$(texts Rtoy-scrolled | cut -c1-800)]"
echo "-- Toy Story rows and their years: [$(texts Rtoy-scrolled | grep -oE 'Toy Story[^|]*|[0-9]{4} · Film' | head -16 | tr '\n' ' ')]"
shot Rtoy-scrolled
adb shell input swipe 540 700 540 1400 400 >/dev/null 2>&1
sleep 2
openrow "Rtoy-results" 'Toy Story' T1-page || echo "-- Toy Story was not on the results"
readparts T1

say "5: twilight - the 2008 film and its five parts"
searchfor twi 'twilight'
openyear "Rtwi-results" '2008 · Film' W1-page || openrow "Rtwi-results" '^Twilight$' W1-page || echo "-- Twilight was not on the results"
echo "-- the twilight page's own year and title: [$(texts W1-page | grep -oE 'Twilight[^|]*|19[0-9]{2}|20[0-9]{2}' | head -4 | tr '\n' ' ')]"
readparts W1
echo "-- any 1967 or 1998 part: [$(grep -aho 'text="19[679][0-9][^"]*"' "$OUT/ui"/PW1-*.xml 2>/dev/null | sed 's/text="//; s/"$//' | awk '!seen[$0]++' | tr '\n' '|')]"

say "6: batman - the 1989 film and its nine parts"
searchfor bat 'batman'
openyear "Rbat-results" '1989 · Film' B1-page || openrow "Rbat-results" '^Batman$' B1-page || echo "-- Batman was not on the results"
echo "-- the batman page's own year and title: [$(texts B1-page | grep -oE 'Batman[^|]*|19[0-9]{2}|20[0-9]{2}' | head -4 | tr '\n' ' ')]"
readparts B1
echo "-- any animated title on the parts screens: [$(grep -aho 'text="[^"]*\(Son of Batman\|Dark Knight Returns\|DC Animated\|Animated\)[^"]*"' "$OUT/ui"/PB1-*.xml 2>/dev/null | sed 's/text="//; s/"$//' | awk '!seen[$0]++' | tr '\n' '|')]"

say "7: the updater sees vc4 / 1.0.3"
ensure
adb shell input tap $TX_SET 1806 >/dev/null 2>&1
sleep 5
dump U1-settings >/dev/null 2>&1
echo "-- settings: [$(texts U1-settings | cut -c1-500)]"
shot U1-settings
echo "-- the update row: [$(texts U1-settings | grep -oE '[^|]*(Check for updates|Version|up to date)[^|]*' | head -4 | tr '\n' ' ')]"
tap_text U1-settings 'Check for updates|تحقق' >/dev/null 2>&1 || echo '-- no check-now control'
sleep 8
dump U2-checked >/dev/null 2>&1
echo "-- after the check: [$(texts U2-checked | grep -oE '[^|]*(Version|up to date|تحديث)[^|]*' | head -4 | tr '\n' ' ')]"
echo "-- does it say 1.0.3: [$(texts U2-checked | grep -oE '1\.0\.3|1\.0\.2' | head -3 | tr '\n' ' ')]"
shot U2-checked

say "8: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
r "logcat -d -b crash" | tail -30 | sed 's/^/   /'

say "9: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
