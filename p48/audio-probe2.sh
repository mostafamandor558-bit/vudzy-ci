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

frames_now() { # the frame counter AudioFlinger keeps for the active tracks, as a single line
  r "dumpsys media.audio_flinger" | grep -aE 'Frames written|frames written|Tracks of which' | tr '\n' ' ' | head -c 500
}

say "0: the device, the gate, and the apk"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 3
GOT=$(r wm size | grep -oE '[0-9]+x[0-9]+' | tail -1)
echo "-- resolution gate: wm size=$GOT"
if [ "$GOT" != "1080x1920" ]; then echo "-- FAIL: the emulator reports [$GOT]"; exit 1; fi
echo "-- apk: $(stat -c %s "$APK" 2>/dev/null || echo missing) bytes sha256=$(sha256sum "$APK" 2>/dev/null | cut -d' ' -f1)"
if [ -z "$PKG" ]; then
  AAPT=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1)
  [ -n "$AAPT" ] && PKG=$("$AAPT" dump badging "$APK" 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p")
fi
[ -z "$PKG" ] && { echo '-- FAIL: no package name'; exit 1; }
echo "-- package: $PKG"

say "1: is there an audio device on this emulator at all"
echo "-- the sound cards: [$(r "cat /proc/asound/cards" | tr '\n' ' ')]"
echo "-- the audio HAL properties: [$(r getprop | grep -aiE 'audio|sound' | head -20 | tr '\n' ' ')]"
echo "-- the output devices the policy knows:"
r "dumpsys media.audio_policy" | grep -aiE 'AUDIO_DEVICE_OUT|available output|Device [0-9]' | head -15 | sed 's/^/   /'

say "2: the clips, and a baseline with nothing playing"
for v in sample-aac sample-ac3; do
  [ -s "/tmp/ci/$v.mp4" ] || { echo "-- $v.mp4 is not in the artifact"; continue; }
  adb push "/tmp/ci/$v.mp4" "/sdcard/Movies/$v.mp4" >/dev/null 2>&1 \
    && echo "-- /sdcard/Movies/$v.mp4 pushed ($(stat -c %s /tmp/ci/$v.mp4) bytes)" || echo "-- $v.mp4 would not push"
  r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/$v.mp4" >/dev/null 2>&1
done
r "am force-stop $PKG" >/dev/null 2>&1
sleep 2
echo "-- the baseline, with nothing playing: [$(frames_now)]"

say "3: install and the library"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
INSTALL=$(adb install -r "$APK" 2>&1 | tr -d '\r'); echo "$INSTALL" | tail -2
if ! echo "$INSTALL" | grep -q '^Success'; then echo '-- FAIL: the apk did not install'; exit 1; fi
echo "-- installed versionCode=$(r dumpsys package "$PKG" | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)"
launch 16
FOCUS=$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')
echo "-- the window: $FOCUS"
case "$FOCUS" in
  *ermission*|*GrantPermissions*)
    dump 01b-permission && echo "-- the dialog says: [$(texts 01b-permission)]"; shot 01b-permission
    tap_match 01b-permission 'السماح|Allow|موافق|أثناء استخدام|While using' || echo '-- no allow button matched'
    sleep 6 ;;
esac
r "pm grant $PKG android.permission.READ_MEDIA_VIDEO" >/dev/null 2>&1
r "pm grant $PKG android.permission.READ_MEDIA_IMAGES" >/dev/null 2>&1
r "pm grant $PKG android.permission.READ_EXTERNAL_STORAGE" >/dev/null 2>&1
r "appops set --uid $PKG MANAGE_EXTERNAL_STORAGE allow" >/dev/null 2>&1
launch 16
dump 02-library >/dev/null 2>&1
if ! grep -qa 'sample-aac' "$OUT/ui/02-library.xml" 2>/dev/null; then
  echo '-- the library was still empty after the grants, so it is opened once more'
  launch 16
  dump 02-library >/dev/null 2>&1
fi
echo "-- the library says: [$(texts 02-library)]"
shot 02-library
if ! grep -qa 'sample-aac' "$OUT/ui/02-library.xml" 2>/dev/null; then
  echo '-- FAIL: no clips in the library, so nothing can be played'
  echo '===== done ====='; exit 1
fi

say "4: the aac clip, measured while it plays"
if tap_match 02-library 'sample-aac' any; then
  sleep 5
  echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  echo "-- the frame counter, sample one: [$(frames_now)]"
  sample aac-1
  shot 03-aac-playing
  sleep 6
  echo "-- the frame counter, sample two, six seconds later: [$(frames_now)]"
  sample aac-2
  echo "-- the AudioTrack lines from the log while the aac clip played:"
  r "logcat -d -v brief" | grep -aiE 'AudioTrack|AudioFlinger|audio_hw|offload' | tail -25 | sed 's/^/   /'
else
  echo '-- NOT MEASURED: the aac card could not be tapped'
fi

say "5: the ac3 clip, measured the same way"
launch 16
dump 05-library >/dev/null 2>&1
if ! grep -qa 'sample-ac3' "$OUT/ui/05-library.xml" 2>/dev/null; then launch 16; dump 05-library >/dev/null 2>&1; fi
if tap_match 05-library 'sample-ac3' any; then
  sleep 5
  echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  echo "-- the frame counter, sample one: [$(frames_now)]"
  sample ac3-1
  shot 06-ac3-playing
  sleep 6
  echo "-- the frame counter, sample two, six seconds later: [$(frames_now)]"
  sample ac3-2
  echo "-- the AudioTrack lines from the log while the ac3 clip played:"
  r "logcat -d -v brief" | grep -aiE 'AudioTrack|AudioFlinger|audio_hw|offload|ac3|eac3' | tail -30 | sed 's/^/   /'
else
  echo '-- NOT MEASURED: the ac3 card could not be tapped'
fi

say "6: what this run saw"
for l in 01b-permission 02-library 03-aac-playing 06-ac3-playing; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- the app process at the end: [$(r pidof $PKG)]"
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | grep -a "$PKG" | tail -6 | tr '\n' '|' | head -c 500)]"
r "am force-stop $PKG" >/dev/null 2>&1
echo '===== done ====='
