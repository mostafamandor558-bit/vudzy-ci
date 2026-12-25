#!/usr/bin/env bash
# One job only: does Cut produce a file that plays, on Player vc287.
# v2: case-insensitive dialogs (NOT NOW included), every dismissed dialog logged,
#     ffmpeg installed on the runner, fixture written and size-verified on the device.
# Nothing else is captured. No BACK key.

PKG=app.vd.player
UI=/tmp/ci/ui; mkdir -p "$UI"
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
  for set in 'agree|allow|ok|got it|continue|wait|موافق|سماح|حسناً|حسنا|تم|متابعة' 'not now|ليس الآن|لاحقاً|تخطي'; do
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

URL291='https://github.com/mostafamandor558-bit/vudzy-updates/releases/download/player-vc292-review/Player-1.27.31-vc292-x86_64-bbd6ed5f.apk'
SHA291=2de89a97fa46743a91a57e4559eb22daee3c23e6ea504fd47d837c140a68bd1c
URL292='https://github.com/mostafamandor558-bit/vudzy-updates/releases/download/player-vc293-review/Player-1.27.16-vc277-resigned-293-487972d4.apk'
SHA292=49f3450350c7839f8e44e42318b4dfd750af8709d7ed345f60edcb7f8555da65
SHOTS=/tmp/ci/shots; mkdir -p "$SHOTS"
shot() {
  adb exec-out screencap -p > "$SHOTS/$1.png" 2>/dev/null
  local sz; sz=$(stat -c %s "$SHOTS/$1.png" 2>/dev/null || echo 0)
  echo "-- shot $1: $sz bytes"
  if [ "$sz" -gt 1000 ]; then
    ffmpeg -y -loglevel error -i "$SHOTS/$1.png" -vf scale=420:-1 "$SHOTS/s-$1.png" 2>/dev/null
    [ -s "$SHOTS/s-$1.png" ] && echo "B64 s-$1.png $(base64 -w0 "$SHOTS/s-$1.png")"
  fi
}
fetch_apk() {
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 1 --max-time 600 -o "$3" "$1" 2>/tmp/f.err || {
    echo "-- plain fetch failed: [$(tr -d '\r' < /tmp/f.err | tail -1)]"
    tag=$(printf '%s' "$1" | sed -n 's|.*/releases/download/\([^/]*\)/.*|\1|p')
    [ -n "${VUDZY_RW_TOKEN:-}" ] && GH_TOKEN="$VUDZY_RW_TOKEN" gh release download "$tag" --repo mostafamandor558-bit/vudzy-updates --pattern "$(basename "$1")" --output "$3" 2>&1 | tail -2
  }
  [ -s "$3" ] || { echo "-- FAIL: the APK did not arrive"; exit 1; }
  local got; got=$(sha256sum "$3" | cut -d' ' -f1)
  echo "-- $(stat -c %s "$3") bytes sha256=$got"
  [ "$got" = "$2" ] || { echo "-- FAIL: the APK is not the expected build (want $2)"; exit 1; }
}

say "0: device"
echo "-- screen: [$(r wm size | tr '\n' ' ')] [$(r wm density | tr '\n' ' ')]"
echo "-- abilist: [$(r getprop ro.product.cpu.abilist | tr -d '\r')]"
echo "-- native bridge: [$(r getprop ro.dalvik.vm.native.bridge | tr -d '\r')]"
echo "-- sdk: [$(r getprop ro.build.version.sdk | tr -d '\r')]"

say "0b: quiet the system dialogs"
adb shell settings put global hide_error_dialogs 1 >/dev/null 2>&1
echo "-- hide_error_dialogs: [$(r settings get global hide_error_dialogs)]"

say "0c: ffmpeg on the runner"
if ! command -v ffmpeg >/dev/null 2>&1; then
  echo '-- installing ffmpeg'
  sudo apt-get update -qq >/dev/null 2>&1
  sudo apt-get install -y -qq ffmpeg >/dev/null 2>&1
fi
command -v ffmpeg >/dev/null 2>&1 && echo "-- ffmpeg: $(ffmpeg -version 2>&1 | head -1)" || echo '-- no ffmpeg'

say "1: vc292 in place, with a library to carry over"
fetch_apk "$URL291" "$SHA291" /tmp/ci/pbase.apk
adb uninstall "$PKG" >/dev/null 2>&1
adb install -r /tmp/ci/pbase.apk 2>&1 | tr -d '\r' | tail -1
VC1=$(r dumpsys package "$PKG" | grep -m1 -oE 'versionCode=[0-9]+')
echo "-- versionCode after the base install: [$VC1]"
FIT1=$(r dumpsys package "$PKG" | grep -m1 -oE 'firstInstallTime=[0-9-]+ [0-9:.]+')
echo "-- $FIT1"
ffmpeg -y -loglevel error -f lavfi -i testsrc=duration=12:size=640x360:rate=25 -f lavfi -i sine=frequency=440:duration=12 -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -shortest /tmp/ci/fixture.mp4 2>&1 | tail -1
FSZ=$(stat -c %s /tmp/ci/fixture.mp4 2>/dev/null || echo 0)
adb shell mkdir -p /sdcard/Movies >/dev/null 2>&1
adb shell rm -f /sdcard/Movies/fixture.mp4 >/dev/null 2>&1
adb push /tmp/ci/fixture.mp4 /sdcard/Movies/fixture.mp4 >/dev/null 2>&1
echo "-- fixture on the device: [$(r 'stat -c %s /sdcard/Movies/fixture.mp4')] bytes (host $FSZ)"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 15
ATLIB=""; DIALOGS=""
for i in $(seq 1 20); do
  dump step >/dev/null 2>&1 || { sleep 3; continue; }
  L=$(texts step)
  if echo "$L" | grep -qaiE 'folders|playlists|albums|artists|all videos|كل الفيديوهات|المجلدات'; then ATLIB=1; echo "-- [$i] the library is up: [$(echo "$L" | head -c 200)]"; break; fi
  FIRST=$(echo "$L" | tr '|' '\n' | grep -av '^$' | head -1 | head -c 70)
  if LAB=$(ans step); then
    DIALOGS="$DIALOGS | «$FIRST» -> $LAB"
    echo "-- [$i] dismissed «$FIRST» with «$LAB»"
    sleep 4; continue
  fi
  echo "-- [$i] no known control on: [$FIRST]"
  sleep 3
