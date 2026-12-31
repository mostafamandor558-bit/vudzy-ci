set -uo pipefail
OUT=/tmp/ci
mkdir -p "$OUT/ui" "$OUT/shots"
PKG=app.vd.player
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

prog() { # $1 = label: the player's own position, read from media_session and from the UI
  echo "-- $1 media_session: [$(r "dumpsys media_session" | grep -aoE 'state=PlaybackState \{[^}]*\}|position=[0-9]+' | head -6 | tr '\n' ' ')]"
  echo "-- $1 seekbar/range from the UI: [$(grep -aoE '(class="[^"]*SeekBar[^"]*"|range-info="[^"]*"|text="[0-9]{1,2}:[0-9]{2}[^"]*")' "$OUT/ui/$1.xml" 2>/dev/null | head -8 | tr '\n' ' ')]"
  echo "-- $1 activity: [$(fg)]"
}
pick_item() { # $1 = dump label -> the first big clickable row that is not the bottom bar
  python3 - "$OUT/ui/$1.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
best = None
for m in re.finditer(r'<node\b[^>]*>', xml):
    t = m.group(0)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t)
    if not b: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 < 200 or y2 > 1600: continue
    w, h = x2-x1, y2-y1
    if w < 200 or h < 80: continue
    lab = ''
    for attr in ('text', 'content-desc'):
        v = re.search(r'\b%s="([^"]*)"' % attr, t)
        if v and v.group(1): lab = v.group(1); break
    score = (h, w)
    if best is None or score > best[0]:
        best = (score, (x1+x2)//2, (y1+y2)//2, lab)
if best:
    print('%d %d %s' % (best[1], best[2], best[3]))
    raise SystemExit(0)
raise SystemExit(1)
PYT
}

say "0: the device"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
r "wm size 1080x1920" >/dev/null 2>&1
r "wm density 420" >/dev/null 2>&1
r "settings put system accelerometer_rotation 0" >/dev/null 2>&1
r "settings put system user_rotation 0" >/dev/null 2>&1
r "svc wifi enable" >/dev/null 2>&1
sleep 3

say "1: the build"
for p in 0 1; do
  ci_fetch "p296.part$p" "/tmp/ci/p.part$p" || { echo "-- FAIL: p296.part$p did not come down from ci/"; exit 1; }
done
cat /tmp/ci/p.part0 /tmp/ci/p.part1 > /tmp/ci/app.apk
echo "-- the two parts joined: $(stat -c %s /tmp/ci/app.apk) bytes"
echo "-- sha256=$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)"
if [ "$(sha256sum /tmp/ci/app.apk | cut -d' ' -f1)" != "60ad767dbb52b33015a302d1149135244fbc174538b3a20f3b379719b540f0c4" ]; then
  echo "-- FAIL: the apk that came down is not vc296 (60ad767d...f0c4)"; exit 1
fi

say "1a: the packaging gate"
GATE=0
python3 - /tmp/ci/app.apk <<'PYG'
import sys, zipfile, struct
p = sys.argv[1]
z = zipfile.ZipFile(p)
i = z.getinfo('resources.arsc')
f = open(p, 'rb'); f.seek(i.header_offset); hdr = f.read(30)
name_len, extra_len = struct.unpack('<HH', hdr[26:30])
off = i.header_offset + 30 + name_len + extra_len
print('-- resources.arsc: compress_type=%d header_offset=%d name_len=%d extra_len=%d data_off=%d data_off%%4=%d size=%d'
      % (i.compress_type, i.header_offset, name_len, extra_len, off, off % 4, i.file_size))
