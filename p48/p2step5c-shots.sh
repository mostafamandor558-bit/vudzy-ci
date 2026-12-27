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
echo "-- and their labels, so two entries with one name can be told apart:"
for p in $(r "pm list packages" | sed 's/^package://' | grep -aiE 'vudzy|vd\.player'); do
  echo "   $p -> $(r "dumpsys package $p" | grep -m1 -oE 'versionName=[^ ]*')"
done

say "2: the clips and the music"
fetch_media() { # $1 local name, then the remote names to try
  local local_name=$1; shift
  local cand
  for cand in "$@"; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:-}" \
        -o "/tmp/ci/music/$local_name" "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/$cand" 2>/dev/null; then
      echo "-- got ci/$cand as $local_name ($(stat -c %s /tmp/ci/music/$local_name) bytes)"; return 0
    fi
  done
  echo "-- none of these could be fetched for $local_name: $*"; return 1
}
for v in sample-aac sample-ac3; do
  [ -s "/tmp/ci/$v.mp4" ] || continue
  adb push "/tmp/ci/$v.mp4" "/sdcard/Movies/$v.mp4" >/dev/null 2>&1 && echo "-- /sdcard/Movies/$v.mp4 pushed"
  r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/$v.mp4" >/dev/null 2>&1
done
if [ -n "${VUDZY_RW_TOKEN:-}" ]; then
  fetch_media cairo-nights.m4a cairo-nights.m4a
  fetch_media nile-drive.m4a nile-drive.m4a
  fetch_media red-sea.m4a red-sea.m4a
else
  echo '-- no token in this job, so the music files cannot be fetched'
fi
for f in /tmp/ci/music/*.m4a; do
  [ -s "$f" ] || continue
  adb push "$f" "/sdcard/Music/$(basename "$f")" >/dev/null 2>&1 && echo "-- /sdcard/Music/$(basename "$f") pushed"
  r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Music/$(basename "$f")" >/dev/null 2>&1
done
sleep 3
echo "-- MediaStore audio rows: [$(r "content query --uri content://media/external/audio/media --projection _display_name:title:artist" 2>/dev/null | head -6 | tr '\n' ' ')]"

say "3: install, and the permission the app itself asks for"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy of ours was removed' || echo '-- nothing of ours was installed before this'
INSTALL=$(adb install -r "$APK" 2>&1 | tr -d '\r'); echo "$INSTALL" | tail -2
if ! echo "$INSTALL" | grep -q '^Success'; then echo '-- FAIL: the apk did not install'; exit 1; fi
echo "-- installed versionCode=$(r dumpsys package "$PKG" | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)"
echo "-- the grants before anything ran: [$(r dumpsys package $PKG | grep -E 'READ_MEDIA_(VIDEO|AUDIO): granted' | tr '\n' ' ')]"
launch 16
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
# The app draws its own permission screen first; tapping its button is what raises the system dialog.
for round in 1 2 3; do
  dump "03-perm-$round" >/dev/null 2>&1
  echo "-- [round $round] the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  echo "-- [round $round] the screen says: [$(texts "03-perm-$round")]"
  if grep -qa 'GrantPermissions' <<< "$(r dumpsys window | grep -m1 mCurrentFocus)"; then
    shot "03-perm-$round"
    tap_match "03-perm-$round" 'السماح|Allow|موافق|أثناء استخدام|While using' || echo '-- no allow button in the system dialog'
    sleep 6
  elif tap_match "03-perm-$round" 'السماح بالوصول|Allow access|السماح' any; then
    shot "03-perm-$round"
    sleep 7
  else
    break
  fi
done
echo "-- the grants now: [$(r dumpsys package $PKG | grep -E 'READ_MEDIA_(VIDEO|AUDIO): granted' | tr '\n' ' ')]"
echo "-- the window after the grants: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"

say "4: the library, photographed without restarting after the grant"
dump 04-library && echo "-- the library says: [$(texts 04-library)] desc: [$(descs 04-library)]"
shot 04-library
if grep -qa 'sample-aac' "$OUT/ui/04-library.xml" 2>/dev/null; then
  echo '-- THE LIBRARY FILLED after the grant, with no restart'
else
  echo '-- THE LIBRARY IS STILL EMPTY after the grant, with no restart'
  r "logcat -d -v brief" | grep -aiE 'MediaStore|MediaProvider|READ_MEDIA|Permission Denial|SecurityException' | tail -20 | sed 's/^/   /'
  echo '-- it is opened once more so the rest of the walk has rows to press'
  launch 16
  dump 04b-library >/dev/null 2>&1
  echo "-- the library after the reopen: [$(texts 04b-library)]"
  cp "$OUT/ui/04b-library.xml" "$OUT/ui/04-library.xml" 2>/dev/null
fi

say "5: the chooser, and who is in it"
ID=$(r "content query --uri content://media/external/video/media --projection _id:_display_name" | grep -m1 'sample-aac' | sed -E 's/.*_id=([0-9]+).*/\1/')
echo "-- the media id for sample-aac: [$ID]"
if [ -n "$ID" ]; then
  r "am force-stop $PKG" >/dev/null 2>&1; sleep 2
  r "am start -a android.intent.action.VIEW -d content://media/external/video/media/$ID -t video/mp4" >/dev/null 2>&1
  sleep 6
  echo "-- the chooser window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  dump 05-chooser && echo "-- it says: [$(texts 05-chooser)] desc: [$(descs 05-chooser)]"; shot 05-chooser
  echo "-- every activity that answers video VIEW, with its package:"
  r "cmd package query-activities --brief -a android.intent.action.VIEW -d content://media/external/video/media/$ID -t video/mp4" | sed 's/^/   /'
