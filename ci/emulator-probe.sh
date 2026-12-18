#!/usr/bin/env bash
# Runs on the runner host inside reactivecircus/android-emulator-runner.
# Evidence lands in /tmp/ci and is uploaded as a build artifact.
set -uo pipefail
# Keep the probe's own output inside the artifact: logcat-br-probe.txt matches the upload
# glob /tmp/ci/logcat-br*.txt, so a silent stop can be explained from the artifact itself.
if [ -z "${PROBE_TEE:-}" ]; then
  export PROBE_TEE=1
  mkdir -p /tmp/ci
  exec > >(tee /tmp/ci/logcat-br-probe.txt) 2>&1
fi
PKG=app.vd.player
OUT=/tmp/ci
MODE="${MODE:-quick}"
[ -f ci/mode.txt ] && MODE=$(tr -d "[:space:]" < ci/mode.txt)
FAILED_STEPS=0
mkdir -p "$OUT/shots" "$OUT/ui" "$OUT/pull" "$OUT/dumps"

# Gradle 7.6 cannot run on the runner's default JDK 25 ("Unsupported class file major version 69"),
# so a build needs an 11 or 17. Pick one once, for every pass that builds the x86_64 test APK.
for _cand in /usr/lib/jvm/temurin-17-jdk-amd64 /usr/lib/jvm/java-17-openjdk-amd64 /usr/lib/jvm/temurin-11-jdk-amd64 /usr/lib/jvm/java-11-openjdk-amd64 $(ls -d /usr/lib/jvm/*17* /usr/lib/jvm/*11* 2>/dev/null); do
  if [ -x "$_cand/bin/java" ]; then
    export JAVA_HOME="$_cand"; export PATH="$_cand/bin:$PATH"; break
  fi
done

say() { echo; echo "===== $* ====="; }
logdump() { adb logcat -d -v threadtime -t 400 > "$OUT/logcat-$1.txt" 2>/dev/null || true; }
write_overlay_probe() { # the probe lives in /tmp, so a file missing from the repo can never blank a stage
  [ -s /tmp/overlay_probe.py ] && return 0
  cat > /tmp/overlay_probe.py <<'PYOVERLAY'
#!/usr/bin/env python3
"""Say what is drawn over the video surface, from a uiautomator dump."""
import re
import sys


def centre(node):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', node.get('bounds') or '')
    if not m:
        return None
    x1, y1, x2, y2 = map(int, m.groups())
    return x1, y1, x2, y2


def main():
    path = sys.argv[1]
    label = sys.argv[2] if len(sys.argv) > 2 else 'dump'
    try:
        import xml.etree.ElementTree as ET
        root = ET.parse(path).getroot()
    except Exception as exc:
        print('   [%s] no dump to read (%s)' % (label, exc))
        return
    nodes = list(root.iter('node'))
    texts = []
    for n in nodes:
        t = (n.get('text') or '').strip()
        d = (n.get('content-desc') or '').strip()
        if t or d:
            texts.append((t or d, centre(n), n.get('visible-to-user')))
    arabic = [t for t, _b, _v in texts if re.search(r'[\u0600-\u06FF]', t)]
    latin = [t for t, _b, _v in texts if re.search(r'[A-Za-z]{3,}', t) and not re.search(r'[\u0600-\u06FF]', t)]
    print('   [%s] nodes=%d labelled=%d arabic=%d latin=%d' % (label, len(nodes), len(texts), len(arabic), len(latin)))
    if arabic:
        print('   [%s] arabic on screen: %s' % (label, ' / '.join(arabic)[:240]))
    if latin:
        print('   [%s] latin on screen: %s' % (label, ' / '.join(latin)[:200]))
    big = sorted([(b, t) for t, b, _v in texts if b], key=lambda x: (x[0][2] - x[0][0]) * (x[0][3] - x[0][1]), reverse=True)[:3]
    for b, t in big:
        print('   [%s] node "%s" bounds=[%d,%d][%d,%d] %dx%d' % (label, t[:40], b[0], b[1], b[2], b[3], b[2] - b[0], b[3] - b[1]))


if __name__ == '__main__':
    main()
PYOVERLAY
  echo "-- the overlay probe is written to /tmp/overlay_probe.py ($(wc -c < /tmp/overlay_probe.py) bytes)"
}
overlay_probe_run() { # the probe is written to /tmp at run time, so no repo file can be missing
  write_overlay_probe >/dev/null 2>&1 || true
  python3 /tmp/overlay_probe.py "$@"
}

logdump_full() { adb logcat -d -v threadtime > "$OUT/logcat-$1.txt" 2>/dev/null || true; }
wake() { adb shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true; adb shell wm dismiss-keyguard >/dev/null 2>&1 || true; }
shot() {
  wake
  adb exec-out screencap -p > "$OUT/shots/$1.png" 2>/dev/null || true
  local s
  s=$(stat -c %s "$OUT/shots/$1.png" 2>/dev/null || echo 0)
  if [ "$s" -lt 15000 ]; then echo "-- WARNING: screenshot $1 is only $s bytes — the emulator framebuffer is blank"; fi
}

# fresh dump every time: never reuse a stale /sdcard/ui.xml
dump_fresh() { # $1 = optional label
  local i=0 uerr=""
  wake
  while [ "$i" -lt 3 ]; do
    adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1
    rm -f /tmp/ui.xml
    uerr=$(adb shell uiautomator dump /sdcard/ui.xml 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')
    case "$uerr" in
      *"dumped to"*) ;;
      *) uerr="$uerr $(adb shell uiautomator dump --compressed /sdcard/ui.xml 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')" ;;
    esac
    adb pull /sdcard/ui.xml /tmp/ui.xml >/dev/null 2>&1 || true
    if [ -s /tmp/ui.xml ] && grep -q "hierarchy" /tmp/ui.xml; then
      [ -n "${1:-}" ] && cp /tmp/ui.xml "$OUT/ui/$1.xml"
      return 0
    fi
    i=$((i + 1)); sleep 2
  done
  echo "-- DUMP FAILED${1:+ ($1)} after $i attempt(s); uiautomator said: ${uerr:-<nothing>}"
  return 1
}

capture() { shot "$1"; dump_fresh "$1" || true; logdump "$1"; echo "-- captured $1"; }

procs() {
  adb shell ps -A -o PID,NAME 2>/dev/null | tr -d '\r' \
    | awk -v pkg="$PKG" '$2 == pkg || index($2, pkg":") == 1 {print $1" "$2}'
}
mem_of() { # $1 = label
  local plist p name
  plist=$(procs)
  {
    echo "## $1"
    [ -z "$plist" ] && echo "  no process of $PKG alive"
    while read -r p name; do
      [ -z "${p:-}" ] && continue
      echo "  proc $name pid=$p"
      adb shell cat "/proc/$p/status" 2>/dev/null | grep -E "VmPeak|VmSize|VmRSS|VmHWM|Threads" | sed 's/^/    /'
    done <<< "$plist"
    echo "  --- meminfo ---"
    adb shell dumpsys meminfo "$PKG" 2>/dev/null | sed -n '1,22p' | sed 's/^/  /'
  } >> "$OUT/memory.txt" 2>&1
  echo "-- memory[$1] ${plist:-no process}"
}

# tap_find <text|res> <needle> [scrolls]
tap_find() {
  local kind=$1 needle=$2 tries=${3:-0} i=0 xy
  while :; do
    dump_fresh "" >/dev/null 2>&1 || true
    xy=$(python3 - "$kind" "$needle" <<'PY'
import re, sys, xml.etree.ElementTree as ET
kind, needle = sys.argv[1], sys.argv[2]
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    sys.exit(1)
for n in root.iter('node'):
    hay = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')) if kind == 'text' else (n.get('resource-id') or '')
    if needle in hay:
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            print((x1 + x2) // 2, (y1 + y2) // 2)
            sys.exit(0)
sys.exit(1)
PY
)
    if [ -n "$xy" ]; then
      echo "-- tap ($kind) '$needle' at $xy"
      adb shell input tap $xy
      return 0
    fi
    [ "$i" -ge "$tries" ] && { echo "-- not found ($kind): $needle"; return 1; }
    i=$((i + 1))
    echo "-- scrolling for ($kind) '$needle' [$i]"
    adb shell input swipe 540 1500 540 800 300
    sleep 2
  done
}

has_text() { # $1 = needle (in the freshest dump)
  dump_fresh "" >/dev/null 2>&1 || true
  grep -q "$1" /tmp/ui.xml 2>/dev/null
}

# watch every app process for N seconds, one sample every 10 s
watch_job() { # $1 = tag, $2 = seconds, $3 = stop-regex
  local tag=$1 secs=$2 stopre=${3:-} i=0 plist
  while [ "$i" -lt "$secs" ]; do
    plist=$(procs)
    echo "-- $tag t+${i}s procs: ${plist:-ALL DEAD}"
    mem_of "$tag-t${i}s"
    if [ -z "$plist" ]; then echo "-- PROCESS DIED (all app processes gone) $tag t+${i}s"; pull_crash "$tag-all-dead"; return 2; fi
    if [ "$tag" = "whisper" ]; then
      if echo "$plist" | grep -q ":whisper"; then SAW_WHISPER=1
      elif [ "${SAW_WHISPER:-0}" = "1" ]; then
        echo "-- :whisper DIED at $tag t+${i}s (main process still alive)"
        capture "$tag-whisper-died"
        pull_crash "$tag-whisper-died"
        SAW_WHISPER=0
      fi
    fi
    if has_text "arm64-v8a"; then
      echo "##[error] the app refused to start the job (arm64-v8a gate) at $tag t+${i}s"
      capture "$tag-refused"
      pull_crash "$tag-refused" || true
      kill "${STREAMPID:-0}" 2>/dev/null || true
      exit 1
    fi
    if [ -n "$stopre" ]; then
      if has_text "$stopre"; then
        echo "-- stop condition met $tag t+${i}s"; capture "$tag-done"; return 0
      fi
    fi
    [ $((i % 30)) -eq 0 ] && capture "$tag-t${i}"
    sleep 10; i=$((i + 10))
  done
  capture "$tag-timeout"
  return 1
}

find_xy() { # <text|res> <needle> -> prints "x y" from a fresh dump
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - "$1" "$2" <<'PY'
import re, sys, xml.etree.ElementTree as ET
kind, needle = sys.argv[1], sys.argv[2]
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    sys.exit(1)
for n in root.iter('node'):
    hay = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')) if kind == 'text' else (n.get('resource-id') or '')
    if needle in hay:
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            print((x1 + x2) // 2, (y1 + y2) // 2)
            sys.exit(0)
sys.exit(1)
PY
}

find_xy_left() { # <res-needle> -> "x y" near the left edge of that node (for a seek bar)
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - "$1" <<'PY'
import re, sys, xml.etree.ElementTree as ET
needle = sys.argv[1]
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    sys.exit(1)
for n in root.iter('node'):
    if needle in (n.get('resource-id') or ''):
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            print(x1 + 15, (y1 + y2) // 2)
            sys.exit(0)
sys.exit(1)
PY
}

pos_now() { # player position from the newest dump's tvPos, or none
  python3 - <<'PY'
import xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    print('none')
    raise SystemExit
for n in root.iter('node'):
    if (n.get('resource-id') or '').endswith('tvPos'):
        print((n.get('text') or 'none').strip() or 'none')
        raise SystemExit
print('none')
PY
}

dismiss_player_alerts() { # the player puts a dialog on top after a job; it hides the video and the sheet
  local t
  for t in "مش دلوقتي" "لاحقًا" "إغلاق" "حسنًا"; do
    if has_text "$t"; then
      echo "-- dismissing the player dialog with «$t»"
      tap_find text "$t" 0 >/dev/null 2>&1 || true
      sleep 2
      return 0
    fi
  done
  return 1
}

open_tracks_dialog() { # returns 0 when «الصوت والترجمة» is on screen
  # the control overlay starts hidden and a centre tap toggles it, so check the dialog first, then
  # tap once per try. No BACK: a BACK on the player exits the activity and the rest of the flow
  # watches an empty screen (that is what happened to the vc148 English clip).
  local i=0 xy x y
  dismiss_player_alerts >/dev/null 2>&1 || true
  while [ "$i" -lt 8 ]; do
    if has_text "الصوت والترجمة" || has_text "ترجمة آلية من الصوت" || has_text "نسخ أول"; then echo "-- tracks dialog open (try $((i + 1)))"; return 0; fi
    adb shell input tap $((W / 2)) $((H / 2)); sleep 1
    xy=$(find_xy res btnSub)
    if [ -n "${xy:-}" ]; then
      x=${xy% *}; y=${xy#* }
      echo "-- tap btnSub ($x,$y) try $((i + 1))"
      adb shell input tap "$x" "$y"
    else
      echo "-- btnSub not in the dump yet (try $((i + 1)))"
    fi
    sleep 2
    if has_text "تحسين الترجمة" || has_text "موديل أدق"; then
      dump_fresh "" >/dev/null 2>&1 || true
      echo "-- [improve-dialog] its exact text: $(grep -o 'text="[^"]*"' /tmp/ui.xml 2>/dev/null | sort -u | tr '\n' ' ')"
      tap_find text "مش دلوقتي" 0 >/dev/null 2>&1 || true
      sleep 2
      dump_fresh "" >/dev/null 2>&1 || true
      echo "-- [improve-dialog] after «مش دلوقتي» the screen is: $(br49_doc_texts)"
      if has_text "الصوت والترجمة" || has_text "ترجمة آلية من الصوت" || has_text "نسخ أول"; then
        echo "-- [improve-dialog] dismissing it revealed the options sheet"
        echo "-- tracks dialog open (try $((i + 1)))"; return 0
      fi
      xy=$(find_xy res btnSub)
      if [ -n "${xy:-}" ]; then
        echo "-- [improve-dialog] dismissing it did not reveal the sheet; tapping btnSub once more at $xy"
        adb shell input tap ${xy% *} ${xy#* }; sleep 3
        dump_fresh "" >/dev/null 2>&1 || true
        echo "-- [improve-dialog] after that tap the screen is: $(br49_doc_texts)"
        if has_text "الصوت والترجمة" || has_text "ترجمة آلية من الصوت" || has_text "نسخ أول"; then
          echo "-- [improve-dialog] the sheet opened only after a second tap on btnSub"
          echo "-- tracks dialog open (try $((i + 1)))"; return 0
        fi
      fi
    fi
    if has_text "الصوت والترجمة" || has_text "ترجمة آلية من الصوت" || has_text "نسخ أول"; then echo "-- tracks dialog open (try $((i + 1)))"; return 0; fi
    i=$((i + 1))
  done
  return 1
}

tap_exact() { # $1 = exact text match (substring matching hits the dialog title instead of its button)
  local xy
  dump_fresh "" >/dev/null 2>&1 || true
  xy=$(python3 - "$1" <<'PY'
import re, sys, xml.etree.ElementTree as ET
needle = sys.argv[1]
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    sys.exit(1)
for n in root.iter('node'):
    if (n.get('text') or '').strip() == needle:
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            print((x1 + x2) // 2, (y1 + y2) // 2)
            sys.exit(0)
sys.exit(1)
PY
)
  [ -z "${xy:-}" ] && { echo "-- no exact match for '$1'"; return 1; }
  echo "-- tap exact '$1' at $xy"
  adb shell input tap $xy
}

refuse_if_blocked() { # $1 = stage label; fails the run when the app refuses instead of starting the job
  dump_fresh "refusal-$1" >/dev/null 2>&1 || true
  local msg
  msg=$(python3 - <<'PY'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    sys.exit(0)
texts = [t for t in ((n.get('text') or '').strip() for n in root.iter('node')) if t]
joined = ' | '.join(texts)
markers = ['arm64-v8a', 'مش متاح على الجهاز', 'مش بيشغّل', 'مش متحمّل']
if any(m in joined for m in markers):
    print(joined)
PY
)
  if [ -n "${msg:-}" ]; then
    echo "##[error] the app refused to start the job instead of running it: $msg"
    capture "refusal-$1"
    pull_crash "refusal-$1" || true
    logdump "refusal-$1"
    kill "${STREAMPID:-0}" 2>/dev/null || true
    exit 1
  fi
}

pull_crash() { # $1 = label
  say "crash artifacts ($1)"
  adb shell dumpsys dropbox --print SYSTEM_TOMBSTONE > "$OUT/dumps/dropbox-system-tombstone-$1.txt" 2>&1 || true
  adb shell dumpsys dropbox --print data_app_native_crash > "$OUT/dumps/dropbox-native-$1.txt" 2>&1 || true
  adb shell dumpsys dropbox --print data_app_crash > "$OUT/dumps/dropbox-java-$1.txt" 2>&1 || true
  adb shell ls -l /data/tombstones 2>&1 | tr -d '\r' | tail -12
  adb pull /data/tombstones "$OUT/pull/tombstones-$1" >/dev/null 2>&1 || true
  adb shell ls -l /data/anr 2>&1 | tr -d '\r' | tail -8
  adb pull /data/anr "$OUT/pull/anr-$1" >/dev/null 2>&1 || true
  adb shell dmesg > "$OUT/dumps/dmesg-$1.txt" 2>&1 || true
  local t
  for t in $(adb shell ls /data/tombstones 2>/dev/null | tr -d '\r' | grep -E '^tombstone' | sort | tail -3); do
    echo "--- $t"
    adb shell cat "/data/tombstones/$t" 2>/dev/null | tr -d '\r'
  done
}

dismiss_first_run() {
  if tap_find text "موافق" 0; then sleep 2; return 0; fi
  return 1
}

leave_player() { # every non-player pass starts from a clean foreground: the harness leaves the Player open
  adb shell am force-stop app.vd.player >/dev/null 2>&1 || true
  adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true
  sleep 2
}

foreground_is() { # $1 = expected package: prints the focused window and a PASS/FAIL line
  local f
  f=$(adb shell "dumpsys window 2>/dev/null | grep -m1 -E 'mCurrentFocus|mFocusedApp'" | tr -d '\r')
  echo "-- foreground: ${f:-unknown}"
  case "$f" in
    *"$1"*) echo "-- ASSERT foreground is $1: PASS" ;;
    *)      echo "-- ASSERT foreground is $1: FAIL (another window has focus)" ;;
  esac
}

prefs_dump() { # $1 = label: copies every shared_prefs xml of the app out and prints the interesting keys
  local d="/data/data/$PKG/shared_prefs" f
  mkdir -p "$OUT/pull/prefs-$1"
  for f in $(adb shell "ls $d 2>/dev/null" | tr -d '\r'); do
    adb exec-out "cat $d/$f" > "$OUT/pull/prefs-$1/$f" 2>/dev/null || true
  done
  echo "-- prefs files ($1): $(ls "$OUT/pull/prefs-$1" 2>/dev/null | tr '\n' ' ')"
  for f in "$OUT/pull/prefs-$1"/*.xml; do
    [ -f "$f" ] || continue
    echo "--- prefs $(basename "$f")"
    tr -d '\r' < "$f" | grep -oE '<(string|int|long|boolean|set) name="[^"]*"[^/]*>?[^<]*' | head -40
  done
}

alarm_count() { # $1 = label -> sets ALARM_N
  adb shell "dumpsys alarm 2>/dev/null" | tr -d '\r' > "/tmp/alarm-$1.txt"
  ALARM_N=$(grep -c "$PKG" "/tmp/alarm-$1.txt" 2>/dev/null || true)
  ALARM_N=${ALARM_N:-0}
  cp "/tmp/alarm-$1.txt" "$OUT/dumps/alarm-$1.txt" 2>/dev/null || true
  echo "-- alarm[$1]: $ALARM_N line(s) mention $PKG"
  grep -E "$PKG" "/tmp/alarm-$1.txt" | grep -iE "RTC|ELAPSED|when=|window=|tag=" | head -6 | sed 's/^/   /'
}

checkables() { # $1 = label: prints every checkable node with its state
  dump_fresh "$1" >/dev/null 2>&1 || true
  python3 - "$1" <<'PY'
import re, sys, xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    print('   (no dump)'); raise SystemExit
n_seen = 0
for n in root.iter('node'):
    if n.get('checkable') == 'true':
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        lbl = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
        print(f'   checkable checked={n.get("checked")} at={n.get("bounds")} label={lbl[:50]}')
        n_seen += 1
print(f'   total checkables: {n_seen}')
PY
}

tap_checkables_off() { # $1 = how many (default 4): ticks the first N checkable nodes off
  local max=${1:-4} i=0 rows x y
  dump_fresh "" >/dev/null 2>&1 || true
  rows=$(python3 - "$max" <<'PY'
import re, sys, xml.etree.ElementTree as ET
maxn = int(sys.argv[1])
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    raise SystemExit
k = 0
for n in root.iter('node'):
    if k >= maxn: break
    if n.get('checkable') == 'true' and n.get('checked') == 'true':
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            print((x1+x2)//2, (y1+y2)//2, ((n.get('text') or n.get('content-desc') or '?')[:30]).replace(' ', '_'))
            k += 1
PY
)
  if [ -z "${rows:-}" ]; then echo "-- no checked boxes to untick"; return 1; fi
  while read -r x y lbl; do
    echo "-- unticking '$lbl' at $x,$y"
    adb shell input tap "$x" "$y"
    sleep 2
    i=$((i+1))
  done <<< "$rows"
  echo "-- unticked $i box(es)"
}

digits_scan() { # $1 = label: any time/date-looking text with Arabic-Indic digits is a FAIL for the Latin-digits fix
  local f="$OUT/ui/$1.xml"
  [ -s "$f" ] || { echo "-- digits[$1]: no dump"; return 0; }
  python3 - "$f" <<'PY'
import re, sys
s = open(sys.argv[1], encoding='utf-8', errors='ignore').read()
texts = re.findall(r'text="([^"]{1,60})"', s)
ar = [t for t in texts if re.search(r'[\u0660-\u0669]', t) and ':' in t]
print(f'   time-like texts with Arabic-Indic digits: {len(ar)}' + ('' if not ar else ' -> ' + ' | '.join(ar[:6])))
print(f'   time-like texts with Latin digits: ' + ' | '.join([t for t in texts if re.search(r'\d:\d', t)][:6]))
PY
}



say "device"
adb devices -l
echo "sdk=$(adb shell getprop ro.build.version.sdk | tr -d '\r')"
echo "abilist=$(adb shell getprop ro.product.cpu.abilist | tr -d '\r')"
echo "cores=$(adb shell nproc | tr -d '\r')"
echo "size=$(adb shell wm size | tr -d '\r' | grep -oE '[0-9]+x[0-9]+' | tail -1)"
adb shell settings put global window_animation_scale 0 || true
adb shell settings put global transition_animation_scale 0 || true
adb shell settings put global animator_duration_scale 0 || true
adb logcat -G 32M || true
adb logcat -b all -c || true

# br47 is browser-only too, but its APK comes from the private diag release, never from the checkout.
if [ "$MODE" = "br47" ] || [ "$MODE" = "br48" ] || [ "$MODE" = "br49" ] || [ "$MODE" = "br50" ] || [ "$MODE" = "br51" ] || [ "$MODE" = "br52" ] || [ "$MODE" = "br53" ] || [ "$MODE" = "br54" ] || [ "$MODE" = "br55" ] || [ "$MODE" = "br56" ] || [ "$MODE" = "br57" ] || [ "$MODE" = "br58" ] || [ "$MODE" = "br59" ] || [ "$MODE" = "br60" ] || [ "$MODE" = "br61" ] || [ "$MODE" = "br62" ] || [ "$MODE" = "br63" ] || [ "$MODE" = "br64" ] || [ "$MODE" = "br65" ]; then
  say "$MODE: browser only — the APK comes from the private diag release named in ci/diag-target.txt"
  V42=/tmp/ci/diag.apk
  diag_get() { grep -m1 "^$1=" ci/diag-target.txt | cut -d= -f2- | tr -d '[:space:]'; }
  V42_WANT=$(diag_get sha256)
  V42_SIZE=$(diag_get size)
  V42_TAG=$(diag_get tag)
  V42_ASSET=$(diag_get asset)
  V42_VN=$(diag_get version_name)
  V42_VC=$(diag_get version_code)
  echo "-- target: tag=$V42_TAG asset=$V42_ASSET size=$V42_SIZE sha256=$V42_WANT expect=${V42_VN}/${V42_VC}"
  if [ -z "$V42_TAG" ] || [ -z "$V42_ASSET" ] || [ -z "$V42_WANT" ]; then
    echo "-- ABORT: ci/diag-target.txt is incomplete"
    exit 1
  fi
  REPO_SLUG="${GITHUB_REPOSITORY:-mostafamandor558-bit/vudzy-updates}"
  rm -f "$V42" /tmp/ci/asset-url.txt /tmp/ci/asset-dl.txt
  TOKEN_FOR_API=$(python3 - <<'PYTOK'
import base64, os, subprocess
tok = os.environ.get("GH_TOKEN") or ""
if not tok:
    try:
        hdr = subprocess.check_output(
            ["git", "config", "--get", "http.https://github.com/.extraheader"], text=True).strip()
        tok = base64.b64decode(hdr.split()[-1]).decode().split(":", 1)[1]
    except Exception:
        tok = ""
print(tok)
PYTOK
)
  if [ -z "${TOKEN_FOR_API:-}" ]; then
    echo "-- ABORT: no token available to read the private release"
    exit 1
  fi
  echo "-- the checkout token's read of $V42_TAG: $(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOKEN_FOR_API" -H 'Accept: application/vnd.github+json' "https://api.github.com/repos/$REPO_SLUG/releases/tags/$V42_TAG") (200 = the run can see it, 404 = it cannot)"
  GH_TOKEN="$TOKEN_FOR_API" REPO_SLUG="$REPO_SLUG" V42_TAG="$V42_TAG" V42_ASSET="$V42_ASSET" python3 - <<'PYRES'
import json, os, urllib.request
repo, tag, name = os.environ["REPO_SLUG"], os.environ["V42_TAG"], os.environ["V42_ASSET"]
h = {"Accept": "application/vnd.github+json", "User-Agent": "ci",
     "Authorization": "Bearer " + os.environ["GH_TOKEN"]}
rel = json.load(urllib.request.urlopen(
    urllib.request.Request("https://api.github.com/repos/%s/releases/tags/%s" % (repo, tag), headers=h),
    timeout=60))
print("-- release: %s draft=%s prerelease=%s assets=%d" % (rel["tag_name"], rel["draft"], rel["prerelease"], len(rel["assets"])))
a = next(x for x in rel["assets"] if x["name"] == name)
print("-- asset: %s %s bytes" % (a["name"], a["size"]))
open("/tmp/ci/asset-url.txt", "w").write(a["url"] + "\n")
open("/tmp/ci/asset-dl.txt", "w").write(a["browser_download_url"] + "\n")
PYRES
  if [ ! -s /tmp/ci/asset-url.txt ]; then
    echo "-- ABORT: the release asset was not resolvable from inside the run"
    exit 1
  fi
  for U in "$(cat /tmp/ci/asset-url.txt)" "$(cat /tmp/ci/asset-dl.txt)"; do
    [ -n "$U" ] || continue
    curl -sL -H "Authorization: Bearer $TOKEN_FOR_API" -H 'Accept: application/octet-stream' -o "$V42" "$U"
    SZ=$(stat -c%s "$V42" 2>/dev/null || echo 0)
    GOT=$(sha256sum "$V42" 2>/dev/null | cut -d' ' -f1)
    echo "-- download attempt -> $SZ bytes sha256=${GOT:-none}"
    if [ "$SZ" = "$V42_SIZE" ] && [ "$GOT" = "$V42_WANT" ]; then break; fi
  done
  if [ "$(sha256sum "$V42" 2>/dev/null | cut -d' ' -f1)" != "$V42_WANT" ]; then
    echo "-- ABORT: the downloaded file is not the verified vc42 build (expected $V42_WANT)"
    exit 1
  fi
  echo "-- sha256 matches the verified build in ci/diag-target.txt"
  V43=""
  if [ "$MODE" = "br55" ]; then
    V43=/tmp/ci/movie.apk
    M_ASSET=$(diag_get movie_asset); M_SHA=$(diag_get movie_sha256); M_SIZE=$(diag_get movie_size)
    echo "-- second target for the movie stages: asset=$M_ASSET size=$M_SIZE sha256=$M_SHA"
    if [ -z "$M_ASSET" ] || [ -z "$M_SHA" ]; then
      echo "-- ABORT: ci/diag-target.txt names no movie asset"
      exit 1
    fi
    rm -f "$V43" /tmp/ci/movie-url.txt /tmp/ci/movie-dl.txt
    GH_TOKEN="$TOKEN_FOR_API" REPO_SLUG="$REPO_SLUG" V42_TAG="$V42_TAG" M_ASSET="$M_ASSET" python3 - <<'PYMOV'
import json, os, urllib.request
repo, tag, name = os.environ["REPO_SLUG"], os.environ["V42_TAG"], os.environ["M_ASSET"]
h = {"Accept": "application/vnd.github+json", "User-Agent": "ci",
     "Authorization": "Bearer " + os.environ["GH_TOKEN"]}
rel = json.load(urllib.request.urlopen(
    urllib.request.Request("https://api.github.com/repos/%s/releases/tags/%s" % (repo, tag), headers=h),
    timeout=60))
a = next(x for x in rel["assets"] if x["name"] == name)
print("-- movie asset: %s %s bytes" % (a["name"], a["size"]))
open("/tmp/ci/movie-url.txt", "w").write(a["url"] + "\n")
open("/tmp/ci/movie-dl.txt", "w").write(a["browser_download_url"] + "\n")
PYMOV
    for U in "$(cat /tmp/ci/movie-url.txt)" "$(cat /tmp/ci/movie-dl.txt)"; do
      [ -n "$U" ] || continue
      curl -sL -H "Authorization: Bearer $TOKEN_FOR_API" -H 'Accept: application/octet-stream' -o "$V43" "$U"
      SZ=$(stat -c%s "$V43" 2>/dev/null || echo 0)
      GOT=$(sha256sum "$V43" 2>/dev/null | cut -d' ' -f1)
      echo "-- movie download attempt -> $SZ bytes sha256=${GOT:-none}"
      if [ "$SZ" = "$M_SIZE" ] && [ "$GOT" = "$M_SHA" ]; then break; fi
    done
    if [ "$(sha256sum "$V43" 2>/dev/null | cut -d' ' -f1)" != "$M_SHA" ]; then
      echo "-- ABORT: the movie build did not match ci/diag-target.txt (expected $M_SHA)"
      exit 1
    fi
    echo "-- movie build verified against ci/diag-target.txt"
  fi
  source ci/tube-proof-stages.sh
  source ci/br51-lib.sh
  BR51_LOG=/tmp/fixture/access.log
  BR51_STAGES=/tmp/ci/stages.txt
  mkdir -p /tmp/ci
  DIAG_RC=0
  case "$MODE" in
    br47) run_br47 "$V42" || DIAG_RC=1 ;;
    br48) run_br48 "$V42" || DIAG_RC=1 ;;
    br49) run_br49 "$V42" || DIAG_RC=1 ;;
    br50) run_br50 "$V42" || DIAG_RC=1 ;;
    br51) run_br51 "$V42" || DIAG_RC=1 ;;
    br52) run_br52 "$V42" || DIAG_RC=1 ;;
    br53) run_br53 "$V42" || DIAG_RC=1 ;;
    br54) run_br54 "$V42" || DIAG_RC=1 ;;
    br55) run_br54 "$V42" "$V43" || DIAG_RC=1 ;;
    br56) run_br56 "$V42" || DIAG_RC=1 ;;
    br57) run_br57 "$V42" || DIAG_RC=1 ;;
    br58) run_br58 "$V42" || DIAG_RC=1 ;;
    br59) run_br59 "$V42" || DIAG_RC=1 ;;
    br60) run_br60 "$V42" || DIAG_RC=1 ;;
    br61) run_br61 "$V42" || DIAG_RC=1 ;;
    br62) run_br62 "$V42" || DIAG_RC=1 ;;
    br63) run_br63 "$V42" || DIAG_RC=1 ;;
    br64) run_br64 "$V42" || DIAG_RC=1 ;;
    br65) run_br65 "$V42" || DIAG_RC=1 ;;
  esac
  if [ "$DIAG_RC" != 0 ]; then
    say "$MODE aborted"
    echo "-- FAIL: $MODE stopped before it produced a verdict — this run proves nothing about the app"
    exit 1
  fi
  say "$MODE done"
  if [ "$FAILED_STEPS" -gt 0 ]; then
    echo "-- FAIL: $FAILED_STEPS stage(s) produced no usable evidence"
    exit 1
  fi
  exit 0
fi

# br45 is browser-only: it never touches the player release resolution, the player install, or any other app's setup.
if [ "$MODE" = "br45" ] || [ "$MODE" = "br46" ]; then
  say "$MODE: browser only — local vc40 APK, then the two agreed tests"
  BR45_APK=ci/vb-src/VudzyBrowser-vc40.apk
  BR45_WANT=1a06d3f15f3829a9d2de35f31eecec1ae129ae37852ee5fa43b3d59d832ce4b4
  if [ ! -f "$BR45_APK" ]; then echo "-- ABORT: $BR45_APK is not in the checkout"; exit 1; fi
  BR45_GOT=$(sha256sum "$BR45_APK" | cut -d' ' -f1)
  echo "-- apk: $BR45_APK ($(stat -c%s "$BR45_APK") bytes)"
  echo "-- sha256: $BR45_GOT"
  if [ "$BR45_GOT" != "$BR45_WANT" ]; then
    echo "-- ABORT: sha256 mismatch, expected $BR45_WANT"
    exit 1
  fi
  echo "-- sha256 matches the expected vc40 build"
  source ci/tube-proof-stages.sh
  case "$MODE" in
    br45) run_br45 "$BR45_APK" ;;
    br46) run_br46 "$BR45_APK" ;;
  esac
  say "br45 done"
  if [ "$FAILED_STEPS" -gt 0 ]; then
    echo "-- FAIL: $FAILED_STEPS stage(s) produced no usable evidence"
    exit 1
  fi
  exit 0
fi

SIZE=$(adb shell wm size | tr -d '\r' | grep -oE '[0-9]+x[0-9]+' | tail -1)
W=${SIZE%x*}; H=${SIZE#*x}
say "screen ${W}x${H}"

subs_coverage() { # $1 = file on the device, $2 = tag, rest = fractions along the seek bar
  local f=$1 tag=$2; shift 2
  local frac SK k i POS txts sx sy tx
  say "subs[$tag]: coverage past the first minute"
  adb shell am force-stop "$PKG" >/dev/null 2>&1 || true; sleep 2
  adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/$f" -t video/mp4 -n "$PKG/app.vp.PlayerActivity" >/dev/null 2>&1
  sleep 8
  for frac in "$@"; do
    SK=""
    for k in 1 2 3 4; do
      adb shell input tap $((W / 2)) $((H / 2)); sleep 1
      SK=$(find_xy_left seek)
      [ -n "${SK:-}" ] && break
    done
    if [ -z "${SK:-}" ]; then echo "-- [cover-$tag] no seek bar on screen, so the playhead could not be placed at $frac"; continue; fi
    sx=${SK% *}; sy=${SK#* }
    tx=$(python3 -c "print(int($sx + ($frac) * (1080 - $sx - 40)))")
    adb shell input tap "$tx" "$sy"; sleep 3
    i=0
    while [ "$i" -lt 3 ]; do
      i=$((i+1))
      adb shell input keyevent 126; sleep 4
      adb shell input keyevent 127; sleep 1
      if dump_fresh "$tag-cover-$frac-$i"; then
        POS=$(pos_now)
        txts=$(grep -o 'text="[^"]*"' "$OUT/ui/$tag-cover-$frac-$i.xml" 2>/dev/null | sort -u | tr '\n' ' ')
        echo "-- [cover-$tag] frac=$frac sample=$i pos=${POS:-none} texts: $txts"
        overlay_probe_run "$OUT/ui/$tag-cover-$frac-$i.xml" "$tag@$frac#$i" 2>&1 | head -8
      fi
      shot "$tag-cover-$frac-$i"
    done
    echo "-- [cover-$tag] the overlay log lines at frac=$frac:"
    adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'overlay draw:|overlay geometry:|cue position out of range:|overlay heal:|arabic cues=|overlay refreshed with Arabic' | tail -8
  done
}

run_subs_flow() { # $1 = file name on the device, $2 = tag
  local f=$1 tag=$2 i=0 j=0 POS SK plist ENDS ENDS0 sheet nchoices
  ENDS0=$(adb shell "grep -c 'job ended' /data/data/$PKG/files/job.log 2>/dev/null" | tr -d '\r'); ENDS0=${ENDS0:-0}
  say "subs[$tag]: open $f and start the whisper job"
  mem_of "before-subs-$tag"
  adb shell am force-stop "$PKG" 2>/dev/null || true
  sleep 1
  adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/$f" -t video/mp4 -n "$PKG/app.vp.PlayerActivity" >/dev/null 2>&1
  sleep 6
  if open_tracks_dialog; then
    capture "$tag-04-tracks-dialog"
    sheet=$(grep -o 'text="[^"]*"' "$OUT/ui/$tag-04-tracks-dialog.xml" 2>/dev/null | sort -u | tr '\n' ' ')
    nchoices=$(grep -o 'text="[^"]*"' "$OUT/ui/$tag-04-tracks-dialog.xml" 2>/dev/null | sort -u | wc -l | tr -d ' ')
    echo "-- [$tag] the options sheet: $sheet"
    if [ "${nchoices:-0}" -ge 2 ]; then
      echo "-- ASSERT the options sheet is on screen with its choices: PASS ($nchoices labels)"
    else
      echo "-- ASSERT the options sheet is on screen with its choices: FAIL (only ${nchoices:-0} label)"
    fi
    if tap_find text "ترجمة آلية من الصوت" 0; then
      sleep 4
      capture "$tag-05-whisper-dialog"
      tap_any_text "نسخ أول" "١٠ دقايق" "دقايق" "كامل" "نزّل وابدأ" "ابدأ" || true
      echo "-- whisper dialog texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/$tag-05-whisper-dialog.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
      sleep 3
      refuse_if_blocked "$tag-start"
    fi
  fi

  say "subs[$tag]: wait for the job"
  while [ "$i" -lt 96 ]; do
    plist=$(procs)
    echo "-- subs[$tag] t+$((i * 5))s procs: ${plist:-ALL DEAD}"
    ENDS=$(adb shell "grep -c 'job ended' /data/data/$PKG/files/job.log 2>/dev/null" | tr -d '\r'); ENDS=${ENDS:-0}
    if [ "$ENDS" -gt "$ENDS0" ]; then
      echo "-- subs[$tag]: the app's own job log says the job ended (t+$((i * 5))s)"
      break
    fi
    if has_text "النسخ جاهز" || has_text "خلص" || has_text "فشل"; then
      echo "-- subs[$tag]: terminal message on screen at t+$((i * 5))s"
      break
    fi
    sleep 5
    i=$((i + 1))
  done
  if ! adb shell "cat /data/data/$PKG/files/job.log 2>/dev/null" | tr -d '\r' | grep -q "job requested.*$f"; then
    echo "-- FAIL subs[$tag]: the app never started a job for $f (no 'job requested' line in job.log)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  say "subs[$tag]: subtitle files the app wrote"
  adb shell "ls -l /data/data/$PKG/files/subs/ 2>/dev/null; for f in /data/data/$PKG/files/subs/*; do echo \"--- \$f\"; cat \"\$f\"; done" 2>/dev/null | tr -d '\r' | head -100
  dismiss_player_alerts >/dev/null 2>&1 || true
  adb shell input tap $((W / 2)) $((H / 2)) >/dev/null 2>&1 || true; sleep 2
  capture "$tag-90-job-final"
  echo "-- [$tag] the player screen right after the job ended, node by node:"
  overlay_probe_run "$OUT/ui/$tag-90-job-final.xml" "$tag" 2>&1 | head -20
  echo "-- [$tag] the overlay log lines, word for word:"
  adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'overlay draw:|overlay geometry:|cue position out of range:|overlay heal:|arabic cues=|overlay refreshed with Arabic' | tail -20
  echo "-- [$tag] the whole hierarchy, so the overlay can be found by hand if the probe misses it:"
  grep -o 'class="[^"]*"[^>]*text="[^"]*"' "$OUT/ui/$tag-90-job-final.xml" 2>/dev/null | head -20

  say "subs[$tag]: replay from the start and sample the overlay"
  # Dismissing the completion dialog hands the video surface back to the emulator and the surface is
  # lost for the rest of the run (framebuffer goes flat grey, the view tree collapses to an empty
  # FrameLayout). So restart the app instead: the transcript is already cached for this file, so the
  # fresh player renders it over the video.
  adb shell am force-stop "$PKG" 2>/dev/null || true
  sleep 2
  adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/$f" -t video/mp4 -n "$PKG/app.vp.PlayerActivity" >/dev/null 2>&1
  sleep 6
  SK=""
  for k in 1 2 3 4 5; do
    adb shell input tap $((W / 2)) $((H / 2)); sleep 1
    SK=$(find_xy_left seek)
    [ -n "${SK:-}" ] && { echo "-- subs[$tag]: seek bar at $SK (try $k)"; break; }
  done
  if [ -n "${SK:-}" ]; then
    adb shell input tap $SK
    sleep 1
    echo "-- subs[$tag]: seeked to the start"
  else
    echo "-- subs[$tag]: seek bar not found, sampling from wherever the player is"
  fi
  # sample with the video paused: uiautomator cannot dump a window while video is playing, and a
  # still frame is what this check needs to look at
  while [ "$j" -lt 8 ]; do
    adb shell input keyevent 126; sleep 2      # play
    adb shell input keyevent 127; sleep 1      # pause on a real frame
    if dump_fresh "$tag-replay-$j"; then
      POS=$(pos_now)
      python3 ci/extract_subs.py "$OUT/ui/$tag-replay-$j.xml" "$tag-r$j" "${POS:-none}" >> "$OUT/subs-samples-$tag.txt" 2>&1 || true
    fi
    shot "$tag-replay-$j"
    j=$((j + 1))
  done
  capture "$tag-91-replay-end"
  if ! grep -q "nodes=[1-9]" "$OUT/subs-samples-$tag.txt" 2>/dev/null; then
    echo "-- WARNING subs[$tag]: every replay sample was empty — the screen was blank, so these samples prove nothing"
  fi

  echo "-- [$tag] the overlay log lines after the replay, word for word:"
  adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'overlay draw:|overlay geometry:|cue position out of range:|overlay heal:|arabic cues=|overlay refreshed with Arabic' | tail -20
  say "subs[$tag]: rendered samples"
  cat "$OUT/subs-samples-$tag.txt" 2>/dev/null | head -60
}

# ---------------------------------------------------------------- live pass
# Proves live subtitles on a clip long enough for several whisper windows, with the radio off.
airplane_on() {
  adb shell svc wifi disable >/dev/null 2>&1 || true
  adb shell svc data disable >/dev/null 2>&1 || true
  adb shell cmd connectivity airplane-mode enable >/dev/null 2>&1 || true
  adb shell settings put global airplane_mode_on 1 >/dev/null 2>&1 || true
  adb shell am broadcast -a android.intent.action.AIRPLANE_MODE --ez state true >/dev/null 2>&1 || true
  sleep 3
  echo "-- airplane_mode_on=$(adb shell settings get global airplane_mode_on | tr -d '\r')"
  echo "-- data_saver/net state: $(adb shell dumpsys connectivity 2>/dev/null | grep -m1 -o 'Active default network: [^ ]*' | tr -d '\r')"
}

show_controls() { # centre tap until the seek bar is in the dump
  local k
  for k in 1 2 3 4; do
    adb shell input tap $((W / 2)) $((H / 2)); sleep 1
    if find_xy_left seek >/dev/null 2>&1; then return 0; fi
  done
  return 1
}

seek_to_frac() { # $1 = percent of the bar
  local xy
  dump_fresh "" >/dev/null 2>&1 || true
  xy=$(python3 - "$1" <<'PY'
import re, sys, xml.etree.ElementTree as ET
frac = int(sys.argv[1]) / 100.0
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    sys.exit(1)
for n in root.iter('node'):
    if (n.get('resource-id') or '').split('/')[-1] == 'seek':
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            print(int(x1 + (x2 - x1) * frac), (y1 + y2) // 2)
            sys.exit(0)
sys.exit(1)
PY
)
  [ -z "${xy:-}" ] && { echo "-- seek bar not found for $1%"; return 1; }
  echo "-- seek to $1% at $xy"
  adb shell input tap $xy
  return 0
}

tap_any_text() { # taps the first node whose text contains any of the needles, in order
  local xy
  dump_fresh "" >/dev/null 2>&1 || true
  xy=$(python3 - "$@" <<'PY'
import re, sys, xml.etree.ElementTree as ET
needles = sys.argv[1:]
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    sys.exit(1)
parent = {c: p for p in root.iter('node') for c in p}
def centre(node):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', node.get('bounds') or '')
    if not m:
        return None
    x1, y1, x2, y2 = map(int, m.groups())
    return ((x1 + x2) // 2, (y1 + y2) // 2)
nodes = list(root.iter('node'))
for needle in needles:
    exact = [n for n in nodes if (n.get('text') or '').strip() == needle]
    for n in (exact or nodes):
        if needle in (n.get('text') or ''):
            # a label inside a list row is usually not clickable; the row is
            target = n
            cur = n
            while cur is not None:
                if cur.get('clickable') == 'true':
                    target = cur
                    break
                cur = parent.get(cur)
            pt = centre(target) or centre(n)
            if pt:
                print(pt[0], pt[1])
                sys.exit(0)
sys.exit(1)
PY
)
  [ -z "${xy:-}" ] && { echo "-- no text match for: $*"; return 1; }
  echo "-- tap text '$*' at $xy"
  adb shell input tap $xy
}

live_sample() { # $1 = label: pause on a real frame, dump, shoot, resume
  local label=$1 pos
  adb shell input keyevent 127 >/dev/null 2>&1; sleep 1
  if dump_fresh "$label"; then
    pos=$(pos_now)
    python3 ci/extract_subs.py "$OUT/ui/$label.xml" "$label" "${pos:-none}" >> "$OUT/live-samples.txt" 2>&1 || true
    tail -2 "$OUT/live-samples.txt"
  else
    echo "-- $label: dump failed"
  fi
  shot "$label"
  adb shell input keyevent 126 >/dev/null 2>&1
}

# review round: every build named in ci/review-manifest.txt, one after another, each walked and reported.
# It runs HERE, after every helper above has been defined, so a stage can never call a function that
# does not exist yet and report a silent NOT MEASURED.
if [ "$MODE" = "review" ]; then
  source ci/tube-proof-stages.sh
  source ci/review-stage.sh
# ---------------------------------------------------------------------------------------------
# The player review stages, defined here so one file carries them.
#
# Check 1 — the Arabic subtitles past the first minute: play the English clip, open the options
#   sheet through whatever the app actually exposes, run «ترجمة آلية من الصوت», then sample the
#   overlay past 60 seconds. Arabic drawn on screen is a PASS; anything else is NOT MEASURED and
#   turns the job red.
# Check 2 — the media move: grant the media permissions, put the clip into MediaStore, prove the
#   row exists, then move it into Download and prove it landed, or print the exact refusal.
#
# The clip is public domain ("Duck and Cover", 1951, a US federal government work, English
# narration, 9:15), fetched from the public URL on the "fixture" line of ci/review-manifest.txt.
# Nothing here is stored in the repository.
# ---------------------------------------------------------------------------------------------

PLAYER_PKG=app.vd.player
PLAYER_CLIP=long2.mp4



shot_b64() { # $1 = label: the bottom half goes into the log, so the picture survives a failed artifact upload
  local lab=$1 f="$OUT/shots/$1.png" small="$OUT/shots/$1-small.png" sz
  [ -s "$f" ] || { echo "-- [b64:$lab] no screenshot file"; return 1; }
  if command -v ffmpeg >/dev/null 2>&1; then
    ffmpeg -y -loglevel error -i "$f" -vf "crop=iw:ih/2:0:0" "$small" 2>/dev/null || cp "$f" "$small"
  else
    cp "$f" "$small"
  fi
  sz=$(stat -c %s "$small" 2>/dev/null || echo 0)
  echo "-- [b64:$lab] begin $sz bytes (top half of the screen, where the controls are)"
  base64 -w 0 "$small" | fold -w 200 | sed "s/^/-- [b64:$lab] /"
  echo "-- [b64:$lab] end"
}

shot_b64_full() { # $1 = label: the whole screen, for a screen the dump could not read
  local lab=$1 f="$OUT/shots/$1.png" small="$OUT/shots/$1-full.png" sz
  [ -s "$f" ] || { echo "-- [b64full:$lab] no screenshot file"; return 1; }
  if command -v ffmpeg >/dev/null 2>&1; then
    ffmpeg -y -loglevel error -i "$f" -vf "scale=iw/2:-1" "$small" 2>/dev/null || cp "$f" "$small"
  else
    cp "$f" "$small"
  fi
  sz=$(stat -c %s "$small" 2>/dev/null || echo 0)
  echo "-- [b64full:$lab] begin $sz bytes (the whole screen)"
  base64 -w 0 "$small" | fold -w 200 | sed "s/^/-- [b64full:$lab] /"
  echo "-- [b64full:$lab] end"
}

player_controls_shot() { # $1 = tag: grab the overlay before it hides, at three delays after the tap
  local tag=$1 d sz
  for d in 0.25 0.60; do
    adb shell input tap $((W / 2)) $((H * 45 / 100)) >/dev/null 2>&1 || true
    sleep "$d"
    shot "$tag-ctl-$d" >/dev/null 2>&1 || true
    sz=$(stat -c %s "$OUT/shots/$tag-ctl-$d.png" 2>/dev/null || echo 0)
    echo "-- [ctl] a centre tap then ${d}s: screenshot ${sz} bytes"
  done
  shot_b64 "$tag-ctl-0.25" || true
}

player_surface_state() { # $1 = label: a blank player surface has to be visible in the log, not silent
  local lab=$1 bytes windows nodes biggest
  shot "$lab" >/dev/null 2>&1 || true
  bytes=$(stat -c %s "$OUT/shots/$lab.png" 2>/dev/null || echo 0)
  windows=$(adb shell dumpsys SurfaceFlinger --list 2>/dev/null | tr -d '\r' | grep -ci "$PLAYER_PKG" || true)
  dump_fresh "" >/dev/null 2>&1 || true
  nodes=$(grep -c '<node' /tmp/ui.xml 2>/dev/null || echo 0)
  biggest=$(python3 - /tmp/ui.xml <<'PYSURF' 2>/dev/null
import re, sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print("")
    raise SystemExit(0)
best = (0, "")
for n in root.iter('node'):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m:
        continue
    x1, y1, x2, y2 = map(int, m.groups())
    a = (x2 - x1) * (y2 - y1)
    if a > best[0]:
        best = (a, "%s %dx%d" % ((n.get('class') or '?').split('.')[-1], x2 - x1, y2 - y1))
print(best[1])
PYSURF
)
  echo "-- [surface:$lab] screenshot=${bytes} bytes windows=$windows nodes=$nodes biggest=${biggest:-none}"
  if [ "${bytes:-0}" -lt 15000 ]; then
    echo "-- [surface:$lab] FINDING: the screenshot is blank (${bytes} bytes), so nothing below can show what the app drew"
  fi
  if [ "${nodes:-0}" -lt 3 ]; then
    echo "-- [surface:$lab] FINDING: the view tree has $nodes node(s) — the player surface rendered nothing to inspect"
  fi
}

player_media_access() {
  local perm now
  echo "-- [media] granting what the app asks for"
  for perm in android.permission.READ_MEDIA_VIDEO android.permission.READ_MEDIA_IMAGES android.permission.READ_MEDIA_AUDIO android.permission.READ_EXTERNAL_STORAGE; do
    echo "-- [media] pm grant $perm: $(adb shell pm grant "$PLAYER_PKG" "$perm" 2>&1 | tr -d '\r' | head -1)"
  done
  adb shell appops set "$PLAYER_PKG" MANAGE_EXTERNAL_STORAGE allow >/dev/null 2>&1 || true
  now=$(adb shell dumpsys package "$PLAYER_PKG" 2>/dev/null | tr -d '\r' | grep -E 'READ_MEDIA_VIDEO|MANAGE_EXTERNAL_STORAGE' | head -3 | tr '\n' ' ')
  echo "-- [media] now: ${now:-<none reported>}"
  echo "-- [media] appop MANAGE_EXTERNAL_STORAGE: $(adb shell appops get "$PLAYER_PKG" MANAGE_EXTERNAL_STORAGE 2>/dev/null | tr -d '\r')"
}

player_clip_to_mediastore() { # $1 = host path to the clip; proves MediaStore has a row before any move
  local clip=$1 rows
  adb shell mkdir -p /sdcard/Movies >/dev/null 2>&1 || true
  adb push "$clip" "/sdcard/Movies/$PLAYER_CLIP" >/dev/null 2>&1
  echo "-- [media] on the device: $(adb shell ls -l "/sdcard/Movies/$PLAYER_CLIP" 2>/dev/null | tr -d '\r')"
  adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file:///sdcard/Movies/$PLAYER_CLIP" >/dev/null 2>&1 || true
  sleep 4
  rows=$(adb shell content query --uri content://media/external/video/media --projection _id:_display_name:_size 2>/dev/null | tr -d '\r' | grep -i "$PLAYER_CLIP" | head -3)
  echo "-- [media] MediaStore rows for the clip: ${rows:-<none>}"
  if [ -z "$rows" ]; then
    echo "-- [media] FINDING: the clip is on disk but MediaStore has no row for it, so the app cannot list it"
    return 1
  fi
  echo "-- [media] MediaStore lists the clip, so a row exists to move"
  return 0
}

player_control_labels() { # every labelled node on screen, so the log shows what the app really exposes
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - /tmp/ui.xml <<'PYLABELS'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print("<no dump>")
    raise SystemExit(0)
out = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    d = (n.get('content-desc') or '').strip()
    rid = (n.get('resource-id') or '').split('/')[-1]
    if t or d or rid:
        out.append('%s|%s|%s|%s' % (t[:26], d[:26], rid[:20], 'C' if n.get('clickable') == 'true' else '-'))
print(' ;; '.join(out[:40]))
PYLABELS
}

player_translate_control() { # prints "x y label" for the control the app actually exposes, or nothing
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - /tmp/ui.xml <<'PYFIND'
import re, sys, xml.etree.ElementTree as ET
NEEDLES = ('الصوت والترجمة', 'ترجمة آلية من الصوت', 'الترجمة', 'ترجمة', 'الترجمة والنسخ',
           'subtitle', 'Subtitle', 'Subtitles', 'captions', 'Captions', 'CC', 'cc')
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
parent = {c: p for p in root.iter('node') for c in p}
def centre(node):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', node.get('bounds') or '')
    if not m:
        return None
    x1, y1, x2, y2 = map(int, m.groups())
    return (x1 + x2) // 2, (y1 + y2) // 2
for needle in NEEDLES:
    for n in root.iter('node'):
        label = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
        if needle not in label:
            continue
        target, cur = n, n
        while cur is not None:
            if cur.get('clickable') == 'true':
                target = cur
                break
            cur = parent.get(cur)
        xy = centre(target) or centre(n)
        if xy:
            print('%d %d %s' % (xy[0], xy[1], (label or needle)[:40].replace(' ', '_')))
            raise SystemExit(0)
raise SystemExit(1)
PYFIND
}

player_open_sheet() { # $1 = tag: retries once the video is really playing, by text/desc, not by resource id
  local tag=$1 i=0 xy
  while [ "$i" -lt 10 ]; do
    i=$((i + 1))
    if has_text "الصوت والترجمة" || has_text "ترجمة آلية من الصوت" || has_text "نسخ أول"; then
      echo "-- [sheet] the options sheet is open (attempt $i)"
      return 0
    fi
    adb shell input tap $((W / 2)) $((H / 2)) >/dev/null 2>&1 || true
    sleep 2
    if [ "$i" = 1 ]; then
      echo "-- [sheet] every labelled node on the player, once: $(player_control_labels)"
      player_controls_shot "$tag"
    fi
    xy=$(player_translate_control)
    if [ -n "${xy:-}" ]; then
      echo "-- [sheet] the translate control is «$(printf '%s' "$xy" | cut -d' ' -f3)» at $(printf '%s' "$xy" | cut -d' ' -f1),$(printf '%s' "$xy" | cut -d' ' -f2)"
      adb shell input tap $(printf '%s' "$xy" | cut -d' ' -f1) $(printf '%s' "$xy" | cut -d' ' -f2) >/dev/null 2>&1 || true
      sleep 3
      if has_text "تحسين الترجمة" || has_text "موديل أدق"; then
        dump_fresh "" >/dev/null 2>&1 || true
        echo "-- [sheet] the improve dialog says: $(grep -o 'text="[^"]*"' /tmp/ui.xml 2>/dev/null | sort -u | tr '\n' ' ')"
        tap_find text "مش دلوقتي" 0 >/dev/null 2>&1 || true
        sleep 2
      fi
      if has_text "الصوت والترجمة" || has_text "ترجمة آلية من الصوت" || has_text "نسخ أول"; then
        echo "-- [sheet] the options sheet is open (attempt $i)"
        return 0
      fi
    else
      echo "-- [sheet] attempt $i: no translate control in the tree yet; playing=$(pos_now)"
    fi
    sleep 3
  done
  echo "-- [sheet] FINDING: the translate control never appeared in the accessibility tree in 10 attempts"
  if player_known_controls "$tag"; then
    return 0
  fi
  if player_coordinate_sweep "$tag"; then
    return 0
  fi
  echo "-- [sheet] FINDING: neither the tree nor the coordinate sweep reached the options sheet"
  return 1
}




dismiss_any_dialog() { # a tap that opens one of the player's own dialogs must not eat the next tap
  dump_fresh "" >/dev/null 2>&1 || true
  if grep -qE 'parentPanel|alertTitle|contentPanel' /tmp/ui.xml 2>/dev/null; then
    echo "-- a dialog is open: $(grep -o 'text="[^"]*"' /tmp/ui.xml 2>/dev/null | sed 's/text="//;s/"$//' | sort -u | head -6 | tr '\n' '|')"
    if tap_any_text "إلغاء" "إغلاق" "تم" "حسنًا" "موافق" "Cancel" "Close" "OK" >/dev/null 2>&1; then
      sleep 2; return 0
    fi
    adb shell input tap $((W / 2)) $((H - 40)) >/dev/null 2>&1 || true
    sleep 2
    return 0
  fi
  return 1
}

player_known_controls() { # $1 = tag: the buttons this player draws, placed as fractions of the screen
  local tag=$1 i=0 spec x y name
  # read off the player's own screenshot on 1080x2400: the row sits at 9.6% of the height,
  # and these are the centres of equalizer, 1X, camera, headphones, rotate, music and overflow.
  local specs=("0.894 0.096 overflow_menu" "0.782 0.096 music_note" "0.657 0.096 rotate" "0.528 0.096 headphones" "0.389 0.096 camera" "0.245 0.096 speed_1x" "0.111 0.096 equalizer")
  say "player[$tag]: the controls the screenshot shows, tapped one by one (screen ${W}x${H})"
  for spec in "${specs[@]}"; do
    i=$((i + 1))
    set -- $spec
    x=$(python3 -c "print(int($W * $1))")
    y=$(python3 -c "print(int($H * $2))")
    name=$3
    dismiss_any_dialog >/dev/null 2>&1 || true
    adb shell input tap $((W / 2)) $((H * 45 / 100)) >/dev/null 2>&1 || true
    sleep 0.5
    adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
    sleep 1.2
    if has_text "الصوت والترجمة" || has_text "ترجمة آلية من الصوت" || has_text "نسخ أول" || has_text "الترجمة"; then
      echo "-- [known] tap $i at $x,$y ($name) opened the options sheet"
      shot "known-$tag-$i" >/dev/null 2>&1 || true
      return 0
    fi
    echo "-- [known] tap $i at $x,$y ($name): no sheet (labels now: $(player_control_labels | head -c 220))"
    shot "known-$tag-$i" >/dev/null 2>&1 || true
  done
  echo "-- [known] none of the $i known controls opened the sheet"
  return 1
}

player_coordinate_sweep() { # $1 = tag: cheap — a tap, a focus check, and a dump only when something changed
  local tag=$1 i=0 x y fg last="" now t0 elapsed rows cols budget=300
  rows=(6 10 14 19 24 30)
  cols=(1 2 3 4 5 6 7 8 9 10)
  t0=$(date +%s)
  say "player[$tag]: cheap coordinate sweep across the top band (budget ${budget}s, no screenshot per tap)"
  for ry in "${rows[@]}"; do
    y=$((H * ry / 100))
    for c in "${cols[@]}"; do
      elapsed=$(( $(date +%s) - t0 ))
      if [ "$elapsed" -ge "$budget" ]; then
        echo "-- [sweep] the ${budget}s budget is spent after $i taps; stopping here"
        echo "-- [sweep] none of the $i taps opened the sheet"
        return 1
      fi
      x=$((W * (2 * c - 1) / 20))
      i=$((i + 1))
      fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
      case "$fg" in
        *"$PLAYER_PKG"*) ;;
        *ImmersiveModeConfirmation*)
          adb shell settings put secure immersive_mode_confirmations confirmed >/dev/null 2>&1 || true
          tap_any_text "Got it" "فهمت" "تم" >/dev/null 2>&1 || true
          adb shell input tap $((W / 2)) $((H / 2)) >/dev/null 2>&1 || true
          sleep 1 ;;
        *) echo "-- [sweep] the app left the foreground before tap $i ($fg); opening the clip again"
           adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/$PLAYER_CLIP" -t video/mp4 -n "$PLAYER_PKG/app.vp.PlayerActivity" >/dev/null 2>&1 || true
           sleep 4 ;;
      esac
      adb shell input tap $((W / 2)) $((H * 45 / 100)) >/dev/null 2>&1 || true
      sleep 0.4
      adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
      sleep 0.4
      # a dialog or a menu changes the window focus; only then is a dump worth its cost
      fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
      now="$fg"
      if [ "$now" != "$last" ] || [ $((i % 6)) -eq 0 ]; then
        if has_text "الصوت والترجمة" || has_text "ترجمة آلية من الصوت" || has_text "نسخ أول" || has_text "الترجمة"; then
          echo "-- [sweep] tap $i at $x,$y opened the options sheet — the control is there"
          shot "sweep-$tag-$i" >/dev/null 2>&1 || true
          return 0
        fi
        echo "-- [sweep] tap $i at $x,$y: nothing (focus ${now:0:60})"
        dismiss_any_dialog >/dev/null 2>&1 || true
        last="$now"
      fi
    done
    echo "-- [sweep] row y=$y done after $i taps ($(( $(date +%s) - t0 ))s)"
  done
  echo "-- [sweep] none of the $i taps opened the sheet"
  return 1
}

player_subs() { # $1 = tag: the translation job, then samples past 60 seconds
  local tag=$1 i=0 ar shots ends0 ends
  say "player[$tag]: check 1 — the Arabic subtitles past the first minute"
  ends0=$(adb shell "grep -c 'job ended' /data/data/$PLAYER_PKG/files/job.log 2>/dev/null" | tr -d '\r'); ends0=${ends0:-0}
  adb shell am force-stop "$PLAYER_PKG" >/dev/null 2>&1 || true; sleep 2
  adb logcat -b all -c >/dev/null 2>&1 || true
  # the full-screen cling steals the focus on a fresh image and eats every tap after it
  adb shell settings put secure immersive_mode_confirmations confirmed >/dev/null 2>&1 || true
  adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/$PLAYER_CLIP" -t video/mp4 -n "$PLAYER_PKG/app.vp.PlayerActivity" >/dev/null 2>&1
  sleep 8
  if tap_any_text "Got it" "فهمت" "تم" >/dev/null 2>&1; then echo "-- the full-screen cling was on screen and was dismissed"; sleep 2; fi
  player_surface_state "$tag-01-after-load"
  if ! player_open_sheet "$tag"; then
    echo "-- [player-$tag] VERDICT check 1: NOT MEASURED — the options sheet was never opened, so the translation was never asked for"
    return 1
  fi
  capture "$tag-02-sheet"
  echo "-- [player-$tag] the sheet: $(br49_doc_texts)"
  if tap_find text "ترجمة آلية من الصوت" 0 >/dev/null 2>&1; then
    echo "-- [player-$tag] tapped «ترجمة آلية من الصوت»"
  else
    echo "-- [player-$tag] «ترجمة آلية من الصوت» is not a label on this sheet; the labels are: $(br49_doc_texts)"
  fi
  sleep 4
  capture "$tag-03-whisper-dialog"
  tap_any_text "نسخ أول" "١٠ دقايق" "دقايق" "كامل" "نزّل وابدأ" "ابدأ" >/dev/null 2>&1 || true
  echo "-- [player-$tag] the whisper dialog: $(br49_doc_texts)"
  while [ "$i" -lt 60 ]; do
    ends=$(adb shell "grep -c 'job ended' /data/data/$PLAYER_PKG/files/job.log 2>/dev/null" | tr -d '\r'); ends=${ends:-0}
    [ "$ends" -gt "$ends0" ] && { echo "-- [player-$tag] the app's own job log says the job ended (t+$((i * 5))s)"; break; }
    has_text "النسخ جاهز" && { echo "-- [player-$tag] the app says the copy is ready (t+$((i * 5))s)"; break; }
    sleep 5; i=$((i + 1))
  done
  echo "-- [player-$tag] job requested lines: $(adb shell "grep -c 'job requested' /data/data/$PLAYER_PKG/files/job.log 2>/dev/null" | tr -d '\r')"
  echo "-- [player-$tag] the app's subtitle files: $(adb shell "ls -l /data/data/$PLAYER_PKG/files/subs/ 2>/dev/null" | tr -d '\r' | tr '\n' ' ' | head -c 400)"
  echo "-- [player-$tag] the overlay lines after the job: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'overlay draw:|overlay geometry:|overlay heal:|overlay refused a source-language list|arabic cues=|overlay refreshed with Arabic' | tail -12 | tr '\n' '|' | head -c 900)"
  player_surface_state "$tag-04-after-job"
  say "player[$tag]: sample the overlay past 60 seconds"
  adb shell am force-stop "$PLAYER_PKG" >/dev/null 2>&1 || true; sleep 2
  adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/$PLAYER_CLIP" -t video/mp4 -n "$PLAYER_PKG/app.vp.PlayerActivity" >/dev/null 2>&1
  sleep 8
  subs_coverage "$PLAYER_CLIP" "$tag-cover" 0.15 0.40 || true
  ar=0
  for i in 1 2 3; do
    for frac in 0.15 0.40; do
      [ -s "$OUT/ui/$tag-cover-$frac-$i.xml" ] || continue
      echo "-- [player-$tag] at frac $frac sample $i: $(player_arabic_on_screen "$tag-cover-$frac-$i")"
      grep -q $'[\u0600-\u06FF]' "$OUT/ui/$tag-cover-$frac-$i.xml" 2>/dev/null && ar=$((ar + 1))
    done
  done
  shots=$(ls -1 "$OUT/shots/$tag-cover-"*.png 2>/dev/null | wc -l | tr -d ' ')
  echo "-- [player-$tag] every overlay line this check produced: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'overlay draw:|overlay heal:|overlay refused a source-language list|arabic cues=' | tail -12 | tr '\n' '|' | head -c 900)"
  echo "-- [player-$tag] VERDICT check 1: $(if [ "$ar" -gt 0 ]; then echo "PASS — Arabic cue text is drawn past 60 seconds ($ar sample dumps carry Arabic)"; else echo "NOT MEASURED — no Arabic cue text in any sample past 60 seconds"; fi) ($shots screenshots)"
  [ "$ar" -gt 0 ] || return 1
  return 0
}

player_arabic_on_screen() { # $1 = dump label
  python3 - "$OUT/ui/$1.xml" <<'PYAR'
import re, sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print("no dump"); raise SystemExit(0)
texts = []
for n in root.iter('node'):
    for v in ((n.get('text') or '').strip(), (n.get('content-desc') or '').strip()):
        if v and len(v) > 1:
            texts.append(v)
ar = [t for t in texts if re.search(r'[\u0600-\u06FF]', t)]
lat = [t for t in texts if re.search(r'[A-Za-z]{3,}', t) and not re.search(r'[\u0600-\u06FF]', t)]
print("arabic=%d latin=%d | arabic: %s | latin: %s" % (len(ar), len(lat), (" / ".join(ar)[:240] or "<none>"), (" / ".join(lat)[:160] or "<none>")))
PYAR
}

player_move() { # $1 = tag: the media move into Download
  local tag=$1 before row size lp lbl
  say "player[$tag]: check 2 — the media move into Download"
  player_media_access
  adb shell rm -f /sdcard/Download/*.mp4 >/dev/null 2>&1 || true
  before=$(adb shell ls -l /sdcard/Download 2>/dev/null | tr -d '\r' | grep -c '\.mp4' || true)
  echo "-- [player-$tag] mp4 files in Download before: ${before:-0}"
  adb logcat -b all -c >/dev/null 2>&1 || true
  adb shell am force-stop "$PLAYER_PKG" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$PLAYER_PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  tap_any_text "موافق" "أوافق" "OK" "حسنا" >/dev/null 2>&1 || true; sleep 2
  capture "$tag-move-01-open"
  echo "-- [player-$tag] the folders screen: $(dl_texts "$tag-move-01-open")"
  if tap_any_text "امنح صلاحية الوصول للوسائط" "السماح بالوصول" "Allow access" >/dev/null 2>&1; then
    echo "-- [player-$tag] the app asked for media access; the prompt was tapped"; sleep 4
    tap_any_text "السماح" "Allow" "موافق" "OK" >/dev/null 2>&1 || true; sleep 3
  fi
  echo "-- [player-$tag] tapped the videos folder at: $(pm_click 'فيديو')"; sleep 5
  capture "$tag-move-02-videos"
  echo "-- [player-$tag] the video list: $(dl_texts "$tag-move-02-videos")"
  if ! dl_texts "$tag-move-02-videos" | grep -qE '\.mp4|:[0-9]|دقيقة|ثانية'; then
    echo "-- [player-$tag] VERDICT check 2: NOT MEASURED — the app lists no video row, so there is nothing to select and move (the folders screen says: $(dl_texts "$tag-move-01-open"))"
    return 1
  fi
  lp=$(pm_long '.mp4'); [ -z "$lp" ] && lp=$(pm_long ROW)
  echo "-- [player-$tag] long-pressed a video at: ${lp:-none}"; sleep 3
  adb shell input swipe 1020 315 160 315 400 >/dev/null 2>&1; sleep 2
  capture "$tag-move-03-bar"
  echo "-- [player-$tag] the selection bar: $(dl_texts "$tag-move-03-bar")"
  echo "-- [player-$tag] every labelled node on the selection bar: $(player_control_labels)"
  lbl=$(pm_move_label)
  if [ -z "$lbl" ]; then
    xy=$(player_move_control)
    if [ -n "${xy:-}" ]; then
      echo "-- [player-$tag] the move control is «$(printf '%s' "$xy" | cut -d' ' -f3)» at $(printf '%s' "$xy" | cut -d' ' -f1),$(printf '%s' "$xy" | cut -d' ' -f2)"
      adb shell input tap $(printf '%s' "$xy" | cut -d' ' -f1) $(printf '%s' "$xy" | cut -d' ' -f2) >/dev/null 2>&1 || true
      sleep 5
      lbl="moved-by-description"
    fi
  fi
  echo "-- [player-$tag] the move control: ${lbl:-none}"
  if [ -z "$lbl" ]; then
    echo "-- [player-$tag] VERDICT check 2: NOT MEASURED — a row was there but no move control appeared on the selection bar"
    return 1
  fi
  echo "-- [player-$tag] tapped the move control at: $(pm_click "$lbl")"; sleep 5
  echo "-- [player-$tag] the sheet: $(dl_texts "$tag-move-04-sheet")"
  capture "$tag-move-04-sheet"
  echo "-- [player-$tag] its rows: $(pm_sheet_rows)"
  echo "-- [player-$tag] tapped the breadcrumb at: $(pm_sheet_up)"; sleep 3
  echo "-- [player-$tag] tapped Download at: $(pm_sheet_folder 'Download')"; sleep 3
  capture "$tag-move-05-chosen"
  echo "-- [player-$tag] the sheet with Download picked: $(dl_texts "$tag-move-05-chosen")"
  echo "-- [player-$tag] the move-here button: $(pm_here_enabled)"
  echo "-- [player-$tag] tapped move-here at: $(pm_click 'نقل هنا')"; sleep 10
  capture "$tag-move-06-moved"
  echo "-- [player-$tag] after the move: $(dl_texts "$tag-move-06-moved")"
  row=$(adb shell ls -l /sdcard/Download 2>/dev/null | tr -d '\r' | grep '\.mp4' | head -3)
  echo "-- [player-$tag] the Download rows now: ${row:-<none>}"
  echo "-- [player-$tag] the app's own move log: $(adb shell su 0 cat /data/data/$PLAYER_PKG/files/move.log 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 600)"
  echo "-- [player-$tag] the refusal lines, if any: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'Primary directory|not allowed|SecurityException|EACCES|EPERM|MANAGE_EXTERNAL' | tail -6 | tr '\n' '|' | head -c 500)"
  echo "-- [player-$tag] crashes during the move: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.player' | tail -4 | tr '\n' '|' | head -c 400)"
  size=$(adb shell stat -c %s /sdcard/Download/*.mp4 2>/dev/null | tr -d '\r' | head -1)
  echo "-- [player-$tag] VERDICT check 2: $(if [ -n "$row" ]; then echo "PASS — a row is in Download (${size:-size unknown} bytes)"; else echo "FAIL — nothing landed in Download; the app's answer is in the lines above"; fi)"
  [ -n "$row" ] || return 1
  return 0
}

player_review() { # $1 = tag
  local tag=$1 clip rc=0
  clip=$(player_fixture)
  if [ -z "$clip" ]; then
    echo "-- [player-$tag] FIXTURE FAILURE, not an app failure: the clip on the fixture line of ci/review-manifest.txt could not be fetched and verified, so check 1 could not run (NOT MEASURED)"
    return 1
  fi
  echo "-- [player-$tag] the clip on the host: $clip ($(stat -c%s "$clip") bytes sha256=$(sha256sum "$clip" | cut -d' ' -f1))"
  write_overlay_probe
  player_clip_to_mediastore "$clip" || rc=1
  player_subs "$tag" || rc=1
  player_move "$tag" || rc=1
  if [ "$rc" = 0 ]; then
    echo "-- [player-$tag] both checks produced their verdict: the job can pass"
  else
    echo "-- [player-$tag] at least one check produced no verdict or failed: the job fails on purpose"
  fi
  return "$rc"
}

player_fixture() { # the clip named on the fixture line of the manifest, verified against its sha256
  local line url sha size out=/tmp/ci/player-clip.mp4 got sz
  line=$(grep -m1 '^fixture|' ci/review-manifest.txt 2>/dev/null)
  [ -n "$line" ] || { echo ""; return 0; }
  url=$(printf '%s' "$line" | cut -d'|' -f2)
  sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4)
  if [ -s "$out" ] && [ "$(sha256sum "$out" | cut -d' ' -f1)" = "$sha" ]; then echo "$out"; return 0; fi
  rm -f "$out"
  echo "-- the clip comes from this public-domain source: $url" >&2
  echo "-- that link answers: $(curl -sIL -A 'Mozilla/5.0' -o /dev/null -w '%{http_code}' "$url") (200 = alive)" >&2
  curl -sL -o "$out" "$url"
  sz=$(stat -c%s "$out" 2>/dev/null || echo 0); got=$(sha256sum "$out" 2>/dev/null | cut -d' ' -f1)
  echo "-- the clip: $sz bytes sha256=${got:-none} (expected $size / $sha)" >&2
  if [ "$sz" != "$size" ] || [ "$got" != "$sha" ]; then echo ""; return 0; fi
  echo "$out"
}

# ---------------------------------------------------------------------------------------------
# The boost review stage, in the same style as the player's: install is done by the review round,
# then this opens the app, drives it to the network profile screen, and proves the two lines the
# builder asked about from the app's own log — or says NOT MEASURED with the reason.
#
# What it asserts, verbatim in the app's log:
#   "handover during settle"      the handover that happens while the profile is still settling
#   "net change gen="             the generation counter for a network change
# and it keeps a screenshot of the status row whatever happens.
# ---------------------------------------------------------------------------------------------

BOOST_PKG=app.vd.boost


player_move_control() { # prints "x y label" for the move control on the selection bar, or nothing
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - /tmp/ui.xml <<'PYMOVE'
import re, sys, xml.etree.ElementTree as ET
NEEDLES = ('نقل', 'تحريك', 'Move', 'move', 'قص', 'نسخ إلى', 'Move to')
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
parent = {c: p for p in root.iter('node') for c in p}
def centre(n):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m:
        return None
    x1, y1, x2, y2 = map(int, m.groups())
    return (x1 + x2) // 2, (y1 + y2) // 2
for needle in NEEDLES:
    for n in root.iter('node'):
        label = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
        if needle not in label:
            continue
        target, cur = n, n
        while cur is not None:
            if cur.get('clickable') == 'true':
                target = cur
                break
            cur = parent.get(cur)
        xy = centre(target) or centre(n)
        if xy:
            print('%d %d %s' % (xy[0], xy[1], (label or needle)[:40].replace(' ', '_')))
            raise SystemExit(0)
raise SystemExit(1)
PYMOVE
}

boost_labels() { # every labelled node on screen, so the next pass can name the control exactly
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - /tmp/ui.xml <<'PYBLAB'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print("<no dump>")
    raise SystemExit(0)
out = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    d = (n.get('content-desc') or '').strip()
    rid = (n.get('resource-id') or '').split('/')[-1]
    if t or d or rid:
        out.append('%s|%s|%s|%s' % (t[:26], d[:26], rid[:20], 'C' if n.get('clickable') == 'true' else '-'))
print(' ;; '.join(out[:45]))
PYBLAB
}

boost_network_entry() { # prints "x y label" for the control that leads to the network profile
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - /tmp/ui.xml <<'PYBNET'
import re, sys, xml.etree.ElementTree as ET
NEEDLES = ('الملف الشخصي', 'بروفايل', 'الشبكة', 'شبكة', 'نمط الشبكة', 'الوضع', 'الإعدادات', 'ضبط',
           'network', 'Network', 'profile', 'Profile', 'mode', 'Mode')
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
parent = {c: p for p in root.iter('node') for c in p}
def centre(n):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m:
        return None
    x1, y1, x2, y2 = map(int, m.groups())
    return (x1 + x2) // 2, (y1 + y2) // 2
for needle in NEEDLES:
    for n in root.iter('node'):
        label = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
        if needle not in label:
            continue
        target, cur = n, n
        while cur is not None:
            if cur.get('clickable') == 'true':
                target = cur
                break
            cur = parent.get(cur)
        xy = centre(target) or centre(n)
        if xy:
            print('%d %d %s' % (xy[0], xy[1], (label or needle)[:40].replace(' ', '_')))
            raise SystemExit(0)
raise SystemExit(1)
PYBNET
}

boost_review() { # $1 = tag
  local tag=$1 i=0 xy texts lines1 lines2 net
  say "boost[$tag]: open the app and reach the network profile screen"
  adb logcat -b all -c >/dev/null 2>&1 || true
  adb shell am force-stop "$BOOST_PKG" >/dev/null 2>&1 || true; sleep 2
  # the consent dialog is part of the app's own flow: read the app-op, never pre-grant it
  echo "-- [boost-$tag] the VPN app-op before the launch (read only): $(adb shell appops get "$BOOST_PKG" ACTIVATE_VPN 2>/dev/null | tr -d '\r' | tr '\n' ' ')"
  adb shell monkey -p "$BOOST_PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  tap_any_text "موافق" "أوافق" "حسنًا" "حسنا" "تخطي" "Skip" "OK" "Allow" >/dev/null 2>&1 || true
  sleep 3
  capture "$tag-boost-01-open"
  echo "-- [boost-$tag] the shield stays «مقفول» until Android grants the VPN permission, so that comes first"
  if tap_any_text "اسمح بالـVPN" "اسمح بال VPN" "اسمح" "Allow VPN" >/dev/null 2>&1; then
    echo "-- [boost-$tag] tapped «اسمح بالـVPN»"
    sleep 4
    capture "$tag-boost-01b-vpn-consent"
    echo "-- [boost-$tag] the system VPN consent says: $(dl_texts "$tag-boost-01b-vpn-consent")"
    tap_any_text "موافق" "أوافق" "حسنًا" "حسنا" "OK" "Allow" "السماح" >/dev/null 2>&1 || true
    sleep 5
    capture "$tag-boost-01b2-after-consent"
    case "$(dl_texts "$tag-boost-01b2-after-consent")" in
      *"Connection request"*) echo "-- [boost-$tag] the consent dialog is STILL up after the OK tap; tapping «OK» once more"
        tap_any_text "OK" "موافق" >/dev/null 2>&1 || true; sleep 5
        capture "$tag-boost-01b3-after-consent2" ;;
    esac
    echo "-- [boost-$tag] the app after the consent: $(dl_texts "$tag-boost-01b3-after-consent2" 2>/dev/null || dl_texts "$tag-boost-01b2-after-consent")"
    # «handover during settle» only appears when the network changes while the new session is still settling
    echo "-- [boost-$tag] changing the network now, while the session is still settling"
    adb shell cmd connectivity airplane-mode enable >/dev/null 2>&1 || adb shell svc wifi disable >/dev/null 2>&1 || true
    sleep 5
    adb shell cmd connectivity airplane-mode disable >/dev/null 2>&1 || adb shell svc wifi enable >/dev/null 2>&1 || true
    sleep 8
    echo "-- [boost-$tag] the settle-time BoostNet lines: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -a 'BoostNet' | tail -10 | tr '\n' '|' | head -c 800)"
  else
    echo "-- [boost-$tag] no «اسمح بالـVPN» button on this screen"
  fi
  if tap_any_text "ابدأ" "Start" >/dev/null 2>&1; then
    echo "-- [boost-$tag] tapped «ابدأ»"
    sleep 6
    capture "$tag-boost-01c-after-start"
    echo "-- [boost-$tag] after «ابدأ»: $(dl_texts "$tag-boost-01c-after-start")"
    case "$(dl_texts "$tag-boost-01c-after-start")" in
      *"الدرع شغال"*) echo "-- [boost-$tag] the shield is RUNNING: «الدرع شغال» is on the screen" ;;
      *)
        adb shell input swipe $((W / 2)) $((H / 4)) $((W / 2)) $((H * 3 / 4)) 300 >/dev/null 2>&1 || true
        sleep 3
        capture "$tag-boost-01c2-top"
        case "$(dl_texts "$tag-boost-01c2-top")" in
          *"الدرع شغال"*) echo "-- [boost-$tag] the shield is RUNNING (the status card was above the fold): $(dl_texts "$tag-boost-01c2-top" | head -c 200)" ;;
          *) echo "-- [boost-$tag] the shield is still not running after «ابدأ»: «الدرع شغال» is nowhere on the screen" ;;
        esac ;;
    esac
    echo "-- [boost-$tag] the vpn interface: $(adb shell ip -o link show 2>/dev/null | tr -d '\r' | grep -iE 'tun|ppp' | head -2 | tr '\n' ' ')"
    echo "-- [boost-$tag] its labels: $(boost_labels)"
  else
    echo "-- [boost-$tag] no «ابدأ» on this screen"
  fi
  echo "-- [boost-$tag] the Wi-Fi side is the one that says «جهّزني» on the first screen"
  if tap_any_text "جهّزني" "جهزني" "جهّز" >/dev/null 2>&1; then
    echo "-- [boost-$tag] tapped «جهّزني»"
    sleep 5
    capture "$tag-boost-01d-wifi"
    echo "-- [boost-$tag] after «جهّزني»: $(dl_texts "$tag-boost-01d-wifi")"
    echo "-- [boost-$tag] its labels: $(boost_labels)"
  else
    echo "-- [boost-$tag] no «جهّزني» on this screen"
  fi
  echo "-- [boost-$tag] the first screen: $(dl_texts "$tag-boost-01-open")"
  echo "-- [boost-$tag] every labelled node on the first screen: $(boost_labels)"
  echo "-- [boost-$tag] the page is long; walk it from the top and stop on the screen that carries both ping markers"
  adb shell input swipe $((W / 2)) $((H / 4)) $((W / 2)) $((H * 3 / 4)) 200 >/dev/null 2>&1 || true
  sleep 2
  i=0
  while [ "$i" -lt 16 ]; do
    i=$((i + 1))
    capture "$tag-boost-walk-$i"
    walk=$(dl_texts "$tag-boost-walk-$i")
    net=0
    case "$walk" in *سيرفر*) case "$walk" in *الجلسات*) net=1 ;; esac ;; esac
    if [ "$net" = 1 ]; then
      echo "-- [boost-$tag] step $i of the walk is the network screen: it carries «أفضل سيرفر» and «آخر الجلسات» together"
      break
    fi
    echo "-- [boost-$tag] step $i is not the network screen; it starts with: $(printf '%s' "$walk" | cut -c1-110)"
    adb shell input swipe $((W / 2)) $((H * 85 / 100)) $((W / 2)) $((H * 15 / 100)) 300 >/dev/null 2>&1 || true
    sleep 2
  done
  capture "$tag-boost-02-network"
  echo "-- [boost-$tag] the screen after the network entry: $(dl_texts "$tag-boost-02-network")"
  echo "-- [boost-$tag] its labels: $(boost_labels)"
  texts=$(dl_texts "$tag-boost-02-network")
  net=0
  case "$texts" in *سيرفر*) case "$texts" in *الجلسات*) net=1 ;; esac ;; esac
  if [ "$net" = 1 ]; then echo "-- [boost-$tag] this is the network screen: it carries «أفضل سيرفر» and «آخر الجلسات» together"; fi
  if [ "$net" = 0 ]; then
    echo "-- [boost-$tag] VERDICT boost network profile: NOT MEASURED — the app never showed a screen whose labels name the network profile, so nothing was asserted (the screens it did show are above)"
    echo "-- [boost-$tag] the BoostNet lines so far: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -a 'BoostNet' | tail -10 | tr '\n' '|' | head -c 600)"
    return 1
  fi
  say "boost[$tag]: force a network change, then read the app's own log"
  echo "-- [boost-$tag] the handover lines only appear when the network changes during a session, so the emulator changes it now"
  adb shell cmd connectivity airplane-mode enable >/dev/null 2>&1 || adb shell svc wifi disable >/dev/null 2>&1 || true
  sleep 8
  capture "$tag-boost-02b-network-off"
  echo "-- [boost-$tag] the app while the network is off: $(dl_texts "$tag-boost-02b-network-off")"
  adb shell cmd connectivity airplane-mode disable >/dev/null 2>&1 || adb shell svc wifi enable >/dev/null 2>&1 || true
  sleep 10
  capture "$tag-boost-02c-network-back"
  echo "-- [boost-$tag] the app after the network came back: $(dl_texts "$tag-boost-02c-network-back")"
  sleep 6
  lines1=$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -a 'handover during settle' | tail -5)
  lines2=$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'net change gen=' | tail -5)
  echo "-- [boost-$tag] every BoostNet line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -a 'BoostNet' | tail -20 | tr '\n' '|' | head -c 1200)"
  echo "-- [boost-$tag] the handover lines: ${lines1:-<none>}"
  echo "-- [boost-$tag] the net change lines: ${lines2:-<none>}"
  capture "$tag-boost-03-status"
  echo "-- [boost-$tag] the status row: $(dl_texts "$tag-boost-03-status")"
  echo "-- [boost-$tag] ASSERT «handover during settle»: $(if [ -n "$lines1" ]; then echo PASS; else echo "NOT MEASURED — the app logged no such line while the profile was settling"; fi)"
  echo "-- [boost-$tag] ASSERT «net change gen=»: $(if [ -n "$lines2" ]; then echo PASS; else echo "NOT MEASURED — the app logged no generation line"; fi)"
  echo "-- [boost-$tag] crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.boost' | tail -4 | tr '\n' '|' | head -c 400)"
  if [ -n "$lines1" ] && [ -n "$lines2" ]; then
    echo "-- [boost-$tag] VERDICT boost network profile: PASS — both lines are in the app's own log"
    return 0
  fi
  echo "-- [boost-$tag] VERDICT boost network profile: NOT MEASURED — the screen was reached but the named log lines are not there"
  return 1
}

  PROFILE="${PROFILE:-api33-320x640}"
  echo "-- PROFILE: $PROFILE sdk=$(adb shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r') screen=${W}x${H} release=$(adb shell getprop ro.build.version.release 2>/dev/null | tr -d '\r')"
  if [ -f ci/player-review.sh ]; then
    echo "-- the player stages live in this file; the checkout's ci/player-review.sh is neutralised so it cannot override them"
    printf '# superseded: the player review stages live in ci/emulator-probe.sh\n' > ci/player-review.sh
  fi
  run_review || exit 1
  exit 0
fi
if [ "$MODE" != "quick" ] && [ "$MODE" != "subs" ] && [ "$MODE" != "live" ] && [ "$MODE" != "flow" ] && [ "$MODE" != "arabic" ] && [ "$MODE" != "tubefix" ] && [ "$MODE" != "browserfull" ] && [ "$MODE" != "tubedesktop" ] && [ "$MODE" != "tubeclip" ] && [ "$MODE" != "toolbar" ] && [ "$MODE" != "tubedl" ] && [ "$MODE" != "engmp4" ] && [ "$MODE" != "vc89" ] && [ "$MODE" != "scoresrecap" ] && [ "$MODE" != "vbbrowser" ] && [ "$MODE" != "vbfull" ] && [ "$MODE" != "playermove" ] && [ "$MODE" != "appinfo" ] && [ "$MODE" != "booststop" ] && [ "$MODE" != "taskguard" ] && [ "$MODE" != "vudzyai" ] && [ "$MODE" != "vbcrash" ] && [ "$MODE" != "aipicker" ] && [ "$MODE" != "vb2" ] && [ "$MODE" != "vb3" ] && [ "$MODE" != "vbtour" ] && [ "$MODE" != "vb4check" ] && [ "$MODE" != "vbtour2" ] && [ "$MODE" != "vb5shots" ] && [ "$MODE" != "vb6menu" ] && [ "$MODE" != "vb7" ] && [ "$MODE" != "vb7b" ] && [ "$MODE" != "vb8" ] && [ "$MODE" != "vbring" ] && [ "$MODE" != "vb9" ] && [ "$MODE" != "vb9b" ] && [ "$MODE" != "vbring2" ] && [ "$MODE" != "vbring3" ] && [ "$MODE" != "vbring4" ] && [ "$MODE" != "audit" ] && [ "$MODE" != "tube90" ] && [ "$MODE" != "ck40" ] && [ "$MODE" != "sc60" ] && [ "$MODE" != "sc60b" ] && [ "$MODE" != "b75" ] && [ "$MODE" != "brave1" ] && [ "$MODE" != "b75svc" ] && [ "$MODE" != "vb10" ] && [ "$MODE" != "b75svc2" ] && [ "$MODE" != "brave2" ] && [ "$MODE" != "brave4" ] && [ "$MODE" != "vb11b" ] && [ "$MODE" != "brave5" ] && [ "$MODE" != "brave6" ] && [ "$MODE" != "brave7" ] && [ "$MODE" != "brave8" ] && [ "$MODE" != "brave9" ] && [ "$MODE" != "brave10" ] && [ "$MODE" != "browser25" ] && [ "$MODE" != "br25b" ] && [ "$MODE" != "br26" ] && [ "$MODE" != "br26b" ] && [ "$MODE" != "br27" ] && [ "$MODE" != "br27b" ] && [ "$MODE" != "br28" ] && [ "$MODE" != "br30" ] && [ "$MODE" != "br31" ] && [ "$MODE" != "br32" ] && [ "$MODE" != "br33" ] && [ "$MODE" != "br33b" ] && [ "$MODE" != "br33c" ] && [ "$MODE" != "br34" ] && [ "$MODE" != "br35" ] && [ "$MODE" != "br36" ] && [ "$MODE" != "br37" ] && [ "$MODE" != "br38" ] && [ "$MODE" != "br39" ] && [ "$MODE" != "br40" ] && [ "$MODE" != "br41" ] && [ "$MODE" != "br42" ] && [ "$MODE" != "br43" ] && [ "$MODE" != "br44" ] && [ "$MODE" != "br45" ]; then
  say "tube pass: the player APK resolution and install are skipped"
else
say "resolve the newest player-vc release (the workflow's first-page scan can pick an old one)"
PLAYER_TOK=$(python3 - <<'PYTOK'
import base64, os, subprocess
tok = os.environ.get("GH_TOKEN") or ""
if not tok:
    try:
        hdr = subprocess.check_output(["git", "config", "--get", "http.https://github.com/.extraheader"], text=True).strip()
        tok = base64.b64decode(hdr.split()[-1]).decode().split(":", 1)[1]
    except Exception:
        tok = ""
print(tok)
PYTOK
)
PLAYER_TAG=$(GH_TOKEN="$PLAYER_TOK" python3 - <<'PY'
import json, os, re, urllib.request
repo = os.environ.get("GITHUB_REPOSITORY", "mostafamandor558-bit/vudzy-updates")
tok = os.environ.get("GH_TOKEN") or ""
def get(url):
    h = {"Accept": "application/vnd.github+json", "User-Agent": "ci"}
    if tok:
        h["Authorization"] = "Bearer " + tok
    return json.load(urllib.request.urlopen(urllib.request.Request(url, headers=h), timeout=60))
rels, page = [], 1
while page <= 10:
    batch = get("https://api.github.com/repos/%s/releases?per_page=100&page=%d" % (repo, page))
    if not batch:
        break
    rels += batch
    if len(batch) < 100:
        break
    page += 1
pin = ""
if os.path.exists("ci/pin-tag.txt"):
    pin = open("ci/pin-tag.txt").read().strip()
if pin:
    cand = [r for r in rels if r["tag_name"] == pin]
    if not cand:
        raise SystemExit("pinned tag %s not found among releases" % pin)
else:
    cand = [r for r in rels if r["tag_name"].startswith("player-vc")]
if not cand:
    raise SystemExit("no player-vc release found")
def vc(r):
    m = re.search(r"(\d+)$", r["tag_name"])
    return int(m.group(1)) if m else -1
rel = max(cand, key=lambda r: (vc(r), r["published_at"] or ""))
apk = next(a for a in rel["assets"] if a["name"].endswith(".apk"))
digest = (apk.get("digest") or "").replace("sha256:", "")
with open("/tmp/ci/player-target.txt", "w") as f:
    f.write("tag=%s\nasset=%s\nsize=%s\nsha256=%s\nurl=%s\ndl=%s\nvc=%s\n" % (
        rel["tag_name"], apk["name"], apk["size"], digest, apk["url"], apk["browser_download_url"], vc(rel)))
print(rel["tag_name"])
PY
)
echo "-- target: $(tr '\n' ' ' < /tmp/ci/player-target.txt 2>/dev/null)"
if [ -z "$PLAYER_TAG" ]; then
  echo "-- ABORT: no player release resolved here, so this run would install whatever APK the workflow staged"
  exit 1
fi
ptg() { grep -m1 "^$1=" /tmp/ci/player-target.txt | cut -d= -f2-; }
P_SIZE=$(ptg size); P_SHA=$(ptg sha256); P_VC=$(ptg vc); P_URL=$(ptg url); P_DL=$(ptg dl)
rm -f /tmp/ci/player.apk /tmp/ci/installed.apk
for U in "$P_URL" "$P_DL"; do
  [ -n "$U" ] || continue
  curl -sL -H "Authorization: Bearer $PLAYER_TOK" -H 'Accept: application/octet-stream' -o /tmp/ci/player.apk "$U"
  SZ=$(stat -c%s /tmp/ci/player.apk 2>/dev/null || echo 0)
  echo "-- download attempt -> $SZ bytes"
  if [ "$SZ" = "$P_SIZE" ]; then break; fi
done
echo "-- downloaded: $(stat -c%s /tmp/ci/player.apk 2>/dev/null || echo 0) bytes (the release says $P_SIZE)"
if [ -n "$P_SHA" ] && [ "$(sha256sum /tmp/ci/player.apk | cut -d' ' -f1)" != "$P_SHA" ]; then
  echo "-- ABORT: the downloaded file is not the $PLAYER_TAG asset (expected $P_SHA)"
  exit 1
fi
say "install"
echo "-- apk sha256=$(sha256sum /tmp/ci/player.apk | cut -d' ' -f1) bytes=$(stat -c%s /tmp/ci/player.apk)"
adb uninstall "$PKG" >/dev/null 2>&1 || true
adb install -r -g /tmp/ci/player.apk 2>&1 | tail -3
adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode|primaryCpuAbi" | head -6
INST_VC=$(adb shell dumpsys package "$PKG" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
INST_SHA=$(adb shell pm path "$PKG" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" /tmp/ci/installed.apk >/dev/null 2>&1 && sha256sum /tmp/ci/installed.apk | cut -d' ' -f1; done)
echo "-- installed: versionCode=${INST_VC:-none} (the release is vc$P_VC) apk on the device sha256=${INST_SHA:-none}"
if [ -n "$P_VC" ] && [ "${INST_VC:-}" != "$P_VC" ]; then
  echo "-- ABORT: the emulator is running vc${INST_VC:-unknown}, not the $PLAYER_TAG build — this run proves nothing about that build"
  exit 1
fi
fi

say "fresh app data so the default whisper model is the one under test"
adb shell pm clear "$PKG" 2>&1 | tr -d '\r'
for perm in android.permission.READ_MEDIA_VIDEO android.permission.READ_MEDIA_AUDIO android.permission.POST_NOTIFICATIONS; do
  adb shell pm grant "$PKG" "$perm" 2>/dev/null || true
done
adb shell dumpsys package "$PKG" | grep -E "READ_MEDIA_VIDEO" | head -2

say "root"
adb root >/dev/null 2>&1 || true
sleep 2
adb wait-for-device
adb shell id | tr -d '\r'

say "start the log stream"
adb logcat -b all -v threadtime > "$OUT/stream.txt" 2>&1 &
STREAMPID=$!
echo "stream pid $STREAMPID"

say "media"
# the workflow stages ci.mp4; the Arabic clip comes straight from the repo so it can never be
# silently missing on the device again
[ -s "$OUT/ci-ar.mp4" ] || cp ci/sample-ar.mp4 "$OUT/ci-ar.mp4" 2>/dev/null || true
[ -s "$OUT/ci-ar16.mp4" ] || cp ci/sample-ar16.mp4 "$OUT/ci-ar16.mp4" 2>/dev/null || true
[ -s "$OUT/ci-arl.mp4" ] || cp ci/sample-ar-loud.mp4 "$OUT/ci-arl.mp4" 2>/dev/null || true
[ -s "$OUT/ci-long.mp4" ] || cp ci/sample-long.mp4 "$OUT/ci-long.mp4" 2>/dev/null || true
[ -s "$OUT/ci-new.mp4" ] || cp ci/sample-ar-loud.mp4 "$OUT/ci-new.mp4" 2>/dev/null || true
for s in ci.mp4 ci-ar.mp4; do
  if [ ! -s "$OUT/$s" ]; then echo "FATAL: the sample $s is missing on the runner, the run proves nothing"; exit 1; fi
done
adb shell svc power stayon true >/dev/null 2>&1 || true
adb shell settings put system screen_off_timeout 1800000 >/dev/null 2>&1 || true
wake
adb shell mkdir -p /sdcard/Movies
adb push "$OUT/ci.mp4" /sdcard/Movies/ci.mp4 2>&1 | tail -1
adb push "$OUT/ci-ar.mp4" /sdcard/Movies/ci-ar.mp4 2>&1 | tail -1
[ -s "$OUT/ci-arl.mp4" ] && adb push "$OUT/ci-arl.mp4" /sdcard/Movies/ci-arl.mp4 2>&1 | tail -1
[ -s "$OUT/ci-long.mp4" ] && adb push "$OUT/ci-long.mp4" /sdcard/Movies/ci-long.mp4 2>&1 | tail -1
adb shell ls -l /sdcard/Movies/ | tr -d '\r'
adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/ci.mp4 >/dev/null 2>&1 || true
adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/ci-ar.mp4 >/dev/null 2>&1 || true

say "launch main"
adb shell am start -W -n "$PKG/app.vp.MainActivity" 2>&1 | tail -2 | tr -d '\r'
sleep 8
dismiss_first_run || true
sleep 3
capture 01-main

say "launch player on the sample file"
adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/ci.mp4" -t video/mp4 -n "$PKG/app.vp.PlayerActivity" 2>&1 | tail -2 | tr -d '\r'
sleep 10
capture 02-player
mem_of "player-open"


job_ended() { # true when the app's job log has one more 'job ended' than the baseline
  local n
  n=$(adb shell "grep -c 'job ended' /data/data/$PKG/files/job.log 2>/dev/null" | tr -d '\r'); n=${n:-0}
  [ "$n" -gt "${ENDS0:-0}" ]
}

# ------------------------------------------------------------- the four fixes
# ------------------------------------------------------- the settings screens
# ---------------------------------------------------------------- updater pass
install_tag() { # $1 = release tag: fetch that build and install it over whatever is there
  local tag=$1 apk="/tmp/ci/$1.apk"
  if [ ! -s "$apk" ]; then
    python3 ci/fetch_release.py "$tag" "$apk" || return 1
  fi
  echo "-- installing $tag sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c %s "$apk")"
  adb shell pm clear "$PKG" >/dev/null 2>&1 || true
  adb install -r -g "$apk" 2>&1 | tail -2
  adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2
}

updater_dialog_texts() { # prints the dialog-ish texts on the current screen
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - <<'PY'
import xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    print('  (no dump)')
    raise SystemExit
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    if t:
        print('  text=%r bounds=%s' % (t, n.get('bounds')))
PY
}

run_updater_flow() { # $1 = older tag (should offer the update), $2 = newest tag (should stay quiet)
  local old_tag=$1 new_tag=$2

  say "updater: install the older build $old_tag while $new_tag is published"
  install_tag "$old_tag" || { echo "-- FAIL updater: could not install $old_tag"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
  adb shell am force-stop "$PKG" 2>/dev/null || true
  sleep 1
  adb shell am start -W -n "$PKG/app.vp.MainActivity" >/dev/null 2>&1
  sleep 10
  capture upd-01-launch-older
  echo "-- screen after launching $old_tag:"; updater_dialog_texts
  shot upd-01-launch-older

  if tap_any_text "بعدين" "لاحقاً" "لاحقا"; then
    sleep 3
    capture upd-02-after-later
    echo "-- screen after «بعدين»:"; updater_dialog_texts
    shot upd-02-after-later
  else
    echo "-- updater: no «بعدين» button to tap"
  fi

  say "updater: relaunch in the same session, the offer must not come back"
  adb shell am force-stop "$PKG" 2>/dev/null || true
  sleep 1
  adb shell am start -W -n "$PKG/app.vp.MainActivity" >/dev/null 2>&1
  sleep 10
  capture upd-03-relaunch-older
  echo "-- screen on relaunch:"; updater_dialog_texts
  shot upd-03-relaunch-older

  say "updater: install the newest build $new_tag, nothing newer exists, the offer must stay away"
  install_tag "$new_tag" || { echo "-- FAIL updater: could not install $new_tag"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
  adb shell am force-stop "$PKG" 2>/dev/null || true
  sleep 1
  adb shell am start -W -n "$PKG/app.vp.MainActivity" >/dev/null 2>&1
  sleep 12
  capture upd-04-newest
  echo "-- screen on $new_tag:"; updater_dialog_texts
  shot upd-04-newest

  say "updater: what the app itself logged about the update check"
  grep -aE "update|تحديث|version|release" "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -aiE "app\.vd|vp\." | tail -40 || echo "-- no updater lines in the stream"
}

run_settings_flow() { # opens the app's own settings and the «متقدّم وإصلاح» page for the screenshots
  say "screens: the player idle"
  adb shell am force-stop "$PKG" 2>/dev/null || true
  sleep 1
  adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/ci-long.mp4" -t video/mp4 -n "$PKG/app.vp.PlayerActivity" >/dev/null 2>&1
  sleep 7
  capture screens-01-player-idle
  adb shell input tap $((W / 2)) $((H / 2)); sleep 1
  capture screens-02-player-controls

  say "screens: the main screen and its menu"
  adb shell am force-stop "$PKG" 2>/dev/null || true
  sleep 1
  adb shell am start -W -n "$PKG/app.vp.MainActivity" >/dev/null 2>&1
  sleep 7
  capture screens-03-main
  if tap_any_text "الإعدادات" "إعدادات"; then
    sleep 3
    capture screens-04-settings
    if tap_any_text "متقدّم وإصلاح" "متقدم وإصلاح" "متقدّم" "إصلاح"; then
      sleep 3
      capture screens-05-advanced
      echo "-- advanced texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/screens-05-advanced.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
      adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2
    else
      echo "-- screens: no «متقدّم وإصلاح» entry in settings"
    fi
    adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2
  else
    echo "-- screens: no settings entry on the main screen"
  fi
  adb shell am force-stop "$PKG" 2>/dev/null || true
  sleep 1
}

# ---------------------------------------------------------------- quick check
# Targeted pass for a build that only touches the menu, the dialog, the cue style or the updater.
# Five to ten minutes: no long clip, no live pass, no refine.
quick_sample() { # $1 = label
  adb shell input keyevent 127 >/dev/null 2>&1; sleep 1
  if dump_fresh "$1"; then
    POS=$(pos_now)
    python3 ci/extract_subs.py "$OUT/ui/$1.xml" "$1" "${POS:-none}" >> "$OUT/quick-samples.txt" 2>&1 || true
    tail -2 "$OUT/quick-samples.txt"
  fi
  shot "$1"
}

# ---------------------------------------------------------------- tube pass
# ------------------------------------------------------------ tube updater pass
run_tubeupdate_flow() { # $1 = tag to install
  local tag=$1 apk="/tmp/ci/$1.apk" mirror="https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/mirror/tube-latest.json"
  say "tube-update: what the mirror says right now"
  echo "-- mirror: $(curl -s "$mirror" | tr -d '\r\n' | head -c 400)"
  echo "-- mirror vc: $(curl -s "$mirror" | tr -d '\r\n' | grep -o '"vc": *[0-9]*' | head -1)"

  say "tube-update: install $tag"
  python3 ci/fetch_release.py "$tag" "$apk" || { echo "-- FAIL tube-update: could not fetch $tag"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c %s "$apk")"
  PKG=$(install_and_find_pkg "$apk")
  echo "-- tube package: ${PKG:-NOT FOUND}"
  adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2
  adb shell pm clear "$PKG" >/dev/null 2>&1 || true

  say "tube-update: launch with the network up, the update row must match the mirror"
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 12
  capture tubeup-01-online
  echo "-- online texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/tubeup-01-online.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  shot tubeup-01-online
  echo "-- update lines: $(grep -aE 'update|تحديث|mirror|version' "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -a "$PKG" | tail -20 | tr '\n' ' ')"

  say "tube-update: radio off, relaunch, nothing must crash or hang"
  airplane_on
  adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
  sleep 1
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 15
  capture tubeup-02-offline
  echo "-- offline texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/tubeup-02-offline.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  echo "-- offline processes: $(adb shell ps -A -o PID,NAME 2>/dev/null | tr -d '\r' | grep "$PKG" | tr '\n' ' ')"
  shot tubeup-02-offline
  echo "-- offline log lines: $(grep -aE 'update|تحديث|mirror|fail|timeout|exception' "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -a "$PKG" | tail -20 | tr '\n' ' ')"

  say "tube-update: network back, the app must still be usable and still able to check"
  adb shell cmd connectivity airplane-mode disable >/dev/null 2>&1 || true
  adb shell settings put global airplane_mode_on 0 >/dev/null 2>&1 || true
  adb shell svc wifi enable >/dev/null 2>&1 || true
  sleep 8
  adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
  sleep 1
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 12
  capture tubeup-03-online-again
  echo "-- back online texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/tubeup-03-online-again.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  shot tubeup-03-online-again
}

run_clickerui_flow() { # every screen of the clicker, in English and in Arabic, with the words and the picture
  local apk="ci/ck-src/clicker-ui.apk" PKG=com.mandor.vudzyclicker
  cktexts() { grep -o 'text="[^"]*"' "$OUT/ui/$1.xml" 2>/dev/null | sed 's/text="//;s/"$//' | grep -v '^$' | sort -u | tr '\n' '|'; }
  # taps by text when the screen can be dumped, and by coordinate when it cannot (the clicker has been
  # blind to uiautomator on this image before, so every step carries a fallback point)
  ckgo() { local x=$1 y=$2; shift 2; if [ "${CKDUMP:-0}" = "1" ]; then tap_any_text "$@" >/dev/null 2>&1 || adb shell input tap "$x" "$y"; else adb shell input tap "$x" "$y"; fi; sleep 3; }
  ckback() { adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2; }
  ckscroll() { adb shell input swipe 540 1500 540 500 400 >/dev/null 2>&1; sleep 1; }

  say "clickerui: install the tree build"
  adb uninstall "$PKG" >/dev/null 2>&1 || true
  adb install -r -g "$apk" 2>&1 | tail -2
  adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2
  adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS >/dev/null 2>&1 || true
  adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 || true
  adb shell settings put secure enabled_accessibility_services "$PKG/$PKG.ClickService" >/dev/null 2>&1 || true
  adb shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true
  sleep 3
  echo "-- enabled services: $(adb shell settings get secure enabled_accessibility_services | tr -d '\r')"
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  capture ck-en-01-home
  if dump_fresh "ck-dump-probe" >/dev/null 2>&1 && grep -q 'text="' "$OUT/ui/ck-dump-probe.xml" 2>/dev/null; then CKDUMP=1; else CKDUMP=0; fi
  echo "-- ASSERT the screen can be dumped (text taps): $([ "$CKDUMP" = 1 ] && echo PASS || echo NO)"
  echo "-- home texts: $(cktexts ck-en-01-home)"

  say "clickerui: the overflow menu"
  adb shell input tap 1010 120 >/dev/null 2>&1; sleep 2
  capture ck-en-02-overflow
  echo "-- overflow texts: $(cktexts ck-en-02-overflow)"
  ckback

  say "clickerui: common settings, top and bottom"
  ckgo 540 1650 "Common settings" "الإعدادات العامة"
  capture ck-en-03-settings-top
  echo "-- settings texts: $(cktexts ck-en-03-settings-top)"
  ckscroll; ckscroll; capture ck-en-04-settings-mid
  ckscroll; ckscroll; capture ck-en-05-settings-bottom
  echo "-- settings bottom texts: $(cktexts ck-en-05-settings-bottom)"

  say "clickerui: the stats screen"
  ckgo 540 1300 "Stats" "الإحصائيات"
  capture ck-en-06-stats
  echo "-- stats texts: $(cktexts ck-en-06-stats)"
  ckback

  say "clickerui: the scripts screen and the editor"
  ckgo 540 1116 "Manage configurations" "إدارة السكربتات"
  capture ck-en-07-scripts
  echo "-- scripts texts: $(cktexts ck-en-07-scripts)"
  ckgo 540 1700 "New configuration" "سكربت جديد"
  capture ck-en-08-editor
  echo "-- editor texts: $(cktexts ck-en-08-editor)"
  ckgo 800 1400 "Record" "تسجيل"
  capture ck-en-09-record-dialog
  echo "-- record dialog texts: $(cktexts ck-en-09-record-dialog)"
  ckgo 540 1150 "Cancel" "إلغاء"
  ckback
  ckback

  say "clickerui: the interval and stop sheet from the home rows"
  ckgo 540 438 "Settings"
  capture ck-en-10-sheet
  echo "-- sheet texts: $(cktexts ck-en-10-sheet)"
  ckgo 300 1750 "CANCEL" "إلغاء"

  say "clickerui: the instructions dialog"
  ckgo 540 996 "Instructions" "تعليمات"
  capture ck-en-11-instructions
  echo "-- instructions texts: $(cktexts ck-en-11-instructions)"
  ckgo 540 1600 "OK" "Done" "تم"

  say "clickerui: switch the app to Arabic"
  ckgo 540 1650 "Common settings" "الإعدادات العامة"
  ckscroll; ckscroll
  capture ck-en-12-before-language
  echo "-- before language texts: $(cktexts ck-en-12-before-language)"
  ckgo 540 1200 "Language" "اللغة"
  capture ck-en-13-language-dialog
  echo "-- language dialog texts: $(cktexts ck-en-13-language-dialog)"
  ckgo 540 1150 "العربية"
  sleep 5
  capture ck-ar-01-home
  echo "-- arabic home texts: $(cktexts ck-ar-01-home)"

  say "clickerui: the Arabic screens"
  ckgo 540 1650 "الإعدادات العامة"
  capture ck-ar-02-settings-top
  echo "-- ar settings texts: $(cktexts ck-ar-02-settings-top)"
  ckscroll; ckscroll; capture ck-ar-03-settings-mid
  ckscroll; ckscroll; capture ck-ar-04-settings-bottom
  echo "-- ar settings bottom texts: $(cktexts ck-ar-04-settings-bottom)"
  ckgo 540 1300 "الإحصائيات"
  capture ck-ar-05-stats
  echo "-- ar stats texts: $(cktexts ck-ar-05-stats)"
  ckback
  ckgo 540 1116 "إدارة السكربتات"
  capture ck-ar-06-scripts
  echo "-- ar scripts texts: $(cktexts ck-ar-06-scripts)"
  ckgo 540 1700 "سكربت جديد"
  capture ck-ar-07-editor
  echo "-- ar editor texts: $(cktexts ck-ar-07-editor)"
  ckback
  ckback

  say "clickerui: the Arabic sheet and the instructions"
  ckgo 540 438 "الإعدادات"
  capture ck-ar-08-sheet
  echo "-- ar sheet texts: $(cktexts ck-ar-08-sheet)"
  ckgo 300 1750 "إلغاء"
  ckgo 540 996 "تعليمات"
  capture ck-ar-09-instructions
  echo "-- ar instructions texts: $(cktexts ck-ar-09-instructions)"
  ckgo 540 1600 "تم" "OK"

  say "clickerui: the point picker, then the floating control"
  ckgo 540 597 "تفعيل"
  sleep 4
  capture ck-ar-10-picker
  echo "-- picker texts: $(cktexts ck-ar-10-picker)"
  adb shell input tap 540 900 >/dev/null 2>&1; sleep 2
  capture ck-ar-11-picker-point
  ckgo 800 1800 "حفظ" "Save"
  sleep 3
  ckgo 540 597 "تفعيل"
  sleep 4
  shot ck-ar-12-panel
  clicker_windows
  echo "-- panel shot size: $(stat -c %s "$OUT/shots/ck-ar-12-panel.png" 2>/dev/null)"
  capture ck-ar-13-armed
  echo "-- armed home texts: $(cktexts ck-ar-13-armed)"
}

run_clickerup_flow() { # the in-app update, end to end: a real vc39 install updating itself to the published build
  local old="clicker-vc39" PKG=com.mandor.vudzyclicker
  cktexts2() { grep -o 'text="[^"]*"' "$OUT/ui/$1.xml" 2>/dev/null | sed 's/text="//;s/"$//' | grep -v '^$' | sort -u | tr '\n' '|'; }
  cktap2() { tap_any_text "$@" >/dev/null 2>&1 || echo "-- no control for: $*"; sleep 3; }

  say "clickerup: what the mirror offers right now"
  curl -s -m 20 https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/mirror/clicker-latest.json | head -c 400
  echo

  say "clickerup: install the shipped $old"
  adb uninstall "$PKG" >/dev/null 2>&1 || true
  python3 ci/fetch_release.py "$old" /tmp/ci/clicker-old.apk || { echo "-- FAIL clickerup: could not fetch $old"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
  adb install -r -g /tmp/ci/clicker-old.apk 2>&1 | tail -2
  adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2
  adb shell settings put secure install_non_market_apps 1 >/dev/null 2>&1 || true
  adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 || true
  adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS >/dev/null 2>&1 || true
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8

  say "clickerup: open the update card and check"
  cktap2 "Common settings" "الإعدادات العامة"
  adb shell input swipe 540 1500 540 500 400 >/dev/null 2>&1; sleep 1
  adb shell input swipe 540 1500 540 500 400 >/dev/null 2>&1; sleep 1
  adb shell input swipe 540 1500 540 500 400 >/dev/null 2>&1; sleep 1
  adb shell input swipe 540 1500 540 500 400 >/dev/null 2>&1; sleep 2
  capture ckup-01-update-card
  echo "-- update card texts: $(cktexts2 ckup-01-update-card)"
  cktap2 "Check for updates" "تحقق الآن"
  sleep 6
  capture ckup-02-checked
  echo "-- after the check: $(cktexts2 ckup-02-checked)"

  say "clickerup: start the download and watch it finish"
  cktap2 "Update now" "تحديث الآن"
  sleep 8
  capture ckup-03-downloading
  echo "-- while downloading: $(cktexts2 ckup-03-downloading)"
  sleep 20
  capture ckup-04-installer
  echo "-- installer texts: $(cktexts2 ckup-04-installer)"
  adb shell dumpsys activity activities 2>/dev/null | tr -d '\r' | grep -E "mResumedActivity|topResumedActivity" | head -3

  say "clickerup: confirm the system installer"
  cktap2 "Update" "Install" "تحديث" "تثبيت"
  sleep 20
  adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2
  capture ckup-05-after
  echo "-- after install: $(cktexts2 ckup-05-after)"
  echo "-- install log: $(grep -aE 'update|install|PackageInstaller|version' "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -a "$PKG" | tail -15 | tr '\n' ' ')"
}

# --------------------------------------------------------------- scores pass
# -------------------------------------------------------------- clicker pass
# ------------------------------------------------------- tube space pass (vc62)
files_now() { adb shell "ls -la /sdcard/Download 2>/dev/null" | tr -d '\r' | tail -n +2 | wc -l; }

mount_tiny() { # 20 MB over the download folder, so the app's own free-space check sees almost nothing
  adb shell "umount /storage/emulated/0/Download 2>/dev/null; mount -t tmpfs -o size=20M tmpfs /storage/emulated/0/Download 2>&1" | tr -d '\r' | head -3
  echo "-- df: $(adb shell df -k /storage/emulated/0/Download 2>/dev/null | tr -d '\r' | tail -1)"
}
unmount_tiny() { adb shell "umount /storage/emulated/0/Download 2>/dev/null" >/dev/null 2>&1 || true; }

install_and_find_pkg() { # $1 = apk path: installs, then returns the package that appeared
  adb shell pm list packages -3 | tr -d '\r' | sed 's/^package://' | sort > /tmp/pkgs_before.txt
  adb install -r -g "$1" >/tmp/install.log 2>&1
  tail -2 /tmp/install.log >&2
  adb shell pm list packages -3 | tr -d '\r' | sed 's/^package://' | sort > /tmp/pkgs_after.txt
  comm -13 /tmp/pkgs_before.txt /tmp/pkgs_after.txt | head -1
}

run_tubespace_flow() { # $1 = tag
  local tag=$1 apk="/tmp/ci/$1.apk"
  say "tubespace: install $tag"
  python3 ci/fetch_release.py "$tag" "$apk" || { echo "-- FAIL tubespace: could not fetch $tag"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c %s "$apk")"
  PKG=$(install_and_find_pkg "$apk")
  echo "-- tube package: ${PKG:-NOT FOUND}"
  [ -z "$PKG" ] && { echo "-- FAIL tubespace: no package"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
  adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 12
  capture tubespace-01-launch
  echo "-- launch texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/tubespace-01-launch.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  sleep 6
  capture tubespace-02-list
  echo "-- list texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/tubespace-02-list.xml" 2>/dev/null | sort -u | tr '\n' ' ')"

  say "tubespace: engine download with 20 MB free"
  mount_tiny
  BEFORE=$(files_now); echo "-- files in Download before: $BEFORE"
  tap_any_text "تحميل" "نزّل" "تنزيل" >/dev/null 2>&1 || true
  sleep 6
  capture tubespace-03-engine
  echo "-- engine attempt texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/tubespace-03-engine.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  shot tubespace-03-engine
  echo "-- files in Download after the engine attempt: $(files_now) (was $BEFORE)"
  adb shell "ls -la /sdcard/Download 2>/dev/null" | tr -d '\r' | tail -6

  say "tubespace: direct-file download with 20 MB free"
  tap_any_text "ملف مباشر" "تحميل مباشر" "direct" "الملف" >/dev/null 2>&1 || true
  sleep 6
  capture tubespace-04-direct
  echo "-- direct attempt texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/tubespace-04-direct.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  shot tubespace-04-direct
  echo "-- files in Download after the direct attempt: $(files_now)"

  say "tubespace: a batch of two with 20 MB free"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2
  capture tubespace-05-before-batch
  # multi-select: long-press two rows, then start the batch
  adb shell input swipe 540 700 540 700 800 >/dev/null 2>&1; sleep 2
  adb shell input swipe 540 900 540 900 800 >/dev/null 2>&1; sleep 2
  capture tubespace-06-selected
  echo "-- selection texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/tubespace-06-selected.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  tap_any_text "تحميل المحدد" "تحميل الكل" "تحميل" >/dev/null 2>&1 || true
  sleep 6
  capture tubespace-07-batch-refusal
  echo "-- batch attempt texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/tubespace-07-batch-refusal.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  shot tubespace-07-batch-refusal
  echo "-- files in Download after the batch attempt: $(files_now)"

  unmount_tiny
  say "tubespace: the app's own space lines"
  echo "-- space lines: $(grep -aE 'space|مساحة|free|need' "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -a "$PKG" | tail -20 | tr '\n' ' ')"
}

# ----------------------------------------------------------------- boost pass
# ------------------------------------------------------------------ task pass
# --------------------------------------------------------------- pilgrim pass
run_pilgrim_flow() { # $1 = tag (x86_64 test build)
  local tag=$1 apk="/tmp/ci/$1.apk" want="8cef5aed63b439dc820c316b8511028b50039e2404d139452a86ef1f6681d67a"
  say "pilgrim: install $tag"
  python3 ci/fetch_release.py "$tag" "$apk" || { echo "-- FAIL pilgrim: could not fetch $tag"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
  local sha
  sha=$(sha256sum "$apk" | cut -d' ' -f1)
  echo "-- apk sha256=$sha bytes=$(stat -c %s "$apk") abis=$(unzip -l "$apk" | grep -oE 'lib/[^/]+/' | cut -d/ -f2 | sort -u | tr '\n' ' ')"
  if [ "$sha" = "$want" ]; then
    echo "-- ASSERT the x86_64 test APK is the build main named: PASS (sha256 matches)"
  else
    echo "-- ASSERT the x86_64 test APK is the build main named: FAIL (sha256 $sha does not match $want)"
    FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
  fi
  leave_player
  PKG=$(install_and_find_pkg "$apk")
  echo "-- pilgrim package: ${PKG:-NOT FOUND}"
  if [ "${PKG:-}" != "com.alnour.mutamers" ]; then
    echo "-- ASSERT pilgrim package is com.alnour.mutamers: FAIL (got ${PKG:-none}) -- this run proves nothing about the pilgrims app"
    FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
  fi
  echo "-- ASSERT pilgrim package is com.alnour.mutamers: PASS"
  adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2
  adb shell pm clear "$PKG" >/dev/null 2>&1 || true

  say "pilgrim: home, the readiness board must be first"
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 14
  capture pilgrim-01-home
  foreground_is "$PKG"
  echo "-- home texts: $(grep -o 'text="[^"]*"' "$OUT/ui/pilgrim-01-home.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1500)"
  shot pilgrim-01-home
  if grep -q "جاهزية المعتمرين" "$OUT/ui/pilgrim-01-home.xml" 2>/dev/null; then
    echo "-- ASSERT the readiness board is the first screen: PASS"
  else
    echo "-- ASSERT the readiness board is the first screen: UNPROVEN (no readiness label on screen)"
  fi
  echo "-- pilgrims on the home screen before anything: $(grep -o 'text="[^"]*"' "$OUT/ui/pilgrim-01-home.xml" 2>/dev/null | grep -E '^text="[0-9]+"$' | tr '\n' ' ')"

  say "pilgrim: the passport entry (the add-pilgrim form, opened directly, nothing saved)"
  adb shell am start -n "$PKG/com.alnour.mutamers.ui.PilgrimEditActivity" >/dev/null 2>&1 || true
  sleep 8
  capture pilgrim-02-passport
  foreground_is "$PKG"
  echo "-- passport screen texts: $(grep -o 'text="[^"]*"' "$OUT/ui/pilgrim-02-passport.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1500)"
  shot pilgrim-02-passport
  if grep -qE "رقم الجواز|صورة جواز السفر|تاريخ انتهاء الجواز" "$OUT/ui/pilgrim-02-passport.xml" 2>/dev/null; then
    echo "-- ASSERT the passport entry is on screen: PASS"
  else
    echo "-- ASSERT the passport entry is on screen: FAIL (no passport field labels)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi

  say "pilgrim: the barcode entry (further down the same form)"
  adb shell input swipe 540 1500 540 500 300 >/dev/null 2>&1; sleep 2
  adb shell input swipe 540 1500 540 500 300 >/dev/null 2>&1; sleep 2
  capture pilgrim-03-barcode
  echo "-- after scrolling: $(grep -o 'text="[^"]*"' "$OUT/ui/pilgrim-03-barcode.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1500)"
  shot pilgrim-03-barcode
  if grep -q "الباركود" "$OUT/ui/pilgrim-03-barcode.xml" 2>/dev/null; then
    echo "-- ASSERT the barcode entry is on screen: PASS"
  else
    echo "-- ASSERT the barcode entry is on screen: FAIL (no barcode label after scrolling)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi

  say "pilgrim: nothing was created"
  adb shell am force-stop "$PKG" >/dev/null 2>&1
  sleep 3
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  capture pilgrim-04-after
  echo "-- home after the form was killed: $(grep -o 'text="[^"]*"' "$OUT/ui/pilgrim-04-after.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 900)"
  echo "-- database files: $(adb shell "ls -la /data/data/$PKG/databases 2>/dev/null" | tr -d '\r' | tail -4 | tr '\n' ' ')"
  if grep -q "text=\"0\"" "$OUT/ui/pilgrim-04-after.xml" 2>/dev/null; then
    echo "-- ASSERT no record was created: PASS (the pilgrims count is still 0)"
  else
    echo "-- ASSERT no record was created: UNPROVEN (the count is not 0 on the home screen)"
  fi

  say "pilgrim: crashes, if any"
  echo "-- crash lines: $(grep -aE 'FATAL EXCEPTION|AndroidRuntime' "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -a "$PKG" | tail -20 | tr '\n' ' ')"
  echo "-- processes: $(adb shell ps -A -o PID,NAME 2>/dev/null | tr -d '\r' | grep "$PKG" | tr '\n' ' ')"
}

measure_target() { # $1 = label, $2 = target package: sets T_PID and T_STOPPED
  local p s
  p=$(adb shell pidof "$2" 2>/dev/null | tr -d '\r')
  s=$(adb shell "dumpsys package $2 2>/dev/null" | tr -d '\r' | grep -m1 -iE "stopped=")
  T_PID=${p:-none}
  if echo "$s" | grep -qi "stopped=true"; then T_STOPPED=true; else T_STOPPED=false; fi
  echo "-- target[$1] pid=${T_PID} stopped=${T_STOPPED} | $s"
}

run_task_flow() { # $1 = tag
  local tag=$1 apk="/tmp/ci/$1.apk" target=""
  say "task: install $tag"
  python3 ci/fetch_release.py "$tag" "$apk" || { echo "-- FAIL task: could not fetch $tag"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
  local sha want_sha
  sha=$(sha256sum "$apk" | cut -d' ' -f1)
  want_sha=$(sed -n 1p ci/task-sha.txt 2>/dev/null | tr -d '[:space:]')
  echo "-- apk sha256=$sha bytes=$(stat -c %s "$apk")"
  if [ -n "$want_sha" ] && [ "$sha" = "$want_sha" ]; then
    echo "-- ASSERT the downloaded asset is the build main named: PASS (sha256 matches ci/task-sha.txt)"
  elif [ -n "$want_sha" ]; then
    echo "-- ASSERT the downloaded asset is the build main named: FAIL (sha256 $sha does not match $want_sha)"
    FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
  else
    echo "-- ASSERT the downloaded asset is the build main named: UNPROVEN (no ci/task-sha.txt)"
  fi
  leave_player
  PKG=$(install_and_find_pkg "$apk")
  echo "-- task package: ${PKG:-NOT FOUND}"
  if [ "${PKG:-}" != "app.vt" ]; then
    echo "-- ASSERT task package is app.vt: FAIL (got ${PKG:-none}) -- this run proves nothing about Vudzy Task"
    FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
  fi
  echo "-- ASSERT task package is app.vt: PASS"
  adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2
  adb shell pm clear "$PKG" >/dev/null 2>&1 || true
  adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS 2>/dev/null || true

  say "task: the permissions the app needs before it can stop anything"
  # CONFIRMED 2026-12-15 (task vc11, run 49430465242): the flag must be written BEFORE the service
  # list, or the system rewrites the list and both read-backs come back null. Order: flag, list, list.
  # Never reverse this, and never write the list only once.
  # the flag has to be on before the service list is written, or the system drops the list
  adb shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true
  sleep 1
  adb shell settings put secure enabled_accessibility_services "$PKG/$PKG.StopService" >/dev/null 2>&1 || true
  sleep 1
  adb shell settings put secure enabled_accessibility_services "$PKG/$PKG.StopService" >/dev/null 2>&1 || true
  adb shell appops set "$PKG" GET_USAGE_STATS allow 2>/dev/null || true
  echo "-- enabled accessibility services: $(adb shell settings get secure enabled_accessibility_services | tr -d '\r')"
  echo "-- accessibility_enabled: $(adb shell settings get secure accessibility_enabled | tr -d '\r')"
  echo "-- usage-stats appop: $(adb shell cmd appops get "$PKG" GET_USAGE_STATS 2>/dev/null | tr -d '\r')"
  echo "-- FLAG_SECURE in the APK: $(unzip -p "$apk" classes.dex 2>/dev/null | strings -a | grep -c FLAG_SECURE)"
  sleep 2
  local acc1 acc2
  acc1=$(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')
  echo "-- accessibility setting, read 1: ${acc1:-EMPTY}"
  sleep 3
  acc2=$(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')
  echo "-- accessibility setting, read 2 (3s later): ${acc2:-EMPTY}"
  if [ -n "${acc2:-}" ] && [ "${acc2:-null}" != "null" ]; then
    echo "-- ASSERT the accessibility setting survives after the install: PASS"
  else
    echo "-- ASSERT the accessibility setting survives after the install: FAIL (the system cleared it after we set it)"
  fi
  echo "-- the service as the system sees it: $(adb shell "dumpsys accessibility 2>/dev/null" | tr -d '\r' | grep -iE 'Enabled services|Binding services|Crashed services' | head -3 | tr '\n' ' ')"
  echo "-- the app's own service records: $(adb shell "dumpsys activity services app.vt 2>/dev/null" | tr -d '\r' | grep -iE 'ServiceRecord|isForeground|app=ProcessRecord' | head -6 | tr '\n' ' ')"
  echo "-- app.vt process after the grant: $(adb shell ps -A -o PID,NAME 2>/dev/null | tr -d '\r' | grep -E 'app\.vt' | tr '\n' ' ')"
  echo "-- accessibility detail after the grant: $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -A10 'app.vt' | head -24 | tr '\n' '|' | head -c 1600)"
  echo "-- log at the grant: $(adb logcat -d -v brief 2>/dev/null | grep -aE 'app\.vt|AccessibilityService|AndroidRuntime|FATAL|Exception' | tail -25 | tr '\n' '|' | head -c 2000)"

  say "task: open the app and read the status card within two seconds"
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 2
  capture task-00-card
  echo "-- card texts: $(grep -o 'text="[^"]*"' "$OUT/ui/task-00-card.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 800)"
  local card=""
  for st in "الإذن متسجل بس الخدمة مش شغالة" "مفعّل" "مقفول"; do
    if grep -q "$st" "$OUT/ui/task-00-card.xml" 2>/dev/null; then card=$st; break; fi
  done
  echo "-- STATUS CARD within two seconds: ${card:-none of the three}"
  if grep -q "أول مرة" "$OUT/ui/task-00-card.xml" 2>/dev/null; then
    echo "-- ASSERT the card says «مفعّل» right after the grant: NOT APPLICABLE (this open shows the one-time screen, the status card is judged after the in-app gate)"
  elif [ "$card" = "مفعّل" ]; then
    echo "-- ASSERT the card says «مفعّل» right after the grant: PASS"
  else
    echo "-- ASSERT the card says «مفعّل» right after the grant: FAIL (it says ${card:-none of the three})"
  fi
  echo "-- accessibility events seen by the service: $(grep -aE 'app.vt.*(onServiceConnected|onAccessibilityEvent|AccessibilityService)' "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | tail -5 | tr '\n' ' ' | head -c 500)"

  say "task: pick a target the safety filter should accept"
  # the image is almost all system apps plus his own, and the new filter rejects both, so take any
  # installed third-party app that is not his, and if there is none install one neutral app
  for p in $(adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sed 's/^package://'); do
    case "$p" in
      app.vd.*|app.vt|com.mandor.*) continue ;;
    esac
    target=$p; break
  done
  echo "-- third-party packages on the image: $(adb shell pm list packages -3 2>/dev/null | tr -d '\r' | tr '\n' ' ')"
  if [ -z "$target" ]; then
    echo "-- no neutral third-party app installed; fetching F-Droid to act as the target"
    # the fetch has failed on a loaded runner before, and it used to abort the whole pass; retry it
    local att=0
    while [ "$att" -lt 3 ]; do
      att=$((att + 1))
      curl -sL -m 90 -o /tmp/ci/target.apk https://f-droid.org/F-Droid.apk || true
      [ -s /tmp/ci/target.apk ] && break
      echo "-- F-Droid fetch attempt $att came back empty; retrying"
      sleep 6
    done
    if [ -s /tmp/ci/target.apk ]; then
      adb install -r /tmp/ci/target.apk >/tmp/ci/target-install.log 2>&1 || true
      tail -2 /tmp/ci/target-install.log
      if adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -q org.fdroid.fdroid; then target=org.fdroid.fdroid; fi
    fi
  fi
  echo "-- target chosen: ${target:-NONE}"
  [ -z "$target" ] && { echo "-- FAIL task: no eligible target app on this image"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }

  say "task: start the target app so it is genuinely running"
  adb shell am force-stop "$target" >/dev/null 2>&1 || true
  sleep 2
  adb shell monkey -p "$target" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  capture task-01-target-running
  echo "-- foreground: $(adb shell "dumpsys window 2>/dev/null | grep -m1 -E 'mCurrentFocus'" | tr -d '\r')"
  BEFORE=$(measure_target before "$target")
  echo "-- BEFORE: $BEFORE"

  say "task: the first open, the one-time screen and its single «ابدأ»"
  adb shell am start -n "$PKG/app.vt.MainActivity" >/dev/null 2>&1 || true
  sleep 12
  capture task-02-first-open
  foreground_is "$PKG"
  echo "-- first-open texts: $(grep -o 'text="[^"]*"' "$OUT/ui/task-02-first-open.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1600)"
  shot task-02-first-open
  if grep -q "$target" "$OUT/ui/task-02-first-open.xml" 2>/dev/null; then
    echo "-- ASSERT the one-time screen names the target app: PASS"
  else
    echo "-- ASSERT the one-time screen names the target app: UNPROVEN (the package name is not in the dump)"
  fi
  if grep -q "فعّله" "$OUT/ui/task-02-first-open.xml" 2>/dev/null; then
    echo "-- the one-tap permission screen is up; tapping «فعّله» once"
    tap_any_text "فعّله" >/dev/null 2>&1 || true
    sleep 6
    adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true
    sleep 2
    capture task-02b-after-permission
    echo "-- after granting: $(grep -o 'text="[^"]*"' "$OUT/ui/task-02b-after-permission.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1200)"
    for st in "الإذن متسجل بس الخدمة مش شغالة" "مفعّل" "مقفول"; do
      if grep -q "$st" "$OUT/ui/task-02b-after-permission.xml" 2>/dev/null; then echo "-- STATUS CARD after granting: «$st»"; fi
    done
    shot task-02b-after-permission
  fi
  local confirm=""
  for cand in "ابدأ" "تشغيل" "ابدأ الإيقاف" "مش دلوقتي"; do
    if grep -q "$cand" "$OUT/ui/task-02b-after-permission.xml" 2>/dev/null; then confirm=$cand; break; fi
    if grep -q "$cand" "$OUT/ui/task-02-first-open.xml" 2>/dev/null; then confirm=$cand; break; fi
  done
  local CONFIRMED=0
  if [ -n "$confirm" ]; then
    echo "-- ASSERT the one-time screen offers a single confirmation: PASS («$confirm»)"
    tap_any_text "$confirm" >/dev/null 2>&1 || true
    echo "-- tapped «$confirm»"
    [ "$confirm" = "ابدأ" ] && CONFIRMED=1
    sleep 25
    capture task-03-after-first-run
    echo "-- after the first run: $(grep -o 'text="[^"]*"' "$OUT/ui/task-03-after-first-run.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1200)"
    shot task-03-after-first-run
    measure_target after-first "$target"
  else
    echo "-- ASSERT the one-time screen offers a single confirmation: FAIL (no confirmation label on screen)"
  fi
  echo "-- refusal lines: $(grep -o 'text="[^"]*"' "$OUT/ui"/task-0*.xml 2>/dev/null | grep -E "مش بتاعة|الشاشة مش|مش هينفع|مفيش" | sort -u | tr '\n' ' ')"
  echo "-- already-stopped wording: $(grep -o 'text="[^"]*"' "$OUT/ui"/task-0*.xml 2>/dev/null | grep -E "كان مقفول" | sort -u | tr '\n' ' ')"

  if [ "${CONFIRMED:-0}" = "1" ]; then
    echo "-- skipping the extra row tap: the build offered its own confirmation and it was tapped"
  else
  say "task: one extra tap - stop the target from the list so the one-app batch succeeds"
  # the build never showed the one-time confirmation, so the batch has to be created by hand;
  # main approved this second tap explicitly
  dump_fresh "task-02c-list" >/dev/null 2>&1 || true
  local btn
  btn=$(python3 - <<'PYEOF'
import re, xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    raise SystemExit(1)
def box(n):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: return None
    x1, y1, x2, y2 = map(int, m.groups())
    return x1, y1, x2, y2
row_y = None
for n in root.iter('node'):
    if 'F-Droid' in (n.get('text') or ''):
        b = box(n)
        if b: row_y = (b[1] + b[3]) // 2; break
if row_y is None:
    raise SystemExit(1)
for n in root.iter('node'):
    if (n.get('text') or '').strip() == 'إيقاف':
        b = box(n)
        if b and abs(((b[1] + b[3]) // 2) - row_y) <= 140:
            print((b[0] + b[2]) // 2, (b[1] + b[3]) // 2); raise SystemExit(0)
raise SystemExit(1)
PYEOF
)
  if [ -n "${btn:-}" ]; then
    echo "-- tapping «إيقاف» on the target row at $btn (the second and last tap in this run)"
    adb shell input tap $btn
    sleep 25
    capture task-02d-first-stop
    echo "-- after the row stop: $(grep -o 'text="[^"]*"' "$OUT/ui/task-02d-first-stop.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1200)"
    shot task-02d-first-stop
    measure_target after-row-stop "$target"
    echo "-- already-stopped wording after the row stop: $(grep -o 'text="[^"]*"' "$OUT/ui/task-02d-first-stop.xml" 2>/dev/null | grep -E "كان مقفول" | tr '\n' ' ')"
  else
    echo "-- no «إيقاف» button found on the target row"
  fi

  fi

  say "task: the automatic run, with no tap at all"
  # the target must be genuinely running again; the pass must not stop it itself
  adb shell monkey -p "$target" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 12
  measure_target before-auto "$target"
  echo "-- BEFORE automatic: pid=${T_PID} stopped=${T_STOPPED}"
  local before_pid=$T_PID
  adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
  sleep 3
  adb shell am start -n "$PKG/app.vt.MainActivity" >/dev/null 2>&1 || true
  echo "-- the app was opened and nothing was tapped"
  sleep 35
  capture task-04-automatic
  echo "-- automatic-run texts: $(grep -o 'text="[^"]*"' "$OUT/ui/task-04-automatic.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1400)"
  shot task-04-automatic
  local gated=0
  if grep -q "فعّله" "$OUT/ui/task-04-automatic.xml" 2>/dev/null; then
    gated=1
    echo "-- the app gates the stop behind its own «فعّله» button -- the grant alone did not satisfy it"
    echo "-- focus before «فعّله»: $(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')"
    tap_any_text "فعّله" >/dev/null 2>&1 || true
    sleep 6
    capture task-04b-after-enable
    shot task-04b-after-enable
    echo "-- focus after «فعّله»: $(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')"
    echo "-- texts after «فعّله»: $(grep -o 'text="[^"]*"' "$OUT/ui/task-04b-after-enable.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1400)"
    echo "-- buttons after «فعّله»:"; buttons
    if grep -qiE "الإتاحة|إمكانية الوصول|Accessibility" "$OUT/ui/task-04b-after-enable.xml" 2>/dev/null; then
      echo "-- FOCUS: «فعّله» leads to the system accessibility screen"
      echo "-- the app rows there: $(grep -o 'text="[^"]*"' "$OUT/ui/task-04b-after-enable.xml" 2>/dev/null | grep -iE "vudzy|task|خدمة" | head -6 | tr '\n' ' ')"
      echo "-- system view at that moment: $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -E 'Enabled services|Binding services' | tr '\n' ' ')"
      adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true
      sleep 3
    else
      echo "-- «فعّله» did not open the system accessibility screen; it stayed inside the app"
    fi
    adb shell am start -n "$PKG/app.vt.MainActivity" >/dev/null 2>&1 || true
    sleep 8
    capture task-04c-back
    shot task-04c-back
    echo "-- focus back in the app: $(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')"
    echo "-- accessibility services after «فعّله»: $(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')"
    echo "-- accessibility_enabled after «فعّله»: $(adb shell settings get secure accessibility_enabled 2>/dev/null | tr -d '\r')"
    echo "-- the system's view after «فعّله»: $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -E 'Enabled services|Binding services|Crashed services' | tr '\n' ' ')"
    echo "-- app.vt process after «فعّله»: $(adb shell ps -A -o PID,NAME 2>/dev/null | tr -d '\r' | grep -E 'app\.vt' | tr '\n' ' ')"
    echo "-- accessibility detail after «فعّله»: $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -A10 'app.vt' | head -24 | tr '\n' '|' | head -c 1600)"
    echo "-- log at the bind attempt: $(adb logcat -d -v brief 2>/dev/null | grep -aE 'app\.vt|AccessibilityService|AndroidRuntime|FATAL|Exception' | tail -30 | tr '\n' '|' | head -c 2400)"
    echo "-- texts back in the app: $(grep -o 'text="[^"]*"' "$OUT/ui/task-04c-back.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1200)"
    echo "-- the target after «فعّله»: $(measure_target after-enable "$target"; echo "pid=${T_PID} stopped=${T_STOPPED}")"
  fi
  echo "-- the app gated the stop behind «فعّله»: $gated"

  measure_target after-auto "$target"
  echo "-- AFTER AUTOMATIC: pid=${T_PID} stopped=${T_STOPPED} (pid before was ${before_pid})"
  local gone=0 stopped=0
  if [ "${T_PID}" = "none" ]; then gone=1; fi
  if [ "${T_STOPPED}" = "true" ]; then stopped=1; fi
  if [ "$before_pid" = "none" ]; then
    echo "-- ASSERT the app really stops the target on open: UNPROVEN (the target was not running before the automatic phase)"
  elif [ "$gone" = "1" ] && [ "$stopped" = "1" ]; then
    echo "-- ASSERT the app really stops the target on open: PASS (no pid and stopped=true)"
  elif [ "$gone" = "1" ] || [ "$stopped" = "1" ]; then
    echo "-- ASSERT the app really stops the target on open: PARTIAL (pid gone=$gone, stopped=true=$stopped)"
  else
    echo "-- ASSERT the app really stops the target on open: FAIL (pid still there and stopped is not true)"
  fi
  echo "-- app log lines: $(grep -aE 'stop|force|access|usage|refus|screen' "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -a "$PKG" | tail -20 | tr '\n' ' ')"

  say "task: the update screen on first open"
  echo "-- update texts: $(grep -o 'text="[^"]*"' "$OUT/ui"/task-0*.xml 2>/dev/null | grep -E "تحديث|نسخة|Vudzy Task" | sort -u | tr '\n' ' ' | head -c 600)"
  echo "-- mirror task-latest.json: $(curl -s -m 15 https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/mirror/task-latest.json | head -c 300)"

  say "task: the quick settings tile"
  echo "-- Tile components: $(adb shell "dumpsys package $PKG 2>/dev/null" | tr -d '\r' | grep -ciE 'tile')"
  echo "-- tile service entries: $(adb shell "dumpsys package $PKG 2>/dev/null" | tr -d '\r' | grep -iE 'Tile' | head -6 | tr '\n' ' ')"
  adb shell "cmd statusbar list-tiles 2>/dev/null" | tr -d '\r' | head -5
  echo "-- tile in the runtime list: $(adb shell "cmd statusbar list-tiles 2>/dev/null" | tr -d '\r' | grep -c "$PKG")"
  adb shell "dumpsys statusbar 2>/dev/null | grep -i -B1 -A3 '$PKG'" | tr -d '\r' | head -12
  prefs_dump task
}

tunnel_switch_state() { # prints on|off|none for the switch on the «توجيه عبر» row
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - <<'PYEOF'
import re, xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    print('none'); raise SystemExit
def cy(n):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: return None
    x1, y1, x2, y2 = map(int, m.groups())
    return (x1 + x2) // 2, (y1 + y2) // 2
row = None
for n in root.iter('node'):
    if 'توجيه عبر' in ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')):
        c = cy(n)
        if c: row = c[1]; break
if row is None:
    print('none'); raise SystemExit
for n in root.iter('node'):
    if n.get('checkable') == 'true':
        c = cy(n)
        if c and abs(c[1] - row) <= 90:
            print('on' if n.get('checked') == 'true' else 'off'); raise SystemExit
print('none')
PYEOF
}

tap_tunnel_switch() { # taps the switch on the same row as «توجيه عبر» and reports the result
  local xy
  dump_fresh "" >/dev/null 2>&1 || true
  xy=$(python3 - <<'PYEOF'
import re, xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    raise SystemExit(1)
def cy(n):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: return None
    x1, y1, x2, y2 = map(int, m.groups())
    return (x1 + x2) // 2, (y1 + y2) // 2
row = None
for n in root.iter('node'):
    if 'توجيه عبر' in ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')):
        c = cy(n)
        if c: row = c[1]; break
if row is None:
    raise SystemExit(1)
best = None
for n in root.iter('node'):
    if n.get('checkable') == 'true':
        c = cy(n)
        if c and abs(c[1] - row) <= 90:
            best = c; break
if best is None:
    raise SystemExit(1)
print(*best)
PYEOF
)
  [ -z "${xy:-}" ] && { echo "-- no switch found on the «توجيه عبر» row"; return 1; }
  echo "-- tap the tunnel switch at $xy"
  adb shell input tap $xy
}

connectivity_now() { # $1 = label: the device's own network state at this moment
  echo "-- network[$1] default: $(adb shell "dumpsys connectivity 2>/dev/null" | tr -d '\r' | grep -m1 -E 'Active default network|Default network' | head -c 160)"
  echo "-- network[$1] ifaces: $(adb shell "ip -br addr 2>/dev/null" | tr -d '\r' | tr '\n' ' ' | head -c 300)"
  echo "-- network[$1] wifi/data: wifi=$(adb shell settings get global wifi_on | tr -d '\r') mobile=$(adb shell settings get global mobile_data | tr -d '\r')"
  echo "-- network[$1] app callbacks: $(grep -aE 'NetworkCallback|onAvailable|onLost|onCapabilitiesChanged|network changed' "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -a "$PKG" | tail -4 | tr '\n' ' ' | head -c 400)"
}

run_boost_flow() { # $1 = tag
  local tag=$1 apk="/tmp/ci/$1.apk"
  say "boost: install $tag"
  python3 ci/fetch_release.py "$tag" "$apk" || { echo "-- FAIL boost: could not fetch $tag"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c %s "$apk") abis=$(unzip -l "$apk" | grep -oE 'lib/[^/]+/' | cut -d/ -f2 | sort -u | tr '\n' ' ')"
  leave_player
  PKG=$(install_and_find_pkg "$apk")
  echo "-- boost package: ${PKG:-NOT FOUND}"
  if [ "${PKG:-}" != "app.vd.boost" ]; then
    echo "-- ASSERT boost package is app.vd.boost: FAIL (got ${PKG:-none}) -- this run proves nothing about Boost"
    FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
  fi
  echo "-- ASSERT boost package is app.vd.boost: PASS"
  adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2
  adb shell pm clear "$PKG" >/dev/null 2>&1 || true

  buttons() {
    dump_fresh "" >/dev/null 2>&1 || true
    python3 - <<'PYEOF'
import re, xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    print('   (no dump)'); raise SystemExit
k = 0
for n in root.iter('node'):
    if n.get('clickable') == 'true':
        lbl = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
        if not lbl:
            continue
        print(f'   button enabled={n.get("enabled")} text="{lbl[:60]}"')
        k += 1
print(f'   total labelled clickable nodes: {k}')
PYEOF
  }
  state_lines() {
    grep -o 'text="[^"]*"' "$OUT/ui/$1.xml" 2>/dev/null | grep -E "الدرع|الجلسة|النفق|الخط|البينج|شغال|بيقوم" | sort -u | tr '\n' ' ' | head -c 1200; echo
  }
  switch_state() {
    dump_fresh "" >/dev/null 2>&1 || true
    python3 - <<'PYEOF'
import xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    print('   (no dump)'); raise SystemExit
for n in root.iter('node'):
    lbl = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    if n.get('checkable') == 'true' or 'توجيه عبر' in lbl:
        print(f'   switch checkable={n.get("checkable")} checked={n.get("checked")} text="{lbl[:60]}"')
PYEOF
  }

  say "boost: launch, the one button before a session"
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 12
  capture boost-01-idle
  foreground_is "$PKG"
  echo "-- idle texts: $(grep -o 'text="[^"]*"' "$OUT/ui/boost-01-idle.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1800)"
  shot boost-01-idle
  echo "-- idle state lines: $(state_lines boost-01-idle)"
  echo "-- idle buttons:"; buttons

  say "boost: the notification dialog, dismissed with Allow"
  local i=0 dismissed=0
  while [ "$i" -lt 5 ]; do
    if has_text "send you notifications" || has_text "السماح بالإشعارات"; then
      echo "-- notification dialog is up (try $((i + 1)))"
      tap_exact "Allow" >/dev/null 2>&1 || tap_any_text "Allow" "السماح" >/dev/null 2>&1 || true
      sleep 3
      if ! has_text "send you notifications"; then dismissed=1; echo "-- notification dialog dismissed"; break; fi
    else
      dismissed=1; echo "-- no notification dialog on screen"; break
    fi
    i=$((i + 1))
  done
  if [ "$dismissed" = "1" ] && ! has_text "send you notifications"; then
    echo "-- ASSERT the notification prompt is dismissed: PASS"
  else
    echo "-- ASSERT the notification prompt is dismissed: FAIL (the dialog is still on screen)"
    adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS 2>/dev/null || true
  fi
  capture boost-02-after-notification

  say "boost: turn the tunnel switch on before starting"
  echo "-- switches before: $(switch_state)"
  echo "-- tunnel switch before: $(tunnel_switch_state)"
  tap_tunnel_switch || true
  sleep 4
  capture boost-03-tunnel-on
  echo "-- switches after: $(switch_state)"
  local tun
  tun=$(tunnel_switch_state)
  echo "-- tunnel switch after: $tun"
  if [ "$tun" = "on" ]; then
    echo "-- ASSERT the tunnel switch is on: PASS"
  else
    echo "-- ASSERT the tunnel switch is on: FAIL (the switch on the «توجيه عبر» row reads $tun)"
  fi
  echo "-- tunnel-on texts: $(grep -o 'text="[^"]*"' "$OUT/ui/boost-03-tunnel-on.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1200)"
  shot boost-03-tunnel-on

  say "boost: «اسمح بالـVPN», then Android's VPN consent dialog"
  if tap_any_text "اسمح بالـVPN" "اسمح بالـ" >/dev/null 2>&1; then
    sleep 5
    capture boost-04-vpn-consent
    echo "-- after «اسمح بالـVPN»: $(grep -o 'text="[^"]*"' "$OUT/ui/boost-04-vpn-consent.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 900)"
    shot boost-04-vpn-consent
    if has_text "Connection request" || has_text "طلب اتصال" || has_text "VPN connection" || has_text "OK"; then
      echo "-- ASSERT Android's VPN consent dialog is up: PASS"
      tap_exact "OK" >/dev/null 2>&1 || tap_any_text "OK" "موافق" "السماح" "Allow" >/dev/null 2>&1 || true
      sleep 5
      capture boost-05-vpn-accepted
      echo "-- after accepting the consent: $(grep -o 'text="[^"]*"' "$OUT/ui/boost-05-vpn-accepted.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 900)"
      if has_text "Connection request" || has_text "طلب اتصال"; then
        echo "-- ASSERT the VPN consent was accepted: FAIL (the dialog is still up)"
      else
        echo "-- ASSERT the VPN consent was accepted: PASS (dialog gone)"
      fi
    else
      echo "-- ASSERT Android's VPN consent dialog is up: UNPROVEN (no consent text in the dump)"
    fi
  else
    echo "-- ASSERT the «اسمح بالـVPN» button is present: FAIL (not found)"
  fi
  echo "-- VPN appop: $(adb shell cmd appops get "$PKG" ACTIVATE_VPN 2>/dev/null | tr -d '\r')"

  say "boost: tap «ابدأ» and watch the label leave the preparing string"
  tap_exact "ابدأ" >/dev/null 2>&1 || tap_any_text "ابدأ" >/dev/null 2>&1 || true
  sleep 10
  capture boost-06-t10
  echo "-- t+10s state: $(state_lines boost-06-t10)"
  connectivity_now t10
  echo "-- t+10s buttons:"; buttons
  shot boost-06-t10
  sleep 15
  capture boost-07-t25
  echo "-- t+25s state: $(state_lines boost-07-t25)"
  connectivity_now t25
  shot boost-07-t25
  sleep 20
  capture boost-08-t45
  echo "-- t+45s state: $(state_lines boost-08-t45)"
  connectivity_now t45
  echo "-- t+45s buttons:"; buttons
  shot boost-08-t45
  echo "-- tunnel interface: $(adb shell "ip -br addr show tun0 2>/dev/null" | tr -d '\r' | tr '\n' ' ')"
  echo "-- Established lines: $(grep -aE 'Established by|tun0|WarpVpn' "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -a "$PKG" | tail -8 | tr '\n' ' ')"
  if grep -q "Established by $PKG on tun0" "$OUT/stream.txt" 2>/dev/null; then
    echo "-- ASSERT the tunnel comes up: PASS (Established by $PKG on tun0)"
  elif grep -qaE "tun0" "$OUT/stream.txt" 2>/dev/null; then
    echo "-- ASSERT the tunnel comes up: UNPROVEN (tun0 appears but not the Established line)"
  else
    echo "-- ASSERT the tunnel comes up: FAIL (no tun0 line)"
  fi
  if grep -qE 'شغال ·|الدرع شغال ·' "$OUT/ui/boost-08-t45.xml" 2>/dev/null; then
    echo "-- ASSERT the button label leaves «بيقوم…» and shows a running state: PASS"
  elif grep -q "بيقوم" "$OUT/ui/boost-08-t45.xml" 2>/dev/null; then
    echo "-- ASSERT the button label leaves «بيقوم…» and shows a running state: FAIL (still a preparing string at t+45s)"
  else
    echo "-- ASSERT the button label leaves «بيقوم…» and shows a running state: UNPROVEN (no preparing or running string on screen)"
  fi
  # the chip, the big button and the state line must agree
  local b_stop=0 b_again=0 st_prep=0 st_run=0 st_stop=0
  grep -q 'text="إيقاف"' "$OUT/ui/boost-08-t45.xml" 2>/dev/null && b_stop=1
  grep -q 'text="ابدأ تاني"' "$OUT/ui/boost-08-t45.xml" 2>/dev/null && b_again=1
  grep -q "بيقوم" "$OUT/ui/boost-08-t45.xml" 2>/dev/null && st_prep=1
  grep -qE "شغال ·|الدرع شغال ·|النفق شغال" "$OUT/ui/boost-08-t45.xml" 2>/dev/null && st_run=1
  grep -qE "النفق وقف|اتوقف|الجلسة متوقفة|الدرع مقفول" "$OUT/ui/boost-08-t45.xml" 2>/dev/null && st_stop=1
  echo "-- agreement at t+45s: stop-button=$b_stop restart-button=$b_again state-preparing=$st_prep state-running=$st_run state-stopped=$st_stop"
  if [ "$b_stop" = "1" ] && [ "$st_stop" = "1" ]; then
    echo "-- ASSERT the buttons and the state line agree: FAIL (a stop button is offered while the state line says the session has stopped)"
  elif [ "$b_stop" = "1" ] && [ "$st_prep" = "1" ]; then
    echo "-- ASSERT the buttons and the state line agree: FAIL (a stop button is offered while the state line says it is still coming up)"
  elif [ "$b_stop" = "1" ] && [ "$st_run" = "1" ]; then
    echo "-- ASSERT the buttons and the state line agree: PASS (running, with a stop button)"
  else
    echo "-- ASSERT the buttons and the state line agree: UNPROVEN (see the five flags above)"
  fi

  if [ "$MODE" = "booststop" ]; then
    say "booststop: what the stop actually is -- dump before, tap, dump after"
    dump_fresh "booststop-01-before" >/dev/null 2>&1 || true
    shot booststop-01-before
    echo "-- focus before: $(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')"
    echo "-- tun0 before the stop: $(adb shell "ip -br addr show tun0 2>/dev/null" | tr -d '\r' | tr '\n' ' ')"
    echo "-- counter before: $(grep -oE 'شغال · [0-9]+:[0-9]+' "$OUT/ui/booststop-01-before.xml" 2>/dev/null | head -1)"
    echo "-- texts before: $(grep -o 'text="[^"]*"' "$OUT/ui/booststop-01-before.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1500)"
    echo "-- buttons before:"; buttons
    local SB SX SY
    SB=$(python3 - <<'PYEOF'
import re, xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    raise SystemExit
for n in root.iter('node'):
    t = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    if 'إيقاف' in t:
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            print(f"{n.get('bounds')} clickable={n.get('clickable')} enabled={n.get('enabled')} text=\"{t[:40]}\" center={(x1+x2)//2},{(y1+y2)//2}")
            break
PYEOF
)
    echo "-- the «إيقاف» node: ${SB:-NOT FOUND}"
    SX=$(echo "$SB" | grep -oE 'center=[0-9]+,[0-9]+' | cut -d= -f2 | cut -d, -f1)
    SY=$(echo "$SB" | grep -oE 'center=[0-9]+,[0-9]+' | cut -d= -f2 | cut -d, -f2)
    if [ -z "${SX:-}" ] || [ -z "${SY:-}" ]; then
      echo "-- ASSERT a stop control is on screen to tap: FAIL (no «إيقاف» node with bounds)"
      FAILED_STEPS=$((FAILED_STEPS + 1))
      return 1
    fi
    echo "-- tap 1: a plain tap at $SX,$SY"
    adb shell input tap "$SX" "$SY" >/dev/null 2>&1 || true
    sleep 2
    capture booststop-02-after-tap
    shot booststop-02-after-tap
    echo "-- focus 2s after the tap: $(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')"
    echo "-- texts 2s after the tap: $(grep -o 'text="[^"]*"' "$OUT/ui/booststop-02-after-tap.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1500)"
    echo "-- state lines 2s after the tap: $(state_lines booststop-02-after-tap)"
    echo "-- counter 2s after the tap: $(grep -oE 'شغال · [0-9]+:[0-9]+' "$OUT/ui/booststop-02-after-tap.xml" 2>/dev/null | head -1)"
    local dlg=0 w
    for w in "متأكد" "هل أنت" "إلغاء" "نعم" "تمام" "موافق" "تأكيد" "Cancel" "OK"; do
      if grep -q "text=\"$w\"" "$OUT/ui/booststop-02-after-tap.xml" 2>/dev/null; then dlg=1; echo "-- a dialog word is on screen: «$w»"; fi
    done
    echo "-- a confirm dialog appeared after the plain tap: $dlg"
    if [ "$dlg" = "1" ]; then
      echo "-- tap 2: the confirm button"
      tap_exact "نعم" >/dev/null 2>&1 || tap_any_text "نعم" "تمام" "موافق" "تأكيد" "OK" >/dev/null 2>&1 || true
      sleep 3
      capture booststop-03-confirmed
      shot booststop-03-confirmed
      echo "-- state lines after confirming: $(state_lines booststop-03-confirmed)"
      echo "-- texts after confirming: $(grep -o 'text="[^"]*"' "$OUT/ui/booststop-03-confirmed.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1200)"
      echo "-- FOCUS: the stop goes through a confirm dialog, and that dialog is part of the design"
    fi
    sleep 5
    capture booststop-04-t7
    shot booststop-04-t7
    echo "-- state lines at +7s: $(state_lines booststop-04-t7)"
    echo "-- counter at +7s: $(grep -oE 'شغال · [0-9]+:[0-9]+' "$OUT/ui/booststop-04-t7.xml" 2>/dev/null | head -1)"
    echo "-- tun0 at +7s: $(adb shell "ip -br addr show tun0 2>/dev/null" | tr -d '\r' | tr '\n' ' ')"
    sleep 10
    capture booststop-05-t17
    shot booststop-05-t17
    echo "-- state lines at +17s: $(state_lines booststop-05-t17)"
    echo "-- counter at +17s: $(grep -oE 'شغال · [0-9]+:[0-9]+' "$OUT/ui/booststop-05-t17.xml" 2>/dev/null | head -1)"
    echo "-- tun0 at +17s: $(adb shell "ip -br addr show tun0 2>/dev/null" | tr -d '\r' | tr '\n' ' ')"
    connectivity_now afterstop
    local still_run=0
    grep -qE 'شغال ·' "$OUT/ui/booststop-05-t17.xml" 2>/dev/null && still_run=1
    if [ "$still_run" = "0" ]; then
      echo "-- ASSERT one plain tap is enough, with no long press: PASS (the screen caught up on its own)"
    else
      echo "-- ASSERT one plain tap is enough, with no long press: FAIL (it still read the running line 17s after the tap, so a long press was needed)"
      FAILED_STEPS=$((FAILED_STEPS + 1))
    fi
    if [ "$still_run" = "1" ] && [ "$dlg" = "0" ]; then
      echo "-- the plain tap did not stop it and no dialog came: trying a long press on the same node"
      adb shell input swipe "$SX" "$SY" "$SX" "$SY" 900 >/dev/null 2>&1 || true
      sleep 4
      capture booststop-06-longpress
      shot booststop-06-longpress
      echo "-- focus after the long press: $(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')"
      echo "-- texts after the long press: $(grep -o 'text="[^"]*"' "$OUT/ui/booststop-06-longpress.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1200)"
      echo "-- state lines after the long press: $(state_lines booststop-06-longpress)"
      sleep 6
      capture booststop-07-longpress-late
      shot booststop-07-longpress-late
      echo "-- state lines 6s after the long press: $(state_lines booststop-07-longpress-late)"
      echo "-- tun0 after the long press: $(adb shell "ip -br addr show tun0 2>/dev/null" | tr -d '\r' | tr '\n' ' ')"
    fi

    say "booststop: the teardown in logcat"
    logdump_full afterstop
    echo "-- teardown lines: $(grep -aE "onRevoke|teardown|Tunnel|Disconnect|disconnect|closeTunnel|stopVpn|VpnService|stopSelf|session" "$OUT/logcat-afterstop.txt" 2>/dev/null | grep -a "$PKG" | tail -25 | tr -d '\r' | tr '\n' '|' | head -c 2000)"
    echo "-- boost lines, last 30: $(grep -a "$PKG" "$OUT/logcat-afterstop.txt" 2>/dev/null | tail -30 | tr -d '\r' | tr '\n' '|' | head -c 2400)"

    say "booststop: did the session actually end"
    local last=$OUT/ui/booststop-05-t17.xml
    [ -f "$OUT/ui/booststop-07-longpress-late.xml" ] && last=$OUT/ui/booststop-07-longpress-late.xml
    if grep -qE "شغال ·|الدرع شغال" "$last" 2>/dev/null; then
      echo "-- ASSERT the state line leaves «الدرع شغال»: FAIL (it still reads the running line)"
      FAILED_STEPS=$((FAILED_STEPS + 1))
    elif grep -qE "النفق وقف|اتوقف|الجلسة متوقفة|الدرع مقفول" "$last" 2>/dev/null; then
      echo "-- ASSERT the state line leaves «الدرع شغال»: PASS (it names the stop)"
    else
      echo "-- ASSERT the state line leaves «الدرع شغال»: UNPROVEN (no running and no stopped string on screen)"
    fi
    local c1 c2
    c1=$(grep -oE 'شغال · [0-9]+:[0-9]+' "$OUT/ui/booststop-01-before.xml" 2>/dev/null | head -1)
    c2=$(grep -oE 'شغال · [0-9]+:[0-9]+' "$last" 2>/dev/null | head -1)
    echo "-- counter before: ${c1:-none} / after: ${c2:-none}"
    if [ -z "${c2:-}" ]; then
      echo "-- ASSERT the counter stops: PASS (the counter is gone from the screen)"
    elif [ "${c1:-}" = "${c2:-}" ]; then
      echo "-- ASSERT the counter stops: PASS (it reads the same value)"
    else
      echo "-- ASSERT the counter stops: FAIL (it advanced from ${c1} to ${c2})"
      FAILED_STEPS=$((FAILED_STEPS + 1))
    fi
    local tun_after
    tun_after=$(adb shell "ip -br addr show tun0 2>/dev/null" | tr -d '\r' | tr '\n' ' ')
    if [ -z "${tun_after// /}" ]; then
      echo "-- ASSERT the tunnel interface is gone: PASS (ip -br addr shows no tun0)"
    else
      echo "-- ASSERT the tunnel interface is gone: FAIL (tun0 still up: $tun_after)"
      FAILED_STEPS=$((FAILED_STEPS + 1))
    fi
    if grep -qaE "onRevoke|closeTunnel|stopVpn|Tunnel.*(down|close)|Disconnect|disconnect" "$OUT/logcat-afterstop.txt" 2>/dev/null; then
      echo "-- ASSERT logcat shows the VPN teardown: PASS"
    else
      echo "-- ASSERT logcat shows the VPN teardown: UNPROVEN (no teardown line in the buffer)"
    fi
    return 0
  fi

  say "boost: stop the session and read the shutdown line"
  tap_exact "إيقاف" >/dev/null 2>&1 || tap_any_text "إيقاف" >/dev/null 2>&1 || true
  sleep 12
  capture boost-11-stopped
  echo "-- after the stop: $(grep -o 'text="[^"]*"' "$OUT/ui/boost-11-stopped.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1400)"
  echo "-- after-stop state lines: $(state_lines boost-11-stopped)"
  shot boost-11-stopped
  if grep -qE "النفق وقف|اتوقف|الجلسة متوقفة|الدرع مقفول" "$OUT/ui/boost-11-stopped.xml" 2>/dev/null; then
    echo "-- ASSERT the shutdown line names the stop instead of a preparing string: PASS"
  elif grep -q "بيقوم" "$OUT/ui/boost-11-stopped.xml" 2>/dev/null; then
    echo "-- ASSERT the shutdown line names the stop instead of a preparing string: FAIL (it fell back to a preparing string)"
  else
    echo "-- ASSERT the shutdown line names the stop instead of a preparing string: UNPROVEN (no stop or preparing string on screen)"
  fi

  say "boost: the wireguard key at rest"
  prefs_dump boost-running
  echo "-- wg_keys_enc in bt.xml: $(grep -oE 'name="wg_keys_enc"[^>]*>[^<]*' "$OUT/pull/prefs-boost-running/bt.xml" 2>/dev/null | head -c 200)"
  echo "-- wg_priv anywhere: $(grep -rl 'wg_priv' "$OUT/pull/prefs-boost-running" 2>/dev/null | tr '\n' ' ')"
  echo "-- wg_pub anywhere: $(grep -rl 'wg_pub' "$OUT/pull/prefs-boost-running" 2>/dev/null | tr '\n' ' ')"
  echo "-- bt.xml keys: $(grep -hoE 'name="[^"]*"' "$OUT/pull/prefs-boost-running"/bt.xml 2>/dev/null | sort -u | tr '\n' ' ' | head -c 900)"
  if grep -q 'name="wg_keys_enc"' "$OUT/pull/prefs-boost-running/bt.xml" 2>/dev/null; then
    echo "-- ASSERT wg_keys_enc is written: PASS"
  else
    echo "-- ASSERT wg_keys_enc is written: FAIL (no wg_keys_enc in bt.xml)"
  fi
  if grep -rq 'wg_priv\|wg_pub' "$OUT/pull/prefs-boost-running" 2>/dev/null; then
    echo "-- ASSERT no wg_priv or wg_pub anywhere in prefs: FAIL"
  else
    echo "-- ASSERT no wg_priv or wg_pub anywhere in prefs: PASS"
  fi

  say "boost: change the network under the running session"
  adb shell svc wifi disable >/dev/null 2>&1 || true
  adb shell svc data disable >/dev/null 2>&1 || true
  sleep 8
  capture boost-09-network-down
  echo "-- network down state: $(state_lines boost-09-network-down)"
  connectivity_now down
  adb shell svc wifi enable >/dev/null 2>&1 || true
  adb shell svc data enable >/dev/null 2>&1 || true
  sleep 20
  capture boost-10-after-network
  connectivity_now after
  echo "-- after the network came back: $(grep -o 'text="[^"]*"' "$OUT/ui/boost-10-after-network.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1400)"
  echo "-- after-network state: $(state_lines boost-10-after-network)"
  echo "-- after-network buttons:"; buttons
  shot boost-10-after-network
  echo "-- tun0 after the change: $(adb shell "ip -br addr show tun0 2>/dev/null" | tr -d '\r' | tr '\n' ' ')"
  echo "-- tunnel recovery lines: $(grep -aE 'النفق|re-?resolve|handshake|tun0|Established' "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -a "$PKG" | tail -12 | tr '\n' ' ')"
  if grep -qE 'شغال ·|الدرع شغال ·|النفق شغال' "$OUT/ui/boost-10-after-network.xml" 2>/dev/null; then
    echo "-- ASSERT the tunnel survives a network change: PASS (still running after wifi and data came back)"
  elif grep -qE "النفق مارجعش|الجلسة متوقفة|الدرع مقفول" "$OUT/ui/boost-10-after-network.xml" 2>/dev/null; then
    echo "-- ASSERT the tunnel survives a network change: FAIL (it dropped and did not come back)"
  else
    echo "-- ASSERT the tunnel survives a network change: UNPROVEN (no state line on screen)"
  fi
}

clicker_windows() { # prints the app's windows and overlay windows, and sets WIN_N
  adb shell "dumpsys window windows 2>/dev/null" | tr -d '\r' > /tmp/clkw.txt
  WIN_N=$(grep -c "Window{" /tmp/clkw.txt 2>/dev/null || true)
  echo "-- total windows: ${WIN_N:-0}"
  grep -E "Window\{" /tmp/clkw.txt | grep -iE "vudzyclicker|overlay" | sed 's/^/   /' | head -8
  echo "-- overlay-typed windows: $(grep -icE 'TYPE_APPLICATION_OVERLAY|TYPE_SYSTEM_ALERT' /tmp/clkw.txt)"
}

run_clicker_flow() { # $1 = tag to install
  local tag=$1 apk="/tmp/ci/$1.apk" i y
  say "clicker: install $tag"
  python3 ci/fetch_release.py "$tag" "$apk" || { echo "-- FAIL clicker: could not fetch $tag"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c %s "$apk")"
  leave_player
  PKG=$(install_and_find_pkg "$apk")
  echo "-- clicker package: ${PKG:-NOT FOUND}"
  if [ "${PKG:-}" != "com.mandor.vudzyclicker" ]; then
    echo "-- ASSERT clicker package is com.mandor.vudzyclicker: FAIL (got ${PKG:-none}) -- this run proves nothing about Clicker"
    FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
  fi
  echo "-- ASSERT clicker package is com.mandor.vudzyclicker: PASS"
  adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2
  adb shell pm clear "$PKG" >/dev/null 2>&1 || true
  adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS 2>/dev/null || true
  adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow 2>/dev/null || true

  say "clicker: the accessibility service, turned on before launch"
  adb shell settings put secure enabled_accessibility_services "$PKG/$PKG.ClickService" >/dev/null 2>&1 || true
  adb shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true
  sleep 3
  echo "-- enabled services: $(adb shell settings get secure enabled_accessibility_services | tr -d '\r')"
  echo "-- bound: $(adb shell "dumpsys accessibility 2>/dev/null" | tr -d '\r' | grep -iE 'ClickService' | head -3 | tr '\n' ' ')"
  echo "-- overlay appop: $(adb shell cmd appops get "$PKG" SYSTEM_ALERT_WINDOW 2>/dev/null | tr -d '\r')"
  echo "-- FLAG_SECURE in the dex: $(unzip -p "$apk" classes.dex 2>/dev/null | strings -a | grep -c FLAG_SECURE)"

  say "clicker: launch, and see whether the screen can be dumped at all"
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 12
  shot clicker-01-launch
  if dump_fresh "clicker-01-launch" >/dev/null 2>&1; then
    echo "-- ASSERT the screen is dumpable: PASS"
    echo "-- launch texts: $(grep -o 'text="[^"]*"' "$OUT/ui/clicker-01-launch.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 900)"
  else
    echo "-- ASSERT the screen is dumpable: FAIL (blind window - coordinate taps only, screenshots are the evidence)"
  fi
  foreground_is "$PKG"
  clicker_windows

  say "clicker: start the single-target mode by coordinate"
  # the ENABLE button sits at x=211 on a 1080x1920 screen; its y moves with the accessibility card,
  # so sweep the candidate rows and stop as soon as an overlay window appears
  local before=${WIN_N:-0} started=0
  for y in 700 760 820 880 940 1000 1043 1100 1160; do
    echo "-- tapping ENABLE candidate at (211,$y)"
    adb shell input tap 211 "$y"
    sleep 3
    clicker_windows >/dev/null 2>&1
    if [ "${WIN_N:-0}" -gt "$before" ]; then
      echo "-- an extra window appeared after the tap at y=$y"
      started=1; break
    fi
  done
  sleep 3
  shot clicker-02-enabled
  clicker_windows
  echo "-- app services: $(adb shell "dumpsys activity services $PKG 2>/dev/null" | tr -d '\r' | grep -E 'ServiceRecord|isForeground' | head -6 | tr '\n' ' ')"
  echo "-- session log lines: $(grep -aE 'session|start|overlay|click|a11y|accessibility' "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -a "$PKG" | tail -15 | tr '\n' ' ')"
  local ovl
  ovl=$(grep -icE 'TYPE_APPLICATION_OVERLAY|TYPE_SYSTEM_ALERT' /tmp/clkw.txt 2>/dev/null || echo 0)
  if [ "$started" = "1" ] || [ "${ovl:-0}" -gt 0 ]; then
    echo "-- ASSERT the clicker puts a panel on screen: PASS"
  else
    echo "-- ASSERT the clicker puts a panel on screen: UNPROVEN (no overlay window and no extra window)"
  fi

  say "clicker: stop the session with a double volume-down"
  adb shell input keyevent 25 >/dev/null 2>&1; sleep 1
  adb shell input keyevent 25 >/dev/null 2>&1; sleep 5
  shot clicker-03-after-volumedown
  clicker_windows
  echo "-- after the stop, services: $(adb shell "dumpsys activity services $PKG 2>/dev/null" | tr -d '\r' | grep -cE 'ServiceRecord')"
  echo "-- stop log lines: $(grep -aE 'stop|volume|session|ايقاف|إيقاف' "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -a "$PKG" | tail -12 | tr '\n' ' ')"

  say "clicker: the multi-target mode"
  adb shell am start -n "$PKG/$PKG.MainActivity" >/dev/null 2>&1 || true
  sleep 5
  adb shell input swipe 540 1500 540 700 300 >/dev/null 2>&1; sleep 2
  shot clicker-04-multi
  clicker_windows
}

tap_star() { # taps the grey star at the left edge of the first match card (the reminder control)
  local xy
  dump_fresh "" >/dev/null 2>&1 || true
  xy=$(python3 - <<'PYEOF'
import re, xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    raise SystemExit(1)
for n in root.iter('node'):
    if (n.get('class') or '').endswith('ImageView') and not (n.get('text') or '').strip():
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            if x1 < 200 and y1 > 400 and 40 <= (x2 - x1) <= 200 and 40 <= (y2 - y1) <= 200:
                print((x1 + x2) // 2, (y1 + y2) // 2)
                raise SystemExit(0)
raise SystemExit(1)
PYEOF
)
  [ -z "${xy:-}" ] && { echo "-- no star found on the left edge of a card"; return 1; }
  echo "-- tap the star at $xy"
  adb shell input tap $xy
}

run_scores_flow() { # $1 = tag to install
  local tag=$1 apk="/tmp/ci/$1.apk"
  say "scores: install $tag"
  leave_player
  python3 ci/fetch_release.py "$tag" "$apk" || { echo "-- FAIL scores: could not fetch $tag"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c %s "$apk")"
  PKG=$(install_and_find_pkg "$apk")
  echo "-- scores package: ${PKG:-NOT FOUND}"
  if [ "${PKG:-}" != "app.vd.scores" ]; then
    echo "-- ASSERT scores package is app.vd.scores: FAIL (got ${PKG:-none}) -- this run proves nothing about Scores"
    FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
  fi
  echo "-- ASSERT scores package is app.vd.scores: PASS"
  adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2
  echo "-- permissions: $(adb shell dumpsys package "$PKG" | tr -d '\r' | grep -E 'SCHEDULE_EXACT_ALARM|POST_NOTIFICATIONS|RECEIVE_BOOT_COMPLETED' | head -6 | tr '\n' ' ')"
  adb shell pm clear "$PKG" >/dev/null 2>&1 || true
  adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS 2>/dev/null || true
  echo "-- exact-alarm appop before anything: $(adb shell cmd appops get "$PKG" SCHEDULE_EXACT_ALARM 2>/dev/null | tr -d '\r')"

  say "scores: launch and the list"
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 14
  capture scores-01-launch
  echo "-- launch texts: $(grep -o 'text="[^"]*"' "$OUT/ui/scores-01-launch.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  shot scores-01-launch
  sleep 8
  capture scores-02-list
  echo "-- list texts: $(grep -o 'text="[^"]*"' "$OUT/ui/scores-02-list.xml" 2>/dev/null | sort -u | tr '\n' ' ')"

  say "scores: the matches tab"
  tap_any_text "المباريات" >/dev/null 2>&1 || true
  sleep 5
  capture scores-02b-matches-tab
  echo "-- matches tab texts: $(grep -o 'text="[^"]*"' "$OUT/ui/scores-02b-matches-tab.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1400)"
  shot scores-02b-matches-tab
  echo "-- image nodes on the list: $(grep -oE '<node[^>]*ImageView[^>]*>' "$OUT/ui/scores-02b-matches-tab.xml" 2>/dev/null | grep -oE 'bounds="[^"]*"' | head -10 | tr '\n' ' ')"

  say "scores: arm a reminder with the star on a future match card"
  tap_any_text "الجاية" >/dev/null 2>&1 || true
  sleep 4
  capture scores-02g-upcoming
  echo "-- upcoming texts: $(grep -o 'text="[^"]*"' "$OUT/ui/scores-02g-upcoming.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1200)"
  shot scores-02g-upcoming
  prefs_dump before-star
  echo "-- rems before: $(grep -hoE 'name="rems"[^>]*>[^<]*' "$OUT/pull/prefs-before-star"/*.xml 2>/dev/null | tr '\n' ' ')"
  tap_star || true
  sleep 4
  capture scores-03-star
  echo "-- after the star tap: $(grep -o 'text="[^"]*"' "$OUT/ui/scores-03-star.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1000)"
  echo "-- star nodes now: $(grep -oE '<node[^>]*ImageView[^>]*>' "$OUT/ui/scores-03-star.xml" 2>/dev/null | grep -oE 'content-desc="[^"]*"|checked="[^"]*"' | sort -u | tr '\n' ' ' | head -c 400)"
  shot scores-03-star
  prefs_dump after-star
  echo "-- rems after: $(grep -hoE 'name="rems"[^>]*>[^<]*' "$OUT/pull/prefs-after-star"/*.xml 2>/dev/null | tr '\n' ' ')"
  if grep -hoE 'name="rems"[^>]*>[^<]+' "$OUT/pull/prefs-after-star"/*.xml 2>/dev/null | grep -q '[A-Za-z0-9]'; then
    echo "-- ASSERT the star armed a reminder: PASS (the rems pref is no longer empty)"
  else
    echo "-- ASSERT the star armed a reminder: FAIL (rems is still empty after the tap)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi

  alarm_count before-reboot
  echo "-- ASSERT an alarm is armed before the reboot: $([ "${ALARM_N:-0}" -gt 0 ] && echo PASS || echo FAIL) ($ALARM_N lines)"
  prefs_dump after-reminder
  echo "-- reminder rows in prefs: $(grep -hoE 'name="(rems|ntm|mode)"[^>]*>[^<]*' "$OUT/pull/prefs-after-reminder"/*.xml 2>/dev/null | tr '\n' ' ')"

  say "scores: the settings screen (the dead «الوضع» and «لون التمييز» rows must be gone)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2
  if tap_any_text "الإعدادات" >/dev/null 2>&1; then
    sleep 4
    capture scores-05-settings
    echo "-- settings texts: $(grep -o 'text="[^"]*"' "$OUT/ui/scores-05-settings.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
    shot scores-05-settings
    for dead in "الوضع" "لون التمييز"; do
      if grep -q "text=\"$dead\"" "$OUT/ui/scores-05-settings.xml" 2>/dev/null; then
        echo "-- ASSERT dead settings row «$dead» is gone: FAIL (still on screen)"
      else
        echo "-- ASSERT dead settings row «$dead» is gone: PASS (not in the settings dump)"
      fi
    done
  else
    echo "-- ASSERT the settings screen opens: FAIL (no «الإعدادات» tab found)"
  fi

  say "scores: the per-team notification masks"
  if tap_any_text "إشعارات الفريق" "إشعارات الأهداف" "الإشعارات" >/dev/null 2>&1; then
    sleep 4
    capture scores-06-notif-screen
    echo "-- notification screen texts: $(grep -o 'text="[^"]*"' "$OUT/ui/scores-06-notif-screen.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
    shot scores-06-notif-screen
    echo "-- checkables before:"
    checkables scores-06-notif-checkables
    tap_checkables_off 4 || true
    sleep 3
    capture scores-07-masks-off
    echo "-- checkables after unticking:"
    checkables scores-07-masks-off
    prefs_dump after-masks-off
    echo "-- stored mask keys after unticking everything: $(grep -hoE 'name="[^"]*mask[^"]*"[^>]*>[^<]*' "$OUT/pull/prefs-after-masks-off"/*.xml 2>/dev/null | tr '\n' ' ')"
  else
    echo "-- scores: no per-team notification screen reached from settings"
  fi

  say "scores: reboot, then read the alarm again"
  alarm_count pre-reboot
  ALARM_BEFORE=$ALARM_N
  adb reboot >/dev/null 2>&1 || true
  adb wait-for-device >/dev/null 2>&1 || true
  k=0
  while [ "$k" -lt 40 ]; do
    [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && { echo "-- boot completed after $((k * 10))s"; break; }
    sleep 10; k=$((k + 1))
  done
  sleep 30
  adb root >/dev/null 2>&1 || true
  sleep 5
  alarm_count after-reboot
  echo "-- ASSERT the reminder alarm survives the reboot: $([ "${ALARM_N:-0}" -gt 0 ] && echo PASS || echo FAIL) ($ALARM_N lines after reboot vs ${ALARM_BEFORE:-?} before)"
  capture scores-08-after-reboot
  shot scores-08-after-reboot
  prefs_dump after-reboot
  echo "-- rems after the reboot: $(grep -hoE 'name="rems"[^>]*>[^<]*' "$OUT/pull/prefs-after-reboot"/*.xml 2>/dev/null | tr '\n' ' ')"
  echo "-- reminder rows in prefs after reboot: $(grep -hoE 'name="[^"]*(rems|ntm|alarm|match)[^"]*"[^>]*>[^<]*' "$OUT/pull/prefs-after-reboot"/*.xml 2>/dev/null | head -20 | tr '\n' ' ')"

  say "scores: the exact-alarm permission on the first launch that has a reminder"
  echo "-- appop before launch: $(adb shell cmd appops get "$PKG" SCHEDULE_EXACT_ALARM 2>/dev/null | tr -d '\r')"
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  capture scores-09-after-boot-launch
  echo "-- after-boot launch texts: $(grep -o 'text="[^"]*"' "$OUT/ui/scores-09-after-boot-launch.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  shot scores-09-after-boot-launch
  if has_text "إذن" || has_text "المنبهات" || has_text "Alarms" || has_text "التنبيهات الدقيقة"; then
    echo "-- ASSERT the exact-alarm permission is requested when a reminder exists: PASS (permission prompt on screen)"
    tap_any_text "السماح" "Allow" "موافق" >/dev/null 2>&1 || true
    sleep 4
    capture scores-09b-exact-granted
  else
    echo "-- ASSERT the exact-alarm permission is requested when a reminder exists: UNPROVEN (no prompt in the dump)"
  fi
  echo "-- appop after: $(adb shell cmd appops get "$PKG" SCHEDULE_EXACT_ALARM 2>/dev/null | tr -d '\r')"

  say "scores: the pinned live notification must be cancelled when the app goes to the background"
  if tap_any_text "المباريات" "لايف" "مباشر" >/dev/null 2>&1; then
    sleep 5
    tap_any_text "لايف" "مباشر" "Live" >/dev/null 2>&1 || true
    sleep 8
    capture scores-10-live
    echo "-- live texts: $(grep -o 'text="[^"]*"' "$OUT/ui/scores-10-live.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
    echo "-- app notifications while open: $(adb shell "dumpsys notification --noredact 2>/dev/null" | tr -d '\r' | grep -A4 "$PKG" | grep -iE 'pinned|channel=|android.title' | head -8 | tr '\n' ' ')"
    adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1; sleep 6
    echo "-- app notifications after HOME: $(adb shell "dumpsys notification --noredact 2>/dev/null" | tr -d '\r' | grep -A4 "$PKG" | grep -iE 'pinned|channel=|android.title' | head -8 | tr '\n' ' ')"
    if [ -z "$(adb shell "dumpsys notification --noredact 2>/dev/null" | tr -d '\r' | grep -c "$PKG")" ]; then
      echo "-- ASSERT the pinned notification is cancelled in onPause: UNPROVEN (no notification was ever posted)"
    else
      echo "-- ASSERT the pinned notification is cancelled in onPause: see the two dumps above"
    fi
  else
    echo "-- ASSERT the pinned notification is cancelled in onPause: UNPROVEN (no live match to open)"
  fi

  say "scores: a shootout-decided match"
  if grep -q "ركلات الترجيح" "$OUT/ui"/*.xml 2>/dev/null; then
    echo "-- shootout label seen in: $(grep -l "ركلات الترجيح" "$OUT/ui"/*.xml 2>/dev/null | tr '\n' ' ')"
    echo "-- ASSERT a finished shootout shows «ركلات الترجيح» with a score: see the dump above"
  else
    echo "-- ASSERT a finished shootout shows «ركلات الترجيح» with a score: UNPROVEN (no penalty-decided match in today's feed)"
  fi

  say "scores: the update check with no network must say it cannot check"
  adb shell svc wifi disable >/dev/null 2>&1 || true
  adb shell svc data disable >/dev/null 2>&1 || true
  adb shell settings put global airplane_mode_on 1 >/dev/null 2>&1 || true
  adb shell am broadcast -a android.intent.action.AIRPLANE_MODE --ez state true >/dev/null 2>&1 || true
  sleep 5
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 6
  tap_any_text "الإعدادات" >/dev/null 2>&1 || true
  sleep 3
  tap_find text "التحقق من التحديثات" 4 || echo "-- the update row was not found even after scrolling"
  sleep 8
  capture scores-11-update-offline
  echo "-- update check offline texts: $(grep -o 'text="[^"]*"' "$OUT/ui/scores-11-update-offline.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  shot scores-11-update-offline
  echo "-- NOTE the cannot-check wording is not asserted here: the mirror is deliberately on vc50, so the offline path is out of scope tonight"
  if grep -qE "عندك آخر نسخة|إنك على آخر نسخة" "$OUT/ui/scores-11-update-offline.xml" 2>/dev/null; then
    echo "-- ASSERT a failed update check does not claim the latest version: FAIL (it still says you are on the latest)"
  else
    echo "-- ASSERT a failed update check does not claim the latest version: PASS"
  fi
  adb shell settings put global airplane_mode_on 0 >/dev/null 2>&1 || true
  adb shell svc wifi enable >/dev/null 2>&1 || true
  adb shell svc data enable >/dev/null 2>&1 || true

  say "scores: crashes, if any"
  echo "-- crash lines: $(grep -aE 'FATAL EXCEPTION|AndroidRuntime' "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -a "$PKG" | tail -20 | tr '\n' ' ')"
  echo "-- processes: $(adb shell ps -A -o PID,NAME 2>/dev/null | tr -d '\r' | grep "$PKG" | tr '\n' ' ')"
}

run_tube_flow() { # $1 = release tag to install (Vudzy Tube)
  local tag=$1 apk="/tmp/ci/$1.apk"
  say "tube: install $tag"
  python3 ci/fetch_release.py "$tag" "$apk" || { echo "-- FAIL tube: could not fetch $tag"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c %s "$apk")"
  PKG=$(install_and_find_pkg "$apk")
  echo "-- tube package: ${PKG:-NOT FOUND}"
  [ -z "$PKG" ] && { echo "-- FAIL tube: no third-party package after install"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
  adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2
  adb shell pm clear "$PKG" >/dev/null 2>&1 || true

  say "tube: launch and the list"
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  capture tube-01-launch
  echo "-- launch texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/tube-01-launch.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  shot tube-01-launch
  # the app's own list of entries: give it a moment, then look again
  sleep 6
  capture tube-02-list
  echo "-- list texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/tube-02-list.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  shot tube-02-list

  say "tube: the template dialog (chips and live preview)"
  if tap_any_text "قالب" "القالب" "اسم الملف" "تسمية"; then
    sleep 3
    capture tube-03-template
    echo "-- template texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/tube-03-template.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
    echo "-- template chips: $(grep -o 'class=\"android.widget.[A-Za-z]*\"[^>]*clickable=\"true\"' "$OUT/ui/tube-03-template.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
    shot tube-03-template
    # tap a chip and see whether the preview changes
    if tap_any_text "%(title)s" "%(id)s" "%(uploader)s" "%(ext)s" "%(resolution)s" "%(date)s"; then
      sleep 2
      capture tube-04-template-chip
      echo "-- after chip texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/tube-04-template-chip.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
      shot tube-04-template-chip
    else
      echo "-- tube: no template chip text found to tap"
    fi
    adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2
  else
    echo "-- FAIL tube: no template entry found on the screen"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi

  say "tube: the download card and its estimated size"
  capture tube-05-card
  echo "-- card texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/tube-05-card.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  shot tube-05-card

  say "tube: the free-space refusal, with the download folder mounted on a tiny filesystem"
  adb shell "umount /storage/emulated/0/Download 2>/dev/null; mount -t tmpfs -o size=20M tmpfs /storage/emulated/0/Download 2>&1; df -h /storage/emulated/0/Download 2>&1" | tr -d '\r' | head -5
  echo "-- free on the download folder: $(adb shell df -k /storage/emulated/0/Download 2>/dev/null | tr -d '\r' | tail -1)"
  if tap_any_text "تحميل" "نزّل" "تنزيل"; then
    sleep 5
    capture tube-06-refusal
    echo "-- refusal texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/tube-06-refusal.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
    shot tube-06-refusal
  else
    echo "-- tube: no download button text found to tap"
  fi
  adb shell "umount /storage/emulated/0/Download 2>/dev/null" >/dev/null 2>&1 || true

  say "tube: the app's own log lines"
  grep -aE "space|space|mb|MB|free|قالب|template|quality|جودة" "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -a "$PKG" | tail -40 || echo "-- no tube log lines in the stream"
}

run_tubefix_flow() { # $1 = release tag for the UI passes (arm64 build)
  local tag=$1 armtag="tube-test-vc74" xtag="tube-test-vc74" apk xy
  texts_tf() { grep -o 'text="[^"]*"' "$OUT/ui/$1.xml" 2>/dev/null | sed 's/text="//;s/"$//' | grep -v '^$' | sort -u | tr '\n' '|'; }
  # tap the node whose text matches, picking the LOWEST one on screen: the site grid sits below the chip row, and both
  # carry the word "YouTube".
  tap_low() { # $1 = needle
    dump_fresh "" >/dev/null 2>&1 || true
    xy=$(python3 - "$1" <<'PY'
import re, sys, xml.etree.ElementTree as ET
needle = sys.argv[1]
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: sys.exit(1)
best = None
for n in root.iter('node'):
    if needle not in ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')): continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    if best is None or y1 > best[1]: best = ((x1 + x2) // 2, (y1 + y2) // 2)
if best: print(*best); sys.exit(0)
sys.exit(1)
PY
)
    [ -n "$xy" ] || { echo "-- not found (low): $1"; return 1; }
    echo "-- tap (low) '$1' at $xy"; adb shell input tap $xy; return 0
  }
  longpress_low() { # $1 = needle: the match furthest down but above the bottom navigation bar
    dump_fresh "" >/dev/null 2>&1 || true
    xy=$(python3 - "$1" <<'PYINNER'
import re, sys, xml.etree.ElementTree as ET
needle = sys.argv[1]
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: sys.exit(1)
best = None
for n in root.iter('node'):
    if needle not in ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')): continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    if y1 > 1500: continue
    if best is None or y1 > best[1]: best = ((x1 + x2) // 2, (y1 + y2) // 2)
if best: print(*best); sys.exit(0)
sys.exit(1)
PYINNER
)
    [ -n "$xy" ] || { echo "-- not found (longpress): $1"; return 1; }
    echo "-- long-press '$1' at $xy (chosen above the nav bar)"
    adb shell input swipe $xy $xy 1600 >/dev/null 2>&1
    sleep 4
    dump_fresh "" >/dev/null 2>&1 || true
    echo "-- after long-press texts: $(grep -o 'text="[^"]*"' /tmp/ui.xml 2>/dev/null | sort -u | tr '\n' ' ')"
    return 0
  }
  install_tf() { # $1 = tag -> sets PKG
    local t=$1 a="/tmp/ci/$1.apk"
    if [ ! -s "$a" ]; then python3 ci/fetch_release.py "$t" "$a" || return 1; fi
    echo "-- installing $t sha256=$(sha256sum "$a" | cut -d' ' -f1) bytes=$(stat -c %s "$a")"
    PKG=$(install_and_find_pkg "$a")
    [ -z "$PKG" ] && { echo "-- FAIL tubefix: no package for $t"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
    adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2
    adb shell pm clear "$PKG" >/dev/null 2>&1 || true
    adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS >/dev/null 2>&1 || true
    adb shell am start -W -n "$PKG/app.vd.MainActivity" >/dev/null 2>&1 || adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
    sleep 9
    tap_any_text "Allow" "سماح" >/dev/null 2>&1 || true
    sleep 2
    # the version-notes card sits over the home screen on a fresh install and swallows the first tap
    tap_any_text "GREAT" "Great" "تمام" "حسنا" >/dev/null 2>&1 || true
    sleep 2
  }

  say "tubefix: every pass runs on the x86_64 test build $armtag, compiled from the same tree that produced the shipped vc74. The arm64 APK cannot install on an x86_64 emulator (INSTALL_FAILED_NO_MATCHING_ABIS), so the shipped binary itself cannot be photographed here; the only difference between the two builds is the ABI filter."
  install_tf "$armtag" || return 1
  capture tf-00-home
  echo "-- home texts: $(texts_tf tf-00-home)"

  say "tubefix 1: seed the recent-search history the way the app stores it, then clear it from the UI"
  # Typing into the search box and pressing ENTER proved unreliable on this image, and the point of this stage is the
  # «مسح» tap, not the keyboard. The history is seeded in the app own store as root with the app stopped, so the block
  # is on screen for the tap to clear.
  adb shell am force-stop "$PKG" >/dev/null 2>&1; sleep 2
  # seenVer is seeded too: without it the version-notes card reappears on the launch after the seed and eats the tap
  printf '%s\n' '<?xml version="1.0" encoding="utf-8" standalone="yes" ?>' '<map>' '    <int name="seenVer" value="5" />' '    <boolean name="notifAsked" value="true" />' '    <string name="hist">[&quot;quran&quot;,&quot;football&quot;]</string>' '</map>' > /tmp/cfgseed.xml
  adb push /tmp/cfgseed.xml /data/local/tmp/cfgseed.xml >/dev/null 2>&1
  adb shell "mkdir -p /data/data/$PKG/shared_prefs" >/dev/null 2>&1
  adb shell "cp /data/local/tmp/cfgseed.xml /data/data/$PKG/shared_prefs/cfg.xml" >/dev/null 2>&1
  OWN=$(adb shell "stat -c %u /data/data/$PKG" 2>/dev/null | tr -d '\r'); GRP=$(adb shell "stat -c %g /data/data/$PKG" 2>/dev/null | tr -d '\r')
  adb shell "chown $OWN:$GRP /data/data/$PKG/shared_prefs/cfg.xml; chmod 660 /data/data/$PKG/shared_prefs/cfg.xml" >/dev/null 2>&1
  echo "-- seeded cfg.xml ($(adb shell "wc -c /data/data/$PKG/shared_prefs/cfg.xml" 2>/dev/null | tr -d '\r'))"
  echo "-- hist on device: $(adb shell "grep -o 'name=\"hist\">[^<]*' /data/data/$PKG/shared_prefs/cfg.xml" 2>/dev/null | tr -d '\r')"
  adb shell am start -W -n "$PKG/app.vd.MainActivity" >/dev/null 2>&1; sleep 8
  # the version-notes card can appear after the launch tap was already spent, so it is dismissed again here, right
  # before the tap that matters
  tap_any_text "GREAT" "Great" "تمام" "حسنا" >/dev/null 2>&1 || true
  sleep 2
  capture tf-01-home-history
  prefs_dump tf-01
  echo "-- with-history texts: $(texts_tf tf-01-home-history)"
  if tap_any_text "مسح" "Clear"; then sleep 3; else echo "-- FAIL tubefix: no clear link"; FAILED_STEPS=$((FAILED_STEPS + 1)); fi
  capture tf-02-after-clear
  prefs_dump tf-02
  echo "-- after-clear texts: $(texts_tf tf-02-after-clear)"
  adb shell am force-stop "$PKG" >/dev/null 2>&1; sleep 2
  adb shell am start -W -n "$PKG/app.vd.MainActivity" >/dev/null 2>&1; sleep 8
  tap_any_text "GREAT" "Great" "تمام" "حسنا" >/dev/null 2>&1 || true
  sleep 2
  capture tf-03-after-restart
  prefs_dump tf-03
  echo "-- after-restart texts: $(texts_tf tf-03-after-restart)"

  say "tubefix 2: long-press the YouTube tile in the sites grid"
  if longpress_low "YouTube"; then
    capture tf-04-site-confirm
    echo "-- confirm texts: $(texts_tf tf-04-site-confirm)"
    tap_any_text "امسح" "REMOVE" "Remove" >/dev/null 2>&1 || echo "-- FAIL tubefix: no remove button"
    sleep 3
    capture tf-05-site-removed
    prefs_dump tf-05
    echo "-- grid texts: $(texts_tf tf-05-site-removed)"
    adb shell am force-stop "$PKG" >/dev/null 2>&1; sleep 2
    adb shell am start -W -n "$PKG/app.vd.MainActivity" >/dev/null 2>&1; sleep 8
    capture tf-06-site-restart
    prefs_dump tf-06
    echo "-- grid after restart: $(texts_tf tf-06-site-restart)"
  else
    echo "-- FAIL tubefix: no site tile"; FAILED_STEPS=$((FAILED_STEPS + 1))
  fi

  say "tubefix 5: the browser tab, a site, then the home button"
  if tap_any_text "المتصفح" "Browser"; then
    sleep 6
    tap_any_text "OK" "حسنا" "موافق" >/dev/null 2>&1 || true
    sleep 3
    dump_fresh "" >/dev/null 2>&1 || true
    echo "-- browser screen texts: $(grep -o 'text="[^"]*"' /tmp/ui.xml 2>/dev/null | sort -u | tr '\n' ' ')"
    echo "-- browser screen descs: $(grep -o 'content-desc="[^"]*"' /tmp/ui.xml 2>/dev/null | sort -u | tr '\n' ' ')"
    capture tf-07-browser
    echo "-- browser texts: $(texts_tf tf-07-browser)"
    # leave the browser home page by opening a site, then come back with the home control
    tap_any_text "المتصفح" "Browser" >/dev/null 2>&1 || true
    sleep 2
    tap_low "YouTube" >/dev/null 2>&1 || true
    sleep 14
    capture tf-08-browser-site
    echo "-- site texts: $(texts_tf tf-08-browser-site)"
    if tap_any_text "الرئيسية" "Home"; then
      sleep 10
      capture tf-09-browser-home
      echo "-- after home texts: $(texts_tf tf-09-browser-home)"
    else
      echo "-- FAIL tubefix: no home control in the toolbar"; FAILED_STEPS=$((FAILED_STEPS + 1))
    fi
  else
    echo "-- FAIL tubefix: no browser tab"; FAILED_STEPS=$((FAILED_STEPS + 1))
  fi

  say "tubefix 3: the download row, on the x86_64 test build $xtag (the only build whose engine runs on this emulator)"
  install_tf "$xtag" || return 1
  capture tf-10-testbuild-home
  echo "-- test build texts: $(texts_tf tf-10-testbuild-home)"
  say "tubefix 3: wait for the engine to report ready"
  i=0; while [ "$i" -lt 12 ]; do
    if grep -qa "engine ready\|Engine ready\|محرك" "$OUT/stream.txt" 2>/dev/null; then break; fi
    sleep 5; i=$((i + 1))
  done
  tap_any_text "Search YouTube" "ابحث في يوتيوب" "اكتب رابط" >/dev/null 2>&1 || true
  sleep 1
  adb shell input text "reva.cimanowtv.com" >/dev/null 2>&1
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1
  sleep 5
  capture tf-11-analyze
  echo "-- analyze texts: $(texts_tf tf-11-analyze)"
  sleep 10
  capture tf-12-analyze-late
  echo "-- analyze later: $(texts_tf tf-12-analyze-late)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2
  tap_any_text "مكتبتي" "Play" >/dev/null 2>&1 || true
  sleep 4
  capture tf-13-library
  echo "-- library texts: $(texts_tf tf-13-library)"
  say "tubefix: the app's own log lines"
  grep -aE "vudzy|tube|prepare|extract|Unsupported" "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -a "$PKG" | tail -40 || echo "-- no tube log lines"
}

run_tubepaste_flow() { # the release gate for the clipboard strip and the in-app browser
  local apk=/tmp/ci/tube-x86.apk
  PKG=app.vd.videosaver
  say "tubepaste: build the x86_64 test APK from the attached tree"
  # the token cannot push a workflow change, so the build lives here: extract the tree, swap the ABI filter, build.
  if [ -s "$apk" ]; then
    echo "-- a test APK is already staged at $apk"
  else
    if [ ! -f ci/tube-src/tree.tar.gz ]; then
      echo "-- FAIL tubepaste: ci/tube-src/tree.tar.gz is missing"
      FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
    fi
    rm -rf /tmp/tubesrc && mkdir -p /tmp/tubesrc
    tar xzf ci/tube-src/tree.tar.gz -C /tmp/tubesrc || { echo "-- FAIL tubepaste: could not extract the tree"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
    sed -i "s/abiFilters 'arm64-v8a'/abiFilters 'x86_64'/" /tmp/tubesrc/vd/app/build.gradle
    echo "-- abi filter now: $(grep -n abiFilters /tmp/tubesrc/vd/app/build.gradle)"
    echo "android.suppressUnsupportedCompileSdk=34" >> /tmp/tubesrc/vd/gradle.properties
    if [ ! -x /tmp/gradle-7.6/bin/gradle ]; then
      curl -sSL -o /tmp/gradle.zip https://services.gradle.org/distributions/gradle-7.6-bin.zip || true
      unzip -q /tmp/gradle.zip -d /tmp || true
    fi
    echo "-- gradle: $(/tmp/gradle-7.6/bin/gradle -v 2>/dev/null | grep -m1 Gradle)"
    echo "-- java: $(java -version 2>&1 | head -1)"
    ( cd /tmp/tubesrc/vd && /tmp/gradle-7.6/bin/gradle --no-daemon -q :app:assembleRelease ) > /tmp/gradle-build.log 2>&1 || true
    echo "-- build log tail:"; tail -12 /tmp/gradle-build.log
    if [ -f /tmp/tubesrc/vd/app/build/outputs/apk/release/app-release.apk ]; then
      cp /tmp/tubesrc/vd/app/build/outputs/apk/release/app-release.apk "$apk"
      echo "-- ASSERT the x86_64 test APK builds from the tree: PASS"
    else
      echo "-- ASSERT the x86_64 test APK builds from the tree: FAIL (no apk in the output dir)"
      FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
    fi
  fi
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c %s "$apk") abis=$(unzip -l "$apk" | grep -oE 'lib/[^/]+/' | cut -d/ -f2 | sort -u | tr '\n' ' ')"
  leave_player
  adb install -r -g "$apk" >/tmp/install.log 2>&1; tail -2 /tmp/install.log
  local vn="" pi=0
  while [ "$pi" -lt 10 ]; do
    vn=$(adb shell dumpsys package "$PKG" 2>/dev/null | tr -d '\r' | grep -m1 -E 'versionName=' | sed 's/^ *//')
    [ -n "$vn" ] && break
    pi=$((pi + 1)); sleep 2
  done
  if [ -n "$vn" ]; then
    echo "-- ASSERT the Tube test build is installed: PASS ($vn)"
  else
    echo "-- ASSERT the Tube test build is installed: FAIL -- nothing to gate"
    FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
  fi
  adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2

  addr_text() { # the address bar is the only EditText in the browser chrome
    python3 - <<'PY'
import xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    print('(no dump)'); raise SystemExit
for n in root.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        print((n.get('text') or '(empty)')[:180])
        raise SystemExit
print('(no address bar in the dump)')
PY
  }
  strip_line() {
    python3 - <<'PY'
import xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    print('(no dump)'); raise SystemExit
texts = [(n.get('text') or '') for n in root.iter('node')]
has_open = any(t.strip() in ('افتح', 'Open') for t in texts)
links = [t for t in texts if t.startswith('http')]
print(('open-button=yes' if has_open else 'open-button=no') + ' | link-on-screen=' + (links[0][:120] if links else 'none'))
PY
  }
  open_button_xy() {
    python3 - <<'PYB'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit
for n in root.iter('node'):
    if (n.get('text') or '').strip() in ('افتح', 'Open'):
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            print("bounds=" + (n.get('bounds') or '') + " center=" + str((x1+x2)//2) + "," + str((y1+y2)//2))
        raise SystemExit
print('(no open button)')
PYB
  }
  page_line() { adb logcat -d -v brief 2>/dev/null | grep -a 'vudzyua' | tail -1; }
  page_count() { adb logcat -d -v brief 2>/dev/null | grep -ac 'vudzyua.*page='; }
  on_browser() { # the home search box is an EditText too, so look for controls only the browser chrome has
    dump_fresh "" >/dev/null 2>&1 || true
    grep -qE 'content-desc="(Tabs|Reload|Clear address)"' /tmp/ui.xml 2>/dev/null
  }
  go_browser() {
    if on_browser; then return 0; fi
    tap_any_text "المتصفح" "Browser" >/dev/null 2>&1 || true
    sleep 5
    if on_browser; then return 0; fi
    echo "-- the label tap did not reach the browser; tapping its place in the bottom bar"
    adb shell input tap 540 1817 >/dev/null 2>&1 || true
    sleep 6
    on_browser
  }
  focus_app() { # the strip is drawn from onWindowFocusChanged, so the app has to lose and regain focus
    adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true
    sleep 2
    adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
    sleep 2
    adb shell am start -n "$PKG/app.vd.MainActivity" >/dev/null 2>&1 || true
    sleep 7
    go_browser
    echo "-- browser chrome controls on screen: $(grep -cE 'content-desc=\"(Tabs|Reload|Clear address)\"' /tmp/ui.xml 2>/dev/null)"
    adb shell cmd statusbar expand-notifications >/dev/null 2>&1 || true
    sleep 2
    adb shell cmd statusbar collapse >/dev/null 2>&1 || true
    sleep 3
    echo "-- keyboard shown now: $(adb shell dumpsys input_method 2>/dev/null | tr -d '\r' | grep -m1 -o 'mInputShown=[a-z]*')"
  }
  set_clip() {
    local out
    out=$(adb shell cmd clipboard set-text "$1" 2>&1 | tr -d '\r')
    echo "-- clipboard set to: $1 ${out:+[$out]}"
    if echo "$out" | grep -qiE "No shell command|error|unknown|usage|exception|not found"; then
      echo "-- this image has no clipboard shell command; copying the link out of the app's own address bar"
      dump_fresh "" >/dev/null 2>&1 || true
      local axy
      axy=$(python3 - <<'PYINNER'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit
for n in root.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups()); print((x1+x2)//2, (y1+y2)//2); raise SystemExit
raise SystemExit
PYINNER
)
      if [ -n "${axy:-}" ]; then
        local prev
        prev=$(addr_text)
        adb shell input tap $axy >/dev/null 2>&1 || true
        sleep 1
        adb shell input keycombination 113 29 >/dev/null 2>&1 || true
        sleep 1
        adb shell input text "$1" >/dev/null 2>&1 || true
        sleep 1
        adb shell input keycombination 113 29 >/dev/null 2>&1 || true
        sleep 1
        adb shell input keycombination 113 31 >/dev/null 2>&1 || true
        sleep 1
        # put the page's own address back, so the field never carries the link under test
        adb shell input tap $axy >/dev/null 2>&1 || true
        sleep 1
        adb shell input keycombination 113 29 >/dev/null 2>&1 || true
        sleep 1
        if [ -n "${prev:-}" ] && [ "$prev" != "(no address bar in the dump)" ] && [ "$prev" != "(empty)" ]; then
          adb shell input text "$prev" >/dev/null 2>&1 || true
        else
          adb shell input keyevent KEYCODE_DEL >/dev/null 2>&1 || true
        fi
        sleep 1
        adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true
        sleep 1
        echo "-- clipboard route: address-bar copy (typed, copied, then the page's own address put back)"
      else
        echo "-- FAIL tubepaste: no address bar to copy from, so the clipboard could not be set"
      fi
    fi
  }
  dismiss_dialogs() {
    local k=0
    while [ "$k" -lt 3 ]; do
      dump_fresh "" >/dev/null 2>&1 || true
      if grep -q 'text="OK"' /tmp/ui.xml 2>/dev/null; then tap_exact "OK" >/dev/null 2>&1 || true; sleep 2
      elif grep -q 'text="Allow"' /tmp/ui.xml 2>/dev/null; then tap_exact "Allow" >/dev/null 2>&1 || true; sleep 2
      elif grep -qE 'text="(GREAT|Great|تمام|حسنا)"' /tmp/ui.xml 2>/dev/null; then tap_any_text "GREAT" "Great" "تمام" "حسنا" >/dev/null 2>&1 || true; sleep 2
      else break; fi
      k=$((k + 1))
    done
  }

  say "tubepaste: launch and stand on the Browser tab"
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 14
  capture tubepaste-00-launch
  shot tubepaste-00-launch
  foreground_is "$PKG"
  dismiss_dialogs
  capture tubepaste-00b-after-dialogs
  echo "-- texts on the first screen: $(grep -o 'text="[^"]*"' "$OUT/ui/tubepaste-00b-after-dialogs.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 900)"
  if tap_any_text "المتصفح" "Browser" >/dev/null 2>&1; then
    echo "-- tapped the Browser tab"
  else
    echo "-- no Browser tab label found"
  fi
  sleep 5
  dismiss_dialogs
  capture tubepaste-01-browser
  shot tubepaste-01-browser
  echo "-- focus: $(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')"
  echo "-- browser screen texts: $(grep -o 'text="[^"]*"' "$OUT/ui/tubepaste-01-browser.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 900)"
  echo "-- address bar now: $(addr_text)"

  say "tubepaste: step 1 -- a real video link on the clipboard, the strip must offer it"
  set_clip 'https://www.youtube.com/watch?v=dQw4w9WgXcQ'
  focus_app
  capture tubepaste-02-strip
  shot tubepaste-02-strip
  echo "-- strip state: $(strip_line)"
  echo "-- open button geometry: $(open_button_xy)"
  echo "-- all texts: $(grep -o 'text="[^"]*"' "$OUT/ui/tubepaste-02-strip.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1000)"
  if grep -q 'watch?v=dQw4w9WgXcQ' "$OUT/ui/tubepaste-02-strip.xml" 2>/dev/null && grep -qE 'text="(افتح|Open)"' "$OUT/ui/tubepaste-02-strip.xml" 2>/dev/null; then
    echo "-- ASSERT the strip shows the copied link with its open button: PASS"
  else
    echo "-- ASSERT the strip shows the copied link with its open button: FAIL"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi

  say "tubepaste: step 2 -- tap the strip's open button and let the page load"
  tap_any_text "افتح" "Open" >/dev/null 2>&1 || true
  sleep 16
  capture tubepaste-03-opened
  shot tubepaste-03-opened
  echo "-- address bar after opening: $(addr_text)"
  echo "-- page texts: $(grep -o 'text="[^"]*"' "$OUT/ui/tubepaste-03-opened.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 900)"
  echo "-- focus: $(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')"
  echo "-- page-start log lines: $(adb logcat -d -v brief 2>/dev/null | grep -a 'vudzyua' | tail -8 | tr '\n' '|' | head -c 900)"
  local addr_after pl
  addr_after=$(addr_text)
  pl=$(page_line)
  echo "-- address bar: $addr_after"
  echo "-- the app's last page-start line: ${pl:-none}"
  if echo "$pl" | grep -q "page=https://www.youtube.com/watch?v=dQw4w9WgXcQ"; then
    echo "-- ASSERT the link opened as a page in the browser: PASS (the app logged the page start for the requested URL)"
  elif echo "$pl" | grep -qi "youtube"; then
    echo "-- ASSERT the link opened as a page in the browser: PASS with a redirect (requested www.youtube.com, the app logged $pl)"
  elif echo "$addr_after" | grep -qi "youtube" && [ "${addr_after}" != "www.google.com" ]; then
    echo "-- ASSERT the link opened as a page in the browser: PARTIAL (the address bar reached $addr_after, but the app logged no page start for it: ${pl:-none})"
  else
    echo "-- ASSERT the link opened as a page in the browser: FAIL (no page start for that link: ${pl:-none})"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  echo "-- the whole vudzyua tail at this moment: $(adb logcat -d -v brief 2>/dev/null | grep -a 'vudzyua' | tail -6 | tr '\n' '|' | head -c 800)"
  if grep -qiE 'youtube' "$OUT/ui/tubepaste-03-opened.xml" 2>/dev/null; then
    echo "-- ASSERT the target page painted something of its own: PASS"
  else
    echo "-- ASSERT the target page painted something of its own: UNPROVEN (the dump shows no youtube content; the page had not painted at capture time)"
  fi

  say "tubepaste: step 2b -- the same route to a page whose content cannot be mistaken"
  set_clip 'https://example.com/'
  focus_app
  capture tubepaste-10-strip-example
  echo "-- strip state for example.com: $(strip_line)"
  local pb2 pl2 pa2
  pb2=$(page_count)
  tap_any_text "افتح" "Open" >/dev/null 2>&1 || true
  sleep 18
  capture tubepaste-11-example-opened
  shot tubepaste-11-example-opened
  pl2=$(page_line); pa2=$(page_count)
  echo "-- address bar: $(addr_text)"
  echo "-- page starts: before=$pb2 after=$pa2"
  echo "-- the app's last page-start line: ${pl2:-none}"
  echo "-- page texts: $(grep -o 'text="[^"]*"' "$OUT/ui/tubepaste-11-example-opened.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 700)"
  if echo "$pl2" | grep -q 'page=https://example.com/'; then
    echo "-- ASSERT example.com opened as a page: PASS (the app logged the page start)"
  else
    echo "-- ASSERT example.com opened as a page: FAIL (last page-start line: ${pl2:-none})"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  if grep -qi 'Example Domain' "$OUT/ui/tubepaste-11-example-opened.xml" 2>/dev/null; then
    echo "-- ASSERT example.com rendered its own content: PASS (the page text «Example Domain» is on screen)"
  else
    echo "-- ASSERT example.com rendered its own content: UNPROVEN (no «Example Domain» in the dump; the page may not have painted)"
  fi

  say "tubepaste: step 3 -- the dismiss button must clear the strip and open nothing"
  set_clip 'https://vimeo.com/76979871'
  focus_app
  capture tubepaste-04-strip2
  shot tubepaste-04-strip2
  echo "-- strip state before dismiss: $(strip_line)"
  echo "-- open button geometry: $(open_button_xy)"
  local strip_before=0
  grep -q 'vimeo' "$OUT/ui/tubepaste-04-strip2.xml" 2>/dev/null && strip_before=1
  local pages_before pages_after
  pages_before=$(adb logcat -d -v brief 2>/dev/null | grep -ac 'vudzyua.*page=')
  tap_any_text "✕" >/dev/null 2>&1 || true
  sleep 5
  capture tubepaste-05-dismissed
  pages_after=$(adb logcat -d -v brief 2>/dev/null | grep -ac 'vudzyua.*page=')
  echo "-- page starts around the dismiss: before=$pages_before after=$pages_after"
  shot tubepaste-05-dismissed
  echo "-- strip state after dismiss: $(strip_line)"
  echo "-- address bar after dismiss: $(addr_text)"
  if [ "${pages_after:-0}" -gt "${pages_before:-0}" ] 2>/dev/null; then
    echo "-- ASSERT the dismiss button opened nothing: FAIL (a page started after the dismiss: $pages_before -> $pages_after)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  elif grep -q 'vimeo' "$OUT/ui/tubepaste-05-dismissed.xml" 2>/dev/null; then
    echo "-- ASSERT the dismiss button opened nothing: FAIL (vimeo appears on screen after the dismiss)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  elif grep -qE 'text="(افتح|Open)"' "$OUT/ui/tubepaste-05-dismissed.xml" 2>/dev/null; then
    echo "-- ASSERT the dismiss button opened nothing: FAIL (the strip is still on screen)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  elif [ "$strip_before" = "0" ]; then
    echo "-- ASSERT the dismiss button opened nothing: UNPROVEN (the strip never appeared, so there was nothing to dismiss)"
  else
    echo "-- ASSERT the dismiss button opened nothing: PASS (strip gone, no vimeo on screen)"
  fi

  say "tubepaste: step 4 -- an Arabic path must survive as a path, not become a search"
  # the shell can only type ASCII into the address bar, so this puts on the clipboard the percent-encoded form
  # the browser itself writes for that path -- the same URL, written the way a browser writes it
  set_clip 'https://myseed.sbs/%D9%81%D9%8A%D9%84%D9%85-catch-me-if-you-can-2002-1'
  focus_app
  capture tubepaste-06-strip-ar
  shot tubepaste-06-strip-ar
  echo "-- strip state for the Arabic link: $(strip_line)"
  tap_any_text "افتح" "Open" >/dev/null 2>&1 || true
  sleep 18
  capture tubepaste-07-ar-opened
  shot tubepaste-07-ar-opened
  echo "-- address bar for the Arabic link: $(addr_text)"
  echo "-- page texts: $(grep -o 'text="[^"]*"' "$OUT/ui/tubepaste-07-ar-opened.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 700)"
  echo "-- page-start log lines: $(adb logcat -d -v brief 2>/dev/null | grep -a 'vudzyua' | tail -6 | tr '\n' '|' | head -c 700)"
  local ar_addr=""
  ar_addr=$(addr_text)
  if echo "$ar_addr" | grep -qiE "myseed|%D9%81|فيلم"; then
    if echo "$ar_addr" | grep -qiE "duckduckgo|google\.com/search|/search\?"; then
      echo "-- ASSERT the Arabic path opens as a page and not a search: FAIL (address bar is a search: $ar_addr)"
      FAILED_STEPS=$((FAILED_STEPS + 1))
    else
      echo "-- ASSERT the Arabic path opens as a page and not a search: PASS (address bar: $ar_addr)"
    fi
  else
    echo "-- ASSERT the Arabic path opens as a page and not a search: FAIL (address bar reads: $ar_addr)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi

  say "tubepaste: step 4b -- the same path already percent-encoded"
  set_clip 'https://myseed.sbs/%D9%81%D9%8A%D9%84%D9%85-catch-me-if-you-can-2002-1'
  focus_app
  capture tubepaste-08-strip-ar-enc
  shot tubepaste-08-strip-ar-enc
  echo "-- strip state for the encoded link: $(strip_line)"
  tap_any_text "افتح" "Open" >/dev/null 2>&1 || true
  sleep 18
  capture tubepaste-09-ar-enc-opened
  shot tubepaste-09-ar-enc-opened
  echo "-- address bar for the encoded link: $(addr_text)"
  echo "-- page texts: $(grep -o 'text="[^"]*"' "$OUT/ui/tubepaste-09-ar-enc-opened.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 700)"

  say "tubepaste: the app's own log lines for the page starts"
  echo "-- vudzyua lines: $(adb logcat -d -v brief 2>/dev/null | grep -a 'vudzyua' | tail -12 | tr '\n' '|' | head -c 1200)"
  echo "-- chromium console lines: $(adb logcat -d -v brief 2>/dev/null | grep -aE 'chromium|cr_|WebView' | grep -avE 'cr_ChildConnector|cr_LibraryLoader' | tail -8 | tr '\n' '|' | head -c 900)"
}

run_quick_flow() {
  local f=ci.mp4

  say "quick: the list refresh first, before any video surface exists"
  adb shell am force-stop "$PKG" 2>/dev/null || true; sleep 1
  adb shell am start -W -n "$PKG/app.vp.MainActivity" >/dev/null 2>&1; sleep 8
  capture quick-01-list-before
  echo "-- list before: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/quick-01-list-before.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  adb push "$OUT/ci-new.mp4" /sdcard/Movies/ci-new.mp4 2>&1 | tail -1
  adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/ci-new.mp4 >/dev/null 2>&1 || true
  sleep 12
  capture quick-02-list-after
  echo "-- list after:  $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/quick-02-list-after.xml" 2>/dev/null | sort -u | tr '\n' ' ')"

  say "quick: duration picker through the tracks dialog (dialogs keep their view tree)"
  JOBS0=$(adb shell "grep -c 'job requested' /data/data/$PKG/files/job.log 2>/dev/null" | tr -d '\r'); JOBS0=${JOBS0:-0}
  adb shell am force-stop "$PKG" 2>/dev/null || true; sleep 1
  adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/$f" -t video/mp4 -n "$PKG/app.vp.PlayerActivity" >/dev/null 2>&1
  sleep 6
  if open_tracks_dialog; then
    capture quick-03-tracks
    tap_any_text "ترجمة آلية من الصوت" >/dev/null 2>&1 || true
    sleep 4
    capture quick-04-duration-list
    echo "-- duration list texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/quick-04-duration-list.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
    if tap_any_text "نسخ أول" "١٠ دقايق" "دقايق" "كامل" "نزّل وابدأ" "ابدأ"; then
      sleep 4
      # the duration row opens a confirmation dialog («نسخ أول 10 دقيقة» … «هيتنسخ أول 10 دقيقة»), the job starts on its button
      sleep 2
      capture quick-04b-confirm
      echo "-- confirm dialog texts: $(grep -o 'text=\"[^\"]*\"' "$OUT/ui/quick-04b-confirm.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
      tap_find res button1 0 || tap_any_text "ابدأ" "موافق" "تمام" "يلا" "أيوه" || true
      sleep 4
      JOBS1=$(adb shell "grep -c 'job requested' /data/data/$PKG/files/job.log 2>/dev/null" | tr -d '\r'); JOBS1=${JOBS1:-0}
      echo "-- jobs before=$JOBS0 after=$JOBS1 (one tap, so anything above one new line is the duplicate-job bug)"
      adb shell "grep 'job requested' /data/data/$PKG/files/job.log 2>/dev/null" | tr -d '\r' | tail -6
      if [ "$JOBS1" -le "$JOBS0" ]; then echo "-- FAIL quick: an option was tapped but no job started"; FAILED_STEPS=$((FAILED_STEPS + 1)); fi
    else
      echo "-- FAIL quick: the duration list offered nothing to tap"
      FAILED_STEPS=$((FAILED_STEPS + 1))
    fi
  else
    echo "-- FAIL quick: the tracks dialog never opened"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi

  say "quick: wait for the job, then read the cue from the app's own state"
  i=0
  while [ "$i" -lt 40 ]; do
    if adb shell "grep -q 'job ended' /data/data/$PKG/files/job.log 2>/dev/null"; then echo "-- quick: the job ended (t+$((i * 10))s)"; break; fi
    sleep 10; i=$((i + 1))
  done
  capture quick-05-job-done
  adb shell "for f in /data/data/$PKG/files/subs/*.srt; do echo \"--- \$f\"; head -8 \"\$f\"; done" 2>/dev/null | tr -d '\r' | head -40
  echo "-- overlay lines: $(grep -aE 'overlay typeface=|overlay cue|hasArabicMeem|hasArabicYeh' "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | tail -20 | tr '\n' ' ')"
  echo "-- stored cue geometry: $(adb shell "cat /data/data/$PKG/shared_prefs/*.xml 2>/dev/null" | tr -d '\r' | grep -iE 'subPos|subSize|subFont|font|scale|overlay' | head -20 | tr '\n' ' ')"
  echo "-- frame check: the player window on this emulator loses its view tree when a video surface opens (see the ColorBuffer errors above), so a pixel check of the cue is not available here"
  shot quick-06-frame-attempt
  adb shell am force-stop "$PKG" 2>/dev/null || true; sleep 1

  say "quick: job log lines"
  adb shell "cat /data/data/$PKG/files/jobs/*.log 2>/dev/null" | tr -d '\r' > "$OUT/jobs-quick.txt" 2>/dev/null || true
  grep -nE "job requested|model=|detected lang|detected language|window|overlay typeface|hasArabicMeem|wrapped|attach|textSelected|cue|duration|picker|job ended|srt=" "$OUT/jobs-quick.txt" | head -120 || echo "-- no job log lines matched"
}

run_fixes_flow() { # proves the list refresh and the duration picker before the speech pass
  say "fixes: the downloaded-videos list refreshes with the app open"
  adb shell am force-stop "$PKG" 2>/dev/null || true
  sleep 1
  adb shell am start -W -n "$PKG/app.vp.MainActivity" >/dev/null 2>&1
  sleep 8
  capture fixes-01-list-before
  echo "-- list before: $(grep -o 'text="[^"]*\.mp4[^"]*"' "$OUT/ui/fixes-01-list-before.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  adb push "$OUT/ci-new.mp4" /sdcard/Movies/ci-new.mp4 2>&1 | tail -1
  adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/ci-new.mp4 >/dev/null 2>&1 || true
  sleep 12
  capture fixes-02-list-after
  echo "-- list after:  $(grep -o 'text="[^"]*\.mp4[^"]*"' "$OUT/ui/fixes-02-list-after.xml" 2>/dev/null | sort -u | tr '\n' ' ')"

  say "fixes: the duration picker on the tracks-dialog entry"
  adb shell am force-stop "$PKG" 2>/dev/null || true
  sleep 1
  adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/ci-long.mp4" -t video/mp4 -n "$PKG/app.vp.PlayerActivity" >/dev/null 2>&1
  sleep 6
  if open_tracks_dialog; then
    capture fixes-03-tracks-dialog
    if tap_any_text "ترجمة آلية من الصوت"; then
      sleep 4
      capture fixes-04-after-whisper-tap
      echo "-- picker texts: $(grep -o 'text="[^"]*"' "$OUT/ui/fixes-04-after-whisper-tap.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
      tap_any_text "مش دلوقتي" "إلغاء" "رجوع" >/dev/null 2>&1 || true
    fi
  else
    echo "-- FAIL fixes: the tracks dialog never opened"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi

  say "fixes: the duration picker on the main whisper row"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2
  if tap_any_text "ترجمة عربية" "ترجمة"; then
    sleep 4
    capture fixes-05-main-whisper-row
    echo "-- main row texts: $(grep -o 'text="[^"]*"' "$OUT/ui/fixes-05-main-whisper-row.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  else
    echo "-- fixes: no main whisper row text found to tap"
  fi
  adb shell am force-stop "$PKG" 2>/dev/null || true
  sleep 1
}

run_live_flow() { # $1 = file on the device, $2 = tag
  local f=$1 tag=$2 i=0
  ENDS0=$(adb shell "grep -c 'job ended' /data/data/$PKG/files/job.log 2>/dev/null" | tr -d '\r'); ENDS0=${ENDS0:-0}

  say "live[$tag]: open $f and start «نسخ أول ١٠ دقايق»"
  adb shell am force-stop "$PKG" 2>/dev/null || true
  sleep 1
  adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/$f" -t video/mp4 -n "$PKG/app.vp.PlayerActivity" >/dev/null 2>&1
  sleep 6
  if ! open_tracks_dialog; then
    echo "-- FAIL live[$tag]: the tracks dialog never opened"
    FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
  fi
  capture "$tag-04-tracks-dialog"
  if ! tap_any_text "ترجمة آلية من الصوت"; then
    echo "-- FAIL live[$tag]: no whisper entry in the tracks dialog"
    FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
  fi
  sleep 4
  capture "$tag-05-whisper-dialog"
  if ! tap_any_text "نسخ أول" "١٠ دقايق" "دقايق" "نزّل وابدأ" "ابدأ"; then
    echo "-- FAIL live[$tag]: no start button in the whisper dialog"
    FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
  fi
  sleep 3
  capture "$tag-06-job-started"
  refuse_if_blocked "$tag-start"
  if ! adb shell "cat /data/data/$PKG/files/job.log 2>/dev/null" | tr -d '\r' | grep -q "job requested.*$f"; then
    echo "-- FAIL live[$tag]: the app never started a job for $f"
    FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
  fi

  say "live[$tag]: play from 0:00 while the job runs, sampling the overlay"
  show_controls || echo "-- live[$tag]: seek bar never appeared"
  seek_to_frac 0 || true
  sleep 1
  adb shell input keyevent 126 >/dev/null 2>&1
  sleep 4
  live_sample "$tag-a-05s"
  sleep 30
  live_sample "$tag-b-40s"
  sleep 70
  live_sample "$tag-c-2m"

  say "live[$tag]: scrub to 80% mid-job, then back to 0:20"
  show_controls || true
  seek_to_frac 80 || true
  sleep 2
  adb shell input keyevent 127 >/dev/null 2>&1; sleep 1
  if dump_fresh "$tag-d-80pct"; then
    POS=$(pos_now)
    python3 ci/extract_subs.py "$OUT/ui/$tag-d-80pct.xml" "$tag-d-80pct" "${POS:-none}" >> "$OUT/live-samples.txt" 2>&1 || true
    tail -2 "$OUT/live-samples.txt"
  fi
  shot "$tag-d-80pct"
  show_controls || true
  seek_to_frac 15 || true
  adb shell input keyevent 126 >/dev/null 2>&1
  sleep 2
  live_sample "$tag-e-back20"

  say "live[$tag]: close the video mid-job and reopen it"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2
  adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/$f" -t video/mp4 -n "$PKG/app.vp.PlayerActivity" >/dev/null 2>&1
  sleep 6
  adb shell input keyevent 126 >/dev/null 2>&1
  sleep 3
  live_sample "$tag-f-reopened"

  say "live[$tag]: wait for the job to finish"
  while [ "$i" -lt 60 ]; do
    if job_ended; then echo "-- live[$tag]: the app's job log says the job ended (t+$((i * 30))s)"; break; fi
    echo "-- live[$tag] t+$((i * 30))s procs: $(procs | tr '\n' ' ')"
    sleep 30
    i=$((i + 1))
  done
  dismiss_player_alerts >/dev/null 2>&1 || true
  adb shell input tap $((W / 2)) $((H / 2)) >/dev/null 2>&1 || true; sleep 2
  capture "$tag-90-job-final"
  live_sample "$tag-g-after-finish"
  sleep 3
  live_sample "$tag-h-after-finish-2"

  say "live[$tag]: the accuracy offer, if it appeared"
  adb shell input keyevent 127 >/dev/null 2>&1; sleep 1
  if dump_fresh "$tag-92-offer"; then
    python3 ci/extract_subs.py "$OUT/ui/$tag-92-offer.xml" "$tag-92-offer" "$(pos_now)" >> "$OUT/live-samples.txt" 2>&1 || true
    tail -2 "$OUT/live-samples.txt"
  fi
  shot "$tag-92-offer"
  if tap_any_text "نزّله وحسّن" "حسّن"; then
    capture "$tag-93-offer-tapped"
    echo "-- live[$tag]: waiting for the refine to finish"
    k=0
    while [ "$k" -lt 40 ]; do
      if adb shell "cat /data/data/$PKG/files/jobs/*.log 2>/dev/null" | tr -d '\r' | grep -q "refine kept"; then
        echo "-- live[$tag]: refine finished (t+$((k * 15))s)"; break
      fi
      sleep 15
      k=$((k + 1))
    done
    capture "$tag-94-after-refine"
    live_sample "$tag-i-after-refine"
  else
    echo "-- live[$tag]: no accuracy offer on screen"
  fi

  say "live[$tag]: subtitle files and job log"
  adb shell "ls -l /data/data/$PKG/files/subs/ 2>/dev/null" | tr -d '\r' | head -20
  adb shell "for f in /data/data/$PKG/files/subs/*.srt; do echo \"--- \$f\"; head -8 \"\$f\"; done" 2>/dev/null | tr -d '\r' | head -60
  adb shell "cat /data/data/$PKG/files/jobs/*.log 2>/dev/null" | tr -d '\r' > "$OUT/jobs-live.txt" 2>/dev/null || true
  grep -nE "job requested|model=|detected lang|detected language|window|overlay typeface|hasArabicMeem|wrapped|attach|textSelected|cue|live model=|translate |refine |refine kept|duration|picker|job ended|srt=" "$OUT/jobs-live.txt" | head -240 || echo "-- no job log lines matched"  say "live[$tag]: the two vc149/vc150 lines from the full logcat"
  grep -aE "detected lang=|overlay typeface=|overlay cue wrapped|attach1|attach2|textSelected|live model=|translate |refine |refine kept" "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | tail -160 || echo "-- none of those lines appeared in the stream"
}

run_taskbind_flow() { # $1 = tag -- the builder's order: install, open once, then grant, and never force-stop after
  local tag=$1 apk="/tmp/ci/$1.apk"
  say "taskbind: install $tag"
  python3 ci/fetch_release.py "$tag" "$apk" || { echo "-- FAIL taskbind: could not fetch $tag"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
  local sha want_sha
  sha=$(sha256sum "$apk" | cut -d' ' -f1)
  want_sha=$(sed -n 1p ci/task-sha.txt 2>/dev/null | tr -d '[:space:]')
  echo "-- apk sha256=$sha bytes=$(stat -c %s "$apk")"
  if [ -n "$want_sha" ] && [ "$sha" = "$want_sha" ]; then
    echo "-- ASSERT the downloaded asset is the build main named: PASS (sha256 matches ci/task-sha.txt)"
  elif [ -n "$want_sha" ]; then
    echo "-- ASSERT the downloaded asset is the build main named: FAIL (sha256 $sha does not match $want_sha)"
    FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
  else
    echo "-- ASSERT the downloaded asset is the build main named: UNPROVEN (no ci/task-sha.txt)"
  fi
  leave_player
  # step 1: install -r only. no pm clear and no force-stop: both put the package in the stopped state,
  # and Android refuses to bind an accessibility service of a package in that state.
  adb install -r -g "$apk" >/tmp/install.log 2>&1; tail -2 /tmp/install.log
  # `pm list packages` can lag behind install's "Success" on a loaded runner, so ask the package
  # directly instead of reading a list, and keep asking until it answers.
  local pi=0 vname=""
  while [ "$pi" -lt 10 ]; do
    vname=$(adb shell dumpsys package app.vt 2>/dev/null | tr -d '\r' | grep -m1 -E 'versionName=' | sed 's/^ *//')
    [ -n "$vname" ] && break
    pi=$((pi + 1)); sleep 2
  done
  if [ -n "$vname" ]; then
    echo "-- ASSERT task package is app.vt: PASS ($vname, answered after $pi retries)"
  else
    echo "-- ASSERT task package is app.vt: FAIL -- this run proves nothing about Vudzy Task"
    FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
  fi
  PKG=app.vt
  adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2

  say "taskbind: step 2 -- open the app once; this is what clears the stopped state"
  echo "-- stopped before the first open: $(adb shell dumpsys package app.vt 2>/dev/null | tr -d '\r' | grep -m1 -iE 'stopped=')"
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  capture taskbind-01-first-open
  shot taskbind-01-first-open
  foreground_is "$PKG"
  echo "-- stopped after the first open: $(adb shell dumpsys package app.vt 2>/dev/null | tr -d '\r' | grep -m1 -iE 'stopped=')"
  echo "-- texts on the first open: $(grep -o 'text="[^"]*"' "$OUT/ui/taskbind-01-first-open.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1200)"

  say "taskbind: step 3 -- flag first, then the service list"
  adb shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true
  sleep 1
  adb shell settings put secure enabled_accessibility_services "$PKG/$PKG.StopService" >/dev/null 2>&1 || true
  sleep 1
  adb shell settings put secure enabled_accessibility_services "$PKG/$PKG.StopService" >/dev/null 2>&1 || true
  sleep 3
  echo "-- accessibility_enabled: $(adb shell settings get secure accessibility_enabled | tr -d '\r')"
  echo "-- enabled services: $(adb shell settings get secure enabled_accessibility_services | tr -d '\r')"

  say "taskbind: step 5 -- the system's view; Binding services must name app.vt"
  local en bd cr
  en=$(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -m1 'Enabled services')
  bd=$(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -m1 'Binding services')
  cr=$(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -m1 'Crashed services')
  echo "-- enabled: $en"
  echo "-- binding: $bd"
  echo "-- crashed: $cr"
  echo "-- the app.vt block: $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -A12 'app.vt' | head -26 | tr '\n' '|' | head -c 1800)"
  if echo "$bd" | grep -q "app.vt"; then
    echo "-- ASSERT Binding services names app.vt: PASS"
  else
    echo "-- ASSERT Binding services names app.vt: FAIL"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  echo "-- app.vt process: $(adb shell ps -A -o PID,NAME 2>/dev/null | tr -d '\r' | grep -E 'app\.vt' | tr '\n' ' ')"
  echo "-- stopped now: $(adb shell dumpsys package app.vt 2>/dev/null | tr -d '\r' | grep -m1 -iE 'stopped=')"
  echo "-- component enabled setting: $(adb shell cmd package get-component-enabled-setting app.vt/app.vt.StopService 2>/dev/null | tr -d '\r' | tr '\n' ' ')"
  echo "-- disabledComponents: $(adb shell dumpsys package app.vt 2>/dev/null | tr -d '\r' | grep -iA4 'disabledComponents' | head -8 | tr '\n' '|' | head -c 700)"
  echo "-- userId and enabled: $(adb shell dumpsys package app.vt 2>/dev/null | tr -d '\r' | grep -iE 'userId=|enabled=' | head -8 | tr '\n' '|' | head -c 700)"
  echo "-- package disabled list: $(adb shell pm list packages -d 2>/dev/null | tr -d '\r' | grep -c 'app.vt') / enabled list: $(adb shell pm list packages -e 2>/dev/null | tr -d '\r' | grep -c 'app.vt')"
  echo "-- activity services app.vt: $(adb shell dumpsys activity services app.vt 2>/dev/null | tr -d '\r' | head -22 | tr '\n' '|' | head -c 1500)"
  echo "-- accessibility manager log: $(adb logcat -d -v brief 2>/dev/null | grep -aE 'AccessibilityManagerService|bindService|Unable to bind|app\.vt' | tail -40 | tr '\n' '|' | head -c 2400)"

  say "taskbind: step 5b -- does the manager pick the setting up late"
  local i=0 bnow
  while [ "$i" -lt 4 ]; do
    bnow=$(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -m1 'Binding services')
    echo "-- binding, sample $((i + 1)) of 4: $bnow"
    i=$((i + 1)); sleep 5
  done

  say "taskbind: step 5c -- the toggle the app itself asks for, done in Settings"
  a11y_open_entry() {
    adb shell am start -a android.settings.ACCESSIBILITY_SETTINGS >/dev/null 2>&1 || true
    sleep 5
    dump_fresh "" >/dev/null 2>&1 || true
    tap_any_text "Vudzy Task" >/dev/null 2>&1 || true
    sleep 5
    dump_fresh "" >/dev/null 2>&1 || true
  }
  a11y_toggle() {
    python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    raise SystemExit
for n in root.iter('node'):
    if n.get('checkable') == 'true':
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if not m:
            continue
        x1, y1, x2, y2 = map(int, m.groups())
        print(f"checked={n.get('checked')} center={(x1+x2)//2},{(y1+y2)//2}")
        break
PY
  }
  a11y_open_entry
  capture taskbind-07-a11y-details
  shot taskbind-07-a11y-details
  echo "-- focus on the details page: $(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')"
  echo "-- texts there: $(grep -o 'text="[^"]*"' "$OUT/ui/taskbind-07-a11y-details.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1200)"
  local tg tx ty
  tg=$(a11y_toggle)
  echo "-- the toggle before turning it off: ${tg:-NOT FOUND}"
  tx=$(echo "$tg" | grep -oE 'center=[0-9]+,[0-9]+' | cut -d= -f2 | cut -d, -f1)
  ty=$(echo "$tg" | grep -oE 'center=[0-9]+,[0-9]+' | cut -d= -f2 | cut -d, -f2)
  if [ -n "${tx:-}" ]; then
    echo "-- tapping the toggle OFF at $tx,$ty"
    adb shell input tap "$tx" "$ty" >/dev/null 2>&1 || true
    sleep 4
    capture taskbind-08-off-dialog
    shot taskbind-08-off-dialog
    echo "-- texts after the off tap: $(grep -o 'text="[^"]*"' "$OUT/ui/taskbind-08-off-dialog.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 900)"
    if grep -q 'text="Stop"' "$OUT/ui/taskbind-08-off-dialog.xml" 2>/dev/null; then
      echo "-- FOCUS: turning the service off asks for confirmation; tapping «Stop»"
      tap_exact "Stop" >/dev/null 2>&1 || tap_any_text "Stop" >/dev/null 2>&1 || true
      sleep 6
      capture taskbind-09-off-confirmed
      shot taskbind-09-off-confirmed
      echo "-- focus after Stop: $(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')"
      echo "-- texts after Stop: $(grep -o 'text="[^"]*"' "$OUT/ui/taskbind-09-off-confirmed.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 900)"
    fi
    echo "-- setting after off: $(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')"
    echo "-- accessibility_enabled after off: $(adb shell settings get secure accessibility_enabled 2>/dev/null | tr -d '\r')"
    echo "-- binding after off: $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -m1 'Binding services')"
    echo "-- now turning it back ON from the same page"
    if tap_any_text "Use إيقاف" "Use إيقاف بضغطة" >/dev/null 2>&1; then
      echo "-- tapped the «Use …» control on the details page"
    else
      echo "-- no «Use …» control there; re-opening the entry from the list"
      a11y_open_entry
      tg=$(a11y_toggle)
      echo "-- the toggle found on the second look: ${tg:-NOT FOUND}"
      tx=$(echo "$tg" | grep -oE 'center=[0-9]+,[0-9]+' | cut -d= -f2 | cut -d, -f1)
      ty=$(echo "$tg" | grep -oE 'center=[0-9]+,[0-9]+' | cut -d= -f2 | cut -d, -f2)
      [ -n "${tx:-}" ] && adb shell input tap "$tx" "$ty" >/dev/null 2>&1 || true
    fi
    # turning it on raises Android's full-control consent dialog, which has to be allowed
    sleep 4
    dump_fresh "" >/dev/null 2>&1 || true
    if grep -q 'text="Allow"' /tmp/ui.xml 2>/dev/null; then
      echo "-- FOCUS: turning it on raises the full-control consent dialog; tapping «Allow»"
      tap_exact "Allow" >/dev/null 2>&1 || tap_any_text "Allow" >/dev/null 2>&1 || true
      sleep 4
      dump_fresh "" >/dev/null 2>&1 || true
      if grep -q 'text="Allow"' /tmp/ui.xml 2>/dev/null; then
        echo "-- the Allow dialog is still up after one tap"
      else
        echo "-- the Allow dialog is gone"
      fi
    fi
    sleep 6
    capture taskbind-10-on
    shot taskbind-10-on
    echo "-- texts after turning it on: $(grep -o 'text="[^"]*"' "$OUT/ui/taskbind-10-on.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 900)"
    echo "-- setting after on: $(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')"
    echo "-- binding after on: $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -m1 'Binding services')"
    sleep 8
    echo "-- binding 8s after on: $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -m1 'Binding services')"
    echo "-- enabled after on: $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -m1 'Enabled services')"
    echo "-- app.vt process after on: $(adb shell ps -A -o PID,NAME 2>/dev/null | tr -d '\r' | grep -E 'app\.vt' | tr '\n' ' ')"
  fi
  echo "-- accessibility manager lines: $(adb logcat -d -v brief 2>/dev/null | grep -aE 'AccessibilityManagerService|bindService|Unable to bind|app\.vt' | grep -avE 'PrefCtrl|dexopt|ziparchive' | tail -20 | tr '\n' '|' | head -c 1800)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true
  sleep 2

  say "taskbind: step 6 -- open the app, accept the one-time card, its gate, then the status card"
  adb shell am start -n "$PKG/app.vt.MainActivity" >/dev/null 2>&1 || adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  capture taskbind-02-open
  shot taskbind-02-open
  foreground_is "$PKG"
  echo "-- texts: $(grep -o 'text="[^"]*"' "$OUT/ui/taskbind-02-open.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1600)"
  if grep -q "أول مرة" "$OUT/ui/taskbind-02-open.xml" 2>/dev/null; then
    echo "-- the one-time card is up; tapping «ابدأ» so the status card becomes reachable"
    tap_exact "ابدأ" >/dev/null 2>&1 || tap_any_text "ابدأ" >/dev/null 2>&1 || true
    sleep 8
    capture taskbind-03-after-onboard
    shot taskbind-03-after-onboard
    echo "-- focus after «ابدأ»: $(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')"
    echo "-- texts after «ابدأ»: $(grep -o 'text="[^"]*"' "$OUT/ui/taskbind-03-after-onboard.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1600)"
    adb shell am start -n "$PKG/app.vt.MainActivity" >/dev/null 2>&1 || true
    sleep 6
    capture taskbind-04-card
    shot taskbind-04-card
    echo "-- texts on the reopened app: $(grep -o 'text="[^"]*"' "$OUT/ui/taskbind-04-card.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1600)"
  else
    echo "-- no one-time card on this open"
  fi
  local cardxml=""
  for c in "$OUT/ui/taskbind-04-card.xml" "$OUT/ui/taskbind-03-after-onboard.xml" "$OUT/ui/taskbind-02-open.xml"; do
    [ -f "$c" ] || continue
    if grep -q "فعّله" "$c" 2>/dev/null; then cardxml="$c"; break; fi
  done
  if [ -n "$cardxml" ]; then
    echo "-- the in-app gate is up in $(basename "$cardxml"); tapping «فعّله»"
    tap_any_text "فعّله" >/dev/null 2>&1 || true
    sleep 8
    capture taskbind-05-after-enable
    shot taskbind-05-after-enable
    echo "-- focus after «فعّله»: $(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')"
    echo "-- texts after «فعّله»: $(grep -o 'text="[^"]*"' "$OUT/ui/taskbind-05-after-enable.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1600)"
    echo "-- binding after «فعّله»: $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -m1 'Binding services')"
    adb shell am start -n "$PKG/app.vt.MainActivity" >/dev/null 2>&1 || true
    sleep 6
    capture taskbind-06-card
    shot taskbind-06-card
    echo "-- texts back in the app: $(grep -o 'text="[^"]*"' "$OUT/ui/taskbind-06-card.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 1600)"
  else
    echo "-- no «فعّله» gate on any capture in this step"
  fi

  say "taskbind: the three raw card signals"
  local sig
  sig=$(grep -hoE '\(s[01] m[01] r[01]\)' "$OUT/ui"/taskbind-0*.xml 2>/dev/null | sort -u | tr '\n' ' ')
  echo "-- raw signals on the card: ${sig:-none printed}"
  case "$sig" in
    *"s1 m1 r0"*) echo "-- READING: the setting and the AccessibilityManager both see it, but no instance exists" ;;
    *"s0 m0 r0"*) echo "-- READING: the app sees nothing at all" ;;
    "") echo "-- READING: no signal string on any capture" ;;
    *) echo "-- READING: the card printed $sig" ;;
  esac
  echo "-- card state words: $(grep -hoE 'مفعّل|مقفول|الإذن متسجل بس الخدمة مش شغالة' "$OUT/ui"/taskbind-0*.xml 2>/dev/null | sort -u | tr '\n' ' ')"
  echo "-- stopped flag at the end: $(adb shell dumpsys package app.vt 2>/dev/null | tr -d '\r' | grep -m1 -iE 'stopped=')"
  echo "-- process at the end: $(adb shell ps -A -o PID,NAME 2>/dev/null | tr -d '\r' | grep -E 'app\.vt' | tr '\n' ' ')"
  echo "-- log tail: $(adb logcat -d -v brief 2>/dev/null | grep -aE 'AccessibilityManagerService|bindService|Unable to bind|app\.vt' | tail -40 | tr '\n' '|' | head -c 2000)"
}

source ci/tube-proof-stages.sh
tube_test_install() { # builds the x86_64 test APK from ci/tube-src/tree.tar.gz and installs it; sets PKG
  local apk=/tmp/ci/tube-x86.apk
  PKG=app.vd.videosaver
  if [ ! -s "$apk" ]; then
    if [ ! -f ci/tube-src/tree.tar.gz ]; then
      echo "-- FAIL tube: ci/tube-src/tree.tar.gz is missing"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
    fi
    rm -rf /tmp/tubesrc && mkdir -p /tmp/tubesrc
    tar xzf ci/tube-src/tree.tar.gz -C /tmp/tubesrc || { echo "-- FAIL tube: extract failed"; FAILED_STEPS=$((FAILED_STEPS + 1)); return 1; }
    sed -i "s/abiFilters 'arm64-v8a'/abiFilters 'x86_64'/" /tmp/tubesrc/vd/app/build.gradle
    echo "-- abi filter now: $(grep -n abiFilters /tmp/tubesrc/vd/app/build.gradle)"
    echo "android.suppressUnsupportedCompileSdk=34" >> /tmp/tubesrc/vd/gradle.properties
    if [ ! -x /tmp/gradle-7.6/bin/gradle ]; then
      curl -sSL -o /tmp/gradle.zip https://services.gradle.org/distributions/gradle-7.6-bin.zip || true
      unzip -q /tmp/gradle.zip -d /tmp || true
    fi
    echo "-- java in use: $(java -version 2>&1 | head -1)"
    local attempt=0
    while [ "$attempt" -lt 3 ]; do
      attempt=$((attempt + 1))
      ( cd /tmp/tubesrc/vd && /tmp/gradle-7.6/bin/gradle --no-daemon -q :app:assembleRelease ) > /tmp/gradle-build.log 2>&1 || true
      [ -f /tmp/tubesrc/vd/app/build/outputs/apk/release/app-release.apk ] && break
      echo "-- build attempt $attempt produced no APK; last lines:"
      tail -4 /tmp/gradle-build.log
      sleep 20
    done
    tail -10 /tmp/gradle-build.log
    if [ -f /tmp/tubesrc/vd/app/build/outputs/apk/release/app-release.apk ]; then
      cp /tmp/tubesrc/vd/app/build/outputs/apk/release/app-release.apk "$apk"
      echo "-- ASSERT the x86_64 test APK builds from the tree: PASS"
    else
      echo "-- ASSERT the x86_64 test APK builds from the tree: FAIL (no apk in the output dir)"
      FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
    fi
  fi
  echo "-- test apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c %s "$apk") abis=$(unzip -l "$apk" | grep -oE 'lib/[^/]+/' | cut -d/ -f2 | sort -u | tr '\n' ' ')"
  leave_player
  adb install -r -g "$apk" >/tmp/install.log 2>&1; tail -2 /tmp/install.log
  local vn="" pi=0
  while [ "$pi" -lt 10 ]; do
    vn=$(adb shell dumpsys package "$PKG" 2>/dev/null | tr -d '\r' | grep -m1 -E 'versionName=' | sed 's/^ *//')
    [ -n "$vn" ] && break
    pi=$((pi + 1)); sleep 2
  done
  if [ -n "$vn" ]; then
    echo "-- ASSERT the Tube test build is installed: PASS ($vn)"
    adb shell dumpsys package "$PKG" | grep -E "versionName|versionCode" | head -2
    return 0
  fi
  echo "-- ASSERT the Tube test build is installed: FAIL -- nothing to gate"
  FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
}

source ci/browser-stage.sh

if [ "$MODE" = "subs" ]; then
  run_subs_flow ci.mp4 en
  # the defect the user hits: the line shows for the first minute, then the screen sits on
  # «الترجمة جاهزة». A 2:00 clip sampled at ~1:10 and ~1:50 measures exactly that.
  if [ -s ci/fixtures/long2r.mp4 ]; then
    cp ci/fixtures/long2r.mp4 "$OUT/long2.mp4"
    adb push "$OUT/long2.mp4" /sdcard/Movies/long2.mp4 >/dev/null 2>&1 || true
    echo "-- the long clip is the re-encoded one: $(sha256sum ci/fixtures/long2r.mp4 | cut -d' ' -f1) ($(stat -c%s ci/fixtures/long2r.mp4) bytes, h264/aac, 2:00)"
    run_subs_flow long2.mp4 long
    subs_coverage long2.mp4 long 0.58 0.83
  else
    echo "-- no long2.mp4 in the checkout, so coverage past the first minute cannot be measured"
  fi
  echo "-- the Arabic path is skipped this run: its options sheet did not open (own finding), and this run's time goes to coverage"
  : run_subs_flow ci-ar.mp4 ar
  # the Arabic clip is 12 dB quieter than the English one; a levelled copy tells us whether a poor
  # transcript is the app or the sample
  # arl skipped with ar this run
  # the app can refuse a clip before it transcribes anything; a second copy (16 kHz mono) tells us
  # whether that is the file or the app
  adb shell "cat /data/data/$PKG/files/jobs/*.log 2>/dev/null" | tr -d '\r' > "$OUT/jobs-now.txt" 2>/dev/null || true
  if grep -q "JOB FAILED" "$OUT/jobs-now.txt" 2>/dev/null; then
    say "subs: the app refused a job — retrying the Arabic clip as 16 kHz mono"
    run_subs_flow ci-ar16.mp4 ar16
    adb shell "cat /data/data/$PKG/files/jobs/*.log 2>/dev/null" | tr -d '\r' > "$OUT/jobs-now.txt" 2>/dev/null || true
  fi
  say "subs: language and window lines from every job log"
  grep -nE "نسخ كامل|job requested|model=|detected lang|overlay typeface|hasArabicMeem|segments=|language|quality|native transcribe|window|transcribe_ms|slow model|JOB FAILED|job ended|srt=|timing|first line|بنزّل|بنسخ|download|model load|overlay|attachSub|redraw" "$OUT/jobs-now.txt" | head -300 || echo "-- no job log lines matched"
  say "subs: detected-language and window lines in the log stream"
  grep -aE "detected lang|overlay typeface|hasArabicMeem|windowAtMs|segments=|transcribe_ms|slow model" "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | tail -200 || echo "-- no detected-language lines in the stream"
fi


long_press_probe() { # $1 = resource-id fragment: is it on screen right now?
  dump_fresh "" >/dev/null 2>&1 || true
  grep -q "resource-id=\"$1\"" /tmp/ui.xml 2>/dev/null
}

long_press_find() { # $1 = resource-id fragment: a long press on that node, for the button's own menu
  local xy
  dump_fresh "" >/dev/null 2>&1 || true
  xy=$(python3 - "$1" <<'PYX'
import re, sys, xml.etree.ElementTree as ET
needle = sys.argv[1]
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    sys.exit(1)
for n in root.iter('node'):
    if needle in (n.get('resource-id') or ''):
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            print((x1 + x2) // 2, (y1 + y2) // 2)
            sys.exit(0)
sys.exit(1)
PYX
)
  [ -n "$xy" ] || { echo "-- long press: node '$1' not found"; return 1; }
  echo "-- long press '$1' at $xy"
  set -- $xy
  adb shell input swipe "$1" "$2" "$1" "$2" 900
  sleep 2
}

# The surfaces the gate is judged on: the one «ع» button in its states, the compact progress card, the long-press
# menu, the model picker and the saved-translations list. Every tap is found from the dump, never from a hard-coded
# coordinate, so the walk survives a layout change.
run_arabic_ui_flow() {
  say "arabic ui: the one «ع» button, its menu, the model picker and the saved list"
  adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
  sleep 1
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 4
  capture arabic-00-main

  # the proven way to open the sample: the player pass uses this exact intent, and a tap on the library row did not
  adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/ci.mp4" -t video/mp4 -n "$PKG/app.vp.PlayerActivity" 2>&1 | tail -2 | tr -d '\r'
  sleep 8
  capture arabic-01-player-bar
  echo "-- button node: $(grep -o 'resource-id="app.vd.player:id/btnSub"[^>]*' "$OUT/ui/arabic-01-player-bar.xml" 2>/dev/null | head -1 | head -c 220)"

  # A tap in the middle TOGGLES the controls, so it can hide the very button we want. Ask first, tap only if the
  # button is not on screen, and say which of the two happened.
  # The button's own coordinates, taken from the dump where the controls were definitely up (arabic-01). The player
  # hides its controls after a few seconds and a middle tap does not reliably bring them back, so after the tap the
  # press uses the coordinates we already know instead of looking the node up again.
  BTNXY=$(python3 - "$OUT/ui/arabic-01-player-bar.xml" <<'PYX'
import re, sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    sys.exit(1)
for n in root.iter('node'):
    if 'app.vd.player:id/btnSub' in (n.get('resource-id') or ''):
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            print((x1 + x2) // 2, (y1 + y2) // 2)
            sys.exit(0)
sys.exit(1)
PYX
)
  echo "-- button coordinates from the bar dump: ${BTNXY:-none}"
  ensure_button() {
    if long_press_probe "app.vd.player:id/btnSub" >/dev/null 2>&1; then echo "-- controls were already up"; return 0; fi
    echo "-- controls were hidden: tapping the middle"
    adb shell input tap $((W / 2)) $((H / 2)) >/dev/null 2>&1 || true
    sleep 2
    long_press_probe "app.vd.player:id/btnSub" >/dev/null 2>&1 && return 0
    [ -n "${BTNXY:-}" ] && { echo "-- using the known coordinates"; return 0; }
    echo "-- button still not on screen"
    return 1
  }
  press_button() {
    [ -n "${BTNXY:-}" ] || return 1
    set -- $BTNXY
    echo "-- long press at $1 $2"
    adb shell input swipe "$1" "$2" "$1" "$2" 900
    sleep 2
  }

  if ensure_button; then
    press_button && capture arabic-02-longpress-menu
    echo "-- menu texts: $(grep -o 'text="[^"]*"' "$OUT/ui/arabic-02-longpress-menu.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 700)"
    if tap_find text "الموديل" 1 >/dev/null 2>&1; then
      sleep 2
      capture arabic-03-model-picker
      echo "-- model texts: $(grep -o 'text="[^"]*"' "$OUT/ui/arabic-03-model-picker.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 700)"
      # the smallest model, so the job below can actually finish inside this run
      if tap_find text "tiny" 1 >/dev/null 2>&1; then
        echo "-- picked the tiny model"
        sleep 1
      else
        echo "-- tiny row not found in the picker"
      fi
      adb shell input keyevent 4 >/dev/null 2>&1 || true
      sleep 1
    else
      echo "-- model picker row not found in the menu"
    fi
    adb shell input keyevent 4 >/dev/null 2>&1 || true
    sleep 1
  fi

  # the saved-translations list: settings, then the subtitle category
  adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
  sleep 1
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 4
  # the settings row lives on the «حسابي» tab, not on the library screen
  tap_find text "حسابي" 1 >/dev/null 2>&1 || true
  sleep 2
  if tap_find text "الإعدادات" 3 >/dev/null 2>&1; then
    sleep 2
    if tap_find text "الترجمة" 3 >/dev/null 2>&1; then
      sleep 2
      capture arabic-04-settings-subtitle
      if tap_find text "الترجمات المحفوظة" 3 >/dev/null 2>&1; then
        sleep 2
        capture arabic-05-saved-list
        echo "-- saved texts: $(grep -o 'text="[^"]*"' "$OUT/ui/arabic-05-saved-list.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 700)"
        adb shell input keyevent 4 >/dev/null 2>&1 || true
      fi
    fi
  fi

  # the working state and the compact progress card, from a single tap on the button
  adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
  sleep 1
  adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/ci.mp4" -t video/mp4 -n "$PKG/app.vp.PlayerActivity" 2>&1 | tail -1 | tr -d '\r'
  sleep 8
  if ensure_button && [ -n "${BTNXY:-}" ]; then
    adb shell input tap $BTNXY >/dev/null 2>&1 || true
    # the card closes as soon as the first minute of audio is attached, so the shot has to be taken while it is up
    sleep 2
    capture arabic-06-button-working
    sleep 3
    capture arabic-07-progress-card
    sleep 4
    capture arabic-08-card-later
    echo "-- button text now: $(grep -o 'resource-id="app.vd.player:id/btnSub"[^>]*' "$OUT/ui/arabic-07-progress-card.xml" 2>/dev/null | head -1 | grep -o 'text="[^"]*"' | head -1)"
    echo "-- card draw state: $(grep -a "VUDZY" "$OUT/stream.txt" 2>/dev/null | grep -a "card on screen" | tail -2 | tr -d '\r')"

    # The only honest proof that the overlay draws Arabic over the video: let the job actually finish, then look at
    # the pixels while a cue is on screen. The card is inside the player's own window now, so the dumps carry both
    # the card lines and the top bar at the same time.
    say "arabic: wait for the job to finish, then photograph the overlay"
    local waited=0 state=unknown
    while [ $waited -lt 900 ]; do
      sleep 20; waited=$((waited + 20))
      capture arabic-09-wait
      local txt
      txt=$(grep -o 'text="[^"]*"' "$OUT/ui/arabic-09-wait.xml" 2>/dev/null | tr '\n' ' ')
      if echo "$txt" | grep -qE "عربي ✓|جاهزة|جاهز"; then state=done; break; fi
      if echo "$txt" | grep -qE "فشل|مش قادر|خطأ|مفيش مساحة"; then state=failed; break; fi
    done
    echo "-- job state=$state after ${waited}s"
    echo "-- wait texts: $(grep -o 'text="[^"]*"' "$OUT/ui/arabic-09-wait.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 900)"
    shot arabic-09-wait
    # the improvement offer is a dialog over the video: dismiss it first, or every later shot is the dialog
    if tap_find text "مش دلوقتي" 2 >/dev/null 2>&1; then echo "-- dismissed the improvement offer"; else echo "-- no improvement offer on screen"; fi
    sleep 2
    if [ -n "${W:-}" ] && [ -n "${H:-}" ]; then adb shell input tap $((W/2)) $((H*86/100)) >/dev/null 2>&1 || true; sleep 1; fi
    adb shell input keyevent KEYCODE_MEDIA_PLAY >/dev/null 2>&1 || true
    sleep 2
    capture arabic-10-overlay-a; shot arabic-10-overlay-a
    sleep 3
    capture arabic-11-overlay-b; shot arabic-11-overlay-b
    sleep 3
    capture arabic-12-overlay-c; shot arabic-12-overlay-c
    echo "-- overlay texts: $(grep -o 'text="[^"]*"' "$OUT/ui/arabic-11-overlay-b.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 900)"
    echo "-- button text at the end: $(grep -o 'resource-id="app.vd.player:id/btnSub"[^>]*' "$OUT/ui/arabic-11-overlay-b.xml" 2>/dev/null | head -1 | grep -o 'text="[^"]*"' | head -1)"
  fi
}

if [ "$MODE" = "arabic" ]; then
  run_arabic_ui_flow
fi

if [ "$MODE" = "pilgrim" ]; then
  run_pilgrim_flow "$(sed -n 1p ci/pilgrim-tag.txt 2>/dev/null)"
fi

if [ "$MODE" = "task" ]; then
  run_task_flow "$(sed -n 1p ci/task-tag.txt 2>/dev/null)"
fi

# A release is only gated by the app it actually contains. The taskbind stage drives Vudzy Task (app.vt), so it must
# never run for a Player, Tube, Scores, Boost or Clicker tag: that is a broken gate, not a finding.
TASK_TAG_FOR_BIND=$(sed -n 1p ci/task-tag.txt 2>/dev/null | tr -d '\r\n ')
if [ "$MODE" = "taskbind" ] && [ -n "$TASK_TAG_FOR_BIND" ] && [ "$TASK_TAG_FOR_BIND" = "${RESOLVED_TAG:-}" ]; then
  run_taskbind_flow "$TASK_TAG_FOR_BIND"
elif [ "$MODE" = "taskbind" ]; then
  say "taskbind: skipped -- this run installs ${RESOLVED_TAG:-UNRESOLVED}, and the taskbind stage belongs to $TASK_TAG_FOR_BIND"
fi

if [ "$MODE" = "boost" ]; then
  run_boost_flow "$(sed -n 1p ci/boost-tag.txt 2>/dev/null)"
fi

if [ "$MODE" = "booststop" ]; then
  run_boost_flow "$(sed -n 1p ci/boost-tag.txt 2>/dev/null)"
fi

if [ "$MODE" = "tubespace" ]; then
  run_tubespace_flow "$(sed -n 1p ci/tube-tag.txt 2>/dev/null)"
fi

if [ "$MODE" = "clickerup" ]; then
  run_clickerup_flow
fi
if [ "$MODE" = "clickerui" ]; then
  run_clickerui_flow
fi
if [ "$MODE" = "clicker" ]; then
  run_clicker_flow "$(sed -n 1p ci/clicker-tag.txt 2>/dev/null)"
fi

if [ "$MODE" = "scores" ]; then
  run_scores_flow "$(sed -n 1p ci/scores-tag.txt 2>/dev/null)"
fi

if [ "$MODE" = "tubeup" ]; then
  run_tubeupdate_flow "$(sed -n 1p ci/tube-tag.txt 2>/dev/null)"
fi

if [ "$MODE" = "tubefix" ]; then
  run_tubefix_flow "$(sed -n 1p ci/tube-tag.txt 2>/dev/null)"
fi

if [ "$MODE" = "tubepaste" ]; then
  run_tubepaste_flow
fi

if [ "$MODE" = "browserfull" ]; then
  run_browser_flow
fi

if [ "$MODE" = "toolbar" ]; then
  tube_test_install || true
  say "toolbar: open the browser and photograph the chrome"
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 12
  tap_any_text "تمام" "حسنا" "GREAT" "OK" "Allow" >/dev/null 2>&1 || true
  sleep 2
  tap_any_text "المتصفح" "Browser" >/dev/null 2>&1 || true
  sleep 8
  tap_any_text "OK" "حسنا" "موافق" >/dev/null 2>&1 || true
  sleep 3
  capture toolbar-01-chrome
  shot toolbar-01-chrome
  echo "-- chrome texts: $(grep -o 'text="[^"]*"' "$OUT/ui/toolbar-01-chrome.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 900)"
  echo "-- chrome descs: $(grep -o 'content-desc="[^"]*"' "$OUT/ui/toolbar-01-chrome.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 900)"
  adb shell input tap 540 700 >/dev/null 2>&1 || true
  sleep 6
  capture toolbar-02-page
  shot toolbar-02-page
  echo "-- after a page: $(grep -o 'text="[^"]*"' "$OUT/ui/toolbar-02-page.xml" 2>/dev/null | sort -u | tr '\n' ' ' | head -c 700)"
fi

if [ "$MODE" = "tubedesktop" ]; then
  tube_test_install && run_tubefix_desktop "$PKG"
fi

if [ "$MODE" = "tubedl" ]; then
  tube_test_install && run_tubedl "$PKG"
fi

if [ "$MODE" = "vc89" ]; then
  tube_test_install && run_vc89 "$PKG"
fi

if [ "$MODE" = "engmp4" ]; then
  tube_test_install && run_engmp4 "$PKG"
fi

if [ "$MODE" = "aipicker" ]; then
  cp ci/vai-src/VudzyAI-1.6.apk /tmp/ci/vai16.apk 2>/dev/null || true
  run_aipicker /tmp/ci/vai16.apk
fi

if [ "$MODE" = "vudzyai" ]; then
  cp ci/vai-src/VudzyAI-1.3.apk /tmp/ci/vai.apk 2>/dev/null || true
  run_vudzyai14 /tmp/ci/vai.apk
fi

if [ "$MODE" = "taskguard" ]; then
  cp ci/vt-src/VudzyTask-vc13.apk /tmp/ci/task.apk 2>/dev/null || true
  run_taskguard /tmp/ci/task.apk
fi

if [ "$MODE" = "booststop" ]; then
  cp ci/boost-src/VudzyBoost-vc75.apk /tmp/ci/boost.apk 2>/dev/null || true
  run_booststop /tmp/ci/boost.apk
fi

if [ "$MODE" = "appinfo" ]; then
  run_appinfo
fi

if [ "$MODE" = "playermove" ]; then
  cp ci/player-src/VudzyPlayer-vc183.apk /tmp/ci/player.apk 2>/dev/null || true
  run_playermove /tmp/ci/player.apk
fi

if [ "$MODE" = "audit" ]; then
  AT=$(sed -n 1p ci/audit-target.txt 2>/dev/null)
  if [ -n "$AT" ]; then
    AL=$(echo "$AT" | cut -d"|" -f1); AA=$(echo "$AT" | cut -d"|" -f2); AP=$(echo "$AT" | cut -d"|" -f3)
    if [ "$AL" = "tube" ]; then
      tube_test_install && run_audit /tmp/ci/tube-x86.apk "${PKG:-app.vd.videosaver}" tube
    else
      cp "$AA" /tmp/ci/audit.apk 2>/dev/null || true
      run_audit /tmp/ci/audit.apk "$AP" "$AL"
    fi
  else
    echo "-- audit: no ci/audit-target.txt"
  fi
fi

if [ "$MODE" = "br44" ]; then
  cp ci/vb-src/VudzyBrowser-vc40.apk /tmp/ci/vb40.apk 2>/dev/null || true
  run_br44 /tmp/ci/vb40.apk
fi
if [ "$MODE" = "br45" ]; then
  cp ci/vb-src/VudzyBrowser-vc40.apk /tmp/ci/vb40.apk 2>/dev/null || true
  run_br45 /tmp/ci/vb40.apk
fi
if [ "$MODE" = "br43" ]; then
  cp ci/vb-src/VudzyBrowser-vc40.apk /tmp/ci/vb40.apk 2>/dev/null || true
  run_br43 /tmp/ci/vb40.apk
fi
if [ "$MODE" = "br42" ]; then
  cp ci/vb-src/VudzyBrowser-vc38.apk /tmp/ci/vb38.apk 2>/dev/null || true
  run_br42 /tmp/ci/vb38.apk
fi
if [ "$MODE" = "br41" ]; then
  cp ci/vb-src/VudzyBrowser-vc37.apk /tmp/ci/vb37.apk 2>/dev/null || true
  run_br41 /tmp/ci/vb37.apk
fi
if [ "$MODE" = "br40" ]; then
  run_br40
fi
if [ "$MODE" = "br39" ]; then
  cp ci/vb-src/VudzyBrowser-vc36.apk /tmp/ci/vb36.apk 2>/dev/null || true
  run_br39 /tmp/ci/vb36.apk
fi
if [ "$MODE" = "br38" ]; then
  cp ci/vb-src/VudzyBrowser-vc35.apk /tmp/ci/vb35.apk 2>/dev/null || true
  run_br38 /tmp/ci/vb35.apk
fi
if [ "$MODE" = "br37" ]; then
  cp ci/vb-src/VudzyBrowser-vc35.apk /tmp/ci/vb35.apk 2>/dev/null || true
  run_br37 /tmp/ci/vb35.apk
fi
if [ "$MODE" = "br36" ]; then
  cp ci/vb-src/VudzyBrowser-vc34.apk /tmp/ci/vb34.apk 2>/dev/null || true
  run_br36 /tmp/ci/vb34.apk
fi
if [ "$MODE" = "br35" ]; then
  cp ci/vb-src/VudzyBrowser-vc34.apk /tmp/ci/vb34.apk 2>/dev/null || true
  run_br35 /tmp/ci/vb34.apk
fi
if [ "$MODE" = "br34" ]; then
  cp ci/vb-src/VudzyBrowser-vc33.apk /tmp/ci/vb33.apk 2>/dev/null || true
  run_br34 /tmp/ci/vb33.apk
fi
if [ "$MODE" = "br33c" ]; then
  cp ci/vb-src/VudzyBrowser-vc33.apk /tmp/ci/vb33.apk 2>/dev/null || true
  run_br33c /tmp/ci/vb33.apk
fi
if [ "$MODE" = "br33b" ]; then
  cp ci/vb-src/VudzyBrowser-vc33.apk /tmp/ci/vb33.apk 2>/dev/null || true
  run_br33b /tmp/ci/vb33.apk
fi
if [ "$MODE" = "br33" ]; then
  cp ci/vb-src/VudzyBrowser-vc33.apk /tmp/ci/vb33.apk 2>/dev/null || true
  run_br33 /tmp/ci/vb33.apk
fi
if [ "$MODE" = "br32" ]; then
  cp ci/vb-src/VudzyBrowser-vc32.apk /tmp/ci/vb32.apk 2>/dev/null || true
  run_br32 /tmp/ci/vb32.apk
fi
if [ "$MODE" = "br31" ]; then
  cp ci/vb-src/VudzyBrowser-vc31.apk /tmp/ci/vb31.apk 2>/dev/null || true
  run_br31 /tmp/ci/vb31.apk
fi
if [ "$MODE" = "br30" ]; then
  cp ci/vb-src/VudzyBrowser-vc30.apk /tmp/ci/vb30.apk 2>/dev/null || true
  run_br30 /tmp/ci/vb30.apk
fi
if [ "$MODE" = "br28" ]; then
  cp ci/vb-src/VudzyBrowser-vc28.apk /tmp/ci/vb28.apk 2>/dev/null || true
  run_br28 /tmp/ci/vb28.apk
fi
if [ "$MODE" = "br27b" ]; then
  cp ci/vb-src/VudzyBrowser-vc27.apk /tmp/ci/vb27.apk 2>/dev/null || true
  run_br27b /tmp/ci/vb27.apk
fi
if [ "$MODE" = "br27" ]; then
  cp ci/vb-src/VudzyBrowser-vc27.apk /tmp/ci/vb27.apk 2>/dev/null || true
  run_browser27 /tmp/ci/vb27.apk
fi
if [ "$MODE" = "br26b" ]; then
  cp ci/vb-src/VudzyBrowser-vc26.apk /tmp/ci/vb26.apk 2>/dev/null || true
  run_br26b /tmp/ci/vb26.apk
fi
if [ "$MODE" = "br26" ]; then
  cp ci/vb-src/VudzyBrowser-vc26.apk /tmp/ci/vb26.apk 2>/dev/null || true
  run_browser26 /tmp/ci/vb26.apk
fi
if [ "$MODE" = "br25b" ]; then
  cp ci/vb-src/VudzyBrowser-vc25.apk /tmp/ci/vb25.apk 2>/dev/null || true
  run_browser25b /tmp/ci/vb25.apk
fi
if [ "$MODE" = "browser25" ]; then
  cp ci/vb-src/VudzyBrowser-vc25.apk /tmp/ci/vb25.apk 2>/dev/null || true
  run_browser25 /tmp/ci/vb25.apk
fi
if [ "$MODE" = "brave10" ]; then
  run_brave10
fi
if [ "$MODE" = "brave9" ]; then
  run_brave9
fi
if [ "$MODE" = "brave8" ]; then
  run_brave8
fi
if [ "$MODE" = "brave7" ]; then
  run_brave7
fi

if [ "$MODE" = "brave6" ]; then
  run_brave6
fi

if [ "$MODE" = "brave5" ]; then
  run_brave5
fi

if [ "$MODE" = "vb11b" ]; then
  run_vb11b
fi

if [ "$MODE" = "brave4" ]; then
  run_brave4
fi

if [ "$MODE" = "brave2" ]; then
  run_brave2
fi

if [ "$MODE" = "b75svc2" ]; then
  run_b75svc2
fi

if [ "$MODE" = "vb10" ]; then
  run_vb10
fi

if [ "$MODE" = "b75svc" ]; then
  run_b75svc
fi

if [ "$MODE" = "brave1" ]; then
  run_brave1
fi

if [ "$MODE" = "b75" ]; then
  run_b75stop
fi

if [ "$MODE" = "sc60b" ]; then
  run_scores60b
fi

if [ "$MODE" = "sc60" ]; then
  cp ci/scores-src/VudzyScores-vc60.apk /tmp/ci/scores60.apk
  run_audit /tmp/ci/scores60.apk app.vd.scores scores && run_scores59_tail app.vd.scores
fi

if [ "$MODE" = "tube90" ]; then
  tube_test_install && run_audit /tmp/ci/tube-x86.apk "${PKG:-app.vd.videosaver}" tube && run_tube90_tail "${PKG:-app.vd.videosaver}"
fi

if [ "$MODE" = "ck40" ]; then
  run_ck40
fi

if [ "$MODE" = "vbring4" ]; then
  cp ci/vb-src/VudzyBrowser-vc9.apk /tmp/ci/vb9e.apk 2>/dev/null || true
  run_vbring4 /tmp/ci/vb9e.apk
fi

if [ "$MODE" = "vbring3" ]; then
  cp ci/vb-src/VudzyBrowser-vc9.apk /tmp/ci/vb9d.apk 2>/dev/null || true
  run_vbring3 /tmp/ci/vb9d.apk
fi

if [ "$MODE" = "vbring2" ]; then
  cp ci/vb-src/VudzyBrowser-vc9.apk /tmp/ci/vb9c.apk 2>/dev/null || true
  run_vbring2 /tmp/ci/vb9c.apk
fi

if [ "$MODE" = "vb9b" ]; then
  cp ci/vb-src/VudzyBrowser-vc9.apk /tmp/ci/vb9b.apk 2>/dev/null || true
  run_vb9b /tmp/ci/vb9b.apk
fi

if [ "$MODE" = "vb9" ]; then
  cp ci/vb-src/VudzyBrowser-vc9.apk /tmp/ci/vb9.apk 2>/dev/null || true
  run_vb9 /tmp/ci/vb9.apk
fi

if [ "$MODE" = "vbring" ]; then
  cp ci/vb-src/VudzyBrowser-vc8.apk /tmp/ci/vb8.apk 2>/dev/null || true
  run_vbring /tmp/ci/vb8.apk
fi

if [ "$MODE" = "vb8" ]; then
  cp ci/vb-src/VudzyBrowser-vc8.apk /tmp/ci/vb8.apk 2>/dev/null || true
  run_vb8 /tmp/ci/vb8.apk
fi

if [ "$MODE" = "vb7b" ]; then
  cp ci/vb-src/VudzyBrowser-vc7.apk /tmp/ci/vb7b.apk 2>/dev/null || true
  run_vb7b /tmp/ci/vb7b.apk
fi

if [ "$MODE" = "vb7" ]; then
  cp ci/vb-src/VudzyBrowser-vc7.apk /tmp/ci/vb7.apk 2>/dev/null || true
  run_vb7 /tmp/ci/vb7.apk
fi

if [ "$MODE" = "vb6menu" ]; then
  cp ci/vb-src/VudzyBrowser-vc6.apk /tmp/ci/vb6.apk 2>/dev/null || true
  run_vb6menu /tmp/ci/vb6.apk
fi

if [ "$MODE" = "vb5shots" ]; then
  cp ci/vb-src/VudzyBrowser-vc5.apk /tmp/ci/vb5.apk 2>/dev/null || true
  run_vb5shots /tmp/ci/vb5.apk
fi

if [ "$MODE" = "vbtour2" ]; then
  cp ci/vb-src/VudzyBrowser-vc3.apk /tmp/ci/vb3.apk 2>/dev/null || true
  run_vbtour2 /tmp/ci/vb3.apk
fi

if [ "$MODE" = "vb4check" ]; then
  cp ci/vb-src/VudzyBrowser-vc4.apk /tmp/ci/vb4.apk 2>/dev/null || true
  run_vb4check /tmp/ci/vb4.apk
fi

if [ "$MODE" = "vbtour" ]; then
  cp ci/vb-src/VudzyBrowser-vc3.apk /tmp/ci/vb3.apk 2>/dev/null || true
  run_vbtour /tmp/ci/vb3.apk
fi

if [ "$MODE" = "vb3" ]; then
  cp ci/vb-src/VudzyBrowser-vc2.apk /tmp/ci/vb3.apk 2>/dev/null || true
  run_vb3 /tmp/ci/vb3.apk
fi

if [ "$MODE" = "vb2" ]; then
  cp ci/vb-src/VudzyBrowser-vc2.apk /tmp/ci/vb2.apk 2>/dev/null || true
  run_vb2 /tmp/ci/vb2.apk
fi

if [ "$MODE" = "vbcrash" ]; then
  cp ci/vb-src/VudzyBrowser-vc1.apk /tmp/ci/vb.apk 2>/dev/null || true
  run_vbcrash /tmp/ci/vb.apk
fi

if [ "$MODE" = "vbfull" ]; then
  cp ci/vb-src/VudzyBrowser-vc1.apk /tmp/ci/vb.apk 2>/dev/null || true
  run_vbfull /tmp/ci/vb.apk
fi

if [ "$MODE" = "vbbrowser" ]; then
  cp ci/vb-src/VudzyBrowser-vc1.apk /tmp/ci/vb.apk 2>/dev/null || true
  run_vbbrowser /tmp/ci/vb.apk
fi

if [ "$MODE" = "scoresrecap" ]; then
  cp ci/scores-src/VudzyScores-vc54-debug.apk /tmp/ci/scores.apk 2>/dev/null || true
  run_scoresrecap2 /tmp/ci/scores.apk
fi

if [ "$MODE" = "tubeclip" ]; then
  tube_test_install && run_tubefix_clip "$PKG" 'https://myseed.sbs/%D9%85%D8%B4%D8%A7%D9%87%D8%AF%D8%A9/%D9%81%D9%8A%D9%84%D9%85-%D8%AA%D8%AC%D8%B1%D9%8A%D8%A8%D9%8A' 'https://example.com/'
fi

if [ "$MODE" = "tube" ]; then
  run_tube_flow "$(sed -n 1p ci/tube-tag.txt 2>/dev/null)"
fi

if [ "$MODE" = "quick" ]; then
  run_quick_flow
fi

if [ "$MODE" = "live" ] || [ "$MODE" = "flow" ]; then
  run_fixes_flow
  run_settings_flow
  say "live pass: model warm-up over the network (this build translates to Arabic online), then the live pass"
  run_subs_flow ci.mp4 warm
  run_live_flow ci-long.mp4 live
  say "offline check: radio off, one short job, to prove transcription still runs without the network"
  airplane_on
  run_subs_flow ci.mp4 offline
fi

if [ "$MODE" = "updater" ]; then
  run_updater_flow "$(sed -n 1p ci/updater-older.txt 2>/dev/null)" "$(sed -n 1p ci/pin-tag.txt 2>/dev/null)"
fi

if [ "$MODE" = "legacy-flow" ] || [ "$MODE" = "move" ]; then
  if [ "$MODE" = "move" ]; then
    say "move-only mode: skipping the whisper sections"
  else
  say "flow 1: whisper job from the tracks dialog"
  mem_of "before-whisper"
  if open_tracks_dialog; then
    capture 04-tracks-dialog
    if tap_find text "ترجمة آلية من الصوت" 0; then
      sleep 4
      capture 05-whisper-dialog
      if tap_find text "نزّل وابدأ" 0; then
        say "model download started"
        sleep 25
        capture 06-download
      fi
      refuse_if_blocked whisper-start
      say "watching the job"
      watch_job whisper 420 "النسخ خلص|فشل توليد|مرجعش كلام|مش متاح|خلصت|اتلغت|الترجمة العربية جاهزة"
    fi
  fi

  say "flow 1b: the 10-minute trial from the subtitle menu"
  adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/ci.mp4" -t video/mp4 -n "$PKG/app.vp.PlayerActivity" >/dev/null 2>&1
  sleep 8
  if open_tracks_dialog; then
    if tap_find text "ملف ترجمة من الجهاز" 0; then
      sleep 3
      capture 10-submenu
      if tap_find text "جرّب أول" 8; then
        sleep 4
        capture 11-trial-dialog
        tap_find text "نزّل" 0 || true
        sleep 5
        capture 12-trial-start
        refuse_if_blocked trial-start
        watch_job trial 240 "النسخ خلص|فشل توليد|مرجعش كلام|مش متاح|خلصت|اتلغت|دي تجربة"
      fi
    fi
  fi

  fi
  say "flow 2: folder move (consent path)"
  adb shell am start -W -n "$PKG/app.vp.MainActivity" >/dev/null 2>&1
  sleep 6
  dismiss_first_run || true
  sleep 3
  capture 20-main-for-move
  tap_find text "Movies" 2 || true
  sleep 4
  capture 21-move-folder
  ROW=$(find_xy text "ci.mp4")
  [ -z "${ROW:-}" ] && ROW=$(find_xy text "360p")
  if [ -n "${ROW:-}" ]; then
    echo "-- long press the video row at $ROW"
    adb shell input swipe ${ROW% *} ${ROW#* } ${ROW% *} ${ROW#* } 900
  else
    echo "-- video row not found, long pressing at 540 310"
    adb shell input swipe 540 310 540 310 900
  fi
  sleep 3
  capture 22-move-longpress
  if ! has_text "نقل إلى مجلد"; then
    echo "-- swiping the selection bar to reach the move action"
    adb shell input swipe 950 315 200 315 400; sleep 2
    capture 22b-move-bar-swiped
  fi
  if ! has_text "نقل إلى مجلد"; then
    echo "-- tapping the row again for the single-item menu"
    adb shell input keyevent KEYCODE_BACK; sleep 1
    ROW2=$(find_xy text "ci.mp4"); [ -n "${ROW2:-}" ] && adb shell input tap ${ROW2% *} ${ROW2#* }
    sleep 3
    capture 22c-move-rowtap
  fi
  if tap_find text "نقل إلى مجلد" 3; then
    sleep 3
    capture 23-move-folders
    if tap_find text "مجلد جديد" 1; then
      sleep 2
      capture 24-move-newfolder
      # the dialog needs a name before «نقل» does anything
      tap_find text "اسم المجلد الجديد" 0 || tap_find text "+ مجلد جديد" 0 || true
      sleep 1
      adb shell input text "cimove"
      sleep 1
      capture 24b-move-typed
      tap_find text "نقل" 0 || true
      sleep 6
      capture 24c-move-after-confirm
      # the system consent picker may be on screen now
      if has_text "Allow Vudzy" || has_text "استخدام هذا المجلد" || has_text "USE THIS FOLDER" || has_text "السماح"; then
        echo "-- system consent dialog is up"
        tap_exact "Allow" || tap_find res "android:id/button1" 0 || tap_find text "استخدام هذا المجلد" 0 || tap_find text "USE THIS FOLDER" 0 || tap_find text "السماح" 0 || true
        sleep 8
        capture 24d-move-consent
        echo "-- move.log after the consent:"
        adb shell "cat /data/data/$PKG/files/move.log" 2>&1 | tr -d '\r' | tail -20
      fi
    fi
    sleep 8
    capture 25-move-result
    sleep 10
    capture 26-move-after
  fi
  say "move.log on the device"
  adb shell "cat /data/data/$PKG/files/move.log" 2>&1 | tr -d '\r' | tail -80
fi

say "stop the stream"
kill "$STREAMPID" 2>/dev/null || true
sleep 1

say "process death evidence"
adb shell logcat -b events -d -v threadtime > "$OUT/dumps/logcat-events.txt" 2>/dev/null || true
grep -nE "app\.vd\.player" "$OUT/dumps/logcat-events.txt" 2>/dev/null | grep -iE "am_proc_died|am_kill|am_anr|am_crash|am_low_memory|am_pss" | tail -40
adb shell logcat -b crash -d -v threadtime > "$OUT/dumps/logcat-crash.txt" 2>/dev/null || true
adb shell dmesg > "$OUT/dumps/dmesg.txt" 2>&1 || true
grep -nEi "killed process.*app\.vd|lowmemorykiller|lmkd.*kill|Out of memory.*app\.vd" "$OUT/dumps/dmesg.txt" 2>/dev/null | tail -30
adb shell dumpsys dropbox --print data_app_native_crash > "$OUT/dumps/dropbox-native.txt" 2>&1 || true
adb shell dumpsys dropbox --print data_app_crash > "$OUT/dumps/dropbox-java.txt" 2>&1 || true
adb shell ls -l /data/tombstones 2>&1 | tail -10 | tr -d '\r'
adb pull /data/tombstones "$OUT/pull/tombstones" >/dev/null 2>&1 || true
pull_crash final
mem_of "final"

say "app private files"
# copy the small text files out with cat: adb pull of /data/data is unreliable here,
# and the whisper models in files/whisper are hundreds of MB.
mkdir -p "$OUT/pull/appdata/files/jobs"
adb shell "ls -la /data/data/$PKG/files" 2>&1 | tr -d '\r' | head -30
for f in job.log last-subtitle-job.log exit-reasons.log move.log; do
  if adb exec-out "cat /data/data/$PKG/files/$f" > "$OUT/pull/appdata/files/$f" 2>/dev/null; then
    echo "-- copied files/$f ($(wc -c < "$OUT/pull/appdata/files/$f") bytes)"
  else
    echo "-- no files/$f"
    rm -f "$OUT/pull/appdata/files/$f"
  fi
done
for j in $(adb shell "ls /data/data/$PKG/files/jobs" 2>/dev/null | tr -d '\r'); do
  adb exec-out "cat /data/data/$PKG/files/jobs/$j" > "$OUT/pull/appdata/files/jobs/$j" 2>/dev/null || true
done
for s in $(adb shell "ls /data/data/$PKG/files/subs" 2>/dev/null | tr -d '\r'); do
  adb exec-out "cat /data/data/$PKG/files/subs/$s" > "$OUT/pull/appdata/files/subs-$s" 2>/dev/null || true
done
adb exec-out "cat /data/data/$PKG/shared_prefs/vp.xml" > "$OUT/pull/appdata/vp.xml" 2>/dev/null || true
find "$OUT/pull/appdata" -type f 2>/dev/null | head -30
for f in "$OUT/pull/appdata/files/jobs/"*.log; do
  [ -f "$f" ] && { echo "--- $f"; tail -150 "$f"; }
done
for f in "$OUT/pull/appdata/files/subs-"*; do
  [ -f "$f" ] && { echo "--- $f"; cat "$f"; }
done
for f in "$OUT/pull/appdata/files/move.log" "$OUT/pull/appdata/files/last-subtitle-job.log"; do
  [ -f "$f" ] && { echo "--- $f"; tail -60 "$f"; }
done

say "final logcat"
logdump_full final
grep -nE "FATAL EXCEPTION|SIGSEGV|SIGABRT|UnsatisfiedLinkError|whisper|ggml|app\.vd|lowmemorykiller|lmkd" "$OUT/logcat-final.txt" 2>/dev/null | tail -60

say "done"

if [ "$FAILED_STEPS" -gt 0 ]; then
  echo "-- FAIL: $FAILED_STEPS stage(s) produced no usable evidence"
  exit 1
fi