bad = (i.compress_type != 0) or (off % 4 != 0)
print('-- the arithmetic says: %s' % ('REJECT PACKAGING' if bad else 'ok'))
raise SystemExit(2 if bad else 0)
PYG
ARITH=$?
ZIP=missing
for cand in "$(command -v zipalign 2>/dev/null)" "$ANDROID_HOME"/build-tools/*/zipalign "$ANDROID_SDK_ROOT"/build-tools/*/zipalign /usr/lib/android-sdk/build-tools/*/zipalign; do
  [ -x "$cand" ] && { ZIP=$cand; break; }
done
if [ "$ZIP" != missing ]; then
  echo "-- zipalign: $ZIP"
  "$ZIP" -c -p -v 4 /tmp/ci/app.apk > /tmp/za.log 2>&1
  ZARC=$?
  echo "-- zipalign -c -p 4 exit: [$ZARC]"
  grep -a 'resources.arsc' /tmp/za.log | head -2 | sed 's/^/   /'
  tail -2 /tmp/za.log | sed 's/^/   /'
  [ "$ZARC" -eq 0 ] || GATE=1
else
  echo "-- zipalign is not on this runner; the arithmetic decides"
  [ "$ARITH" -eq 0 ] || GATE=1
fi
if [ "$GATE" -ne 0 ]; then echo "-- REJECT PACKAGING: resources.arsc must be stored and 4-byte aligned; no install was attempted"; exit 1; fi
echo "-- the gate passed"

say "2: the install and the upgrade over vc294"
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- a clean device: the older copy was removed' || echo '-- nothing was installed'
if ci_fetch player-vc294-fix.apk /tmp/ci/vc294.apk; then
  echo "-- vc294 came down: $(stat -c %s /tmp/ci/vc294.apk) bytes sha256=$(sha256sum /tmp/ci/vc294.apk | cut -d' ' -f1)"
  adb install /tmp/ci/vc294.apk 2>&1 | tail -2 | sed 's/^/   /'
  echo "-- installed first: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
  echo "-- now vc296 over it, no uninstall:"
  adb install -r /tmp/ci/app.apk 2>&1 | tail -3 | sed 's/^/   /'
else
  echo "-- vc294 is not in ci/, so this is a fresh install and the upgrade path is NOT MEASURED"
  adb install /tmp/ci/app.apk 2>&1 | tail -2 | sed 's/^/   /'
fi
echo "-- after: [$(r "dumpsys package $PKG" | grep -aE 'versionCode|versionName' | head -2 | tr '\n' ' ')]"
if ! r "dumpsys package $PKG" | grep -aq 'versionCode=296'; then echo "-- FAIL: the install did not land on vc296"; exit 1; fi

say "2b: the permissions, granted before the app is opened"
for perm in POST_NOTIFICATIONS READ_MEDIA_AUDIO READ_MEDIA_VIDEO; do
  echo "-- grant $perm: [$(r "pm grant $PKG android.permission.$perm" 2>&1)]"
done

say "2c: a video sample made on this runner, plus an AVI/XviD one"
r "mkdir -p /sdcard/Movies" >/dev/null 2>&1
echo "-- files in /sdcard/Movies before: [$(r "ls /sdcard/Movies" | tr '\n' ' ')]"
if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "-- ffmpeg is not on the runner; installing it"
  (sudo apt-get update -qq && sudo apt-get install -y -qq ffmpeg) >/tmp/ff.log 2>&1 && echo "-- ffmpeg installed" || { echo "-- FAIL: apt-get could not install ffmpeg: [$(tail -3 /tmp/ff.log | tr '\n' ' ')]"; }
fi
if command -v ffmpeg >/dev/null 2>&1; then
  echo "-- ffmpeg: $(command -v ffmpeg)"
  ffmpeg -y -f lavfi -i testsrc=duration=8:size=480x360:rate=15 -f lavfi -i sine=frequency=440:duration=8 -c:v mpeg4 -q:v 4 -c:a libmp3lame -f avi /tmp/ci/test.avi >/tmp/ff1.log 2>&1 \
    && echo "-- test.avi: $(stat -c %s /tmp/ci/test.avi) bytes" || echo "-- FAIL: ffmpeg could not write test.avi: [$(tail -3 /tmp/ff1.log | tr '\n' ' ')]"
  ffmpeg -y -f lavfi -i testsrc=duration=6:size=480x360:rate=15 -c:v libx264 -pix_fmt yuv420p -movflags +faststart /tmp/ci/mp4sample.mp4 >/tmp/ff2.log 2>&1 \
    && echo "-- mp4sample.mp4: $(stat -c %s /tmp/ci/mp4sample.mp4) bytes" || echo "-- FAIL: ffmpeg could not write the mp4: [$(tail -3 /tmp/ff2.log | tr '\n' ' ')]"
  for f in test.avi mp4sample.mp4; do
    [ -s /tmp/ci/$f ] || continue
    adb push /tmp/ci/$f /sdcard/Movies/$f 2>&1 | tail -1 | sed 's/^/   /'
    r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/$f" >/dev/null 2>&1
  done
  sleep 3
  echo "-- files in /sdcard/Movies after: [$(r "ls /sdcard/Movies" | tr '\n' ' ')]"
else
  echo "-- NOT MEASURED: no ffmpeg on the runner, so no sample could be made"
fi

say "3: it opens"
launch 20
dismiss
dump P1 >/dev/null 2>&1
if texts P1 | grep -qa 'قبل ما تبدأ'; then
  echo "-- the first-run card is up: [$(texts P1 | cut -c1-100)]"
  tap_text P1 '^موافق$' >/dev/null 2>&1; sleep 3; dump P1 >/dev/null 2>&1
fi
if texts P1 | grep -qa 'عشان التحديث'; then
  echo "-- the battery card is up"
  tap_text P1 'مش دلوقتي' >/dev/null 2>&1; sleep 3; dump P1 >/dev/null 2>&1
fi
echo "-- the home screen: [$(texts P1 | cut -c1-200)]"
shot P1-home

say "4: the videos tab, and the normal mp4"
bar
tap_tab VIDEOS '(الفيديوهات|فيديوهات|Videos)' 134
dump V1 >/dev/null 2>&1
echo "-- the videos tab: [$(texts V1 | cut -c1-260)]"
shot V1-videos
if texts V1 | grep -qa 'Movies'; then
  tap_text V1 '^Movies$' >/dev/null 2>&1; sleep 4; dump V1b >/dev/null 2>&1
  echo "-- the Movies folder: [$(texts V1b | cut -c1-260)]"
  shot V1b-folder
  pick=$(pick_item V1b)
else
  pick=$(pick_item V1)
fi
echo "-- the item it will open: [$pick]"
if [ -n "$pick" ]; then
  adb shell input tap $(echo "$pick" | cut -d' ' -f1) $(echo "$pick" | cut -d' ' -f2) >/dev/null 2>&1
  sleep 9
  dismiss
  dump V2 >/dev/null 2>&1
  echo "-- the playback screen: [$(texts V2 | cut -c1-260)]"
  shot V2-playing
  prog V2
  sleep 4
  dump V3 >/dev/null 2>&1
  shot V3-playing-4s-later
  prog V3
  echo "-- the two screens: [$(stat -c %s "$OUT/shots/V2-playing.png") then $(stat -c %s "$OUT/shots/V3-playing-4s-later.png") bytes]"
else
  echo "-- NOT MEASURED: no item row to open on the videos tab"
fi

say "5: the AVI/XviD sample, opened in the app"
if [ -s /tmp/ci/test.avi ] && r "ls /sdcard/Movies" | grep -qa 'test.avi'; then
  adb shell input keyevent 4 >/dev/null 2>&1; sleep 2
  adb shell input keyevent 4 >/dev/null 2>&1; sleep 3
  ensure
  tap_tab VIDEOS '(الفيديوهات|فيديوهات|Videos)' 134
  dump A1 >/dev/null 2>&1
  if texts A1 | grep -qa 'Movies'; then tap_text A1 '^Movies$' >/dev/null 2>&1; sleep 4; dump A1 >/dev/null 2>&1; fi
  echo "-- the list that should now carry test.avi: [$(texts A1 | cut -c1-260)]"
  shot A1-list
  xy=$(pick_item A1)
  echo "-- the avi row it will open: [$xy]"
  if [ -n "$xy" ]; then
    adb shell input tap $(echo "$xy" | cut -d' ' -f1) $(echo "$xy" | cut -d' ' -f2) >/dev/null 2>&1
    sleep 9
    dismiss
    dump A2 >/dev/null 2>&1
    echo "-- the AVI screen: [$(texts A2 | cut -c1-260)]"
    shot A2-avi
    prog A2
    sleep 4
    dump A3 >/dev/null 2>&1
    shot A3-avi-4s-later
    prog A3
    if texts A3 | grep -qaE 'مش قادر|مش مدعوم|خطأ|خطا|can.t play|Unsupported|not supported'; then
      echo "-- the app refused the AVI: [$(texts A3 | cut -c1-200)]"
    fi
  else
    echo "-- NOT MEASURED: no row to open for the avi"
  fi
else
  echo "-- NOT MEASURED: test.avi is not on the device, so XviD could not be exercised"
fi

say "6: the log"
echo "-- the app is running: [$(alive)]"
echo "-- crash entries for this package: [$(r "logcat -b crash -d" | grep -ac "Process: $PKG")]"
echo "-- ANR lines for this package: [$(r "logcat -d" | grep -ac "ANR in $PKG")]"
echo "-- every FATAL EXCEPTION process: [$(r "logcat -b crash -d" | grep -a 'Process:' | awk '!seen[$0]++' | tr '\n' ' ')]"

say "7: what this run saw"
for f in "$OUT"/shots/*.png; do [ -s "$f" ] && echo "-- $(basename "$f"): $(stat -c %s "$f") bytes"; done

say "done"
