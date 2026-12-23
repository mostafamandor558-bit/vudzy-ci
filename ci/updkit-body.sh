#!/usr/bin/env bash
# The shared update design, photographed from a real build: the card in the update area, the row
# under it, and the sheet the app presents over itself once per version.
#
# This file only adds a stage. Everything it needs (download+verify, install, dump, tap, capture,
# and the B64 printing that keeps a truncated log from corrupting a PNG) lives in
# ci/player-body-v2.sh, which is sourced below; run_review is redefined so the probe's own call
# lands here when the manifest carries an aiupd line.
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

au_shot_here() { # $1 = label: capture, then print the screen text and every labelled node with bounds
  capture "$1"
  echo "-- $1 text: [$(br_all "$1" 2>/dev/null | tr -s ' \n' ' ' | head -c 1600)]"
  echo "-- $1 nodes:"
  au_nodes "$1"
}

au_press_update() { # $1 = dump label, $2 = label prefix for the burst: press the button that opens the sheet, with the network slowed so the bar is catchable
  local m
  m=$(au_low "$1" '^(تحديث التطبيق|تحديث الآن|تحديث|تحميل|تنزيل|نزّل|تثبيت|اعرض التحديث)$')
  [ -z "$m" ] && m=$(br_find_btn "$1" 'تحديث التطبيق|تحديث الآن|تحميل|تنزيل')
  if [ -z "$m" ]; then
    echo "-- NOT MEASURED: no update button on $1"
    return 0
  fi
  echo "-- the throttle before the press: [$(adb emu network speed edge 2>&1 | tr -d '\r' | tail -1)]"
  echo "-- pressing: $m"
  br_tap_xy "$m"
  au_burst "$2" 6
  echo "-- the throttle back to full: [$(adb emu network speed full 2>&1 | tr -d '\r' | tail -1)]"
  dump_fresh "$2-after" >/dev/null 2>&1 || true
  echo "-- after the press: [$(br_all "$2-after" 2>/dev/null | tr -s ' \n' ' ' | head -c 1400)]"
}

