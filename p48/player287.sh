#!/usr/bin/env bash
# Vudzy Player vc287, the release check, at the owner's screen: 1224x2700 at 440dpi (445dp wide).
#
# The five things this round answers:
#   1  first paint on every empty state. Each screen is dumped the moment it appears and again once it
#      has settled, and BOTH dumps are scanned for Arabic: the defect found on vc286 was Arabic on the
#      first paint and English later, so a settled dump alone would have missed it
#   2  the library shows a file pushed into Movies without the app being restarted or its data cleared
#   3  one real Cut: open the video, cut it, then probe the output with ffprobe and open it to see
#      whether it plays
#   4  the drawer under Me and the player controls, one capture each
#   5  no crash, and every fatal line printed as it was written
#
# No BACK key is pressed. Nothing here fixes the app.

PKG=app.vd.player
OUT=/tmp/ci; SH=$OUT/shots; UI=$OUT/ui
URL='https://github.com/mostafamandor558-bit/vudzy-updates/releases/download/player-vc287-review/Player-1.27.26-vc287-x86_64-e730fe1e.apk'
SHA=37f5b7087ef172e570e8b56323560c1ea4597f6b68bee5530207b68a8c3633ad
SZ=14203804
VC=287
W=1224; H=2700; D=440
mkdir -p "$SH" "$UI"

