#!/usr/bin/env bash
# Put the freshly built app on the emulator and photograph what it actually shows.
#
# Written for the Vudzy Player step4 handoff: background playback and outside intents. It never assumes a screen exists: every tap is a label
# read out of the live dump, and a screen that is not there is reported as NOT MEASURED instead of being
# guessed at. No BACK key is pressed - the app is relaunched instead, the way a person would reopen it.
#
# The two sample clips (AAC and AC3) come from ci/ of the private repo when a token is present, so the
# picture is made from the builder's own files and not from anything this rig invented. Without a token
# it falls back to generated clips so the library is never empty.
set -uo pipefail

OUT=/tmp/ci
PKG=${APP_PACKAGE:-}
APK=$OUT/app.apk
mkdir -p "$OUT/ui" "$OUT/shots"

say() { echo; echo "===== $* ====="; }
r() { adb shell "$@" 2>/dev/null | tr -d '\r'; }

shot() {
  local lab=$1 f="$OUT/shots/$1.png" i sz
  for i in 1 2 3; do
    adb shell screencap -p /sdcard/s.png >/dev/null 2>&1
    adb pull /sdcard/s.png "$f" >/dev/null 2>&1 || adb exec-out screencap -p > "$f" 2>/dev/null
    sz=$(stat -c %s "$f" 2>/dev/null || echo 0); [ "${sz:-0}" -gt 60000 ] && break
    sleep 4
  done
  if [ -s "$f" ]; then
    echo "-- shot $lab: $(stat -c %s "$f") bytes"
    echo "-- B64 $lab begin $(stat -c %s "$f") bytes"
    base64 -w 0 "$f" | fold -w 200 | sed "s/^/B64 $lab /"
    echo; echo "-- B64 $lab end"
  else
    echo "-- shot $lab: NOT MEASURED, screencap wrote nothing"
  fi
}

dump() {
  local lab=$1 i
  for i in 1 2 3 4; do
    adb shell uiautomator dump /sdcard/d.xml >/dev/null 2>&1
    adb pull /sdcard/d.xml "$OUT/ui/$lab.xml" >/dev/null 2>&1
    if [ -s "$OUT/ui/$lab.xml" ] && grep -qa '<node' "$OUT/ui/$lab.xml"; then
      echo "-- dump $lab: $(grep -ao '<node' "$OUT/ui/$lab.xml" | wc -l) nodes"; return 0
    fi
    sleep 3
  done
  echo "-- dump $lab: FAILED"; return 1
}

