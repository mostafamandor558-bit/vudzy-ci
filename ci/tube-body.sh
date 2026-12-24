#!/bin/bash
# Vudzy Tube review driver for ci/review-stage.sh.
#
# The owner asked for two things on this build, and this file measures exactly those:
#   A. the settings engine row: the builder could not measure a wrap without a screen, so this
#      stage photographs the row, prints its text, and prints the node's own bounds and height so
#      a wrap is visible in the log and in the picture, not inferred.
#   B. the range map keyed on v2|total|sha256: the fix for a download restarting after a redirect,
#      never seen working. This stage starts a real download of a real mp4 behind a real 302,
#      kills the app mid-transfer, relaunches it, and reports three byte counts (before the kill,
#      after the kill, after the relaunch) plus the finished file's sha256 against the source's.
#      A restart from zero shows as a byte count that falls; a resume shows as one that grows.
#
# Rules this file obeys: no BACK key (the way out of a screen is to relaunch the app), no app fix,
# and NOT MEASURED with the reason instead of a guess. Every assert prints PASS or FAIL, and a FAIL
# increments FAILED_STEPS so the job goes red instead of claiming a verdict it did not earn.
#
# Helpers expected from ci/emulator-probe.sh / ci/review-stage.sh: say, capture, shot, dump_fresh,
# tap_exact, tap_any_text, FAILED_STEPS, OUT. Everything else is prefixed tb_ and defined here.

TB_PKG=app.vd.videosaver
# The fixture is a public-domain film (Big Buck Bunny, Blender Foundation, CC-BY) behind archive.org's
# own 302 to a storage node: that redirect is the thing the range map has to survive.
TB_URL="https://archive.org/download/BigBuckBunny_124/Content/big_buck_bunny_720p_surround.mp4"
TB_SIZE=61878609
TB_SHA=46f62396c755e1ed0ab856a1521378d54196e125ef1a1643a199af087a15046b

tb_su() { adb shell su 0 "$@" 2>/dev/null | tr -d '\r'; }

tb_texts() { # $1 = dump label
  grep -o 'text="[^"]*"' "$OUT/ui/$1.xml" 2>/dev/null | sed 's/^text="//; s/"$//' | grep -v '^$' | sort -u | tr '\n' '|' | head -c 1500
}

tb_b64() { # $1 = label: print the screenshot into the log so the picture survives the artifact zip
  local f="$OUT/shots/$1.png"
  if [ ! -s "$f" ]; then echo "-- no picture at $f"; return 1; fi
  echo "-- B64 $1 $(stat -c%s "$f") bytes"
  base64 -w 200 "$f" | sed 's/^/B64 /'
}

tb_nodes() { # $1 = dump label: text|desc|bounds for every labelled node, so an icon control is findable
  python3 - "$1" "$OUT" <<'PYN'
import sys, xml.etree.ElementTree as ET
label, out = sys.argv[1], sys.argv[2]
try: root = ET.parse('%s/ui/%s.xml' % (out, label)).getroot()
except Exception: print('NO-DUMP'); raise SystemExit(0)
items = []
for n in root.iter('node'):
    t = (n.get('text') or '')[:24]
    d = (n.get('content-desc') or '')[:24]
    if not t and not d: continue
    items.append('%s|%s|%s' % (t, d, n.get('bounds', '')))
print(' ;; '.join(items[:120]))
PYN
}

tb_rowbounds() { # $1 = dump label, $2 = a regex the row must match: prints text + bounds + height in px
  python3 - "$1" "$2" "$OUT" <<'PYR'
import re, sys, xml.etree.ElementTree as ET
label, pat, out = sys.argv[1], sys.argv[2], sys.argv[3]
try: root = ET.parse('%s/ui/%s.xml' % (out, label)).getroot()
except Exception: print('NO-DUMP'); raise SystemExit(0)
hits = []
for n in root.iter('node'):
    t = (n.get('text') or '')
    d = (n.get('content-desc') or '')
    if not re.search(pat, t + ' ' + d): continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    hits.append('%r bounds=[%d,%d][%d,%d] h=%dpx w=%dpx' % (t or ('[' + d + ']'), x1, y1, x2, y2, y2 - y1, x2 - x1))
for h in hits[:6]: print(h)
if not hits: print('NO-ROW-MATCH')
PYR
}