else
  echo '-- NOT MEASURED: no media id for sample-aac'
fi

say "6: the settings, from the library and from the player"
launch 14
dump 06-library >/dev/null 2>&1
echo "-- the library toolbar: [$(texts 06-library)] desc: [$(descs 06-library)]"
if tap_match 06-library 'More options|خيارات|المزيد' any; then
  sleep 4
  dump 06b-menu && echo "-- the overflow says: [$(texts 06b-menu)] desc: [$(descs 06b-menu)]"; shot 06b-menu
  if tap_match 06b-menu 'Settings|الإعدادات|إعدادات' any; then
    sleep 6
    echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
    dump 07-settings && echo "-- the settings say: [$(texts 07-settings)] desc: [$(descs 07-settings)]"; shot 07-settings
  else
    echo '-- no settings row in the overflow menu'
  fi
else
  echo '-- no overflow in the library toolbar'
fi
launch 14
dump 08-library >/dev/null 2>&1
if tap_match 08-library 'sample-aac' any; then
  sleep 6
  echo "-- the player window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  adb shell input tap 540 540 >/dev/null 2>&1; sleep 2
  dump 09-player-controls >/dev/null 2>&1
  echo "-- the player controls: [$(texts 09-player-controls)] desc: [$(descs 09-player-controls)]"
  shot 09-player-controls
  if tap_match 09-player-controls 'More|المزيد' any; then
    sleep 4
    dump 10-player-more && echo "-- the player menu says: [$(texts 10-player-more)] desc: [$(descs 10-player-more)]"; shot 10-player-more
    if tap_match 10-player-more 'Settings|الإعدادات|إعدادات' any; then
      sleep 5
      dump 11-player-settings && echo "-- the settings from the player say: [$(texts 11-player-settings)] desc: [$(descs 11-player-settings)]"; shot 11-player-settings
    else
      echo '-- no settings row in the player menu'
    fi
  else
    echo '-- no overflow in the player controls'
  fi
else
  echo '-- NOT MEASURED: the clip card could not be tapped for the player settings'
fi

