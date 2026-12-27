#!/usr/bin/env bash
# Step 5 of the player handoff: the music section, the settings, the duplicate in the chooser, the controls
# window and the auto-advance default.
#
# Nothing here is assumed to exist. Every screen is found in the live dump, photographed, and reported with
# the words the screen itself printed. A screen that is not there is NOT MEASURED, and a claim that cannot
# be settled by a picture (or by the system's own state) is reported as unmeasured instead of passed.
set -uo pipefail

OUT=/tmp/ci
PKG=${APP_PACKAGE:-}
APK=$OUT/app.apk
mkdir -p "$OUT/ui" "$OUT/shots" "$OUT/music"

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

burst() { # $1 = prefix, $2 = frames, $3 = gap seconds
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

say "1: who answers for a video before anything of ours is installed"
echo "-- the vudzy packages on this device, before our install:"
r "pm list packages" | grep -ai vudzy | sed 's/^/   /'
echo "-- every activity that answers a video VIEW right now:"
r "cmd package query-activities --brief -a android.intent.action.VIEW -d content://media/external/video/media/1 -t video/mp4" | sed 's/^/   /'
echo "-- the label each vudzy package carries:"
for p in $(r "pm list packages" | sed 's/^package://' | grep -ai vudzy); do
  echo "   $p -> $(r "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER $p" | tail -1)"
done

say "2: the clips and the music"
for v in sample-aac sample-ac3; do
  [ -s "/tmp/ci/$v.mp4" ] || continue
  adb push "/tmp/ci/$v.mp4" "/sdcard/Movies/$v.mp4" >/dev/null 2>&1 && echo "-- /sdcard/Movies/$v.mp4 pushed" || echo "-- $v.mp4 would not push"
  r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/$v.mp4" >/dev/null 2>&1
done
if command -v ffmpeg >/dev/null 2>&1; then
  make_track() { # $1 file, $2 title, $3 artist, $4 album, $5 colour, $6 seconds
    ffmpeg -y -loglevel error -f lavfi -i "sine=frequency=440:duration=$6" \
      -f lavfi -i "color=c=$5:s=500x500:d=1" -map 0:a -map 1:v \
      -c:a aac -b:a 128k -c:v mjpeg -disposition:v attached_pic \
      -metadata title="$2" -metadata artist="$3" -metadata album="$4" \
      "/tmp/ci/music/$1" 2>&1 | tail -1
    echo "-- made $1: $(stat -c %s "/tmp/ci/music/$1" 2>/dev/null || echo 0) bytes, title=$2 artist=$3 album=$4"
  }
  make_track 'cairo-nights.m4a' 'Cairo Nights' 'Mostafa Mandor' 'Test Album' '0x1F3B73' 45
  make_track 'nile-drive.m4a' 'Nile Drive' 'Mostafa Mandor' 'Test Album' '0xB35C1F' 50
  make_track 'red-sea.m4a' 'Red Sea' 'Another Artist' 'Second Album' '0x2E7D4F' 40
  for f in /tmp/ci/music/*.m4a; do
    [ -s "$f" ] || continue
    adb push "$f" "/sdcard/Music/$(basename "$f")" >/dev/null 2>&1 && echo "-- /sdcard/Music/$(basename "$f") pushed" || echo "-- $(basename "$f") would not push"
    r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Music/$(basename "$f")" >/dev/null 2>&1
  done
else
  echo '-- no ffmpeg on the runner, so no music files could be made'
fi
echo "-- what the device holds now:"
r "ls -l /sdcard/Music /sdcard/Movies" | sed 's/^/   /'
echo "-- MediaStore audio rows: [$(r "content query --uri content://media/external/audio/media --projection _display_name:title:artist" 2>/dev/null | head -6 | tr '\n' ' ')]"

say "3: install, and the permission the way a person meets it"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy of ours was removed' || echo '-- nothing of ours was installed before this'
INSTALL=$(adb install -r "$APK" 2>&1 | tr -d '\r'); echo "$INSTALL" | tail -2
if ! echo "$INSTALL" | grep -q '^Success'; then echo '-- FAIL: the apk did not install'; exit 1; fi
echo "-- installed versionCode=$(r dumpsys package "$PKG" | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)"
echo "-- the grants before anything ran: [$(r dumpsys package $PKG | grep -E 'READ_MEDIA_(VIDEO|AUDIO): granted' | tr '\n' ' ')]"
launch 16
FOCUS=$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')
echo "-- the window: $FOCUS"
GRANTED=0
case "$FOCUS" in
  *ermission*|*GrantPermissions*)
    dump 01a-permission && echo "-- the dialog says: [$(texts 01a-permission)]"; shot 01a-permission
    if tap_match 01a-permission 'السماح|Allow|موافق|أثناء استخدام|While using'; then GRANTED=1; fi
    sleep 9 ;;
  *) echo "-- no permission dialog came up" ;;
esac
echo "-- the grants now: [$(r dumpsys package $PKG | grep -E 'READ_MEDIA_(VIDEO|AUDIO): granted' | tr '\n' ' ')]"
echo "-- the window after allowing: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"

say "4: the library, photographed without restarting after the grant"
dump 02-library && echo "-- the library says: [$(texts 02-library)] desc: [$(descs 02-library)]"
shot 02-library
if [ "$GRANTED" = 1 ]; then
  if grep -qa 'sample-aac' "$OUT/ui/02-library.xml" 2>/dev/null; then
    echo '-- THE LIBRARY FILLED after the grant, with no restart'
  else
    echo '-- THE LIBRARY IS STILL EMPTY after the grant, with no restart'
    r "logcat -d -v brief" | grep -aiE 'MediaStore|MediaProvider|READ_MEDIA|Permission Denial|SecurityException' | tail -20 | sed 's/^/   /'
  fi
fi

say "5: the duplicate question - what the chooser will list once ours is in"
echo "-- the vudzy packages installed now:"
r "pm list packages" | grep -ai vudzy | sed 's/^/   /'
echo "-- every activity that answers a video VIEW now:"
r "cmd package query-activities --brief -a android.intent.action.VIEW -d content://media/external/video/media/1 -t video/mp4" | sed 's/^/   /'
ID=$(r "content query --uri content://media/external/video/media --projection _id:_display_name" | grep -m1 'sample-aac' | sed -E 's/.*_id=([0-9]+).*/\1/')
echo "-- the media id for sample-aac: [$ID]"
if [ -n "$ID" ]; then
  r "am force-stop $PKG" >/dev/null 2>&1; sleep 2
  r "am start -a android.intent.action.VIEW -d content://media/external/video/media/$ID -t video/mp4" >/dev/null 2>&1
  sleep 6
  echo "-- the chooser, if there is one: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  dump 03-chooser && echo "-- it says: [$(texts 03-chooser)] desc: [$(descs 03-chooser)]"; shot 03-chooser
fi
OLD=$(r "pm list packages" | sed 's/^package://' | grep -x 'com.vudzy.player' || true)
if [ -n "$OLD" ]; then
  echo "-- the old package $OLD is installed too, so it is removed and the chooser is tried again"
  r "pm uninstall $OLD" >/dev/null 2>&1
  sleep 3
  echo "-- every activity that answers a video VIEW after removing it:"
  r "cmd package query-activities --brief -a android.intent.action.VIEW -d content://media/external/video/media/1 -t video/mp4" | sed 's/^/   /'
  r "am start -a android.intent.action.VIEW -d content://media/external/video/media/$ID -t video/mp4" >/dev/null 2>&1
  sleep 6
  echo "-- the chooser now: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  dump 03b-chooser-after && echo "-- it says: [$(texts 03b-chooser-after)] desc: [$(descs 03b-chooser-after)]"; shot 03b-chooser-after
else
  echo '-- only our package answers video VIEW on this device; there is no old package to remove'
fi

say "6: the settings, from the library and from the player"
launch 14
dump 04-library >/dev/null 2>&1
echo "-- the library toolbar: [$(texts 04-library)] desc: [$(descs 04-library)]"
if tap_match 04-library 'Settings|الإعدادات|إعدادات' any; then
  sleep 6
  echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  dump 05-settings && echo "-- the settings say: [$(texts 05-settings)] desc: [$(descs 05-settings)]"; shot 05-settings
else
  echo '-- no settings entry in the library toolbar'
fi
launch 14
dump 06-library >/dev/null 2>&1
if tap_match 06-library 'sample-aac' any; then
  sleep 6
  echo "-- the player window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  adb shell input tap 540 540 >/dev/null 2>&1; sleep 2
  dump 07-player-controls >/dev/null 2>&1
  echo "-- the player controls: [$(texts 07-player-controls)] desc: [$(descs 07-player-controls)]"
  shot 07-player-controls
  if tap_match 07-player-controls 'More|المزيد|⋮' any; then
    sleep 4
    dump 08-player-more && echo "-- the player menu says: [$(texts 08-player-more)] desc: [$(descs 08-player-more)]"; shot 08-player-more
    if tap_match 08-player-more 'Settings|الإعدادات|إعدادات' any; then
      sleep 5
      dump 09-player-settings && echo "-- the settings from the player say: [$(texts 09-player-settings)] desc: [$(descs 09-player-settings)]"; shot 09-player-settings
    else
      echo '-- no settings entry in the player menu'
    fi
  else
    echo '-- no overflow in the player controls'
  fi
else
  echo '-- NOT MEASURED: the clip card could not be tapped'
fi

say "7: the music section"
launch 14
dump 10-home >/dev/null 2>&1
echo "-- the home screen: [$(texts 10-home)] desc: [$(descs 10-home)]"
if tap_match 10-home 'Music|موسيقى|الأغاني|Songs|الموسيقى' any; then
  sleep 7
  echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  dump 11-music && echo "-- the music screen says: [$(texts 11-music)] desc: [$(descs 11-music)]"; shot 11-music
  for t in 'Albums|الألبومات' 'Artists|الفنانون' 'Folders|المجلدات' 'Playlists|قوائم' 'Search|البحث' 'Songs|الأغاني'; do
    if tap_match 11-music "$t" any; then
      sleep 5
      dump "12-tab-$(echo "$t" | cut -d'|' -f1)" >/dev/null 2>&1
      echo "-- the $(echo "$t" | cut -d'|' -f1) tab says: [$(texts "12-tab-$(echo "$t" | cut -d'|' -f1)")]"
      shot "12-tab-$(echo "$t" | cut -d'|' -f1)"
    else
      echo "-- NOT MEASURED: no $(echo "$t" | cut -d'|' -f1) tab"
    fi
  done
  dump 13-songs >/dev/null 2>&1
  if tap_match 13-songs 'Cairo Nights|Nile Drive|Red Sea' any; then
    sleep 7
    echo "-- the now playing window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
    dump 14-nowplaying && echo "-- now playing says: [$(texts 14-nowplaying)] desc: [$(descs 14-nowplaying)]"; shot 14-nowplaying
    echo "-- the playback service: [$(r dumpsys activity services $PKG | grep -aiE 'ServiceRecord|isForeground|foregroundNoti' | head -4 | tr '\n' ' ')]"
    r "input keyevent KEYCODE_HOME" >/dev/null 2>&1; sleep 3
    r "cmd statusbar expand-notifications" >/dev/null 2>&1; sleep 3
    dump 15-shade && echo "-- the shade says: [$(texts 15-shade)] desc: [$(descs 15-shade)]"; shot 15-shade
    echo "-- the media notification: [$(r dumpsys notification --noredact | grep -aiE 'pkg=com.vudzy|android.title|android.text|template' | head -8 | tr '\n' ' ')]"
    r "cmd statusbar collapse" >/dev/null 2>&1
  else
    echo '-- NOT MEASURED: no song row to tap'
  fi
else
  echo '-- NOT MEASURED: no music entry on the home screen'
fi

say "8: the controls window, one tap then a burst"
launch 14
dump 16-library >/dev/null 2>&1
if tap_match 16-library 'sample-aac' any; then
  sleep 6
  adb shell input tap 540 540 >/dev/null 2>&1
  burst 17-controls 6 1
  dump 17a-after && echo "-- the player after the burst says: [$(texts 17a-after)] desc: [$(descs 17a-after)]"
else
  echo '-- NOT MEASURED: the clip card could not be tapped for the controls test'
fi

say "9: auto-advance - a single video must stop at its end unless repeat is on"
launch 14
dump 18-library >/dev/null 2>&1
if tap_match 18-library 'sample-aac' any; then
  echo "-- playing the twelve second clip and waiting for its end"
  sleep 16
  dump 19-after-end && echo "-- after the clip should have ended the screen says: [$(texts 19-after-end)] desc: [$(descs 19-after-end)]"; shot 19-after-end
  echo "-- the position the player reports: [$(r logcat -d -v brief | grep -aiE 'onCompletion|position=|STATE_' | tail -8 | tr '\n' '|' | head -c 400)]"
  adb shell input tap 540 540 >/dev/null 2>&1; sleep 2
  dump 19b-controls && echo "-- the controls after the end: [$(texts 19b-controls)] desc: [$(descs 19b-controls)]"; shot 19b-controls
else
  echo '-- NOT MEASURED: the clip card could not be tapped for the auto-advance test'
fi

say "10: what this run saw"
for l in 01a-permission 02-library 03-chooser 03b-chooser-after 05-settings 07-player-controls 08-player-more 09-player-settings 11-music 14-nowplaying 15-shade 17-controls1 17-controls2 17-controls3 17-controls4 17-controls5 17-controls6 19-after-end; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- the app process at the end: [$(r pidof $PKG)]"
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '-- the crash buffer:'
r "logcat -b crash -d -v threadtime" | tail -20 | sed 's/^/   /'
r "am force-stop $PKG" >/dev/null 2>&1
echo '===== done ====='
