#!/bin/bash
# The tx_* helpers live in ci/tex-lib.sh, the same library every other review body uses.
source "$(dirname "${BASH_SOURCE[0]}")/tex-lib.sh"
# Scores vc84 / 1.7.60, the TEXTURE build: install it, open it, and put a number on every contract
# check the owner named, each printed with the "-- app.vd.scores package:" line of the build under test.
# A number that cannot be read off the pixels is printed as NOT MEASURED with the reason, never guessed.

px_audit() { # $1 = label: every contract measurement this screen carries, printed as S-ids
 local l=$1 shot xml
 shot="${OUT:-/tmp/ci}/shots/$l.png"
 xml="${OUT:-/tmp/ci}/ui/$l.xml"
 if [ ! -s "$shot" ]; then echo "-- [$l] NOT MEASURED: no picture was written"; return 1; fi
 if [ ! -s "$xml" ]; then echo "-- [$l] NOT MEASURED: no dump was written"; return 1; fi
 python3 ci/px.py audit "$shot" "$xml" "${DEN:-420}" "$l" || echo "-- [$l] NOT MEASURED: the measurement itself failed"
}

sc_tap_text() { # $1 = the exact text of a node to tap, wherever it sits on the screen
 local hit
 hit=$(python3 - "${OUT:-/tmp/ci}/ui/__find.xml" "$1" <<'PYT'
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
want = sys.argv[2]
for n in root.iter('node'):
    if (n.get('text') or '').strip() != want:
        continue
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", n.get('bounds') or '')
    if not m:
        continue
    l, t, r, b = [int(v) for v in m.groups()]
    print('%d %d' % ((l + r) // 2, (t + b) // 2))
    break
PYT
)
 if [ -z "$hit" ]; then echo "-- nothing on this screen is called «$1»"; return 1; fi
 echo "-- tap ($(echo "$hit" | tr ' ' ',')) «$1»"
 adb shell input tap $(echo "$hit" | tr ' ' ' ') >/dev/null 2>&1 || true
 return 0
}

sc_days() { # the day numbers on the date strip, in the order they sit on the screen
 python3 - "${OUT:-/tmp/ci}/ui/sc-0.xml" <<'PYD'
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
out = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    if not re.fullmatch(r'\d{1,2}', t):
        continue
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", n.get('bounds') or '')
    if not m:
        continue
    l, top, r, b = [int(v) for v in m.groups()]
    if top > 700:
        continue
    out.append((l, t))
for l, t in sorted(out):
    print(t)
PYD
}


px_contract() { # $1 = label: the TEXTURE contract checks, each as a PASS or FAIL with its number
 local l=$1 shot xml
 shot="${OUT:-/tmp/ci}/shots/$l.png"
 xml="${OUT:-/tmp/ci}/ui/$l.xml"
 [ -s "$shot" ] && [ -s "$xml" ] || { echo "-- [$l] contract NOT MEASURED: no picture or no dump"; return 1; }
 python3 ci/px.py contract "$shot" "$xml" "${DEN:-420}" "$l" || echo "-- [$l] contract NOT MEASURED: the measurement itself failed"
}

sc_clickables() { # $1 = dump label: every node that actually takes a tap, with its height in dp and the text inside it
 python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "${DEN:-420}" "$1" <<'PYC'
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
scale = float(sys.argv[2]) / 160.0
label = sys.argv[3]
hits = []
for n in root.iter('node'):
    if n.get('clickable') != 'true':
        continue
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", n.get('bounds') or '')
    if not m:
        continue
    l, t, r, b = [int(v) for v in m.groups()]
    texts = [(c.get('text') or '').strip() for c in n.iter('node') if (c.get('text') or '').strip()]
    hits.append((t, l, r, b, texts))
for t, l, r, b, texts in sorted(hits):
    print('-- [%s] clickable: bounds [%d,%d][%d,%d], height %d px = %.1f dp, width %d px = %.1f dp, holds %s'
          % (label, l, t, r, b, b - t, (b - t) / scale, r - l, (r - l) / scale,
             ' / '.join(texts[:4]) if texts else '(no text of its own)'))
if not hits:
    print('-- [%s] no node on this screen is clickable at all' % label)
PYC
}

sc_to_end() { # $1 = max swipes; swipes until the screen stops changing
 local max=${1:-10} i prev cur
 prev=''
 for i in $(seq 1 "$max"); do
  adb shell input swipe 540 1400 540 400 300 >/dev/null 2>&1 || true
  sleep 2
  tx_dump __scroll >/dev/null 2>&1 || true
  cur=$(tx_nodes __scroll 2>/dev/null | md5sum | cut -d' ' -f1)
  if [ -n "$prev" ] && [ "$cur" = "$prev" ]; then
   echo "-- the list stopped moving after $i swipes"
   return 0
  fi
  prev=$cur
 done
 echo "-- the list was still moving after $max swipes; the last row may not be the true end"
 return 0
}

sc_last_row() { # $1 = dump label, $2 = the bar top in px: is the last row of the list fully above the bar
 python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "$2" "$1" <<'PYL'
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
bartop = int(sys.argv[2])
label = sys.argv[3]
rows = []
for n in root.iter('node'):
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", n.get('bounds') or '')
    if not m:
        continue
    l, t, r, b = [int(v) for v in m.groups()]
    # a list row is a band, not the whole screen: the container and the bar are not rows
    if b - t < 60 or b - t > 400 or (r - l) < 0.55 * 1080:
        continue
    if b >= bartop + 4 and t < bartop:
        continue
    rows.append((b, t, (n.get('text') or '').strip()))
if not rows:
    print('-- [%s] S11.10 NOT MEASURED: no row on the screen to compare with the bar' % label)
else:
    b, t, txt = max(rows)
    print('-- [%s] S11.10 the lowest row ends at y=%d, the bar starts at y=%d, so %d px = %.1f dp of clear space %s'
          % (label, b, bartop, bartop - b, (bartop - b) / 2.625, 'below it (the row is fully visible)' if b <= bartop else '(THE ROW IS UNDER THE BAR)'))
PYL
}

run_scores83() {
 say "Scores vc84 / 1.7.60: the TEXTURE build, every named check measured"
 tx_screen
 local line url sha size wantvc isha vc vn den l
 line=$(grep -m1 '^scores|' ci/review-manifest.txt 2>/dev/null)
 if [ -z "$line" ]; then
  echo '-- NOT MEASURED: ci/review-manifest.txt has no scores line, so there is nothing to install'
  FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
 fi
 url=$(printf '%s' "$line" | cut -d'|' -f2)
 sha=$(printf '%s' "$line" | cut -d'|' -f3)
 size=$(printf '%s' "$line" | cut -d'|' -f4)
 wantvc=$(printf '%s' "$line" | cut -d'|' -f5)

 tx_fetch scores "$url" "$sha" "$size" /tmp/ci/scores-delivered.apk || return 1
 tx_sign /tmp/ci/scores-delivered.apk /tmp/ci/scores-installable.apk || return 1
 isha=$(sha256sum /tmp/ci/scores-installable.apk 2>/dev/null | cut -d' ' -f1)
 tx_install scores /tmp/ci/scores-installable.apk app.vd.scores "${wantvc:-84}" "$isha" || return 1

 vc=$(adb shell dumpsys package app.vd.scores 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
 vn=$(adb shell dumpsys package app.vd.scores 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+' | cut -d= -f2)
 den=$(adb shell wm density 2>/dev/null | tr -d '\r' | sed -n 's/.*Override density: *\([0-9]*\).*/\1/p')
 [ -z "$den" ] && den=$(adb shell wm density 2>/dev/null | tr -d '\r' | sed -n 's/.*Physical density: *\([0-9]*\).*/\1/p')
 DEN=${den:-420}
 echo "-- app.vd.scores package: versionCode=${vc:-none} versionName=${vn:-none} delivered_sha256=$sha installed_sha256=$isha density=$DEN"
 if [ "${vc:-none}" != "${wantvc:-84}" ]; then
  echo "-- NOT MEASURED: the package line names versionCode=${vc:-none}, not ${wantvc:-84}. Stopping here, as asked."
  FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
 fi

 adb shell monkey -p app.vd.scores -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 14
 tx_shot sc-0
 tx_nodes sc-0 || true
 px_audit sc-0

 # S8.5: the marker and the match row need a day that actually has matches
 if ! px_audit sc-0 | grep -q 'rows found'; then
  echo '-- the matches list has no rows for the day the app opened on, so the date strip is walked until one does'
  local d
  for d in $(sc_days); do
   tx_dump __find >/dev/null 2>&1 || true
   sc_tap_text "$d" || continue
   sleep 7
   tx_shot "sc-day-$d"
   tx_nodes "sc-day-$d" || true
   px_audit "sc-day-$d"
   if px_audit "sc-day-$d" | grep -q 'rows found'; then
    echo "-- S8.5: the day used for the marker and the match row is $d"
    echo '-- S11.10 on the matches list: scrolling it to its end'
    sc_to_end 12
    sleep 3
    tx_shot "sc-day-$d-end"
    sc_last_row "sc-day-$d-end" 1710
    break
   fi
   echo "-- S8.5: day $d has no matches either, moving on"
  done
 fi

 say "the leagues list"
 if tx_tap '^الدوريات$'; then
  sleep 7
  tx_shot sc-leagues
  tx_nodes sc-leagues || true
  sc_clickables sc-leagues
  px_audit sc-leagues
  px_contract sc-leagues
  echo '-- S11.10/S11.6: scrolling the leagues list to its end (until it stops moving, not a fixed count)'
  sc_to_end 10
  sleep 3
  tx_shot sc-leagues-end
  sc_last_row sc-leagues-end 1710
 else
  echo '-- [sc-leagues] NOT MEASURED: nothing on the screen is called «الدوريات»'
 fi

 say "the settings list, and the update card if the build shows one"
 if tx_tap '^الإعدادات$'; then
  sleep 7
  tx_shot sc-settings
  tx_nodes sc-settings || true
  sc_clickables sc-settings
  echo "-- S3.5 the view hierarchy, for a textSize the accessibility dump does not carry:"
  adb shell dumpsys activity top 2>/dev/null | tr -d '\r' | grep -aiE 'textSize|TextView' | head -12 | sed 's/^/   /' || true
  px_audit sc-settings
  px_contract sc-settings
  echo '-- S11.10 on the settings list: scrolling it to its end'
  sc_to_end 8
  sleep 3
  tx_shot sc-settings-end
  sc_last_row sc-settings-end 1710
  if tx_dump __upd >/dev/null 2>&1 && grep -q 'تحديث' "${OUT:-/tmp/ci}/ui/__upd.xml" 2>/dev/null; then
   echo '-- an update card is on the settings screen; photographing it on its own'
   tx_shot sc-update
   tx_nodes sc-update || true
   px_audit sc-update
  else
   echo '-- S11b NOT MEASURED: the settings screen carries no update card, because this build is the current one'
  fi
 else
  echo '-- [sc-settings] NOT MEASURED: nothing on the screen is called «الإعدادات»'
 fi

 say "S3.5 the type: the same two screens at font_scale 1.3, then back to 1.0"
 adb shell settings put system font_scale 1.3 >/dev/null 2>&1 || true
 sleep 2
 adb shell am force-stop app.vd.scores >/dev/null 2>&1 || true
 adb shell monkey -p app.vd.scores -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 12
 tx_tap '^الدوريات$' >/dev/null 2>&1 || true
 sleep 6
 tx_shot sc-leagues-13
 px_audit sc-leagues-13
 if tx_tap '^الإعدادات$'; then
  sleep 6
  tx_shot sc-settings-13
  px_audit sc-settings-13
  sc_clickables sc-settings-13
 fi
 adb shell settings put system font_scale 1.0 >/dev/null 2>&1 || true
 echo '-- the font scale was put back to 1.0'

 say "the numbers, one line each"
 echo '-- every number above was printed next to the screen it was read from, and the picture it was read off'
}
