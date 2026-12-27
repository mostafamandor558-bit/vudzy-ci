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
echo "-- the apk carries these native libraries and this recipe:"
unzip -l "$APK" 2>/dev/null | grep -aE 'libffmpegJNI|ffmpeg-lgpl-recipe|\.so$' | sed 's/^/   /'
echo "-- the recipe as it is named inside the apk: [$(unzip -l "$APK" 2>/dev/null | grep -ao 'assets/ffmpeg-lgpl-recipe[^ ]*' | head -2 | tr '\n' ' ')]"

say "1: the clips, taken from ci/ of the private repo"
mkdir -p /tmp/ci
fetch_clip() { # $1 = name in ci/, $2 = name on the device
  local src=$1 dst=$2
  if [ ! -s "/tmp/ci/$dst" ]; then
    curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:-}" \
      -o "/tmp/ci/$dst" "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/$src" 2>/dev/null
  fi
  if [ -s "/tmp/ci/$dst" ]; then
    echo "-- fetched $src as $dst ($(stat -c %s /tmp/ci/$dst) bytes)"
    adb push "/tmp/ci/$dst" "/sdcard/Movies/$dst" >/dev/null 2>&1
    r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/$dst" >/dev/null 2>&1
  else
    echo "-- NOT FETCHED $src: the run has no copy and the token refused"
  fi
}
fetch_clip sample-aac.mp4 sample-aac.mp4
fetch_clip sample-ac3.mp4 sample-ac3.mp4
fetch_clip sample-eac3.mp4 sample-eac3.mp4
fetch_clip sample-dts.mkv sample-dts.mkv
for v in sample-eac3 sample-dts; do
  if [ -s "/tmp/ci/$v.mp4" ] || [ -s "/tmp/ci/$v.mkv" ]; then
    echo "-- $v is on the device"
  else
    echo "-- NOT MEASURED: $v never reached the device"
  fi
done
echo "-- what the device holds: [$(r "ls /sdcard/Movies" | tr '\n' ' ')]"

say "2: install, and the permission the way a person meets it"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
INSTALL=$(adb install -r "$APK" 2>&1 | tr -d '\r'); echo "$INSTALL" | tail -2
if ! echo "$INSTALL" | grep -q '^Success'; then echo '-- FAIL: the apk did not install'; exit 1; fi
echo "-- installed versionCode=$(r dumpsys package "$PKG" | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)"
launch 16
FOCUS=$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')
echo "-- the window: $FOCUS"
case "$FOCUS" in
  *ermission*|*GrantPermissions*)
    dump 01a-permission && echo "-- the dialog says: [$(texts 01a-permission)]"; shot 01a-permission
    tap_match 01a-permission 'السماح|Allow|موافق|أثناء استخدام|While using' || echo '-- no allow button matched'
    sleep 9 ;;
esac
echo "-- the grants now: [$(r dumpsys package $PKG | grep -E 'READ_MEDIA_(VIDEO|AUDIO): granted' | tr '\n' ' ')]"
r "pm grant $PKG android.permission.READ_MEDIA_VIDEO" >/dev/null 2>&1
r "pm grant $PKG android.permission.READ_MEDIA_AUDIO" >/dev/null 2>&1
r "pm grant $PKG android.permission.READ_EXTERNAL_STORAGE" >/dev/null 2>&1
launch 16
dump 02-library >/dev/null 2>&1
if ! grep -qa 'sample-aac' "$OUT/ui/02-library.xml" 2>/dev/null; then
  echo '-- the library was empty after the grant, so it is opened once more'
  launch 16
  dump 02-library >/dev/null 2>&1
fi
echo "-- the library says: [$(texts 02-library)]"
shot 02-library

say "3: each clip, measured twice six seconds apart"
measure() { # $1 = label, $2 = the card name
  local lab=$1 card=$2
  launch 16
  dump "m-$lab" >/dev/null 2>&1
  if ! tap_match "m-$lab" "$card" any; then echo "-- NOT MEASURED: the $card card could not be tapped"; return 1; fi
  sleep 5
  echo "-- [$lab] the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  echo "-- [$lab] sample one: [$(frames_now)]"
  r "dumpsys media.audio_flinger" | grep -aA 5 'Tracks of which' | head -16 | sed "s/^/     /"
  r "dumpsys audio" | grep -aA 6 'STREAM_MUSIC' | head -8 | sed "s/^/     /"
  shot "03-$lab"
  sleep 6
  echo "-- [$lab] sample two, six seconds later: [$(frames_now)]"
  r "dumpsys media.audio_flinger" | grep -aA 5 'Tracks of which' | head -16 | sed "s/^/     /"
  echo "-- [$lab] the ffmpeg and audio lines in the log:"
  r "logcat -d -v brief" | grep -aiE 'ffmpeg|Ffmpeg|ac3|eac3|dca|AudioTrack|CCodec' | tail -12 | sed 's/^/     /'
}
measure aac sample-aac
measure ac3 sample-ac3
measure eac3 sample-eac3
measure dts sample-dts

say "3: the settings screen scrolled to its end, and the about screen"
launch 14
dump 05-home >/dev/null 2>&1
if tap_match 05-home 'More options|خيارات|المزيد' any; then
  sleep 4
  dump 06b-menu && echo "-- the library menu: [$(texts 06b-menu)] desc: [$(descs 06b-menu)]"
  if tap_match 06b-menu 'Player settings|إعدادات المشغل|إعدادات' any; then
    sleep 6
    dump 06-settings && echo "-- the settings as first shown: [$(texts 06-settings)]"
    shot 06-settings
    for i in 1 2 3; do
      adb shell input swipe 540 1600 540 500 300 >/dev/null 2>&1; sleep 2
    done
    dump 06c-settings-bottom && echo "-- the settings scrolled to the bottom: [$(texts 06c-settings-bottom)] desc: [$(descs 06c-settings-bottom)]"
    shot 06c-settings-bottom
    if tap_match 06c-settings-bottom 'About|حول|Licen|التراخيص' any; then
      sleep 5
      dump 07-about && echo "-- about says: [$(texts 07-about)] desc: [$(descs 07-about)]"; shot 07-about
    else
      echo '-- the about row was not on screen even after the scroll'
    fi
  else
    echo '-- no settings row inside the library menu'
  fi
else
  echo '-- NOT MEASURED: the library overflow could not be tapped'
fi

say "5: what this run saw"
for l in 01a-permission 02-library 03-aac 03-ac3 03-eac3 03-dts 06-settings 07-about; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- the app process at the end: [$(r pidof $PKG)]"
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '-- the crash buffer:'
r "logcat -b crash -d -v threadtime" | tail -20 | sed 's/^/   /'
r "am force-stop $PKG" >/dev/null 2>&1
say "6: the apk itself, byte for byte"
echo "-- apk: $(stat -c %s "$APK" 2>/dev/null || echo missing) bytes sha256=$(sha256sum "$APK" 2>/dev/null | cut -d' ' -f1)"
echo "-- the recipe and the libs inside it:"
unzip -l "$APK" 2>/dev/null | grep -aE 'libffmpegJNI|recipe' | sed 's/^/   /'
base64 -w0 "$APK" | fold -w 200 | sed 's/^/B64APK /'
echo
echo '===== done ====='