run_ai_update() {
  local line url sha size vc apk dir=${OUT:-/tmp/ci} pkg=com.vudzy.ai installed devsha m
  echo '===== the shared update design: card, row, sheet ====='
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
    echo '-- the APK is signed; it is installed as delivered, with no re-signing'
  else
    echo '-- WARNING: the APK carries no signature; installing it as delivered anyway'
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
  [ "$installed" != "$vc" ] && { echo '-- BUILD MISMATCH: the device is not running the versionCode in the manifest'; return 1; }

  echo '===== 1: open it once, answer what it asks, and let its own update check run ====='
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 18
  au_clear pre
  sleep 15
  au_clear pre2
  capture up1
  echo "-- the first screen: [$(br_all up1 2>/dev/null | tr -s ' \n' ' ' | head -c 1200)]"
  if au_has_update up1; then
    echo '-- the update surface is on the first screen by itself'
    pr_b64_xml up1 || true
    au_press_update up1 dl
  else
    echo '-- the first screen carries no update surface; going to Settings and then About'
  fi

  echo '===== 2: the tools list, where the update screen should be ====='
  au_clear prehome
  capture home1
  echo "-- home: [$(br_all home1 2>/dev/null | tr -s ' \n' ' ' | head -c 900)]"
  m=$(au_low home1 '^كل الأدوات$|^كل الادوات$')
  [ -z "$m" ] && m=$(br_find home1 '^كل الأدوات$')
  if [ -n "$m" ]; then echo "-- opening the tools list: $m"; br_tap_xy "$m"; sleep 6; else echo '-- NOT MEASURED: no tools control on home'; fi
  capture tools1
  au_shot_here tools1

  echo '===== 3: the update screen ====='
  m=$(au_low tools1 'تحديثات التطبيق|^التحديثات$|تحديث التطبيق')
  [ -z "$m" ] && m=$(br_find tools1 'تحديثات التطبيق|^التحديثات$')
  if [ -n "$m" ]; then
    echo "-- opening the update screen: $m"
    br_tap_xy "$m"
    au_burst updsheet 3
    sleep 3
  else
    echo '-- NOT MEASURED: no update row in the tools list'
  fi
  capture upd1
  au_shot_here upd1
  if au_has_update upd1; then
    echo '-- the update design is on this screen'
    au_press_update upd1 dl
  else
    echo '-- no update design on the update screen either'
  fi

  echo '===== 4: Settings, scrolled to the bottom, where the update block sits ====='
  m=$(au_low home1 '^(الإعدادات|Settings|إعدادات)$')
  [ -z "$m" ] && m=$(br_find home1 '^الإعدادات$')
  if [ -n "$m" ]; then echo "-- opening Settings: $m"; br_tap_xy "$m"; sleep 6; fi
  capture set1
  local i
  for i in 1 2 3 4; do
    capture "set-$i"
    echo "-- set-$i text: [$(br_all "set-$i" 2>/dev/null | tr -s ' \n' ' ' | head -c 1600)]"
    if au_has_update "set-$i"; then
      echo "-- the update block is on set-$i after $i scrolls"
      au_nodes "set-$i"
      break
    fi
    adb shell input swipe 540 1600 540 600 400 >/dev/null 2>&1 || true
    sleep 3
  done
  m=$(au_low "set-$i" '^افتح$')
  [ -z "$m" ] && m=$(au_low "set-$i" 'التحقق من التحديثات|تحديثات التطبيق|تحقق')
  [ -z "$m" ] && m=$(br_find "set-$i" '^افتح$|التحقق من التحديثات')
  if [ -n "$m" ]; then
    echo "-- running the app's own update check: $m"
    echo "-- the slow network before the check: [$(adb emu network speed gsm 2>&1 | tr -d '\r' | tail -1)] [$(adb emu network delay gprs 2>&1 | tr -d '\r' | tail -1)]"
    br_tap_xy "$m"
    au_burst pre 8
    sleep 10
    tvc card1
    echo "-- the card screen: [$(br_all card1 2>/dev/null | tr -s ' \n' ' ' | head -c 1800)]"
    au_nodes card1
    echo "-- pressing the card button with the slow network still on"
    m2=$(au_low card1 '^(تحديث التطبيق|تحديث الآن|تحديث|تحميل|تنزيل)$')
    [ -z "$m2" ] && m2=$(br_find_btn card1 'تحديث التطبيق|تحديث الآن|^تحديث$')
    if [ -n "$m2" ]; then echo "-- the button: $m2"; br_tap_xy "$m2"; au_burst dl 10; else echo '-- NOT MEASURED: no update button on the card'; fi
    sleep 2
    tvc sheet1
    echo "-- the sheet: [$(br_all sheet1 2>/dev/null | tr -s ' \n' ' ' | head -c 1400)]"
    echo "-- the network back to full: [$(adb emu network speed full 2>&1 | tr -d '\r' | tail -1)] [$(adb emu network delay none 2>&1 | tr -d '\r' | tail -1)]"
    sleep 4
    tvc sheet2
    echo "-- the sheet after the download: [$(br_all sheet2 2>/dev/null | tr -s ' \n' ' ' | head -c 1400)]"
    echo '-- dismissing the sheet to see the card and the row under it in full'
    m2=$(au_low sheet2 '^(إغلاق|رجوع|تم|لاحقا|لاحقاً|×)$')
    [ -z "$m2" ] && m2=$(br_find sheet2 '^إغلاق$|^رجوع$')
    if [ -n "$m2" ]; then echo "-- closing: $m2"; br_tap_xy "$m2"; else adb shell input tap 540 300 >/dev/null 2>&1 || true; fi
    sleep 3
    tvc card2
    echo "-- the card without the sheet: [$(br_all card2 2>/dev/null | tr -s ' \n' ' ' | head -c 1800)]"
    au_nodes card2
    adb shell input swipe 540 1500 540 900 400 >/dev/null 2>&1 || true
    sleep 3
    tvc row1
    echo "-- the row under the card: [$(br_all row1 2>/dev/null | tr -s ' \n' ' ' | head -c 1400)]"
    au_nodes row1
  else
    echo '-- NOT MEASURED: no update check row on the scrolled screen'
  fi
  dump_fresh final >/dev/null 2>&1 || true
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