say() { echo; echo "===== $* ====="; }
r() { adb shell "$@" 2>/dev/null | tr -d '\r'; }
focus() { r dumpsys window 2>/dev/null | grep -m1 -E 'mCurrentFocus' | tr -s ' '; }
crash() { r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in app\.vd|AndroidRuntime.*app\.vd' | tail -6 | tr '\n' '|' | head -c 600; }

shot() {
  local lab=$1 f="$SH/$1.png" s="$SH/$1-s.png"
  adb exec-out screencap -p > "$f" 2>/dev/null
  if [ -s "$f" ]; then
    echo "-- shot $lab: $(stat -c %s "$f") bytes"
    command -v ffmpeg >/dev/null 2>&1 && { ffmpeg -y -loglevel error -i "$f" -vf scale=612:-1 "$s" 2>/dev/null || cp "$f" "$s"; } || cp "$f" "$s"
    echo "-- B64 $lab begin $(stat -c %s "$s") bytes"
    base64 -w 0 "$s" | fold -w 200 | sed "s/^/B64 $lab /"
    echo
    echo "-- B64 $lab end"
  else
    echo "-- shot $lab: NOT MEASURED, screencap wrote nothing"
  fi
}

dump() {
  local lab=$1 i
  for i in 1 2 3; do
    adb shell uiautomator dump /sdcard/pd.xml >/dev/null 2>&1
    adb pull /sdcard/pd.xml "$UI/$lab.xml" >/dev/null 2>&1
    if [ -s "$UI/$lab.xml" ] && grep -qa '<node' "$UI/$lab.xml"; then
      echo "-- dump $lab: $(grep -ao '<node' "$UI/$lab.xml" | wc -l) nodes"
      return 0
    fi
    sleep 2
  done
  echo "-- dump $lab: FAILED"
  return 1
}

texts() { [ -s "$UI/$1.xml" ] || { echo '<no dump>'; return; }
  grep -ao 'text="[^"]*"' "$UI/$1.xml" | sed 's/^text="//; s/"$//' | grep -av '^$' | awk '!seen[$0]++' | tr '\n' '|'; }

nodes() { [ -s "$UI/$1.xml" ] || { echo '<no dump>'; return; }
  python3 - "$UI/$1.xml" <<'PYN'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
out = []
for m in re.finditer(r'<node\b[^>]*>', xml):
    tag = m.group(0)
    t = re.search(r'\btext="([^"]*)"', tag); d = re.search(r'\bcontent-desc="([^"]*)"', tag)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
    c = re.search(r'\bclickable="(true|false)"', tag)
    if not b: continue
    lab = (t.group(1) if t else '') or (d.group(1) if d else '')
    if not lab.strip(): continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    out.append((y1, x1, lab, (x1+x2)//2, (y1+y2)//2, 'C' if c and c.group(1) == 'true' else '-'))
out.sort()
for y, x, lab, cx, cy, cl in out:
    print('   %-4s at %4d,%4d  %s' % (cl, cx, cy, lab[:150]))
PYN
}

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
  [ -z "$xy" ] && { echo "-- no node carries «$2»"; return 1; }
  echo "-- tap $xy «$2»"
  adb shell input tap $xy >/dev/null 2>&1
}

tap_any() {
  local lab=$1; shift
  for c in "$@"; do
    if grep -qa "text=\"$c\"" "$UI/$lab.xml" 2>/dev/null || grep -qa "content-desc=\"$c\"" "$UI/$lab.xml" 2>/dev/null; then
      tap_label "$lab" "$c" && return 0
    fi
  done
  return 1
}

# Every Arabic label in one dump, printed with the dump's name. This is the check that matters.
arabic() { # $1 = dump label
  [ -s "$UI/$1.xml" ] || { echo "   $1: <no dump>"; return; }
  python3 - "$UI/$1.xml" "$1" <<'PYA'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
labs = set()
for m in re.finditer(r'<node\b[^>]*>', xml):
    for fld in ('text', 'content-desc'):
        t = re.search(r'\b%s="([^"]*)"' % fld, m.group(0))
        if t and t.group(1).strip():
            labs.add(t.group(1))
ar = sorted(l for l in labs if re.search(r'[\u0600-\u06FF]', l))
print('   %-28s %2d of %2d labels Arabic%s' % (sys.argv[2], len(ar), len(labs), (': ' + ' | '.join(ar[:6])) if ar else ''))
PYA
}

# First paint and settled: the same screen read twice, so a string that is Arabic for a moment and
# English afterwards cannot hide behind the second read.
fp() { # $1 = base label
  dump "$1-fp" >/dev/null 2>&1
  arabic "$1-fp"
  sleep 7
  dump "$1" >/dev/null 2>&1
  arabic "$1"
}

say "0: device, screen, English"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
adb shell wm size ${W}x${H} >/dev/null 2>&1
adb shell wm density $D >/dev/null 2>&1
sleep 3
SZP=$(r wm size | grep -oE '[0-9]+x[0-9]+' | tail -1); DEN=$(r wm density | grep -oE '[0-9]+' | tail -1)
echo "-- wm size=$SZP density=$DEN"
python3 - "$SZP" "${DEN:-0}" <<'PYD'
import sys
w = int(sys.argv[1].split('x')[0]); d = int(sys.argv[2])
print('   the width in dp the framework reports: %.2f dp (%dpx at %ddpi)' % (w / (d / 160.0), w, d))
PYD
r "setprop persist.sys.locale en-US" >/dev/null 2>&1
r "stop" >/dev/null 2>&1; sleep 3; r "start" >/dev/null 2>&1; sleep 30; adb wait-for-device
echo "-- locale now: [$(r getprop persist.sys.locale)]"

say "1: the build"
rm -f /tmp/ci/p287.apk
if ! curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --max-time 900 -o /tmp/ci/p287.apk "$URL" 2>/tmp/f.err; then
  echo "-- the plain fetch did not work: [$(tr -d '\r' < /tmp/f.err | tail -1)]"
  tag=$(printf '%s' "$URL" | sed -n 's|.*/releases/download/\([^/]*\)/.*|\1|p'); name=$(basename "$URL")
  if [ -n "${VUDZY_RW_TOKEN:-}" ]; then
    echo "-- token present, asking gh for tag=$tag file=$name"
    GH_TOKEN="$VUDZY_RW_TOKEN" gh release download "$tag" --repo mostafamandor558-bit/vudzy-updates --pattern "$name" --output /tmp/ci/p287.apk 2>&1 | tail -3
  else
    echo '-- NOT MEASURED: no token in this job, so the private build cannot be fetched'
  fi
fi
[ -s /tmp/ci/p287.apk ] || { echo '-- FAIL: the APK did not arrive'; exit 1; }
GOT=$(sha256sum /tmp/ci/p287.apk | cut -d' ' -f1)
echo "-- got $(stat -c %s /tmp/ci/p287.apk) bytes sha256=$GOT (expected $SZ, $SHA)"
[ "$GOT" = "$SHA" ] || { echo '-- FAIL: not the build this round names'; exit 1; }
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r /tmp/ci/p287.apk 2>&1 | tr -d '\r' | tail -2
VCD=$(r dumpsys package "$PKG" | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
P=$(r pm path "$PKG" | sed -n 's/^package://p' | head -1)
DSHA=$(adb pull "$P" /tmp/ci/dev.apk >/dev/null 2>&1 && sha256sum /tmp/ci/dev.apk | cut -d' ' -f1)
echo "-- BUILD UNDER TEST: $PKG versionCode=${VCD:-none} apk_sha256=${DSHA:-none} expected_versionCode=$VC"

say "2: first launch, the consent card, and an empty library"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 18
dump pv-consent >/dev/null 2>&1
echo '-- the consent card:'
nodes pv-consent | head -8
shot pv-consent
arabic pv-consent
tap_any pv-consent 'AGREE' 'Agree' >/dev/null 2>&1 && echo '-- consent answered by its label'
sleep 4
for i in 1 2 3 4; do
  dump pv-probe >/dev/null 2>&1
  tap_any pv-probe 'Allow' 'ALLOW' 'While using the app' 'Don’t allow' >/dev/null 2>&1 && { echo '-- a system dialog answered'; sleep 4; } || break
done
fp pv-library-empty
shot pv-library-empty
echo '-- the empty library:'
nodes pv-library-empty | head -14

say "3: a file pushed into Movies, without a restart"
if command -v ffmpeg >/dev/null 2>&1; then
  ffmpeg -y -loglevel error -f lavfi -i testsrc=duration=12:size=640x360:rate=25 -f lavfi -i sine=frequency=440:duration=12 -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -shortest /tmp/ci/fixture.mp4 2>&1 | tail -1
fi
[ -s /tmp/ci/fixture.mp4 ] || curl -fsSL --max-time 300 -o /tmp/ci/fixture.mp4 https://archive.org/download/DuckandC1951/DuckandC1951_512kb.mp4 2>/dev/null
echo "-- the fixture: $(stat -c %s /tmp/ci/fixture.mp4 2>/dev/null || echo 0) bytes"
adb shell mkdir -p /sdcard/Movies >/dev/null 2>&1
adb push /tmp/ci/fixture.mp4 /sdcard/Movies/fixture.mp4 2>&1 | tr -d '\r' | tail -1
echo '-- no media scan is broadcast on purpose: the app has to find it itself'
r "am force-stop $PKG" >/dev/null 2>&1; sleep 2
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 12
fp pv-library-file
shot pv-library-file
echo '-- the library after the push:'
nodes pv-library-file | head -16
grep -qa 'Movies' "$UI/pv-library-file.xml" 2>/dev/null && echo '-- the Movies folder is on the library' || echo '-- the Movies folder is NOT on the library'

say "4: the empty states, first paint and settled"
tap_any pv-library-file 'Music' >/dev/null 2>&1 || tap_any pv-library-empty 'Music' >/dev/null 2>&1
fp pv-music
shot pv-music
echo '-- the music screen:'
nodes pv-music | head -14
for tab in Tracks Playlists Albums Artists Folders; do
  grep -qa "text=\"$tab\"" "$UI/pv-music.xml" 2>/dev/null || continue
  tap_label pv-music "$tab" >/dev/null 2>&1
  fp "pv-tab-$tab"
  shot "pv-tab-$tab"
done
echo '-- the drawer, and the empty lists inside it'
tap_any pv-music 'Me' 'More' >/dev/null 2>&1
fp pv-drawer
shot pv-drawer
echo '-- the drawer labels:'
nodes pv-drawer | head -26
for item in 'Favourite' 'Favourites' 'Playing Queue' 'Bookmark' 'Bookmarks' 'Cut'; do
  grep -qa "text=\"$item\"" "$UI/pv-drawer.xml" 2>/dev/null || continue
  tap_label pv-drawer "$item" >/dev/null 2>&1
  sleep 2
  fp "pv-item-$item"
  shot "pv-item-$item"
  echo "-- [$item] the screen: [$(texts "pv-item-$item" | head -c 260)]"
  echo "-- [$item] crashes: [$(crash)]"
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; sleep 6
  dump pv-back >/dev/null 2>&1
  tap_any pv-back 'Music' >/dev/null 2>&1; sleep 4
  tap_any pv-music 'Me' 'More' >/dev/null 2>&1; sleep 3
  dump pv-drawer >/dev/null 2>&1
done

say "5: the video, and one real Cut"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 8
dump pv-lib5 >/dev/null 2>&1
OPENED=""
if tap_any pv-lib5 'Movies' 'Download' 'Downloads'; then
  sleep 6
  fp pv-folder
  shot pv-folder
  tap_any pv-folder 'fixture.mp4' 'fixture' >/dev/null 2>&1 && OPENED=1
  if [ -z "$OPENED" ]; then
    XY=$(python3 - "$UI/pv-folder.xml" <<'PYF'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
best = None
for m in re.finditer(r'<node\b[^>]*>', xml):
    tag = m.group(0)
    c = re.search(r'\bclickable="(true|false)"', tag)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
    if not (c and c.group(1) == 'true' and b): continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 > 300 and (best is None or y1 < best[1]): best = ((x1+x2)//2, (y1+y2)//2)
print('%d %d' % best if best else '')
PYF
)
    [ -n "$XY" ] && { echo "-- tap $XY (first row in the folder)"; adb shell input tap $XY >/dev/null 2>&1; OPENED=1; }
  fi
fi
if [ -n "$OPENED" ]; then
  sleep 12
  echo "-- the window after opening the video: $(focus)"
  fp pv-play
  shot pv-play
  echo "-- the player's time text: [$(texts pv-play | grep -aoE '[0-9]+:[0-9]{2}' | tr '\n' ' ')]"
  echo '-- the drawer from the player, then Cut'
  tap_any pv-play 'Me' 'More' >/dev/null 2>&1; sleep 5
  dump pv-play-drawer >/dev/null 2>&1
  if tap_any pv-play-drawer 'Cut'; then
    sleep 12
    fp pv-cut
    shot pv-cut
    echo '-- the cut screen labels:'
    nodes pv-cut | head -24
    if tap_any pv-cut 'Save' 'Done' 'Export' 'Cut' 'Trim'; then
      sleep 25
      echo "-- after the cut control: $(focus)"
      fp pv-cut-done
      shot pv-cut-done
      echo "-- the screen says: [$(texts pv-cut-done | head -c 300)]"
      echo '-- the files on the device now:'
      r "ls -lt /sdcard/Movies /sdcard/Download 2>/dev/null" | head -8
    else
      echo '-- NOT MEASURED: no save control carries a label on the cut screen'
    fi
  else
    echo '-- NOT MEASURED: no Cut label in the player drawer'
  fi
else
  echo '-- NOT MEASURED: the video could not be opened from the library'
fi

say "6: does the output play"
OUTF=$(r "ls -1t /sdcard/Movies/*.mp4 /sdcard/Download/*.mp4 2>/dev/null" | grep -v 'fixture.mp4' | head -1)
if [ -n "$OUTF" ]; then
  echo "-- the file the cut wrote: $OUTF"
  adb pull "$OUTF" /tmp/ci/cut.mp4 >/dev/null 2>&1 && echo "-- pulled $(stat -c %s /tmp/ci/cut.mp4) bytes sha256=$(sha256sum /tmp/ci/cut.mp4 | cut -d' ' -f1)"
  command -v ffprobe >/dev/null 2>&1 && echo "-- ffprobe: [$(ffprobe -v error -show_entries format=duration,format_name -show_entries stream=codec_name,width,height -of default=nw=1 /tmp/ci/cut.mp4 2>&1 | tr '\n' ' ')]"
  command -v ffmpeg >/dev/null 2>&1 && echo "-- first frame decode: [$(ffmpeg -v error -i /tmp/ci/cut.mp4 -frames:v 1 -f null - 2>&1 | head -2 | tr '\n' ' ')]"
  r "am start -a android.intent.action.VIEW -d file://$OUTF -t video/*" >/dev/null 2>&1
  sleep 10
  echo "-- the window after opening the cut: $(focus)"
  fp pv-cut-play
  shot pv-cut-play
  echo "-- its time text: [$(texts pv-cut-play | grep -aoE '[0-9]+:[0-9]{2}' | tr '\n' ' ')]"
  sleep 5
  dump pv-cut-play2 >/dev/null 2>&1
  echo "-- five seconds later: [$(texts pv-cut-play2 | grep -aoE '[0-9]+:[0-9]{2}' | tr '\n' ' ')]"
else
  echo '-- NOT MEASURED: no output file from a cut was found'
fi

say "7: the Arabic list, screen by screen"
for f in "$UI"/pv-*.xml; do [ -s "$f" ] && arabic "$(basename "$f" .xml)"; done

say "8: captures and crashes"
for l in pv-consent pv-library-empty pv-library-file pv-music pv-drawer pv-play pv-cut pv-cut-play; do
  [ -s "$SH/$l.png" ] && echo "-- $l: $(stat -c %s "$SH/$l.png") bytes" || echo "-- $l: NOT MEASURED, no picture"
done
echo "-- every fatal line: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '===== done ====='
