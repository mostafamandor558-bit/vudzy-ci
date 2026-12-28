#!/usr/bin/env bash
# Does the Scores app poll, and how much does it cost?
#
# Three questions, each with its own minute: does the matches tab poll at all and how often, does the
# live match screen poll too, and how many bytes the app pulls while it does. The follow tap is made on
# the match screen's own "تابع" button, because the star in the list has no accessible name.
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
  local lab=$1 i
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

# One sample of everything the system will say about the audio path right now.
sample() { # $1 = tag
  local tag=$1
  echo "-- [$tag] the audio policy, output side:"
  r "dumpsys media.audio_policy" | grep -aiE 'available output|output device|AUDIO_DEVICE_OUT|address=|flags' | head -12 | sed 's/^/     /'
  echo "-- [$tag] AudioFlinger, the output thread and its tracks:"
  r "dumpsys media.audio_flinger" | grep -aE 'Output thread|Tracks of which|Standby:|HAL frame count|Frames written' | head -14 | sed 's/^/     /'
  echo "-- [$tag] the track rows themselves, which carry format, channel mask and sample rate:"
  r "dumpsys media.audio_flinger" | grep -aA 5 'Tracks of which' | head -16 | sed 's/^/     /'
  echo "-- [$tag] the audio service, STREAM_MUSIC:"
  r "dumpsys audio" | grep -aA 8 'STREAM_MUSIC' | head -14 | sed 's/^/     /'
  echo "-- [$tag] the codec service, what the decoder is doing:"
  r "dumpsys media.codec" | grep -aiE 'mime|audio/|frames|buffers|Component|state' | head -20 | sed 's/^/     /'
}

