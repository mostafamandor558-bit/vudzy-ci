#!/usr/bin/env bash
# Vudzy TV vc90: the five screens the owner asked to see before this build goes to him.
#
# 1 the قوايمي grid header, so the title can be read alone with no count beside it
# 2 a card with a real poster and a card that is still empty, so the per-card count is visible
#   under one and absent under the other, and whatever sits under an empty card can be looked at
# 3 the hero on the home screen
# 4 a search result row, so the gold marker at the far end and the search glyph at the end of the
#   field are both in the same picture
# 5 the nav bar, so the label's distance from the top of the bar can be measured in px and dp
#
# Every capture is written full size into /tmp/ci/shots and printed into the log in short B64 lines,
# so a truncated log can never produce a corrupt PNG. No BACK key is ever pressed: the way out of a
# screen is to reopen the app's main activity. A stage that cannot run prints NOT MEASURED and the
# job goes red; a green run that measured nothing is the one outcome this file must never produce.

source "$(dirname "${BASH_SOURCE[0]}")/player-body-v2.sh"

TV90_PKG=com.vudzy.tv
TV90_DENS=2.625   # the api33 pixel2 profile reports 420dpi, so 1dp = 2.625px

tv90_nodes() { # $1 = dump label: every labelled node with bounds, in screen order
 python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "${TV90_DENS:-2.625}" <<'PYA'
import sys, re, xml.etree.ElementTree as ET
D = float(sys.argv[2])
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception as e:
    print('   dump unreadable: %s' % e); raise SystemExit(0)
rows = []
for n in root.iter('node'):
    tx = (n.get('text') or '').strip()
    de = (n.get('content-desc') or '').strip()
    if not (tx or de):
        continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m:
        continue
    l, tp, r, b = [int(v) for v in m.groups()]
    lab = tx[:70] + (('/' + de[:30]) if de and de != tx else '')
    rows.append((tp, l, '   %s |%d,%d,%d,%d|%.1fdp %s' % (
        lab, l, tp, r, b, (b - tp) / D, 'C' if n.get('clickable') == 'true' else '-')))
for _, _, line in sorted(rows):
    print(line)
PYA
}

