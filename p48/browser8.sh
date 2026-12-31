#!/usr/bin/env bash
# vudzy-cinema 1.0.0 (build 5c6045bf), third pass. The bottom bar carries a content-desc on every icon,
# so each tab is tapped by its own name. The app is brought back whenever the foreground is not the app:
# a BACK at the root closes the activity while the process stays alive, so pidof is not the test.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.cinema
TABY=1806
TX_HOME=134
TX_SEARCH=403
TX_LIST=669
TX_SET=940
FIELD_Y=270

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
back() {
  echo "-- back"
  adb shell input keyevent 4 >/dev/null 2>&1
  sleep 3
  echo "-- the foreground after back: [$(fg)]"
}
alive() { r "pidof $PKG" | tr -d ' '; }
fg() { r "dumpsys activity activities" | grep -m1 'mResumedActivity' | sed 's/.*u0 //; s/ .*//'; }
dismiss() {
  dump _dlg >/dev/null 2>&1
  if texts _dlg | grep -qaE "keeps stopping|isn't responding|Not responding"; then
    echo "-- a system dialog is in the way: [$(texts _dlg | cut -c1-120)]"
    tap_text _dlg 'Close app|إغلاق|OK' >/dev/null 2>&1 || adb shell input keyevent 4 >/dev/null 2>&1
    sleep 3
  fi
}
watch() {
  local lab=$1
  [ -z "$(alive)" ] && echo "-- the app is NOT running after $lab"
  if [ -s "$OUT/ui/$lab.xml" ] && texts "$lab" | grep -qa "isn't responding\|keeps stopping"; then
    echo "-- a system dialog is up on $lab: [$(texts "$lab" | cut -c1-160)]"
  fi
}
launch() {
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep ${1:-18}
}
ensure() {
  local f
  f=$(fg)
  case "$f" in
    "$PKG"/*) : ;;
    *) echo "-- the foreground was [$f], not the app; opening it again"
       dismiss
       launch 18 ;;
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
bar() { # what the bottom bar calls itself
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
r "wm density 420" >/dev/null 2>&1


#!/usr/bin/env bash
# browser vc64 over the published vc63, with the 31 Dec rig fixes: POST_NOTIFICATIONS granted before launch and the app's own onboarding card tapped by its exact word. Originally: 1.0.62 (vc63). Five things: it installs and runs, the palette, the digits in both
# languages, touch targets under 48dp, and what a tab shows with the network off.
set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=""   # read from the apk in section 1b
DENSITY=420

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density $DENSITY" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 3

targets() { # $1 = dump label: every clickable node under 48dp, one per line
  python3 - "$OUT/ui/$1.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
small = 0
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    if 'clickable="true"' not in t:
        continue
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b:
        continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    w_dp = (x2 - x1) / 3.0
    h_dp = (y2 - y1) / 3.0
    if w_dp < 48 or h_dp < 48:
        tx = re.search(r'\btext="([^"]*)"', t)
        small += 1
        print('   %-30s %dx%d px = %dx%d dp at [%d,%d]' % (
            (tx.group(1)[:30] if tx and tx.group(1).strip() else '(no label)'),
            x2 - x1, y2 - y1, w_dp, h_dp, x1, y1))
print('   total clickable targets under 48dp: %d' % small)
PYT
}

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
  echo "-- aapt is not on this runner; reading the manifest string pool with python"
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

say "1c: the published vc60, then vc66 over it"
BASE=/tmp/ci/vc60.apk
if ! curl -fsSL --proto '=https' -o "$BASE" 'https://github.com/mostafamandor558-bit/vudzy-artifacts/releases/download/browser-vc60/VudzyBrowser-1.0.59-vc60-signed.apk'; then
  ci_fetch 'browser-vc60-signed.apk' "$BASE" || { echo '-- NOT MEASURED: the published vc60 could not be fetched, so the upgrade path is untested'; BASE=""; }
fi
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- a clean device: the older copy was removed' || echo '-- nothing was installed before'
if [ -n "$BASE" ] && [ -s "$BASE" ]; then
  echo "-- vc60 base: $(stat -c %s "$BASE") bytes sha256=$(sha256sum "$BASE" | cut -d' ' -f1)"
  adb install "$BASE" 2>&1 | tail -2 | sed 's/^/   /'
  echo "-- the base, installed: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
  echo "-- the signer of the base: [$(r "dumpsys package $PKG" | grep -aiE 'signatures|0a14e688|ee2a3fd8' | head -2 | tr '\n' ' ')]"
  echo "-- now vc66 over it, no uninstall:"
  adb install -r /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
else
  echo "-- vc60 is not available here, so this is a fresh install and the upgrade path is NOT MEASURED"
  adb install /tmp/ci/app.apk 2>&1 | tail -2 | sed 's/^/   /'
fi
echo "-- after the upgrade: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
if ! r "dumpsys package $PKG" | grep -aq 'versionCode=66'; then
  echo "-- FAIL: the upgrade did not land on vc66 (a signature mismatch would show here)"; exit 1
fi
echo "-- the signer of the vc66 that landed: [$(r "dumpsys package $PKG" | grep -aiE 'signatures' | head -2 | tr '\n' ' ')]"
r "logcat -c" >/dev/null 2>&1

say "1b: the permissions, granted before the app is opened"
echo "-- grant POST_NOTIFICATIONS: [$(r "pm grant $PKG android.permission.POST_NOTIFICATIONS" 2>&1)]"
r "logcat -c" >/dev/null 2>&1
tap_exact() { # $1 label, $2 exact text -> taps the node whose text or content-desc is exactly that
  local lab=$1 want=$2 xml="$OUT/ui/$1.xml" xy
  [ -s "$xml" ] || { echo "-- no dump $lab"; return 1; }
  xy=$(python3 - "$xml" "$want" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
want = sys.argv[2]
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    hit = False
    for attr in ('text', 'content-desc'):
        v = re.search(r'\b%s="([^"]*)"' % attr, t)
        if v and v.group(1).strip() == want: hit = True
    if not hit: continue
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no node whose own text is exactly [$want] on $lab"; return 1; }
  echo "-- tap exactly [$want] at $xy"
  adb shell input tap $xy >/dev/null 2>&1
}
say "2: it opens, past the app's own onboarding card"
launch 30
card_gone=0
for i in 1 2 3 4 5 6; do
  dump W0-dlg >/dev/null 2>&1
  if texts W0-dlg | grep -qaE 'خلي التحديثات توصل'; then
    echo "-- the onboarding card is up on pass $i: [$(texts W0-dlg | cut -c1-160)]"
    tap_exact W0-dlg 'بعدين' || tap_exact W0-dlg 'لاحقاً' || {
      echo "-- neither بعدين nor لاحقاً was a node of its own; trying the system prompt buttons"
      tap_text W0-dlg 'Allow|السماح' >/dev/null 2>&1
    }
    sleep 4
    dump W0b-dlg >/dev/null 2>&1
    if texts W0b-dlg | grep -qaE 'خلي التحديثات توصل'; then
      echo "-- it is still up after the tap; one BACK"
      adb shell input keyevent 4 >/dev/null 2>&1
      sleep 3
    else
      card_gone=1; break
    fi
  else
    card_gone=1; break
  fi
done
if [ "$card_gone" != "1" ]; then
  dump W0c-dlg >/dev/null 2>&1
  if texts W0c-dlg | grep -qaE 'خلي التحديثات توصل'; then
    echo "-- NOT MEASURED: the app's own onboarding card would not go away; every reading below would be the card"
  else
    card_gone=1
  fi
fi
echo "-- the card is gone: [$card_gone]"
ensure
dump W1-home >/dev/null 2>&1
echo "-- the first screen: [$(texts W1-home | cut -c1-900)]"
shot W1-home
echo "-- the process: [$(alive)]  the foreground: [$(fg)]"

say "3: the tabs it has"
for t in 'الرئيسية' 'التبويبات' 'التحميلات' 'السجل' 'الإعدادات' 'المفضلة'; do
  dump "W2-$t" >/dev/null 2>&1
  if texts "W2-$t" | grep -qa "$t"; then
    tap_text "W2-$t" "^$t$|$t" >/dev/null 2>&1
    sleep 4
    dump "W3-$t" >/dev/null 2>&1
    echo "-- tab [$t]: [$(texts "W3-$t" | cut -c1-400)]"
    shot "W3-$t"
  else
    echo "-- tab [$t]: not on this screen"
  fi
done

say "4: capturing a download link from the page menu"
ensure
dump W4-page >/dev/null 2>&1
tap_text W4-page '⋮|المزيد|More|menu|القائمة' >/dev/null 2>&1 || echo '-- no page menu found by text'
sleep 4
dump W5-menu >/dev/null 2>&1
echo "-- the page menu: [$(texts W5-menu | cut -c1-700)]"
shot W5-menu
tap_text W5-menu 'التقاط رابط تحميل|التقاط|Capture|download link' >/dev/null 2>&1 || echo '-- no capture control in the menu'
sleep 8
dump W6-capture >/dev/null 2>&1
echo "-- the captured links: [$(texts W6-capture | cut -c1-900)]"
shot W6-capture
tap_text W6-capture 'نزّل الكل|Download all|تحميل الكل' >/dev/null 2>&1 || echo '-- no download-all control'
sleep 6
dump W7-all >/dev/null 2>&1
echo "-- after download all: [$(texts W7-all | cut -c1-700)]"
shot W7-all

say "5: touch targets under 48dp, from the dump"
targets W1-home
targets W3-الرئيسية
targets W6-capture

say "5b: does the manifest request carry cb="
r "logcat -c" >/dev/null 2>&1
ensure
adb shell input swipe 540 1400 540 700 400 >/dev/null 2>&1
sleep 4
adb shell input swipe 540 700 540 1400 400 >/dev/null 2>&1
sleep 10
CB=$(r "logcat -d" | grep -a 'cb=' | head -6 | cut -c1-240)
echo "-- lines that carry cb=: [$(echo "$CB" | tr '\n' ' ')]"
echo "-- lines that mention a manifest or an update url: [$(r "logcat -d" | grep -aiE 'manifest|update\.json|releases/download' | head -5 | cut -c1-240 | tr '\n' ' ')]"
echo "-- the app's http requests in this window: [$(r "logcat -d" | grep -aiE 'https?://' | grep -a "$PKG" | head -5 | cut -c1-240 | tr '\n' ' ')]"
if [ -n "$CB" ]; then
  echo "-- PASS: cb= appears in the app's own request"
else
  echo "-- NOT MEASURED: no line carrying cb= reached logcat; the app does not log the manifest request, so the cache-buster cannot be confirmed from here"
fi
shot B9-cb

say "6: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -d -b crash" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
r "logcat -d -b crash" | tail -30 | sed 's/^/   /'

say "7: what this run saw"
for f in "$OUT"/shots/*.png; do
  [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes" || echo "-- $(basename "$f"): NOT MEASURED"
done
say "done"
