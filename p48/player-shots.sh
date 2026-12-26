#!/usr/bin/env bash
# Put the freshly built app on the emulator and photograph what it actually shows.
#
# Written for the Vudzy Player source handoff (library + player), but it never assumes a screen exists:
# every tap is a label read out of the live dump, and a screen that is not there is reported as
# NOT MEASURED instead of being guessed at. No BACK key is pressed - the app is relaunched instead,
# the way a person would reopen it.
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

say "0: the device and the apk"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
echo "-- screen: [$(r wm size | tr '\n' ' ')] [$(r wm density | tr '\n' ' ')]"
echo "-- apk: $(stat -c %s "$APK" 2>/dev/null || echo missing) bytes sha256=$(sha256sum "$APK" 2>/dev/null | cut -d' ' -f1)"
if [ -z "$PKG" ]; then
  AAPT=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1)
  [ -n "$AAPT" ] && PKG=$("$AAPT" dump badging "$APK" 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p")
fi
[ -z "$PKG" ] && { echo '-- FAIL: the package name could not be read from the apk'; exit 1; }
echo "-- package: $PKG"

say "1: two real videos on the device, so the library has something to list"
if command -v ffmpeg >/dev/null 2>&1; then
  ffmpeg -y -loglevel error -f lavfi -i testsrc=duration=20:size=1920x1080:rate=30 -f lavfi -i sine=frequency=440:duration=20 \
    -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -shortest /tmp/ci/fixture.mp4 2>&1 | tail -1
  ffmpeg -y -loglevel error -f lavfi -i "color=c=0x1E5AA8:duration=20:size=1920x1080:rate=30,drawtext=text='second clip':fontcolor=white:fontsize=64:x=80:y=480" \
    -c:v libx264 -preset veryfast -pix_fmt yuv420p /tmp/ci/second.mp4 2>&1 | tail -1
  ffmpeg -y -loglevel error -f lavfi -i "color=c=0x8A1E5A:duration=20:size=1920x1080:rate=30,drawtext=text='AC3 audio':fontcolor=white:fontsize=64:x=80:y=480" \
    -f lavfi -i sine=frequency=440:duration=20 -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a ac3 -b:a 192k -shortest /tmp/ci/ac3clip.mp4 2>&1 | tail -1
  for v in fixture second ac3clip; do
    adb push "/tmp/ci/$v.mp4" "/sdcard/Movies/$v.mp4" >/dev/null 2>&1 \
      && echo "-- /sdcard/Movies/$v.mp4 pushed ($(stat -c %s /tmp/ci/$v.mp4) bytes)" \
      || echo "-- the $v video would not push"
    r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/$v.mp4" >/dev/null 2>&1
  done
  r "content query --uri content://media/external/video/media --projection _display_name" 2>/dev/null | head -5
else
  echo '-- NOT MEASURED: no ffmpeg on the runner, so no test video could be made'
fi

say "2: install, and the first thing a person sees"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r "$APK" 2>&1 | tr -d '\r' | tail -2
echo "-- installed versionCode=$(r dumpsys package "$PKG" | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)"
launch 16
echo "-- the window: $(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')"
echo "-- the app process: [$(r pidof $PKG)]"
dump 01-first && echo "-- the first screen says: [$(texts 01-first)]"
shot 01-first

say "3: the library, with the permission actually granted"
r "pm grant $PKG android.permission.READ_MEDIA_VIDEO"
r "pm grant $PKG android.permission.READ_EXTERNAL_STORAGE" >/dev/null 2>&1
echo "-- granted: [$(r dumpsys package "$PKG" | grep -m3 -E 'READ_MEDIA_VIDEO|READ_EXTERNAL_STORAGE' | tr -s ' ' | tr '\n' ' ')]"
launch 16
dump 02-library && echo "-- the library says: [$(texts 02-library)]"
shot 02-library

say "4: the toolbar menu (this app has no settings screen; this is what it has)"
tap_match 02-library 'More options|overflow|خيارات|المزيد' && { sleep 3; dump 03-menu && echo "-- the menu says: [$(texts 03-menu)]"; shot 03-menu; }

say "5: a video playing"
launch 16
dump 05-list >/dev/null 2>&1
if tap_match 05-list 'fixture|\.mp4' ; then
  sleep 4; dump 04-player && echo "-- the player says: [$(texts 04-player)] desc: [$(descs 04-player)]"
  shot 04-player
  sleep 8
  dump 04b-player && echo "-- the player 8s later says: [$(texts 04b-player)]"
  shot 04b-player-later
else
  echo '-- NOT MEASURED: nothing in the list could be opened'
fi

say "6: the other language"
launch 16
dump 06-home >/dev/null 2>&1
if tap_match 06-home 'More options|overflow|خيارات|المزيد'; then
  sleep 3; dump 06-menu >/dev/null 2>&1
  if tap_match 06-menu 'English|العربية|^ar$|^en$'; then
    sleep 8; dump 06-library-other && echo "-- after the switch it says: [$(texts 06-library-other)]"
    shot 06-library-other
  fi
fi

say "7: what this run saw"
for l in 01-first 02-library 03-menu 04-player 04b-player-later 06-library-other; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- the app process at the end: [$(r pidof $PKG)]"
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -6 | tr '\n' '|' | head -c 600)]"
echo '-- the crash buffer, if anything is in it:'
r "logcat -b crash -d -v threadtime" | tail -30
r "am force-stop $PKG" >/dev/null 2>&1
echo '===== done ====='
