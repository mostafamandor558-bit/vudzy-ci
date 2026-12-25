#!/usr/bin/env bash
# One job only: does Cut produce a file that plays, on Player vc287.
# v2: case-insensitive dialogs (NOT NOW included), every dismissed dialog logged,
#     ffmpeg installed on the runner, fixture written and size-verified on the device.
# Nothing else is captured. No BACK key.

PKG=app.vd.player
UI=/tmp/ci/ui; mkdir -p "$UI"
URL='https://github.com/mostafamandor558-bit/vudzy-updates/releases/download/player-vc291-review/Player-1.27.30-vc291-x86_64-8e66769d.apk'
SHA=ac4b06575e267fb127f8e1d9504f12a222eb304e58bfb9dfb1d5f8e2b9d423e1
SZ=14203804
say() { echo; echo "===== $* ====="; }
r() { adb shell "$@" 2>/dev/null | tr -d '\r'; }
dump() { local i; for i in 1 2 3; do adb shell uiautomator dump /sdcard/pd.xml >/dev/null 2>&1; adb pull /sdcard/pd.xml "$UI/$1.xml" >/dev/null 2>&1; [ -s "$UI/$1.xml" ] && grep -qa '<node' "$UI/$1.xml" && return 0; sleep 2; done; return 1; }
texts() { [ -s "$UI/$1.xml" ] || { echo '<none>'; return; }; grep -ao 'text="[^"]*"' "$UI/$1.xml" | sed 's/^text="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'; }
tap_label() {
  local xy
  xy=$(python3 - "$UI/$1.xml" "$2" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
want = sys.argv[2].strip()
for m in re.finditer(r'<node\b[^>]*>', xml):
    tag = m.group(0)
    t = re.search(r'\btext="([^"]*)"', tag); d = re.search(r'\bcontent-desc="([^"]*)"', tag)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
    if not b: continue
    for lab in ((t.group(1) if t else ''), (d.group(1) if d else '')):
        if lab and lab.strip() == want:
            x1, y1, x2, y2 = (int(v) for v in b.groups())
            print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && return 1
  echo "-- tap $xy «$2»"; adb shell input tap $xy >/dev/null 2>&1
}
tap_any() { local lab=$1; shift; for c in "$@"; do grep -qa "text=\"$c\"" "$UI/$lab.xml" 2>/dev/null && { tap_label "$lab" "$c" && return 0; }; done; return 1; }
# case-insensitive exact-label picker; refuses the negative answers
pick() {
  python3 - "$UI/$1.xml" "$2" <<'PYC'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
wanted = [w.strip().lower() for w in sys.argv[2].split('|') if w.strip()]
for m in re.finditer(r'<node\b[^>]*>', xml):
    tag = m.group(0)
    t = re.search(r'\btext="([^"]*)"', tag); d = re.search(r'\bcontent-desc="([^"]*)"', tag)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
    if not b: continue
    for lab in ((t.group(1) if t else ''), (d.group(1) if d else '')):
        s = lab.strip(); sl = s.lower()
        if not s: continue
        if 'not allow' in sl or "n't allow" in sl or sl in ('deny', 'cancel', 'disagree', 'dismiss', 'later'):
            continue
        if sl in wanted:
            x1, y1, x2, y2 = (int(v) for v in b.groups())
            print('%d %d %s' % ((x1+x2)//2, (y1+y2)//2, s)); raise SystemExit(0)
raise SystemExit(1)
PYC
}
# answer whatever the app is asking; echoes the label it tapped
ans() {
  local out xy lab set
  for set in 'agree|allow|ok|got it|continue|wait' 'not now'; do
    if out=$(pick "$1" "$set"); then
      xy=$(echo "$out" | awk '{print $1" "$2}')
      lab=$(echo "$out" | sed -E 's/^[0-9]+ [0-9]+ //')
      adb shell input tap $xy >/dev/null 2>&1
      echo "$lab"
      return 0
    fi
  done
  return 1
}
tap_pick() {
  local out xy
  out=$(pick "$1" "$2") || return 1
  xy=$(echo "$out" | awk '{print $1" "$2}')
  adb shell input tap $xy >/dev/null 2>&1
  echo "$out" | sed -E 's/^[0-9]+ [0-9]+ //'
}
setnum() {
  local xy
  dump setf >/dev/null 2>&1
  xy=$(python3 - "$UI/setf.xml" "$2" <<'PYN'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
idx = int(sys.argv[2]); n = 0
for m in re.finditer(r'<node\b[^>]*>', xml):
    tag = m.group(0)
    if 'EditText' not in tag and 'editable="true"' not in tag: continue
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
    if not b: continue
    if n == idx:
        x1, y1, x2, y2 = (int(v) for v in b.groups())
        print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
    n += 1
raise SystemExit(1)
PYN
)
  [ -z "$xy" ] && { echo "-- no field $2 to type into"; return 1; }
  adb shell input tap $xy >/dev/null 2>&1; sleep 1
  adb shell input keyevent KEYCODE_MOVE_END >/dev/null 2>&1
  local i; for i in 1 2 3 4 5 6; do adb shell input keyevent KEYCODE_DEL >/dev/null 2>&1; done
  adb shell input text "$3" >/dev/null 2>&1; sleep 1
  echo "-- typed «$3» into field $2 at $xy"
}
first_row() {
  python3 - "$UI/$1.xml" <<'PYF'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
best = None
for m in re.finditer(r'<node\b[^>]*>', xml):
    tag = m.group(0)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
    c = re.search(r'\bclickable="true"', tag)
    if not b or not c: continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 < 300 or y2 > 2500: continue
    if y1 < (best[0] if best else 10**9):
        best = (y1, (x1+x2)//2, (y1+y2)//2)
if best: print('%d %d' % (best[1], best[2]))
PYF
}

say "0: device"
echo "-- screen: [$(r wm size | tr '\n' ' ')] [$(r wm density | tr '\n' ' ')]"

say "0b: quiet the system dialogs"
adb shell settings put global hide_error_dialogs 1 >/dev/null 2>&1
echo "-- hide_error_dialogs: [$(r settings get global hide_error_dialogs)]"

say "0c: tools on the runner"
if ! command -v ffmpeg >/dev/null 2>&1; then
  echo '-- ffmpeg is not on the runner; installing it'
  sudo apt-get update -qq >/dev/null 2>&1
  sudo apt-get install -y -qq ffmpeg >/dev/null 2>&1
fi
command -v ffmpeg >/dev/null 2>&1 || { echo '-- FAIL: ffmpeg could not be installed, so the cut output could not be probed'; exit 1; }
echo "-- ffmpeg: $(ffmpeg -version 2>&1 | head -1)"

say "1: the build and a video in Movies"
curl -fsSL --proto '=https' --proto-redir '=https' --retry 1 --max-time 600 -o /tmp/ci/p291.apk "$URL" 2>/tmp/f.err || {
  echo "-- plain fetch failed: [$(tr -d '\r' < /tmp/f.err | tail -1)]"
  tag=$(printf '%s' "$URL" | sed -n 's|.*/releases/download/\([^/]*\)/.*|\1|p')
  [ -n "${VUDZY_RW_TOKEN:-}" ] && GH_TOKEN="$VUDZY_RW_TOKEN" gh release download "$tag" --repo mostafamandor558-bit/vudzy-updates --pattern "$(basename "$URL")" --output /tmp/ci/p291.apk 2>&1 | tail -2
}
[ -s /tmp/ci/p291.apk ] || { echo '-- FAIL: the APK did not arrive'; exit 1; }
GOT=$(sha256sum /tmp/ci/p291.apk | cut -d' ' -f1)
echo "-- $(stat -c %s /tmp/ci/p291.apk) bytes sha256=$GOT"
[ "$GOT" = "$SHA" ] || { echo "-- FAIL: the APK is not the vc287 build (want $SHA)"; exit 1; }
adb uninstall "$PKG" >/dev/null 2>&1
adb install -r /tmp/ci/p291.apk 2>&1 | tr -d '\r' | tail -1
VC=$(r dumpsys package "$PKG" | grep -m1 -oE 'versionCode=[0-9]+')
echo "-- versionCode on the device: [$VC]"
[ "$VC" = "versionCode=291" ] || { echo "-- FAIL: the device reports $VC, want versionCode=291"; exit 1; }

ffmpeg -y -loglevel error -f lavfi -i testsrc=duration=12:size=640x360:rate=25 -f lavfi -i sine=frequency=440:duration=12 -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -shortest /tmp/ci/fixture.mp4 2>&1 | tail -1
FSZ=$(stat -c %s /tmp/ci/fixture.mp4 2>/dev/null || echo 0)
[ "$FSZ" -gt 20000 ] || { echo "-- FAIL: the fixture was not written ($FSZ bytes)"; exit 1; }
echo "-- fixture: /tmp/ci/fixture.mp4 $FSZ bytes sha256=$(sha256sum /tmp/ci/fixture.mp4 | cut -d' ' -f1)"
adb shell mkdir -p /sdcard/Movies >/dev/null 2>&1
adb shell rm -f /sdcard/Movies/fixture.mp4 >/dev/null 2>&1
adb push /tmp/ci/fixture.mp4 /sdcard/Movies/fixture.mp4 2>&1 | tr -d '\r' | tail -1
DSZ=$(r "stat -c %s /sdcard/Movies/fixture.mp4")
[ "$DSZ" = "$FSZ" ] || { echo "-- FAIL: the push did not land on the device ($DSZ vs $FSZ)"; exit 1; }
echo "-- on the device: /sdcard/Movies/fixture.mp4 $DSZ bytes"
echo "-- Movies now holds: [$(r 'ls -l /sdcard/Movies' | tr '\n' ' ')]"

say "2: through the dialogs to the library"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 15
ATLIB=""; DIALOGS=""
for i in $(seq 1 20); do
  dump step >/dev/null 2>&1 || { sleep 3; continue; }
  L=$(texts step)
  if echo "$L" | grep -qaiE 'folders|playlists|albums|artists'; then ATLIB=1; echo "-- [$i] the library is up: [$(echo "$L" | head -c 160)]"; break; fi
  FIRST=$(echo "$L" | tr '|' '\n' | grep -av '^$' | head -1 | head -c 70)
  if LAB=$(ans step); then
    DIALOGS="$DIALOGS | «$FIRST» -> $LAB"
    echo "-- [$i] dismissed «$FIRST» with «$LAB»"
    sleep 4; continue
  fi
  echo "-- [$i] no known control on: [$FIRST]"
  sleep 3
done
echo "-- dialogs dismissed, in order: [$DIALOGS ]"
[ -z "$ATLIB" ] && { echo '-- FAIL: the app never reached the library'; echo "-- last screen: [$(texts step | head -c 400)]"; exit 1; }

say "3: Movies, the file, the player"
if tap_any step 'Movies' >/dev/null 2>&1 || { dump step >/dev/null 2>&1; tap_any step 'Movies' >/dev/null 2>&1; }; then
  sleep 5
  dump folder >/dev/null 2>&1
  echo "-- inside Movies: [$(texts folder | head -c 300)]"
  tap_any folder 'fixture.mp4' 'fixture' >/dev/null 2>&1 || { XY=$(first_row folder); [ -n "$XY" ] && { echo "-- tap $XY (first row)"; adb shell input tap $XY >/dev/null 2>&1; }; }
  sleep 12
  dump player >/dev/null 2>&1
  if LAB=$(ans player); then echo "-- dismissed «$(texts player | tr '|' '\n' | grep -av '^$' | head -1)» with «$LAB»"; sleep 3; dump player >/dev/null 2>&1; fi
  echo "-- the player: [$(texts player | head -c 300)]"
  echo "-- its time text: [$(texts player | grep -aoE '[0-9]+:[0-9]{2}' | tr '\n' ' ')]"
  sleep 5; dump playerB >/dev/null 2>&1
  echo "-- five seconds later: [$(texts playerB | grep -aoE '[0-9]+:[0-9]{2}' | tr '\n' ' ')]"
  echo "-- window: $(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')"
else
  echo '-- FAIL: no Movies row on the library'; exit 1
fi

say "4: Cut, from the library's Me tab"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 10
dump lib2 >/dev/null 2>&1
if LAB=$(ans lib2); then echo "-- dismissed «$(texts lib2 | tr '|' '\n' | grep -av '^$' | head -1)» with «$LAB»"; sleep 3; dump lib2 >/dev/null 2>&1; fi
echo "-- back in the library: [$(texts lib2 | head -c 220)]"
tap_any lib2 'Me' >/dev/null 2>&1 || echo '-- no Me tab on the library'
sleep 5
dump me1 >/dev/null 2>&1
tries=0
while texts me1 | grep -qa "isn't responding" && [ $tries -lt 3 ]; do
  tries=$((tries+1)); echo "-- a system ANR is up, answering Wait ($tries)"
  LAB=$(ans me1) && echo "-- tapped «$LAB»"
  sleep 10; dump me1 >/dev/null 2>&1
done
echo "-- the Me tab: [$(texts me1 | head -c 400)]"
if ! tap_any me1 'Cut' >/dev/null 2>&1; then
  for cand in 'More' 'Menu' 'More options' 'Open menu' 'Settings'; do
    tap_any me1 "$cand" >/dev/null 2>&1 && { echo "-- the drawer opened with «$cand»"; break; }
  done
  sleep 5
  dump me2 >/dev/null 2>&1
  echo "-- after the opener: [$(texts me2 | head -c 400)]"
  tap_any me2 'Cut' >/dev/null 2>&1 || echo '-- no Cut label on the Me screen or its drawer'
fi
sleep 10
dump cut >/dev/null 2>&1
echo "-- the cut screen: [$(texts cut | head -c 500)]"
echo '-- the cut screen, node by node:'
grep -ao 'text="[^"]*"' "$UI/cut.xml" | sed 's/text="//; s/"$//' | grep -av '^$' | head -25 | sed 's/^/   /'
echo "-- the cut range on screen: [$(texts cut | grep -aoE 'Start \(seconds\)\|[0-9]+|End \(seconds\)\|[0-9]+|The length is [0-9]+ s' | tr '\n' ' ')]"
setnum cut 0 2
setnum cut 1 10
dump cutset >/dev/null 2>&1
echo "-- after typing 2 and 10: [$(texts cutset | grep -aoE 'Start \(seconds\)\|[0-9]+|End \(seconds\)\|[0-9]+|The length is [0-9]+ s' | tr '\n' ' ')]"
TX=$(python3 - "$UI/setf.xml" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
for m in re.finditer(r'<node\b[^>]*>', xml):
    tag = m.group(0)
    t = re.search(r'\btext="([^"]*)"', tag)
    if not t: continue
    if t.group(1).strip().lower().startswith('cut'):
        b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
        if b:
            x1, y1, x2, y2 = (int(v) for v in b.groups())
            print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
if [ -n "$TX" ]; then echo "-- tapping the cut title at $TX to hide the keyboard"; adb shell input tap $TX >/dev/null 2>&1; else adb shell input keyevent 111 >/dev/null 2>&1; fi
sleep 3
dump cutset2 >/dev/null 2>&1
echo "-- the cut screen before saving: [$(texts cutset2 | head -c 300)]"
CUTSRC=cutset2
if ! grep -qa 'SAVE' "$UI/cutset2.xml" 2>/dev/null && ! grep -qa 'Start (seconds)' "$UI/cutset2.xml" 2>/dev/null; then
  echo "-- the cut screen is gone; opening it again from Me"
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; sleep 8
  dump lib3 >/dev/null 2>&1
  tap_any lib3 'Me' >/dev/null 2>&1; sleep 4; dump me3 >/dev/null 2>&1
  tap_any me3 'Cut' >/dev/null 2>&1; sleep 8; dump cut2 >/dev/null 2>&1
  echo "-- the cut screen again: [$(texts cut2 | head -c 240)]"
  CUTSRC=cut2
fi
if LAB=$(tap_pick $CUTSRC 'save|export|done|حفظ|قص'); then
  echo "-- pressed the save control: «$LAB»"
  for i in 1 2 3 4 5 6 7 8; do
    sleep 5
    dump dlg$i >/dev/null 2>&1
    T=$(texts dlg$i)
    echo "-- [d$i] [$(echo "$T" | head -c 400)]"
    if echo "$T" | grep -qaiE 'play'; then
      echo "-- the result dialog, verbatim: [$(echo "$T" | head -c 500)]"
      if PL=$(tap_pick dlg$i 'play'); then
        echo "-- pressed «$PL» in the result dialog"
        sleep 6
        echo "-- resumed activity at +6s: [$(r dumpsys activity activities | grep -m1 -E 'topResumedActivity|mResumedActivity' | tr -s ' ')]"
        echo "-- focused window at +6s: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
        dump playA >/dev/null 2>&1
        echo "-- the player at +6s: [$(texts playA | head -c 200)]"
        echo "-- its time text: [$(texts playA | grep -aoE '[0-9]+:[0-9]{2}' | tr '\n' ' ')]"
        sleep 6
        echo "-- resumed activity at +12s: [$(r dumpsys activity activities | grep -m1 -E 'topResumedActivity|mResumedActivity' | tr -s ' ')]"
        echo "-- focused window at +12s: [$(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')]"
        dump playB >/dev/null 2>&1
        echo "-- the player at +12s: [$(texts playB | head -c 200)]"
        echo "-- its time text: [$(texts playB | grep -aoE '[0-9]+:[0-9]{2}' | tr '\n' ' ')]"
        echo "-- player logcat: [$(r 'logcat -d -v brief' | grep -aiE 'PlayerActivity|fixture - cut|MediaPlayer|ExoPlayer' | tail -12 | tr '\n' '|' | head -c 800)]"
      fi
      break
    fi
    if L2=$(tap_pick dlg$i 'save anyway|ok|continue|yes|confirm|agree|proceed'); then
      echo "-- pressed «$L2»"
      continue
    fi
    echo "-- nothing to press on this dialog"
  done
  sleep 8
  echo "-- files now:"
  r "ls -lt /sdcard/Movies /sdcard/Download 2>/dev/null" | head -10
else
  echo "-- no save control carried a label on the cut screen"
fi

say "5: the output"
OUTF=$(r "ls -1t /sdcard/Movies/*.mp4 /sdcard/Download/*.mp4 /sdcard/Movies/Vudzy/*.mp4 2>/dev/null" | grep -v 'fixture.mp4' | head -1)
[ -z "$OUTF" ] && OUTF=$(r "find /sdcard -name '*.mp4' -mmin -15 2>/dev/null" | grep -v 'fixture.mp4' | head -1)
if [ -n "$OUTF" ]; then
  echo "-- the file the cut wrote: $OUTF ($(r "stat -c %s '$OUTF'" 2>/dev/null) bytes)"
  adb pull "$OUTF" /tmp/ci/cut.mp4 >/dev/null 2>&1 && echo "-- pulled $(stat -c %s /tmp/ci/cut.mp4) bytes sha256=$(sha256sum /tmp/ci/cut.mp4 | cut -d' ' -f1)"
  echo "-- ffprobe: [$(ffprobe -v error -show_entries format=duration,format_name -show_entries stream=codec_name,width,height -of default=nw=1 /tmp/ci/cut.mp4 2>&1 | tr '\n' ' ')]"
  ffmpeg -v error -y -i /tmp/ci/cut.mp4 -frames:v 1 /tmp/ci/cut-first.png 2>/tmp/ci/ff.err
  echo "-- first frame: [$(stat -c %s /tmp/ci/cut-first.png 2>/dev/null || echo none) bytes] [$(head -2 /tmp/ci/ff.err | tr '\n' ' ')]"
  [ -s /tmp/ci/cut-first.png ] && echo "B64 cutfirst.png $(base64 -w0 /tmp/ci/cut-first.png)"
  r "am start -a android.intent.action.VIEW -d file://$OUTF -t video/*" >/dev/null 2>&1
  sleep 12
  dump cutplay >/dev/null 2>&1
  echo "-- the player on the cut: [$(texts cutplay | head -c 260)]"
  echo "-- its time text: [$(texts cutplay | grep -aoE '[0-9]+:[0-9]{2}' | tr '\n' ' ')]"
  sleep 5
  dump cutplay2 >/dev/null 2>&1
  echo "-- five seconds later: [$(texts cutplay2 | grep -aoE '[0-9]+:[0-9]{2}' | tr '\n' ' ')]"
else
  echo '-- NOT MEASURED: no output file from a cut was found on the device'
fi
echo "-- fatal lines: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in app\.vd' | tail -5 | tr '\n' '|' | head -c 500)]"
echo '===== done ====='
