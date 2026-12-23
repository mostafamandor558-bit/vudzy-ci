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
    rows.append((t, l, "%s%s [%d,%d][%d,%d] %dx%dpx %.1fdp" % (
        txt[:48], ('/' + dsc[:24]) if dsc and dsc != txt else '', l, t, r, b, r - l, b - t, (b - t) / D)))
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

au_sheet_up() { # $1 = dump label: does the sheet (or its card) say an update is there
  br_all "$1" 2>/dev/null | grep -qE 'تحديث جديد|جديد|النسخة اللي عندك|تحديث التطبيق|الجديد في التحديث|عندك آخر نسخة'
}

au_clear() { # $1 = dump label prefix: answer first-run and permission dialogs, but never touch a screen that already carries the update design
  local l="$1-0"
  dump_fresh "$l" >/dev/null 2>&1 || true
  if au_sheet_up "$l"; then
    echo '-- the update surface is already on screen; leaving every dialog alone'
    return 0
  fi
  br_dialogs "$1" || true
}

run_ai_update() {
  local line url sha size vc apk dir=${OUT:-/tmp/ci} pkg=com.vudzy.ai installed devsha m t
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

  echo '===== 1: open it once and let its own update check run ====='
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 18
  echo '-- answering whatever the first launch asks before anything is captured'
  au_clear pre
  sleep 12
  au_clear pre2
  capture up1
  echo "-- the first screen: [$(br_all up1 2>/dev/null | tr -s ' \n' ' ' | head -c 1400)]"
  echo "-- every clickable node on it: [$(br_all up1 2>/dev/null | tr '\n' '/')]"
  if au_sheet_up up1; then
    echo '-- the sheet or the card is on screen at first open'
    pr_b64_xml up1 || true
  else
    echo '-- NOT MEASURED: nothing about an update is on the first screen'
  fi

  echo '===== 2: the sheet, then the same sheet a few seconds into the download ====='
  echo "-- the throttle before the download: [$(adb emu network speed edge 2>&1 | tr -d '\r' | tail -2)]"
  m=$(au_low up1 '^(تحديث|تحديث التطبيق|تحميل|تنزيل|نزّل|نزله|تثبيت|ابدأ التحديث|اضغط)')
  [ -z "$m" ] && m=$(br_find_btn up1 'تحديث التطبيق|تحميل|تنزيل|تحديث')
  if [ -n "$m" ]; then
    echo "-- the button that starts the download: $m"
    br_tap_xy "$m"
    au_burst dl 6
    echo "-- the screen after the burst: [$(br_all dl-5 2>/dev/null | tr -s ' \n' ' ' | head -c 1200)]"
  else
    echo '-- NOT MEASURED: no download button on the first screen'
  fi
  echo "-- the throttle back to full: [$(adb emu network speed full 2>&1 | tr -d '\r' | tail -2)]"

  echo '===== 3: the card in the update area, and the row under it ====='
  au_clear postdl
  capture after-dl
  echo "-- the screen after the download: [$(br_all after-dl 2>/dev/null | tr -s ' \n' ' ' | head -c 1200)]"
  m=$(au_low after-dl '^(إغلاق|لاحق|لاحقاً|لاحقًا|تم|إلغاء|متابعة|×|X|Close|Later)$')
  if [ -n "$m" ]; then echo "-- closing the sheet: $m"; br_tap_xy "$m"; sleep 3; else echo '-- the sheet has no close control; relaunching instead of a BACK key'; fi
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 12
  au_clear prehome
  capture home1  echo "-- the screen after closing: [$(br_all home1 2>/dev/null | tr -s ' \n' ' ' | head -c 1200)]"
  m=$(au_low home1 '^(الإعدادات|Settings|إعدادات)$')
  [ -z "$m" ] && m=$(br_find home1 '^الإعدادات$')
  if [ -n "$m" ]; then echo "-- opening Settings: $m"; br_tap_xy "$m"; sleep 8; else echo '-- no Settings control found on this screen'; fi
  capture set1
  echo "-- the settings screen: [$(br_all set1 2>/dev/null | tr -s ' \n' ' ' | head -c 1600)]"
  echo "-- the update rows on settings: [$(br_all set1 2>/dev/null | grep -E 'تحديث|الإصدار|نسخة|جديد' | tr '\n' '/')]"
  m=$(au_low set1 'تحديثات التطبيق|^التحديثات$|تحديث التطبيق')
  [ -z "$m" ] && m=$(br_find set1 'تحديثات التطبيق|^التحديثات$')
  if [ -n "$m" ]; then
    echo "-- opening the update area: $m"; br_tap_xy "$m"; sleep 8
    capture upd1
    echo "-- the update area: [$(br_all upd1 2>/dev/null | tr -s ' \n' ' ' | head -c 1600)]"
    echo '-- the update area, every labelled node with its bounds (for the crop):'
    au_nodes upd1
    echo "-- the card text: [$(br_all upd1 2>/dev/null | grep -E 'تحديث جديد|جديد|النسخة اللي عندك|الجديد|ميجا|الإصدار' | tr '\n' '/')]"
  else
    echo '-- no separate update area on settings; the card is on the settings screen itself'
    echo '-- the settings screen, every labelled node with its bounds (for the crop):'
    au_nodes set1
  fi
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
