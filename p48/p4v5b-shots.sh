#!/usr/bin/env bash
# The permission fix, the library pass, and the controls on a clip that cannot end during them.
#
# The library used to come up empty because it was read once, before the grant landed. This walk never
# pre-grants anything: it installs, opens the app, grants through the dialog the way a person would, and
# photographs the library without restarting the app. An empty library at that point is the answer.
#
# The controls are then tested on the nine-minute clip, photographed from the first second in a burst,
# because a twelve-second clip ends before a tap can be told apart from the end-of-playback rule.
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

say "1: the clips"
for v in sample-aac sample-ac3; do
  [ -s "/tmp/ci/$v.mp4" ] || { echo "-- $v.mp4 is not in the artifact"; continue; }
  adb push "/tmp/ci/$v.mp4" "/sdcard/Movies/$v.mp4" >/dev/null 2>&1 \
    && echo "-- /sdcard/Movies/$v.mp4 pushed ($(stat -c %s /tmp/ci/$v.mp4) bytes)" || echo "-- $v.mp4 would not push"
  r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/$v.mp4" >/dev/null 2>&1
done
echo "-- the long clip the controls test needs: [$(r "ls -l /sdcard/Movies" | tr '\n' ' ' | head -c 300)]"

say "2: install, then the permission the way a person meets it - nothing pre-granted"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
INSTALL=$(adb install -r "$APK" 2>&1 | tr -d '\r'); echo "$INSTALL" | tail -2
if ! echo "$INSTALL" | grep -q '^Success'; then echo '-- FAIL: the apk did not install'; exit 1; fi
echo "-- installed versionCode=$(r dumpsys package "$PKG" | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)"
echo "-- the grant before anything ran: [$(r dumpsys package $PKG | grep -m1 'READ_MEDIA_VIDEO: granted' | tr -s ' ')]"
launch 16
FOCUS=$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')
echo "-- the window: $FOCUS"
GRANTED_BY_DIALOG=0
case "$FOCUS" in
  *ermission*|*GrantPermissions*)
    dump 01a-permission && echo "-- the dialog says: [$(texts 01a-permission)]"; shot 01a-permission
    if tap_match 01a-permission 'السماح|Allow|موافق|أثناء استخدام|While using'; then GRANTED_BY_DIALOG=1; fi
    sleep 10 ;;
  *) echo "-- no permission dialog came up; the app went straight to: $FOCUS" ;;
esac
echo "-- the grant now: [$(r dumpsys package $PKG | grep -m1 'READ_MEDIA_VIDEO: granted' | tr -s ' ')]"
echo "-- the window after allowing: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"

say "3: the library, photographed without restarting the app"
dump 02-library && echo "-- the library says: [$(texts 02-library)] desc: [$(descs 02-library)]"
shot 02-library
FILLED=0
grep -qa 'sample-aac' "$OUT/ui/02-library.xml" 2>/dev/null && FILLED=1
if [ "$GRANTED_BY_DIALOG" = 1 ] && [ "$FILLED" = 1 ]; then
  echo '-- THE FIX HOLDS: the library filled in after the dialog grant, with no restart'
elif [ "$GRANTED_BY_DIALOG" = 1 ]; then
  echo '-- THE FIX DID NOT HOLD: the library is still empty after the dialog grant, no restart'
  echo '-- the log around the media query:'
  r "logcat -d -v brief" | grep -aiE 'MediaStore|MediaProvider|content://media|READ_MEDIA|SecurityException|Permission Denial|LibraryViewModel|IllegalState' | tail -40 | sed 's/^/   /'
  echo "-- the raw process log for the app:"
  r "logcat -d -v brief" | grep -aiE "$PKG" | tail -40 | sed 's/^/   /'
fi

say "4: the library pass - the row sheet, the delete confirmation, and two rows ticked"
if [ "$FILLED" = 0 ]; then
  echo '-- the library had no rows, so it is opened once more to run the pass itself'
  launch 16
  dump 03-library >/dev/null 2>&1
else
  cp "$OUT/ui/02-library.xml" "$OUT/ui/03-library.xml" 2>/dev/null
