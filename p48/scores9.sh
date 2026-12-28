#!/usr/bin/env bash
# Does the Scores app poll, and how much does it cost?
#
# The detail screen is measured first, while the match is still in play, because that is the only window
# in which it polls at three seconds. Then the app is relaunched onto the matches tab, which is the screen
# that is supposed to poll for a followed live match. Each window gets its own minute and its own byte
# counters, and every window says which state the app reported, so a window that caught a finished match
# can never be read as a measurement of live polling.
set -uo pipefail

OUT=/tmp/ci
PKG=${APP_PACKAGE:-}
APK=$OUT/app.apk
mkdir -p "$OUT/ui" "$OUT/shots"

say() { echo; echo "===== $* ====="; }
r() { adb shell "$@" 2>/dev/null | tr -d '\r'; }

# GitHub's raw host answered 503 for this token twice in a row, so the same file
# is also asked for through the API's raw media type, which lives on another
# host. Two tries each, API first; the first one that returns bytes wins.
ci_fetch() { # $1 = file name inside ci/  $2 = where to put it
  local p=$1
  local o=$2
  local i
  for i in 1 2; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:?}" \
        -H 'Accept: application/vnd.github.raw' -o "$o" \
        "https://api.github.com/repos/mostafamandor558-bit/vudzy-updates/contents/ci/${p}?ref=main"; then
      echo "-- fetched $p through the api: $(stat -c %s "$o") bytes"
      return 0
    fi
    echo "-- api try $i for $p returned $?"
    sleep 3
  done
  for i in 1 2; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:?}" -o "$o" \
        "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/${p}"; then
      echo "-- fetched $p through raw: $(stat -c %s "$o") bytes"
      return 0
    fi
    echo "-- raw try $i for $p returned $?"
    sleep 3
  done
  return 1
}

shot() {
  local lab=$1 f="$OUT/shots/$1.png" sz
  adb exec-out screencap -p > "$f" 2>/dev/null
  sz=$(stat -c %s "$f" 2>/dev/null || echo 0)
  if [ "${sz:-0}" -gt 40000 ]; then
    echo "-- shot $lab: $sz bytes"
    echo "-- B64 $lab begin $sz bytes"; base64 -w 0 "$f" | fold -w 200 | sed "s/^/B64 $lab /"; echo; echo "-- B64 $lab end"
  else
    echo "-- shot $lab: NOT MEASURED, screencap wrote $sz bytes"
  fi
}

