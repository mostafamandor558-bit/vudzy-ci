#!/usr/bin/env bash
# Shared steps for a TEXTURE review round: take the build named on a manifest line, sign it with a
# throwaway debug key when the builder delivered it unsigned, prove the device is running exactly the
# file this run installed, and capture named screens with their node bounds next to them.
#
# Nothing here fixes an app. The only writes are to the emulator and to /tmp/ci.

source "$(dirname "${BASH_SOURCE[0]}")/player-body-v2.sh"

TX_DENS=2.625   # the review profile reports 420dpi, so 1dp = 2.625px

tx_screen() { # the AVD can boot at another size than the review profile: set it, and say so
 adb shell wm size 1080x1920 >/dev/null 2>&1 || true
 adb shell wm density 420 >/dev/null 2>&1 || true
 sleep 3
 echo "-- the screen this run works at: [$(adb shell wm size 2>/dev/null | tr -d '\r')] [$(adb shell wm density 2>/dev/null | tr -d '\r')]"
}

tx_sign() { # $1 = the file as delivered, $2 = where the installable copy goes
 local in=$1 out=$2 ks=/tmp/ci/harness.keystore za bt
 bt=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
 za=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/zipalign 2>/dev/null | sort -V | tail -1)
 [ -z "$bt" ] && { echo '-- FAIL: apksigner is not in the SDK on this runner'; return 1; }
 if [ ! -f "$ks" ]; then
 keytool -genkeypair -keystore "$ks" -storepass android -keypass android -alias androiddebugkey \
 -dname "CN=Android Debug,O=Android,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 \
 || { echo '-- FAIL: the throwaway key could not be made'; return 1; }
 echo '-- a throwaway debug key was made on the runner, for this install only'
 fi
 echo "-- zipalign: [$("$za" -p 4 -f "$in" /tmp/ci/tx-aligned.apk 2>&1 | tr -d '\r' | tail -1)]"
 echo "-- apksigner: [$("$bt" sign --ks "$ks" --ks-pass pass:android --key-pass pass:android --out "$out" /tmp/ci/tx-aligned.apk 2>&1 | tr -d '\r' | tail -2)]"
 echo "-- the certificate on the installable copy: [$("$bt" verify --print-certs "$out" 2>&1 | tr -d '\r' | grep -m1 -i 'SHA-256 digest')]"
 echo "-- the installable copy: $(stat -c %s "$out") bytes sha256=$(sha256sum "$out" | cut -d' ' -f1)"
}

