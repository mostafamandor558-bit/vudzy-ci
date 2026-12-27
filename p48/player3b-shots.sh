#!/usr/bin/env bash
# Put the freshly built app on the emulator and photograph what it actually shows.
#
# Written for the Vudzy Player 3 handoffs (the all-files-access build). It never assumes a screen exists: every tap is a label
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

say "2: install, and the all-files-access screen this app asks for"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
INSTALL=$(adb install -r "$APK" 2>&1 | tr -d '\r'); echo "$INSTALL" | tail -3
if ! echo "$INSTALL" | grep -q '^Success'; then
  echo "-- FAIL: the apk did not install, so there is nothing to photograph"
  echo "-- the apk was: $(stat -c %s "$APK") bytes sha256=$(sha256sum "$APK" | cut -d' ' -f1)"
  exit 1
fi
echo "-- installed versionCode=$(r dumpsys package "$PKG" | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)"
echo "-- the dangerous permissions it declares:"
r "dumpsys package $PKG" | grep -oE 'MANAGE_EXTERNAL_STORAGE|READ_MEDIA_[A-Z]+|READ_EXTERNAL_STORAGE|WRITE_EXTERNAL_STORAGE' | sort -u | sed 's/^/   /'

launch 16
FOCUS=$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')
echo "-- the window: $FOCUS"
case "$FOCUS" in
  *"$PKG"*) ;;
  *ermission*|*GrantPermissions*)
    echo '-- a runtime permission dialog came up, which is itself a screen he will meet'
    dump 01b-permission && echo "-- the dialog says: [$(texts 01b-permission)]"; shot 01b-permission
    tap_match 01b-permission 'السماح|Allow|موافق|أثناء استخدام|While using' || echo '-- no allow button matched'
    sleep 5
    FOCUS=$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')
    echo "-- the window after allowing: $FOCUS"
    case "$FOCUS" in
      *"$PKG"*) ;;
      *) echo "-- FAIL: the app is not in front after the permission dialog: $FOCUS"; exit 1 ;;
    esac ;;
  *) echo "-- FAIL: the app is not in front after launch, the window is: $FOCUS"; exit 1 ;;
esac
dump 01-first && echo "-- the first screen says: [$(texts 01-first)]"
shot 01-first

say "3: the all-files-access screen, the way he will meet it"
r "am start -a android.settings.MANAGE_APP_ALL_FILES_ACCESS_PERMISSION -d package:$PKG" >/dev/null 2>&1
sleep 6
dump 02-allfiles && echo "-- that screen says: [$(texts 02-allfiles)] desc: [$(descs 02-allfiles)]"
shot 02-allfiles
if tap_match 02-allfiles 'Switch' any; then
  sleep 4; dump 02b-allfiles-after && echo "-- after tapping the switch: [$(texts 02b-allfiles-after)]"; shot 02b-allfiles-after
else
  echo '-- no switch node was in that screen dump'
fi
echo "-- the grant as the system records it: [$(r appops get $PKG MANAGE_EXTERNAL_STORAGE | tr -s ' ')]"
r "appops set --uid $PKG MANAGE_EXTERNAL_STORAGE allow" >/dev/null 2>&1
r "pm grant $PKG android.permission.READ_MEDIA_VIDEO" >/dev/null 2>&1
r "pm grant $PKG android.permission.READ_MEDIA_IMAGES" >/dev/null 2>&1
r "pm grant $PKG android.permission.READ_EXTERNAL_STORAGE" >/dev/null 2>&1
echo "-- granted now: [$(r appops get $PKG MANAGE_EXTERNAL_STORAGE | tr -s ' ')]"

say "4: the library"
launch 18
dump 03-library && echo "-- the library says: [$(texts 03-library)]"
shot 03-library


