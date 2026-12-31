#!/usr/bin/env bash
# vudzy-cinema 1.0.0 (build 5c6045bf), third pass. The bottom bar carries a content-desc on every icon,
# so each tab is tapped by its own name. The app is brought back whenever the foreground is not the app:
# a BACK at the root closes the activity while the process stays alive, so pidof is not the test.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.player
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
# vudzy player 1.27.22 (vc294): the upgrade over vc293, the palette and the font, the playback screen,
# the no-network message and how fast it arrives, notifications, the folder move, and cast.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.player

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 3

say "1: the build"
for p in 0 1; do
  ci_fetch "p296.part$p" "/tmp/ci/p.part$p" || { echo "-- FAIL: p296.part$p did not come down from ci/"; exit 1; }
done
cat /tmp/ci/p.part0 /tmp/ci/p.part1 > /tmp/ci/app.apk
echo "-- the two parts joined: $(stat -c %s /tmp/ci/app.apk) bytes"
if [ "$(stat -c %s /tmp/ci/app.apk)" != "29794045" ]; then echo "-- FAIL: vc296 should be 29,794,045 bytes"; exit 1; fi
echo "-- /tmp/ci/app.apk: $(stat -c %s /tmp/ci/app.apk 2>/dev/null) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/app.apk 2>/dev/null | cut -d' ' -f1)" != "60ad767dbb52b33015a302d1149135244fbc174538b3a20f3b379719b540f0c4" ]; then
  echo "-- FAIL: the apk that came down is not vc295 (60ad767d...f0c4)"; exit 1
fi
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- a clean device: the older copy was removed' || echo '-- nothing was installed'
echo "-- the published vc293, if it is still in ci/:"
OLD=""
for cand in player-vc294-fix.apk; do
  if ci_fetch "$cand" /tmp/ci/vc293.apk; then OLD="$cand"; break; fi
done
if [ -z "$OLD" ]; then
  # the published vc293 sits in the public artifacts repo, which this runner can read without a token
  if curl -fsSL --proto '=https' -o /tmp/ci/vc293.apk \
      'https://github.com/mostafamandor558-bit/vudzy-artifacts/releases/download/player-vc293/Player-1.27.16-vc293-universal.apk'; then
    OLD='player-vc293/Player-1.27.16-vc293-universal.apk'
  fi