dump() {
  local lab=$1
  local i
  for i in 1 2 3; do
    adb shell uiautomator dump /sdcard/d.xml >/dev/null 2>&1
    adb pull /sdcard/d.xml "$OUT/ui/$lab.xml" >/dev/null 2>&1
    if [ -s "$OUT/ui/$lab.xml" ] && grep -qa '<node' "$OUT/ui/$lab.xml"; then
      echo "-- dump $lab: $(grep -ao '<node' "$OUT/ui/$lab.xml" | wc -l) nodes"; return 0
    fi
    sleep 2
  done
  echo "-- dump $lab: FAILED"; return 1
}
texts() { [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  grep -ao 'text="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^text="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'; }

tap_match() {
  local lab=$1 pat=$2 anyclick=${3:-clickable} xy
  xy=$(python3 - "$OUT/ui/$lab.xml" "$pat" "$anyclick" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
pat = re.compile(sys.argv[2], re.I)
need_click = sys.argv[3] == 'clickable'
skip = {'back', 'رجوع'}
hits = []
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if need_click and 'clickable="true"' not in t: continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    for key in ('text', 'content-desc'):
        mm = re.search(r'\b%s="([^"]*)"' % key, t)
        if mm:
            lab = mm.group(1)
            if lab and lab.strip() and lab.strip().lower() not in skip and pat.search(lab):
                x1, y1, x2, y2 = (int(v) for v in b.groups())
                hits.append(((x2-x1)*(y2-y1), (x1+x2)//2, (y1+y2)//2, lab.strip()))
                break
if not hits: raise SystemExit(1)
hits.sort(key=lambda h: -h[0])
print('%d %d|%s' % (hits[0][1], hits[0][2], hits[0][3]))
PYT
)
  [ -z "$xy" ] && { echo "-- nothing on screen matches /$pat/"; return 1; }
  echo "-- tap $(echo "$xy" | cut -d'|' -f1) «$(echo "$xy" | cut -d'|' -f2)»"
  adb shell input tap $(echo "$xy" | cut -d'|' -f1) >/dev/null 2>&1
}

launch() {
  r "am force-stop $PKG" >/dev/null 2>&1; sleep 2
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep ${1:-14}
}

uid_bytes() { r "dumpsys netstats detail" | grep -A4 "uid=$1 set=FOREGROUND" | grep -m1 -oE 'rb=[0-9]+ rp=[0-9]+ tb=[0-9]+ tp=[0-9]+'; }
live_log() { r "logcat -d -s VudzyLive" | grep -av '^---' ; }
live_since() { live_log | awk -v t="$1" '$2 > t' ; }
delta() { # $1 = before "rb=.. rp=.. tb=.. tp=..", $2 = after
  python3 - "$1" "$2" <<'PYD'
import re, sys
def kv(s):
    return {k: int(v) for k, v in re.findall(r'(\w+)=(\d+)', s)}
a, b = kv(sys.argv[1]), kv(sys.argv[2])
if not a or not b:
    print('NOT MEASURED')
    raise SystemExit
rx, tx = b['rb'] - a['rb'], b['tb'] - a['tb']
print('%d %d' % (rx, tx))
PYD
}

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 3
echo "-- resolution: [$(r wm size | tail -1)]"

say "1: the unsigned apk, signed with this rig's key"
RAW=/tmp/ci/scores-unsigned.apk
ci_fetch scores-vc91b-unsigned.apk "$RAW" || { echo '-- FAIL: the apk did not come down from ci/ (the api and raw both refused)'; exit 1; }
echo "-- signed source apk: $(stat -c %s "$RAW") bytes sha256=$(sha256sum "$RAW" | cut -d' ' -f1)"
SDK="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
ZA=$(ls -1 "$SDK"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
BT=$(ls -1 "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
AAPT=$(ls -1 "$SDK"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1)
echo "-- zipalign: $ZA"; echo "-- apksigner: $BT"
KS=/tmp/ci/rig.keystore
keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias rig \
  -dname "CN=Instinct Rig,O=Instinct,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
  || { echo '-- FAIL: the rig key could not be made'; exit 1; }
"$ZA" -p 4 -f "$RAW" /tmp/aligned.apk >/dev/null 2>&1
"$BT" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android --out /tmp/ci/scores.apk /tmp/aligned.apk >/dev/null 2>&1 \
  || { echo '-- FAIL: the apk could not be signed'; exit 1; }
APK=/tmp/ci/scores.apk
echo "-- signed apk: $(stat -c %s "$APK") bytes sha256=$(sha256sum "$APK" | cut -d' ' -f1)"
echo "-- the certificate on it:"
"$BT" verify --print-certs "$APK" 2>&1 | grep -iE 'SHA-256 digest|DN:|Signer' | sed 's/^/   /'
echo "-- what it declares:"
[ -n "$AAPT" ] && "$AAPT" dump badging "$APK" 2>/dev/null | grep -m3 -E "^package|launchable-activity" | sed 's/^/   /'
PKG=${APP_PACKAGE:-app.vd.scores}

say "2: install and answer the prompt"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r "$APK" 2>&1 | tail -2
r "logcat -c" >/dev/null 2>&1
launch 16
for round in 1 2 3; do
  dump "00-perm-$round" >/dev/null 2>&1
  if grep -qa 'GrantPermissions' <<< "$(r dumpsys window | grep -m1 mCurrentFocus)"; then
    tap_match "00-perm-$round" 'السماح|Allow' || true
    sleep 6
  else
    break
  fi
done
UID_APP=$(r "dumpsys package $PKG" | grep -m1 -oE 'userId=[0-9]+' | cut -d= -f2)
echo "-- uid [$UID_APP]"
echo "-- the version the package reports: [$(r dumpsys package $PKG | grep -m1 -oE 'versionCode=[0-9]+ versionName=[^ ]+' | tr -d '\r')]"
dump 01-home >/dev/null 2>&1
echo "-- the matches tab: [$(texts 01-home | cut -c1-400)]"
shot 01-home

say "3: open the live match from its own row"
tap_match 01-home 'مباشر' any || true
sleep 6
dump 02-live >/dev/null 2>&1
echo "-- the live filter: [$(texts 02-live | cut -c1-300)]"
shot 02-live
tap_match 02-live 'مباشر' any || echo '-- the live row could not be tapped'
sleep 8
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
dump 03-match >/dev/null 2>&1
shot 03-match

say "4: follow it from its own screen"
tap_match 03-match 'تابع ' any || echo '-- no follow button'
sleep 4
dump 03b-followed >/dev/null 2>&1
echo "-- the follow button now: [$(texts 03b-followed | tr '|' '\n' | grep -a 'تابع\|بتتابع' | tr '\n' '|')]"
shot 03b-followed

say "5: the detail screen for a full minute, while the match is in play"
DT0=$(date +%H:%M:%S)
D1=$(uid_bytes $UID_APP); echo "-- netstats at the start of the detail minute: [$D1] (at $DT0)"
for n in 1 2 3 4 5; do
  dump "06-frame-$n" >/dev/null 2>&1
  echo "-- frame $n: [$(texts 06-frame-$n | cut -c1-140)]"
  shot "06-frame-$n"
  sleep 3
done
sleep 42
D2=$(uid_bytes $UID_APP); echo "-- netstats a minute later on the detail: [$D2]"
echo "-- the detail minute, rx tx: [$(delta "$D1" "$D2")]"
echo "-- the states the app reported in that minute: [$(live_since "$DT0" | grep -aoE 'state=[a-z]+' | sort | uniq -c | tr '\n' ' ')]"
echo "-- the intervals it asked for: [$(live_since "$DT0" | grep -aoE 'next=[0-9]+ms' | sort | uniq -c | tr '\n' ' ')]"
echo "-- cheap lines: $(live_since "$DT0" | grep -ac 'detail cheap'), summary lines: $(live_since "$DT0" | grep -ac 'detail summary')"
echo "-- moved values: [$(live_since "$DT0" | grep -aoE 'moved=[0-9]+' | sort | uniq -c | tr '\n' ' ')]"
echo "-- the cheap lines of that minute:"
live_since "$DT0" | grep -a 'detail cheap' | tail -22 | sed 's/^/   /'
echo "-- the summary lines of that minute:"
live_since "$DT0" | grep -a 'detail summary' | tail -4 | sed 's/^/   /'

say "6: relaunch onto the matches tab, and watch it for a full minute"
launch 14
dump 04-tab >/dev/null 2>&1
echo "-- the tab: [$(texts 04-tab | cut -c1-300)]"
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
shot 04-tab
TT0=$(date +%H:%M:%S)
T1=$(uid_bytes $UID_APP); echo "-- netstats at the start of the tab minute: [$T1] (at $TT0)"
sleep 60
T2=$(uid_bytes $UID_APP); echo "-- netstats a minute later on the tab: [$T2]"
echo "-- the tab minute, rx tx: [$(delta "$T1" "$T2")]"
echo "-- every poll line from that minute:"
live_since "$TT0" | grep -a 'poll #' | sed 's/^/   /'
echo "-- the modes seen: [$(live_since "$TT0" | grep -aoE 'mode=[a-z]+' | sort | uniq -c | tr '\n' ' ')]"
echo "-- the intervals seen: [$(live_since "$TT0" | grep -aoE 'next=[0-9]+ms' | sort | uniq -c | tr '\n' ' ')]"
echo "-- the states seen: [$(live_since "$TT0" | grep -aoE 'state=[a-z]+' | sort | uniq -c | tr '\n' ' ')]"
echo "-- hot on/off lines: [$(live_log | grep -aE 'hot on|hot off' | tr '\n' '|')]"

say "7: HOME, and whether it stops"
H0=$(date +%H:%M:%S)
adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1
sleep 20
echo "-- the clock at HOME was $H0"
echo "-- poll lines written since HOME: $(live_since "$H0" | grep -ac 'poll #')"
echo "-- detail lines written since HOME: $(live_since "$H0" | grep -ac 'detail ')"
echo "-- the last lines of any kind:"
r "logcat -d -t 200 -s VudzyLive" | tail -8 | sed 's/^/   /'

say "8: what this run saw"
for l in 01-home 02-live 03-match 03b-followed 04-tab 06-frame-1 06-frame-2 06-frame-3 06-frame-4 06-frame-5; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '===== done ====='
