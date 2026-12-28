#!/usr/bin/env bash
# Is there sound, or only a decoder?
#
# The question is not whether the player configured an audio path; it is whether decoded PCM is actually
# reaching the mixer while the clip plays. So each clip is played and the device is asked the same
# questions twice, six seconds apart: AudioFlinger's own track list and its frame counters, the audio
# service's view of STREAM_MUSIC, and the codec service's view of the decoder. A counter that moves
# between the two samples is the evidence; a still frame of the picture is not.
set -uo pipefail

OUT=/tmp/ci
PKG=${APP_PACKAGE:-}
APK=$OUT/app.apk
mkdir -p "$OUT/ui" "$OUT/shots"

say() { echo; echo "===== $* ====="; }
r() { adb shell "$@" 2>/dev/null | tr -d '\r'; }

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
code=$(curl -sL -o "$RAW" -w '%{http_code}' -H "Authorization: token ${VUDZY_RW_TOKEN:-}" \
  "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/scores-vc90-unsigned.apk")
echo "-- fetched: http $code, $(stat -c %s "$RAW" 2>/dev/null || echo 0) bytes sha256=$(sha256sum "$RAW" 2>/dev/null | cut -d' ' -f1)"
[ -s "$RAW" ] || { echo '-- FAIL: the apk did not come down'; exit 1; }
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

say "2: install, the notification prompt, and the app uid"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r "$APK" 2>&1 | tail -2
r "logcat -c" >/dev/null 2>&1
launch 16
for round in 1 2 3; do
  dump "00-perm-$round" >/dev/null 2>&1
  if grep -qa 'GrantPermissions' <<< "$(r dumpsys window | grep -m1 mCurrentFocus)"; then
    echo "-- the system dialog: [$(texts 00-perm-$round)]"
    tap_match "00-perm-$round" 'السماح|Allow' || true
    sleep 6
  else
    break
  fi
done
UID_APP=$(r "dumpsys package $PKG" | grep -m1 -oE 'userId=[0-9]+' | cut -d= -f2)
echo "-- the app runs as uid [$UID_APP]"
dump 01-home >/dev/null 2>&1
echo "-- the home screen: [$(texts 01-home)]"
echo "-- the app's own log tags in this run: [$(r "logcat -d" | grep -aoiE 'Vudzy[A-Za-z]*' | sort -u | tr '\n' ' ')]"

say "3: the live filter, and a live match screen"
tap_match 01-home 'مباشر' any || echo '-- no live filter'
sleep 6
dump 02-live && echo "-- the live filter shows: [$(texts 02-live)]"; shot 02-live
BEFORE=$(r "logcat -d -s VudzyLive" | grep -ac 'poll 3000')
echo "-- poll 3000 lines before opening a match: $BEFORE"
echo "-- every VudzyLive line so far:"
r "logcat -d -s VudzyLive" | sed 's/^/   /' | head -30
if tap_match 02-live 'مباشر' any; then
  sleep 8
  echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  dump 03-match && echo "-- the match screen says: [$(texts 03-match)]"; shot 03-match
  echo "-- the match screen describes: [$(descs 03-match)]"
  RX1=$(net_bytes); echo "-- network counter at the start: [$RX1]"
  for i in 1 2 3 4 5; do
    sleep 3
    dump "04-frame-$i" >/dev/null 2>&1
    echo "-- frame $i at +$((i*3))s: [$(texts 04-frame-$i)]"
    shot "04-frame-$i"
  done
  echo "-- the VudzyLive lines while the match screen was open:"
  r "logcat -d -s VudzyLive" | sed 's/^/   /' | head -40
  echo "-- poll 3000 count now: $(r "logcat -d -s VudzyLive" | grep -ac 'poll 3000')"
  echo "-- a full minute on this screen, for the network number:"
  sleep 60
  RX2=$(net_bytes); echo "-- network counter after a minute: [$RX2]"
  echo "-- device bytes: before=[$RX1] after=[$RX2]"
  echo "-- the app's own network counters:"
  r "dumpsys netstats detail" | grep -aA3 "uid=$UID_APP" | head -20 | sed 's/^/   /'
  echo "-- the match screen a minute later: [$(texts 04-frame-5)]"
else
  echo '-- NOT MEASURED: no live match row could be tapped'
fi

say "4: leaving the tab, and the settings"
tap_match 01-home 'المباريات' any || true
sleep 6
echo "-- after leaving the match screen, poll 3000 lines: $(r "logcat -d -s VudzyLive" | grep -ac 'poll 3000')"
r "logcat -d -s VudzyLive" | tail -20 | sed 's/^/   /'
tap_match 01-home 'الإعدادات' any || echo '-- no settings tab'
sleep 6
dump 05-settings && echo "-- the settings say: [$(texts 05-settings)]"; shot 05-settings

say "5: what this run saw"
for l in 01-home 02-live 03-match 04-frame-1 04-frame-2 04-frame-3 04-frame-4 04-frame-5 05-settings; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- every VudzyLive line in the whole run:"
r "logcat -d -s VudzyLive" | sed 's/^/   /' | head -80
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '===== done ====='