tx_fetch() { # $1 = label, $2 = url, $3 = sha256 of the file as delivered, $4 = size, $5 = dest
 local label=$1 url=$2 sha=$3 size=$4 out=$5 tag name id
 echo "APK: $url"
 rm -f "$out"
 if ! curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 900 -o "$out" "$url" 2>/tmp/ci/fetch.err; then
 echo "-- the plain fetch did not work: [$(tr -d '\r' < /tmp/ci/fetch.err 2>/dev/null | tail -2)]"
 tag=$(printf '%s' "$url" | sed -n 's|.*/releases/download/\([^/]*\)/.*|\1|p')
 name=$(basename "$url")
 if [ -n "${VUDZY_RW_TOKEN:-}" ] && [ -n "$tag" ]; then
 echo "-- this is an unseen build, so it comes from the private repo: tag=$tag file=$name"
 GH_TOKEN="$VUDZY_RW_TOKEN" gh release download "$tag" --repo mostafamandor558-bit/vudzy-updates \
 --pattern "$name" --output "$out" --clobber 2>&1 | tail -3 || true
 fi
 if [ ! -s "$out" ] && [ -n "${VUDZY_RW_TOKEN:-}" ] && [ -n "$tag" ]; then
 echo "-- gh did not get it either; asking the release API for the asset"
 id=$(curl -s -H "Authorization: Bearer $VUDZY_RW_TOKEN" \
 "https://api.github.com/repos/mostafamandor558-bit/vudzy-updates/releases/tags/$tag" \
 | python3 -c 'import json,sys
try:
    d = json.load(sys.stdin)
except Exception:
    raise SystemExit(0)
print(next((a["id"] for a in d.get("assets", []) if a["name"] == sys.argv[1]), ""))' "$name")
 echo "-- the asset id the API returned: [${id:-none}]"
 if [ -n "$id" ]; then
 curl -fsSL -H "Authorization: Bearer $VUDZY_RW_TOKEN" -H 'Accept: application/octet-stream' \
 --max-time 900 -o "$out" "https://api.github.com/repos/mostafamandor558-bit/vudzy-updates/releases/assets/$id" || true
 fi
 fi
 fi
 if [ ! -s "$out" ]; then echo "-- FAIL[$label]: the APK could not be downloaded from anywhere"; return 1; fi
 echo "-- download: $(stat -c %s "$out") bytes sha256=$(sha256sum "$out" | cut -d' ' -f1) (expected $size / $sha)"
 if [ "$(stat -c %s "$out")" != "$size" ] || [ "$(sha256sum "$out" | cut -d' ' -f1)" != "$sha" ]; then
 echo "-- BUILD MISMATCH[$label]: the file is not the build the manifest names"; return 1
 fi
 echo "-- [$label] the delivered file matches the manifest"
}

tx_install() { # $1 = label, $2 = apk path, $3 = package, $4 = expected versionCode, $5 = sha of the installable copy
 local label=$1 apk=$2 pkg=$3 wantvc=$4 sha=$5 dir=${OUT:-/tmp/ci} installed devsha vn
 echo "-- [$label] what is installed before the wipe: [$(adb shell pm list packages "$pkg" 2>/dev/null | tr -d '\r' | tr '\n' ' ')]"
 adb shell pm uninstall "$pkg" >/dev/null 2>&1 || true
 adb shell pm clear "$pkg" >/dev/null 2>&1 || true
 echo "-- [$label] install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
 installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
 vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
 devsha=''
 local try
 for try in 1 2 3 4; do
  adb wait-for-device >/dev/null 2>&1 || true
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" "$dir/dev-$label.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-$label.apk" | cut -d' ' -f1; done)
  [ -n "$devsha" ] && break
  echo "-- [$label] the device did not answer the apk pull (try $try of 4); waiting for it"
  sleep 4
 done
 echo "-- [$label] BUILD UNDER TEST: $pkg versionCode=${installed:-none} versionName=${vn#versionName=} apk_sha256=${devsha:-none} installed_copy_sha256=$sha manifest_version_code=$wantvc"
 echo "-- [$label] the density the device reports: [$(adb shell wm density 2>/dev/null | tr -d '\r' | tr '\n' ' ')]"
 [ "$installed" != "$wantvc" ] && { echo "-- BUILD MISMATCH[$label]: the device is not running the versionCode the manifest names"; return 1; }
 [ "${devsha:-}" != "$sha" ] && { echo "-- BUILD MISMATCH[$label]: the apk on the device is not the copy this run installed"; return 1; }
 echo "-- [$label] the device is running exactly the copy this run installed"
}

tx_dump() { # $1 = label: write $OUT/ui/$1.xml from a FRESH dump, and say what it holds
 local label=$1 i=0 err out nodes labels
 out="${OUT:-/tmp/ci}/ui/$1.xml"
 mkdir -p "${OUT:-/tmp/ci}/ui"
 rm -f "$out"
 while [ "$i" -lt 5 ]; do
  timeout 25 adb exec-out uiautomator dump /dev/tty 2>/dev/null | sed -n '/<?xml/,/<\/hierarchy>/p' > "$out" || true
  if ! grep -q '<hierarchy' "$out" 2>/dev/null; then
   adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1 || true
   err=$(timeout 25 adb shell uiautomator dump /sdcard/ui.xml 2>&1 | tr -d '\r' | tr '\n' ' ')
   adb pull /sdcard/ui.xml "$out" >/dev/null 2>&1 || true
   grep -q '<hierarchy' "$out" 2>/dev/null || echo "-- the dump on $label did not come back (try $((i + 1)) of 5): [$err]"
  fi
  if grep -q '<hierarchy' "$out" 2>/dev/null; then
   awk '/<[?]xml/{p=1} p{print} /<\/hierarchy>/{if(p) exit}' "$out" > "$out.tmp" 2>/dev/null && mv "$out.tmp" "$out"
   nodes=$(grep -o '<node ' "$out" 2>/dev/null | wc -l)
   labels=$(grep -o 'text="[^"]*"' "$out" 2>/dev/null | grep -vc 'text=""' || true)
   echo "-- dump $label: ${nodes:-0} nodes, ${labels:-0} with text, root $(grep -o 'bounds="\[[0-9]*,[0-9]*\]\[[0-9]*,[0-9]*\]"' "$out" | head -1)"
   echo "-- dump $label first labels: $(grep -o 'text="[^"]*"' "$out" | grep -v 'text=""' | head -3 | tr '\n' ' ')"
   if [ "${labels:-0}" -gt 0 ]; then return 0; fi
   echo "-- the dump on $label came back with no labelled node at all"
  fi
  i=$((i + 1))
  sleep 2
 done
 echo "-- DUMP FAILED on $label: no accessibility tree with a label on it, so nothing on this screen can be measured"
 rm -f "$out"
 return 1
}

tx_nodes() { # $1 = dump label: every labelled node with bounds in px and height in dp
 python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "${TX_DENS:-2.625}" <<'PYA'
import sys, re, xml.etree.ElementTree as ET
D = float(sys.argv[2])
try:
    # the dump arrives as one long line, sometimes with a second copy after the tree; cut it to
    # exactly one document before parsing, or every label search silently matches nothing
    raw = open(sys.argv[1], 'r', encoding='utf-8', errors='replace').read()
    i = raw.find('<?xml')
    if i < 0:
        i = raw.find('<hierarchy')
    j = raw.find('</hierarchy>')
    if j > i >= 0:
        raw = raw[i:j + len('</hierarchy>')]
    root = ET.fromstring(raw)
except Exception as e:
    print('   dump unreadable: %s' % e); raise SystemExit(0)
rows = []
for n in root.iter('node'):
    tx = (n.get('text') or '').strip(); de = (n.get('content-desc') or '').strip()
    if not (tx or de):
        continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m:
        continue
    l, tp, r, b = [int(v) for v in m.groups()]
    lab = tx[:70] + (('/' + de[:30]) if de and de != tx else '')
    rows.append((tp, l, '   %s |%d,%d,%d,%d| h=%dpx=%.1fdp %s' % (
        lab, l, tp, r, b, b - tp, (b - tp) / D, 'C' if n.get('clickable') == 'true' else '-')))
for _, _, line in sorted(rows):
    print(line)
PYA
}

tx_find() { # $1 = regex -> "x|y|label" of the LOWEST clickable match, else nothing
 tx_dump __find >/dev/null 2>&1 || return 0
 python3 - "${OUT:-/tmp/ci}/ui/__find.xml" "$1" <<'PYF'
import sys, re, xml.etree.ElementTree as ET
pat = re.compile(sys.argv[2], re.I)
try:
    # the dump arrives as one long line, sometimes with a second copy after the tree; cut it to
    # exactly one document before parsing, or every label search silently matches nothing
    raw = open(sys.argv[1], 'r', encoding='utf-8', errors='replace').read()
    i = raw.find('<?xml')
    if i < 0:
        i = raw.find('<hierarchy')
    j = raw.find('</hierarchy>')
    if j > i >= 0:
        raw = raw[i:j + len('</hierarchy>')]
    root = ET.fromstring(raw)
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
PYF
}

tx_tap() { # $1 = regex: taps the lowest clickable node whose text or description matches
 local hit x y lab
 hit=$(tx_find "$1")
 if [ -z "$hit" ]; then echo "-- nothing on screen matches /$1/"; return 1; fi
 x=$(printf '%s' "$hit" | cut -d'|' -f1); y=$(printf '%s' "$hit" | cut -d'|' -f2); lab=$(printf '%s' "$hit" | cut -d'|' -f3)
 echo "-- tap ($x,$y) «$lab»"
 adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
 return 0
}

tx_shot() { # $1 = label: capture the picture, dump the screen, say what it holds, print the picture
 shot "$1" >/dev/null 2>&1 || true
 tx_dump "$1" || true
 logdump "$1" >/dev/null 2>&1 || true
 echo "-- [$1] the screen says: $(br_all "$1" 2>/dev/null | tr -s ' \n' ' ' | head -c 1100)"
 echo "-- [$1] the window on top: $(pr_focus)"
 echo "-- [$1] crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -3 | tr '\n' '|' | head -c 300)"
 pr_b64 "$1" || true
}

tx_bottom() { # $1 = dump label: the nodes in the bottom 260px, which is where a bar lives
 python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "${TX_DENS:-2.625}" <<'PYB'
import sys, re, xml.etree.ElementTree as ET
D = float(sys.argv[2])
try:
    # the dump arrives as one long line, sometimes with a second copy after the tree; cut it to
    # exactly one document before parsing, or every label search silently matches nothing
    raw = open(sys.argv[1], 'r', encoding='utf-8', errors='replace').read()
    i = raw.find('<?xml')
    if i < 0:
        i = raw.find('<hierarchy')
    j = raw.find('</hierarchy>')
    if j > i >= 0:
        raw = raw[i:j + len('</hierarchy>')]
    root = ET.fromstring(raw)
except Exception:
    print('   dump unreadable'); raise SystemExit(0)
out = []
for n in root.iter('node'):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m:
        continue
    l, tp, r, b = [int(v) for v in m.groups()]
    if tp < 1660:
        continue
    lab = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    out.append((tp, l, '   %s |%d,%d,%d,%d| h=%dpx=%.1fdp %s' % (
        lab[:40] or '(no label)', l, tp, r, b, b - tp, (b - tp) / D,
        n.get('class', '').split('.')[-1])))
for _, _, line in sorted(out):
    print(line)
PYB
}

tx_pkg() { # $1 = apk path: the package name the file itself declares, not a guess
 local aapt aapt1
 aapt=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -1)
 aapt1=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1)
 if [ -n "$aapt" ]; then "$aapt" dump packagename "$1" 2>/dev/null | tr -d '\r' | head -1; return 0; fi
 if [ -n "$aapt1" ]; then "$aapt1" dump badging "$1" 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p" | head -1; return 0; fi
 return 1
}

