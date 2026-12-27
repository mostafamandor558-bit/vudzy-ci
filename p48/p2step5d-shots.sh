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
echo "-- apk: $(stat -c %s "$APK" 2>/dev/null || echo missing) bytes sha256=$(sha256sum "$APK" 2>/dev/null | cut -d' ' -f1)"
if [ -z "$PKG" ]; then
  AAPT=$(ls -1 "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1)
  [ -n "$AAPT" ] && PKG=$("$AAPT" dump badging "$APK" 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p")
fi
echo "-- package: $PKG"

say "1: install and the two grants, quickly"
adb uninstall "$PKG" >/dev/null 2>&1
adb install -r "$APK" >/dev/null 2>&1
adb push /tmp/ci/sample-aac.mp4 /sdcard/Movies/sample-aac.mp4 >/dev/null 2>&1
r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/sample-aac.mp4" >/dev/null 2>&1
for m in cairo-nights nile-drive red-sea; do
  [ -s "/tmp/ci/music/$m.m4a" ] || curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:-}" \
    -o "/tmp/ci/music/$m.m4a" "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/$m.m4a" 2>/dev/null
  [ -s "/tmp/ci/music/$m.m4a" ] && adb push "/tmp/ci/music/$m.m4a" "/sdcard/Music/$m.m4a" >/dev/null 2>&1 \
    && r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Music/$m.m4a" >/dev/null 2>&1
done
launch 16
for round in 1 2 3; do
  dump "01-perm-$round" >/dev/null 2>&1
  if grep -qa 'GrantPermissions' <<< "$(r dumpsys window | grep -m1 mCurrentFocus)"; then
    tap_match "01-perm-$round" 'السماح|Allow' || true
    sleep 6
  elif tap_match "01-perm-$round" 'السماح بالوصول|Allow access' any; then
    sleep 7
  else
    break
  fi
done
echo "-- the grants now: [$(r dumpsys package $PKG | grep -E 'READ_MEDIA_(VIDEO|AUDIO): granted' | tr '\n' ' ')]"

say "2: the player menu and the settings from inside the player"
launch 16
dump 02-library >/dev/null 2>&1
if tap_match 02-library 'sample-aac' any; then
  sleep 7
  echo "-- the player window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
  # the controls hide on their own; tap, then look for the More button in the same breath
  adb shell input tap 540 540 >/dev/null 2>&1; sleep 1
  dump 03-controls >/dev/null 2>&1
  echo "-- the controls: [$(texts 03-controls)] desc: [$(descs 03-controls)]"
  shot 03-controls
  if tap_match 03-controls 'المزيد|More' any; then
    sleep 4
    dump 04-player-menu && echo "-- the player menu says: [$(texts 04-player-menu)] desc: [$(descs 04-player-menu)]"; shot 04-player-menu
    if tap_match 04-player-menu 'إعدادات|Settings' any; then
      sleep 5
      echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
      dump 05-player-settings && echo "-- the settings from the player say: [$(texts 05-player-settings)] desc: [$(descs 05-player-settings)]"; shot 05-player-settings
    else
      echo '-- no settings row in the player menu'
    fi
  else
    echo '-- the More button was not on screen when the controls were read'
  fi
else
  echo '-- NOT MEASURED: the clip card could not be tapped'
fi

say "3: a song, the now playing screen, and the notification behind HOME"
launch 16
dump 06-library >/dev/null 2>&1
if tap_match 06-library 'الموسيقى|Music' any; then
  sleep 7
  dump 07-music >/dev/null 2>&1
  if grep -qa 'GrantPermissions' <<< "$(r dumpsys window | grep -m1 mCurrentFocus)"; then
    echo "-- the audio permission dialog: [$(texts 07-music)]"
    tap_match 07-music 'السماح|Allow' || true
    sleep 7
    dump 07-music >/dev/null 2>&1
  fi
  echo "-- the music screen: [$(texts 07-music)]"
  if tap_match 07-music '^Cairo Nights$|Cairo Nights' any; then
    sleep 8
    echo "-- the now playing window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
    dump 08-nowplaying && echo "-- now playing says: [$(texts 08-nowplaying)] desc: [$(descs 08-nowplaying)]"; shot 08-nowplaying
    echo "-- the playback service: [$(r dumpsys activity services $PKG | grep -aiE 'ServiceRecord|isForeground|foregroundNoti' | head -4 | tr '\n' ' ')]"
    echo "-- the audio, measured twice: [$(frames_now)]"
    sleep 6
    echo "-- the audio, six seconds later: [$(frames_now)]"
    r "input keyevent KEYCODE_HOME" >/dev/null 2>&1; sleep 4
    r "cmd statusbar expand-notifications" >/dev/null 2>&1; sleep 4
    dump 09-shade && echo "-- the shade says: [$(texts 09-shade)] desc: [$(descs 09-shade)]"; shot 09-shade
    echo "-- the media notification: [$(r dumpsys notification --noredact | grep -aiE 'pkg=com.vudzy|android.title=|android.text=' | head -8 | tr '\n' ' ')]"
    echo "-- the service after HOME: [$(r dumpsys activity services $PKG | grep -aiE 'isForeground|foregroundNoti' | head -2 | tr '\n' ' ')]"
    r "cmd statusbar collapse" >/dev/null 2>&1
  else
    echo '-- NOT MEASURED: no song row named Cairo Nights'
  fi
else
  echo '-- NOT MEASURED: no music entry'
fi

say "4: what this run saw"
for l in 03-controls 04-player-menu 05-player-settings 07-music 08-nowplaying 09-shade; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
r "am force-stop $PKG" >/dev/null 2>&1
echo '===== done ====='