frames_now() { # the frame counter, the track count and the standby flag, as a single line
  r "dumpsys media.audio_flinger" | grep -oE '[0-9]+ Tracks of which [0-9]+ are active|Standby: (yes|no)|Frames written: [0-9]+' | tr '\n' ' ' | head -c 500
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

net_bytes() { # total bytes the device's interfaces have carried, as "rx tx"
  r "cat /proc/net/dev" | awk -F'[: ]+' 'NR>2 && $1!="" {rx+=$2; tx+=$10} END {printf "%d %d", rx, tx}'
}

uid_bytes() { # the app's own rx/tx counters, as the network stats service keeps them
  r "dumpsys netstats detail" | grep -A4 "uid=$1 set=FOREGROUND" | grep -m1 -oE 'rb=[0-9]+ rp=[0-9]+ tb=[0-9]+ tp=[0-9]+'
}
live_lines() { r "logcat -d -s VudzyLive" | grep -av '^---' ; }
upd_lines()  { r "logcat -d -s VudzyUpdate" | grep -av '^---' ; }
poll_count() { r "logcat -d" | grep -ac 'poll 3000'; }

uid_bytes() { r "dumpsys netstats detail" | grep -A4 "uid=$1 set=FOREGROUND" | grep -m1 -oE 'rb=[0-9]+ rp=[0-9]+ tb=[0-9]+ tp=[0-9]+'; }
app_log() { r "logcat -d --pid=${PID_APP:-0} -v brief" | grep -av '^---' ; }
live_log() { r "logcat -d -s VudzyLive" | grep -av '^---' ; }

# The star on a live row is a clickable node with no text and no description, in the left column.
tap_star() { # $1 = dump label
  local xy
  xy=$(python3 - "$OUT/ui/$1.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
best = None
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if 'clickable="true"' not in t: continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    w, h = x2 - x1, y2 - y1
    if x1 > 260 or w > 260 or h > 260 or w < 30 or h < 30: continue
    txt = re.search(r'\btext="([^"]*)"', t)
    dsc = re.search(r'\bcontent-desc="([^"]*)"', t)
    if (txt and txt.group(1).strip()) or (dsc and dsc.group(1).strip()): continue
    if best is None or y1 < best[0]:
        best = (y1, (x1 + x2) // 2, (y1 + y2) // 2)
if not best: raise SystemExit(1)
print('%d %d' % (best[1], best[2]))
PYT
)
  [ -z "$xy" ] && { echo "-- no star-shaped node on screen"; return 1; }
  echo "-- tap the star at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}

uid_bytes() { r "dumpsys netstats detail" | grep -A4 "uid=$1 set=FOREGROUND" | grep -m1 -oE 'rb=[0-9]+ rp=[0-9]+ tb=[0-9]+ tp=[0-9]+'; }
live_log() { r "logcat -d -s VudzyLive" | grep -av '^---' ; }
live_since() { r "logcat -d -s VudzyLive" | grep -av '^---' | awk -v t="$1" '$2 > t' ; }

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
echo "-- the matches tab: [$(texts 01-home)]"

say "3: follow the live match from its own screen"
tap_match 01-home 'مباشر' any || true
sleep 6
dump 02-live >/dev/null 2>&1
tap_match 02-live 'مباشر' any || echo '-- the live row could not be tapped'
sleep 8
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
dump 03-match >/dev/null 2>&1
tap_match 03-match 'تابع ' any || echo '-- no follow button'
sleep 4
dump 03b-followed >/dev/null 2>&1
echo "-- the follow button now: [$(texts 03b-followed | tr '|' '\n' | grep -a 'تابع\|بتتابع' | tr '\n' '|')]"; shot 03b-followed

say "4: back on the tab with a followed live match, for a full minute"
tap_match 03b-followed 'المباريات' any || echo '-- the tab bar was not there'
sleep 6
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
T0=$(date +%H:%M:%S)
B1=$(uid_bytes $UID_APP); echo "-- netstats at the start: [$B1] (at $T0)"
sleep 60
B2=$(uid_bytes $UID_APP); echo "-- netstats a minute later: [$B2]"
echo "-- every poll line from that minute:"
live_since "$T0" | grep -a 'poll #' | sed 's/^/   /'
echo "-- the modes seen: [$(live_since "$T0" | grep -aoE 'mode=[a-z]+' | sort | uniq -c | tr '\n' ' ')]"
echo "-- the intervals seen: [$(live_since "$T0" | grep -aoE 'next=[0-9]+ms' | sort | uniq -c | tr '\n' ' ')]"
echo "-- hot on/off lines: [$(live_log | grep -aE 'hot on|hot off' | tr '\n' '|')]"

say "5: the match screen again, for a full minute"
tap_match 03b-followed 'مباشر' any || true
sleep 6
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
dump 05-match >/dev/null 2>&1
D1=$(uid_bytes $UID_APP); echo "-- netstats at the start of the detail minute: [$D1]"
for i in 1 2 3 4 5; do
  dump "06-frame-$i" >/dev/null 2>&1
  echo "-- frame $i: [$(texts 06-frame-$i | cut -c1-120)]"
  shot "06-frame-$i"
  sleep 3
done
sleep 45
D2=$(uid_bytes $UID_APP); echo "-- netstats a minute later on the detail: [$D2]"
echo "-- cheap lines: $(live_log | grep -ac 'detail cheap'), summary lines: $(live_log | grep -ac 'detail summary')"
echo "-- moved values: [$(live_log | grep -aoE 'moved=[0-9]+' | sort | uniq -c | tr '\n' ' ')]"
echo "-- the last cheap lines:"
live_log | grep -a 'detail cheap' | tail -6 | sed 's/^/   /'
echo "-- the last summary lines:"
live_log | grep -a 'detail summary' | tail -4 | sed 's/^/   /'

say "6: HOME, and whether it stops"
adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1
sleep 15
echo "-- poll lines in the last 200 log lines after HOME: $(r "logcat -d -t 200 -s VudzyLive" | grep -ac 'poll #')"
r "logcat -d -t 200 -s VudzyLive" | tail -8 | sed 's/^/   /'

say "7: what this run saw"
for l in 01-home 02-live 03b-followed 05-match 06-frame-1 06-frame-2 06-frame-3 06-frame-4 06-frame-5; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '===== done ====='