tx_bar() { # $1 = dump label, $2... = the nav labels to find: where each label sits and the bar container
 local label=$1; shift
 local labels=""
 for l in "$@"; do labels="$labels '$l'"; done
 python3 - "${OUT:-/tmp/ci}/ui/$label.xml" "${TX_DENS:-2.625}" "$@" <<'PYB'
import sys, re, xml.etree.ElementTree as ET
D = float(sys.argv[2]); want = tuple(sys.argv[3:])
try:
    # the dump arrives as one long line, sometimes with a second copy after the tree; cut it to
    # exactly one document before parsing, or every label search silently matches nothing
    raw = open(sys.argv[1], 'r', encoding='utf-8', errors='replace').read()
    i = raw.find('<?xml')
    if i < 0:
        i = raw.find('<hierarchy')
    j = raw.find('</hierarchy>')
    if j > i >= 0:
        raw = raw[i:j + len('</hierarchy>')]
    root = ET.fromstring(raw)
except Exception:
    print('   dump unreadable: %s' % sys.argv[1]); raise SystemExit(0)
parent = {c: p for p in root.iter('node') for c in p}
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
    print('   none of the nav labels %s is on this screen' % (want,)); raise SystemExit(0)
for w, b, n in found:
    print('   nav label \u00ab%s\u00bb bounds=%d,%d,%d,%d top=%dpx=%.1fdp height=%dpx=%.1fdp centre=%.1fpx=%.1fdp' % (
        w, b[0], b[1], b[2], b[3], b[1], b[1] / D, b[3] - b[1], (b[3] - b[1]) / D, (b[1] + b[3]) / 2, (b[1] + b[3]) / 2 / D))
if len(found) >= 2:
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
            print('   label centre minus container top = %.1fpx = %.1fdp' % ((tp + bo) / 2 - pt, ((tp + bo) / 2 - pt) / D))
            print('   label bottom minus container top = %.1fpx = %.1fdp' % (bo - pt, (bo - pt) / D))
            break
PYB
}