done
echo "-- dialogs dismissed before the update: [$DIALOGS ]"
echo "-- the library before the update: [$(texts step | head -c 300)]"
shot 01-base-library

say "2: the in-place update to vc293 (his own 1.27.16 file)"
fetch_apk "$URL292" "$SHA292" /tmp/ci/pnew.apk
echo "-- installing over the top, no uninstall:"
adb install -r /tmp/ci/pnew.apk 2>&1 | tr -d '\r' | tail -4
VC2=$(r dumpsys package "$PKG" | grep -m1 -oE 'versionCode=[0-9]+')
echo "-- versionCode after the update: [$VC2]"
echo "-- $FIT1 (before)"
echo "-- $(r dumpsys package "$PKG" | grep -m1 -oE 'firstInstallTime=[0-9-]+ [0-9:.]+') (after)"
echo "-- $(r dumpsys package "$PKG" | grep -m1 -oE 'lastUpdateTime=[0-9-]+ [0-9:.]+')"
echo "-- shared_prefs: [$(r 'ls -l /data/data/app.vd.player/shared_prefs 2>/dev/null | head -6' | tr '\n' ' ')]"
echo "-- databases: [$(r 'ls -l /data/data/app.vd.player/databases 2>/dev/null | head -6' | tr '\n' ' ')]"

say "3: it runs, and the first-run screens do not come back"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 12
dump post >/dev/null 2>&1
echo "-- first screen after the update: [$(texts post | head -c 300)]"
if echo "$(texts post)" | grep -qaiE 'before you start|allow vudzy|updates reach you'; then echo '-- NOTE: a first-run screen came back'; else echo '-- no first-run screen came back'; fi
shot 02-after-update

say "4: the library, the player, and the حسابي tab"
dump lib1 >/dev/null 2>&1
echo "-- the library: [$(texts lib1 | head -c 400)]"
shot 03-library
if tap_any lib1 'Folders' 'المجلدات' >/dev/null 2>&1; then
  sleep 4; dump fold >/dev/null 2>&1
  echo "-- the folders list: [$(texts fold | head -c 300)]"
  shot 04-folders
  tap_any fold 'Movies' >/dev/null 2>&1; sleep 4; dump foldm >/dev/null 2>&1
  echo "-- inside Movies: [$(texts foldm | head -c 300)]"
  shot 05-movies
fi
dump lib2 >/dev/null 2>&1
tap_any lib2 'الفيديوهات' 'All Videos' 'Videos' >/dev/null 2>&1 || echo '-- no all-videos label on the library'
sleep 4; dump vids >/dev/null 2>&1
echo "-- the all-videos list: [$(texts vids | head -c 300)]"
shot 06-all-videos
tap_any vids 'fixture' 'fixture.mp4' >/dev/null 2>&1 || { XY=$(first_row vids); [ -n "$XY" ] && adb shell input tap $XY >/dev/null 2>&1; }
sleep 12
dump play >/dev/null 2>&1
if LAB=$(ans play); then echo "-- dismissed «$(texts play | tr '|' '\n' | grep -av '^$' | head -1)» with «$LAB»"; sleep 3; dump play >/dev/null 2>&1; fi
echo "-- the player: [$(texts play | head -c 300)]"
echo "-- window: $(r dumpsys window | grep -m1 mCurrentFocus | tr -s ' ')"
shot 07-player
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 10
dump me0 >/dev/null 2>&1
echo "-- back on the library: [$(texts me0 | head -c 200)]"
if tap_any me0 'حسابي' 'Account' 'Me' >/dev/null 2>&1; then
  sleep 6; dump me1 >/dev/null 2>&1
  echo "-- the حسابي tab: [$(texts me1 | head -c 500)]"
  shot 08-account
  if ! echo "$(texts me1)" | grep -qaE 'Cut|Settings|Language|Share|Bookmark'; then
    echo '-- no drawer on the tab itself; trying its opener'
    for cand in 'More' 'Menu' 'More options'; do tap_any me1 "$cand" >/dev/null 2>&1 && { echo "-- opened with «$cand»"; break; }; done
    sleep 5; dump me2 >/dev/null 2>&1
    echo "-- after the opener: [$(texts me2 | head -c 500)]"
    shot 09-drawer
  fi
else
  echo '-- no حسابي tab found on the library'
fi

say "5: fatal lines"
echo "-- fatal lines: [$(r 'logcat -d -v brief' 2>/dev/null | grep -aE 'FATAL EXCEPTION|ANR in app\.vd' | tail -5 | tr '\n' '|' | head -c 500)]"
echo '===== done ====='