texts() { [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  grep -ao 'text="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^text="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'; }

descs() { [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  grep -ao 'content-desc="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^content-desc="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'; }

# Tap the first node whose text or content-desc matches the regex (and is clickable, unless told otherwise).
tap_match() {
  local lab=$1 pat=$2 anyclick=${3:-clickable}
  local xy
  xy=$(python3 - "$OUT/ui/$lab.xml" "$pat" "$anyclick" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
pat = re.compile(sys.argv[2], re.I)
need_click = sys.argv[3] == 'clickable'
skip = {'back', 'رجوع'}
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if need_click and 'clickable="true"' not in t: continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    labels = []
    for key in ('text', 'content-desc'):
        mm = re.search(r'\b%s="([^"]*)"' % key, t)
        if mm: labels.append(mm.group(1))
    for lab in labels:
        if lab and lab.strip() and lab.strip().lower() not in skip and pat.search(lab):
            x1, y1, x2, y2 = (int(v) for v in b.groups())
            print('%d %d|%s' % ((x1 + x2) // 2, (y1 + y2) // 2, lab.strip())); raise SystemExit(0)
raise SystemExit(1)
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

say "0: the device, the gate, and the apk"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
sleep 3
GOT=$(r wm size | grep -oE '[0-9]+x[0-9]+' | tail -1)
DEN=$(r wm density | grep -oE '[0-9]+' | tail -1)
echo "-- resolution gate: wm size=$GOT density=$DEN"
echo "-- screen: [$(r wm size | tr '\n' ' ')] [$(r wm density | tr '\n' ' ')]"
if [ "$GOT" != "1080x1920" ]; then
  echo "-- FAIL: the emulator reports [$GOT] at [$DEN], not 1080x1920 at 420"
  exit 1
fi
echo "-- apk: $(stat -c %s "$APK" 2>/dev/null || echo missing) bytes sha256=$(sha256sum "$APK" 2>/dev/null | cut -d' ' -f1)"
if [ -z "$PKG" ]; then
  AAPT=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1)
  [ -n "$AAPT" ] && PKG=$("$AAPT" dump badging "$APK" 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p")
fi
[ -z "$PKG" ] && { echo '-- FAIL: the package name could not be read from the apk and none was given'; exit 1; }
echo "-- package: $PKG"

say "1: the clips on the device, so the library has something to list"
fetch_clip() { # $1 = local name, then the remote names to try in order
  local local_name=$1; shift
  local cand
  for cand in "$@"; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:-}" \
        -o "/tmp/ci/$local_name" "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/$cand" 2>/dev/null; then
      echo "-- got ci/$cand as $local_name ($(stat -c %s /tmp/ci/$local_name) bytes)"; return 0
    fi
  done
  echo "-- none of these could be fetched for $local_name: $*"; return 1
}
if [ -n "${VUDZY_RW_TOKEN:-}" ]; then
  fetch_clip sample-aac.mp4 sample-aac.mp4 sample-aac-7f31c8fc.mp4
  fetch_clip sample-ac3.mp4 sample-ac3.mp4 sample-ac3-b0bc6ea3.mp4
else
  echo '-- no token in the emulator job, so the builder clips cannot be fetched'
fi
if command -v ffmpeg >/dev/null 2>&1; then
  if [ ! -s /tmp/ci/sample-aac.mp4 ]; then
    echo '-- making a stand-in for the aac clip'
    ffmpeg -y -loglevel error -f lavfi -i testsrc=duration=20:size=1280x720:rate=30 -f lavfi -i sine=frequency=440:duration=20 \
      -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -shortest /tmp/ci/sample-aac.mp4 2>&1 | tail -1
  fi
  if [ ! -s /tmp/ci/sample-ac3.mp4 ]; then
    echo '-- making a stand-in for the ac3 clip'
    ffmpeg -y -loglevel error -f lavfi -i "color=c=0x8A1E5A:duration=20:size=1280x720:rate=30" \
      -f lavfi -i sine=frequency=440:duration=20 -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a ac3 -b:a 192k -shortest /tmp/ci/sample-ac3.mp4 2>&1 | tail -1
  fi
fi
for v in sample-aac sample-ac3; do
  [ -s "/tmp/ci/$v.mp4" ] || { echo "-- $v.mp4 is missing, not pushed"; continue; }
  adb push "/tmp/ci/$v.mp4" "/sdcard/Movies/$v.mp4" >/dev/null 2>&1 \
    && echo "-- /sdcard/Movies/$v.mp4 pushed ($(stat -c %s /tmp/ci/$v.mp4) bytes)" \
    || echo "-- $v.mp4 would not push"
  r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/$v.mp4" >/dev/null 2>&1
done
echo "-- what MediaStore holds now:"
r "content query --uri content://media/external/video/media --projection _display_name" 2>/dev/null | head -6

say "2: install, and the first thing a person sees"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
INSTALL=$(adb install -r "$APK" 2>&1 | tr -d '\r'); echo "$INSTALL" | tail -3
if ! echo "$INSTALL" | grep -q '^Success'; then
  echo "-- FAIL: the apk did not install, so there is nothing to photograph"; exit 1
fi
echo "-- installed versionCode=$(r dumpsys package "$PKG" | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)"
echo "-- the foreground service it declares: [$(r dumpsys package "$PKG" | grep -m2 -oE 'FOREGROUND_SERVICE[A-Z_]*|mediaPlayback' | sort -u | tr '\n' ' ')]"
launch 16
FOCUS=$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')
echo "-- the window: $FOCUS"
case "$FOCUS" in *"$PKG"*) ;; *) echo "-- FAIL: the app is not in front after launch: $FOCUS"; exit 1 ;; esac
dump 01-first && echo "-- the first screen says: [$(texts 01-first)]"; shot 01-first

say "3: the library"
r "pm grant $PKG android.permission.READ_MEDIA_VIDEO" >/dev/null 2>&1
r "pm grant $PKG android.permission.POST_NOTIFICATIONS" >/dev/null 2>&1
launch 16
dump 02-library && echo "-- the library says: [$(texts 02-library)]"; shot 02-library

say "4: a clip playing in the app"
if tap_match 02-library 'sample-aac|sample_aac' any; then
  sleep 6; dump 03-player && echo "-- the player says: [$(texts 03-player)]"; shot 03-player
else
  echo '-- NOT MEASURED: the aac clip is not in the list to open'
fi

say "5: background playback - home, then the notification"
echo "-- the service before leaving: [$(r dumpsys activity services "$PKG" | grep -m2 -E 'ServiceRecord|isForeground' | tr -s ' ' | tr '\n' '|')]"
r "input keyevent 3" >/dev/null 2>&1   # HOME, not BACK
sleep 6
echo "-- the window after HOME: $(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')"
echo "-- the service after HOME: [$(r dumpsys activity services "$PKG" | grep -m3 -E 'ServiceRecord|isForeground|foregroundServiceType' | tr -s ' ' | tr '\n' '|')]"
echo "-- the media notification: [$(r dumpsys notification --noredact | grep -m6 -iE "$PKG|media|playback" | tr -s ' ' | tr '\n' '|' | head -c 400)]"
r "cmd statusbar expand-notifications" >/dev/null 2>&1
sleep 4
dump 04-shade && echo "-- the shade says: [$(texts 04-shade)] desc: [$(descs 04-shade)]"; shot 04-shade
r "cmd statusbar collapse" >/dev/null 2>&1

say "6: the lock screen"
r "input keyevent 26" >/dev/null 2>&1   # power: screen off
sleep 4
r "input keyevent 26" >/dev/null 2>&1   # power: wake, which lands on the lock screen
sleep 5
echo "-- the window on the lock screen: $(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')"
dump 05-lockscreen && echo "-- the lock screen says: [$(texts 05-lockscreen)] desc: [$(descs 05-lockscreen)]"
shot 05-lockscreen
r "input swipe 540 1600 540 600 300" >/dev/null 2>&1
sleep 3
r "input keyevent 82" >/dev/null 2>&1

say "7: a video opened from outside the app"
ID=$(r "content query --uri content://media/external/video/media --projection _id:_display_name" | grep -m1 'sample-aac' | sed -E 's/.*_id=([0-9]+).*/\1/')
echo "-- the media id for sample-aac: [$ID]"
r "am force-stop $PKG" >/dev/null 2>&1
sleep 2
if [ -n "$ID" ]; then
  r "am start -a android.intent.action.VIEW -d content://media/external/video/media/$ID -t video/mp4" >/dev/null 2>&1
  sleep 9
  echo "-- the window after the VIEW intent: $(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')"
  dump 06-intent && echo "-- the app after the intent says: [$(texts 06-intent)]"; shot 06-intent
else
  echo '-- NOT MEASURED: no media id for the aac clip, so no outside intent could be sent'
fi

say "8: what this run saw"
for l in 01-first 02-library 03-player 04-shade 05-lockscreen 06-intent; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- the app process at the end: [$(r pidof $PKG)]"
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in |ForegroundServiceDidNotStartInTime' | tail -6 | tr '\n' '|' | head -c 600)]"
echo '-- the crash buffer, if anything is in it:'
r "logcat -b crash -d -v threadtime" | tail -30
r "am force-stop $PKG" >/dev/null 2>&1
echo '===== done ====='