tx_alarm() { # $1 = package: the update alarm this app registered, its type and its period
 local pkg=$1 block n
 n=$(adb shell dumpsys alarm 2>/dev/null | tr -d '\r' | grep -ac "$pkg" || true)
 echo "-- [$pkg] lines in dumpsys alarm that name the package: ${n:-0}"
 echo "-- [$pkg] the alarm receivers the package declares: [$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -aoE '[A-Za-z0-9_.$]*[Aa]larm[A-Za-z0-9_$]*' | sort -u | tr '\n' ' ')]"
 if [ "${n:-0}" = "0" ]; then
  echo "-- [$pkg] NO ALARM: dumpsys alarm names this package nowhere, so the app has no alarm registered at all"
  return 1
 fi
 block=$(adb shell dumpsys alarm 2>/dev/null | tr -d '\r' | grep -a -B4 -A12 "$pkg" | head -70)
 echo "-- [$pkg] the alarm block:"
 printf '%s\n' "$block" | sed 's/^/   /'
 echo "-- [$pkg] parsed: type=[$(printf '%s' "$block" | grep -aoE 'type=[A-Z_]+' | head -1)] period=[$(printf '%s' "$block" | grep -aoE 'repeatInterval=[0-9]+' | head -1)] window=[$(printf '%s' "$block" | grep -aoE 'window=[0-9]+' | head -1)]"
 return 0
}
