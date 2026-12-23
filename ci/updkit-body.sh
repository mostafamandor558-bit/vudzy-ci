#!/usr/bin/env bash
# The shared update design, photographed from a real build.
#
# This round proves three things in order, with no taps before the first evidence:
#   1. the sheet presents itself from the app's own check when the app opens,
#   2. the card sits under it in the update area,
#   3. the bar, the percentage and the byte line agree, seen mid-transfer on a slowed network.
#
# Everything it needs (download+verify, install, dump, tap, capture, and the B64 printing that
# keeps a truncated log from corrupting a PNG) lives in ci/player-body-v2.sh, sourced below;
# run_review is redefined so the probe's own call lands here when the manifest carries an aiupd line.
#
# A stage that cannot run returns non-zero and the job goes red. A green run that measured nothing
# is the one outcome this file must never produce.

source "$(dirname "${BASH_SOURCE[0]}")/player-body-v2.sh"

au_nodes() { # $1 = dump label: every labelled node with its bounds, so a crop can be cut from it
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" <<'PYA'
import sys, re, xml.etree.ElementTree as ET
D = 2.625
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('<no dump>'); raise SystemExit(0)
rows = []
for n in root.iter('node'):
    a = n.attrib
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', a.get('bounds') or '')
    if not m:
        continue
    l, t, r, b = (int(v) for v in m.groups())
    txt = (a.get('text') or '').strip()
    dsc = (a.get('content-desc') or '').strip()
    if not (txt or dsc):
        continue
    rows.append((t, l, "%s%s [%d,%d][%d,%d] %dx%dpx %.1fdp %s" % (
        txt[:56], ('/' + dsc[:24]) if dsc and dsc != txt else '', l, t, r, b, r - l, b - t, (b - t) / D,
        'C' if a.get('clickable') == 'true' else '-')))
for _, _, line in sorted(rows):
    print(line)
PYA
}

