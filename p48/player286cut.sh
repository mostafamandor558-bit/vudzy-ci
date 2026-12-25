#!/usr/bin/env bash
# Vudzy Player vc285 on the emulator, at the owner's own screen: 1224x2700 at 440dpi (445dp wide).
#
# What this round answers, in the order the round needs it:
#   1  the screen the app itself sees, in dp, read from the layout and from wm, so 445 against 408 is
#      settled by a number and not by an opinion
#   2  the library, the music screen and the More drawer, captured as files
#   3  the language: with the device in English, every label on the music screen and the drawer is
#      read out of the tree dump and scanned for Arabic characters. A still cannot answer this
#   4  function: launch, a real video played, the music screen and its tabs, the drawer's Cut,
#      Bookmark and Playing Queue, and any fatal line printed as it was written
#   5  one Cut, made for real, and the output file probed with ffprobe on the runner and then opened
#      in the player to see whether it plays
#
# No BACK key is pressed. Nothing here fixes the app.

PKG=app.vd.player
OUT=/tmp/ci; SH=$OUT/shots; UI=$OUT/ui
URL='https://github.com/mostafamandor558-bit/vudzy-updates/releases/download/player-vc286-review/Player-1.27.25-vc286-x86_64-2e663305.apk'
SHA=b2f45d8d97cc4741db2abb041afb7e1e769d74a80910f7a89880579efa6be5fe
SZ=14187420
VC=286
W=1224; H=2700; D=440
mkdir -p "$SH" "$UI"

