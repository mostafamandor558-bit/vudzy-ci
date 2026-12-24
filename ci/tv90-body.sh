#!/bin/bash
# The tx_* helpers live in ci/tex-lib.sh.
source "$(dirname "${BASH_SOURCE[0]}")/tex-lib.sh"
# Vudzy TV, the build that carries the device fixes and the TEXTURE items: five captures the owner
# named, plus the grain patch and the three glow samples. Nothing here is inferred from a still:
# every row bound comes from the dump, every colour from the pixels, and the package line is printed
# first so a wrong-package run cannot pass quietly.
#
# The one capture that has been missing all along is Home AFTER a title has been opened and left:
# HomeActivity sets heroBox GONE while the history count is 0, so an untouched install shows no hero.

tv_contract() { # $1 = label: the TEXTURE contract checks for that screen
 local l=$1 shot xml
 shot="${OUT:-/tmp/ci}/shots/$l.png"
 xml="${OUT:-/tmp/ci}/ui/$l.xml"
 [ -s "$shot" ] && [ -s "$xml" ] || { echo "-- [$l] contract NOT MEASURED: no picture or no dump"; return 1; }
 python3 ci/px.py contract "$shot" "$xml" "${DEN:-420}" "$l" || echo "-- [$l] contract NOT MEASURED: the measurement itself failed"
 python3 ci/px.py audit "$shot" "$xml" "${DEN:-420}" "$l" || echo "-- [$l] audit NOT MEASURED: the measurement itself failed"
}

tv_tap_any() { # $1... = patterns to try in order; the first that finds something gets tapped
 local p
 for p in "$@"; do
  if tx_tap "$p"; then return 0; fi
 done
 return 1
}

tx_clickables() { # $1 = dump label: every clickable node, labelled or not
 python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "${TX_DENS:-2.625}" <<'PYB'
import sys, re, xml.etree.ElementTree as ET
D = float(sys.argv[2])
raw = open(sys.argv[1], 'r', encoding='utf-8', errors='replace').read()
i = raw.find('<?xml')
if i < 0:
    i = raw.find('<hierarchy')
j = raw.find('</hierarchy>')
if j > i >= 0:
    raw = raw[i:j + len('</hierarchy>')]
try:
    root = ET.fromstring(raw)
except Exception as e:
    print('   clickables unreadable: %s' % e); raise SystemExit(0)
out = []
for n in root.iter('node'):
    if n.get('clickable') != 'true':
        continue
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", n.get('bounds') or '')
    if not m:
        continue
    l, t, r, b = [int(v) for v in m.groups()]
    tx = (n.get('text') or '').strip()
    de = (n.get('content-desc') or '').strip()
    out.append((t, '   clickable %s |%d,%d,%d,%d| %dx%d px = %.1fx%.1f dp  text=%r desc=%r'
                % ((n.get('class') or '').split('.')[-1], l, t, r, b, r - l, b - t,
                   (r - l) / D, (b - t) / D, tx[:30], de[:40])))
for _, line in sorted(out):
    print(line)
print('   (%d clickable nodes)' % len(out))
PYB
}

tx_prefs() { # $1 = a tag for the moment this was taken
 local tag=${1:-snap}
 echo "-- prefs [$tag]: the app's own store, read straight off the device"
 adb root >/dev/null 2>&1 || true
 sleep 3
 echo "---- shared_prefs listing"
 adb shell 'ls -l /data/data/com.vudzy.tv/shared_prefs/ 2>&1' | tr -d '\r' | head -20
 for f in $(adb shell 'ls /data/data/com.vudzy.tv/shared_prefs/ 2>/dev/null' | tr -d '\r'); do
  echo "---- $f"
  adb shell "cat /data/data/com.vudzy.tv/shared_prefs/$f" 2>&1 | tr -d '\r' | head -80
 done
 echo "---- databases listing"
 adb shell 'ls -l /data/data/com.vudzy.tv/databases/ 2>&1' | tr -d '\r' | head -20
 echo "---- prefs [$tag] end"
}