fi
echo "-- the rows on screen: [$(texts 03-library)] desc: [$(descs 03-library)]"
ROW=$(python3 - "$OUT/ui/03-library.xml" 'sample-aac' <<'PYR'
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
  dump 04-sheet && echo "-- the sheet says: [$(texts 04-sheet)] desc: [$(descs 04-sheet)]"; shot 04-sheet
  if tap_match 04-sheet 'حذف|Delete' any; then
    sleep 3
    dump 04b-confirm && echo "-- the confirmation says: [$(texts 04b-confirm)] desc: [$(descs 04b-confirm)]"; shot 04b-confirm
    tap_match 04b-confirm 'إلغاء|Cancel|لا|No' >/dev/null 2>&1
    sleep 3
  else
    echo '-- no delete item in the sheet'
  fi
else
  echo '-- NOT MEASURED: no row matching sample-aac to long press'
fi
launch 14
dump 05-library >/dev/null 2>&1
echo "-- the top bar: [$(descs 05-library)] [$(texts 05-library)]"
if tap_match 05-library 'Select|تحديد' any; then
  sleep 3
  dump 05b-selecting >/dev/null 2>&1
  echo "-- after Select: [$(texts 05b-selecting)] desc: [$(descs 05b-selecting)]"
  A=$(python3 - "$OUT/ui/05b-selecting.xml" 'sample-aac' <<'PYR'
import re, sys
xml=open(sys.argv[1],encoding='utf-8',errors='replace').read(); pat=sys.argv[2]; hits=[]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t=m.group(0); b=re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    for key in ('text','content-desc'):
        mm=re.search(r'\b%s="([^"]*)"'%key, t)
        if mm and pat.lower() in mm.group(1).lower():
            x1,y1,x2,y2=(int(v) for v in b.groups()); hits.append(((x2-x1)*(y2-y1),(x1+x2)//2,(y1+y2)//2)); break
if not hits: raise SystemExit(1)
hits.sort(key=lambda h:-h[0]); print('%d %d'%(hits[0][1],hits[0][2]))
PYR
)
  B=$(python3 - "$OUT/ui/05b-selecting.xml" 'sample-ac3' <<'PYR'
import re, sys
xml=open(sys.argv[1],encoding='utf-8',errors='replace').read(); pat=sys.argv[2]; hits=[]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t=m.group(0); b=re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    for key in ('text','content-desc'):
        mm=re.search(r'\b%s="([^"]*)"'%key, t)
        if mm and pat.lower() in mm.group(1).lower():
            x1,y1,x2,y2=(int(v) for v in b.groups()); hits.append(((x2-x1)*(y2-y1),(x1+x2)//2,(y1+y2)//2)); break
if not hits: raise SystemExit(1)
hits.sort(key=lambda h:-h[0]); print('%d %d'%(hits[0][1],hits[0][2]))
PYR
)
  echo "-- the two rows to tick: aac[$A] ac3[$B]"
  [ -n "$A" ] && r "input tap $A" >/dev/null 2>&1 && sleep 2
  [ -n "$B" ] && r "input tap $B" >/dev/null 2>&1 && sleep 2
  dump 05-selected && echo "-- two rows ticked: [$(texts 05-selected)] desc: [$(descs 05-selected)]"; shot 05-selected
else
  echo '-- NOT MEASURED: no Select control in the top bar'
fi

say "5: the controls, on a clip that cannot end during them, from the first second"
launch 16
dump 06-library >/dev/null 2>&1
LONG='long2'
grep -qa 'long2' "$OUT/ui/06-library.xml" 2>/dev/null || LONG=''
if [ -z "$LONG" ] && command -v ffmpeg >/dev/null 2>&1; then
  echo '-- long2 is not on this device, so a three-minute stand-in is made and used instead'
  ffmpeg -y -loglevel error -f lavfi -i testsrc2=duration=180:size=1280x720:rate=30 -f lavfi -i sine=frequency=440:duration=180 \
    -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -shortest /tmp/ci/longburst.mp4 2>&1 | tail -1
  adb push /tmp/ci/longburst.mp4 /sdcard/Movies/longburst.mp4 >/dev/null 2>&1 && echo "-- longburst.mp4 pushed ($(stat -c %s /tmp/ci/longburst.mp4) bytes)"
  r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/longburst.mp4" >/dev/null 2>&1
  launch 16
  dump 06-library >/dev/null 2>&1
  LONG='longburst'
fi
if [ -n "$LONG" ] && tap_match 06-library "$LONG" any; then
  echo "-- the tap is down; the burst starts now, before anything else reads the screen"
  burst 07open 6 1
  dump 07a-player && echo "-- the player says: [$(texts 07a-player)] desc: [$(descs 07a-player)]"
  sleep 6
  echo "-- the window before the tap: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  adb shell input tap 540 540 >/dev/null 2>&1
  burst 08tap 4 1
  dump 08a-player && echo "-- after the tap the player says: [$(texts 08a-player)] desc: [$(descs 08a-player)]"
else
  echo '-- NOT MEASURED: no long clip to open for the controls test'
fi

say "6: what this run saw"
for l in 01a-permission 02-library 04-sheet 04b-confirm 05-selected 07open1 07open2 07open3 07open4 07open5 07open6 08tap1 08tap2 08tap3 08tap4; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- the app process at the end: [$(r pidof $PKG)]"
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | grep -a "$PKG" | tail -6 | tr '\n' '|' | head -c 600)]"
echo '-- the crash buffer for the app, if anything is in it:'
r "logcat -b crash -d -v threadtime" | grep -a "$PKG" | tail -20
r "am force-stop $PKG" >/dev/null 2>&1
echo '===== done ====='
