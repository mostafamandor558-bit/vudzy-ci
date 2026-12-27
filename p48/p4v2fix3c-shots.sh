#!/usr/bin/env bash
# The controls test on a clip that cannot end during it.
#
# v2fix3 promises two things about the player: the controls are visible when it opens and stay 5000ms,
# and a tap on the picture brings them back. A 12-second clip ends before the second part can be told
# apart from the end-of-playback rule, so this walk uses the nine-minute clip and photographs the very
# first second, one frame at a time, before any dump is taken.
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
    sz=$(stat -c %s "$f" 2>/dev/null || echo 0); [ "${sz:-0}" -gt 40000 ] && break
    sleep 2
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

burst() { # $1 = label prefix, $2 = frames, $3 = seconds between frames
  local pre=$1 n=$2 gap=$3 i f
  for i in $(seq 1 "$n"); do
    f="$OUT/shots/${pre}${i}.png"
    adb exec-out screencap -p > "$f" 2>/dev/null
    echo "-- burst ${pre}${i}: $(stat -c %s "$f" 2>/dev/null || echo 0) bytes at $(date +%H:%M:%S.%3N)"
    sleep "$gap"
  done
  for i in $(seq 1 "$n"); do
    f="$OUT/shots/${pre}${i}.png"
    [ -s "$f" ] && { echo "-- B64 ${pre}${i} begin $(stat -c %s "$f") bytes"; base64 -w 0 "$f" | fold -w 200 | sed "s/^/B64 ${pre}${i} /"; echo; echo "-- B64 ${pre}${i} end"; }
  done
}

dump() {
  local lab=$1 i
  for i in 1 2 3 4; do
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
descs() { [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  grep -ao 'content-desc="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^content-desc="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'; }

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
                hits.append(((x2 - x1) * (y2 - y1), (x1 + x2) // 2, (y1 + y2) // 2, lab.strip()))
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

say "0: the device, the gate, and the apk"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
sleep 3
GOT=$(r wm size | grep -oE '[0-9]+x[0-9]+' | tail -1)
DEN=$(r wm density | grep -oE '[0-9]+' | tail -1)
echo "-- resolution gate: wm size=$GOT density=$DEN"
if [ "$GOT" != "1080x1920" ]; then echo "-- FAIL: the emulator reports [$GOT] at [$DEN]"; exit 1; fi
echo "-- apk: $(stat -c %s "$APK" 2>/dev/null || echo missing) bytes sha256=$(sha256sum "$APK" 2>/dev/null | cut -d' ' -f1)"
if [ -z "$PKG" ]; then
  AAPT=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1)
  [ -n "$AAPT" ] && PKG=$("$AAPT" dump badging "$APK" 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p")
fi
[ -z "$PKG" ] && { echo '-- FAIL: no package name'; exit 1; }
echo "-- package: $PKG"

say "1: the clips, so the long one is there to play"
fetch_clip() { local local_name=$1; shift; local cand
  for cand in "$@"; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:-}" -o "/tmp/ci/$local_name" \
        "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/$cand" 2>/dev/null; then
      echo "-- got ci/$cand as $local_name ($(stat -c %s /tmp/ci/$local_name) bytes)"; return 0; fi
  done
  echo "-- none of these could be fetched for $local_name: $*"; return 1; }
if [ -s /tmp/ci/long2.mp4 ]; then echo '-- long2 came with the artifact'
elif [ -n "${VUDZY_RW_TOKEN:-}" ]; then fetch_clip long2.mp4 long2.mp4 long2-9min.mp4
else echo '-- no long2 in the artifact and no token to fetch it'; fi
for v in long2 sample-aac sample-ac3; do
  [ -s "/tmp/ci/$v.mp4" ] || continue
  adb push "/tmp/ci/$v.mp4" "/sdcard/Movies/$v.mp4" >/dev/null 2>&1 \
    && echo "-- /sdcard/Movies/$v.mp4 pushed ($(stat -c %s /tmp/ci/$v.mp4) bytes)" || echo "-- $v.mp4 would not push"
  r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/$v.mp4" >/dev/null 2>&1
done
r "content query --uri content://media/external/video/media --projection _display_name" 2>/dev/null | head -6

say "2: install"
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
    sleep 5 ;;
esac
r "pm grant $PKG android.permission.READ_MEDIA_VIDEO" >/dev/null 2>&1
r "pm grant $PKG android.permission.READ_MEDIA_IMAGES" >/dev/null 2>&1
r "pm grant $PKG android.permission.READ_EXTERNAL_STORAGE" >/dev/null 2>&1
launch 14
dump 02-library && echo "-- the library says: [$(texts 02-library)]"
shot 02-library

say "3: the nine-minute clip, photographed from the first second"
if tap_match 02-library 'long2' any; then
  echo "-- the tap is down; the burst starts now, before anything else reads the screen"
  burst 03open 6 1
  echo "-- the window: $(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')"
  dump 03a-player && echo "-- the player says: [$(texts 03a-player)] desc: [$(descs 03a-player)]"
  echo "-- the position the player reports, in the log: [$(r logcat -d -v brief | grep -aiE 'position|seek|duration' | tail -4 | tr '\n' '|' | head -c 300)]"
else
  echo '-- NOT MEASURED: long2 was not in the library'
fi

say "4: a tap in the middle of the clip, while it is still playing"
sleep 8
echo "-- before the tap: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
adb shell input tap 540 540 >/dev/null 2>&1
burst 04tap 4 1
dump 04a-player && echo "-- after the tap the player says: [$(texts 04a-player)] desc: [$(descs 04a-player)]"

say "5: what this run saw"
for l in 01b-permission 02-library 03open1 03open2 03open3 03open4 03open5 03open6 04tap1 04tap2 04tap3 04tap4; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- the app process at the end: [$(r pidof $PKG)]"
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -6 | tr '\n' '|' | head -c 600)]"
r "am force-stop $PKG" >/dev/null 2>&1
echo '===== done ====='