say "5: the player, opened by tapping the card - first the aac clip"
open_card() { # $1 = label of the dump holding the library, $2 = the card name
  local lab=$1 card=$2
  if ! tap_match "$lab" "^${card}$" any; then
    echo "-- FAIL: the $card card could not be tapped in the library"
    return 1
  fi
  sleep 9
  local f; f=$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')
  echo "-- the window after tapping $card: $f"
  case "$f" in
    *Player*|*player*) return 0 ;;
  esac
  echo "-- the card tap did not land on the player; it stayed on: $f"
  return 1
}
launch 18
dump 03-library >/dev/null 2>&1
if open_card 03-library sample-aac; then
  dump 05-player-aac && echo "-- the aac player says: [$(texts 05-player-aac)]"; shot 05-player-aac
  echo "-- after a tap for the controls:"
  adb shell input tap 540 960 >/dev/null 2>&1; sleep 1; shot 05b-player-aac-tap
  echo "-- the decoders the player picked for aac: [$(r logcat -d -v brief | grep -aiE 'MediaCodec|ccodec|AudioTrack|ac3|aac' | tail -12 | tr '\n' '|' | head -c 900)]"
else
  echo '-- NOT MEASURED: the aac player never opened from the card'
  adb shell am start -a android.intent.action.VIEW -d "file:///sdcard/Movies/sample-aac.mp4" -t "video/*" -n "$PKG/.PlayerActivity" >/dev/null 2>&1
  sleep 10
  echo "-- FALLBACK ONLY, the outside intent, not the card tap: $(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')"
  dump 05x-player-aac-intent && echo "-- that player says: [$(texts 05x-player-aac-intent)]"; shot 05x-player-aac-intent
fi

say "6: the same card route for the ac3 clip"
launch 18
dump 06-library >/dev/null 2>&1
if open_card 06-library sample-ac3; then
  dump 06-player-ac3 && echo "-- the ac3 player says: [$(texts 06-player-ac3)]"; shot 06-player-ac3
  adb shell input tap 540 960 >/dev/null 2>&1; sleep 1; shot 06b-player-ac3-tap
  echo "-- the decoders the player picked for ac3: [$(r logcat -d -v brief | grep -aiE 'MediaCodec|ccodec|AudioTrack|ac3|eac3' | tail -12 | tr '\n' '|' | head -c 900)]"
else
  echo '-- NOT MEASURED: the ac3 player never opened from the card'
  adb shell am start -a android.intent.action.VIEW -d "file:///sdcard/Movies/sample-ac3.mp4" -t "video/*" -n "$PKG/.PlayerActivity" >/dev/null 2>&1
  sleep 10
  echo "-- FALLBACK ONLY, the outside intent, not the card tap: $(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')"
  dump 06x-player-ac3-intent && echo "-- that player says: [$(texts 06x-player-ac3-intent)]"; shot 06x-player-ac3-intent
fi
echo "-- every media error the log holds: [$(r logcat -d -v brief | grep -aiE 'MediaCodecRenderer|Decoder init|OMX|not supported|Unsupported|error \(' | tail -10 | tr '\n' '|' | head -c 800)]"

say "7: the three screens inside the more tab, one at a time"
inner() { # $1 = label, $2 = the row pattern, $3 = the row name for the log
  launch 14
  dump 07-home >/dev/null 2>&1
  if ! tap_match 07-home '^(المزيد|More)$'; then echo "-- NOT MEASURED: no more tab for $3"; return 1; fi
  sleep 6; dump 07-more >/dev/null 2>&1
  if tap_match 07-more "$2"; then
    sleep 7; dump "$1" && echo "-- $3 says: [$(texts "$1")]"; shot "$1"
  else
    echo "-- NOT MEASURED: no $3 row in the more tab"
  fi
}
inner 08-recycle     'سلة المحذوفات|Recycle|Trash'   'the recycle bin'
inner 09-filemanager 'مدير الملفات|File manager'      'the file manager'
inner 10-status      'حالات واتساب|WhatsApp status'  'the whatsapp status saver'
echo "-- the PIN folder is not touched: it needs a code I do not have, so it is not photographed"

say "8: what this run saw"
for l in 01-first 01b-permission 02-allfiles 03-library 05-player-aac 05b-player-aac-tap 05x-player-aac-intent 06-player-ac3 06b-player-ac3-tap 06x-player-ac3-intent 08-recycle 09-filemanager 10-status; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- the app process at the end: [$(r pidof $PKG)]"
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -6 | tr '\n' '|' | head -c 600)]"
echo '-- the crash buffer, if anything is in it:'
r "logcat -b crash -d -v threadtime" | tail -30
r "am force-stop $PKG" >/dev/null 2>&1
echo '===== done ====='
