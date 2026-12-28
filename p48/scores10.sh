#!/usr/bin/env bash
# One picture of the matches tab in hot mode, with the caption line under the list.
#
# vc92 changed only the caption: it is supposed to read the real interval ("كل 3 ث" while a followed match
# is live). So the walk is: follow a live match from its own screen, relaunch onto the tab, let one poll
# land, then dump the caption text and take a single screenshot. No network measurement in this run.
set -uo pipefail

OUT=/tmp/ci
PKG=${APP_PACKAGE:-}
mkdir -p "$OUT/ui" "$OUT/shots"

say() { echo; echo "===== $* ====="; }
r() { adb shell "$@" 2>/dev/null | tr -d '\r'; }

# GitHub's raw host answered 503 for this token, so the same file is also asked
# for through the API's raw media type. Two tries each, API first.
ci_fetch() { # $1 = file name inside ci/  $2 = where to put it
  local p=$1
  local o=$2
  local i
  for i in 1 2; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:?}" \
        -H 'Accept: application/vnd.github.raw' -o "$o" \
        "https://api.github.com/repos/mostafamandor558-bit/vudzy-updates/contents/ci/${p}?ref=main"; then
      echo "-- fetched $p through the api: $(stat -c %s "$o") bytes"
      return 0
    fi
    echo "-- api try $i for $p returned $?"
    sleep 3
  done
  for i in 1 2; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:?}" -o "$o" \
        "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/${p}"; then
      echo "-- fetched $p through raw: $(stat -c %s "$o") bytes"
      return 0
    fi
    echo "-- raw try $i for $p returned $?"
    sleep 3
  done
  return 1
}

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

dump() {
  local lab=$1
  local i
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
live_log() { r "logcat -d -s VudzyLive" | grep -av '^---' ; }

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
sleep 3
echo "-- resolution: [$(r wm size | tail -1)]"

say "1: the unsigned apk, signed with this rig's key"
RAW=/tmp/ci/scores-unsigned.apk
ci_fetch scores-vc92-unsigned.apk "$RAW" || { echo '-- FAIL: the apk did not come down from ci/'; exit 1; }
echo "-- unsigned apk: $(stat -c %s "$RAW") bytes sha256=$(sha256sum "$RAW" | cut -d' ' -f1)"
SDK="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
ZA=$(ls -1 "$SDK"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
BT=$(ls -1 "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
AAPT=$(ls -1 "$SDK"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1)
KS=/tmp/ci/rig.keystore
keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias rig \
  -dname "CN=Instinct Rig,O=Instinct,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
  || { echo '-- FAIL: the rig key could not be made'; exit 1; }
"$ZA" -p 4 -f "$RAW" /tmp/aligned.apk >/dev/null 2>&1
"$BT" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android --out /tmp/ci/scores.apk /tmp/aligned.apk >/dev/null 2>&1 \
  || { echo '-- FAIL: the apk could not be signed'; exit 1; }
APK=/tmp/ci/scores.apk
echo "-- signed apk: $(stat -c %s "$APK") bytes sha256=$(sha256sum "$APK" | cut -d' ' -f1)"
echo "-- the certificate on it:"
"$BT" verify --print-certs "$APK" 2>&1 | grep -iE 'SHA-256 digest|DN:|Signer' | sed 's/^/   /'
echo "-- what it declares:"
[ -n "$AAPT" ] && "$AAPT" dump badging "$APK" 2>/dev/null | grep -m3 -E "^package|launchable-activity" | sed 's/^/   /'
PKG=${APP_PACKAGE:-app.vd.scores}

say "2: install and answer the prompt"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r "$APK" 2>&1 | tail -2
r "logcat -c" >/dev/null 2>&1
launch 16
for round in 1 2 3; do
  dump "00-perm-$round" >/dev/null 2>&1
  if grep -qa 'GrantPermissions' <<< "$(r dumpsys window | grep -m1 mCurrentFocus)"; then
    tap_match "00-perm-$round" 'السماح|Allow' || true
    sleep 6
  else
    break
  fi
done
UID_APP=$(r "dumpsys package $PKG" | grep -m1 -oE 'userId=[0-9]+' | cut -d= -f2)
echo "-- uid [$UID_APP]"
dump 01-home >/dev/null 2>&1
echo "-- the tab, before anything is followed: [$(texts 01-home | cut -c1-420)]"

say "3: is there a live match at all"
tap_match 01-home 'مباشر' any || true
sleep 6
dump 02-live >/dev/null 2>&1
echo "-- the live filter: [$(texts 02-live | cut -c1-320)]"
if grep -qa 'مفيش ماتش مباشر' "$OUT/ui/02-live.xml"; then
  echo '-- NO LIVE MATCH RIGHT NOW: the caption cannot be shown in hot mode, so this run stops here'
  echo '===== done ====='
  exit 0
fi
shot 02-live

say "4: open it and follow it from its own screen"
tap_match 02-live 'مباشر' any || echo '-- the live row could not be tapped'
sleep 8
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
dump 03-match >/dev/null 2>&1
tap_match 03-match 'تابع ' any || echo '-- no follow button'
sleep 4
dump 03b-followed >/dev/null 2>&1
echo "-- the follow button now: [$(texts 03b-followed | tr '|' '\n' | grep -a 'تابع\|بتتابع' | tr '\n' '|')]"
shot 03b-followed

say "5: relaunch onto the tab, let one hot poll land, and read the caption"
launch 14
sleep 8
echo "-- the window: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
dump 04-tab >/dev/null 2>&1
echo "-- the tab: [$(texts 04-tab | cut -c1-420)]"
echo "-- the caption line on screen:"
texts 04-tab | tr '|' '\n' | grep -a 'اللايف\|بيتحدث' | sed 's/^/   /'
echo "-- the polls in the last few seconds:"
live_log | tail -4 | sed 's/^/   /'
echo "-- the modes seen: [$(live_log | grep -aoE 'mode=[a-z]+' | sort | uniq -c | tr '\n' ' ')]"
shot 04-tab

say "6: what this run saw"
for l in 02-live 03b-followed 04-tab; do
  [ -s "$OUT/shots/$l.png" ] && echo "-- $l: $(stat -c %s "$OUT/shots/$l.png") bytes" || echo "-- $l: NOT MEASURED"
done
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '===== done ====='
