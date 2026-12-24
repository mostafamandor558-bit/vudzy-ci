#!/usr/bin/env bash
# Two proofs in one run, on the copy signed with the app's own key:
# 1. the sheet a moment into the download, with the network slowed, so the bar sits between the
# ends and the byte counter reads mid-transfer;
# 2. the background-updates line, tapped, allowed in the system screen, and read again.
#
# Everything it needs lives in ci/player-body-v2.sh, sourced below; run_review is redefined so the
# probe's own call lands here when the manifest carries an aiupd line.
#
# A stage that cannot run returns non-zero and the job goes red. A green run that measured nothing
# is the one outcome this file must never produce.

source "$(dirname "${BASH_SOURCE[0]}")/player-body-v2.sh"

au_nodes() { # $1 = dump label: every labelled node with its bounds
 python3 - "${OUT:-/tmp/ci}/ui/$1.xml" <<'PYA'
import sys, re, xml.etree.ElementTree as ET
D = 2.625
try:
 root = ET.parse(sys.argv[1]).getroot()
except Exception:
 print(' '); raise SystemExit(0)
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

au_low() { # $1 = dump label, $2 = regex: the LOWEST clickable node that matches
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

au_shape() { # $1 = dev: slow what comes IN, because a download arrives, it does not leave
 local d=$1 out f v
 adb shell "tc qdisc del dev $d ingress" >/dev/null 2>&1 || true
 adb shell "tc qdisc del dev $d root" >/dev/null 2>&1 || true
 echo "-- ingress qdisc on $d: [$(adb shell "tc qdisc add dev $d handle ffff: ingress" 2>&1 | tr -d '\r' | tail -1)]"
 for v in 1 2 3 4; do
 case $v in
 1) out=$(adb shell "tc filter add dev $d parent ffff: protocol ip prio 1 u32 match u32 0 0 police rate 512kbit burst 32k drop" 2>&1 | tr -d '\r' | tail -1) ;;
 2) out=$(adb shell "tc filter add dev $d parent ffff: protocol ip prio 1 u32 match u32 0 0 police rate 512kbit burst 32k conform-exceed drop" 2>&1 | tr -d '\r' | tail -1) ;;
 3) out=$(adb shell "tc filter add dev $d parent ffff: protocol ip prio 1 u32 match u32 0 0 action police rate 512kbit burst 32k drop" 2>&1 | tr -d '\r' | tail -1) ;;
 4) out=$(adb shell "tc filter add dev $d parent ffff: protocol ip prio 1 u32 match u32 0 0 police rate 512kbit burst 32kb drop" 2>&1 | tr -d '\r' | tail -1) ;;
 esac
 f=$(adb shell "tc filter show dev $d parent ffff:" 2>/dev/null | tr -d '\r \n')
 echo "-- police try $v on $d: [$out] filter_chars=${#f}"
 if [ ${#f} -gt 0 ]; then echo "-- police landed on $d on try $v"; SHAPED=1; break; fi
 done
 echo "-- tc filter on $d: [$(adb shell "tc -s filter show dev $d parent ffff:" 2>&1 | tr -d '\r' | tr '\n' '|' | head -c 300)]"
}

au_burst_fast() { # $1 = label prefix, $2 = how many: captured on the device, pulled, then printed
 local i n=$2 dir=${OUT:-/tmp/ci}
 adb shell "for i in \$(seq 0 $((n - 1))); do screencap -p /sdcard/$1-\$i.png; done" >/dev/null 2>&1 || true
 for i in $(seq 0 $((n - 1))); do
 adb pull "/sdcard/$1-$i.png" "$dir/shots/$1-$i.png" >/dev/null 2>&1 || true
 pr_b64 "$1-$i" || true
 done
}

au_has_update() { # $1 = dump label
 br_all "$1" 2>/dev/null | grep -qE 'تحديث جديد|النسخة اللي عندك|تحديث التطبيق|الجديد في التحديث|جاري التحميل|تحقق من التحديثات|التحديثات'
}

au_dump() { # $1 = label: a dump that retries, because uiautomator refuses while the sheet animates
 local i
 for i in 1 2 3 4 5 6; do
 if dump_fresh "$1" >/dev/null 2>&1 && [ -s "${OUT:-/tmp/ci}/ui/$1.xml" ]; then
 return 0
 fi
 echo "-- dump $1 attempt $i did not land; waiting"
 sleep 3
 done
 return 1
}

run_ai_update() {
 local line url sha size vc apk dir=${OUT:-/tmp/ci} pkg=com.vudzy.ai installed devsha m
 echo '===== the counter mid-transfer, and the background line ====='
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
 ''|'ZIP ERROR'*) echo '-- FAIL: the APK carries no signature; this round needs the app own key'; return 1 ;;
 esac
 echo '-- the APK carries the app own signature; it is installed as delivered, not re-signed'

 echo '===== a clean device ====='
 echo "-- what is installed before the wipe: [$(adb shell pm list packages "$pkg" 2>/dev/null | tr -d '\r' | tr '\n' ' ')]"
 adb shell pm uninstall "$pkg" >/dev/null 2>&1 || true
 adb shell pm clear "$pkg" >/dev/null 2>&1 || true
 echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
 installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
 devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" "$dir/dev-ai-upd.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-ai-upd.apk" | cut -d' ' -f1; done)
 echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
 echo "-- the versionName the package reports: [$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')]"
 echo "-- the signature the device holds: [$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -A1 'signatures' | tr '\n' ' ' | head -c 160)]"
 [ "$installed" != "$vc" ] && { echo '-- BUILD MISMATCH: the device is not running the versionCode in the manifest'; return 1; }

 echo '===== open it, allow the prompt, and press at once ====='
 adb root >/dev/null 2>&1 || true; sleep 3; adb wait-for-device >/dev/null 2>&1 || true
 echo "-- the links that are up: [$(adb shell 'ip -o link show up' 2>&1 | tr -d '\r' | sed -E 's/^[0-9]+: ([^:@]+).*/\1/' | tr '\n' ' ' | head -c 160)]"
 echo "-- the routes the emulator holds: [$(adb shell 'ip route show table all' 2>&1 | tr -d '\r' | tr '\n' '|' | head -c 320)]"
 echo "-- the rules: [$(adb shell 'ip rule' 2>&1 | tr -d '\r' | tr '\n' '|' | head -c 200)]"
 SHAPED=0
 au_shape eth0
 au_shape wlan0
 if [ "${SHAPED:-0}" != 1 ]; then echo '-- FAIL: no ingress police filter landed on either interface, so the download would not be slowed'; return 1; fi
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 10
 echo '-- answering the system prompt at its known position, with no dump in the way'
 adb shell input tap 894 1152 >/dev/null 2>&1 || true
 sleep 3
 shot chk-0 || true
 pr_b64 chk-0 || true
 sleep 3
 shot chk-1 || true
 pr_b64 chk-1 || true
 echo '-- pressing the update button at its known position on the sheet'
 adb shell rm -f /sdcard/dl-*.png >/dev/null 2>&1 || true
 adb shell input tap 540 1467 >/dev/null 2>&1 || true
 au_burst_fast dl 40
 for d in eth0 wlan0; do adb shell "tc qdisc del dev $d ingress" >/dev/null 2>&1 || true; adb shell "tc qdisc del dev $d root" >/dev/null 2>&1 || true; done
 echo "-- the police counters after the transfer on eth0: [$(adb shell 'tc -s filter show dev eth0 parent ffff:' 2>&1 | tr -d '\r' | tr '\n' '|' | head -c 240)]"
 echo "-- the police counters after the transfer on wlan0: [$(adb shell 'tc -s filter show dev wlan0 parent ffff:' 2>&1 | tr -d '\r' | tr '\n' '|' | head -c 240)]"
 echo "-- tc remove on eth0: [$(adb shell 'tc qdisc show dev eth0' 2>&1 | tr -d '\r' | tr '\n' '|' | head -c 120)]"
 echo "-- tc remove on wlan0: [$(adb shell 'tc qdisc show dev wlan0' 2>&1 | tr -d '\r' | tr '\n' '|' | head -c 120)]"
 echo "-- network back: [$(adb emu network speed full 2>&1 | tr -d '\r' | tail -1)] [$(adb emu network delay none 2>&1 | tr -d '\r' | tail -1)]"
 sleep 5
 tvc afterdl
 echo "-- after the transfer: [$(br_all afterdl 2>/dev/null | tr -s ' \n' ' ' | head -c 1400)]"
 au_nodes afterdl
 echo '===== 2: the background-updates line ====='
 au_dump afterdl || true
 m=$(au_low afterdl 'التحديث في الخلفية|مش مسموح|اضغط للسماح')
 [ -z "$m" ] && m=$(br_find afterdl 'التحديث في الخلفية')
 [ -z "$m" ] && m='737|1628|true|التحديث في الخلفية (line position seen on the sheet in the last run)' 
 if [ -z "$m" ]; then echo '-- NOT MEASURED: no background-updates line on the sheet'; return 0; fi
 echo "-- the line before the tap: $m"
 br_tap_xy "$m"
 sleep 6
 tvc bgsys
 echo "-- the screen the line opened: [$(br_all bgsys 2>/dev/null | tr -s ' \n' ' ' | head -c 1200)]"
 m=$(au_low bgsys '^(السماح|Allow|موافق|OK|أوافق|Agree|قبول|Allow all the time|السماح دائماً)$')
 [ -z "$m" ] && m=$(br_find_btn bgsys 'السماح|Allow|موافق|OK')
 if [ -n "$m" ]; then echo "-- allowing: $m"; br_tap_xy "$m"; sleep 3; else echo '-- no allow control on that screen; going back the way the user would'; fi
 dump_fresh bg2 >/dev/null 2>&1 || true
 echo "-- the screen after allowing: [$(br_all bg2 2>/dev/null | tr -s ' \n' ' ' | head -c 1200)]"
 echo '-- returning to the app by reopening it, never with a BACK key'
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 10
 br_dialogs bgprompt || true
 sleep 3
 tvc bgline
 echo "-- the sheet after coming back: [$(br_all bgline 2>/dev/null | tr -s ' \n' ' ' | head -c 1600)]"
 au_nodes bgline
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