say() { echo; echo "===== $* ====="; }
r() { adb shell "$@" 2>/dev/null | tr -d '\r'; }
focus() { r dumpsys window 2>/dev/null | grep -m1 -E 'mCurrentFocus' | tr -s ' '; }
crash() { r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in |AndroidRuntime' | tail -6 | tr '\n' '|' | head -c 600; }

shot() { # $1 = label: the picture, and a half-width copy in the log
  local lab=$1 f="$SH/$1.png" s="$SH/$1-s.png"
  adb exec-out screencap -p > "$f" 2>/dev/null
  if [ -s "$f" ]; then
    echo "-- shot $lab: $(stat -c %s "$f") bytes"
    if command -v ffmpeg >/dev/null 2>&1; then
      ffmpeg -y -loglevel error -i "$f" -vf scale=612:-1 "$s" 2>/dev/null || cp "$f" "$s"
    else
      cp "$f" "$s"
    fi
    echo "-- B64 $lab begin $(stat -c %s "$s") bytes"
    base64 -w 0 "$s" | fold -w 200 | sed "s/^/B64 $lab /"
    echo
    echo "-- B64 $lab end"
  else
    echo "-- shot $lab: NOT MEASURED, screencap wrote nothing"
  fi
}

dump() { # $1 = label
  local lab=$1 i
  for i in 1 2 3 4; do
    adb shell uiautomator dump /sdcard/pd.xml >/dev/null 2>&1
    adb pull /sdcard/pd.xml "$UI/$lab.xml" >/dev/null 2>&1
    if [ -s "$UI/$lab.xml" ] && grep -qa '<node' "$UI/$lab.xml"; then
      echo "-- dump $lab: $(grep -ao '<node' "$UI/$lab.xml" | wc -l) nodes, $(grep -ao 'text="[^"]' "$UI/$lab.xml" | wc -l) with text"
      return 0
    fi
    sleep 3
  done
  echo "-- dump $lab: FAILED, uiautomator produced nothing usable"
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
    t = re.search(r'\btext="([^"]*)"', tag)
    d = re.search(r'\bcontent-desc="([^"]*)"', tag)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
    c = re.search(r'\bclickable="(true|false)"', tag)
    if not b: continue
    lab = (t.group(1) if t else '') or (d.group(1) if d else '')
    if not lab.strip(): continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    out.append((y1, x1, lab, (x1+x2)//2, (y1+y2)//2, 'C' if c and c.group(1) == 'true' else '-', x2-x1, y2-y1))
out.sort()
for y, x, lab, cx, cy, cl, w, h in out:
    print('   %-4s at %4d,%4d  box %dx%d  %s' % (cl, cx, cy, w, h, lab[:150]))
PYN
}

tap_label() { # $1 = dump label, $2 = exact label
  local xy
  xy=$(python3 - "$UI/$1.xml" "$2" <<'PYT'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
want = sys.argv[2].strip()
for m in re.finditer(r'<node\b[^>]*>', xml):
    tag = m.group(0)
    t = re.search(r'\btext="([^"]*)"', tag)
    d = re.search(r'\bcontent-desc="([^"]*)"', tag)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
    if not b: continue
    for lab in ((t.group(1) if t else ''), (d.group(1) if d else '')):
        if lab and lab.strip() == want:
            x1, y1, x2, y2 = (int(v) for v in b.groups())
            print('%d %d' % ((x1+x2)//2, (y1+y2)//2)); raise SystemExit(0)
raise SystemExit(1)
PYT
)
  [ -z "$xy" ] && { echo "-- no node carries «$2», nothing was tapped"; return 1; }
  echo "-- tap $xy «$2»"
  adb shell input tap $xy >/dev/null 2>&1
}

tap_any() { # $1 = dump label, $2... = candidate labels; taps the first that exists
  local lab=$1; shift
  for c in "$@"; do
    if grep -qa "text=\"$c\"" "$UI/$lab.xml" 2>/dev/null || grep -qa "content-desc=\"$c\"" "$UI/$lab.xml" 2>/dev/null; then
      tap_label "$lab" "$c" && { echo "-- (matched candidate «$c»)"; return 0; }
    fi
  done
  return 1
}

say "0: the device, the screen, and English"
adb root >/dev/null 2>&1; sleep 3; adb wait-for-device
echo "-- adb: [$(adb shell id 2>/dev/null | tr -d '\r')] api=[$(r getprop ro.build.version.sdk)]"
adb shell wm size ${W}x${H} >/dev/null 2>&1
adb shell wm density $D >/dev/null 2>&1
sleep 3
SZP=$(r wm size | grep -oE '[0-9]+x[0-9]+' | tail -1)
DEN=$(r wm density | grep -oE '[0-9]+' | tail -1)
echo "-- wm size=$SZP density=$DEN"
python3 - "$SZP" "${DEN:-0}" <<'PYD'
import sys
try:
    w = int(sys.argv[1].split('x')[0]); d = int(sys.argv[2])
    print('   the width in dp the framework reports: %.2f dp (%dpx at %ddpi)' % (w / (d / 160.0), w, d))
except Exception as e:
    print('   could not compute the dp width: %s' % e)
PYD
echo '-- switching the device to English and restarting the framework'
r "setprop persist.sys.locale en-US" >/dev/null 2>&1
r "setprop persist.sys.language en" >/dev/null 2>&1
r "setprop persist.sys.country US" >/dev/null 2>&1
r "stop" >/dev/null 2>&1; sleep 3
r "start" >/dev/null 2>&1; sleep 30; adb wait-for-device
echo "-- locale now: [$(r getprop persist.sys.locale)] [$(r getprop ro.product.locale)]"
echo "-- the framework came back at: $(r wm size | tr '\n' ' ') / $(r wm density | tr '\n' ' ')"

say "1: the build"
echo "APK: $URL"
rm -f /tmp/ci/p285.apk
if ! curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --max-time 900 -o /tmp/ci/p285.apk "$URL" 2>/tmp/f.err; then
  echo "-- the plain fetch did not work: [$(tr -d '\r' < /tmp/f.err | tail -1)]"
  tag=$(printf '%s' "$URL" | sed -n 's|.*/releases/download/\([^/]*\)/.*|\1|p')
  name=$(basename "$URL")
  [ -n "${VUDZY_RW_TOKEN:-}" ] && GH_TOKEN="$VUDZY_RW_TOKEN" gh release download "$tag" --repo mostafamandor558-bit/vudzy-updates --pattern "$name" --output /tmp/ci/p285.apk 2>&1 | tail -2
fi
[ -s /tmp/ci/p285.apk ] || { echo '-- FAIL: the APK did not arrive'; exit 1; }
GOT=$(sha256sum /tmp/ci/p285.apk | cut -d' ' -f1)
echo "-- got $(stat -c %s /tmp/ci/p285.apk) bytes sha256=$GOT (expected $SZ bytes, $SHA)"
[ "$GOT" = "$SHA" ] || { echo '-- FAIL: this is not the build the round names'; exit 1; }
adb uninstall "$PKG" >/dev/null 2>&1 && echo '-- an older copy was removed' || echo '-- nothing was installed before this'
adb install -r /tmp/ci/p285.apk 2>&1 | tr -d '\r' | tail -2
VCD=$(r dumpsys package "$PKG" | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
P=$(r pm path "$PKG" | sed -n 's/^package://p' | head -1)
DSHA=$(adb pull "$P" /tmp/ci/dev.apk >/dev/null 2>&1 && sha256sum /tmp/ci/dev.apk | cut -d' ' -f1)
echo "-- BUILD UNDER TEST: $PKG versionCode=${VCD:-none} apk_sha256=${DSHA:-none} expected_versionCode=$VC delivered_sha256=$SHA"
echo "-- the certificate on the installed copy: [$( (ls -1 ${ANDROID_HOME:-$ANDROID_SDK_ROOT}/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1 | xargs -r -I{} {} verify --print-certs /tmp/ci/p285.apk 2>&1 | grep -m1 -i 'SHA-256 digest') || echo 'not read')]"

say "2: a real video on the device, so the player has something to play and cut"
if command -v ffmpeg >/dev/null 2>&1; then
  ffmpeg -y -loglevel error -f lavfi -i testsrc=duration=12:size=640x360:rate=25 -f lavfi -i sine=frequency=440:duration=12 -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -shortest /tmp/ci/fixture.mp4 2>&1 | tail -2
else
  curl -fsSL --max-time 300 -o /tmp/ci/fixture.mp4 https://archive.org/download/DuckandC1951/DuckandC1951_512kb.mp4 2>/dev/null
fi
[ -s /tmp/ci/fixture.mp4 ] && echo "-- the fixture: $(stat -c %s /tmp/ci/fixture.mp4) bytes" || echo '-- NOT MEASURED: no fixture video could be made'
adb shell mkdir -p /sdcard/Movies >/dev/null 2>&1
adb push /tmp/ci/fixture.mp4 /sdcard/Movies/fixture.mp4 2>&1 | tr -d '\r' | tail -1
r "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/fixture.mp4" >/dev/null 2>&1
adb shell pm grant "$PKG" android.permission.READ_MEDIA_VIDEO >/dev/null 2>&1 || true
adb shell pm grant "$PKG" android.permission.READ_MEDIA_AUDIO >/dev/null 2>&1 || true
adb shell pm grant "$PKG" android.permission.READ_EXTERNAL_STORAGE >/dev/null 2>&1 || true
sleep 3

say "3: launch, the library"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 22
echo "-- the window: $(focus)"
dump pv-first && { echo '-- the first screen after launch:'; nodes pv-first; }
shot pv-first
for i in 1 2 3; do
  if tap_any pv-first 'AGREE' 'Agree' 'أوافق' 'موافق'; then
    echo '-- the first-run card was answered by its label'
    sleep 6
    dump pv-after-agree >/dev/null 2>&1
    grep -qa 'Before you start' "$UI/pv-after-agree.xml" 2>/dev/null && echo '-- the card is still on screen after the tap' || echo '-- the card is gone; the library is clear'
    shot pv-after-agree
    break
  else
    echo "-- no first-run control carries a label on attempt $i"
    sleep 5; dump pv-first >/dev/null 2>&1
  fi
done
for i in 1 2 3 4; do
  dump pv-probe >/dev/null 2>&1
  if tap_any pv-probe 'Allow' 'ALLOW' 'While using the app' 'السماح' 'أثناء استخدام التطبيق' 'Don’t allow'; then
    echo '-- a system dialog was answered by its own label'
    sleep 5
  else
    break
  fi
done
dump pv-library && { echo '-- the library, every label:'; nodes pv-library; }
shot pv-library
python3 - "$UI/pv-library.xml" <<'PYA0'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
labs = set()
for m in re.finditer(r'<node\b[^>]*>', xml):
    for f in ('text', 'content-desc'):
        t = re.search(r'\b%s="([^"]*)"' % f, m.group(0))
        if t and t.group(1).strip():
            labs.add(t.group(1))
ar = sorted(l for l in labs if re.search(r'[\u0600-\u06FF]', l))
print('-- ARABIC ON THE LIBRARY (English device): %d of %d labels%s' % (len(ar), len(labs), (': ' + ' | '.join(ar[:10])) if ar else ''))
PYA0
python3 - "$UI/pv-library.xml" <<'PYW'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
bs = [(int(a), int(c)) for a, b, c, d in re.findall(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', xml)]
if bs:
    w = max(b[0] for b in bs)
    print('   the widest node in the layout is %dpx wide, and the root spans %dpx' % (w, max(b[0] for b in bs)))
else:
    print('   no bounds in the dump')
PYW
echo "-- any fatal line so far: [$(crash)]"

say "4: the music screen, in English"
if tap_any pv-library 'Music' 'الموسيقى' 'موسيقى' 'Songs'; then
  sleep 10
  dump pv-music && { echo '-- the music screen, every label:'; nodes pv-music; }
  shot pv-music
  echo "-- ARABIC IN THE MUSIC SCREEN: $(python3 - "$UI/pv-music.xml" <<'PYA'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
labs = set()
for m in re.finditer(r'<node\b[^>]*>', xml):
    for f in ('text', 'content-desc'):
        t = re.search(r'\b%s="([^"]*)"' % f, m.group(0))
        if t and t.group(1).strip():
            labs.add(t.group(1))
ar = sorted(l for l in labs if re.search(r'[\u0600-\u06FF]', l))
print('%d of %d labels carry Arabic characters%s' % (len(ar), len(labs), (': ' + ' | '.join(ar[:12])) if ar else ''))
PYA
)"
  echo '-- the five tabs on this screen, tapped one by one'
  for tab in Tracks Playlists Albums Artists Folders Songs الأغاني; do
    if grep -qa "text=\"$tab\"" "$UI/pv-music.xml" 2>/dev/null; then
      tap_label pv-music "$tab" >/dev/null 2>&1
      sleep 6
      dump "pv-music-$tab" >/dev/null 2>&1 && {
        echo "-- [$tab] the screen says: [$(texts "pv-music-$tab" | head -c 400)]"
        echo "-- [$tab] crashes: [$(crash)]"
      }
      shot "pv-music-$tab"
      dump pv-music >/dev/null 2>&1
    fi
  done
else
  echo '-- NOT MEASURED: no music control carries a label on the library screen'
fi

say "5: the More drawer"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 8
dump pv-lib2 >/dev/null 2>&1
if tap_any pv-lib2 'Me' 'More' 'المزيد' 'أنا'; then
  sleep 8
  dump pv-more && { echo '-- the drawer, every label:'; nodes pv-more; }
  shot pv-more
  echo "-- ARABIC IN THE DRAWER: $(python3 - "$UI/pv-more.xml" <<'PYA2'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
labs = set()
for m in re.finditer(r'<node\b[^>]*>', xml):
    for f in ('text', 'content-desc'):
        t = re.search(r'\b%s="([^"]*)"' % f, m.group(0))
        if t and t.group(1).strip():
            labs.add(t.group(1))
ar = sorted(l for l in labs if re.search(r'[\u0600-\u06FF]', l))
print('%d of %d labels carry Arabic characters%s' % (len(ar), len(labs), (': ' + ' | '.join(ar[:12])) if ar else ''))
PYA2
)"
  for item in 'Cut' 'Bookmark' 'Playing Queue' 'Bookmarks'; do
    if grep -qa "text=\"$item\"" "$UI/pv-more.xml" 2>/dev/null; then
      tap_label pv-more "$item" >/dev/null 2>&1
      sleep 8
      dump "pv-more-$item" >/dev/null 2>&1 && { echo "-- [$item] the screen says: [$(texts "pv-more-$item" | head -c 400)]"; nodes "pv-more-$item" | head -12; }
      shot "pv-more-$item"
      echo "-- [$item] crashes: [$(crash)]"
      adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; sleep 6
      dump pv-lib3 >/dev/null 2>&1
      tap_any pv-lib3 'Me' 'More' 'المزيد' 'أنا' >/dev/null 2>&1 && sleep 5 && dump pv-more >/dev/null 2>&1
    else
      echo "-- [$item] NOT MEASURED: no control with that label in the drawer"
    fi
  done
else
  echo '-- NOT MEASURED: no More control carries a label on the library screen'
fi

say "6: the video, and one real Cut"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 8
dump pv-lib4 >/dev/null 2>&1
echo "-- the library labels before opening the folder: [$(texts pv-lib4 | head -c 300)]"
OPENED=""
if tap_any pv-lib4 'Movies' 'Download' 'Downloads'; then
  sleep 8
  dump pv-folder && { echo '-- inside the folder:'; nodes pv-folder | head -14; }
  shot pv-folder
  if tap_any pv-folder 'fixture.mp4' 'fixture'; then
    OPENED=1
  else
    echo '-- the file row carries no label; opening the first clickable row in the list'
    XY=$(python3 - "$UI/pv-folder.xml" <<'PYF'
import re, sys
xml = open(sys.argv[1], encoding='utf-8', errors='replace').read()
best = None
for m in re.finditer(r'<node\b[^>]*>', xml):
    tag = m.group(0)
    c = re.search(r'\bclickable="(true|false)"', tag)
    b = re.search(r'\bbounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
    if not (c and c.group(1) == 'true' and b):
        continue
    x1, y1, x2, y2 = (int(v) for v in b.groups())
    if y1 > 300 and (best is None or y1 < best[1]):
        best = ((x1 + x2) // 2, y1, (x1 + x2) // 2, (y1 + y2) // 2)
if best:
    print('%d %d' % (best[0], best[3]))
PYF
)
    if [ -n "$XY" ]; then echo "-- tap $XY (first row in the folder)"; adb shell input tap $XY >/dev/null 2>&1; OPENED=1; fi
  fi
else
  echo '-- no folder row on the library; trying the file through the system intent'
  r "am start -a android.intent.action.VIEW -d file:///sdcard/Movies/fixture.mp4 -t video/*" >/dev/null 2>&1
  OPENED=1
fi
if [ -n "$OPENED" ]; then
  sleep 14
  echo "-- the window after opening the video: $(focus)"
  dump pv-play && { echo '-- the player screen:'; nodes pv-play | head -18; }
  shot pv-play
  echo "-- the player's own time text: [$(texts pv-play | grep -aoE '[0-9]+:[0-9]{2}' | tr '\n' ' ')]"
  echo '-- opening the drawer from the player and pressing Cut'
  dump pv-play2 >/dev/null 2>&1
  if tap_any pv-play2 'Me' 'More' 'المزيد'; then
    sleep 6
    dump pv-play-more >/dev/null 2>&1
    if tap_any pv-play-more 'Cut'; then
      sleep 12
      dump pv-cut && { echo '-- the cut screen:'; nodes pv-cut | head -22; }
      shot pv-cut
      if tap_any pv-cut 'Save' 'Done' 'Cut' 'Export' 'حفظ' 'قص'; then
        sleep 25
        echo "-- after pressing the cut control: $(focus)"
        dump pv-cut-done >/dev/null 2>&1 && echo "-- the screen says: [$(texts pv-cut-done | head -c 400)]"
        shot pv-cut-done
        echo '-- the files the cut left behind:'
        r "ls -lt /sdcard/Movies /sdcard/Download 2>/dev/null" | grep -aiE 'mp4|cut|trim' | head -8
      else
        echo '-- NOT MEASURED: no save or cut control carries a label on the cut screen'
      fi
    else
      echo '-- NOT MEASURED: no Cut label in the player drawer'
    fi
  else
    echo '-- NOT MEASURED: the player drawer has no label to open it'
  fi
fi

say "7: does the output of the cut play"
OUTF=$(r "ls -1t /sdcard/Movies/*.mp4 /sdcard/Download/*.mp4 2>/dev/null" | grep -v 'fixture.mp4' | head -1)
if [ -n "$OUTF" ]; then
  echo "-- the file the cut wrote: $OUTF"
  adb pull "$OUTF" /tmp/ci/cut.mp4 >/dev/null 2>&1 && echo "-- pulled $(stat -c %s /tmp/ci/cut.mp4) bytes sha256=$(sha256sum /tmp/ci/cut.mp4 | cut -d' ' -f1)"
  if command -v ffprobe >/dev/null 2>&1; then
    echo "-- ffprobe on the cut: [$(ffprobe -v error -show_entries format=duration,format_name -show_entries stream=codec_name,width,height -of default=nw=1 /tmp/ci/cut.mp4 2>&1 | tr '\n' ' ')]"
    echo "-- the first frame decodes: [$(ffmpeg -v error -i /tmp/ci/cut.mp4 -frames:v 1 -f null - 2>&1 | head -3 | tr '\n' ' ')]"
  else
    echo '-- ffprobe is not on this runner'
  fi
  r "am start -a android.intent.action.VIEW -d \"file://$OUTF\" -t \"video/*\"" >/dev/null 2>&1
  sleep 12
  echo "-- the window after opening the cut: $(focus)"
  dump pv-cut-play >/dev/null 2>&1 && { echo '-- the player on the cut:'; nodes pv-cut-play | head -16; echo "-- its position text: [$(texts pv-cut-play | grep -aoE '[0-9]+:[0-9]{2}' | tr '\n' ' ')]"; }
  shot pv-cut-play
  sleep 5
  dump pv-cut-play2 >/dev/null 2>&1 && echo "-- five seconds later the position text is: [$(texts pv-cut-play2 | grep -aoE '[0-9]+:[0-9]{2}' | tr '\n' ' ')]"
  echo "-- crashes around the cut playback: [$(crash)]"
else
  echo '-- NOT MEASURED: no output file from a cut was found on the device'
fi

say "7b: every Arabic label this round saw, screen by screen"
for f in "$UI"/pv-*.xml; do
  [ -s "$f" ] || continue
  python3 - "$f" <<'PYAR'
import re, sys
p = sys.argv[1]
xml = open(p, encoding='utf-8', errors='replace').read()
labs = set()
for m in re.finditer(r'<node\b[^>]*>', xml):
    for fld in ('text', 'content-desc'):
        t = re.search(r'\b%s="([^"]*)"' % fld, m.group(0))
        if t and t.group(1).strip():
            labs.add(t.group(1))
ar = sorted(l for l in labs if re.search(r'[\u0600-\u06FF]', l))
name = p.rsplit('/', 1)[-1].replace('.xml', '')
print('   %-26s %2d of %2d labels Arabic%s' % (name, len(ar), len(labs), (': ' + ' | '.join(ar[:6])) if ar else ''))
PYAR
done

say "8: what this round captured"
for l in pv-library pv-music pv-more pv-more-Cut pv-more-Bookmark pv-play pv-cut pv-cut-done pv-cut-play; do
  [ -s "$SH/$l.png" ] && echo "-- $l: $(stat -c %s "$SH/$l.png") bytes" || echo "-- $l: NOT MEASURED, no picture was written"
done
echo "-- every fatal line in the whole run: [$(r logcat -d -v brief 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -8 | tr '\n' '|' | head -c 800)]"
echo '===== done ====='
