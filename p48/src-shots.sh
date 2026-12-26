#!/usr/bin/env bash
# Put the freshly built app on the emulator and photograph what it actually shows.
#
# The app is new, so nothing here knows its screens in advance: every tap is the label read out of the
# live dump, and a screen that is not there is reported as NOT MEASURED instead of being guessed at.
# No BACK key is ever pressed - the app is relaunched instead, the way a person would reopen it.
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
    echo "-- shot $lab: $(stat -c %s "$f") bytes (full size)"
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

tap_label() {
  local lab=$1 want=$2 xy
  xy=$(python3 - "$OUT/ui/$lab.xml" "$want" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
want = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    tx = re.search(r'\btext="([^"]*)"', t); d = re.search(r'\bcontent-desc="([^"]*)"', t)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    for lab in ((tx.group(1) if tx else ''), (d.group(1) if d else '')):
        if lab and lab.strip() == want.strip():
            x1, y1, x2, y2 = (int(v) for v in b.groups())
            print('%d %d' % ((x1 + x2) // 2, (y1 + y2) // 2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no node carries the label «$want»"; return 1; }
  echo "-- tap $xy «$want»"; adb shell input tap $xy >/dev/null 2>&1
}

# The first clickable node whose label looks like the thing asked for; prints the label or nothing.
find_label() { # $1 = dump, $2 = a python regex over the label
  python3 - "$OUT/ui/$1.xml" "$2" <<'PYF'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
pat = re.compile(sys.argv[2], re.I)
skip = {'رجوع', 'back', 'رجوع ', 'إغلاق', 'close'}
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if 'clickable="true"' not in t: continue
    tx = re.search(r'\btext="([^"]*)"', t); d = re.search(r'\bcontent-desc="([^"]*)"', t)
    for lab in ((tx.group(1) if tx else ''), (d.group(1) if d else '')):
        if lab and lab.strip() and lab.strip() not in skip and pat.search(lab):
            print(lab.strip()); raise SystemExit(0)
raise SystemExit(1)
PYF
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
[ -z "$PKG" ] && PKG=$( (command -v aapt >/dev/null && aapt dump badging "$APK" 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p") || echo "")
[ -z "$PKG" ] && { echo '-- FAIL: the package name could not be read from the apk'; exit 1; }
echo "-- package: $PKG"

# A real video on the device, so a library that lists local media has something to show.
if command -v ffmpeg >/dev/null 2>&1; then
  ffmpeg -y -loglevel error -f lavfi -i testsrc=duration=20:size=640x360:rate=25 -f lavfi -i sine=frequency=440:duration=20 \
    -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -shortest /tmp/ci/fixture.mp4 2>&1 | tail -1
  adb push /tmp/ci/fixture.mp4 /sdcard/Movies/fixture.mp4 >/dev/null 2>&1 && echo '-- a 20s test video is in /sdcard/Movies/fixture.mp4'
  r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/fixture.mp4" >/dev/null 2>&1
fi

say "1: install and first launch"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r "$APK" 2>&1 | tr -d '\r' | tail -2
echo "-- installed versionCode=$(r dumpsys package "$PKG" | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)"
launch 16
echo "-- the window: $(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')"
echo "-- the app process: [$(r pidof $PKG)]"
dump 01-launch && { echo "-- the first screen says: [$(texts 01-launch)]"; }
shot 01-launch

say "2: the library"
LIB=$(find_label 01-launch 'مكتب|فيديوهات|المكتبة|library|videos|الأخيرة|recent')
if [ -n "$LIB" ]; then
  if tap_label 01-launch "$LIB"; then sleep 8; dump 02-library && { echo "-- the library says: [$(texts 02-library)]"; }; shot 02-library; fi
else
  echo '-- no library control on the first screen; the first screen is what it is'
  cp "$OUT/ui/01-launch.xml" "$OUT/ui/02-library.xml" 2>/dev/null || true
fi

say "3: a video playing"
if [ -s "$OUT/ui/02-library.xml" ]; then
  VID=$(find_label 02-library 'fixture|\.mp4|فيديو')
  [ -z "$VID" ] && VID=$(python3 - "$OUT/ui/02-library.xml" <<'PYV'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if 'clickable="true"' not in t: continue
    tx = re.search(r'\btext="([^"]*)"', t)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not tx or not b: continue
    v = tx.group(1).strip()
    if v and len(v) > 2:
        print(v); raise SystemExit(0)
raise SystemExit(1)
PYV
)
  if [ -n "$VID" ] && tap_label 02-library "$VID"; then
    sleep 10
    dump 03-player && { echo "-- the player says: [$(texts 03-player)]"; }
    shot 03-player
    sleep 6
    shot 03b-player-later
  else
    echo '-- NOT MEASURED: nothing on the library screen could be opened as a video'
  fi
fi

say "4: the settings"
launch 12
dump 04-home >/dev/null 2>&1
SET=$(find_label 04-home 'إعداد|settings|ضبط')
if [ -n "$SET" ]; then
  if tap_label 04-home "$SET"; then sleep 8; dump 04-settings && { echo "-- the settings say: [$(texts 04-settings)]"; }; shot 04-settings; fi
else
  echo '-- NOT MEASURED: no settings control was found on the screen it opened with'
fi

say "5: one more screen"
launch 12
dump 05-home >/dev/null 2>&1
echo "-- the labels on the opening screen: [$(texts 05-home)]"
MORE=$(find_label 05-home 'معلومات|حول|about|مساعدة|help|مجلد|folders|حساب|account')
if [ -n "$MORE" ] && [ "$MORE" != "$SET" ]; then
  if tap_label 05-home "$MORE"; then sleep 8; dump 05-more && { echo "-- that screen says: [$(texts 05-more)]"; }; shot 05-more; fi
else
  echo '-- no separate extra screen was found; the opening screen is photographed twice instead'
  shot 05-again
fi

say "6: what this run saw"
for l in 01-launch 02-library 03-player 03b-player-later 04-settings 05-more 05-again; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- the app process at the end: [$(r pidof $PKG)]"
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -6 | tr '\n' '|' | head -c 600)]"
echo '-- the crash buffer, if anything is in it:'
r "logcat -b crash -d -v threadtime" | tail -30
r "am force-stop $PKG" >/dev/null 2>&1
echo '===== done ====='