say "7: the music section"
launch 14
dump 12-home >/dev/null 2>&1
echo "-- the home screen: [$(texts 12-home)] desc: [$(descs 12-home)]"
if tap_match 12-home 'Music|موسيقى|الموسيقى' any; then
  sleep 6
  echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  dump 12b-music >/dev/null 2>&1
  if grep -qa 'GrantPermissions' <<< "$(r dumpsys window | grep -m1 mCurrentFocus)"; then
    echo "-- the audio permission dialog says: [$(texts 12b-music)]"; shot 12b-music
    tap_match 12b-music 'السماح|Allow|موافق|أثناء استخدام' || echo '-- no allow button'
    sleep 7
  fi
  dump 13-music && echo "-- the music screen says: [$(texts 13-music)] desc: [$(descs 13-music)]"; shot 13-music
  for t in 'Albums|الألبومات' 'Artists|الفنانون' 'Folders|المجلدات' 'Playlists|قوائم' 'Search|البحث' 'Songs|الأغاني'; do
    if tap_match 13-music "$t" any; then
      sleep 5
      dump "14-tab-$(echo "$t" | cut -d'|' -f1)" >/dev/null 2>&1
      echo "-- the $(echo "$t" | cut -d'|' -f1) tab says: [$(texts "14-tab-$(echo "$t" | cut -d'|' -f1)")]"
      shot "14-tab-$(echo "$t" | cut -d'|' -f1)"
      cp "$OUT/ui/14-tab-$(echo "$t" | cut -d'|' -f1).xml" "$OUT/ui/15-current.xml" 2>/dev/null
      dump 13-music >/dev/null 2>&1
    else
      echo "-- NOT MEASURED: no $(echo "$t" | cut -d'|' -f1) tab"
    fi
  done
  if tap_match 15-current 'Cairo Nights|Nile Drive|Red Sea' any; then
    sleep 7
    echo "-- the now playing window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
    dump 16-nowplaying && echo "-- now playing says: [$(texts 16-nowplaying)] desc: [$(descs 16-nowplaying)]"; shot 16-nowplaying
    r "input keyevent KEYCODE_HOME" >/dev/null 2>&1; sleep 3
    r "cmd statusbar expand-notifications" >/dev/null 2>&1; sleep 3
    dump 17-shade && echo "-- the shade says: [$(texts 17-shade)] desc: [$(descs 17-shade)]"; shot 17-shade
    echo "-- the media notification: [$(r dumpsys notification --noredact | grep -aiE 'pkg=com.vudzy|android.title=|android.text=' | head -6 | tr '\n' ' ')]"
    r "cmd statusbar collapse" >/dev/null 2>&1
  else
    echo '-- NOT MEASURED: no song row to tap'
  fi
else
  echo '-- NOT MEASURED: no music entry on the home screen'
fi

say "8: the controls window, one tap then a burst"
launch 14
dump 18-library >/dev/null 2>&1
if tap_match 18-library 'sample-aac' any; then
  sleep 6
  adb shell input tap 540 540 >/dev/null 2>&1
  burst 19-controls 6 1
  dump 19a-after && echo "-- the player after the burst says: [$(texts 19a-after)] desc: [$(descs 19a-after)]"
else
  echo '-- NOT MEASURED: the clip card could not be tapped for the controls test'
fi

say "9: auto-advance - a single video must stop at its end unless repeat is on"
launch 14
dump 20-library >/dev/null 2>&1
if tap_match 20-library 'sample-aac' any; then
  echo "-- playing the twelve second clip and waiting past its end"
  sleep 16
  dump 21-after-end && echo "-- after the clip should have ended the screen says: [$(texts 21-after-end)] desc: [$(descs 21-after-end)]"; shot 21-after-end
  echo "-- the player log around the end: [$(r logcat -d -v brief | grep -aiE 'onCompletion|STATE_ENDED|position=' | tail -6 | tr '\n' '|' | head -c 400)]"
  adb shell input tap 540 540 >/dev/null 2>&1; sleep 2
  dump 21b-controls && echo "-- the controls after the end: [$(texts 21b-controls)] desc: [$(descs 21b-controls)]"; shot 21b-controls
else
  echo '-- NOT MEASURED: the clip card could not be tapped for the auto-advance test'
fi

say "10: what this run saw"
for l in 03-perm-1 04-library 05-chooser 06b-menu 07-settings 09-player-controls 10-player-more 11-player-settings 13-music 16-nowplaying 17-shade 19-controls1 19-controls2 19-controls3 19-controls4 19-controls5 19-controls6 21-after-end; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- the app process at the end: [$(r pidof $PKG)]"
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '-- the crash buffer:'
r "logcat -b crash -d -v threadtime" | tail -20 | sed 's/^/   /'
r "am force-stop $PKG" >/dev/null 2>&1
echo '===== done ====='