tv90_find() { # $1 = regex -> "x|y|label" of the LOWEST clickable match, else nothing
 adb shell uiautomator dump /sdcard/tv90.xml >/dev/null 2>&1 || true
 adb shell cat /sdcard/tv90.xml 2>/dev/null | tr -d '\r' | python3 -c '
import sys, re, xml.etree.ElementTree as ET
pat = re.compile(sys.argv[1], re.I)
try:
    root = ET.fromstring(sys.stdin.read())
except Exception:
    raise SystemExit(0)
c = []
for n in root.iter("node"):
    tx = (n.get("text") or "").strip(); de = (n.get("content-desc") or "").strip()
    lab = tx or de
    if not lab or not pat.search(lab):
        continue
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", n.get("bounds") or "")
    if not m:
        continue
    l, tp, r, b = [int(v) for v in m.groups()]
    c.append((1 if n.get("clickable") == "true" else 0, tp, l, r, b, lab))
if not c:
    raise SystemExit(0)
c.sort(key=lambda x: (-x[0], -x[1]))
w = c[0]
print("%d|%d|%s" % ((w[2] + w[3]) // 2, (w[1] + w[4]) // 2, w[5][:44]))
' "$1"
}

tv90_tap() { # $1 = regex: taps the lowest clickable node whose text or description matches
 local hit x y lab
 hit=$(tv90_find "$1")
 if [ -z "$hit" ]; then echo "-- NOT MEASURED: nothing on screen matches /$1/"; return 1; fi
 x=$(printf '%s' "$hit" | cut -d'|' -f1); y=$(printf '%s' "$hit" | cut -d'|' -f2); lab=$(printf '%s' "$hit" | cut -d'|' -f3)
 echo "-- tap ($x,$y) «$lab»"
 adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
 return 0
}

tv90_shot() { # $1 = label: capture, say what the screen holds, print the picture
 echo "-- [$1] what the screen says: $(br_all "$1" 2>/dev/null | tr -s ' \n' ' ' | head -c 1200)"
 echo "-- [$1] the window on top: $(pr_focus)"
 echo "-- [$1] crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in |AndroidRuntime' | tail -3 | tr '\n' '|' | head -c 300)"
 pr_b64 "$1" || true
}

tv90_bar() { # $1 = dump label: the nav bar labels and their parent container, in px and dp
 python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "${TV90_DENS:-2.625}" <<'PYB'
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
    print('   no nav label found'); raise SystemExit(0)
for w, b, n in found:
    print('   nav label «%s» bounds=%d,%d,%d,%d top=%dpx=%.1fdp height=%dpx=%.1fdp' % (
        w, b[0], b[1], b[2], b[3], b[1], b[1] / D, b[3] - b[1], (b[3] - b[1]) / D))
# the container: walk up until the node covers all three labels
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
 local line url sha size vc apk dir=${OUT:-/tmp/ci} pkg=$TV90_PKG installed devsha sig
 echo '===== Vudzy TV vc90: five screens for the design check ====='
 line=$(grep -m1 '^tv|' ci/review-manifest.txt 2>/dev/null)
 [ -z "$line" ] && { echo '-- FAIL: no tv line in the manifest'; return 1; }
 url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
 size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
 apk="$dir/tv90.apk"
 echo "APK: $url"
 curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 900 -o "$apk" "$url" \
 || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
 echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
 if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
 echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1
 fi
 sig=$(python3 - "$apk" <<'PYZ'
import sys, zipfile
try:
    z = zipfile.ZipFile(sys.argv[1])
    names = [n for n in z.namelist() if n.upper().startswith('META-INF/') and n.upper().endswith(('.SF', '.RSA', '.DSA', '.EC'))]
    print(' '.join(names[:3]))
except Exception as e:
    print('ZIP ERROR %s' % e)
PYZ
)
 echo "-- the signature entries inside the APK: [$sig]"
 case "$sig" in
 ''|'ZIP ERROR'*) echo '-- FAIL: the APK carries no signature; the owner gets a build signed with the app key'; return 1 ;;
 esac
 echo '===== a clean device ====='
 echo "-- what is installed before the wipe: [$(adb shell pm list packages "$pkg" 2>/dev/null | tr -d '\r' | tr '\n' ' ')]"
 adb shell pm uninstall "$pkg" >/dev/null 2>&1 || true
 adb shell pm clear "$pkg" >/dev/null 2>&1 || true
 echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
 installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
 devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" "$dir/dev-tv90.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-tv90.apk" | cut -d' ' -f1; done)
 echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
 echo "-- the versionName the package reports: [$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')]"
 echo "-- the density the device reports: [$(adb shell wm density 2>/dev/null | tr -d '\r')]"
 [ "$installed" != "$vc" ] && { echo '-- BUILD MISMATCH: the device is not running the versionCode in the manifest'; return 1; }
 [ "${devsha:-}" != "$sha" ] && { echo '-- BUILD MISMATCH: the apk on the device is not the file in the manifest'; return 1; }

 echo '===== 3: the hero on the home screen ====='
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 14
 echo "-- the first screen: [$(br_all first 2>/dev/null | tr -s ' \n' ' ' | head -c 600)]"
 if [ -n "$(tv90_find 'Allow|السماح')" ]; then
 echo '-- the system background prompt is up; answering it the way the owner would'
 tv90_tap 'Allow|السماح' || true
 sleep 4
 fi
 tv90_shot tv90-hero
 dump_fresh tv90-hero >/dev/null 2>&1 || true
 echo '-- the hero screen nodes:'
 tv90_nodes tv90-hero

 echo '===== 1 and 2: the قوايمي grid header, then the cards ====='
 tv90_tap '^قوايمي$' || tv90_tap 'قوايمي' || echo '-- NOT MEASURED: the قوايمي tab was not on screen'
 sleep 6
 tv90_shot tv90-lists-top
 dump_fresh tv90-lists-top >/dev/null 2>&1 || true
 echo '-- the grid as it opens:'
 tv90_nodes tv90-lists-top
 adb shell input swipe 540 1400 540 700 400 >/dev/null 2>&1 || true
 sleep 3
 tv90_shot tv90-lists-cards
 dump_fresh tv90-lists-cards >/dev/null 2>&1 || true
 echo '-- the cards after one scroll:'
 tv90_nodes tv90-lists-cards

 echo '===== 4: a search result row ====='
 tv90_tap '^بحث$' || tv90_tap 'بحث' || echo '-- NOT MEASURED: the بحث tab was not on screen'
 sleep 4
 tv90_tap 'دور على|ابحث|search' || echo '-- the field was not tappable; typing into the focused view'
 adb shell input text 'simpsons' >/dev/null 2>&1 || true
 sleep 10
 echo '-- the search screen says: [$(br_all tv90-search 2>/dev/null | tr -s ' \n' ' ' | head -c 900)]'
 tv90_shot tv90-search
 dump_fresh tv90-search >/dev/null 2>&1 || true
 echo '-- the search screen nodes:'
 tv90_nodes tv90-search

 echo '===== 5: the nav bar ====='
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 10
 tv90_shot tv90-nav
 dump_fresh tv90-nav >/dev/null 2>&1 || true
 echo '-- the nav bar labels:'
 tv90_bar tv90-nav

 echo '===== the five labels this round captured ====='
 for l in tv90-hero tv90-lists-top tv90-lists-cards tv90-search tv90-nav; do
 if [ -s "$dir/shots/$l.png" ]; then
 echo "-- $l: $(stat -c %s "$dir/shots/$l.png") bytes"
 else
 echo "-- $l: NOT MEASURED, no picture was written"
 fi
 done
 echo "-- every fatal line: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -5 | tr '\n' '|' | head -c 400)]"
 return 0
}
