#!/usr/bin/env bash
# browser vc66 - the two things the last run could not measure: the downloads tab with a real
# download that opens, and whether a second manifest check reaches the server or comes back
# from a cache. Everything below judges from the screen that follows, never from a field value.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=""   # read from the apk in section 1b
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
long_press() { # $1 label, $2 regex -> press and hold the node's own centre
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
tap_tab() { # $1 = name, $2 = regex for the bottom bar, $3 = fallback x
  local lab="TAB-$1" xy
  dump "$lab" >/dev/null 2>&1
  xy=$(python3 - "$OUT/ui/$lab.xml" "$2" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
pat = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 < 1650: continue
    for attr in ('content-desc', 'text'):
        v = re.search(r'\b%s="([^"]*)"' % attr, t)
        if v and v.group(1) and re.search(pat, v.group(1)):
            print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  if [ -n "$xy" ]; then
    echo "-- tab $1 tapped at $xy by its own name"
    adb shell input tap $xy >/dev/null 2>&1
  else
    echo "-- tab $1: no content-desc in the bottom bar; tapping x=$3 y=$TABY"
    adb shell input tap "$3" "$TABY" >/dev/null 2>&1
  fi
  sleep 5
}
bar() {
  dump BAR >/dev/null 2>&1
  echo "-- the bottom bar's own words: [$(grep -ao 'content-desc="[^"]*"' "$OUT/ui/BAR.xml" 2>/dev/null | sed 's/^content-desc="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|')]"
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
echo "-- iptables here: [$(r "iptables -L OUTPUT -n" | head -2 | tr '\n' ' ')]"

say "1: the build - the published vc60, then vc66 over it"
rm -f /tmp/ci/app.apk
for p in 0 1 2 3; do
  ci_fetch "bvc66.part$p" "/tmp/ci/n.part$p" || { echo "-- FAIL: bvc66.part$p did not come down"; exit 1; }
done
cat /tmp/ci/n.part0 /tmp/ci/n.part1 /tmp/ci/n.part2 /tmp/ci/n.part3 > /tmp/ci/app.apk
echo "-- vc66 joined: $(stat -c %s /tmp/ci/app.apk) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)" != "dbf31f7feecfb4fca8b72fbe986cf19bc8a6e43cea25201c489e7be49d325847" ]; then
  echo "-- FAIL: the joined apk is not vc66 (dbf31f7f...5847)"; exit 1
fi

say "1a: the packaging gate"
GATE=0
python3 - /tmp/ci/app.apk <<'PYG'
import sys, zipfile, struct
p = sys.argv[1]
z = zipfile.ZipFile(p)
i = z.getinfo('resources.arsc')
f = open(p, 'rb'); f.seek(i.header_offset); hdr = f.read(30)
nl, el = struct.unpack('<HH', hdr[26:30])
off = i.header_offset + 30 + nl + el
print('-- resources.arsc: compress_type=%d header_offset=%d name_len=%d extra_len=%d data_off=%d data_off%%4=%d size=%d'
      % (i.compress_type, i.header_offset, nl, el, off, off % 4, i.file_size))
bad = (i.compress_type != 0) or (off % 4 != 0)
print('-- the arithmetic says: %s' % ('REJECT PACKAGING' if bad else 'ok'))
raise SystemExit(2 if bad else 0)
PYG
ARITH=$?
ZIP=missing
for cand in "$(command -v zipalign 2>/dev/null)" "$ANDROID_HOME"/build-tools/*/zipalign "$ANDROID_SDK_ROOT"/build-tools/*/zipalign; do
  [ -x "$cand" ] && { ZIP=$cand; break; }
done
if [ "$ZIP" != missing ]; then
  echo "-- zipalign: $ZIP"
  "$ZIP" -c -p -v 4 /tmp/ci/app.apk > /tmp/za.log 2>&1
  ZARC=$?
  echo "-- zipalign -c -p 4 exit: [$ZARC]"
  grep -a 'resources.arsc' /tmp/za.log | head -2 | sed 's/^/   /'
  [ "$ZARC" -eq 0 ] || GATE=1
else
  echo "-- zipalign is not on this runner; the arithmetic decides"
  [ "$ARITH" -eq 0 ] || GATE=1
fi
if [ "$GATE" -ne 0 ]; then echo "-- REJECT PACKAGING: resources.arsc must be stored and 4-byte aligned; no install was attempted"; exit 1; fi
echo "-- the gate passed"

say "1b: the package name, read from the apk itself"
AAPT=""
for cand in "$(command -v aapt 2>/dev/null)" "$ANDROID_HOME"/build-tools/*/aapt "$ANDROID_SDK_ROOT"/build-tools/*/aapt; do
  [ -x "$cand" ] && { AAPT=$cand; break; }
done
PKG=""
if [ -n "$AAPT" ]; then
  echo "-- aapt: $AAPT"
  PKG=$("$AAPT" dump badging /tmp/ci/app.apk 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p")
  echo "-- the badging line: [$("$AAPT" dump badging /tmp/ci/app.apk 2>/dev/null | head -1)]"
else
  PKG=$(python3 - /tmp/ci/app.apk <<'PYG'
import re, sys, zipfile
d = zipfile.ZipFile(sys.argv[1]).read('AndroidManifest.xml').decode('utf-16-le', 'ignore')
c = sorted(set(re.findall(r'[a-z][a-z0-9_]*(?:\.[a-z0-9_]+){2,4}', d)))
c = [x for x in c if not x.startswith(('android.', 'com.google.', 'androidx.', 'schemas.'))]
print(c[0] if c else '')
PYG
)
fi
if [ -z "$PKG" ]; then echo "-- FAIL: the package name could not be read from the apk"; exit 1; fi
echo "-- the package this apk installs as: [$PKG]"

say "1c: it installs, and runs"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- a clean device: the older copy was removed' || echo '-- nothing was installed before'
adb install /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
VC=$(r "dumpsys package $PKG" | grep -aoE 'versionCode=[0-9]+' | head -1)
echo "-- after the install: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
if [ "$VC" != "versionCode=66" ]; then echo "-- FAIL: the install did not land on vc66 (got [$VC])"; exit 1; fi
echo "-- PASS: versionCode=66 is what is installed"
echo "-- grant POST_NOTIFICATIONS: [$(r "pm grant $PKG android.permission.POST_NOTIFICATIONS" 2>&1)]"
r "logcat -c" >/dev/null 2>&1

say "2: it opens"
launch 30
card_gone=0
for i in 1 2 3 4 5 6; do
  dump W0-dlg >/dev/null 2>&1
  if texts W0-dlg | grep -qaE 'خلي التحديثات توصل'; then
    echo "-- the onboarding card is up on pass $i: [$(texts W0-dlg | cut -c1-160)]"
    tap_text W0-dlg 'بعدين|لاحقاً' >/dev/null 2>&1 || tap_text W0-dlg 'Allow|السماح' >/dev/null 2>&1
    sleep 4
    dump W0b-dlg >/dev/null 2>&1
    if texts W0b-dlg | grep -qaE 'خلي التحديثات توصل'; then
      echo "-- it is still up; one BACK"; adb shell input keyevent 4 >/dev/null 2>&1; sleep 3
    else
      card_gone=1; break
    fi
  else
    card_gone=1; break
  fi
done
echo "-- the card is gone: [$card_gone]"
ensure
dump W1-home >/dev/null 2>&1
echo "-- the first screen: [$(texts W1-home | cut -c1-900)]"
shot W1-home
echo "-- the process: [$(alive)]  the foreground: [$(fg)]"
bar

say "3: the tabs it has"
for t in 'الرئيسية' 'التبويبات' 'التحميلات' 'السجل' 'الإعدادات'; do
  dump "W2-$t" >/dev/null 2>&1
  if texts "W2-$t" | grep -qa "$t"; then
    tap_text "W2-$t" "^$t$|$t" >/dev/null 2>&1
    sleep 5
    dump "W3-$t" >/dev/null 2>&1
    echo "-- tab [$t]: [$(texts "W3-$t" | cut -c1-500)]"
    shot "W3-$t"
  else
    echo "-- tab [$t]: not on this screen"
  fi
done

say "4: a real download, from a page that carries file links"
ensure
dump N1-home >/dev/null 2>&1
if tap_edit N1-home >/dev/null 2>&1; then
  sleep 1
  for k in $(seq 1 45); do adb shell input keyevent 67 >/dev/null 2>&1; done
  adb shell input text 'https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-ci/main/dl/index.html' >/dev/null 2>&1
  sleep 3
  dump N1b-typed >/dev/null 2>&1
  echo "-- the field says: [$(python3 - "$OUT/ui/N1b-typed.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    c = re.search(r'\bclass="([^"]*)"', t)
    if c and 'EditText' in c.group(1):
        v = re.search(r'\btext="([^"]*)"', t)
        print(v.group(1) if v else ''); break
PYT
)]"
  adb shell input keyevent 66 >/dev/null 2>&1
  sleep 16
  dump N2-page >/dev/null 2>&1
  echo "-- the rig page: [$(texts N2-page | cut -c1-600)]"
  shot N2-page
  long_press N2-page 'clip\.mp4|pic\.png|note\.txt' || echo '-- the links are not nodes of their own'
  sleep 5
  dump N3-ctx >/dev/null 2>&1
  echo "-- after the press and hold: [$(texts N3-ctx | cut -c1-600)]"
  shot N3-ctx
  tap_text N3-ctx 'تنزيل الرابط|نزّل الرابط|تحميل الرابط|تنزيل الملف|Download link|Download' >/dev/null 2>&1 \
    || echo '-- no download action in what came up'
  sleep 8
  dump N4-after >/dev/null 2>&1
  echo "-- after the download action: [$(texts N4-after | cut -c1-600)]"
  shot N4-after
else
  echo "-- NOT MEASURED: no address field on the home screen"
fi

say "4b: the page menu, if the press and hold found nothing"
ensure
dump N5-src >/dev/null 2>&1
tap_text N5-src '⋮|المزيد|More|القائمة' >/dev/null 2>&1 || echo '-- no page menu by text'
sleep 5
dump N6-menu >/dev/null 2>&1
echo "-- the page menu: [$(texts N6-menu | cut -c1-700)]"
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

say "5: the downloads tab - does the file appear, and does it open"
FOUND=""
for i in 1 2 3 4 5 6 7 8; do
  ensure
  dump "D$i-bar" >/dev/null 2>&1
  tap_text "D$i-bar" 'التحميلات|التنزيلات|Downloads|تنزيلات' >/dev/null 2>&1 || tap_tab dl 'التحميلات|التنزيلات|Downloads' 540 1806 >/dev/null 2>&1
  sleep 8
  dump "D$i-tab" >/dev/null 2>&1
  echo "-- pass $i: [$(texts "D$i-tab" | cut -c1-600)]"
  if texts "D$i-tab" | grep -qaE 'clip\.mp4|pic\.png|note\.txt'; then
    FOUND="D$i-tab"; echo "-- the download is in the tab on pass $i"; shot "D$i-download"; break
  fi
done
if [ -n "$FOUND" ]; then
  sleep 15
  dump D9-settled >/dev/null 2>&1
  echo "-- the row once it has settled: [$(texts D9-settled | cut -c1-600)]"
  shot D9-settled
  tap_text D9-settled 'clip\.mp4|pic\.png|note\.txt' >/dev/null 2>&1 || echo '-- the row would not take a tap'
  sleep 10
  dump O1-open >/dev/null 2>&1
  echo "-- what opened: [$(texts O1-open | cut -c1-700)]"
  echo "-- the foreground now: [$(fg)]"
  shot O1-open
  if tap_text O1-open 'تشغيل|فتح|Open|Play' >/dev/null 2>&1; then
    sleep 10
    dump O2-play >/dev/null 2>&1
    echo "-- after opening it: [$(texts O2-play | cut -c1-600)]"
    echo "-- the foreground: [$(fg)]"
    shot O2-play
  fi
else
  echo "-- NOT MEASURED: no downloaded file appeared in the downloads tab in eight passes"
fi

say "6: the manifest - does a second check reach the server"
UID_APP=$(r "dumpsys package $PKG" | sed -n 's/.*userId=\([0-9]*\).*/\1/p' | head -1)
echo "-- the app's uid: [$UID_APP]"
for h in raw.githubusercontent.com github.com; do
  ip=$(r "ping -c 1 -W 3 $h" | sed -n 's/.*(\([0-9.]*\)).*/\1/p' | head -1)
  echo "-- $h resolves on the device to [$ip]"
  [ -n "$ip" ] && r "iptables -I OUTPUT 1 -d $ip -p tcp --dport 443 -m comment --comment rigman -j ACCEPT" >/dev/null 2>&1
done
r "iptables -I OUTPUT 1 -m owner --uid-owner $UID_APP -p tcp --dport 443 -m comment --comment riguid -j ACCEPT" >/dev/null 2>&1
echo "-- the counting rules:"
r "iptables -L OUTPUT -v -n -x" | grep -a 'rigman\|riguid' | sed 's/^/   /'
cnt() { r "iptables -L OUTPUT -v -n -x" | grep -a 'rigman' | awk '{s+=$1} END {print s+0}'; }
ucnt() { r "iptables -L OUTPUT -v -n -x" | grep -a 'riguid' | awk '{s+=$1} END {print s+0}'; }
adb shell am force-stop $PKG >/dev/null 2>&1; sleep 5
C0=$(cnt); U0=$(ucnt)
echo "-- before the first check: manifest-host packets [$C0]  app https packets [$U0]"
launch 28
C1=$(cnt); U1=$(ucnt)
echo "-- check 1: manifest-host [$((C1-C0))]  app https [$((U1-U0))]"
adb shell am force-stop $PKG >/dev/null 2>&1; sleep 5
launch 28
C2=$(cnt); U2=$(ucnt)
echo "-- check 2: manifest-host [$((C2-C1))]  app https [$((U2-U1))]"
if [ "$((C1-C0))" -gt 0 ] && [ "$((C2-C1))" -gt 0 ]; then
  echo "-- PASS: both checks opened connections to the manifest host; neither came from a cache"
elif [ "$((U1-U0))" -gt 0 ] && [ "$((U2-U1))" -gt 0 ]; then
  echo "-- PART: both checks made https connections, but not to the manifest host this rig guessed"
else
  echo "-- NOT MEASURED: at least one check made no connection at all (manifest-host [$((C1-C0))] then [$((C2-C1))])"
fi

say "6b: the same check with the network off"
ensure
dump S1-settings >/dev/null 2>&1
tap_text S1-settings 'الإعدادات|Settings' >/dev/null 2>&1 || echo '-- no settings tab by text'
sleep 6
dump S2-settings >/dev/null 2>&1
echo "-- the settings screen: [$(texts S2-settings | cut -c1-900)]"
shot S2-settings
tap_text S2-settings 'Check for updates|فحص التحديث|التحقق من التحديثات|تحديث' >/dev/null 2>&1 || echo '-- no update-check control on the settings screen'
sleep 8
dump S3-checked >/dev/null 2>&1
echo "-- with the network on: [$(texts S3-checked | cut -c1-700)]"
shot S3-checked
r "svc wifi disable" >/dev/null 2>&1; r "svc data disable" >/dev/null 2>&1; sleep 6
tap_text S3-checked 'Check for updates|فحص التحديث|التحقق من التحديثات|تحديث' >/dev/null 2>&1 || echo '-- the same control was not on the screen a second time'
sleep 14
dump S4-offline >/dev/null 2>&1
echo "-- with the network off: [$(texts S4-offline | cut -c1-700)]"
shot S4-offline
r "svc wifi enable" >/dev/null 2>&1; r "svc data enable" >/dev/null 2>&1; sleep 5
echo "-- lines that carry cb=: [$(r "logcat -d" | grep -a 'cb=' | head -4 | cut -c1-200 | tr '\n' ' ')]"
echo "-- lines that mention the manifest: [$(r "logcat -d" | grep -aiE 'latest\.json|manifest|update\.json' | head -4 | cut -c1-200 | tr '\n' ' ')]"
for i in 1 2 3; do r "iptables -D OUTPUT -m comment --comment rigman -j ACCEPT" >/dev/null 2>&1; done
r "iptables -D OUTPUT -m comment --comment riguid -j ACCEPT" >/dev/null 2>&1

say "7: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -d -b crash" | grep -a 'Process:' | sed 's/.*Process: //' | tr '\n' ' ')]"
r "logcat -d -b crash" | tail -30 | sed 's/^/   /'

say "8: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