fi
if [ -n "$OLD" ]; then
  echo "-- vc293 came down as ci/$OLD: $(stat -c %s /tmp/ci/vc293.apk) bytes sha256=$(sha256sum /tmp/ci/vc293.apk | cut -d' ' -f1)"
  adb install /tmp/ci/vc293.apk 2>&1 | tail -2 | sed 's/^/   /'
  echo "-- installed first: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
  # the vc293 screens are taken here, before the upgrade, so the playback screen has a real before/after pair
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep 12
  cleardlg
  dump OLD1-home >/dev/null 2>&1
  echo "-- vc293 home: [$(texts OLD1-home | cut -c1-500)]"
  shot OLD1-home
  oxy=$(python3 - "$OUT/ui/OLD1-home.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    tx = re.search(r'\btext="([^"]*)"', t)
    if not b or not tx or not tx.group(1).strip(): continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 < 250 or y2 > 1700: continue
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
PYT
)
  if [ -n "$oxy" ]; then
    adb shell input tap $oxy >/dev/null 2>&1
    sleep 10
    dump OLD2-player >/dev/null 2>&1
    echo "-- vc293 playback screen: [$(texts OLD2-player | cut -c1-600)]"
    shot OLD2-player
  fi
  r "am force-stop $PKG" >/dev/null 2>&1
  sleep 2
  echo "-- now vc294 over it, no uninstall:"
  adb install -r /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
else
  echo "-- vc293 is not in ci/, so this is a fresh install and the upgrade path is NOT MEASURED"
  adb install /tmp/ci/app.apk 2>&1 | tail -2 | sed 's/^/   /'
fi
echo "-- after: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
if ! r "dumpsys package $PKG" | grep -aq 'versionCode=296'; then echo "-- FAIL: the upgrade did not land on vc296"; exit 1; fi
r "appops set $PKG RUN_IN_BACKGROUND allow" >/dev/null 2>&1
for perm in android.permission.POST_NOTIFICATIONS android.permission.READ_MEDIA_AUDIO android.permission.READ_MEDIA_VIDEO android.permission.READ_MEDIA_IMAGES android.permission.READ_EXTERNAL_STORAGE; do
  r "pm grant $PKG $perm" >/dev/null 2>&1 && echo "   granted $perm"
done
cleardlg() { # tap through a system prompt that is covering the app, up to 3 times
  local i
  for i in 1 2 3; do
    dump DLG >/dev/null 2>&1
    if texts DLG | grep -qaE "Allow|Don.t allow|السماح|سماح|موافقة|اسمح|access music|access photos"; then
      echo "-- a system prompt is up: [$(texts DLG | cut -c1-180)]"
      shot "DLG-$i"
      tap_text DLG "^Allow$|السماح|اسمح|موافقة" >/dev/null 2>&1 || adb shell input keyevent 4 >/dev/null 2>&1
      sleep 3
    else
      echo "-- no system prompt is in the way"
      return 0
    fi
  done
}
r "logcat -c" >/dev/null 2>&1

accept_card() { # the app's own first-run card «قبل ما تبدأ … موافق» covers everything until it is accepted
  local i
  for i in 1 2 3 4; do
    dump _cd >/dev/null 2>&1
    if texts _cd | grep -qa 'قبل ما تبدأ'; then
      echo "-- the first-run card is up on pass $i: [$(texts _cd | cut -c1-140)]"
      tap_exact _cd 'موافق' || tap_text _cd 'موافق|أوافق|Agree|OK|حسناً' >/dev/null 2>&1
      sleep 4
    else
      echo "-- no first-run card in the way"
      return 0
    fi
  done
  dump _cd >/dev/null 2>&1
  if texts _cd | grep -qa 'قبل ما تبدأ'; then echo "-- NOT MEASURED: the first-run card would not go away"; return 1; fi
  return 0
}
tap_exact() {
  local lab=$1 want=$2 xml="$OUT/ui/$1.xml" xy
  [ -s "$xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$xml" "$want" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
want = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    hit = False
    for attr in ('text', 'content-desc'):
        v = re.search(r'\b%s="([^"]*)"' % attr, t)
        if v and v.group(1).strip() == want: hit = True
    if not hit: continue
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no node whose own text is exactly [$want] on $lab"; return 1; }
  echo "-- tap exactly [$want] at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}
say "1b: the permissions, granted before the app is opened"
echo "-- grant POST_NOTIFICATIONS: [$(r "pm grant $PKG android.permission.POST_NOTIFICATIONS" 2>&1)]"
echo "-- grant READ_MEDIA_AUDIO: [$(r "pm grant $PKG android.permission.READ_MEDIA_AUDIO" 2>&1)]"
echo "-- grant READ_MEDIA_VIDEO: [$(r "pm grant $PKG android.permission.READ_MEDIA_VIDEO" 2>&1)]"
r "logcat -c" >/dev/null 2>&1

say "2: it opens"
echo "-- monkey says: [$(adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 2>&1 | tail -2 | tr '\n' ' ')]"
sleep 12
cleardlg
accept_card || true
clear_battery() {
  local i
  for i in 1 2 3 4 5; do
    dump _bt >/dev/null 2>&1
    if texts _bt | grep -qa 'عشان التحديث يوصلك'; then
      echo "-- the battery card is up on pass $i: [$(texts _bt | cut -c1-120)]"
      tap_exact _bt 'مش دلوقتي' || tap_text _bt 'مش دلوقتي|لاحقاً|Not now' >/dev/null 2>&1
      sleep 4
    else
      echo "-- no battery card in the way"
      return 0
    fi
  done
  dump _bt >/dev/null 2>&1
  if texts _bt | grep -qa 'عشان التحديث يوصلك'; then echo "-- NOT MEASURED: the battery card would not go away"; return 1; fi
  return 0
}
clear_battery || echo "-- the battery card stayed; the sections below say so themselves"
dump P1-home >/dev/null 2>&1
echo "-- the home screen: [$(texts P1-home | cut -c1-800)]"
echo "-- alive: [$(alive)]  foreground: [$(fg)]"
shot P1-home

say "3: the drawer and the settings"
ensure
tap_text P1-home '☰|القائمة|القايمة|Menu' >/dev/null 2>&1 || echo '-- no drawer control found'
sleep 4
dump P2-drawer >/dev/null 2>&1
echo "-- the drawer: [$(texts P2-drawer | cut -c1-800)]"
shot P2-drawer
tap_text P2-drawer 'الإعدادات|الاعدادات|Settings' >/dev/null 2>&1 || echo '-- no settings row'
sleep 5
dump P3-settings >/dev/null 2>&1
echo "-- the settings: [$(texts P3-settings | cut -c1-900)]"
shot P3-settings

say "4: the playback screen"
ensure
back 2 >/dev/null 2>&1
sleep 3
dump P4-before-play >/dev/null 2>&1
xy=$(python3 - "$OUT/ui/P4-before-play.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    tx = re.search(r'\btext="([^"]*)"', t)
    if not b or not tx or not tx.group(1).strip(): continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 < 250 or y2 > 1700: continue
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
PYT
)
if [ -n "$xy" ]; then
  echo "-- opening the first item at $xy"
  adb shell input tap $xy >/dev/null 2>&1
  sleep 10
  dump P5-player >/dev/null 2>&1
  echo "-- the playback screen: [$(texts P5-player | cut -c1-700)]"
  shot P5-player
else
  echo "-- nothing to open on this screen"
fi

say "5: the no-network message, and how long it takes"
r "am force-stop $PKG" >/dev/null 2>&1
sleep 2
r "svc wifi disable" >/dev/null 2>&1
r "svc data disable" >/dev/null 2>&1
r "settings put global airplane_mode_on 1" >/dev/null 2>&1
r "am broadcast -a android.intent.action.AIRPLANE_MODE --ez state true" >/dev/null 2>&1
sleep 5
start=$(date +%s)
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
found=""
for i in $(seq 1 45); do
  sleep 1
  adb shell uiautomator dump /sdcard/d.xml >/dev/null 2>&1
  adb pull /sdcard/d.xml "$OUT/ui/NOW.xml" >/dev/null 2>&1
  if grep -qaE 'مفيش نت|مفيش اتصال|لا يوجد اتصال|No internet|no network|check your connection' "$OUT/ui/NOW.xml" 2>/dev/null; then
    found=$(( $(date +%s) - start ))
    break
  fi
done
if [ -n "$found" ]; then
  echo "-- the no-network message appeared after ${found}s"
else
  echo "-- no no-network message within 45s"
fi
dump P6-offline >/dev/null 2>&1
echo "-- the offline screen: [$(texts P6-offline | cut -c1-700)]"
shot P6-offline
r "settings put global airplane_mode_on 0" >/dev/null 2>&1
r "am broadcast -a android.intent.action.AIRPLANE_MODE --ez state false" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 10

say "6: notifications, the folder move, and cast"
ensure
dump P7-online >/dev/null 2>&1
echo "-- back online: [$(texts P7-online | cut -c1-400)]"
tap_text P7-online 'الإشعارات|Notifications' >/dev/null 2>&1 || echo '-- no notifications row on this screen'
sleep 4
dump P8-notifications >/dev/null 2>&1
echo "-- notifications: [$(texts P8-notifications | cut -c1-600)]"
shot P8-notifications
ensure
back 2 >/dev/null 2>&1
sleep 3
dump P9-list >/dev/null 2>&1
xy=$(python3 - "$OUT/ui/P9-list.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    tx = re.search(r'\btext="([^"]*)"', t)
    if not b or not tx or not tx.group(1).strip(): continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 < 250 or y2 > 1700: continue
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
PYT
)
if [ -n "$xy" ]; then
  adb shell input swipe $xy $xy 1200 >/dev/null 2>&1
  adb shell input swipe "$(echo $xy | cut -d' ' -f1)" "$(echo $xy | cut -d' ' -f2)" "$(echo $xy | cut -d' ' -f1)" "$(echo $xy | cut -d' ' -f2)" 900 >/dev/null 2>&1
  sleep 4
  dump P10-longpress >/dev/null 2>&1
  echo "-- after a long press on an item: [$(texts P10-longpress | cut -c1-700)]"
  shot P10-longpress
  tap_text P10-longpress 'نقل|Move|المجلد|Folder' >/dev/null 2>&1 || echo '-- no move control'
  sleep 4
  dump P11-move >/dev/null 2>&1
  echo "-- the move sheet: [$(texts P11-move | cut -c1-600)]"
  shot P11-move
  back 2 >/dev/null 2>&1
  sleep 2
fi
ensure
dump P12-cast >/dev/null 2>&1
tap_text P12-cast 'كاست|Cast|بث' >/dev/null 2>&1 || echo '-- no cast control on this screen'
sleep 6
dump P13-cast >/dev/null 2>&1
echo "-- cast: [$(texts P13-cast | cut -c1-600)]"
shot P13-cast

say "6b: the permission banner, and the More screen"
ensure
dump Q1-list >/dev/null 2>&1
echo "-- the list screen: [$(texts Q1-list | cut -c1-500)]"
echo "-- does it offer the permission banner here: [$(texts Q1-list | grep -oE 'امنح الصلاحية|Grant permission|الصلاحية' | head -3 | tr '\n' ' ')]"
tap_text Q1-list 'المجلدات|Folders|المجلد' >/dev/null 2>&1 || echo '-- no folders row on this screen'
sleep 5
dump Q2-folder >/dev/null 2>&1
echo "-- a folder with content: [$(texts Q2-folder | cut -c1-700)]"
echo "-- the permission banner in that folder: [$(texts Q2-folder | grep -oE 'امنح الصلاحية|Grant permission' | head -3 | tr '\n' ' ')]"
shot Q2-folder
tap_text Q2-folder 'المزيد|More' >/dev/null 2>&1 || { back 1 >/dev/null 2>&1; sleep 2; tap_text Q1-list 'المزيد|More' >/dev/null 2>&1; }
sleep 5
dump Q3-more >/dev/null 2>&1
echo "-- the More screen: [$(texts Q3-more | cut -c1-900)]"
shot Q3-more
python3 - "$OUT/ui/Q3-more.xml" <<'PYT'
import re, sys
from collections import Counter
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
vals = [re.sub(r'^text="|"$', '', m) for m in re.findall(r'text="[^"]*"', xml)]
vals = [v for v in vals if v.strip()]
dupes = [v for v, n in Counter(vals).items() if n > 1]
print('   repeated labels on the More screen: %s' % (dupes if dupes else 'none'))
PYT

say "6c: an AVI/XviD sample, if the device has one"
samp=$(r "ls /sdcard/Movies /sdcard/Download /sdcard/DCIM 2>/dev/null" | grep -aiE '\.avi$' | head -1)
if [ -n "$samp" ]; then
  echo "-- an AVI on the device: [$samp]"
  adb shell am start -a android.intent.action.VIEW -d "file://$samp" -t 'video/*' >/dev/null 2>&1
  sleep 10
  dump V9-avi >/dev/null 2>&1
  echo "-- the player after the AVI: the foreground [$(fg)]  on screen [$(texts V9-avi | cut -c1-500)]"
  echo "-- crashes after it: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
  shot V9-avi
else
  echo "-- NOT MEASURED: no AVI file on this device, so XviD could not be exercised"
fi

say "7: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
r "logcat -d -b crash" | tail -30 | sed 's/^/   /'

say "8: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
