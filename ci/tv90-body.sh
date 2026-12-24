#!/usr/bin/env bash
# Vudzy TV vc90 / 1.0.90: the five screens the owner asked to see before this build goes to him.
#
# 1 the قوايمي grid header, so the title can be read alone with no count beside it
# 2 a card with a real poster and a card that is still empty, so the per-card count is visible under
#   one and absent under the other, and whatever sits under an empty card can be looked at
# 3 the hero on the home screen
# 4 a search result row, so the gold marker at the far end and the search glyph at the end of the
#   field are both in the same picture
# 5 the nav bar, so the label's distance from the top of the bar can be measured in px and dp
#
# The build is not published anywhere public: it is fetched from the private repo with the runner's
# token, installed, photographed, and the release is deleted afterwards. No BACK key is ever pressed:
# the way out of a screen is to reopen the app's main activity. A still cannot prove motion, and this
# file never pretends it can.

source "$(dirname "${BASH_SOURCE[0]}")/tex-lib.sh"

tv90_bar() { # $1 = dump label: the nav labels, their heights, and the bar container, in px and dp
 python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "${TX_DENS:-2.625}" <<'PYB'
import sys, re, xml.etree.ElementTree as ET
D = float(sys.argv[2])
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('   dump unreadable'); raise SystemExit(0)
parent = {c: p for p in root.iter('node') for c in p}
want = ('قوايمي', 'بحث', 'الإعدادات')
found = []
for n in root.iter('node'):
    lab = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    if not lab:
        continue
    for w in want:
        if lab.startswith(w):
            m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
            if m:
                found.append((w, [int(v) for v in m.groups()], n))
if not found:
    print('   no nav label found on this screen'); raise SystemExit(0)
for w, b, n in found:
    print('   nav label «%s» bounds=%d,%d,%d,%d top=%dpx=%.1fdp height=%dpx=%.1fdp' % (
        w, b[0], b[1], b[2], b[3], b[1], b[1] / D, b[3] - b[1], (b[3] - b[1]) / D))
if len(found) == 3:
    l = min(f[1][0] for f in found); tp = min(f[1][1] for f in found)
    r = max(f[1][2] for f in found); bo = max(f[1][3] for f in found)
    n = found[0][2]
    while n in parent:
        n = parent[n]
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if not m:
            break
        pl, pt, pr, pb = [int(v) for v in m.groups()]
        if pl <= l and pt <= tp and pr >= r and pb >= bo:
            print('   bar container bounds=%d,%d,%d,%d height=%dpx=%.1fdp' % (pl, pt, pr, pb, pb - pt, (pb - pt) / D))
            print('   label top minus container top = %dpx = %.1fdp' % (tp - pt, (tp - pt) / D))
            break
PYB
}

run_tv90() {
 local line url sha size vc apk dir=${OUT:-/tmp/ci} pkg=com.vudzy.tv fg
 echo '===== Vudzy TV vc90: five screens for the design check ====='
 line=$(grep -m1 '^tv|' ci/review-manifest.txt 2>/dev/null)
 [ -z "$line" ] && { echo '-- FAIL: no tv line in the manifest'; return 1; }
 url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
 size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
 apk="$dir/tv90.apk"
 tx_fetch tv "$url" "$sha" "$size" "$apk" || return 1
 tx_install tv "$apk" "$pkg" "$vc" "$sha" || return 1
 tx_screen

 echo '===== 3: the hero on the home screen ====='
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 16
 fg=$(pr_focus); echo "-- the window after the first launch: $fg"
 if [ -n "$(tx_find 'Allow|السماح')" ]; then
 echo '-- the system background prompt is up; answering it the way the owner would'
 tx_tap 'Allow|السماح' >/dev/null 2>&1 || true
 sleep 4
 fi
 echo '===== the update alarm this build registers ====='
 tx_alarm "$pkg" || true
 tx_shot tv90-hero
 echo '-- the hero screen nodes, with heights in dp:'
 tx_nodes tv90-hero

 echo '===== 1 and 2: the قوايمي grid header, then the cards ====='
 if tx_tap '^قوايمي$'; then sleep 7; else tx_tap 'قوايمي' >/dev/null 2>&1 && sleep 7; fi
 tx_shot tv90-lists-top
 echo '-- the grid as it opens:'
 tx_nodes tv90-lists-top
 adb shell input swipe 540 1400 540 700 400 >/dev/null 2>&1 || true
 sleep 3
 tx_shot tv90-lists-cards
 echo '-- the cards after one scroll:'
 tx_nodes tv90-lists-cards

 echo '===== 4: a search result row ====='
 if tx_tap '^بحث$'; then sleep 5; else tx_tap 'بحث' >/dev/null 2>&1 && sleep 5; fi
 tx_tap 'دور على|ابحث|search' >/dev/null 2>&1 || echo '-- the field was not tappable; typing into the focused view'
 adb shell input text 'simpsons' >/dev/null 2>&1 || true
 sleep 12
 tx_shot tv90-search
 echo '-- the search screen nodes:'
 tx_nodes tv90-search

 echo '===== 5: the nav bar ====='
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 12
 tx_shot tv90-nav
 echo '-- the nav bar labels and the bar container:'
 tv90_bar tv90-nav

 echo '===== the five labels this round captured ====='
 for l in tv90-hero tv90-lists-top tv90-lists-cards tv90-search tv90-nav; do
 if [ -s "$dir/shots/$l.png" ]; then echo "-- $l: $(stat -c %s "$dir/shots/$l.png") bytes"; else echo "-- $l: NOT MEASURED, no picture was written"; fi
 done
 echo "-- every fatal line: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -5 | tr '\n' '|' | head -c 400)]"
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 return 0
}
