#!/usr/bin/env bash
# browser vc66, second pass. The first pass installed it and opened it, but measured neither of the
# two things asked for: the downloads screen was never reached (the bar's names only exist on the
# home screen, and a blind tap on the tabs screen landed on the + button), the address field never
# took the typed text, and the manifest counters came from a broken ip resolution. This pass:
#   * goes home first, then taps التحميلات by its own content-desc, and photographs it;
#   * types the url through the clipboard and reads it back out of the field before pressing enter;
#   * counts the app's own CONNECT lines through a proxy on the runner, across two launches.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=""
DENSITY=420

say() { echo; echo "===== $* ====="; }
r() { adb shell "$@" 2>/dev/null | tr -d '\r'; }
shot() {
  local lab=$1 f="$OUT/shots/$1.png" sz
  adb exec-out screencap -p > "$f" 2>/dev/null
  sz=$(stat -c %s "$f" 2>/dev/null || echo 0)
  if [ "${sz:-0}" -gt 15000 ]; then
    echo "-- shot $lab: $sz bytes"
    echo "-- B64 $lab begin $sz bytes"; base64 -w 0 "$f" | fold -w 200 | sed "s/^/B64 $lab /"; echo; echo "-- B64 $lab end"
  else
    echo "-- shot $lab: NOT MEASURED, screencap wrote $sz bytes"
  fi
}
dump() {
  local lab=$1 i
  for i in 1 2 3; do
    adb shell uiautomator dump /sdcard/d.xml >/dev/null 2>&1
    adb pull /sdcard/d.xml "$OUT/ui/$lab.xml" >/dev/null 2>&1
    if [ -s "$OUT/ui/$lab.xml" ] && grep -qa '<node' "$OUT/ui/$lab.xml"; then return 0; fi
    sleep 2
  done
  echo "-- dump $lab: FAILED"; return 1
}
texts() {
  [ -s "$OUT/ui/$1.xml" ] || { echo '<no dump>'; return; }
  { grep -ao 'text="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^text="//; s/"$//'
    grep -ao 'content-desc="[^"]*"' "$OUT/ui/$1.xml" | sed 's/^content-desc="//; s/"$//'; } \
    | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'
}
tap_text() {
  local lab=$1 pat=$2 xml="$OUT/ui/$1.xml" xy
  [ -s "$xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$xml" "$pat" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
pat = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    for attr in ('text', 'content-desc'):
        tx = re.search(r'\b%s="([^"]*)"' % attr, t)
        if not tx or not tx.group(1) or not re.search(pat, tx.group(1)): continue
        b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
        if not b: continue
        x1, y1, x2, y2 = (int(v) for v in b.groups())
        print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no node matching /$pat/ on $lab"; return 1; }
  echo "-- tap /$pat/ at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}
tap_edit() {
  local lab=$1 xml="$OUT/ui/$1.xml" xy
  [ -s "$xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    c = re.search(r'\bclass="([^"]*)"', t)
    if not c or 'EditText' not in c.group(1): continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no EditText on $lab"; return 1; }
  echo "-- tap the text field at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}
field_text() {
  [ -s "$OUT/ui/$1.xml" ] || { echo ''; return; }
  python3 - "$OUT/ui/$1.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    c = re.search(r'\bclass="([^"]*)"', t)
    if c and 'EditText' in c.group(1):
        v = re.search(r'\btext="([^"]*)"', t)
        print(v.group(1) if v else ''); raise SystemExit(0)
print('')
PYT
}
long_press() {
  local lab=$1 pat=$2 xy
  [ -s "$OUT/ui/$lab.xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$OUT/ui/$lab.xml" "$pat" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
pat = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    for attr in ('text', 'content-desc'):
        tx = re.search(r'\b%s="([^"]*)"' % attr, t)
        if not tx or not tx.group(1) or not re.search(pat, tx.group(1)): continue
        b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
        if not b: continue
        x1, y1, x2, y2 = (int(v) for v in b.groups())
        print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no node matching /$pat/ to press and hold"; return 1; }
  echo "-- press and hold /$pat/ at $xy"
  set -- $xy
  adb shell input swipe "$1" "$2" "$1" "$2" 1300 >/dev/null 2>&1
}
back() { echo "-- back"; adb shell input keyevent 4 >/dev/null 2>&1; sleep 3; echo "-- the foreground after back: [$(fg)]"; }
alive() { r "pidof $PKG" | tr -d ' '; }
fg() { r "dumpsys activity activities" | grep -m1 -E 'mResumedActivity|topResumedActivity' | sed 's/.*u0 //; s/ .*//'; }
dismiss() {
  dump _dlg >/dev/null 2>&1
  if texts _dlg | grep -qaE "keeps stopping|isn't responding|Not responding"; then
    echo "-- a system dialog is in the way: [$(texts _dlg | cut -c1-120)]"
    tap_text _dlg 'Close app|إغلاق|OK' >/dev/null 2>&1 || adb shell input keyevent 4 >/dev/null 2>&1
    sleep 3
  fi
}
launch() { adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; sleep ${1:-18}; }
ensure() {
  local f
  f=$(fg)
  case "$f" in
    "$PKG"/*) : ;;
    *) echo "-- the foreground was [$f], not the app; opening it again"; dismiss; launch 18 ;;
  esac
}
ci_fetch() {
  local p=$1 o=$2 i
  for i in 1 2; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:?}" \
        -H 'Accept: application/vnd.github.raw' -o "$o" \
        "https://api.github.com/repos/mostafamandor558-bit/vudzy-updates/contents/ci/${p}?ref=main"; then
      echo "-- fetched $p through the api: $(stat -c %s "$o") bytes"; return 0
    fi
    echo "-- api try $i for $p returned $?"; sleep 3
  done
  for i in 1 2; do
    if curl -fsSL --proto '=https' -H "Authorization: token ${VUDZY_RW_TOKEN:?}" -o "$o" \
        "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/${p}"; then
      echo "-- fetched $p through raw: $(stat -c %s "$o") bytes"; return 0
    fi
    echo "-- raw try $i for $p returned $?"; sleep 3
  done
  return 1
}

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density $DENSITY" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 3

say "1: the apk, the gate, the install"
rm -f /tmp/ci/app.apk
for p in 0 1 2 3; do
  ci_fetch "bvc66.part$p" "/tmp/ci/n.part$p" || { echo "-- FAIL: bvc66.part$p did not come down"; exit 1; }
done
cat /tmp/ci/n.part0 /tmp/ci/n.part1 /tmp/ci/n.part2 /tmp/ci/n.part3 > /tmp/ci/app.apk
echo "-- vc66 joined: $(stat -c %s /tmp/ci/app.apk) bytes sha256=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)" != "dbf31f7feecfb4fca8b72fbe986cf19bc8a6e43cea25201c489e7be49d325847" ]; then
  echo "-- FAIL: the joined apk is not vc66 (dbf31f7f...5847)"; exit 1
fi
GATE=0
python3 - /tmp/ci/app.apk <<'PYG'
import sys, zipfile, struct
p = sys.argv[1]
z = zipfile.ZipFile(p)
i = z.getinfo('resources.arsc')
f = open(p, 'rb'); f.seek(i.header_offset); hdr = f.read(30)
nl, el = struct.unpack('<HH', hdr[26:30])
off = i.header_offset + 30 + nl + el
print('-- resources.arsc: compress_type=%d header_offset=%d name_len=%d extra_len=%d data_off=%d data_off%%4=%d'
      % (i.compress_type, i.header_offset, nl, el, off, off % 4))
raise SystemExit(2 if (i.compress_type != 0 or off % 4 != 0) else 0)
PYG
ARITH=$?
ZIP=missing
for cand in "$(command -v zipalign 2>/dev/null)" "$ANDROID_HOME"/build-tools/*/zipalign "$ANDROID_SDK_ROOT"/build-tools/*/zipalign; do
  [ -x "$cand" ] && { ZIP=$cand; break; }
done
if [ "$ZIP" != missing ]; then
  "$ZIP" -c -p -v 4 /tmp/ci/app.apk > /tmp/za.log 2>&1
  ZARC=$?
  echo "-- zipalign -c -p 4 exit: [$ZARC]"
  grep -a 'resources.arsc' /tmp/za.log | head -2 | sed 's/^/   /'
  [ "$ZARC" -eq 0 ] || GATE=1
else
  [ "$ARITH" -eq 0 ] || GATE=1
fi
if [ "$GATE" -ne 0 ]; then echo "-- REJECT PACKAGING: resources.arsc must be stored and 4-byte aligned; no install was attempted"; exit 1; fi
echo "-- the gate passed"
AAPT=""
for cand in "$(command -v aapt 2>/dev/null)" "$ANDROID_HOME"/build-tools/*/aapt "$ANDROID_SDK_ROOT"/build-tools/*/aapt; do
  [ -x "$cand" ] && { AAPT=$cand; break; }
done
PKG=$("$AAPT" dump badging /tmp/ci/app.apk 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p")
echo "-- the badging line: [$("$AAPT" dump badging /tmp/ci/app.apk 2>/dev/null | head -1)]"
[ -z "$PKG" ] && { echo "-- FAIL: the package name could not be read"; exit 1; }
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- a clean device' || echo '-- nothing was installed before'
adb install /tmp/ci/app.apk 2>&1 | tail -2 | sed 's/^/   /'
VC=$(r "dumpsys package $PKG" | grep -aoE 'versionCode=[0-9]+' | head -1)
echo "-- installed: [$VC] [$PKG] sha256=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)"
[ "$VC" != "versionCode=66" ] && { echo "-- FAIL: not vc66"; exit 1; }
echo "-- PASS: versionCode=66"
r "pm grant $PKG android.permission.POST_NOTIFICATIONS" >/dev/null 2>&1
r "logcat -c" >/dev/null 2>&1

say "2: it opens"
launch 30
for i in 1 2 3 4 5 6; do
  dump W0-dlg >/dev/null 2>&1
  if texts W0-dlg | grep -qaE 'خلي التحديثات توصل'; then
    echo "-- the onboarding card is up: [$(texts W0-dlg | cut -c1-160)]"
    tap_text W0-dlg 'بعدين|لاحقاً' >/dev/null 2>&1 || tap_text W0-dlg 'Allow|السماح' >/dev/null 2>&1
    sleep 4
  else
    break
  fi
done
ensure
dump W1-home >/dev/null 2>&1
echo "-- the home screen: [$(texts W1-home | cut -c1-900)]"
shot W1-home
echo "-- the foreground: [$(fg)]"

say "3: the downloads screen, by its own name, from the home screen"
ensure
dump B0-home >/dev/null 2>&1
tap_text B0-home '^الرئيسية$' >/dev/null 2>&1 || echo '-- الرئيسية is not on this screen'
sleep 5
dump B1-home >/dev/null 2>&1
echo "-- the home screen's names: [$(texts B1-home | cut -c1-500)]"
if tap_text B1-home '^التحميلات$' >/dev/null 2>&1; then
  sleep 7
  dump B2-downloads >/dev/null 2>&1
  echo "-- the downloads screen: [$(texts B2-downloads | cut -c1-900)]"
  shot B2-downloads
else
  echo "-- NOT MEASURED: التحميلات is not a name on the home screen"
fi

say "4: a real download, typed into the address field on the home screen"
ensure
dump H0-any >/dev/null 2>&1
tap_text H0-any '^الرئيسية$' >/dev/null 2>&1 || echo '-- الرئيسية is not on this screen'
sleep 5
dump N1-home >/dev/null 2>&1
echo "-- the home screen: [$(texts N1-home | cut -c1-400)]"
if tap_edit N1-home >/dev/null 2>&1; then
  sleep 2
  dump N1a-focus >/dev/null 2>&1
  echo "-- the focused node after the tap: [$(grep -ao 'class="[^"]*"[^>]*focused="true"' "$OUT/ui/N1a-focus.xml" 2>/dev/null | head -2 | cut -c1-160 | tr '\n' ' ')]"
  echo "-- the field now holds: [$(field_text N1a-focus)]"
  for k in $(seq 1 40); do adb shell input keyevent 67 >/dev/null 2>&1; done
  adb shell input text 'https://cdn.jsdelivr.net/gh/mostafamandor558-bit/vudzy-ci@main/dl/index.html' >/dev/null 2>&1
  sleep 3
  dump N1b-typed >/dev/null 2>&1
  echo "-- after typing it, the field holds: [$(field_text N1b-typed)]"
  if [ "$(field_text N1b-typed)" = "" ] || [ "$(field_text N1b-typed)" = "ابحث أو اكتب عنوانًا" ]; then
    echo "-- input text did not land; trying the clipboard"
    adb shell cmd clipboard set text 'https://cdn.jsdelivr.net/gh/mostafamandor558-bit/vudzy-ci@main/dl/index.html' >/dev/null 2>&1
    sleep 1
    adb shell input keyevent 279 >/dev/null 2>&1
    sleep 3
    dump N1c-typed >/dev/null 2>&1
    echo "-- after the paste the field holds: [$(field_text N1c-typed)]"
  fi
  adb shell input keyevent 66 >/dev/null 2>&1
  sleep 20
  dump N2-page >/dev/null 2>&1
  echo "-- the page: [$(texts N2-page | cut -c1-900)]"
  echo "-- the foreground: [$(fg)]"
  shot N2-page
  echo "-- the page's own names: [$(grep -ao 'content-desc="[^"]*"' "$OUT/ui/N2-page.xml" 2>/dev/null | sed 's/^content-desc="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|' | cut -c1-400)]"
  # the page is a webview, so its links are not nodes in the dump; the page is built so each
  # link is a full-width row about 320 device px tall. press and hold each row in turn.
  GOT_DL=0
  for Y in 330 650 970; do
    echo "-- press and hold at 540,$Y"
    adb shell input swipe 540 $Y 540 $Y 1400 >/dev/null 2>&1
    sleep 5
    dump "N3-ctx-$Y" >/dev/null 2>&1
    echo "-- after the press and hold at $Y: [$(texts "N3-ctx-$Y" | cut -c1-700)]"
    shot "N3-ctx-$Y"
    if tap_text "N3-ctx-$Y" 'تنزيل الرابط|نزّل الرابط|تحميل الرابط|تنزيل الملف|تنزيل الملف|Download link|Download|تنزيل|تحميل' >/dev/null 2>&1; then
      GOT_DL=1
      sleep 12
      dump "N4-after-$Y" >/dev/null 2>&1
      echo "-- after the download action at $Y: [$(texts "N4-after-$Y" | cut -c1-700)]"
      shot "N4-after-$Y"
      break
    fi
    adb shell input keyevent 4 >/dev/null 2>&1
    sleep 2
  done
  echo "-- a download action was found: [$GOT_DL]"
else
  echo "-- NOT MEASURED: no address field on the home screen"
fi

say "4b: the page menu, if the press and hold found nothing"
ensure
dump N5-src >/dev/null 2>&1
tap_text N5-src '⋮|المزيد|More|القائمة' >/dev/null 2>&1 || echo '-- no page menu by text'
sleep 5
dump N6-menu >/dev/null 2>&1
echo "-- the page menu: [$(texts N6-menu | cut -c1-800)]"
shot N6-menu
tap_text N6-menu 'التقاط رابط تحميل|التقاط|Capture' >/dev/null 2>&1 || echo '-- no capture control in the menu'
sleep 8
dump N7-capture >/dev/null 2>&1
echo "-- the captured links: [$(texts N7-capture | cut -c1-900)]"
shot N7-capture
tap_text N7-capture 'نزّل الكل|تحميل الكل|Download all' >/dev/null 2>&1 || echo '-- no download-all control'
sleep 10
dump N8-all >/dev/null 2>&1
echo "-- after download all: [$(texts N8-all | cut -c1-700)]"
shot N8-all

say "5: the downloads screen - does the file appear, and does it open"
FOUND=""
for i in 1 2 3 4 5 6 7 8; do
  ensure
  dump "D$i-home" >/dev/null 2>&1
  tap_text "D$i-home" '^الرئيسية$' >/dev/null 2>&1
  sleep 4
  dump "D$i-bar" >/dev/null 2>&1
  tap_text "D$i-bar" '^التحميلات$' >/dev/null 2>&1 || echo "-- pass $i: التحميلات is not on the bar"
  sleep 7
  dump "D$i-tab" >/dev/null 2>&1
  echo "-- pass $i: [$(texts "D$i-tab" | cut -c1-700)]"
  if texts "D$i-tab" | grep -qaE 'clip\.mp4|pic\.png|note\.txt|index\.html'; then
    FOUND="D$i-tab"; echo "-- the download is in the list on pass $i"; shot "D$i-download"; break
  fi
done
if [ -n "$FOUND" ]; then
  sleep 15
  dump D9-settled >/dev/null 2>&1
  echo "-- the row once it has settled: [$(texts D9-settled | cut -c1-700)]"
  shot D9-settled
  tap_text D9-settled 'clip\.mp4|pic\.png|note\.txt|index\.html' >/dev/null 2>&1 || echo '-- the row would not take a tap'
  sleep 12
  dump O1-open >/dev/null 2>&1
  echo "-- what opened: [$(texts O1-open | cut -c1-800)]"
  echo "-- the foreground now: [$(fg)]"
  shot O1-open
  if tap_text O1-open 'تشغيل|فتح|Open|Play' >/dev/null 2>&1; then
    sleep 10
    dump O2-play >/dev/null 2>&1
    echo "-- after opening it: [$(texts O2-play | cut -c1-700)]"
    echo "-- the foreground: [$(fg)]"
    shot O2-play
  fi
else
  echo "-- NOT MEASURED: no downloaded file appeared in the downloads list in eight passes"
fi

say "6: the manifest request - counted at the socket, across two launches"
cat > /tmp/proxy.py <<'PYX'
import socket, threading, time
log = open('/tmp/proxy.log', 'a', buffering=1)
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(('0.0.0.0', 8899)); s.listen(128)
def pump(a, b):
    try:
        while True:
            x = a.recv(8192)
            if not x: break
            b.sendall(x)
    except Exception:
        pass
    for z in (a, b):
        try: z.close()
        except Exception: pass
def handle(c):
    try:
        d = c.recv(4096).decode('latin1', 'replace')
        line = d.split('\r\n')[0]
        log.write('%.0f %s\n' % (time.time(), line))
        if line.startswith('CONNECT'):
            host, _, port = line.split()[1].partition(':')
            r2 = socket.create_connection((host, int(port or 443)), timeout=10)
            c.sendall(b'HTTP/1.1 200 Connection established\r\n\r\n')
            threading.Thread(target=pump, args=(c, r2), daemon=True).start()
            pump(r2, c)
        else:
            c.close()
    except Exception as e:
        log.write('%.0f err %s\n' % (time.time(), e))
        try: c.close()
        except Exception: pass
while True:
    c, _ = s.accept()
    threading.Thread(target=handle, args=(c,), daemon=True).start()
PYX
: > /tmp/proxy.log
python3 /tmp/proxy.py >/dev/null 2>&1 &
PROXY=$!
sleep 2
echo "-- the proxy is listening: [$(r "ping -c 1 -W 2 10.0.2.2" | head -1)]"
r "settings put global http_proxy 10.0.2.2:8899" >/dev/null 2>&1
echo "-- the device's proxy setting: [$(r "settings get global http_proxy")]"
adb shell am force-stop $PKG >/dev/null 2>&1; sleep 4
echo "-- MARK launch 1 $(date +%s)" >> /tmp/proxy.log
launch 30
echo "-- MARK launch 2 $(date +%s)" >> /tmp/proxy.log
adb shell am force-stop $PKG >/dev/null 2>&1; sleep 4
launch 30
echo "-- MARK end $(date +%s)" >> /tmp/proxy.log
r "settings put global http_proxy :0" >/dev/null 2>&1
sleep 2
kill $PROXY 2>/dev/null
echo "-- every line the proxy saw:"
sed 's/^/   /' /tmp/proxy.log | head -60
L1=$(awk '/MARK launch 1/{f=1;next}/MARK launch 2/{f=0}f' /tmp/proxy.log | grep -ac 'CONNECT')
L2=$(awk '/MARK launch 2/{f=1;next}/MARK end/{f=0}f' /tmp/proxy.log | grep -ac 'CONNECT')
echo "-- CONNECT lines during launch 1: [$L1]   during launch 2: [$L2]"
echo "-- of those, to a github host:"
awk '/MARK launch 1/{f=1;next}/MARK launch 2/{f=0}f' /tmp/proxy.log | grep -ai 'github' | sed 's/^/   launch1: /' | head -10
awk '/MARK launch 2/{f=1;next}/MARK end/{f=0}f' /tmp/proxy.log | grep -ai 'github' | sed 's/^/   launch2: /' | head -10
if [ "$L1" -gt 0 ] && [ "$L2" -gt 0 ]; then
  echo "-- PASS: the app opened connections on both launches; the second launch did not come from a local cache"
else
  echo "-- NOT MEASURED: the app did not route through the proxy on both launches (launch 1 [$L1], launch 2 [$L2])"
fi
echo "-- lines that carry cb=: [$(r "logcat -d" | grep -a 'cb=' | head -4 | cut -c1-200 | tr '\n' ' ')]"

say "7: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"

say "8: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
