#!/bin/bash
# The tx_* helpers live in ci/tex-lib.sh, the same library every other review body uses.
source "$(dirname "${BASH_SOURCE[0]}")/tex-lib.sh"
# Scores vc83 / 1.7.59, the TEXTURE build: install it, open it, and put numbers on the four lists.
# Every number carries the "-- app.vd.scores package:" line that says which build was photographed.
# A number that cannot be read off the pixels is printed as NOT MEASURED with the reason, never guessed.

px_measure() { # $1 = label: measure row height, corner radius, rendered text size and grain on that screen
 local l=$1 shot xml
 shot="${OUT:-/tmp/ci}/shots/$l.png"
 xml="${OUT:-/tmp/ci}/ui/$l.xml"
 if [ ! -s "$shot" ]; then echo "-- [$l] NOT MEASURED: no picture was written"; return 1; fi
 if [ ! -s "$xml" ]; then echo "-- [$l] NOT MEASURED: no dump was written"; return 1; fi
 python3 ci/px.py measure "$shot" "$xml" "${DEN:-420}" "$l" || echo "-- [$l] NOT MEASURED: the measurement itself failed"
}

sc_bar_taps() { # $1 = dump label: "x y label" for each labelled clickable thing in the bottom 300px, left to right
 python3 - "${OUT:-/tmp/ci}/ui/$1.xml" <<'PYB'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
hits = []
for n in root.iter('node'):
    if n.get('clickable') != 'true':
        continue
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", n.get('bounds') or '')
    if not m:
        continue
    l, t, r, b = [int(v) for v in m.groups()]
    if t < 1620:
        continue
    lab = (n.get('text') or '').strip() or (n.get('content-desc') or '').strip()
    if not lab:
        continue
    hits.append(((l + r) // 2, (t + b) // 2, lab))
seen = set()
for x, y, lab in sorted(hits):
    if x in seen:
        continue
    seen.add(x)
    print('%d %d %s' % (x, y, lab[:24]))
PYB
}

run_scores83() {
 say "Scores vc83 / 1.7.59: the TEXTURE build, measured on the emulator"
 tx_screen
 local line url sha size wantvc isha vc vn den n i x y lab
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
 tx_install scores /tmp/ci/scores-installable.apk app.vd.scores "${wantvc:-83}" "$isha" || return 1

 vc=$(adb shell dumpsys package app.vd.scores 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
 vn=$(adb shell dumpsys package app.vd.scores 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+' | cut -d= -f2)
 den=$(adb shell wm density 2>/dev/null | tr -d '\r' | sed -n 's/.*Override density: *\([0-9]*\).*/\1/p')
 [ -z "$den" ] && den=$(adb shell wm density 2>/dev/null | tr -d '\r' | sed -n 's/.*Physical density: *\([0-9]*\).*/\1/p')
 DEN=${den:-420}
 echo "-- app.vd.scores package: versionCode=${vc:-none} versionName=${vn:-none} delivered_sha256=$sha installed_sha256=$isha density=$DEN"
 if [ "${vc:-none}" != "${wantvc:-83}" ]; then
  echo "-- NOT MEASURED: the package line names versionCode=${vc:-none}, not ${wantvc:-83}. Stopping here, as asked."
  FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
 fi

 adb shell monkey -p app.vd.scores -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 14
 tx_shot sc-0
 if tx_dump __perm >/dev/null 2>&1 && grep -qE 'text="(السماح|Allow|While using the app)' "${OUT:-/tmp/ci}/ui/__perm.xml" 2>/dev/null; then
  echo '-- a permission sheet came up on the first launch; answering it once'
  tx_tap '^(السماح|Allow)$' || true
  sleep 4
  tx_shot sc-0
 fi
 px_measure sc-0

 say "the four lists, one screen at a time"
 i=1
 while read -r x y lab; do
  [ -z "${x:-}" ] && continue
  echo "-- tapping the bar item «$lab» at ($x,$y)"
  adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
  sleep 7
  tx_shot "sc-$i"
  echo "-- sc-$i is «$lab»"
  px_measure "sc-$i"
  i=$((i + 1))
  [ "$i" -gt 5 ] && break
 done <<< "$(sc_bar_taps sc-0)"

 say "the numbers, one line each"
 echo '-- every number above was printed next to the screen it was read from, and the picture it was read off'
}