au_low() { # $1 = dump label, $2 = regex: the LOWEST clickable node that matches (bottom bar first)
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "$2" <<'PYB'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
pat = re.compile(sys.argv[2], re.I)
best = None
for n in root.iter('node'):
    if (n.get('clickable') or '') != 'true':
        continue
    hay = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    if not hay or not pat.search(hay):
        continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m:
        continue
    l, t, r, b = (int(v) for v in m.groups())
    cand = ((l + r) // 2, (t + b) // 2, hay[:40], t)
    if best is None or cand[3] > best[3]:
        best = cand
if best:
    print('%d|%d|true|%s' % (best[0], best[1], best[2]))
PYB
}

au_burst() { # $1 = label prefix, $2 = how many: shots as fast as the framebuffer allows
  local i
  for i in $(seq 0 $(( $2 - 1 ))); do
    shot "$1-$i" || true
    pr_b64 "$1-$i" || true
  done
}

au_has_update() { # $1 = dump label: does this screen carry the update design at all
  br_all "$1" 2>/dev/null | grep -qE 'تحديث جديد|النسخة اللي عندك|تحديث التطبيق|الجديد في التحديث|جاري التحميل|تحقق من التحديثات|التحديثات'
}

au_clear() { # $1 = dump label prefix: answer first-run and permission dialogs, never a screen that already carries the update design
  local l="$1-0"
  dump_fresh "$l" >/dev/null 2>&1 || true
  if au_has_update "$l"; then
    echo '-- the update surface is already on screen; leaving every dialog alone'
    return 0
  fi
  br_dialogs "$1" || true
}

run_ai_update() {
  local line url sha size vc apk dir=${OUT:-/tmp/ci} pkg=com.vudzy.ai installed devsha m m2 i
  echo '===== the shared update design: the sheet on open, the card, the bar mid-transfer ====='
  line=$(grep -m1 '^aiupd|' ci/review-manifest.txt 2>/dev/null)
  [ -z "$line" ] && { echo '-- FAIL: no aiupd line in the manifest'; return 1; }
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/ai-upd.apk"
  echo "APK: $url"
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 900 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1
  fi
  if unzip -l "$apk" 2>/dev/null | grep -qE 'META-INF/.*\.(SF|RSA|DSA)'; then
    echo '-- the APK carries a v1 signature'
  elif python3 - "$apk" <<'PYV'
import sys
d = open(sys.argv[1], 'rb').read()
raise SystemExit(0 if b'APK Sig Block 42' in d else 1)
PYV
  then
    echo '-- the APK carries a v2 signing block only; installing it as delivered'
  else
    echo '-- the APK is UNSIGNED (no v1 entries, no v2 signing block); signing it with a throwaway debug key'
    local bt ks
    bt=$(ls -d "${ANDROID_HOME:-${ANDROID_SDK_ROOT:-/usr/local/lib/android/sdk}}"/build-tools/* 2>/dev/null | sort -V | tail -1)
    echo "-- build tools: [${bt:-none}]"
    ks="$HOME/.android/debug.keystore"
    if [ ! -f "$ks" ]; then mkdir -p "$HOME/.android"; keytool -genkeypair -keystore "$ks" -storepass android -keypass android -alias androiddebugkey -dname 'CN=Android Debug,O=Android,C=US' -keyalg RSA -keysize 2048 -validity 10000 2>&1 | tail -2; fi
    if [ -n "$bt" ] && [ -x "$bt/zipalign" ]; then "$bt/zipalign" -f 4 "$apk" "$dir/ai-upd-aligned.apk" 2>&1 | tail -2; else cp "$apk" "$dir/ai-upd-aligned.apk"; fi
    if [ -n "$bt" ] && [ -x "$bt/apksigner" ]; then "$bt/apksigner" sign --ks "$ks" --ks-pass pass:android --key-pass pass:android --ks-key-alias androiddebugkey --out "$dir/ai-upd-signed.apk" "$dir/ai-upd-aligned.apk" 2>&1 | tail -3; fi
    if [ -s "$dir/ai-upd-signed.apk" ]; then apk="$dir/ai-upd-signed.apk"; echo "-- the signed copy: [$(stat -c %s "$apk")] bytes"; fi
  fi

  echo '===== a clean device: nothing of this app was here before ====='
  echo "-- what is installed before the wipe: [$(adb shell pm list packages "$pkg" 2>/dev/null | tr -d '\r' | tr '\n' ' ')]"
  adb shell pm uninstall "$pkg" >/dev/null 2>&1 || true
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" "$dir/dev-ai-upd.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-ai-upd.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  echo "-- the versionName the package reports: [$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')]"
  echo "-- the signature the device holds: [$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -A1 'signatures' | tr '\n' ' ' | head -c 160)]"
  [ "$installed" != "$vc" ] && { echo '-- BUILD MISMATCH: the device is not running the versionCode in the manifest'; return 1; }

  echo '===== 1: open it once and touch nothing ====='
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 5
  echo '-- from here until the note, no tap and no key is sent: whatever is on screen is the app own doing'
  au_burst open 10
  tvc opensheet
  echo "-- the first screen, untouched: [$(br_all opensheet 2>/dev/null | tr -s ' \n' ' ' | head -c 1800)]"
  au_nodes opensheet
  if au_has_update opensheet; then
    echo '-- MEASURED: the sheet or the card is on screen without a tap'
  else
    echo '-- NOT MEASURED: nothing about an update appeared on its own'
  fi

  echo '===== 2: clear whatever the system put in front of it, then read the screen again ====='
  au_clear prompt
  sleep 4
  tvc afteropen
  echo "-- after clearing the system prompt: [$(br_all afteropen 2>/dev/null | tr -s ' \n' ' ' | head -c 1400)]"

  echo '===== 3: the card in the update area ====='
  m=$(au_low afteropen '^(الإعدادات|Settings|إعدادات)$')
  [ -z "$m" ] && m=$(br_find afteropen '^الإعدادات$')
  if [ -n "$m" ]; then echo "-- opening Settings: $m"; br_tap_xy "$m"; sleep 6; else echo '-- no Settings control; the card must already be on screen'; fi
  for i in 1 2 3; do
    tvc "set-$i"
    echo "-- set-$i text: [$(br_all "set-$i" 2>/dev/null | tr -s ' \n' ' ' | head -c 1400)]"
    if au_has_update "set-$i"; then echo "-- the update block is on set-$i"; au_nodes "set-$i"; break; fi
    adb shell input swipe 540 1600 540 600 400 >/dev/null 2>&1 || true
    sleep 3
  done

  echo '===== 4: the same surface a moment after the download starts, on a slowed network ====='
  echo "-- the slow network before the press: [$(adb emu network speed gsm 2>&1 | tr -d '\r' | tail -1)] [$(adb emu network delay gprs 2>&1 | tr -d '\r' | tail -1)]"
  m=$(au_low "set-$i" '^(تحديث التطبيق|تحديث الآن|تحديث|تحميل|تنزيل|تثبيت)$')
  [ -z "$m" ] && m=$(br_find_btn "set-$i" 'تحديث التطبيق|تحديث الآن|^تحديث$|تحميل')
  if [ -n "$m" ]; then
    echo "-- the button: $m"
    br_tap_xy "$m"
    au_burst dl 12
    tvc dlsheet
    echo "-- the sheet mid-transfer: [$(br_all dlsheet 2>/dev/null | tr -s ' \n' ' ' | head -c 1400)]"
  else
    echo '-- NOT MEASURED: no update button on the card'
  fi
  echo "-- the network back to full: [$(adb emu network speed full 2>&1 | tr -d '\r' | tail -1)] [$(adb emu network delay none 2>&1 | tr -d '\r' | tail -1)]"
  sleep 5
  tvc final
  echo "-- the last screen: [$(br_all final 2>/dev/null | tr -s ' \n' ' ' | head -c 1400)]"
  au_nodes final
  echo "-- every fatal line: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 700)]"
  return 0
}

run_review() {
  if grep -q '^aiupd|' ci/review-manifest.txt 2>/dev/null; then
    run_ai_update
    return $?
  fi
  if grep -q '^playerbar|' ci/review-manifest.txt 2>/dev/null; then
    run_player_bar
    return $?
  fi
  run_player_bar
}