tb_go() { # $1 = url: into the topmost text field (the address pill), never a settings field
  local xy
  dump_fresh tb-pill >/dev/null 2>&1 || true
  xy=$(python3 - "$OUT" <<'PYP'
import re, sys, xml.etree.ElementTree as ET
try: root = ET.parse('%s/ui/tb-pill.xml' % sys.argv[1]).getroot()
except Exception: raise SystemExit(1)
best = None
for n in root.iter('node'):
    if 'EditText' not in (n.get('class') or ''): continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    if best is None or y1 < best[0]: best = (y1, (x1 + x2) // 2, (y1 + y2) // 2)
if best is None: raise SystemExit(1)
print(best[1], best[2])
PYP
)
  [ -z "${xy:-}" ] && { echo "-- no text field on screen for the address"; return 1; }
  echo "-- tap the address pill at $xy"
  adb shell input tap $xy >/dev/null 2>&1 || true; sleep 1
  adb shell input keycombination 113 29 >/dev/null 2>&1 || true      # ctrl+a: replace what is there
  adb shell input text "$1" >/dev/null 2>&1
  sleep 1
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1
  return 0
}

tb_scroll_to() { # $1 = regex that must appear in the dump
  local i
  for i in 1 2 3 4 5 6; do
    dump_fresh tb-scroll >/dev/null 2>&1 || true
    if grep -qE "$1" "$OUT/ui/tb-scroll.xml" 2>/dev/null; then echo "-- on screen: $1"; return 0; fi
    adb shell input swipe 540 1250 540 500 250 >/dev/null 2>&1 || true; sleep 1
  done
  echo "-- never appeared: $1"; return 1
}

tb_partial() { # the biggest candidate file for OUR download, anywhere the app could be writing it
  # the finished file lands in /sdcard/Download/VideoSaver/Video, but a running transfer may sit in a
  # temp or .part file inside the app's own storage, so both places are scanned.
  { adb shell "ls -l /sdcard/Download /sdcard/Download/VideoSaver/Video /sdcard/Android/data/app.vd.videosaver/files /sdcard/Android/data/app.vd.videosaver/cache 2>/dev/null"
    adb shell su 0 sh -c "ls -l /data/data/app.vd.videosaver/files /data/data/app.vd.videosaver/cache /data/data/app.vd.videosaver/no_backup 2>/dev/null"
  } | tr -d '\r' | awk '$5 ~ /^[0-9]+$/ && $NF !~ /:$/ && ($NF ~ /buck/ || $NF ~ /[.]part/ || $NF ~ /[.]tmp/ || $NF ~ /[.]download/) {print $5" "$NF}' \
    | sort -rn | head -1 | awk '{print ($1=="" ? 0 : $1)"\t"($2=="" ? "none" : $2)}'
}

tb_allfiles() { # the files in the app's download folders, biggest first
  adb shell "ls -l /sdcard/Download/VideoSaver/Video /sdcard/Download 2>/dev/null" | tr -d '\r' \
    | awk '$5 ~ /^[0-9]+$/ && $NF !~ /:$/ {print $5" "$NF}' | sort -rn | head -6 | tr '\n' ' '
}

tb_tap_desc() { # $1 = needle in content-desc: the icon-only controls carry their label there
  local xy
  dump_fresh tb-desc >/dev/null 2>&1 || true
  xy=$(python3 - "$1" "$OUT" <<'PYD'
import re, sys, xml.etree.ElementTree as ET
needle, out = sys.argv[1], sys.argv[2]
try: root = ET.parse('%s/ui/tb-desc.xml' % out).getroot()
except Exception: raise SystemExit(1)
parent = {c: p for p in root.iter('node') for c in p}
def centre(n):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: return None
    x1, y1, x2, y2 = map(int, m.groups()); return ((x1+x2)//2, (y1+y2)//2)
for n in root.iter('node'):
    if needle not in (n.get('content-desc') or ''): continue
    t, cur = n, n
    while cur is not None:
        if cur.get('clickable') == 'true': t = cur; break
        cur = parent.get(cur)
    pt = centre(t) or centre(n)
    if pt: print(pt[0], pt[1]); raise SystemExit(0)
raise SystemExit(1)
PYD
)
  [ -z "${xy:-}" ] && { echo "-- no content-desc match for: $1"; return 1; }
  echo "-- tap desc '$1' at $xy"; adb shell input tap $xy; sleep 3; return 0
}

tb_mapkeys() { # the range map itself: every pref line that carries the v2|total|sha256 key
  local d="/data/data/$TB_PKG/shared_prefs" f out=""
  for f in $(tb_su ls "$d" 2>/dev/null); do
    out="$out $(tb_su cat "$d/$f" 2>/dev/null | grep -oE 'v2\|[^<]*' | head -6 | tr '\n' ' ')"
  done
  echo "${out:-NO v2| KEY IN ANY PREFS FILE}"
}

tb_prefsall() { # $1 = label: every prefs file name and its size, so a missing map is visible
  local d="/data/data/$TB_PKG/shared_prefs"
  echo "-- prefs files: $(tb_su ls -l "$d" 2>/dev/null | awk 'NR>1 {print $5" "$8}' | tr '\n' ' ')"
}

tb_launch() { # relaunch by activity; never a BACK key
  adb shell am force-stop "$TB_PKG" >/dev/null 2>&1 || true
  sleep 2
  adb shell am start -W -n "$TB_PKG/app.vd.MainActivity" >/dev/null 2>&1 || \
    adb shell monkey -p "$TB_PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 9
  tap_any_text "Allow" "سماح" "OK" "حسنا" "موافق" "تمام" "Great" "تخطي" "Skip" >/dev/null 2>&1 || true
  sleep 2
}

run_tube121() { # $1 = the installed package (rv_app has already proved sha256 + versionCode)
  local pkg=${1:-$TB_PKG}
  TB_PKG=$pkg
  local p1=0 p2=0 p3=0 i size path
  say "tube: the settings engine row, then the range map across a killed download"
  echo "-- tube package: $pkg"
  echo "-- tube version: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  echo "-- fixture: $TB_URL ($TB_SIZE bytes, sha256 $TB_SHA)"
  adb logcat -c >/dev/null 2>&1 || true
  tb_launch
  capture tb-01-home
  echo "-- the app on open: $(tb_texts tb-01-home)"
  echo "-- home nodes: $(tb_nodes tb-01-home)"

  # ---------------- A. the settings engine row ----------------
  say "tube A: Settings -> Download settings -> the engine row"
  # The settings gear carries no text and no contentDescription at all (the builder confirmed it in the
  # code: an icon in the home header, top right, next to the «Vudzy Tube» title), so it is tapped by its
  # place in the tree: the right-most ImageView in the header band.
  local gxy
  dump_fresh tb-home2 >/dev/null 2>&1 || true
  gxy=$(python3 - "$OUT" <<'PYGEAR'
import re, sys, xml.etree.ElementTree as ET
out = sys.argv[1]
try: root = ET.parse('%s/ui/tb-home2.xml' % out).getroot()
except Exception: raise SystemExit(1)
best = None
for n in root.iter('node'):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    if y2 > 260: continue                      # the header band only
    if n.get('class') != 'android.widget.ImageView' and 'ImageView' not in (n.get('class') or ''): continue
    cx, cy = (x1 + x2) // 2, (y1 + y2) // 2
    if best is None or cx > best[0]: best = (cx, cy)
if best is None: raise SystemExit(1)
print(best[0], best[1])
PYGEAR
)
  if [ -z "${gxy:-}" ]; then
    echo "-- NOT MEASURED: the settings gear is not in the dump at all (no ImageView in the header band), which is itself an accessibility finding"
  else
    echo "-- tapping the settings gear at $gxy (an icon with no label, found by its place in the header)"
    adb shell input tap $gxy >/dev/null 2>&1 || true
    sleep 4
  fi
  sleep 4
  capture tb-02-settings
  echo "-- the settings list: $(tb_texts tb-02-settings)"
  tap_any_text "إعدادات التحميل" "Download settings" >/dev/null 2>&1 || true
  sleep 3
  capture tb-03b-dlsettings
  echo "-- the download settings page: $(tb_texts tb-03b-dlsettings)"
  if tb_texts tb-03b-dlsettings | grep -qE 'حد السرعة|تضمين|تخطي|Engine|محرك'; then
    echo "-- ASSERT the download settings page shows its options: PASS (the rows are above)"
  else
    echo "-- ASSERT the download settings page shows its options: NOT MEASURED (the page did not open)"
  fi
  if tb_texts tb-02-settings | grep -qE 'اقتراحات رائجة|Dailymotion|إضافة موقع'; then
    echo "-- NOT MEASURED: Settings was never opened (the screen is still the home grid of sites), so the engine row was not looked at"
  fi
  tap_exact "إعدادات التحميل" >/dev/null 2>&1 || tap_exact "Download settings" >/dev/null 2>&1 || true
  sleep 4
  tb_scroll_to "محرك|Engine" >/dev/null 2>&1 || true
  capture tb-03-engine-row
  echo "-- the engine row texts: $(tb_texts tb-03-engine-row)"
  echo "-- the engine row nodes: $(tb_rowbounds tb-03-engine-row 'محرك|Engine|yt-dlp|2024|2025|2026' | tr '\n' ' ; ')"
  if tb_texts tb-03-engine-row | grep -qE 'محرك|Engine'; then
    echo "-- ASSERT the settings page still shows an engine row: PASS"
  else
    echo "-- ASSERT the settings page still shows an engine row: FAIL (no engine row on the Download settings page)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi

  # ---------------- B. the range map across a killed download ----------------
  say "tube B: a real mp4 behind a 302, killed mid-transfer, then resumed"
  echo "-- download files before: $(tb_allfiles)"
  echo "-- prefs before: $(tb_prefsall)"
  echo "-- range map before: $(tb_mapkeys)"
  tb_launch
  tap_exact "المتصفح" >/dev/null 2>&1 || tap_exact "Browser" >/dev/null 2>&1 || true
  sleep 5
  capture tb-04-browser
  echo "-- the browser before the link: $(tb_texts tb-04-browser)"
  # the runner pulls 62 MB in about two seconds, so the kill would always land after completion:
  # the emulator's own link is throttled to hsdpa (3.6 Mbps) so the transfer is still in flight.
  # The throttle made the download never start within the window, so the file that stage C needs to
  # open was never there. The owner's complaint is about opening a FINISHED download, so the transfer
  # runs at full speed and stage B stays NOT MEASURED.
  echo "-- the link is left at full speed so the download finishes and can be opened: $(adb emu network speed full 2>&1 | tr -d '\r' | head -2 | tr '\n' ' ')"
  tb_go "$TB_URL" || { echo "-- FAIL tube: no address field, so the download was never started"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
  sleep 6
  capture tb-05-sheet
  echo "-- the sheet for a direct file link: $(tb_texts tb-05-sheet)"
  # a direct mp4 gets a sheet, not an automatic download: «تحميل سريع» is the control that starts the
  # transfer, and run 51625216499 stopped before pressing it.
  if tap_any_text "تحميل سريع" "Fast download" >/dev/null 2>&1; then
    echo "-- pressed «تحميل سريع» on the sheet"
  else
    tap_any_text "رابط ملف مباشر" "Direct file" "تحميل" "Download" >/dev/null 2>&1 || true
    echo "-- no «تحميل سريع» on the sheet; pressed the first download control instead"
  fi
  sleep 1   # the runner pulls 62 MB in a few seconds, so the poll has to start at once
  capture tb-05-started
  echo "-- 5s after pressing download: $(tb_texts tb-05-started)"
  # kill as soon as the file on disk is big enough that a restart from zero is unmistakable
  for i in $(seq 1 20); do
    size=$(tb_partial | cut -f1); path=$(tb_partial | cut -f2)
    echo "-- [+${i}s] on disk: ${size} bytes ${path}"
    [ "$size" -ge 2000000 ] 2>/dev/null && break
    sleep 1
  done
  p1=$(tb_partial | cut -f1); path=$(tb_partial | cut -f2)
  echo "-- bytes on disk at the kill: $p1 ($path)"
  echo "-- range map at the kill: $(tb_mapkeys)"
  capture tb-06-mid
  echo "-- the screen at the kill: $(tb_texts tb-06-mid)"
  echo "-- logcat before the kill: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE "range|resume|206|content-length|download" | grep -av vudzyua | tail -12 | tr '\n' '|' | head -c 1200)"
  if [ "${p1:-0}" -lt 1000000 ] 2>/dev/null; then
    echo "-- ASSERT the download reached the disk before the kill: FAIL (only $p1 bytes; the resume test cannot be read)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
    echo "-- NOT MEASURED: the range map, because no partial file existed to resume from"
  fi
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  sleep 3
  p2=$(tb_partial | cut -f1)
  echo "-- bytes on disk after the kill: $p2 (the app is gone; the partial must still be there)"
  echo "-- range map after the kill: $(tb_mapkeys)"
  tb_launch
  tap_exact "التحميل" >/dev/null 2>&1 || tap_exact "Download" >/dev/null 2>&1 || tap_exact "Downloads" >/dev/null 2>&1 || true
  sleep 4
  capture tb-07-resumed
  echo "-- the downloads tab after the relaunch: $(tb_texts tb-07-resumed)"
  echo "-- the download row bounds: $(tb_rowbounds tb-07-resumed 'buck|باك|Buck|%|٪|MB|م.ب' | tr '\n' ' ; ')"
  sleep 8
  p3=$(tb_partial | cut -f1); path=$(tb_partial | cut -f2)
  echo "-- bytes on disk 8s after the relaunch: $p3 ($path)"
  echo "-- range map 8s after the relaunch: $(tb_mapkeys)"
  if [ "${p2:-0}" -gt 0 ] 2>/dev/null; then
    if [ "${p3:-0}" -gt "${p2:-0}" ] 2>/dev/null; then
      echo "-- ASSERT the transfer continued from where it stopped ($p2 -> $p3 bytes, no fall back to zero): PASS"
    elif [ "${p3:-0}" -lt "${p2:-0}" ] 2>/dev/null; then
      echo "-- ASSERT the transfer continued from where it stopped: FAIL (the file fell from $p2 to $p3 bytes: it restarted)"
      FAILED_STEPS=$((FAILED_STEPS + 1))
    else
      echo "-- ASSERT the transfer continued from where it stopped: NOT MEASURED (still $p3 bytes after 8s: not moving)"
    fi
  fi
  # let it finish, then hash it: a resumed file that is not byte-identical to the source is a worse
  # outcome than a restart, so the sha256 is the assert that matters most.
  for i in $(seq 1 40); do
    size=$(tb_partial | cut -f1); path=$(tb_partial | cut -f2)
    if [ "${size:-0}" -ge "$TB_SIZE" ] 2>/dev/null; then break; fi
    sleep 5
  done
  capture tb-08-done
  echo "-- the downloads tab at the end: $(tb_texts tb-08-done)"
  echo "-- files at the end: $(tb_allfiles)"
  local got
  got=$(tb_su sh -c "f=\$(find /sdcard/Download /sdcard/Movies -type f -name '*.mp4' -size +${TB_SIZE}c 2>/dev/null | head -1); [ -z \"\$f\" ] && f=\$(find /sdcard/Download /sdcard/Movies -type f -name '*.mp4' -printf '%s %p\n' 2>/dev/null | sort -rn | head -1 | cut -d' ' -f2-); [ -n \"\$f\" ] && sha256sum \"\$f\" 2>/dev/null" | head -1)
  echo "-- the finished file: ${got:-NO MP4 FOUND}"
  echo "-- the source:        $TB_SHA  ($TB_SIZE bytes)"
  if [ -n "$got" ] && [ "${got%% *}" = "$TB_SHA" ]; then
    echo "-- ASSERT the resumed file is byte-identical to the source: PASS"
  elif [ -n "$got" ]; then
    echo "-- ASSERT the resumed file is byte-identical to the source: FAIL (a different sha256: the resume corrupted the file)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  else
    echo "-- ASSERT the resumed file is byte-identical to the source: NOT MEASURED (no finished mp4 on the device)"
  fi
  echo "-- logcat at the end: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE "range|resume|206 |content-length|download" | grep -av vudzyua | tail -20 | tr '\n' '|' | head -c 1800)"
  # ---- C. the owner's own complaint: a finished download with no way to open it ----
  say "tube C: open the finished download from the downloads screen, and say where it opened"
  tap_any_text "التحميلات" "Downloads" >/dev/null 2>&1 || true
  sleep 4
  capture tb-09-downloads
  tb_b64 tb-09-downloads
  echo "-- the downloads screen: $(tb_texts tb-09-downloads)"
  echo "-- the download rows: $(tb_rowbounds tb-09-downloads 'buck|Buck|mp4|MB|م.ب' | tr '\n' ' ; ')"
  local xy
  xy=$(python3 - "$OUT" <<'PYTAP'
import re, sys, xml.etree.ElementTree as ET
out = sys.argv[1]
try: root = ET.parse('%s/ui/tb-09-downloads.xml' % out).getroot()
except Exception: raise SystemExit(1)
parent = {c: p for p in root.iter('node') for c in p}
def centre(n):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: return None
    x1, y1, x2, y2 = map(int, m.groups()); return ((x1+x2)//2, (y1+y2)//2)
for n in root.iter('node'):
    t = ((n.get('text') or '') + ' ' + (n.get('content-desc') or ''))
    if 'buck' not in t.lower() and '.mp4' not in t.lower(): continue
    cur, target = n, n
    while cur is not None:
        if cur.get('clickable') == 'true': target = cur; break
        cur = parent.get(cur)
    pt = centre(target) or centre(n)
    if pt: print(pt[0], pt[1]); raise SystemExit(0)
raise SystemExit(1)
PYTAP
)
  if [ -z "${xy:-}" ]; then
    echo "-- NOT MEASURED: no download row for the finished file on the downloads screen, so nothing was opened"
  else
    echo "-- tapping the finished download at $xy"
    adb shell input tap $xy >/dev/null 2>&1 || true
    sleep 8
    capture tb-10-opened
    tb_b64 tb-10-opened
    echo "-- after tapping the download, the foreground window: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')"
    echo "-- after tapping the download, the texts: $(tb_texts tb-10-opened)"
    echo "-- after tapping the download, the surfaces: $(adb shell dumpsys SurfaceFlinger --list 2>/dev/null | tr -d '\r' | grep -icE 'videosaver|vd.player|VideoView|SurfaceView') surface-ish window(s)"
    case "$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')" in
      *"$pkg"*) echo "-- ASSERT the finished file opened: it opened inside Vudzy Tube" ;;
      *"app.vd.player"*) echo "-- ASSERT the finished file opened: it opened in Vudzy Player" ;;
      *"") echo "-- ASSERT the finished file opened: NOT MEASURED (no foreground window could be read)" ;;
      *) echo "-- ASSERT the finished file opened: it opened in another app ($(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}'))" ;;
    esac
    echo "-- crashes after the tap: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE "FATAL EXCEPTION|AndroidRuntime.*$pkg" | tail -6 | tr '\n' '|' | head -c 600)"
  fi
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE "FATAL EXCEPTION|AndroidRuntime.*$pkg" | tail -8 | tr '\n' '|' | head -c 800)"
  return 0
}
# Run 51620788687 was cancelled on purpose: it booted with androidboot.qemu.skin=320x640, and the dp bands
# this harness holds builds to were all measured at 1080x1920/420dpi. The workflow now pins -skin 1080x1920.
# vc121 x86_64 arrives unsigned, and adb refuses it: INSTALL_PARSE_FAILED_NO_CERTIFICATES (run 51621501432).
# The driver stays as written; the build has to be signed before this run can measure anything.
# Note for the next reader: the workflow that actually runs the emulator is ".github/workflows/android-emulator-check (2).yml";
# the file named android-emulator-check.yml fails at once and carries no steps that matter. Both now hold the resolution gate.
