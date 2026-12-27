#!/usr/bin/env bash
# Put the freshly built app on the emulator and photograph what it actually shows.
#
# Written for the Vudzy Player 4 v4 library handoff: the row sheet and multi-select. It never assumes a screen exists: every tap is a label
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
hits = []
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
            hits.append(((x2 - x1) * (y2 - y1), (x1 + x2) // 2, (y1 + y2) // 2, lab.strip()))
            break
if not hits:
    raise SystemExit(1)
hits.sort(key=lambda h: -h[0])
area, cx, cy, lab = hits[0]
print('%d %d|%s' % (cx, cy, lab))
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
if [ -s /tmp/ci/sample-aac.mp4 ] && [ -s /tmp/ci/sample-ac3.mp4 ]; then
  echo '-- both clips came with the artifact'
elif [ -n "${VUDZY_RW_TOKEN:-}" ]; then
  fetch_clip sample-aac.mp4 sample-aac.mp4 sample-aac-7f31c8fc.mp4
  fetch_clip sample-ac3.mp4 sample-ac3.mp4 sample-ac3-b0bc6ea3.mp4
else
  echo '-- no clips in the artifact and no token to fetch them'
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
launch 16
FOCUS=$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')
echo "-- the window: $FOCUS"
case "$FOCUS" in
  *"$PKG"*) ;;
  *ermission*|*GrantPermissions*)
    echo '-- a runtime permission dialog came up, which is itself a screen a person meets'
    dump 01b-permission && echo "-- the dialog says: [$(texts 01b-permission)]"; shot 01b-permission
    tap_match 01b-permission 'Allow|السماح|موافق' || echo '-- no allow button matched'
    sleep 5 ;;
  *) echo "-- FAIL: the app is not in front after launch: $FOCUS"; exit 1 ;;
esac
# The list is read once, when the screen opens; a library that was built before the permission was
# granted stays empty until the app is opened again. So the grants are made, the app is reopened, and
# the list is only believed once a card is actually in it.
r "pm grant $PKG android.permission.READ_MEDIA_VIDEO" >/dev/null 2>&1
r "pm grant $PKG android.permission.READ_MEDIA_IMAGES" >/dev/null 2>&1
r "pm grant $PKG android.permission.READ_EXTERNAL_STORAGE" >/dev/null 2>&1
echo "-- the grants as the system records them: [$(r dumpsys package $PKG | grep -m1 -A0 'READ_MEDIA_VIDEO: granted' | tr -s ' ')]"
echo "-- what MediaStore holds: [$(r content query --uri content://media/external/video/media --projection _display_name 2>/dev/null | tr '\n' ' ' | head -c 300)]"
launch 16
dump 01-library >/dev/null 2>&1
if ! grep -qa 'sample-aac' "$OUT/ui/01-library.xml" 2>/dev/null; then
  echo "-- the library was still empty after the grants, so it is opened once more"
  launch 16
  dump 01-library >/dev/null 2>&1
fi
echo "-- the library says: [$(texts 01-library)] desc: [$(descs 01-library)]"
shot 01-library
if ! grep -qa 'sample-aac' "$OUT/ui/01-library.xml" 2>/dev/null; then
  echo '-- FAIL: the library is still empty after two opens, so there is no row to press'
  echo '===== done ====='
  exit 1
fi

say "3: the row sheet - a long press on a video"
ROW=$(python3 - "$OUT/ui/01-library.xml" 'sample-aac' <<'PYR'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
pat = sys.argv[2]
hits = []
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    for key in ('text', 'content-desc'):
        mm = re.search(r'\b%s="([^"]*)"' % key, t)
        if mm and pat.lower() in mm.group(1).lower():
            x1, y1, x2, y2 = (int(v) for v in b.groups())
            hits.append(((x2-x1)*(y2-y1), (x1+x2)//2, (y1+y2)//2))
            break
if not hits: raise SystemExit(1)
hits.sort(key=lambda h: -h[0])
print('%d %d' % (hits[0][1], hits[0][2]))
PYR
)
if [ -n "$ROW" ]; then
  echo "-- long pressing at $ROW"
  r "input swipe $ROW $ROW 900" >/dev/null 2>&1
  sleep 4
  dump 02-sheet && echo "-- the sheet says: [$(texts 02-sheet)]"; shot 02-sheet
  if tap_match 02-sheet 'حذف|Delete'; then
    sleep 3; dump 02b-confirm && echo "-- the confirmation says: [$(texts 02b-confirm)]"; shot 02b-confirm
    tap_match 02b-confirm 'إلغاء|Cancel|لا|No' >/dev/null 2>&1
    sleep 2
  else
    echo '-- no delete item in the sheet'
  fi
else
  echo '-- NOT MEASURED: no row matching sample-aac to long press'
fi

say "4: multi-select with two rows ticked"
launch 14
dump 03-home >/dev/null 2>&1
if tap_match 03-home '^تحديد$|^Select$'; then
  sleep 3; dump 04-select && echo "-- after selecting mode: [$(texts 04-select)] desc: [$(descs 04-select)]"; shot 04-select
  tap_match 04-select 'sample-aac' any >/dev/null 2>&1
  sleep 2
  tap_match 04-select 'sample-ac3' any >/dev/null 2>&1
  sleep 3
  dump 05-selected && echo "-- with two ticked: [$(texts 05-selected)] desc: [$(descs 05-selected)]"; shot 05-selected
else
  echo '-- NOT MEASURED: no select control in the top bar'
fi

say "5: what this run saw"
for l in 01-library 01b-permission 02-sheet 02b-confirm 04-select 05-selected; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- the app process at the end: [$(r pidof $PKG)]"
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -6 | tr '\n' '|' | head -c 600)]"
echo '-- the crash buffer, if anything is in it:'
r "logcat -b crash -d -v threadtime" | tail -30
r "am force-stop $PKG" >/dev/null 2>&1
echo '===== done ====='