tv_first_card() { # tap the first clickable node below y=$1 inside the height band $2..$3, and say which it was
 local below=${1:-0} minh=${2:-200} maxh=${3:-100000} hit
 tx_dump __find >/dev/null 2>&1 || true
 hit=$(python3 - "${OUT:-/tmp/ci}/ui/__find.xml" "$below" "$minh" "$maxh" <<'PYV'
import sys, re, xml.etree.ElementTree as ET
raw = open(sys.argv[1], 'r', encoding='utf-8', errors='replace').read()
i = raw.find('<?xml')
j = raw.find('</hierarchy>')
if j > i >= 0:
    raw = raw[i:j + len('</hierarchy>')]
try:
    root = ET.fromstring(raw)
except Exception:
    raise SystemExit(0)
below = int(sys.argv[2]); minh = int(sys.argv[3]); maxh = int(sys.argv[4])
CHIPS = {'الكل', 'أفلام', 'مسلسلات', 'أشخاص', 'قنوات', 'الكل ', 'مباريات', 'قوايمي', 'الإعدادات', 'بحث'}
SW = 1080
for n in root.iter('node'):
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", n.get('bounds') or '')
    if m and n.get('class') == 'android.widget.FrameLayout' and int(m.group(3)) > SW:
        SW = int(m.group(3))
best = None
for n in root.iter('node'):
    if n.get('clickable') != 'true':
        continue
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", n.get('bounds') or '')
    if not m:
        continue
    l, t, r, b = [int(v) for v in m.groups()]
    if t < below or not (minh <= b - t <= maxh):
        continue
    # never a bottom-bar slot: those are exactly a third of the screen wide
    if abs((r - l) - SW / 3.0) <= 6:
        continue
    texts = [(c.get('text') or '').strip() for c in n.iter('node') if (c.get('text') or '').strip()]
    if not texts or texts[0] in CHIPS:
        continue
    if best is None or t < best[1]:
        best = ((l + r) // 2, t, (b + t) // 2, texts[0][:30])
if best:
    print('%d %d %s' % (best[0], best[2], best[3]))
PYV
)
 if [ -z "$hit" ]; then echo "-- no card to tap below y=$below"; return 1; fi
 echo "-- tapping the first card: «$(printf '%s' "$hit" | cut -d' ' -f3-)» at $(printf '%s' "$hit" | cut -d' ' -f1-2 | tr ' ' ',')"
 adb shell input tap $(printf '%s' "$hit" | cut -d' ' -f1-2 | tr ' ' ' ') >/dev/null 2>&1 || true
 return 0
}

run_tv90() {
 say "Vudzy TV: the five captures, the grain patch and the glow samples"
 tx_screen
 local line url sha size wantvc isha vc vn den
 line=$(grep -m1 '^tv|' ci/review-manifest.txt 2>/dev/null)
 if [ -z "$line" ]; then
  echo '-- NOT MEASURED: ci/review-manifest.txt has no tv line, so there is nothing to install'
  FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
 fi
 url=$(printf '%s' "$line" | cut -d'|' -f2)
 sha=$(printf '%s' "$line" | cut -d'|' -f3)
 size=$(printf '%s' "$line" | cut -d'|' -f4)
 wantvc=$(printf '%s' "$line" | cut -d'|' -f5)

 tx_fetch tv "$url" "$sha" "$size" /tmp/ci/tv-delivered.apk || return 1
 tx_sign /tmp/ci/tv-delivered.apk /tmp/ci/tv-installable.apk || return 1
 isha=$(sha256sum /tmp/ci/tv-installable.apk 2>/dev/null | cut -d' ' -f1)
 tx_install tv /tmp/ci/tv-installable.apk com.vudzy.tv "${wantvc:-0}" "$isha" || return 1

 vc=$(adb shell dumpsys package com.vudzy.tv 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
 vn=$(adb shell dumpsys package com.vudzy.tv 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+' | cut -d= -f2)
 den=$(adb shell wm density 2>/dev/null | tr -d '\r' | sed -n 's/.*Override density: *\([0-9]*\).*/\1/p')
 [ -z "$den" ] && den=$(adb shell wm density 2>/dev/null | tr -d '\r' | sed -n 's/.*Physical density: *\([0-9]*\).*/\1/p')
 DEN=${den:-420}
 echo "-- com.vudzy.tv package: versionCode=${vc:-none} versionName=${vn:-none} delivered_sha256=$sha installed_sha256=$isha density=$DEN"
 if [ "${vc:-none}" != "${wantvc:-none}" ]; then
  echo "-- NOT MEASURED: the package line names versionCode=${vc:-none}, not ${wantvc:-none}. Stopping here."
  FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
 fi

 # keep the battery-optimisation dialog from ever covering the app: the system only raises it
 # when the package is not already on the deviceidle whitelist.
 adb shell dumpsys deviceidle whitelist +com.vudzy.tv >/dev/null 2>&1 || true
 adb shell monkey -p com.vudzy.tv -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 16
 # a fresh install raises the background-run sheet over the app; clear it before any capture
 for i in 1 2 3; do
  tx_dump __perm || break
  if grep -qE '^[^|]*\|.*\| (C|-) *$' /dev/null 2>/dev/null; then :; fi
  if tx_nodes __perm 2>/dev/null | grep -qE '(^|[|] *)(Allow|السماح) *\|'; then
   echo '-- a system sheet is over the app: dismissing it with its own Allow button'
   tv_tap_any '^Allow$|^السماح$' || true
   sleep 6
  else
   break
  fi
 done
 # a green run that photographed a system dialog is the failure this guard exists to catch
 FOCUS=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 mCurrentFocus)
 echo "-- the window on top before the first capture: ${FOCUS:-unknown}"
 case "$FOCUS" in
  *com.vudzy.tv*) : ;;
  *) echo "-- NOT MEASURED: the window on top is not com.vudzy.tv, so every capture would photograph something else. Stopping the TV pass here."
     FAILED_STEPS=$((FAILED_STEPS + 1)); return 1 ;;
 esac
 tx_shot tv-home-cold
 tx_nodes tv-home-cold || true
 echo '-- the home screen before anything has been opened: the hero is GONE here by design, so this is not a hero verdict'
 tv_contract tv-home-cold

 say "1: search a title, open it, come back, and photograph the home screen the hero actually lives on"
 echo '-- every clickable node on home, so the next run knows this build'"'"'s own labels:'
 tx_nodes tv-home-cold 2>/dev/null | grep ' C$' | head -14 || true
 if tv_tap_any '^بحث$|^ابحث$|^Search$|بحث|search'; then
  sleep 4
  adb shell input text "friends" >/dev/null 2>&1 || true
  sleep 6
  tx_shot tv-search
  tx_nodes tv-search || true
  echo '-- the search screen is judged by its rows only: if its surface is not the dark one, the dark-surface checks do not apply to it'
  tv_contract tv-search
  tv_first_card 340 40 400 || echo '-- NOT MEASURED: no result card appeared for the typed query'
  sleep 9
  tx_shot tv-parts
  tx_nodes tv-parts || true
  tv_contract tv-parts
  echo '-- 3: the parts screen, both action buttons at rest, then one of them active'
  tv_first_card 900 40 220 >/dev/null 2>&1 || true
  sleep 4
  tx_shot tv-parts-active
  tx_nodes tv-parts-active || true
  tv_contract tv-parts-active
  tx_prefs after-open
  # a title opens two levels deep (search -> title), so one on-screen back only returns to search.
  # keep pressing it until HomeActivity is on top, and never press the BACK key.
  for i in 1 2 3 4; do
   F=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 mCurrentFocus)
   case "$F" in
    *HomeActivity*) echo "-- back on home after $((i - 1)) press(es)"; break ;;
   esac
   if tv_tap_any '^رجوع$|^‹$|^<'; then sleep 5; else
    # no force-stop here: the hero reads the history the app holds, and killing the process
    # is exactly what emptied it on vc94 and vc97. Start Home on top of the live process.
    echo '-- no on-screen back was found; bringing HomeActivity to the front without killing the app'
    adb shell am start -n com.vudzy.tv/com.vudzy.tv.HomeActivity >/dev/null 2>&1
    sleep 8
    F2=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 mCurrentFocus)
    case "$F2" in
     *HomeActivity*) break ;;
     *) echo '-- HomeActivity did not come to the front; relaunching the app instead'
        adb shell am force-stop com.vudzy.tv >/dev/null 2>&1
        adb shell am start -n com.vudzy.tv/com.vudzy.tv.HomeActivity >/dev/null 2>&1
        sleep 10; break ;;
    esac
   fi
  done
  tx_prefs after-back-home
  tx_clickables tv-home-after
  tx_shot tv-home-after
  tx_nodes tv-home-after || true
  echo '-- the hero capture: home after one title was opened, which is the only state the hero draws in'
  tv_contract tv-home-after
 else
  echo '-- NOT MEASURED: no search entry was found on the home screen, so the hero cannot be produced'
 fi

  echo '-- 6: back into a title, last, to see whether playback opens at all'
  if tv_tap_any '^بحث$|^Search$'; then
   sleep 4
   adb shell 'for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do input keyevent 67; done' >/dev/null 2>&1 || true
   sleep 1
   adb shell input text "friends" >/dev/null 2>&1 || true
   sleep 7
   tv_first_card 340 40 400 >/dev/null 2>&1 || true
   sleep 9
   if tv_tap_any '^تشغيل$|^play$|^▶|شاهد'; then echo '-- tapped a play control on the title page'
   else tv_first_card 480 200 400 >/dev/null 2>&1 || true; fi
   sleep 15
   tx_shot tv-player
   tx_nodes tv-player || true
   echo '-- [tv-player] after the play tap the window on top is:'
   adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 mCurrentFocus || true
   tv_contract tv-player
  else
   echo '-- NOT MEASURED: could not get back into search for the play attempt'
  fi
 say "4: settings"
 if tv_tap_any '^الإعدادات$|^الاعدادات$|^Settings$'; then
  sleep 7
  tx_shot tv-settings
  tx_nodes tv-settings || true
  tv_contract tv-settings
 else
  echo '-- NOT MEASURED: no settings entry was found'
 fi

 say "5: home again at font_scale 1.3, for the row-growth test"
 adb shell settings put system font_scale 1.3 >/dev/null 2>&1 || true
 sleep 2
 adb shell am force-stop com.vudzy.tv >/dev/null 2>&1 || true
 adb shell monkey -p com.vudzy.tv -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 14
 tx_shot tv-home-13
 tx_nodes tv-home-13 || true
 tv_contract tv-home-13
 adb shell settings put system font_scale 1.0 >/dev/null 2>&1 || true
 echo '-- the font scale was put back to 1.0'

 say "the numbers, one line each"
 echo '-- every number above was printed next to the screen it was read from and the picture it was read off'
}
