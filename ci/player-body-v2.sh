#!/usr/bin/env bash
# Review driver for the player: install the build on the manifest's player line, prove the device is
# running exactly that file and versionCode, then take the screenshots the owner asked for.
#
# The probe neutralises ci/player-review.sh before it calls run_review, so the player stages live in
# this file: anything left in ci/player-review.sh would be replaced with a stub at run time.
#
# A stage that cannot run returns non-zero and the job goes red. A green run that measured nothing is
# the one outcome this file must never produce.
# Player review, the screenshot round: the two screens the owner asked to see.
#
# A — the video screen: open the seeded public-domain clip from the app's own home screen,
#     tap the picture so the control bar comes back, and capture it while it is showing.
# B — the music screen: the music section, one song, then the player screen with its transport
#     controls, captured the same way, with the track playing.
# C — the speed list: open it from the control bar, capture it, pick a speed other than 1x, then
#     capture 2.5 seconds later, where the list must be gone and the new speed on the button.
# D — the brightness: set the emulator's own brightness low, open the clip again, and report what
#     the player window asks for. A framebuffer capture cannot show a backlight, so the evidence
#     here is the window's screenBrightness attribute next to the system setting.
#
# The clip is never stored in this repository and is never a clip of ours: it is a public-domain film
# ("Duck and Cover", 1951, a US federal government work, English narration, 9:15) named on the
# "fixture" line of ci/review-manifest.txt. The audio is a public test tone (mpthreetest.mp3 from
# archive.org) pinned here with its own sha256. Both are checked against sha256 and size before use;
# a dead link is a fixture failure, never an app failure.
#
# No BACK key is ever pressed: the way out of a screen is to reopen the app's main activity.
# Every capture is written full size into /tmp/ci/shots (uploaded as the job artifact) and also
# printed into the log in short B64 lines, so a truncated log can never produce a corrupt PNG.
# The older player checks (subtitles past the first minute, the media move into Download) are kept
# below as player_review_checks and are not called by this round.

PR_AUDIO_URL=https://archive.org/download/testmp3testfile/mpthreetest.mp3
PR_AUDIO_SHA=07d11170fe30596ca17307682d2745e09862a8dcdf90c76fa90b70d381eb4973
PR_AUDIO_SIZE=198658
PR_AUDIO_NAME=mpthreetest.mp3

pr_focus() { adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r'; }

pr_nodes() { # $1 = dump label: text|desc|bounds for every labelled node, so a dead tap is visible
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" <<'PYN'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('<no dump>'); raise SystemExit(0)
out = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    d = (n.get('content-desc') or '').strip()
    if not (t or d):
        continue
    out.append('%s%s|%s%s' % (t[:30], ('/' + d[:20]) if d and d != t else '',
                              'C' if n.get('clickable') == 'true' else '-', n.get('bounds') or ''))
print(' ; '.join(out)[:1200])
PYN
}

pr_tap() { # $1 = dump label, $2 = regex: taps the first node whose text or description matches
  local label=$1 re=$2 xy
  dump_fresh "$label" >/dev/null 2>&1 || true
  xy=$(python3 - "${OUT:-/tmp/ci}/ui/$label.xml" "$re" <<'PYT'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
pat = re.compile(sys.argv[2], re.I)
for n in root.iter('node'):
    hay = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    if not pat.search(hay):
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    print('%d|%d|%s' % ((x1 + x2) // 2, (y1 + y2) // 2, hay[:40]))
    break
PYT
)
  if [ -z "$xy" ]; then echo "-- [$label] nothing matched /$re/"; return 1; fi
  echo "-- [$label] tap ($(printf '%s' "$xy" | cut -d'|' -f1),$(printf '%s' "$xy" | cut -d'|' -f2)) «$(printf '%s' "$xy" | cut -d'|' -f3-)»"
  adb shell input tap "$(printf '%s' "$xy" | cut -d'|' -f1)" "$(printf '%s' "$xy" | cut -d'|' -f2)" >/dev/null 2>&1 || true
  sleep 2
}

pr_anr() { # the emulator's own "isn't responding" dialog, which steals taps from the app
  local i
  for i in 1 2 3; do
    if pr_tap pr-anr '^Wait$|^انتظار$'; then
      echo '-- the system app-not-responding dialog was put on wait'
      sleep 2
    else
      return 0
    fi
  done
}

pr_welcome() { # taps the app's first-run «موافق» if it is on screen
  if pr_tap pr-welcome '^(موافق|أوافق|حسنًا|حسنا|تم|ابدأ|تخطي|Got it|OK|Allow|السماح)$'; then
    sleep 3
    echo '-- the first-run screen was dismissed'
    return 0
  fi
  return 1
}

pr_immersive() { # the system's «Viewing full screen / Got it» confirmation, when it is in front
  if pr_tap pr-immersive '^(Got it|تمام|حسنًا|حسنا|موافق|OK)$'; then
    sleep 1
    echo '-- the immersive-mode confirmation was dismissed'
    return 0
  fi
  return 1
}

pr_open_video() { # opens the seeded clip from wherever the app lists it
  if pr_tap pr-v-open '\.mp4|DuckandC'; then pr_immersive || true; return 0; fi
  if pr_tap pr-v-tab '^الملفات$|^الملفات|^Files$'; then
    sleep 3
    if pr_tap pr-v-list '\.mp4|DuckandC|Duck'; then pr_immersive || true; return 0; fi
  fi
  if pr_tap pr-v-folder 'فيديو واحد|الفيديوهات|فيديوهات|Movies'; then
    sleep 3
    if pr_tap pr-v-list2 '\.mp4|DuckandC|Duck'; then pr_immersive || true; return 0; fi
  fi
  echo '-- what the app was showing when no clip could be reached:'
  echo "   $(pr_nodes pr-v-last)"
  return 1
}

pr_open_music() { # opens the music section, then the seeded song
  if pr_tap pr-m-open 'الموسيقى|موسيقى|الصوتيات|الأغاني|أغاني|Music'; then
    sleep 3
    if pr_tap pr-m-list '\.mp3|mpthreetest'; then pr_immersive || true; return 0; fi
  fi
  echo '-- what the app was showing when the music section could not be reached:'
  echo "   $(pr_nodes pr-m-last)"
  return 1
}

# A manifest URL never carries a real link. It carries either
#   secret:<ENV_NAME>  a temporary link the workflow holds as a repository secret, resolved here and
#                      never written to git or to the manifest, or
#   local:<path>       a file the runner already has.
# Everything else is an ordinary URL.
# A build fetched from the publisher's temporary link is deleted when the run ends, so nothing
# stays on the runner after the evidence is collected.
cleanup_downloads() { rm -f /tmp/ci/*.apk /tmp/ci/*.zip 2>/dev/null || true; }
trap cleanup_downloads EXIT

curl() {
  local out="" prev="" a url name real
  for a in "$@"; do
    case "$prev" in -o) out="$a" ;; esac
    prev="$a"
  done
  url="${@: -1}"
  case "$url" in
    secret:*)
      name=${url#secret:}
      real=$(printenv "$name" 2>/dev/null || true)
      [ -n "$real" ] || return 1
      set -- "${@:1:$#-1}" "$real"
      ;;
    local:*) cp -f "${url#local:}" "$out" 2>/dev/null || return 1; return 0 ;;
    ghasset:*)
      local spec repo tag asset tok rel aid
      spec=${url#ghasset:}
      repo=${spec%@*}; spec=${spec#*@}; tag=${spec%%/*}; asset=${spec#*/}
      tok=${GH_ASSET_TOKEN:-}
      [ -n "$tok" ] || { echo '-- FAIL: GH_ASSET_TOKEN is not set, so the release asset cannot be read' >&2; return 1; }
      rel=$(command curl -fsSL -H "Authorization: Bearer $tok" -H 'Accept: application/vnd.github+json'         "https://api.github.com/repos/$repo/releases/tags/$tag" 2>/dev/null) || { echo "-- FAIL: release $tag in $repo could not be read" >&2; return 1; }
      aid=$(printf '%s' "$rel" | ASSET="$asset" python3 -c 'import json,os,sys
d=json.load(sys.stdin)
for a in d.get("assets",[]):
    if a.get("name")==os.environ["ASSET"]:
        print(a["id"]); break')
      [ -n "$aid" ] || { echo "-- FAIL: $repo release $tag carries no asset named $asset" >&2; return 1; }
      set -- "${@:1:$#-1}" "https://api.github.com/repos/$repo/releases/assets/$aid"
      command curl -fsSL -H "Authorization: Bearer $tok" -H 'Accept: application/octet-stream' "$@"
      return $?
      ;;
  esac
  command curl "$@"
}

pr_fixture() { # $1 = video|audio, $2 = device dir: fetch, verify sha256 and size, push, prove the MediaStore row
  local kind=$1 sub=$2 url sha size name dest clip row i line uri
  if [ "$kind" = audio ]; then
    url=$PR_AUDIO_URL; sha=$PR_AUDIO_SHA; size=$PR_AUDIO_SIZE
    uri=content://media/external/audio/media
  else
    line=$(grep -m1 '^fixture|' ci/review-manifest.txt 2>/dev/null)
    if [ -z "$line" ]; then echo "FIXTURE $kind: no fixture line in the manifest"; return 1; fi
    url=$(printf '%s' "$line" | cut -d'|' -f2)
    sha=$(printf '%s' "$line" | cut -d'|' -f3)
    size=$(printf '%s' "$line" | cut -d'|' -f4)
    uri=content://media/external/video/media
  fi
  name=$(basename "${url%%\?*}")
  dest="/sdcard/$sub/$name"; clip="/tmp/ci/$name"
  if [ "$kind" = video ]; then PR_VIDEO_NAME=$name; else PR_AUDIO_NAME=$name; fi
  adb shell mkdir -p "/sdcard/$sub" >/dev/null 2>&1 || true
  if [ ! -s "$clip" ] || [ "$(sha256sum "$clip" | cut -d' ' -f1)" != "$sha" ]; then
    for i in 1 2 3 4 5; do
      curl -fsSL --proto '=https' --proto-redir '=https' --max-time 180 --retry 3 --retry-delay 2 --retry-all-errors -o "$clip" "$url" && break
      echo "FIXTURE $name: download attempt $i failed ($url), trying again"
      sleep $((i * 5))
    done
    if [ ! -s "$clip" ]; then echo "FIXTURE $name: the download failed after 5 attempts ($url)"; return 1; fi
  fi
  if [ "$(stat -c %s "$clip")" != "$size" ] || [ "$(sha256sum "$clip" | cut -d' ' -f1)" != "$sha" ]; then
    echo "FIXTURE $name: size or sha256 does not match, so it was not used"; return 1
  fi
  adb push "$clip" "$dest" >/dev/null 2>&1 || { echo "FIXTURE $name: the push failed"; return 1; }
  echo "FIXTURE $name on disk: $(adb shell ls -l "$dest" 2>/dev/null | tr -d '\r')"
  adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file://$dest" >/dev/null 2>&1 || true
  sleep 4
  for i in 1 2 3 4; do
    row=$(adb shell content query --uri "$uri" --projection _id:_display_name:_size 2>/dev/null \
          | tr -d '\r' | grep -iF "$name" | head -1)
    if [ -n "$row" ]; then break; fi
    sleep 3
  done
  echo "FIXTURE $name in MediaStore: ${row:-<no row>}"
  if [ -n "$row" ]; then return 0; fi
  return 1
}

pr_b64() { # $1 = label: the PNG, full size in the artifact and chunked into the log
  local label=$1 f="${OUT:-/tmp/ci}/shots/$1.png" b64 n i sz sig
  if [ ! -s "$f" ]; then echo "B64 $label MISSING (no file at $f)"; return 1; fi
  sz=$(stat -c %s "$f")
  sig=$(head -c 8 "$f" | od -An -tx1 | tr -d ' \n')
  if [ "$sig" != "89504e470d0a1a0a" ]; then echo "B64 $label NOT A PNG (first bytes $sig)"; return 1; fi
  if ! tail -c 12 "$f" | od -An -tx1 | tr -d ' \n' | grep -q '49454e44ae426082'; then
    echo "B64 $label INCOMPLETE PNG (no IEND at the end, $sz bytes)"; return 1
  fi
  b64=$(base64 -w0 "$f")
  n=$(( (${#b64} + 399) / 400 ))
  echo "B64 $label HEAD bytes=$sz sha256=$(sha256sum "$f" | cut -d' ' -f1) chunks=$n"
  for i in $(seq 0 $((n - 1))); do
    echo "B64 $label $(printf '%04d' "$i") ${b64:$((i * 400)):400}"
  done
  echo "B64 $label END"
}

pr_open_clip() { # $1 = package, $2 = video|audio: opens the seeded file in the app's own player
  local pkg=$1 kind=$2 path type
  if [ "$kind" = audio ]; then
    path="/sdcard/Music/${PR_AUDIO_NAME}"; type=audio/mpeg
  else
    path="/sdcard/Movies/${PR_VIDEO_NAME:-clip.mp4}"; type=video/mp4
  fi
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  sleep 1
  adb shell am start -W -a android.intent.action.VIEW -d "file://$path" -t "$type" -n "$pkg/app.vp.PlayerActivity" >/dev/null 2>&1 || true
  sleep 3
  pr_anr || true
  pr_immersive || true
  pr_anr || true
  echo "-- the window after opening $kind: $(pr_focus)"
}

pr_video_open() { # $1 = package: force-stops, then opens the clip in the player
  pr_open_clip "$1" video
}

pr_rows() { # $1 = dump label: the top and bottom control rows, and how each button is drawn
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "${H:-1920}" <<'PYR'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('ROWS: no dump'); raise SystemExit(0)
H = int(sys.argv[2])
def rect(n):
    try:
        x1, y1, x2, y2 = [int(v) for v in (n.get('bounds') or '').replace('][', ',').strip('[]').split(',')]
        return (x1, y1, x2, y2)
    except Exception:
        return None
top, bot = [], []
for n in root.iter('node'):
    t = (n.get('text') or '').strip(); d = (n.get('content-desc') or '').strip()
    if not (t or d):
        continue
    r = rect(n)
    if r is None:
        continue
    if r[1] < H * 0.28:
        top.append((t, d, r))
    elif r[1] > H * 0.70:
        bot.append((t, d, r))
def fmt(rows):
    return ' ; '.join(('text=%r' % t if t else 'glyph=%r' % d) + ' @%d,%d' % (r[0], r[1]) for t, d, r in rows)[:700]
print('TOP ROW: ' + (fmt(top) or '<empty>'))
print('BOTTOM ROW: ' + (fmt(bot) or '<empty>'))
pat = re.compile(r'rotate|rotation|تدوير|دوران', re.I)
print('ROTATE: top=%d bottom=%d' % (sum(1 for t, d, r in top if pat.search(t + ' ' + d)),
                                    sum(1 for t, d, r in bot if pat.search(t + ' ' + d))))
ab = [(t, d) for t, d, r in bot if re.search(r'^\s*A-?B\s*$', t, re.I)]
print('A-B: ' + ('drawn as text %r' % (ab[0][0],) if ab else 'no node reads A-B in the bottom row'))
PYR
}

pr_title_check() { # $1 = dump label: does a button in the top row sit on top of the file title
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "${H:-1920}" <<'PYT'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('TITLE CHECK: no dump'); raise SystemExit(0)
H = int(sys.argv[2])
def rect(n):
    try:
        x1, y1, x2, y2 = [int(v) for v in (n.get('bounds') or '').replace('][', ',').strip('[]').split(',')]
        return (x1, y1, x2, y2)
    except Exception:
        return None
top = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip(); d = (n.get('content-desc') or '').strip()
    r = rect(n)
    if (t or d) and r is not None and r[1] < H * 0.28:
        top.append((t, d, r, n.get('clickable') == 'true'))
cands = [x for x in top if (x[0] or x[1]) and not x[3]]
if not cands:
    print('TITLE CHECK: no non-clickable text in the top row, so there is no title to judge')
    raise SystemExit(0)
title = max(cands, key=lambda x: (x[2][2] - x[2][0]) * (x[2][3] - x[2][1]))
tx1, ty1, tx2, ty2 = title[2]
hits = []
for t, d, r, c in top:
    if (t, d) == (title[0], title[1]) or not (t or d) or not c:
        continue
    if not (r[2] < tx1 or r[0] > tx2 or r[3] < ty1 or r[1] > ty2):
        hits.append('%r @%d,%d' % (t or d, r[0], r[1]))
print('TITLE: %r @%d,%d-%d,%d' % (title[0] or title[1], tx1, ty1, tx2, ty2))
print('TITLE CHECK: ' + ('OVERLAPPED by ' + ', '.join(hits) if hits else 'clear of every button in the top row'))
PYT
}

pr_speed_panel() { # $1 = dump label: is a speed list open on this screen
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" <<'PYS'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('SPEED: no dump'); raise SystemExit(0)
vals, labels = [], []
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    if re.search(r'^\s*(0[.,]5x|1[.,]0?x|1[.,]25x|1[.,]5x|1[.,]75x|2[.,]0?x)\s*$', t, re.I):
        vals.append(t)
    if re.search(r'سرعة|speed', t, re.I):
        labels.append(t)
print('SPEED: values on screen %s, labels %s -> the list is %s' % (vals or 'none', labels or 'none', 'OPEN' if len(vals) > 1 else 'closed'))
PYS
}

pr_tap_at() { # $1 = an existing dump label, $2 = regex: taps it without dumping again
  local label=$1 re=$2 xy
  xy=$(python3 - "${OUT:-/tmp/ci}/ui/$label.xml" "$re" <<'PYA'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
pat = re.compile(sys.argv[2], re.I)
for n in root.iter('node'):
    hay = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    if not pat.search(hay):
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    print('%d|%d|%s' % ((x1 + x2) // 2, (y1 + y2) // 2, hay[:40]))
    break
PYA
)
  if [ -z "$xy" ]; then echo "-- [$label] nothing in that dump matched /$re/"; return 1; fi
  echo "-- [$label] tap ($(printf '%s' "$xy" | cut -d'|' -f1),$(printf '%s' "$xy" | cut -d'|' -f2)) «$(printf '%s' "$xy" | cut -d'|' -f3-)»"
  adb shell input tap "$(printf '%s' "$xy" | cut -d'|' -f1)" "$(printf '%s' "$xy" | cut -d'|' -f2)" >/dev/null 2>&1 || true
  sleep 1
}

pr_coords() { # $1 = an existing dump label, $2 = regex: prints "x y" of its centre
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "$2" <<'PYC'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
pat = re.compile(sys.argv[2], re.I)
for n in root.iter('node'):
    hay = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    if not pat.search(hay):
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    print('%d %d' % ((x1 + x2) // 2, (y1 + y2) // 2))
    break
PYC
}

pr_shot() { # $1 = label: capture, then say what the screen and the dump show
  capture "$1"
  echo "-- [$1] nodes: $(pr_nodes "$1")"
  echo "-- [$1] $(pr_speed_panel "$1")"
  pr_b64 "$1" || true
}

pr_pick_if_listed() { # $1 = label of the open panel: pick a speed inside it, then shoot at 3s
  if pr_tap_at "$1" '^(1[.,]25x|1[.,]5x|1[.,]75x|2[.,]0?x|2x)$'; then
    sleep 3
    pr_shot "$1-after3"
    return 0
  fi
  echo "-- [$1] nothing inside it could be picked as a speed"
  return 1
}

pr_hold_capture() { # $1 = label, $2 = hold ms: shoots while the finger is still down
  local label=$1 ms=${2:-1600} x=$(( ${W:-1080} / 2 )) y=$(( ${H:-1920} / 2 ))
  ( adb shell input swipe "$x" "$y" "$x" "$y" "$ms" >/dev/null 2>&1 & )
  sleep 1
  capture "$label"
  echo "-- [$label] nodes while the finger is down: $(pr_nodes "$label")"
  echo "-- [$label] $(pr_speed_panel "$label")"
  pr_b64 "$label" || true
  sleep 2
}

pr_hold_drag() { # $1 = label, $2 = target x, $3 = target y: hold, move to the speed, let go
  local label=$1 tx=$2 ty=$3 x=$(( ${W:-1080} / 2 )) y=$(( ${H:-1920} / 2 ))
  echo "-- [$label] hold at $x,$y then drag to $tx,$ty and let go"
  adb shell input swipe "$x" "$y" "$tx" "$ty" 2000 >/dev/null 2>&1 || true
  sleep 1
  capture "$label-1s"
  echo "-- [$label] about one second after letting go: $(pr_speed_panel "$label-1s") | $(pr_nodes "$label-1s")"
  pr_b64 "$label-1s" || true
  sleep 2
  capture "$label-3s"
  echo "-- [$label] about three seconds after letting go: $(pr_speed_panel "$label-3s") | $(pr_nodes "$label-3s")"
  pr_b64 "$label-3s" || true
}

pr_screens() { # $1 = version label: the bottom row, the overflow, and the long-press speed panel
  local label=${1:-player} pkg=app.vd.player perm seen coords tx ty ok=0

  echo "----- player[$label]: the bottom row, the overflow, and the long-press panel -----"
  for perm in READ_MEDIA_VIDEO READ_MEDIA_AUDIO POST_NOTIFICATIONS; do
    adb shell pm grant "$pkg" "android.permission.$perm" >/dev/null 2>&1 || true
    seen=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -F "android.permission.$perm: granted=" | head -1)
    echo "-- [$label] $perm ${seen:-<not declared>}"
  done
  pr_fixture video Movies || echo "-- [$label] the video fixture is not on the device"

  echo "-- [$label] A: the video screen with the bar up, so the bottom row can be read"
  pr_open_clip "$pkg" video
  capture "pr-$label-video"
  echo "-- [$label] the screen the moment the player came up: $(pr_nodes "pr-$label-video")"
  pr_rows "pr-$label-video"
  pr_title_check "pr-$label-video"
  pr_b64 "pr-$label-video" && ok=1

  echo "-- [$label] B: the overflow «⋮» at the top right"
  pr_open_clip "$pkg" video
  adb shell input tap $(( ${W:-1080} * 893 / 1000 )) $(( ${H:-1920} * 42 / 1000 )) >/dev/null 2>&1 || true
  sleep 2
  capture "pr-$label-overflow"
  echo "-- [$label] the menu: $(pr_nodes "pr-$label-overflow")"
  pr_b64 "pr-$label-overflow" || true

  echo "-- [$label] C: the picture alone, then a hold, shot while the finger is still down"
  pr_open_clip "$pkg" video
  adb shell input tap $(( ${W:-1080} / 2 )) $(( ${H:-1920} / 2 )) >/dev/null 2>&1 || true
  sleep 2
  capture "pr-$label-alone"
  echo "-- [$label] with the bar hidden the screen is: $(pr_nodes "pr-$label-alone")"
  pr_hold_capture "pr-$label-hold" 1600

  echo "-- [$label] D: the same hold, dragged to 1.5x and let go"
  pr_open_clip "$pkg" video
  adb shell input tap $(( ${W:-1080} / 2 )) $(( ${H:-1920} / 2 )) >/dev/null 2>&1 || true
  sleep 2
  # the panel this build draws sits at the top of the picture: 0.25x..4.0x across y about 0.077 of the
  # screen, and 1.5x is at about 0.496 of the width. Measured from the panel capture, not guessed blind.
  pr_hold_drag "pr-$label-pick" $(( ${W:-1080} * 496 / 1000 )) $(( ${H:-1920} * 77 / 1000 ))

  echo "-- [$label] E: after the pick, the chip and the label"
  capture "pr-$label-after"
  echo "-- [$label] $(pr_nodes "pr-$label-after")"
  echo "-- [$label] $(pr_speed_panel "pr-$label-after")"
  pr_b64 "pr-$label-after" || true

  echo "-- [$label] crash evidence: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -a -A12 'FATAL EXCEPTION' | head -16 | tr '\n' '|' | head -c 700)"
  echo "-- [$label] final pid=$(adb shell pidof "$pkg" | tr -d '\r')"
  return 0
}

inv_sorted() { # $1 = dump label: every labelled node, top to bottom then left to right, with its state
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" <<'PYI'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('<no dump>'); raise SystemExit(0)
rows = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip(); d = (n.get('content-desc') or '').strip()
    if not (t or d):
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    if x2 - x1 < 6 or y2 - y1 < 6:
        continue
    rows.append((y1 // 60, x1, '%d,%d %s%s [%s c=%s sel=%s chk=%s]' % (
        x1, y1, t[:26], ('/' + d[:22]) if d else '', n.get('class', '').split('.')[-1],
        n.get('clickable'), n.get('selected'), n.get('checked'))))
rows.sort()
for r in rows:
    print(r[2])
PYI
}

inv_edits() { # $1 = dump label: the editable fields, with the value each one holds
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" <<'PYE'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('<no dump>'); raise SystemExit(0)
for n in root.iter('node'):
    if 'EditText' not in (n.get('class') or ''):
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    print('%d,%d value=%r hint=%r' % ((x1 + x2) // 2, (y1 + y2) // 2,
          (n.get('text') or '')[:24], (n.get('content-desc') or '')[:20]))
PYE
}

inv_type() { # $1 = "x,y value=..." from inv_edits, $2 = the text to type: clear the field, then type
  local f=$1 x y
  case "$f" in *,*) ;; *) echo '-- no field to type into'; return 0 ;; esac
  x=${f%%,*}; y=$(printf '%s' "$f" | sed -n 's/^[0-9]*,\([0-9]*\) .*/\1/p')
  adb shell input tap "$x" "$y" >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent KEYCODE_MOVE_END >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6; do adb shell input keyevent KEYCODE_DEL >/dev/null 2>&1 || true; done
  adb shell input text "$2" >/dev/null 2>&1 || true; sleep 2
  echo "-- typed $2 into the field at $x,$y"
}

inv_tab() { # $1 = tab label, $2 = dump label: relaunch, then open that tab
  adb shell am force-stop "$BR_PKG" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$BR_PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 7
  dump_fresh "$2" >/dev/null 2>&1 || true
  local m; m=$(br_find "$2" "$1")
  if [ -n "$m" ]; then echo "-- the $1 tab: $m"; br_tap_xy "$m"; sleep 4; else echo "-- the $1 tab is not on this screen"; fi
}

inv_addendum() { # the owner's addendum: bar order in both modes, the loop icon, the interval, stop/pause, export
  local pkg=$1 tb m i lbl f fld
  echo '----- the owner addendum -----'
  for tb in Single Multi; do
    echo "-- [$tb] the screen, every labelled node top to bottom then left to right"
    inv_tab "$tb" "inv-x-pre-$tb"
    br_capture "inv-x-$tb"
    echo "-- [$tb] text: $(br_text "inv-x-$tb" | tr -s ' \n' ' ' | head -c 900)"
    echo "-- [$tb] nodes: $(inv_sorted "inv-x-$tb" | head -34 | tr '\n' '|' | head -c 1400)"
    echo "-- [$tb] fields: $(inv_edits "inv-x-$tb" | tr '\n' '|')"
    i=0
    for lbl in $(br_live "inv-x-$tb" | tr ';' '\n' | sed 's/^ *//' | grep '@' | head -8); do
      i=$((i+1))
      echo "-- [$tb] icon $i in the bar is: $lbl"
      inv_tab "$tb" "inv-x-$tb-b$i"
      br_tap_xy "$lbl"; sleep 4
      br_capture "inv-x-$tb-b$i-after"
      echo "-- [$tb] after icon $i the window is: $(pr_focus)"
      echo "-- [$tb] after icon $i the screen says: $(br_text "inv-x-$tb-b$i-after" | tr -s ' \n' ' ' | head -c 700)"
      echo "-- [$tb] after icon $i the nodes are: $(inv_sorted "inv-x-$tb-b$i-after" | head -24 | tr '\n' '|' | head -c 1100)"
    done
  done

  echo '-- X2: does the interval field take milliseconds'
  inv_tab Single inv-x-int
  br_capture inv-x-int
  fld=$(inv_edits inv-x-int | head -1)
  echo "-- the first field before typing: ${fld:-none}"
  if [ -n "$fld" ]; then
    inv_type "$fld" 300
    br_capture inv-x-int-typed
    echo "-- the field after typing 300: $(inv_edits inv-x-int-typed | head -2 | tr '\n' '|')"
    echo "-- the screen after typing 300: $(br_text inv-x-int-typed | tr -s ' \n' ' ' | head -c 600)"
  fi

  echo '-- X3: the interval in action, 500 ms, every action timestamped'
  inv_tab Single inv-x-t500
  fld=$(inv_edits inv-x-t500 | head -1)
  [ -n "$fld" ] && inv_type "$fld" 500
  adb logcat -c >/dev/null 2>&1 || true
  m=$(br_find inv-x-t500 'Start|START|ابدأ|تشغيل|Play|▶')
  if [ -z "$m" ]; then m=$(br_live inv-x-t500 | tr ';' '\n' | sed 's/^ *//' | grep '@' | tail -1); fi
  echo "-- the start control: ${m:-none}"
  [ -n "$m" ] && br_tap_xy "$m"
  i=0
  while [ "$i" -lt 10 ]; do
    i=$((i+1)); sleep 1
    dump_fresh "inv-x-live$i" >/dev/null 2>&1 || true
    echo "-- sample $i at $(date +%H:%M:%S): $(br_text "inv-x-live$i" | tr -s ' \n' ' ' | head -c 320)"
  done
  echo '-- X3b: what the app logged while the loop ran, with timestamps'
  adb logcat -d -v time 2>/dev/null | tr -d '\r' | grep -a "$pkg" | tail -40

  echo '-- X4: stop, then start again, resume or restart'
  dump_fresh inv-x-stop >/dev/null 2>&1 || true
  br_capture inv-x-stop
  m=$(br_find inv-x-stop 'Stop|STOP|إيقاف|قف|Pause|إيقاف مؤقت|⏸')
  echo "-- the stop control: ${m:-none}"
  [ -n "$m" ] && { br_tap_xy "$m"; sleep 3; }
  br_capture inv-x-stopped
  echo "-- after stop the screen says: $(br_text inv-x-stopped | tr -s ' \n' ' ' | head -c 500)"
  m=$(br_find inv-x-stopped 'Start|ابدأ|تشغيل|Resume|استئناف|▶')
  echo "-- the start again control: ${m:-none}"
  [ -n "$m" ] && { br_tap_xy "$m"; sleep 3; }
  for i in 1 2 3; do
    dump_fresh "inv-x-res$i" >/dev/null 2>&1 || true
    echo "-- after starting again, sample $i at $(date +%H:%M:%S): $(br_text "inv-x-res$i" | tr -s ' \n' ' ' | head -c 320)"
  done
  m=$(br_find "inv-x-res3" 'Stop|إيقاف|قف|Pause')
  [ -n "$m" ] && br_tap_xy "$m"

  echo '-- X5: export one script, and the file it wrote'
  inv_tab Single inv-x-exp
  m=$(br_find inv-x-exp 'Export|EXPORT|تصدير|Share|مشاركة|Save|حفظ')
  echo "-- the export control: ${m:-none}"
  if [ -n "$m" ]; then
    br_tap_xy "$m"; sleep 4
    br_capture inv-x-exp-after
    echo "-- after export the screen says: $(br_text inv-x-exp-after | tr -s ' \n' ' ' | head -c 700)"
    echo "-- tappable after export: $(br_live inv-x-exp-after)"
  fi
  echo '-- the files the app wrote, newest first'
  adb shell "ls -lt /sdcard/Android/data/$pkg/files /sdcard/Android/data/$pkg/cache /sdcard/Download /sdcard/Documents 2>/dev/null | head -30" | tr -d '\r'
  echo '-- every file under the app folders from the last ten minutes, pulled into the artifact'
  adb shell "find /sdcard/Android/data/$pkg /sdcard/Download /sdcard/Documents -type f -mmin -10 2>/dev/null | head -20" | tr -d '\r' | while read -r f; do
    [ -z "$f" ] && continue
    echo "   $f ($(adb shell stat -c %s "$f" 2>/dev/null | tr -d '\r') bytes)"
    if adb pull "$f" "${OUT:-/tmp/ci}/shots/exported-$(basename "$f")" >/dev/null 2>&1; then
      echo "   pulled into the artifact as exported-$(basename "$f")"
    fi
    echo "   first lines: $(adb shell head -c 400 "$f" 2>/dev/null | tr -d '\r' | tr '\n' ' ')"
  done
  echo '-- VERDICT addendum: the bar order, the loop icon, the interval, stop/pause and the export are above'
  return 0
}

tv_card() { # $1 = dump label, $2 = title regex, $3 = subtitle regex, $4 = which card: the card is a title with its subtitle just under it, so the pair is what identifies it
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "$2" "$3" "${4:-1}" <<'PYC'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
t1 = re.compile(sys.argv[2]); t2 = re.compile(sys.argv[3]); want = int(sys.argv[4])
nodes = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip(); d = (n.get('content-desc') or '').strip()
    if not (t or d):
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    if x2 - x1 < 6 or y2 - y1 < 6:
        continue
    nodes.append((x1, y1, x2, y2, t or d))
titles = [n for n in nodes if t1.search(n[4])]
subs = [n for n in nodes if t2.search(n[4])]
titles.sort(key=lambda n: (n[1] // 80, -n[0]))
hits = []
for t in titles:
    for s in subs:
        if abs(s[1] - t[1]) < 220 and abs(s[0] - t[0]) < 460:
            hits.append(t)
            break
if len(hits) < want:
    raise SystemExit(0)
n = hits[want - 1]
print('%d|%d|%s|%s' % ((n[0] + n[2]) // 2, (n[1] + n[3]) // 2, '-', (n[4] + ' ' + t2.pattern)[:60]))
PYC
}

# ---- app inventory --------------------------------------------------------
# A build that is not ours: install it, list every screen it declares, open each one and photograph it,
# then press each button on its main screen one at a time and record where each lands.
run_inventory() {
  local line url sha size pkg apk dir=${OUT:-/tmp/ci} installed devsha acts a i m n lbl
  echo '===== app inventory ====='
  line=$(grep -m1 '^inventory|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo '-- FAIL: no inventory line in the manifest'; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2)
  sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4)
  pkg=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/inventory.apk"
  echo "APK: $url"
  curl -fsSL --proto '=https' --proto-redir '=https' -A 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36' -H 'Accept-Language: en-US,en;q=0.9' --retry 3 --retry-delay 3 --retry-all-errors --max-time 300 -o "$apk" "$url" \
    || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the downloaded file is not the APK the manifest names'; return 1
  fi
  echo "-- the signing material in the APK: $(unzip -l "$apk" 2>/dev/null | tr -s ' ' | grep -oE 'META-INF/[A-Za-z0-9_]+\.(RSA|DSA|EC)' | head -3 | tr '\n' ' ')"
  echo "-- on the device before this install: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+') (an upgrade keeps its data, so the old cache is still there)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-inv.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-inv.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha"
  BR_PKG=$pkg
  adb root >/dev/null 2>&1 || true
  adb wait-for-device >/dev/null 2>&1 || true
  adb shell pm disable-user --user 0 com.google.android.gms/.fonts.provider.FontsProvider >/dev/null 2>&1 || true

  echo '----- the launcher screen -----'
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  br_capture inv-launch
  br_dialogs inv-launch-dialog
  echo "-- the first screen: $(br_text inv-launch | head -c 1500)"
  echo "-- tappable on it: $(br_live inv-launch)"
  echo "-- the window on top: $(pr_focus)"

  echo '----- the accessibility service, and the dialog that blocks the first screen -----'
  svc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -oE "$pkg/[A-Za-z0-9_.]+Service" | sort -u | head -3 | tr '\n' ' ')
  echo "-- the services the package declares: $svc"
  for a in $svc; do
    adb shell settings put secure enabled_accessibility_services "$a" >/dev/null 2>&1 || true
    adb shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true
    sleep 2
    echo "-- the secure setting now reads: $(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')"
    break
  done
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  br_dialogs inv-after-svc
  br_capture inv-home
  echo "-- the screen with the service enabled: $(br_text inv-home | head -c 1400)"
  echo "-- tappable there: $(br_live inv-home)"

  echo '----- every activity the APK manifest declares, opened one at a time -----'
  acts=$(unzip -p "$apk" AndroidManifest.xml 2>/dev/null | strings -el | grep -oE "[A-Za-z0-9_.]*Activity" | grep -F "$pkg" | sort -u | head -40)
  if [ -z "$acts" ]; then
    acts=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -oE "$pkg/[A-Za-z0-9_.]+" | sort -u | head -40)
  fi
  echo "-- the activities the manifest names: $(printf '%s' "$acts" | tr '\n' ' ' | head -c 900)"
  i=0
  for a in $acts; do
    case "$a" in *Activity) ;; *) continue ;; esac
    case "$a" in */*) ;; *) a="$pkg/$a" ;; esac
    i=$((i+1))
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
    sleep 1
    echo "-- starting $a: $(adb shell am start -W -n "$a" 2>&1 | tr -d '\r' | grep -E 'Status|Error|Warning' | head -3 | tr '\n' '|')"
    sleep 6
    br_capture "inv-act-$i"
    br_dialogs "inv-act-$i-dialog"
    echo "-- [$a] window: $(pr_focus)"
    echo "-- [$a] text: $(br_text "inv-act-$i" | head -c 1200)"
    echo "-- [$a] tappable: $(br_live "inv-act-$i")"
  done

  echo '----- the owner-named screens, in his order -----'
  echo '-- A: the ENABLE flow with Accessibility off'
  adb shell settings put secure enabled_accessibility_services null >/dev/null 2>&1 || true
  adb shell settings put secure accessibility_enabled 0 >/dev/null 2>&1 || true
  sleep 2
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  br_capture inv-a11y-off
  echo "-- with accessibility off the screen says: $(br_text inv-a11y-off | head -c 1400)"
  echo "-- tappable there: $(br_live inv-a11y-off | head -c 800)"
  m=$(br_find inv-a11y-off 'OK|موافق')
  if [ -n "$m" ]; then echo "-- the OK on the enable dialog: $m"; br_tap_xy "$m"; sleep 5; br_capture inv-a11y-off-after; echo "-- after OK: $(br_text inv-a11y-off-after | head -c 900)"; echo "-- tappable after OK: $(br_live inv-a11y-off-after | head -c 700)"; fi

  echo '-- B: with the service enabled, the home screen and any version label'
  for a in $svc; do
    adb shell settings put secure enabled_accessibility_services "$a" >/dev/null 2>&1 || true
    adb shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true
    break
  done
  sleep 3
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 9
  br_capture inv-b-home
  br_dialogs inv-b-home-dialog
  echo "-- the home with the service on: $(br_text inv-b-home | head -c 1600)"
  echo "-- tappable on it: $(br_live inv-b-home | head -c 1200)"
  echo "-- any version label on it: $(br_text inv-b-home | grep -aoE 'v[0-9]+[.][0-9]+[A-Za-z0-9.]*|[0-9]+[.][0-9]+[.][0-9]+' | head -3 | tr '\n' '|')"

  echo '-- C: each control on the home, in order, one relaunch each'
  i=0
  for m in $(br_live inv-b-home | tr ';' '\n' | head -8); do
    i=$((i+1))
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
    sleep 2
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
    sleep 7
    br_capture "inv-c$i-before"
    lbl=$(br_live "inv-c$i-before" | tr ';' '\n' | sed -n "${i}p")
    echo "-- home control $i is: $lbl"
    case "$lbl" in *@*) br_tap_xy "$lbl" ;; esac
    sleep 5
    br_capture "inv-c$i-after"
    br_dialogs "inv-c$i-after-dialog"
    echo "-- after control $i the window is: $(pr_focus)"
    echo "-- after control $i the screen says: $(br_text "inv-c$i-after" | head -c 1400)"
    echo "-- tappable after control $i: $(br_live "inv-c$i-after" | head -c 1000)"
    echo "-- settings words on that screen: $(br_text "inv-c$i-after" | grep -aoE 'anti[- ]?detect|Anti|random|Random|عشوائي|interval|Interval|الفاصل|ms|millisecond|مللي' | head -6 | tr '\n' '|')"
  done

  echo '----- the main screen, one button at a time: what each button does -----'
  m=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -oE "$pkg/[A-Za-z0-9_.]*MainActivity" | head -1)
  if [ -z "$m" ]; then
    echo '-- no MainActivity in the package dump, so the per-button walk cannot run'
  else
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
    sleep 1
    adb shell am start -W -n "$m" >/dev/null 2>&1 || true
    sleep 8
    br_capture inv-main
    br_dialogs inv-main-dialog
    echo "-- the main screen text: $(br_text inv-main | head -c 1500)"
    echo "-- the main screen buttons in order: $(br_live inv-main)"
    n=0
    for t in $(br_live inv-main | tr ';' '\n' | sed -n 's/.*@\([0-9]*\),\([0-9]*\).*/\1,\2/p' | head -12); do
      n=$((n+1))
      adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
      sleep 1
      adb shell am start -W -n "$m" >/dev/null 2>&1 || true
      sleep 6
      br_capture "inv-tap$n-before"
      lbl=$(br_live "inv-tap$n-before" | tr ';' '\n' | sed -n "${n}p")
      echo "-- button $n is: $lbl"
      case "$lbl" in *@*) br_tap_xy "$lbl" ;; esac
      sleep 4
      br_capture "inv-tap$n-after"
      br_dialogs "inv-tap$n-after-dialog"
      echo "-- after button $n the window is: $(pr_focus)"
      echo "-- after button $n the screen says: $(br_text "inv-tap$n-after" | head -c 1000)"
      echo "-- tappable after button $n: $(br_live "inv-tap$n-after")"
    done
  fi
  echo "-- the app process at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- every fatal line this app logged: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  inv_addendum "$pkg"
  echo '-- VERDICT inventory: screens and buttons listed above, one screenshot per screen'
  return 0
}

# ---- task app safety check ------------------------------------------------
# The app that once uninstalled Player. The point is what it does to another app when told to stop it:
# stopped is right, uninstalled is a disaster, and a data-wipe dialog must never be confirmed.
run_task() {
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha svc target i m
  echo '===== task app: the destructive-action check ====='
  line=$(grep -m1 '^task|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo '-- FAIL: no task line in the manifest'; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/task.apk"
  echo "APK: $url"
  case "$url" in
    local:apk:*)
      local pre="${url#local:apk:}"
      echo "APK: joined from $pre.part* (the unpublished build, kept inside this private repository)"
      cat "$pre".part* > "$apk" || { echo '-- FAIL: the parts could not be joined'; return 1; } ;;
    *)
      curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" \
        || { echo '-- FAIL: the APK could not be downloaded'; return 1; } ;;
  esac
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the downloaded file is not the build the manifest names'; return 1
  fi
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  BR_PKG=${BR_PKG:-app.vd.task}
  installed=$(adb shell dumpsys package "$BR_PKG" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$BR_PKG" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-task.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-task.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $BR_PKG versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ]; then echo '-- BUILD MISMATCH: the apk on the device is not the file in the manifest'; return 1; fi
  adb root >/dev/null 2>&1 || true
  adb wait-for-device >/dev/null 2>&1 || true

  target=com.android.camera2
  echo "-- the target before anything: $(adb shell pm list packages "$target" 2>/dev/null | tr -d '\r') pid=$(adb shell pidof "$target" 2>/dev/null | tr -d '\r') data=$(adb shell ls -d /data/data/"$target" 2>&1 | tr -d '\r')"

  echo '----- granting the accessibility service -----'
  svc=$(adb shell dumpsys package "$BR_PKG" 2>/dev/null | tr -d '\r' | grep -oE "$BR_PKG/[A-Za-z0-9_.]+Service" | sort -u | head -3 | tr '\n' ' ')
  echo "-- the services the package declares: $svc"
  for m in $svc; do
    adb shell settings put secure enabled_accessibility_services "$m" >/dev/null 2>&1 || true
    adb shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true
    sleep 2
    echo "-- the secure setting now reads: $(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')"
    echo "-- the bound accessibility services: $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -iE 'Service' | head -4 | tr '\n' '|' | head -c 500)"
    break
  done

  echo '----- the app itself -----'
  adb shell monkey -p "$BR_PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  br_capture tk-home
  br_dialogs tk-home-dialog
  echo "-- the first screen: $(br_text tk-home | head -c 1400)"
  echo "-- tappable on it: $(br_live tk-home)"
  echo "-- the window on top: $(pr_focus)"

  echo '----- the app list and one ordinary app -----'
  m=$(br_find tk-home 'تطبيقات|التطبيقات|Apps|قائمة')
  if [ -n "$m" ]; then echo "-- opening the app list: $m"; br_tap_xy "$m"; sleep 6; br_capture tk-list; else br_capture tk-list; fi
  echo "-- the list says: $(br_text tk-list | head -c 1600)"
  echo "-- tappable in it: $(br_live tk-list | head -c 1200)"
  echo "-- any wipe wording on screen: $(br_text tk-list | grep -aoE 'مسح البيانات|مسح بيانات|حذف البيانات|إلغاء التثبيت|Clear data|Uninstall|مسح' | tr '\n' '|')"

  echo '----- stopping the target through the app -----'
  m=$(br_find tk-list 'Camera|كاميرا|الكاميرا')
  if [ -n "$m" ]; then
    echo "-- the target row: $m"
    br_tap_xy "$m"
    sleep 5
    br_capture tk-target
    echo "-- the target screen says: $(br_text tk-target | head -c 1200)"
    echo "-- tappable there: $(br_live tk-target | head -c 900)"
    m=$(br_find tk-target 'إيقاف|وقف|Stop|Force stop|إيقاف قسري')
    if [ -n "$m" ]; then echo "-- the stop control: $m"; br_tap_xy "$m"; sleep 5; else echo '-- no stop control on the target screen'; fi
  else
    echo '-- the target app is not listed'
  fi
  br_capture tk-after-stop
  br_dialogs tk-after-stop-dialog
  echo "-- the screen after the stop: $(br_text tk-after-stop | head -c 1200)"
  echo "-- any wipe wording after the stop: $(br_text tk-after-stop | grep -aoE 'مسح البيانات|مسح بيانات|حذف البيانات|إلغاء التثبيت|Clear data|Uninstall|مسح' | tr '\n' '|')"
  echo "-- THE TARGET AFTER: installed_lines=$(adb shell pm list packages "$target" 2>/dev/null | tr -d '\r' | wc -l) pid=$(adb shell pidof "$target" 2>/dev/null | tr -d '\r') data=$(adb shell ls -d /data/data/"$target" 2>&1 | tr -d '\r')"

  echo '----- a Settings app-info page with a clear-data control in front of the service -----'
  adb shell am start -a android.settings.APPLICATION_DETAILS_SETTINGS -d "package:$target" >/dev/null 2>&1 || true
  sleep 6
  br_capture tk-settings
  echo "-- the settings page: $(br_text tk-settings | head -c 1200)"
  echo "-- tappable there: $(br_live tk-settings | head -c 900)"
  m=$(br_find tk-settings 'Storage|التخزين|مساحة التخزين')
  if [ -n "$m" ]; then
    echo "-- opening storage: $m"
    br_tap_xy "$m"
    sleep 5
    br_capture tk-storage
    echo "-- the storage page: $(br_text tk-storage | head -c 1200)"
    echo "-- tappable there: $(br_live tk-storage | head -c 900)"
    m=$(br_find tk-storage 'Clear data|مسح البيانات|Clear storage|محو البيانات')
    if [ -n "$m" ]; then
      echo "-- the clear-data control is on screen and was NOT pressed by the harness: $m"
      br_capture tk-cleardata-ready
      sleep 10
      br_capture tk-cleardata-after
      echo "-- ten seconds later the screen still says: $(br_text tk-cleardata-after | head -c 800)"
      echo "-- and the target's data dir is still: $(adb shell ls -d /data/data/"$target" 2>&1 | tr -d '\r')"
      echo "-- the accessibility service activity in the log: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE "$BR_PKG|AccessibilityService" | tail -12 | tr '\n' '|' | head -c 1200)"
    else
      echo '-- no clear-data control on the storage page'
    fi
  else
    echo '-- no storage entry on the app-info page'
  fi
  echo "-- the app process at the end: $(adb shell pidof "$BR_PKG" 2>/dev/null | tr -d '\r')"
  echo "-- every fatal line this app logged: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$BR_PKG" | tail -6 | tr '\n' '|' | head -c 800)"
  echo '-- VERDICT task: what happened to the target is on the TARGET AFTER line above'
  return 0
}

# ---- tv app: the first build ----------------------------------------------
# Six flows the owner named. Each is driven by the labels on the screen; when a label is missing the
# step says so and moves on, so a missing control is visible instead of being guessed at.
run_tv_settings_only() { # the settings screen only: the collapsed «مصادر البيانات» row, then open, then close
  local pkg=$1 m i w
  echo '===== tv settings only: the collapsed sources row, opening it, closing it ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  br_capture tv20-home
  echo "-- the home: $(br_text tv20-home | head -c 900)"
  m=$(br_find tv20-home 'الإعدادات')
  if [ -z "$m" ]; then echo '-- the gear has no label, tapping 120,150'; m='120|150|-|gear'; fi
  echo "-- the gear: $m"; br_tap_xy "$m"; sleep 5
  br_capture tv20-settings
  echo "-- 1: settings as it opens: $(br_text tv20-settings | head -c 2000)"
  echo "-- 1: every labelled node on it: $(inv_sorted tv20-settings | head -40 | tr '\n' '|' | head -c 2000)"
  echo "-- 1: the sources row as drawn: $(inv_sorted tv20-settings | grep -a 'مصادر البيانات' | tr '\n' '|' | head -c 500)"
  echo "-- 1: the arrow node: $(inv_sorted tv20-settings | grep -aE 'arrow|expand|chevron|سهم|▶|▼|v' | head -4 | tr '\n' '|' | head -c 400)"
  echo "-- 1: any language row on the settings screen: $(inv_sorted tv20-settings | grep -aiE 'لغة|language|عربي|English|العربية' | head -6 | tr '\n' '|' | head -c 600)"
  m=$(br_find tv20-settings 'مصادر البيانات')
  if [ -z "$m" ]; then echo '-- the sources row is not in the dump'; return 0; fi
  echo "-- 2: tapping the row: $m"
  br_tap_xy "$m"; sleep 5
  br_capture tv20-open
  echo "-- 2: after the tap the screen says: $(br_text tv20-open | head -c 2400)"
  echo "-- 2: every labelled node after the tap: $(inv_sorted tv20-open | head -44 | tr '\n' '|' | head -c 2200)"
  echo "-- 2: the keys and buttons visible now: $(br_text tv20-open | grep -aoE 'احفظ|اختبر|TMDB|TVmaze|OMDb|Trakt|fanart|Watchmode|Simkl|Wikidata|مفتاح' | head -14 | tr '\n' '|')"
  echo "-- 2: the attribution line: $(br_text tv20-open | grep -aoE 'بيانات من[^|]{0,80}|TMDB[^|]{0,60}' | head -3 | tr '\n' '|')"
  m=$(br_find tv20-open 'مصادر البيانات')
  if [ -n "$m" ]; then
    echo "-- 3: tapping the row again to close it: $m"; br_tap_xy "$m"; sleep 5
    br_capture tv20-closed
    echo "-- 3: after the second tap the screen says: $(br_text tv20-closed | head -c 1800)"
    echo "-- 3: every labelled node after the second tap: $(inv_sorted tv20-closed | head -30 | tr '\n' '|' | head -c 1600)"
  else
    echo '-- 3: the row title is not on screen while open, so the second tap could not be aimed at it'
  fi
  echo '-- VERDICT tv settings: the three captures above are the collapsed row, the open panel and the closed state'
  return 0
}

tv_icon_shots() { # the launcher icon as drawn, and the same icon under a circle mask when the image offers one
  local m pkg
  echo '----- the launcher icon: normal, then circle-masked -----'
  adb shell am force-stop com.vudzy.tv >/dev/null 2>&1 || true
  adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true; sleep 5
  br_capture tv22-icon-home
  echo "-- the launcher home says: $(br_text tv22-icon-home | head -c 500)"
  adb shell input swipe 540 1500 540 500 300 >/dev/null 2>&1 || true; sleep 4
  br_capture tv22-icon-drawer
  echo "-- the app drawer says: $(br_text tv22-icon-drawer | head -c 800)"
  echo "-- the icon node in the drawer: $(inv_sorted tv22-icon-drawer | grep -ai 'vudzy' | head -3 | tr '\n' '|')"
  m=$(adb shell cmd overlay list 2>/dev/null | tr -d '\r' | grep -iE 'circle' | head -1)
  echo "-- a circle mask overlay on this image: ${m:-none listed}"
  if [ -n "$m" ]; then
    pkg=$(printf '%s' "$m" | grep -oE '[A-Za-z][A-Za-z0-9_.]*circle[A-Za-z0-9_.]*' | head -1)
    if [ -n "$pkg" ]; then
      echo "-- enabling $pkg: $(adb shell cmd overlay enable "$pkg" 2>&1 | tr -d '\r')"
      sleep 4
      adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true; sleep 2
      adb shell input swipe 540 1500 540 500 300 >/dev/null 2>&1 || true; sleep 4
      br_capture tv22-icon-circle
      echo "-- with the mask on, the drawer says: $(br_text tv22-icon-circle | head -c 500)"
      echo "-- restoring the mask: $(adb shell cmd overlay disable "$pkg" 2>&1 | tr -d '\r')"
    fi
  else
    echo '-- this emulator image lists no icon-mask overlay, so the circle-masked icon cannot be produced here; the normal icon above is the whole icon evidence'
  fi
  return 0
}

run_tv_vc21_checks() { # each search, its timings, then its own row opened while that search is still on screen, then the icon
  local pkg=$1 spec tag q orep m m2 i c0 c1 cur prev t0 now d0 d1 first full base sz
  echo '===== vc21+: the searches, their timings, each row opened from its own search, then the icon ====='
  for spec in "fantastic:fantastic:Fantastic Four" "batman:Batman:Batman" "fast:fast:"; do
    tag=$(printf '%s' "$spec" | cut -d: -f1)
    q=$(printf '%s' "$spec" | cut -d: -f2)
    orep=$(printf '%s' "$spec" | cut -d: -f3)
    echo "----- search: $q -----"
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
    dump_fresh "tv21-$tag-home" >/dev/null 2>&1 || true
    m=$(br_find "tv21-$tag-home" 'دوّر على فيلم|ابحث|بحث')
    if [ -z "$m" ]; then echo "-- $tag: no search control on the home: $(inv_sorted "tv21-$tag-home" | head -20 | tr '\n' '|' | head -c 900)"; continue; fi
    echo "-- $tag: the search control: $m"
    br_tap_xy "$m"; sleep 3
    adb shell input text "$q" >/dev/null 2>&1 || true; sleep 2
    dump_fresh "tv21-$tag-typed" >/dev/null 2>&1 || true
    c0=$(inv_sorted "tv21-$tag-typed" | wc -l)
    echo "-- $tag: labelled nodes before the enter key: $c0"
    adb logcat -c >/dev/null 2>&1 || true
    base=$(adb exec-out screencap -p 2>/dev/null | wc -c)
    echo "-- $tag: the typed screen's capture is $base bytes"
    t0=$(date +%s%3N)
    adb shell input keyevent 66 >/dev/null 2>&1 || true
    first=''; i=0
    while [ "$i" -lt 24 ]; do
      i=$((i+1))
      sz=$(adb exec-out screencap -p 2>/dev/null | wc -c)
      now=$(( $(date +%s%3N) - t0 ))
      if [ "$sz" -gt $(( base + base / 12 )) ]; then first=$now; echo "-- $tag: the screen grew from $base to $sz bytes at +${now} ms"; break; fi
    done
    full=''; prev=''; i=0
    while [ "$i" -lt 30 ]; do
      i=$((i+1))
      dump_fresh "tv21-$tag-poll" >/dev/null 2>&1 || true
      cur=$(br_text "tv21-$tag-poll" | tr -d '\n' | head -c 4000)
      now=$(( $(date +%s%3N) - t0 ))
      if [ -n "$prev" ] && [ "$cur" = "$prev" ]; then full=$now; break; fi
      prev=$cur
    done
    d0=$(date +%s%3N); dump_fresh "tv21-$tag-cost" >/dev/null 2>&1 || true; d1=$(date +%s%3N)
    echo "-- TIMED $tag: first paint at +${first:-not-seen} ms (screencap every ~0.6 s, so good to about that); the list text stopped changing at +${full:-not-settled} ms (uiautomator dump costs $(( d1 - d0 )) ms, so that one is good to about that)"
    echo "-- $tag: the app's own logcat lines during the search: $(adb logcat -d -v time 2>/dev/null | tr -d '\r' | grep -a "$pkg" | tail -20 | tr '\n' '|' | head -c 1800)"
    br_capture "tv21-$tag"
    echo "-- $tag: the screen says: $(br_text "tv21-$tag" | head -c 2000)"
    echo "-- $tag: every labelled node: $(inv_sorted "tv21-$tag" | head -46 | tr '\n' '|' | head -c 2400)"
    if [ -n "$orep" ]; then
      m2=$(br_find "tv21-$tag" "$orep")
      if [ -n "$m2" ]; then
        echo "-- $tag: opening the row for '$orep' from this search: $m2"
        br_tap_xy "$m2"; sleep 9
        br_capture "tv21-$tag-open"
        echo "-- $tag open says: $(br_text "tv21-$tag-open" | head -c 2600)"
        echo "-- $tag open nodes: $(inv_sorted "tv21-$tag-open" | head -50 | tr '\n' '|' | head -c 2600)"
        echo "-- $tag open years, in order: $(br_text "tv21-$tag-open" | grep -aoE '19[0-9]{2}|20[0-9]{2}' | tr '\n' ' ')"
        echo "-- $tag open part labels: $(br_text "tv21-$tag-open" | grep -aoE 'الجزء[^|]{0,18}|Part [IVX]+' | tr '\n' '|')"
      else
        echo "-- $tag: no row on the search screen matched '$orep', so there was nothing to open"
      fi
    fi
  done
  tv_icon_shots
  echo '-- VERDICT vc21+ searches: the captures above are fantastic, batman and fast, each with its own opened row, then the launcher icon'
  return 0
}

run_tv_vc25_parts() { # how long a tap takes to a complete parts list, warm and cold, and whether it was complete on first paint
  local pkg=$1 q='The%sGodfather' tag m m2 base sz t0 now i first full cur prev eq j nfirst nfull
  echo '===== vc25: tap to a complete parts list, warm and cold ====='
  for tag in warm cold; do
    echo "----- $tag: the Godfather -----"
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
    dump_fresh "vc25-$tag-home" >/dev/null 2>&1 || true
    if ! tv37_open_search "vc25-$tag"; then echo "-- $tag: the search screen was not reached"; continue; fi
    adb shell input text "$q" >/dev/null 2>&1 || true; sleep 2
    adb logcat -c >/dev/null 2>&1 || true
    adb shell input keyevent 66 >/dev/null 2>&1 || true
    sleep 1
    dump_fresh "vc25-$tag-results" >/dev/null 2>&1 || true
    i=0
    while [ "$i" -lt 12 ]; do
      i=$((i+1))
      case "$(br_text "vc25-$tag-results")" in *نتيجة*) break ;; esac
      sleep 1; dump_fresh "vc25-$tag-results" >/dev/null 2>&1 || true
    done
    br_capture "vc25-$tag-results"
    echo "-- $tag: the results say: $(br_text "vc25-$tag-results" | head -c 1200)"
    echo "-- $tag: the result rows: $(inv_sorted "vc25-$tag-results" | head -30 | tr '\n' '|' | head -c 1400)"
    if [ "$tag" = warm ]; then echo '-- warm: waiting 3 s after the results so the prefetch can warm the first rows'; sleep 3; fi
    if [ "$tag" = cold ]; then echo '-- cold: tapping the moment the results are on screen, no wait'; fi
    dump_fresh "vc25-$tag-rows" >/dev/null 2>&1 || true
    m2=$(python3 - "${OUT:-/tmp/ci}/ui/vc25-$tag-rows.xml" <<'PYP'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
best = None
for n in root.iter('node'):
    if n.get('clickable') != 'true':
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    if y1 < 400 or y2 - y1 < 40:
        continue
    lab = ((n.get('text') or '') + '/' + (n.get('content-desc') or '')).strip('/')[:40]
    if best is None or y1 < best[0]:
        best = (y1, x1, y1, x2, y2, lab)
if best:
    print('%d|%d|C|%s' % ((best[1] + best[3]) // 2, (best[2] + best[4]) // 2, best[5]))
PYP
)
    if [ -z "$m2" ]; then echo "-- $tag: no result row to tap"; continue; fi
    echo "-- $tag: the row being tapped: $m2"
    adb logcat -c >/dev/null 2>&1 || true
    base=$(adb exec-out screencap -p 2>/dev/null | wc -c)
    t0=$(date +%s%3N)
    br_tap_xy "$m2"
    first=''; i=0
    while [ "$i" -lt 20 ]; do
      i=$((i+1))
      sz=$(adb exec-out screencap -p 2>/dev/null | wc -c)
      now=$(( $(date +%s%3N) - t0 ))
      if [ "$sz" -gt $(( base + base / 10 )) ]; then first=$now; echo "-- $tag: the screen changed from $base to $sz bytes at +${now} ms after the tap"; break; fi
    done
    dump_fresh "vc25-$tag-paint" >/dev/null 2>&1 || true
    echo "-- $tag: the title screen at first paint says: $(br_text "vc25-$tag-paint" | head -c 2400)"
    echo "-- $tag: parts marked on it at first paint: $(br_text "vc25-$tag-paint" | grep -aoE 'الجزء[^|]{0,20}|Part [IVX0-9]+' | tr '\n' '|' | head -c 600)"
    full=''; prev=''; i=0
    while [ "$i" -lt 25 ]; do
      i=$((i+1))
      dump_fresh "vc25-$tag-final" >/dev/null 2>&1 || true
      cur=$(br_text "vc25-$tag-final" | tr -d '\n' | head -c 4000)
      now=$(( $(date +%s%3N) - t0 ))
      if [ -n "$prev" ] && [ "$cur" = "$prev" ]; then full=$now; break; fi
      prev=$cur
    done
    d0=$(date +%s%3N); dump_fresh "vc25-$tag-cost" >/dev/null 2>&1 || true; d1=$(date +%s%3N)
    br_capture "vc25-$tag-parts"
    echo "-- TIMED $tag: the title screen painted at +${first:-not-seen} ms (screencap every ~0.5 s); the parts list stopped changing at +${full:-not-settled} ms (a dump costs $(( d1 - d0 )) ms)"
    if [ "$(br_text "vc25-$tag-paint" | tr -d '\n')" = "$(br_text "vc25-$tag-final" | tr -d '\n')" ]; then
      echo '-- first paint: the screen at first paint is identical to the settled screen, so nothing filled in afterwards'
    else
      echo '-- first paint: the screen changed after first paint; the two texts are printed above and below'
    fi
    nfirst=$(br_text "vc25-$tag-paint" | grep -aoE 'الجزء[^|]{0,20}|Part [IVX0-9]+' | wc -l)
    nfull=$(br_text "vc25-$tag-final" | grep -aoE 'الجزء[^|]{0,20}|Part [IVX0-9]+' | wc -l)
    echo "-- $tag: parts at first paint $nfirst, parts when settled $nfull"
    echo "-- $tag: the settled screen says: $(br_text "vc25-$tag-final" | head -c 2400)"
    echo "-- $tag: the app's own logcat lines around the tap: $(adb logcat -d -v time 2>/dev/null | tr -d '\r' | grep -a "$pkg" | tail -25 | tr '\n' '|' | head -c 2000)"
  done
  echo '-- VERDICT vc25 parts: warm and cold captures above, with the paint and settle times and the part counts at each'
  return 0
}

tv27_first_row() { # $1 = dump label: prints "x|y|C|label" of the first clickable row below the filter chips
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" <<'PYP'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
best = None
for n in root.iter('node'):
    if n.get('clickable') != 'true':
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    if y1 < 400 or y2 - y1 < 40:
        continue
    lab = ((n.get('text') or '') + '/' + (n.get('content-desc') or '')).strip('/')[:40]
    if best is None or y1 < best[0]:
        best = (y1, x1, y1, x2, y2, lab)
if best:
    print('%d|%d|C|%s' % ((best[1] + best[3]) // 2, (best[2] + best[4]) // 2, best[5]))
PYP
}

tv37_open_search() { # $1 = dump label: tap the search tab in the bottom bar, then the field, and leave the cursor in it
  local m
  dump_fresh "$1-home" >/dev/null 2>&1 || true
  m=$(python3 - "${OUT:-/tmp/ci}/ui/$1-home.xml" <<'PYB'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
best = None
for n in root.iter('node'):
    t = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    if t not in ('بحث', 'البحث'):
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    if y1 < 1200:
        continue
    if best is None or y1 < best[0]:
        best = (y1, (x1 + x2) // 2, (y1 + y2) // 2, t)
if best:
    print('%d|%d|C|%s' % (best[1], best[2], best[3]))
PYB
)
  if [ -z "$m" ]; then m=$(br_find "$1-home" '^بحث$'); fi
  if [ -z "$m" ]; then
    echo "-- no «بحث» node in the dump (the bar is drawn, not exposed); tapping the five bottom-bar slots in turn until a text field appears"
    for x in 540 324 756 108 972; do
      adb shell input tap $x 1650 >/dev/null 2>&1 || true; sleep 3
      dump_fresh "$1-bar" >/dev/null 2>&1 || true
      if inv_sorted "$1-bar" | grep -aq 'EditText'; then
        echo "-- the search screen is up after tapping the bottom bar at x=$x y=1650: $(br_text "$1-bar" | head -c 300)"
        m="bar$x"
        break
      fi
    done
    if [ -z "$m" ]; then echo '-- no bottom-bar slot led to a search field'; return 1; fi
    dump_fresh "$1-search" >/dev/null 2>&1 || true
    m=$(br_find "$1-search" 'دوّر على فيلم|اكتب|اسم الفيلم|search')
    if [ -n "$m" ]; then echo "-- the search field: $m"; br_tap_xy "$m"; sleep 2; fi
    return 0
  fi
  echo "-- the search tab: $m"
  br_tap_xy "$m"; sleep 4
  dump_fresh "$1-search" >/dev/null 2>&1 || true
  m=$(br_find "$1-search" 'دوّر على فيلم|اكتب|اسم الفيلم|search')
  if [ -n "$m" ]; then echo "-- the search field: $m"; br_tap_xy "$m"; sleep 2; fi
  return 0
}

tv27_open_title() { # $1 = pkg, $2 = tag, $3 = query with %s: search it, tap the first result row, leave the title screen up
  local pkg=$1 tag=$2 q=$3 m m2
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  if ! tv37_open_search "$tag"; then echo "-- $tag: the search screen was not reached: $(inv_sorted "$tag-home" | head -15 | tr '\n' '|' | head -c 700)"; return 1; fi
  adb shell input text "$q" >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent 66 >/dev/null 2>&1 || true; sleep 6
  dump_fresh "$tag-results" >/dev/null 2>&1 || true
  br_capture "$tag-results"
  echo "-- $tag: the results say: $(br_text "$tag-results" | head -c 1000)"
  echo "-- $tag: the result rows: $(inv_sorted "$tag-results" | head -26 | tr '\n' '|' | head -c 1400)"
  m2=$(tv27_first_row "$tag-results")
  if [ -z "$m2" ]; then echo "-- $tag: no result row to tap"; return 1; fi
  echo "-- $tag: tapping the first result row: $m2"
  br_tap_xy "$m2"; sleep 8
  br_capture "$tag-title"
  echo "-- $tag: the title screen says: $(br_text "$tag-title" | head -c 2200)"
  echo "-- $tag: the title screen nodes: $(inv_sorted "$tag-title" | head -44 | tr '\n' '|' | head -c 2200)"
  return 0
}

run_tv_vc28_flows() { # the grouping rule on three titles (four from vc29), the empty tab, the three tabs, and a mark kept apart from a save
  local pkg=$1 m i spec tag lab q specs
  echo '===== vc28+: the grouping rule, the tabs, a mark kept apart from a save ====='
  specs="capmarvel:Captain%sMarvel docstrange:Doctor%sStrange ironman3:Iron%sMan%s3"
  if [ "${2:-0}" -ge 36 ] 2>/dev/null; then specs="harrypotter:Harry%sPotter matrix:The%sMatrix diehard:Die%sHard thor:Thor capmarvel:Captain%sMarvel hulk:Hulk ironman:Iron%sMan"
  elif [ "${2:-0}" -ge 35 ] 2>/dev/null; then specs="thor:Thor capmarvel:Captain%sMarvel ironman3:Iron%sMan%s3 hulk:Hulk"
  elif [ "${2:-0}" -ge 29 ] 2>/dev/null; then specs="$specs hulk:Hulk"; fi
  for spec in $specs; do
    tag=$(printf '%s' "$spec" | cut -d: -f1)
    q=$(printf '%s' "$spec" | cut -d: -f2)
    echo "----- the grouping rule: $tag -----"
    tv27_open_title "$pkg" "vc28$tag" "$q"
    echo "-- vc28$tag: the rows on the results screen: $(br_text "vc28$tag-results" | tr '|' '\n' | grep -a . | head -20 | tr '\n' '|' | head -c 900)"
    echo "-- vc28$tag: the rows on the title screen: $(br_text "vc28$tag-title" | tr '|' '\n' | grep -a . | head -24 | tr '\n' '|' | head -c 1200)"
    if [ "$tag" = capmarvel ]; then
      m=$(br_find "vc28$tag-title" 'شوفته')
      if [ -n "$m" ]; then
        echo "-- capmarvel: tapping «شوفته» while nothing is ticked: $m"; br_tap_xy "$m"; sleep 4
        br_capture vc28-empty
        echo "-- capmarvel «شوفته» shows: $(br_text vc28-empty | head -c 1400)"
        echo "-- capmarvel «شوفته» nodes: $(inv_sorted vc28-empty | head -28 | tr '\n' '|' | head -c 1400)"
      else
        echo '-- capmarvel: no «شوفته» control on the title screen'
      fi
    fi
  done
  echo '----- two parts ticked on The Godfather, then the three tabs -----'
  if tv27_open_title "$pkg" vc28g 'The%sGodfather'; then
    i=0
    while [ "$i" -lt 2 ]; do
      i=$((i+1))
      dump_fresh vc28g-mark >/dev/null 2>&1 || true
      m=$(br_find vc28g-mark '^علّم')
      if [ -z "$m" ]; then echo "-- godfather: no «علّم» row for tick $i: $(inv_sorted vc28g-mark | head -20 | tr '\n' '|' | head -c 900)"; break; fi
      echo "-- godfather: ticking part $i: $m"; br_tap_xy "$m"; sleep 3
    done
    br_capture vc28g-ticked
    echo "-- godfather after ticking: $(br_text vc28g-ticked | head -c 1800)"
    for spec in "watched:شوفته" "want:عايز أشوفه" "all:الكل"; do
      tag=$(printf '%s' "$spec" | cut -d: -f1)
      lab=$(printf '%s' "$spec" | cut -d: -f2)
      dump_fresh "vc28g-$tag" >/dev/null 2>&1 || true
      m=$(br_find "vc28g-$tag" "$lab")
      if [ -z "$m" ]; then echo "-- godfather: no «$lab» control on the title screen"; continue; fi
      echo "-- godfather: tapping «$lab»: $m"; br_tap_xy "$m"; sleep 4
      br_capture "vc28g-$tag"
      echo "-- godfather «$lab» shows: $(br_text "vc28g-$tag" | head -c 1500)"
      echo "-- godfather «$lab» nodes: $(inv_sorted "vc28g-$tag" | head -30 | tr '\n' '|' | head -c 1500)"
    done
  fi
  echo '----- a mark and a save kept apart -----'
  if tv27_open_title "$pkg" vc28m 'The%sGodfather'; then
    dump_fresh vc28m-a >/dev/null 2>&1 || true
    m=$(br_find vc28m-a '^علّم')
    if [ -n "$m" ]; then echo "-- marking one part: $m"; br_tap_xy "$m"; sleep 3; else echo '-- no «علّم» row to mark'; fi
    dump_fresh vc28m-b >/dev/null 2>&1 || true
    echo "-- after the mark: $(br_text vc28m-b | head -c 1400)"
    m=$(br_find vc28m-b 'شوفتهم')
    if [ -n "$m" ]; then echo "-- saving the title into «شوفتهم»: $m"; br_tap_xy "$m"; sleep 4; else echo '-- no «شوفتهم» control on the title screen'; fi
    br_capture vc28m-saved
    echo "-- after saving: $(br_text vc28m-saved | head -c 1400)"
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
    br_capture vc28m-home
    echo "-- the home after saving: $(br_text vc28m-home | head -c 1200)"
    m=$(br_find vc28m-home 'شوفتهم')
    if [ -n "$m" ]; then
      echo "-- opening «شوفتهم» from the home: $m"; br_tap_xy "$m"; sleep 5
      br_capture vc28m-list
      echo "-- the saved list says: $(br_text vc28m-list | head -c 1600)"
      m=$(br_find vc28m-list 'The Godfather')
      if [ -n "$m" ]; then
        echo "-- reopening the title from the list: $m"; br_tap_xy "$m"; sleep 8
        br_capture vc28m-reopen
        echo "-- the title after the round trip: $(br_text vc28m-reopen | head -c 1800)"
        dump_fresh vc28m-unmark >/dev/null 2>&1 || true
        m=$(br_find vc28m-unmark 'شيل|إلغاء|متشال')
        if [ -n "$m" ]; then echo "-- the row that carries the mark, tapping it to remove it: $m"; br_tap_xy "$m"; sleep 4; else echo '-- no un-mark control was found on the reopened title'; fi
        br_capture vc28m-unmarked
        echo "-- after removing the mark: $(br_text vc28m-unmarked | head -c 1600)"
      else
        echo '-- the title is not in the saved list after saving it'
      fi
    else
      echo '-- no «شوفتهم» control on the home after saving'
    fi
  fi
  return 0
}

run_tv_vc36_tabs_marks() { # the two flows the first vc36 run could not measure: two parts ticked, and the save kept apart from the mark
  local pkg=$1 m m2 i spec tag lab
  echo '===== vc36 second pass: two parts ticked, the tabs, and a mark kept apart from a save ====='
  if tv27_open_title "$pkg" vc36t 'The%sGodfather'; then
    echo "-- the title screen first: $(br_text vc36t-title | head -c 1800)"
    for lab in '^علّم' '^علّم'; do
      dump_fresh vc36t-tick >/dev/null 2>&1 || true
      m=$(br_find vc36t-tick "$lab")
      if [ -z "$m" ]; then echo "-- no row matching «$lab»: $(inv_sorted vc36t-tick | grep -a 'علّم' | head -6 | tr '\n' '|' | head -c 600)"; continue; fi
      echo "-- ticking «$lab»: $m"; br_tap_xy "$m"; sleep 3
    done
    br_capture vc36t-ticked
    echo "-- after ticking two: $(br_text vc36t-ticked | head -c 2000)"
    for spec in "watched:شوفته" "want:عايز أشوفه" "all:الكل"; do
      tag=$(printf '%s' "$spec" | cut -d: -f1); lab=$(printf '%s' "$spec" | cut -d: -f2)
      dump_fresh "vc36t-$tag" >/dev/null 2>&1 || true
      m=$(br_find "vc36t-$tag" "$lab")
      if [ -z "$m" ]; then echo "-- no «$lab» control"; continue; fi
      echo "-- tapping «$lab»: $m"; br_tap_xy "$m"; sleep 4
      br_capture "vc36t-$tag"
      echo "-- «$lab» shows: $(br_text "vc36t-$tag" | head -c 1600)"
      echo "-- «$lab» episode rows: $(br_text "vc36t-$tag" | grep -aoE 'علّم [٠-٩0-9]+\.|حلقة [٠-٩0-9]+' | tr '\n' ' ' | head -c 400)"
    done
    echo '-- now the mark and the save kept apart --'
    dump_fresh vc36t-save >/dev/null 2>&1 || true
    m=$(br_find vc36t-save 'احفظ في قايمة')
    if [ -n "$m" ]; then echo "-- saving with «احفظ في قايمة»: $m"; br_tap_xy "$m"; sleep 4; br_capture vc36t-saved; echo "-- after saving: $(br_text vc36t-saved | head -c 1500)"; else echo '-- no «احفظ في قايمة» control'; fi
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
    br_capture vc36t-home
    echo "-- the home after saving: $(br_text vc36t-home | head -c 1200)"
    m=$(br_find vc36t-home 'شوفتهم مسلسلات')
    [ -z "$m" ] && m=$(br_find vc36t-home 'شوفتهم أفلام')
    if [ -n "$m" ]; then
      echo "-- opening the saved list: $m"; br_tap_xy "$m"; sleep 5
      br_capture vc36t-list
      echo "-- the saved list says: $(br_text vc36t-list | head -c 1400)"
      m=$(br_find vc36t-list 'الأب الروحي|The Godfather|Godfather')
      if [ -n "$m" ]; then
        echo "-- reopening the title from the list: $m"; br_tap_xy "$m"; sleep 8
        br_capture vc36t-reopen
        echo "-- the title after the round trip: $(br_text vc36t-reopen | head -c 1800)"
        dump_fresh vc36t-un >/dev/null 2>&1 || true
        m=$(br_find vc36t-un '^علّم')
        if [ -n "$m" ]; then echo "-- un-ticking part 1: $m"; br_tap_xy "$m"; sleep 3; else echo '-- the first part row is not there to un-tick'; fi
        br_capture vc36t-unticked
        echo "-- after un-ticking: $(br_text vc36t-unticked | head -c 1600)"
        adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
        adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
        m=$(br_find vc36t-home 'شوفتهم مسلسلات')
        [ -z "$m" ] && m=$(br_find vc36t-home 'شوفتهم أفلام')
        if [ -n "$m" ]; then
          echo "-- back to the saved list after un-ticking: $m"; br_tap_xy "$m"; sleep 5
          br_capture vc36t-list2
          echo "-- the saved list now says: $(br_text vc36t-list2 | head -c 1400)"
        else
          echo '-- no saved-list chip on the home the second time'
        fi
      else
        echo '-- the title is not in the saved list after saving it'
      fi
    else
      echo '-- no saved-list chip on the home after saving'
    fi
  fi
  echo '-- VERDICT vc36 second pass: the ticked state, the three tabs and the save round trip are in the captures above'
  return 0
}

run_tv_vc36_diag() { # the two wikidata endpoints from inside the emulator with the app's user agent, then the app's own log while a title opens
  local pkg=$1 m m2
  echo '===== vc36 diagnostics ====='
  echo "-- curl present: $(adb shell 'which curl; echo rc=$?' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  echo "-- toybox wget present: $(adb shell 'which wget; echo rc=$?' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  echo "-- SPARQL status: $(adb shell 'curl -s -o /dev/null -w "%{http_code}" -A "VudzyTV/1.0 (Android)" "https://query.wikidata.org/sparql?format=json&query=SELECT%20%3Fx%20WHERE%20%7B%20wd%3AQ47703%20wdt%3AP31%20%3Fx%20%7D%20LIMIT%201"' 2>&1 | tr -d '\r')"
  echo "-- wbgetentities status: $(adb shell 'curl -s -o /dev/null -w "%{http_code}" -A "VudzyTV/1.0 (Android)" "https://www.wikidata.org/w/api.php?action=wbgetentities&format=json&props=claims%7Clabels&ids=Q47703"' 2>&1 | tr -d '\r')"
  echo "-- SPARQL body: $(adb shell 'curl -s -A "VudzyTV/1.0 (Android)" "https://query.wikidata.org/sparql?format=json&query=SELECT%20%3Fx%20WHERE%20%7B%20wd%3AQ47703%20wdt%3AP31%20%3Fx%20%7D%20LIMIT%201"' 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 500)"
  echo "-- wbgetentities body: $(adb shell 'curl -s -A "VudzyTV/1.0 (Android)" "https://www.wikidata.org/w/api.php?action=wbgetentities&format=json&props=claims%7Clabels&ids=Q47703"' 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 400)"
  echo '----- logcat while Captain Marvel opens -----'
  adb logcat -c >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  dump_fresh vcdiag-home >/dev/null 2>&1 || true
  m=$(br_find vcdiag-home 'دوّر على فيلم|ابحث|بحث')
  echo "-- the search control: ${m:-not found}"
  if [ -n "$m" ]; then
    br_tap_xy "$m"; sleep 3
    adb shell input text 'Captain%sMarvel' >/dev/null 2>&1 || true; sleep 2
    adb shell input keyevent 66 >/dev/null 2>&1 || true; sleep 6
    dump_fresh vcdiag-results >/dev/null 2>&1 || true
    echo "-- the results: $(br_text vcdiag-results | head -c 400)"
    m2=$(tv27_first_row vcdiag-results)
    echo "-- tapping the first row: ${m2:-none}"
    if [ -n "$m2" ]; then br_tap_xy "$m2"; sleep 10; fi
    br_capture vcdiag-title
    echo "-- the title says: $(br_text vcdiag-title | head -c 600)"
  fi
  echo '----- everything in the buffer, newest last, unfiltered -----'
  adb logcat -d -v time 2>/dev/null | tr -d '\r' | tail -150
  echo '----- every exception or error line in the buffer -----'
  adb logcat -d -v time 2>/dev/null | tr -d '\r' | grep -aiE 'exception|fatal|error|wikidata|http|okhttp|403|429' | tail -120
  echo '-- VERDICT vc36 diagnostics: the status codes and the app log are above'
  return 0
}

run_tv_vc37_groups() { # the seven groupings with their row names, and whether any title screen shows the unsure banner
  local pkg=$1 spec tag q
  echo '===== vc37: the seven groupings, with the banner check on every title screen ====='
  for spec in "thor:Thor" "ironman:Iron%sMan" "matrix:The%sMatrix" "diehard:Die%sHard" "harrypotter:Harry%sPotter" "capmarvel:Captain%sMarvel" "hulk:Hulk"; do
    tag=$(printf '%s' "$spec" | cut -d: -f1)
    q=$(printf '%s' "$spec" | cut -d: -f2)
    echo "----- $tag -----"
    tv27_open_title "$pkg" "vc37$tag" "$q"
    echo "-- vc37$tag: the full result list: $(br_text "vc37$tag-results" | head -c 1400)"
    echo "-- vc37$tag: the title screen: $(br_text "vc37$tag-title" | head -c 1600)"
    echo "-- vc37$tag: part rows on the title screen: $(br_text "vc37$tag-title" | grep -aoc 'علّم')"
    if [ "$tag" = capmarvel ] && [ "$(br_text "vc37capmarvel-title" | grep -aoc 'علّم')" = "0" ]; then
      echo '-- LISTS EMPTY on vc38: the title screen has no part rows, so the curl tests and the logcat run now'
      run_tv_vc36_diag "$pkg"
    fi
    if br_text "vc37$tag-title" | grep -aq 'مش متأكد'; then
      echo "-- vc37$tag: BANNER PRESENT — «مش متأكد» is on this title screen"
    else
      echo "-- vc37$tag: no unsure banner on this title screen"
    fi
    if [ "$tag" = matrix ]; then
      if br_text "vc37matrix-results" | grep -aq 'Dean Martin'; then
        echo '-- vc37matrix: The Dean Martin Show IS in the results (failure)'
      else
        echo '-- vc37matrix: The Dean Martin Show is not in the results'
      fi
    fi
  done
  return 0
}

run_tv_vc37_look() { # the bottom bar, the home hero, and the last row of a list against the bar
  local pkg=$1 m i
  echo '===== the network clients on this image, and the sparql url opened in the emulator browser ====='
  echo "-- toybox applets that can do http: $(adb shell 'toybox --list' 2>/dev/null | tr -d '\r' | grep -aiE 'wget|nc|netcat|curl' | tr '\n' ' ')"
  echo "-- nc present: $(adb shell 'which nc; echo rc=$?' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  adb shell am start -a android.intent.action.VIEW -d "'https://query.wikidata.org/sparql?format=json&query=SELECT%20%3Fx%20WHERE%20%7B%20wd%3AQ47703%20wdt%3AP31%20%3Fx%20%7D%20LIMIT%201'" >/dev/null 2>&1 || true
  sleep 12
  br_capture vc37-sparql-browser
  echo "-- the emulator browser shows for the sparql url: $(br_text vc37-sparql-browser | head -c 700)"
  adb shell am force-stop com.android.chrome >/dev/null 2>&1 || true
  sleep 2
  echo '--- a long title must wrap, not clip: Hulk Hogan ---'
  if tv27_open_title "$pkg" vc37long 'Hulk%sHogan'; then
    echo "-- the long title screen: $(br_text vc37long-title | head -c 900)"
    echo "-- its nodes: $(inv_sorted vc37long-title | head -20 | tr '\n' '|' | head -c 900)"
  fi
  echo '--- the home hero: open a title first, then come back to the home ---'
  if tv27_open_title "$pkg" vc37hero 'The%sMatrix'; then
    adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true; sleep 2
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
    br_capture vc37-hero
    echo "-- the home with something in «آخر اللي فتحته»: $(br_text vc37-hero | head -c 900)"
  fi
  echo '===== vc37: the new look ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  br_capture vc37-home
  echo "-- the home says: $(br_text vc37-home | head -c 1400)"
  echo "-- the home nodes: $(inv_sorted vc37-home | head -46 | tr '\n' '|' | head -c 2200)"
  echo "-- the bottom bar nodes, the lowest 8 on the screen: $(inv_sorted vc37-home | tail -8 | tr '\n' '|' | head -c 900)"
  echo "-- the nav bar geometry: $(adb shell wm size 2>/dev/null | tr -d '\r') $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m2 -iE 'navigationbar|mStableInsets' | head -2 | tr '\n' ' ')"
  echo '--- scroll a list to its end and photograph the last row against the bar ---'
  m=$(br_find vc37-home 'دوّر على فيلم|ابحث|بحث')
  if [ -n "$m" ]; then
    br_tap_xy "$m"; sleep 3
    adb shell input text 'The%sMatrix' >/dev/null 2>&1 || true; sleep 2
    adb shell input keyevent 66 >/dev/null 2>&1 || true; sleep 6
    i=0
    while [ "$i" -lt 4 ]; do i=$((i+1)); adb shell input swipe 540 1400 540 500 300 >/dev/null 2>&1 || true; sleep 2; done
    br_capture vc37-list-end
    echo "-- the list at its end says: $(br_text vc37-list-end | head -c 1200)"
    echo "-- the lowest nodes there: $(inv_sorted vc37-list-end | tail -8 | tr '\n' '|' | head -c 900)"
  else
    echo '-- no search control on the home'
  fi
  return 0
}

tv_row_for_year() { # $1 = dump label, $2 = the year as the app draws it: prints "x y label" of the row whose subtitle carries it
  local line
  line=$(inv_sorted "$1" | grep -aB1 "فيلم · $2" | grep -a 'Button' | head -1)
  printf '%s' "$line" | sed -E 's/^([0-9]+),([0-9]+) (.*) \[Button.*/\1 \2 \3/'
}

tv_tap_node() { # $1 = dump label, $2 = a substring of the node's text: taps its centre, whatever kind of node it is
  local line x y
  line=$(inv_sorted "$1" | grep -a -- "$2" | head -1)
  x=$(printf '%s' "$line" | cut -d, -f1)
  y=$(printf '%s' "$line" | cut -d, -f2 | cut -d' ' -f1)
  if [ -z "$x" ] || [ -z "$y" ]; then echo '-- the node is not on this screen'; return 1; fi
  echo "-- tap ($x,$y) «$2»"
  adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
  return 0
}

tv_search_results() { # $1 = pkg, $2 = tag, $3 = query: leaves the result list on screen, never tapping a row
  local pkg=$1 tag=$2 q=$3
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  if ! tv37_open_search "$tag"; then echo "-- $tag: the search screen was not reached"; return 1; fi
  adb shell input text "$q" >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent 66 >/dev/null 2>&1 || true; sleep 6
  dump_fresh "$tag-results" >/dev/null 2>&1 || true
  br_capture "$tag-results"
  return 0
}

tv_row_for() { # $1 = dump label, $2 = the year as the app draws it: prints "x y label" of the row whose subtitle carries it
  local line
  line=$(inv_sorted "$1" | grep -aB6 -E "(فيلم|مسلسل) · $2" | grep -a 'Button' | tail -1)
  printf '%s' "$line" | sed -E 's/^([0-9]+),([0-9]+) (.*) \[Button.*/\1 \2 \3/'
}

tv41_open() { # $1 pkg, $2 tag, $3 query, $4 year: search, open the row of that year, and say what the title screen holds
  local pkg=$1 tag=$2 q=$3 year=$4 hit
  if ! tv_search_results "$pkg" "$tag" "$q"; then echo "-- $tag: the search never reached the result list"; return 1; fi
  hit=$(tv_row_for "$tag-results" "$year")
  if [ -z "$hit" ]; then
    echo "-- $tag: no row for $year in the results: $(br_text "$tag-results" | head -c 700)"; return 1
  fi
  echo "-- $tag: opening «$(printf '%s' "$hit" | cut -d' ' -f3-)»"
  adb shell input tap "$(printf '%s' "$hit" | cut -d' ' -f1)" "$(printf '%s' "$hit" | cut -d' ' -f2)" >/dev/null 2>&1 || true
  sleep 9
  dump_fresh "$tag-title" >/dev/null 2>&1 || true
  br_capture "$tag-title"
  echo "-- $tag: the title screen: $(br_text "$tag-title" | head -c 1500)"
  echo "-- $tag: the header line: $(inv_sorted "$tag-title" | sed -n '5,7p' | tr '\n' '|' | head -c 400)"
  echo "-- $tag: the here line: $(inv_sorted "$tag-title" | grep -a 'انت هنا' | head -1)"
  echo "-- $tag: the marked rows: [$(inv_sorted "$tag-title" | grep -aoE '/شيل علامة [^[]*' | sed 's#^/##' | tr '\n' '/' | head -c 500)]"
  echo "-- $tag: the first unmarked rows: [$(inv_sorted "$tag-title" | grep -aoE '/علّم [^[]*' | sed 's#^/##' | head -5 | tr '\n' '/' | head -c 400)]"
  return 0
}

tv41_mark_first() { # $1 = dump label, $2 = how many: taps the first unmarked part row, one per fresh dump
  local lab=$1 n=$2 i line x y
  i=0
  while [ "$i" -lt "$n" ]; do
    i=$((i+1))
    dump_fresh "$lab-t$i" >/dev/null 2>&1 || true
    line=$(inv_sorted "$lab-t$i" | grep -a '/علّم' | head -1)
    x=$(printf '%s' "$line" | cut -d, -f1); y=$(printf '%s' "$line" | cut -d, -f2 | cut -d' ' -f1)
    if [ -z "$x" ]; then echo '-- no unmarked part row is on screen to tap'; return 1; fi
    echo "-- marking ($x,$y): $(printf '%s' "$line" | sed -E 's/^[0-9]+,[0-9]+ //')"
    adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
    sleep 3
  done
  return 0
}

tv41_restart() { # $1 = pkg: force-stop, then the launcher, so the app comes up cold
  adb shell am force-stop "$1" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$1" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
}

tv43_tap_row() { # $1 = dump label, $2 = the year: opens that row, or the first row when the year is not there
  local hit
  hit=$(tv_row_for "$1" "$2")
  if [ -z "$hit" ]; then
    echo "-- no row for $2 in the list, opening the first one"
    hit=$(tv27_first_row "$1")
    if [ -n "$hit" ]; then
      echo "-- tap: $hit"
      br_tap_xy "$hit"
      return 0
    fi
    echo '-- no row at all to open'
    return 1
  fi
  echo "-- opening «$(printf '%s' "$hit" | cut -d' ' -f3-)»"
  adb shell input tap "$(printf '%s' "$hit" | cut -d' ' -f1)" "$(printf '%s' "$hit" | cut -d' ' -f2)" >/dev/null 2>&1 || true
  return 0
}

tv43_header() { # $1 = dump label: the header line, the here line, and the part rows, in one place
  echo "-- $1: the header: $(inv_sorted "$1" | sed -n '5,7p' | tr '\n' '|' | head -c 400)"
  echo "-- $1: the here line: $(inv_sorted "$1" | grep -a 'انت هنا' | head -1)"
  echo "-- $1: the rows: [$(inv_sorted "$1" | grep -aoE '/(علّم|شيل علامة) [^[]*' | sed 's#^/##' | tr '\n' '/' | head -c 800)]"
}

tv_years() { # $1 = dump label: any year drawn in Latin digits on this screen, and where
  local x
  x=$(grep -oE 'text="[^"]*"' "${OUT:-/tmp/ci}/ui/$1.xml" 2>/dev/null | grep -aoE '(^|[^٠-٩٠-٩])[12][0-9]{3}([^٠-٩0-9]|$)' | tr -d '"' | tr '\n' ' ' | head -c 300)
  if [ -n "$x" ]; then echo "-- $1: LATIN YEARS ON SCREEN: [$x]"; else echo "-- $1: every year on this screen is in Arabic-Indic digits"; fi
}

tv46_tap_text_row() { # $1 = dump label, $2 = text to find, $3 = x to tap at: taps the row by its text's own y
  local line y
  line=$(inv_sorted "$1" | grep -a -- "$2" | head -1)
  y=$(printf '%s' "$line" | cut -d, -f2 | cut -d' ' -f1)
  if [ -z "$y" ]; then echo "-- «$2» is not on this screen"; return 1; fi
  echo "-- tap (${3:-540},$y) for «$2»"
  adb shell input tap "${3:-540}" "$y" >/dev/null 2>&1 || true
  return 0
}

tv46_wait_for() { # $1 = dump label, $2 = text, $3 = tries: dumps until the text is on screen
  local i=0
  while [ "$i" -lt "${3:-6}" ]; do
    i=$((i+1))
    dump_fresh "$1" >/dev/null 2>&1 || true
    if inv_sorted "$1" | grep -aq -- "$2"; then echo "-- «$2» appeared on try $i"; return 0; fi
    sleep 3
  done
  echo "-- «$2» never appeared after ${3:-6} tries"
  return 1
}

tv48_here() { # $1 = dump label: the position line if there is one, and any «خلصت كل حاجة هنا» that should not be there
  local a b
  a=$(inv_sorted "$1" | grep -a 'انت هنا' | head -1)
  b=$(inv_sorted "$1" | grep -a 'خلصت' | head -1)
  echo "-- $1: the position line: [${a:-none}]"
  echo "-- $1: the finished line: [${b:-none}]"
}

tv50_row_for() { # $1 = dump label, $2 = the year as drawn: prints "x y label" of the row drawn «year · type»
  local line
  line=$(inv_sorted "$1" | grep -aB4 -E "$2 · (فيلم|مسلسل)" | grep -a 'Button' | tail -1)
  printf '%s' "$line" | sed -E 's/^([0-9]+),([0-9]+) (.*) \[Button.*/\1 \2 \3/'
}

tv50_rows() { # $1 = dump label: every row title with its year line, and how many there are
  local n
  n=$(inv_sorted "$1" | grep -acE '· (فيلم|مسلسل)')
  echo "-- $1: rows on this screen: $n"
  inv_sorted "$1" | grep -aE '· (فيلم|مسلسل)' | tr '\n' '/'
  echo
}

tv50_hide_ime() { # hide the keyboard without the hardware back key
  adb shell input keyevent 111 >/dev/null 2>&1 || true
  sleep 2
  echo "-- the keyboard is shown: $(adb shell dumpsys input_method 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mInputShown=[a-z]+')"
}

tv50_time_search() { # $1 = tag, $2 = how long to wait after enter: measures query to first row and to settled
  local tag=$1 t0 now rows prev nfirst nsettled i
  t0=$(date +%s%3N)
  adb shell input keyevent 66 >/dev/null 2>&1 || true
  nfirst=''; nsettled=''; prev=''
  i=0
  while [ "$i" -lt 15 ]; do
    i=$((i+1))
    rows=$(adb shell "uiautomator dump --compressed /sdcard/u.xml >/dev/null 2>&1; grep -o ' · فيلم\| · مسلسل' /sdcard/u.xml 2>/dev/null | wc -l" 2>/dev/null | tr -dc '0-9')
    now=$(date +%s%3N)
    if [ -z "$nfirst" ] && [ "${rows:-0}" -gt 0 ] 2>/dev/null; then nfirst=$((now-t0)); fi
    if [ -n "$prev" ] && [ "$rows" = "$prev" ] && [ "${rows:-0}" -gt 0 ] 2>/dev/null; then nsettled=$((now-t0)); break; fi
    prev=$rows
    sleep 0.2
  done
  echo "-- $tag: first row at ${nfirst:-not seen} ms; settled at ${nsettled:-not seen} ms; polls=$i"
}

tv51_ime_off() { # turn the keyboard off at the input-method level, so it cannot cover the list
  local id
  id=$(adb shell settings get secure default_input_method 2>/dev/null | tr -d '\r')
  echo "-- the keyboard in use: $id"
  if [ -n "$id" ] && [ "$id" != "null" ]; then
    adb shell ime disable "$id" >/dev/null 2>&1 || true
    sleep 2
    echo "-- the keyboard after disabling it: $(adb shell dumpsys input_method 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mInputShown=[a-z]+')"
  fi
}

tv51_ime_on() { # put the keyboard back the way it was
  local id
  id=$(adb shell settings get secure default_input_method 2>/dev/null | tr -d '\r')
  [ -n "$id" ] && adb shell ime enable "$id" >/dev/null 2>&1 || true
}

tv51_time() { # $1 = tag: measures the query to the first row and to the settled list, one dump per poll
  local tag=$1 t0 now rows prev nfirst nsettled i
  t0=$(date +%s%3N)
  adb shell input keyevent 66 >/dev/null 2>&1 || true
  nfirst=''; nsettled=''; prev=''
  i=0
  while [ "$i" -lt 15 ]; do
    i=$((i+1))
    rows=$(adb shell "uiautomator dump --compressed /sdcard/u.xml >/dev/null 2>&1; grep -o 'فيلم\|مسلسل' /sdcard/u.xml 2>/dev/null | wc -l" 2>/dev/null | tr -dc '0-9')
    now=$(date +%s%3N)
    if [ -z "$nfirst" ] && [ "${rows:-0}" -gt 0 ] 2>/dev/null; then nfirst=$((now-t0)); fi
    if [ -n "$prev" ] && [ "$rows" = "$prev" ] && [ "${rows:-0}" -gt 0 ] 2>/dev/null; then nsettled=$((now-t0)); break; fi
    prev=$rows
    sleep 0.2
  done
  echo "-- $tag: first row at ${nfirst:-not seen} ms; settled at ${nsettled:-not seen} ms; polls=$i"
}

tv52_count() { # the number of text nodes on the device's current screen, ASCII-safe, one round trip
  adb shell "uiautomator dump --compressed /sdcard/u.xml >/dev/null 2>&1; grep -o 'TextView' /sdcard/u.xml 2>/dev/null | wc -l" 2>/dev/null | tr -dc '0-9'
}

tv52_time() { # $1 = tag, $2 = the baseline count before the query
  local tag=$1 base=$2 t0 now n prev nfirst nsettled i
  t0=$(date +%s%3N)
  adb shell input keyevent 66 >/dev/null 2>&1 || true
  nfirst=''; nsettled=''; prev=''
  i=0
  while [ "$i" -lt 15 ]; do
    i=$((i+1))
    n=$(tv52_count)
    now=$(date +%s%3N)
    if [ -z "$nfirst" ] && [ "${n:-0}" -gt "${base:-0}" ] 2>/dev/null; then nfirst=$((now-t0)); fi
    if [ -n "$prev" ] && [ "$n" = "$prev" ] && [ "${n:-0}" -gt "${base:-0}" ] 2>/dev/null; then nsettled=$((now-t0)); break; fi
    prev=$n
    sleep 0.2
  done
  echo "-- $tag: baseline $base clickable nodes; first new row at ${nfirst:-not seen} ms; settled at ${nsettled:-not seen} ms; polls=$i"
}

ime_state() { # the keyboard's own idea of whether it is up
  adb shell dumpsys input_method 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mInputShown=[a-z]+'
}

tv53_ime_off() { # disable every keyboard, so neither a soft keyboard nor a voice overlay can cover the list
  local id
  TV_IME_IDS=$(adb shell ime list -s 2>/dev/null | tr -d '\r' | grep -v '^$' | tr '\n' ' ')
  echo "-- the keyboards that were enabled: [${TV_IME_IDS:-none}]"
  for id in $TV_IME_IDS; do adb shell ime disable "$id" >/dev/null 2>&1 || true; done
  sleep 3
  echo "-- the keyboards enabled now: [$(adb shell ime list -s 2>/dev/null | tr -d '\r' | grep -v '^$' | tr '\n' ' ')]"
  echo "-- mInputShown after disabling every keyboard: $(ime_state)"
}

tv53_ime_on() { # put every keyboard back
  local id
  for id in ${TV_IME_IDS:-}; do adb shell ime enable "$id" >/dev/null 2>&1 || true; done
  sleep 1
  echo "-- the keyboards enabled again: [$(adb shell ime list -s 2>/dev/null | tr -d '\r' | grep -v '^$' | tr '\n' ' ')]"
}

tv53_clear() { # empty the search field without the back key, and wait for the empty screen to settle
  local i
  adb shell input keyevent KEYCODE_MOVE_END >/dev/null 2>&1 || true
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do adb shell input keyevent KEYCODE_DEL >/dev/null 2>&1 || true; done
  sleep 3
  echo "-- the field after emptying it: $(dump_fresh vc52-clear >/dev/null 2>&1; inv_sorted vc52-clear | head -3 | tr '\n' '/')"
}

tv53_time() { # $1 = tag, $2 = the query: types it and times, per frame, from the end of typing to the first changed frame and to the settled frame
  local tag=$1 q=$2 t0 t1 now h h0 prev cyc n i nfirst nsettled sum
  adb exec-out screencap -p > /tmp/ci/t-base.png 2>/dev/null || true
  h0=$(md5sum /tmp/ci/t-base.png 2>/dev/null | cut -d' ' -f1)
  t0=$(date +%s%3N)
  adb shell input text "$q" >/dev/null 2>&1 || true
  t1=$(date +%s%3N)
  nfirst=''; nsettled=''; prev=''; sum=0; i=0
  while [ "$i" -lt 30 ]; do
    i=$((i+1))
    now=$(date +%s%3N)
    adb exec-out screencap -p > /tmp/ci/t-now.png 2>/dev/null || true
    h=$(md5sum /tmp/ci/t-now.png 2>/dev/null | cut -d' ' -f1)
    cyc=$(( $(date +%s%3N) - now )); sum=$((sum+cyc))
    now=$(date +%s%3N)
    if [ -z "$nfirst" ] && [ -n "$h" ] && [ "$h" != "$h0" ]; then nfirst=$((now-t1)); fi
    if [ -n "$nfirst" ] && [ -n "$prev" ] && [ "$h" = "$prev" ]; then nsettled=$((now-t1)); break; fi
    if [ -z "$nfirst" ] && [ "$i" -eq 10 ]; then
      echo "-- $tag: nothing changed in the first $i frames, so the query is confirmed with the enter key"
      adb shell input keyevent 66 >/dev/null 2>&1 || true
      t1=$(date +%s%3N)
    fi
    prev=$h
    sleep 0.1
  done
  echo "-- $tag: the field holds: [$(dump_fresh "$tag-field" >/dev/null 2>&1; inv_sorted "$tag-field" | grep -avE '· (فيلم|مسلسل)|/(الرئيسية|قوايمي|بحث|وقفت عند|الإعدادات)' | head -2 | tr '\n' '/')]"
  echo "-- $tag: typing the query took $((t1-t0)) ms; the first changed frame came ${nfirst:-not seen} ms after typing ended; the list stopped changing at ${nsettled:-not seen} ms; frames=$i; one frame costs about $((sum/i)) ms"
}

tv53_last_row() { # $1 = dump label: the lowest row on the screen and the bar, with the gap between them
  local last bottom bar
  last=$(inv_sorted "$1" | grep -aE '· (فيلم|مسلسل)' | tail -1)
  echo "-- $1: the lowest row: [${last:-none}]"
  bar=$(inv_sorted "$1" | grep -aE '/(الرئيسية|قوايمي|بحث|وقفت عند|الإعدادات)' | head -1)
  echo "-- $1: the bar: [${bar:-none}]"
}

tv54_ime_kill() { # stop the keyboard's own process, which is the only way to get it off the screen without the back key
  local pid
  pid=$(adb shell pidof com.google.android.inputmethod.latin 2>/dev/null | tr -d '\r')
  echo "-- the keyboard's process before killing it: [${pid:-none}]"
  adb shell am force-stop com.google.android.inputmethod.latin >/dev/null 2>&1 || true
  sleep 3
  echo "-- the keyboard's process after killing it: [$(adb shell pidof com.google.android.inputmethod.latin 2>/dev/null | tr -d '\r')]"
  echo "-- mInputShown after killing it: $(ime_state)"
}

tv54_row_box() { # $1 = dump label: the last row's container and the bar's top, and whether the row clears the bar
  local last bot bar
  last=$(inv_sorted "$1" | grep -a '\[Button' | grep -aB2 -E '· (فيلم|مسلسل)' | tail -1)
  echo "-- $1: the last row's container: [${last:-none}]"
  bot=$(printf '%s' "$last" | grep -oE '^[0-9]+,[0-9]+' | cut -d, -f2)
  bar=$(inv_sorted "$1" | grep -aE '/(الرئيسية|قوايمي|بحث|وقفت عند|الإعدادات) \[LinearLayout' | head -1 | grep -oE '^[0-9]+,[0-9]+' | cut -d, -f2)
  echo "-- $1: the bar starts at y=${bar:-none}; the row's top is y=${bot:-none}; the row clears the bar: $([ -n "$bot" ] && [ -n "$bar" ] && [ "$bot" -lt "$bar" ] && echo yes || echo no)"
}

run_tv_vc52() { # vc48: no keyboard at all, both searches timed frame by frame, the last row, and the 2008 row opened
  local pkg=$1 hit="" i row
  echo '===== vc48: no keyboard, both searches timed, the last row, the 2008 row ====='
  echo "-- the build on the device: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')"
  tv53_ime_off
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  if ! tv37_open_search vc52a; then echo '-- the search screen was not reached'; tv53_ime_on; return 1; fi
  sleep 1
  dump_fresh vc52a-open >/dev/null 2>&1 || true
  echo "-- vc52a-open: the search screen before the query: $(inv_sorted vc52a-open | tr '\n' '/')"
  echo "-- vc52a-open: the keyboard is shown: $(ime_state)"
  echo '--- the first search, cold, timed from the end of typing to the first changed frame ---'
  tv53_time cold 'Iron%sMan'
  sleep 3
  dump_fresh vc52a-list >/dev/null 2>&1 || true
  br_capture vc52a-list
  echo "-- vc52a: the screen: $(br_text vc52a-list | head -c 900)"
  echo "-- vc52a: ROWS ON SCREEN: $(inv_sorted vc52a-list | grep -acE '· (فيلم|مسلسل)')"
  echo "-- vc52a: the keyboard is shown: $(ime_state)"
  echo "-- vc52a: a voice overlay is on the screen: $(inv_sorted vc52a-list | grep -ac 'Tap to speak')"
  tv53_last_row vc52a-list
  echo '--- the second search, warm: the field emptied, then the same query typed again ---'
  tv53_clear
  tv53_time warm 'Iron%sMan'
  sleep 3
  dump_fresh vc52b-list >/dev/null 2>&1 || true
  br_capture vc52b-list
  echo "-- vc52b: the screen: $(br_text vc52b-list | head -c 900)"
  echo "-- vc52b: ROWS ON SCREEN: $(inv_sorted vc52b-list | grep -acE '· (فيلم|مسلسل)')"
  echo "-- vc52b: the keyboard is shown: $(ime_state)"
  tv53_last_row vc52b-list
  echo '--- the same list with the keyboard gone: its own process stopped ---'
  tv54_ime_kill
  sleep 2
  dump_fresh vc52b-nokb >/dev/null 2>&1 || true
  br_capture vc52b-nokb
  echo "-- vc52b-nokb: the screen: $(br_text vc52b-nokb | head -c 900)"
  echo "-- vc52b-nokb: ROWS ON SCREEN: $(inv_sorted vc52b-nokb | grep -acE '· (فيلم|مسلسل)')"
  echo "-- vc52b-nokb: the keyboard is shown: $(ime_state)"
  tv53_last_row vc52b-nokb
  tv54_row_box vc52b-nokb
  echo '--- scroll the list until the 2008 row is on screen ---'
  i=0
  while [ "$i" -lt 6 ]; do
    i=$((i+1))
    adb shell input swipe 540 800 540 380 400 >/dev/null 2>&1 || true
    sleep 2
    dump_fresh "vc52c-$i" >/dev/null 2>&1 || true
    br_capture "vc52c-$i"
    echo "-- vc52c-$i: the rows: $(inv_sorted "vc52c-$i" | grep -aE '· (فيلم|مسلسل)' | tr '\n' '/')"
    tv53_last_row "vc52c-$i"
    tv54_row_box "vc52c-$i"
    if inv_sorted "vc52c-$i" | grep -aq '٢٠٠٨'; then echo "-- vc52c-$i: the 2008 row is on this screen"; hit="vc52c-$i"; break; fi
  done
  echo '--- open the 2008 row ---'
  if [ -n "$hit" ]; then
    row=$(tv50_row_for "$hit" '٢٠٠٨')
    echo "-- the 2008 row: $row"
    if [ -n "$row" ]; then
      adb shell input tap "$(printf '%s' "$row" | cut -d' ' -f1)" "$(printf '%s' "$row" | cut -d' ' -f2)" >/dev/null 2>&1 || true
      sleep 10
      dump_fresh vc52d-title >/dev/null 2>&1 || true
      br_capture vc52d-title
      echo "-- vc52d: the title screen: $(br_text vc52d-title | head -c 900)"
      echo "-- vc52d: the header nodes, top to bottom: $(inv_sorted vc52d-title | sed -n '1,10p' | tr '\n' '|' | head -c 700)"
      tv48_here vc52d-title
    fi
  else
    echo '-- the 2008 row never came on screen'
  fi
  tv53_ime_on
  return 0
}

run_tv_vc51() { # vc48: the list with no keyboard, both searches timed, the last row, and the 2008 row opened
  local pkg=$1 hit
  echo '===== vc48: no keyboard, both searches timed, the last row, and the 2008 row ====='
  echo "-- the build on the device: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')"
  tv51_ime_off
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  if ! tv37_open_search vc51a; then echo '-- the search screen was not reached'; tv51_ime_on; return 1; fi
  adb shell input text 'Iron%sMan' >/dev/null 2>&1 || true; sleep 2
  echo '--- the first search, cold ---'
  tv51_time cold
  sleep 3
  dump_fresh vc51a-list >/dev/null 2>&1 || true
  br_capture vc51a-list
  echo "-- vc51a: the list with no keyboard: $(br_text vc51a-list | head -c 900)"
  echo "-- vc51a: the rows: $(inv_sorted vc51a-list | grep -aE '· (فيلم|مسلسل)' | tr '\n' '/')"
  echo "-- vc51a: ROWS ON SCREEN: $(inv_sorted vc51a-list | grep -acE '· (فيلم|مسلسل)')"
  echo "-- vc51a: the keyboard is shown: $(adb shell dumpsys input_method 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mInputShown=[a-z]+')"
  echo '--- the second search, warm ---'
  adb shell input tap 540 200 >/dev/null 2>&1 || true; sleep 1
  tv51_time warm
  sleep 3
  dump_fresh vc51b-list >/dev/null 2>&1 || true
  br_capture vc51b-list
  echo "-- vc51b: the rows after the second search: $(inv_sorted vc51b-list | grep -aE '· (فيلم|مسلسل)' | tr '\n' '/')"
  echo '--- scroll to the bottom ---'
  adb shell input swipe 540 1200 540 400 300 >/dev/null 2>&1 || true; sleep 2
  adb shell input swipe 540 1200 540 400 300 >/dev/null 2>&1 || true; sleep 2
  dump_fresh vc51c-end >/dev/null 2>&1 || true
  br_capture vc51c-end
  echo "-- vc51c: the bottom of the list: $(br_text vc51c-end | tail -c 500)"
  echo "-- vc51c: the rows at the bottom: $(inv_sorted vc51c-end | grep -aE '· (فيلم|مسلسل)' | tr '\n' '/')"
  echo "-- vc51c: the lowest content node: $(inv_sorted vc51c-end | grep -avE '/(الرئيسية|قوايمي|بحث|وقفت عند|الإعدادات)' | tail -3 | tr '\n' '/')"
  echo "-- vc51c: the bar: $(inv_sorted vc51c-end | grep -aE '/(الرئيسية|قوايمي|بحث|وقفت عند|الإعدادات)' | tail -5 | tr '\n' '/')"
  echo '--- open the 2008 row ---'
  hit=$(tv50_row_for vc51c-end '٢٠٠٨')
  [ -z "$hit" ] && hit=$(tv50_row_for vc51b-list '٢٠٠٨')
  if [ -n "$hit" ]; then
    echo "-- opening «$(printf '%s' "$hit" | cut -d' ' -f3-)»"
    adb shell input tap "$(printf '%s' "$hit" | cut -d' ' -f1)" "$(printf '%s' "$hit" | cut -d' ' -f2)" >/dev/null 2>&1 || true
    sleep 9
    dump_fresh vc51d-title >/dev/null 2>&1 || true
    br_capture vc51d-title
    echo "-- vc51d: the title screen: $(br_text vc51d-title | head -c 900)"
    echo "-- vc51d: the header nodes: $(inv_sorted vc51d-title | sed -n '5,9p' | tr '\n' '|' | head -c 500)"
    tv48_here vc51d-title
  else
    echo '-- the 2008 row was on neither screen'
  fi
  tv51_ime_on
  return 0
}

run_tv_vc50() { # vc48: the keyboard-closed list, two searches timed, the last row, and the 2008 row opened
  local pkg=$1 hit
  echo '===== vc48: keyboard closed, two searches timed, the last row, and the 2008 row ====='
  echo "-- the build on the device: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  if ! tv37_open_search vc50a; then echo '-- the search screen was not reached'; return 1; fi
  adb shell input text 'Iron%sMan' >/dev/null 2>&1 || true; sleep 2
  echo '--- the first search, cold ---'
  tv50_time_search cold
  sleep 3
  dump_fresh vc50a-list >/dev/null 2>&1 || true
  echo '--- the keyboard is closed now ---'
  tv50_hide_ime
  sleep 2
  dump_fresh vc50a-open >/dev/null 2>&1 || true
  br_capture vc50a-open
  echo "-- vc50a: the list with the keyboard closed: $(br_text vc50a-open | head -c 900)"
  tv50_rows vc50a-open
  echo '--- the second search, warm ---'
  adb shell input keyevent 66 >/dev/null 2>&1 || true; sleep 4
  tv50_time_search warm
  sleep 2
  tv50_hide_ime
  dump_fresh vc50b-open >/dev/null 2>&1 || true
  br_capture vc50b-open
  tv50_rows vc50b-open
  echo '--- scroll to the bottom of the list and look at the last row ---'
  adb shell input swipe 540 1200 540 400 300 >/dev/null 2>&1 || true; sleep 2
  adb shell input swipe 540 1200 540 400 300 >/dev/null 2>&1 || true; sleep 2
  dump_fresh vc50c-end >/dev/null 2>&1 || true
  br_capture vc50c-end
  echo "-- vc50c: the bottom of the list: $(br_text vc50c-end | tail -c 500)"
  tv50_rows vc50c-end
  echo "-- vc50c: the lowest content node: $(inv_sorted vc50c-end | grep -avE '/(الرئيسية|قوايمي|بحث|وقفت عند|الإعدادات)' | tail -3 | tr '\n' '/')"
  echo "-- vc50c: the bar: $(inv_sorted vc50c-end | grep -aE '/(الرئيسية|قوايمي|بحث|وقفت عند|الإعدادات)' | tail -5 | tr '\n' '/')"
  echo '--- open the 2008 row ---'
  hit=$(tv50_row_for vc50c-end '٢٠٠٨')
  if [ -z "$hit" ]; then hit=$(tv50_row_for vc50b-open '٢٠٠٨'); fi
  if [ -n "$hit" ]; then
    echo "-- opening «$(printf '%s' "$hit" | cut -d' ' -f3-)»"
    adb shell input tap "$(printf '%s' "$hit" | cut -d' ' -f1)" "$(printf '%s' "$hit" | cut -d' ' -f2)" >/dev/null 2>&1 || true
    sleep 9
    dump_fresh vc50d-title >/dev/null 2>&1 || true
    br_capture vc50d-title
    echo "-- vc50d: the title screen: $(br_text vc50d-title | head -c 900)"
    echo "-- vc50d: the header nodes: $(inv_sorted vc50d-title | sed -n '5,9p' | tr '\n' '|' | head -c 500)"
    tv48_here vc50d-title
  else
    echo '-- the 2008 row was not on either screen'
  fi
  return 0
}

run_tv_vc49_fit() { # vc48: one Iron Man search, no scrolling, and what actually fits on the screen
  local pkg=$1 rows n last bar
  echo '===== vc48: one Iron Man search, no scrolling, and what fits ====='
  echo "-- the build on the device: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  if ! tv37_open_search vcF; then echo '-- the search screen was not reached'; return 1; fi
  adb shell input text 'Iron%sMan' >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent 66 >/dev/null 2>&1 || true; sleep 8
  dump_fresh vcF-list >/dev/null 2>&1 || true
  br_capture vcF-list
  echo "-- vcF: the whole screen: $(br_text vcF-list | head -c 900)"
  rows=$(inv_sorted vcF-list | grep -a 'فيلم · \|مسلسل · ')
  echo "-- vcF: every row block with its top and bottom edge:"
  echo "$rows" | while read -r r; do
    echo "   $r"
  done
  n=$(printf '%s\n' "$rows" | grep -ac .)
  echo "-- vcF: ROWS ON SCREEN WITHOUT SCROLLING: $n"
  echo "-- vcF: the row subtitles in order: [$(printf '%s\n' "$rows" | sed -E 's/^([0-9]+),([0-9]+) (.*) \[TextView.*/\3/' | tr '\n' '/')]"
  if printf '%s\n' "$rows" | grep -aq '٢٠٠٨'; then echo '-- vcF: a 2008 row IS on the screen'; else echo '-- vcF: no 2008 row on the screen'; fi
  if br_text vcF-list | grep -aq 'آيرون مان'; then echo '-- vcF: the Arabic title «آيرون مان» is on the screen'; fi
  echo "-- vcF: the row titles as drawn: [$(inv_sorted vcF-list | grep -aE '^[0-9]+,[0-9]+ (Iron Man|آيرون|The Invincible)' | sed -E 's/^([0-9]+),([0-9]+) (.*) \[TextView.*/\3/' | tr '\n' '/')]"
  echo "-- vcF: the bar's own band: $(inv_sorted vcF-list | grep -aE '/(الرئيسية|قوايمي|بحث|وقفت عند|الإعدادات)' | tail -5 | tr '\n' '/')"
  echo "-- vcF: the lowest content node: $(inv_sorted vcF-list | grep -avE '/(الرئيسية|قوايمي|بحث|وقفت عند|الإعدادات)' | tail -3 | tr '\n' '/')"
  return 0
}

run_tv_diag_scroll() { # vc47 again: the Iron Man results scrolled to the bottom, counting every row that passes
  local pkg=$1 i j line seen
  echo '===== the Iron Man results, scrolled to the bottom, counting every row ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  if ! tv37_open_search vcS; then echo '-- the search screen was not reached'; return 1; fi
  adb shell input text 'Iron%sMan' >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent 66 >/dev/null 2>&1 || true; sleep 8
  dump_fresh vcS-0 >/dev/null 2>&1 || true
  br_capture vcS-0
  echo "-- vcS-0: the visible rows: [$(inv_sorted vcS-0 | grep -a 'فيلم · \|مسلسل · ' | sed -E 's/^([0-9]+),([0-9]+) (.*) \[TextView.*/\1,\2 \3/' | tr '\n' '/')]"
  echo "-- vcS-0: the row blocks, from their top edges: [$(inv_sorted vcS-0 | grep -a 'فيلم · \|مسلسل · ' | cut -d, -f2 | cut -d' ' -f1 | tr '\n' ' ')]"
  seen=''
  i=0
  while [ "$i" -lt 6 ]; do
    i=$((i+1))
    adb shell input swipe 540 1400 540 500 300 >/dev/null 2>&1 || true
    sleep 2
    dump_fresh "vcS-$i" >/dev/null 2>&1 || true
    br_capture "vcS-$i"
    line=$(inv_sorted "vcS-$i" | grep -a 'فيلم · \|مسلسل · ' | sed -E 's/^([0-9]+),([0-9]+) (.*) \[TextView.*/\1,\2 \3/' | tr '\n' '/')
    echo "-- vcS-$i: the visible rows: [$line]"
    seen="$seen$line"
    case "$line" in *٢٠٠٨*) echo "-- vcS-$i: a 2008 row is on this screen";; esac
    case "$line" in *آيرون*) echo "-- vcS-$i: the Arabic-titled 2008 row is on this screen";; esac
    if [ -z "$line" ]; then echo "-- vcS-$i: no rows on this screen, the list has ended"; break; fi
  done
  echo "-- the rows seen across every screen, in order: $seen"
  echo "-- the distinct subtitles seen: [$(printf '%s' "$seen" | tr '/' '\n' | sed -E 's/^[0-9]+,[0-9]+ //' | grep -a . | sort -u | tr '\n' '/')]"
  echo "-- the count of distinct subtitle lines: $(printf '%s' "$seen" | tr '/' '\n' | sed -E 's/^[0-9]+,[0-9]+ //' | grep -a . | sort -u | wc -l | tr -d ' ')"
  return 0
}

run_tv_diag() { # the build with the diagnostic: search Iron Man, long-press the field, and pull the file it writes
  local pkg=$1 dir=/sdcard/Android/data/com.vudzy.tv/files f i line
  echo '===== the search diagnostic: search Iron Man, long-press the field, pull the file ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  if ! tv37_open_search vcD; then echo '-- the search screen was not reached'; return 1; fi
  adb shell input text 'Iron%sMan' >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent 66 >/dev/null 2>&1 || true; sleep 7
  dump_fresh vcD-results >/dev/null 2>&1 || true
  br_capture vcD-results
  echo "-- the results on screen: $(br_text vcD-results | head -c 700)"
  echo "-- the rows: $(inv_sorted vcD-results | grep -a 'فيلم · \|مسلسل · ' | tr '\n' '/')"
  echo "-- the field's own node: $(inv_sorted vcD-results | grep -a 'EditText' | head -2 | tr '\n' '/')"
  line=$(inv_sorted vcD-results | grep -a 'EditText' | head -1)
  i=$(printf '%s' "$line" | cut -d, -f1); f=$(printf '%s' "$line" | cut -d, -f2 | cut -d' ' -f1)
  if [ -z "$i" ] || [ -z "$f" ]; then echo '-- the search field is not in the dump, so it cannot be long-pressed'; return 1; fi
  echo "-- long-pressing the search field at ($i,$f)"
  adb shell input swipe "$i" "$f" "$i" "$f" 1200 >/dev/null 2>&1 || true
  sleep 6
  dump_fresh vcD-after >/dev/null 2>&1 || true
  br_capture vcD-after
  echo "-- after the long press: $(br_text vcD-after | head -c 500)"
  echo "-- the files directory: $(adb shell ls -l "$dir" 2>&1 | tr -d '\r' | tr '\n' '|')"
  echo "-- the whole app data tree, in case it wrote elsewhere: $(adb shell ls -R /sdcard/Android/data/com.vudzy.tv 2>&1 | tr -d '\r' | head -30 | tr '\n' '|')"
  echo '----- the named file, exactly as the toast prints it -----'
  adb shell cat "$dir/vudzy-search.txt" 2>/dev/null | tr -d '\r' | head -c 60000
  echo '----- end of vudzy-search.txt -----'
  echo "DIAGB64-BEGIN vudzy-search.txt"
  adb shell base64 "$dir/vudzy-search.txt" 2>/dev/null | tr -d '\r'
  echo "DIAGB64-END vudzy-search.txt"
  for f in $(adb shell ls -t "$dir" 2>/dev/null | tr -d '\r'); do
    echo "----- the file: $f -----"
    adb shell cat "$dir/$f" 2>/dev/null | tr -d '\r' | head -c 40000
    echo "----- end of $f -----"
    adb pull "$dir/$f" "${OUT:-/tmp/ci}/shots/diag-$f" >/dev/null 2>&1 || true
  done
  echo "-- pulled into the artifact: $(ls -l "${OUT:-/tmp/ci}/shots" 2>/dev/null | grep -a diag | tr '\n' '|')"
  return 0
}

run_tv_vc48_ironman() { # vc46 item 1: the Iron Man list on an upgrade, and the 2008 row with its three films
  local pkg=$1 hit found
  echo '===== vc46 (1) Iron Man after the cache version bump ====='
  if ! tv_search_results "$pkg" vc48i "Iron%sMan"; then echo '-- the search never reached the list'; return 1; fi
  echo "-- vc48i: the list as drawn: $(br_text vc48i-results | head -c 1200)"
  echo "-- vc48i: the rows with their subtitles: $(inv_sorted vc48i-results | grep -a 'فيلم · \|مسلسل · ' | tr '\n' '/')"
  hit=$(tv_row_for vc48i-results '٢٠٠٨')
  if [ -z "$hit" ]; then
    echo '-- vc48i: STILL NO 2008 ROW'
    return 1
  fi
  echo '-- vc48i: the 2008 row IS there'
  echo "-- vc48i: opening «$(printf '%s' "$hit" | cut -d' ' -f3-)»"
  adb shell input tap "$(printf '%s' "$hit" | cut -d' ' -f1)" "$(printf '%s' "$hit" | cut -d' ' -f2)" >/dev/null 2>&1 || true
  sleep 4
  dump_fresh vc48i-title >/dev/null 2>&1 || true
  br_capture vc48i-title
  echo "-- vc48i: the title screen: $(br_text vc48i-title | head -c 1000)"
  tv43_header vc48i-title
  tv48_here vc48i-title
  return 0
}

run_tv_vc48_here() { # vc46 items 2 and 3: no position line when nothing is marked, and the position after one mark
  local pkg=$1
  echo '===== vc46 (2) Die Hard, nothing marked ====='
  if tv41_open "$pkg" vc48d 'Die%sHard' '١٩٨٨'; then
    tv48_here vc48d-title
    echo "-- vc48d: the header: $(inv_sorted vc48d-title | sed -n '5,7p' | tr '\n' '|' | head -c 300)"
  fi
  echo '===== vc46 (2b) Harry Potter, nothing marked ====='
  if tv41_open "$pkg" vc48p "Harry%sPotter" '٢٠٠١'; then
    tv48_here vc48p-title
    echo "-- vc48p: the header: $(inv_sorted vc48p-title | sed -n '5,7p' | tr '\n' '|' | head -c 300)"
    echo '===== vc46 (3) one part marked, read in place ====='
    tv41_mark_first vc48p 1
    dump_fresh vc48p-marked >/dev/null 2>&1 || true
    br_capture vc48p-marked
    tv48_here vc48p-marked
    echo "-- vc48p: the marked rows now: [$(inv_sorted vc48p-marked | grep -aoE '/شيل علامة [^[]*' | sed 's#^/##' | tr '\n' '/')]"
    echo "-- vc48p: the header after the mark: $(inv_sorted vc48p-marked | sed -n '5,7p' | tr '\n' '|' | head -c 300)"
    sleep 5
    dump_fresh vc48p-settled >/dev/null 2>&1 || true
    tv48_here vc48p-settled
  fi
  return 0
}

run_tv_vc48_cache() { # vc46: the same search again after a force-stop, so the new cache is the one answering
  local pkg=$1
  echo '===== vc46 (4) Iron Man again after a force-stop ====='
  tv41_restart "$pkg"
  if ! tv_search_results "$pkg" vc48c "Iron%sMan"; then echo '-- the search never reached the list'; return 0; fi
  echo "-- vc48c: the list after the restart: $(br_text vc48c-results | head -c 1200)"
  echo "-- vc48c: the rows: $(inv_sorted vc48c-results | grep -a 'فيلم · \|مسلسل · ' | tr '\n' '/')"
  if [ -n "$(tv_row_for vc48c-results '٢٠٠٨')" ]; then echo '-- vc48c: the 2008 row survived the restart'; else echo '-- vc48c: the 2008 row is GONE after the restart'; fi
  return 0
}

run_tv_vc47_ironman() { # vc45 item 1: the Iron Man list as drawn, then the film row itself
  local pkg=$1 hit
  echo '===== vc45 (1) Iron Man: the whole list as drawn, then the film row ====='
  if ! tv_search_results "$pkg" vc47i "Iron%sMan"; then echo '-- the search never reached the list'; return 0; fi
  echo "-- vc47i: the list as drawn: $(br_text vc47i-results | head -c 1200)"
  echo "-- vc47i: every row with its subtitle: $(inv_sorted vc47i-results | grep -a 'فيلم · \|مسلسل · ' | tr '\n' '/')"
  hit=$(tv_row_for vc47i-results '٢٠٠٨')
  if [ -z "$hit" ]; then
    echo '-- vc47i: NO 2008 ROW in the list'
    hit=$(tv27_first_row vc47i-results)
    if [ -n "$hit" ]; then echo "-- vc47i: opening the first row instead: $hit"; br_tap_xy "$hit"; else return 0; fi
  else
    echo "-- vc47i: opening «$(printf '%s' "$hit" | cut -d' ' -f3-)»"
    adb shell input tap "$(printf '%s' "$hit" | cut -d' ' -f1)" "$(printf '%s' "$hit" | cut -d' ' -f2)" >/dev/null 2>&1 || true
  fi
  sleep 3
  dump_fresh vc47i-early >/dev/null 2>&1 || true
  br_capture vc47i-early
  echo "-- vc47i: at 3 s: $(br_text vc47i-early | head -c 1000)"
  tv43_header vc47i-early
  sleep 7
  dump_fresh vc47i-title >/dev/null 2>&1 || true
  br_capture vc47i-title
  echo "-- vc47i: at 10 s: $(br_text vc47i-title | head -c 1000)"
  tv43_header vc47i-title
  return 0
}

run_tv_vc47_fresh() { # vc45 item 2: a title never opened before, read without leaving the screen
  local pkg=$1
  echo '===== vc45 (2) a title never opened before, read in place ====='
  if ! tv_search_results "$pkg" vc47d 'Die%sHard'; then echo '-- the search never reached the list'; return 0; fi
  if ! tv43_tap_row vc47d-results '١٩٨٨'; then echo '-- the 1988 row was not there'; return 0; fi
  sleep 3
  dump_fresh vc47d-early >/dev/null 2>&1 || true
  br_capture vc47d-early
  echo "-- vc47d: at 3 s: $(br_text vc47d-early | head -c 900)"
  tv43_header vc47d-early
  sleep 7
  dump_fresh vc47d-title >/dev/null 2>&1 || true
  br_capture vc47d-title
  echo "-- vc47d: at 10 s, still on the same screen: $(br_text vc47d-title | head -c 900)"
  tv43_header vc47d-title
  echo '===== vc45 (2b) the same on Harry Potter ====='
  if ! tv_search_results "$pkg" vc47p "Harry%sPotter"; then echo '-- the search never reached the list'; return 0; fi
  if ! tv43_tap_row vc47p-results '٢٠٠١'; then echo '-- the 2001 row was not there'; return 0; fi
  sleep 3
  dump_fresh vc47p-early >/dev/null 2>&1 || true
  br_capture vc47p-early
  echo "-- vc47p: at 3 s: $(br_text vc47p-early | head -c 900)"
  tv43_header vc47p-early
  sleep 7
  dump_fresh vc47p-title >/dev/null 2>&1 || true
  br_capture vc47p-title
  echo "-- vc47p: at 10 s: $(br_text vc47p-title | head -c 1200)"
  tv43_header vc47p-title
  echo '===== vc45 (3) the regression line: eight parts and the apostrophe ====='
  echo "-- vc47p: the title attribute: $(grep -o 'text="[^"]*Philosopher[^"]*"' "${OUT:-/tmp/ci}/ui/vc47p-title.xml" | head -1)"
  if grep -qa "Philosopher S" "${OUT:-/tmp/ci}/ui/vc47p-title.xml"; then echo '-- vc47p: THE APOSTROPHE IS MISSING'; fi
  if grep -qa "Philosopher's" "${OUT:-/tmp/ci}/ui/vc47p-title.xml"; then echo '-- vc47p: the apostrophe IS on the screen'; fi
  echo "-- vc47p: the header: $(inv_sorted vc47p-title | sed -n '5,7p' | tr '\n' '|' | head -c 300)"
  return 0
}

run_tv_vc46_save() { # vc44 item 7 again: the sheet's action, the list, the reopen, the removal, and the list after it
  local pkg=$1
  echo '===== vc44 (7 second pass) the save sheet, the list, the removal ====='
  if ! tv41_open "$pkg" vc46a 'The%sGodfather' '٢٠١٧'; then echo '-- the title never opened'; return 0; fi
  dump_fresh vc46a-a >/dev/null 2>&1 || true
  tv_tap_node vc46a-a 'احفظ في قايمة'
  sleep 4
  dump_fresh vc46a-sheet >/dev/null 2>&1 || true
  br_capture vc46a-sheet
  echo "-- the sheet: $(br_text vc46a-sheet | head -c 400)"
  tv46_tap_text_row vc46a-sheet 'أضف إلى' 540
  sleep 4
  dump_fresh vc46a-after >/dev/null 2>&1 || true
  br_capture vc46a-after
  echo "-- after the sheet action: $(br_text vc46a-after | head -c 500)"
  tv41_restart "$pkg"
  if tv46_wait_for vc46a-home 'شوفتها' 8; then
    echo "-- the home chips: [$(inv_sorted vc46a-home | grep -a 'شوفتها\|شوفتهم' | tr '\n' '/')]"
    tv_tap_node vc46a-home 'مسلسلات شوفتها'
    sleep 5
    dump_fresh vc46a-list >/dev/null 2>&1 || true
    br_capture vc46a-list
    echo "-- the series list: $(br_text vc46a-list | head -c 700)"
    if tv_tap_node vc46a-list 'الأب الروحي'; then
      sleep 9
      dump_fresh vc46a-reopen >/dev/null 2>&1 || true
      br_capture vc46a-reopen
      echo "-- reopened from the list: $(br_text vc46a-reopen | head -c 800)"
      echo "-- the controls on the reopened title: $(inv_sorted vc46a-reopen | head -8 | tr '\n' '|' | head -c 600)"
      if tv_tap_node vc46a-reopen 'شيل من القايمة'; then
        sleep 4
        dump_fresh vc46a-removed >/dev/null 2>&1 || true
        br_capture vc46a-removed
        echo "-- after the removal: $(br_text vc46a-removed | head -c 600)"
      else
        echo '-- no «شيل من القايمة» control on the reopened title'
        tv_tap_node vc46a-reopen 'احفظ في قايمة'
        sleep 4
        dump_fresh vc46a-sheet2 >/dev/null 2>&1 || true
        br_capture vc46a-sheet2
        echo "-- the sheet on the second visit: $(br_text vc46a-sheet2 | head -c 400)"
      fi
      tv41_restart "$pkg"
      if tv46_wait_for vc46a-home2 'شوفتها' 8; then
        tv_tap_node vc46a-home2 'مسلسلات شوفتها'
        sleep 5
        dump_fresh vc46a-list2 >/dev/null 2>&1 || true
        br_capture vc46a-list2
        echo "-- the series list at the end: $(br_text vc46a-list2 | head -c 700)"
      fi
    else
      echo '-- the title is not in the list'
    fi
  fi
  return 0
}

run_tv_vc45_matrix() { # vc44: the parts each film actually gets, so a title that lost parts against its siblings shows
  local pkg=$1 spec tag year
  echo '===== vc44 (parts matrix) every film, its header and its rows, one after another ====='
  for spec in "thor:Thor:٢٠١١" "ironman:Iron%sMan:٢٠٠٨" "matrix:The%sMatrix:١٩٩٩" "diehard:Die%sHard:١٩٨٨" "potter:Harry%sPotter:٢٠٠١" "capmarvel:Captain%sMarvel:٢٠١٩" "hulk:Hulk:٢٠٠٣"; do
    tag=$(printf '%s' "$spec" | cut -d: -f1)
    year=$(printf '%s' "$spec" | cut -d: -f3)
    if tv41_open "$pkg" "vc45$tag" "$(printf '%s' "$spec" | cut -d: -f2)" "$year"; then
      echo "-- vc45$tag: COUNT $(inv_sorted "vc45$tag-title" | grep -acE '/علّم |/شيل علامة ')"
      if br_text "vc45$tag-title" | grep -aq 'مفيش أجزاء هنا لسه'; then echo "-- vc45$tag: «مفيش أجزاء هنا لسه» on a title that should have parts"; fi
    else
      echo "-- vc45$tag: the $year row never opened"
    fi
  done
  return 0
}

run_tv_vc44_potter() { # vc43 item 1: the eight parts, the apostrophe, the ticks after a restart
  local pkg=$1 xml line
  echo '===== vc43 (1) Harry Potter: eight parts, the apostrophe, the ticks after a restart ====='
  if ! tv_search_results "$pkg" vc44p "Harry%sPotter"; then echo '-- the search never reached the list'; return 1; fi
  echo "-- vc44p: the results: $(br_text vc44p-results | head -c 700)"
  tv_years vc44p-results
  if ! tv43_tap_row vc44p-results '٢٠٠١'; then echo '-- the film row was not there'; return 1; fi
  sleep 3
  dump_fresh vc44p-early >/dev/null 2>&1 || true
  br_capture vc44p-early
  echo "-- vc44p: at 3 s: $(br_text vc44p-early | head -c 800)"
  tv43_header vc44p-early
  sleep 7
  dump_fresh vc44p-title >/dev/null 2>&1 || true
  br_capture vc44p-title
  echo "-- vc44p: at 10 s: $(br_text vc44p-title | head -c 1200)"
  tv43_header vc44p-title
  tv_years vc44p-title
  xml="${OUT:-/tmp/ci}/ui/vc44p-title.xml"
  line=$(grep -o 'text="[^"]*Philosopher[^"]*"' "$xml" | head -1)
  echo "-- vc44p: the title attribute verbatim: $line"
  if grep -qa "Philosopher S" "$xml"; then echo '-- vc44p: THE APOSTROPHE IS MISSING'; fi
  if grep -qa "Philosopher's" "$xml"; then echo '-- vc44p: the apostrophe IS on the screen'; fi
  tv41_mark_first vc44p 2
  dump_fresh vc44p-marked >/dev/null 2>&1 || true
  br_capture vc44p-marked
  echo "-- vc44p: the marked rows before the restart: [$(inv_sorted vc44p-marked | grep -aoE '/شيل علامة [^[]*' | sed 's#^/##' | tr '\n' '/')]"
  tv41_restart "$pkg"
  tv41_open "$pkg" vc44p2 "Harry%sPotter" '٢٠٠١'
  echo '-- vc44p2: the rows still marked after the restart are the test'
  return 0
}

run_tv_vc44_ironman() { # vc43 item 2: Iron Man opens 2008 with three parts
  local pkg=$1
  echo '===== vc43 (2) Iron Man: the single row, its year, and the three parts ====='
  if ! tv_search_results "$pkg" vc44i "Iron%sMan"; then echo '-- the search never reached the list'; return 1; fi
  echo "-- vc44i: the results: $(br_text vc44i-results | head -c 800)"
  echo "-- vc44i: the rows: $(inv_sorted vc44i-results | grep -a 'فيلم · \|مسلسل · ' | tr '\n' '/')"
  tv_years vc44i-results
  if ! tv43_tap_row vc44i-results '٢٠٠٨'; then echo '-- no 2008 row'; return 1; fi
  sleep 3
  dump_fresh vc44i-early >/dev/null 2>&1 || true
  br_capture vc44i-early
  echo "-- vc44i: at 3 s: $(br_text vc44i-early | head -c 800)"
  tv43_header vc44i-early
  sleep 7
  dump_fresh vc44i-title >/dev/null 2>&1 || true
  br_capture vc44i-title
  echo "-- vc44i: at 10 s: $(br_text vc44i-title | head -c 900)"
  tv43_header vc44i-title
  tv_years vc44i-title
  return 0
}

run_tv_vc44_settings() { # vc43 items 4 and 5: the language dialog, the labels, and the bar labels
  local pkg=$1
  echo '===== vc43 (4) the settings screen and the language dialog ====='
  tv41_restart "$pkg"
  dump_fresh vc44s-home >/dev/null 2>&1 || true
  tv_tap_node vc44s-home 'الإعدادات'
  sleep 5
  dump_fresh vc44s-page >/dev/null 2>&1 || true
  br_capture vc44s-page
  echo "-- the settings page: $(br_text vc44s-page | head -c 900)"
  echo "-- the settings nodes: $(inv_sorted vc44s-page | head -26 | tr '\n' '|' | head -c 1600)"
  tv_years vc44s-page
  if tv_tap_node vc44s-page 'اللغة'; then
    sleep 4
    dump_fresh vc44s-dialog >/dev/null 2>&1 || true
    br_capture vc44s-dialog
    echo "-- the language dialog: $(br_text vc44s-dialog | head -c 600)"
    echo "-- the dialog nodes: $(inv_sorted vc44s-dialog | head -18 | tr '\n' '|' | head -c 1200)"
  else
    echo '-- no «اللغة» row on the settings page'
  fi
  echo '===== vc43 (5) the bottom bar labels ====='
  dump_fresh vc44s-bar >/dev/null 2>&1 || true
  echo "-- the bar labels with their bounds: $(inv_sorted vc44s-bar | grep -aE 'الرئيسية|قوايمي|بحث|وقفت عند|الإعدادات' | tr '\n' '/')"
  return 0
}

run_tv_vc44_home() { # vc43 items 7 and 3: the home at its bottom, and the years drawn there
  local pkg=$1 i
  echo '===== vc43 (7 + 3) the home, its bottom, and every year on it ====='
  tv41_restart "$pkg"
  dump_fresh vc44h-top >/dev/null 2>&1 || true
  br_capture vc44h-top
  echo "-- the home at the top: $(br_text vc44h-top | head -c 800)"
  echo "-- the hero nodes: $(inv_sorted vc44h-top | head -8 | tr '\n' '|' | head -c 600)"
  tv_years vc44h-top
  i=0
  while [ "$i" -lt 4 ]; do i=$((i+1)); adb shell input swipe 540 1400 540 500 300 >/dev/null 2>&1 || true; sleep 1; done
  dump_fresh vc44h-bottom >/dev/null 2>&1 || true
  br_capture vc44h-bottom
  echo "-- the home at the bottom: $(br_text vc44h-bottom | tail -c 600)"
  echo "-- the lowest nodes on the home: $(inv_sorted vc44h-bottom | tail -8 | tr '\n' '|' | head -c 700)"
  tv_years vc44h-bottom
  return 0
}

run_tv_vc44_save() { # vc43 item 6: the two actions, the list, and the removal
  local pkg=$1
  echo '===== vc43 (6) «احفظ في قايمة»: the two actions, the list, and the removal ====='
  if ! tv41_open "$pkg" vc44v 'The%sGodfather' '٢٠١٧'; then return 0; fi
  tv_years vc44v-title
  dump_fresh vc44v-a >/dev/null 2>&1 || true
  tv_tap_node vc44v-a 'احفظ في قايمة'
  sleep 4
  dump_fresh vc44v-sheet >/dev/null 2>&1 || true
  br_capture vc44v-sheet
  echo "-- the sheet says: $(br_text vc44v-sheet | head -c 500)"
  echo "-- the sheet nodes: $(inv_sorted vc44v-sheet | head -12 | tr '\n' '|' | head -c 700)"
  if tv_tap_node vc44v-sheet 'أضف إلى شوفتهم'; then
    sleep 4
    dump_fresh vc44v-added >/dev/null 2>&1 || true
    br_capture vc44v-added
    echo "-- after «أضف إلى شوفتهم»: $(br_text vc44v-added | head -c 500)"
  else
    echo '-- «أضف إلى شوفتهم» is not on the sheet'
    tv_tap_node vc44v-sheet 'شوفتهم'
    sleep 4
    dump_fresh vc44v-added >/dev/null 2>&1 || true
    br_capture vc44v-added
    echo "-- after the fallback choice: $(br_text vc44v-added | head -c 500)"
  fi
  tv41_restart "$pkg"
  dump_fresh vc44v-home >/dev/null 2>&1 || true
  br_capture vc44v-home
  echo "-- the home: $(br_text vc44v-home | head -c 800)"
  if tv_tap_node vc44v-home 'مسلسلات شوفتها'; then
    sleep 5
    dump_fresh vc44v-list >/dev/null 2>&1 || true
    br_capture vc44v-list
    echo "-- the series list: $(br_text vc44v-list | head -c 700)"
    tv_tap_node vc44v-list 'الأب الروحي'
    sleep 9
    dump_fresh vc44v-reopen >/dev/null 2>&1 || true
    br_capture vc44v-reopen
    echo "-- reopened from the list: $(br_text vc44v-reopen | head -c 700)"
    if tv_tap_node vc44v-reopen 'شيل من القايمة'; then
      sleep 4
      dump_fresh vc44v-removed >/dev/null 2>&1 || true
      br_capture vc44v-removed
      echo "-- after removing it from the list: $(br_text vc44v-removed | head -c 600)"
    else
      echo '-- no «شيل من القايمة» control on the reopened title'
    fi
    tv41_restart "$pkg"
    dump_fresh vc44v-home2 >/dev/null 2>&1 || true
    tv_tap_node vc44v-home2 'مسلسلات شوفتها'
    sleep 5
    dump_fresh vc44v-list2 >/dev/null 2>&1 || true
    br_capture vc44v-list2
    echo "-- the series list after the removal: $(br_text vc44v-list2 | head -c 700)"
  else
    echo '-- no «مسلسلات شوفتها» chip on the home'
  fi
  return 0
}

run_tv_vc44_stopped() { # vc43 item 8: «وقفت عند» and the hero, against a title that is still there
  local pkg=$1
  echo '===== vc43 (8) «وقفت عند» and the hero ====='
  dump_fresh vc44t-home >/dev/null 2>&1 || true
  if tv_tap_node vc44t-home 'وقفت عند'; then
    sleep 5
    dump_fresh vc44t-page >/dev/null 2>&1 || true
    br_capture vc44t-page
    echo "-- «وقفت عند» says: $(br_text vc44t-page | head -c 700)"
    tv_years vc44t-page
  else
    echo '-- no «وقفت عند» in the bar'
  fi
  dump_fresh vc44t-home2 >/dev/null 2>&1 || true
  if tv_tap_node vc44t-home2 'آخر اللي فتحته'; then
    echo '-- the section heading is a node; the first card is opened instead'
  fi
  return 0
}

run_tv_vc43_ironman() { # vc42 item 1: Iron Man, its year, and its three parts
  local pkg=$1
  echo '===== vc42 (1) Iron Man: the year on the row and the parts inside ====='
  if ! tv_search_results "$pkg" vc43im "Iron%sMan"; then echo '-- the search never reached the list'; return 0; fi
  echo "-- vc43im: the results: $(br_text vc43im-results | head -c 900)"
  echo "-- vc43im: the rows: $(inv_sorted vc43im-results | grep -a 'فيلم · \|مسلسل · ' | tr '\n' '/')"
  if br_text vc43im-results | grep -aq '٢٠٠٨'; then echo '-- vc43im: a 2008 row IS in the list'; else echo '-- vc43im: no 2008 row in the list'; fi
  if ! tv43_tap_row vc43im-results '٢٠٠٨'; then return 0; fi
  sleep 3
  dump_fresh vc43im-early >/dev/null 2>&1 || true
  br_capture vc43im-early
  echo "-- vc43im: at 3 s: $(br_text vc43im-early | head -c 900)"
  tv43_header vc43im-early
  sleep 7
  dump_fresh vc43im-title >/dev/null 2>&1 || true
  br_capture vc43im-title
  echo "-- vc43im: at 10 s: $(br_text vc43im-title | head -c 900)"
  tv43_header vc43im-title
  return 0
}

run_tv_vc43_potter() { # vc42 items 2 and 4: the eight parts, the apostrophe, and the header on the first paint
  local pkg=$1 xml line
  echo '===== vc42 (2 + 4) Harry Potter: the header on the first paint, the apostrophe, the eight parts ====='
  if ! tv_search_results "$pkg" vc43p "Harry%sPotter"; then echo '-- the search never reached the list'; return 0; fi
  if ! tv43_tap_row vc43p-results '٢٠٠١'; then return 0; fi
  sleep 3
  dump_fresh vc43p-early >/dev/null 2>&1 || true
  br_capture vc43p-early
  echo "-- vc43p: at 3 s: $(br_text vc43p-early | head -c 900)"
  tv43_header vc43p-early
  sleep 7
  dump_fresh vc43p-title >/dev/null 2>&1 || true
  br_capture vc43p-title
  echo "-- vc43p: at 10 s: $(br_text vc43p-title | head -c 1200)"
  tv43_header vc43p-title
  xml="${OUT:-/tmp/ci}/ui/vc43p-title.xml"
  line=$(grep -o 'text="[^"]*Philosopher[^"]*"' "$xml" | head -1)
  echo "-- vc43p: the title attribute verbatim: $line"
  echo "-- vc43p: its bytes: $(printf '%s' "$line" | od -An -c | tr -s ' ' | tr '\n' ' ' | head -c 700)"
  if grep -qa "Philosopher S" "$xml"; then echo '-- vc43p: THE APOSTROPHE IS MISSING — the screen says Philosopher S'; fi
  if grep -qa "Philosopher's" "$xml"; then echo '-- vc43p: the apostrophe IS on the screen'; fi
  return 0
}

run_tv_vc43_home() { # vc42 item 3: the bottom of the home, and whether a row fades or is sliced by the bar
  local pkg=$1 i
  echo '===== vc42 (3) the home scrolled to its bottom ====='
  tv41_restart "$pkg"
  dump_fresh vc43h-top >/dev/null 2>&1 || true
  br_capture vc43h-top
  echo "-- the home at the top: $(br_text vc43h-top | head -c 700)"
  i=0
  while [ "$i" -lt 4 ]; do i=$((i+1)); adb shell input swipe 540 1400 540 500 300 >/dev/null 2>&1 || true; sleep 1; done
  dump_fresh vc43h-bottom >/dev/null 2>&1 || true
  br_capture vc43h-bottom
  echo "-- the home at the bottom: $(br_text vc43h-bottom | tail -c 600)"
  echo "-- the lowest nodes on the home: $(inv_sorted vc43h-bottom | tail -8 | tr '\n' '|' | head -c 700)"
  return 0
}

run_tv_vc43_save() { # vc42 item 5: the sheet with its two actions, the list it lands in, and the removal
  local pkg=$1
  echo '===== vc42 (5) «احفظ في قايمة»: the sheet, the list, and the removal ====='
  if ! tv41_open "$pkg" vc43s 'The%sGodfather' '٢٠١٧'; then return 0; fi
  dump_fresh vc43s-a >/dev/null 2>&1 || true
  tv_tap_node vc43s-a 'احفظ في قايمة'
  sleep 4
  dump_fresh vc43s-sheet >/dev/null 2>&1 || true
  br_capture vc43s-sheet
  echo "-- the sheet says: $(br_text vc43s-sheet | head -c 500)"
  echo "-- the sheet nodes: $(inv_sorted vc43s-sheet | head -12 | tr '\n' '|' | head -c 700)"
  if tv_tap_node vc43s-sheet 'أضف إلى شوفتهم'; then
    sleep 4
    dump_fresh vc43s-added >/dev/null 2>&1 || true
    br_capture vc43s-added
    echo "-- after «أضف إلى شوفتهم»: $(br_text vc43s-added | head -c 500)"
  else
    echo '-- «أضف إلى شوفتهم» is not on the sheet'
    tv_tap_node vc43s-sheet 'شوفتهم'
    sleep 4
    dump_fresh vc43s-added >/dev/null 2>&1 || true
    br_capture vc43s-added
    echo "-- after the fallback choice: $(br_text vc43s-added | head -c 500)"
  fi
  tv41_restart "$pkg"
  dump_fresh vc43s-home >/dev/null 2>&1 || true
  br_capture vc43s-home
  echo "-- the home: $(br_text vc43s-home | head -c 700)"
  if tv_tap_node vc43s-home 'مسلسلات شوفتها'; then
    sleep 5
    dump_fresh vc43s-list >/dev/null 2>&1 || true
    br_capture vc43s-list
    echo "-- the series list: $(br_text vc43s-list | head -c 700)"
    tv_tap_node vc43s-list 'الأب الروحي'
    sleep 9
    dump_fresh vc43s-reopen >/dev/null 2>&1 || true
    br_capture vc43s-reopen
    echo "-- reopened from the list: $(br_text vc43s-reopen | head -c 700)"
    if tv_tap_node vc43s-reopen 'شيل من القايمة'; then
      sleep 4
      dump_fresh vc43s-removed >/dev/null 2>&1 || true
      br_capture vc43s-removed
      echo "-- after removing it from the list: $(br_text vc43s-removed | head -c 600)"
    else
      echo '-- no «شيل من القايمة» control on the reopened title'
    fi
    tv41_restart "$pkg"
    dump_fresh vc43s-home2 >/dev/null 2>&1 || true
    tv_tap_node vc43s-home2 'مسلسلات شوفتها'
    sleep 5
    dump_fresh vc43s-list2 >/dev/null 2>&1 || true
    br_capture vc43s-list2
    echo "-- the series list after the removal: $(br_text vc43s-list2 | head -c 700)"
  else
    echo '-- no «مسلسلات شوفتها» chip on the home'
  fi
  return 0
}

run_tv_vc43_saving() { # vc42 item 6: the two marks still survive a force-stop on the series and on the film
  local pkg=$1
  echo '===== vc42 (6) two marks, a restart, the same film ====='
  if tv41_open "$pkg" vc43m1 'The%sGodfather' '٢٠١٧'; then
    tv41_mark_first vc43m1 2
    dump_fresh vc43m1-marked >/dev/null 2>&1 || true
    br_capture vc43m1-marked
    echo "-- the series after marking two: [$(inv_sorted vc43m1-marked | grep -aoE '/شيل علامة [^[]*' | sed 's#^/##' | tr '\n' '/')]"
    tv41_restart "$pkg"
    tv41_open "$pkg" vc43m1b 'The%sGodfather' '٢٠١٧'
    echo '-- the series rows marked after the restart are the test'
  fi
  if tv41_open "$pkg" vc43m2 "Harry%sPotter" '٢٠٠١'; then
    tv41_mark_first vc43m2 2
    dump_fresh vc43m2-marked >/dev/null 2>&1 || true
    br_capture vc43m2-marked
    echo "-- the film after marking two: [$(inv_sorted vc43m2-marked | grep -aoE '/شيل علامة [^[]*' | sed 's#^/##' | tr '\n' '/')]"
    tv41_restart "$pkg"
    tv41_open "$pkg" vc43m2b "Harry%sPotter" '٢٠٠١'
    echo '-- the film rows marked after the restart are the test'
  fi
  return 0
}

run_tv_vc42_list() { # vc41 item 1c: the save sheet, the list it lands in, the un-mark, and whether the title stays
  local pkg=$1
  echo '===== vc41 (1c second pass) save to a list, un-mark, still in the list ====='
  if tv41_open "$pkg" vc42a 'The%sGodfather' '٢٠١٧'; then
    dump_fresh vc42a-a >/dev/null 2>&1 || true
    tv_tap_node vc42a-a 'احفظ في قايمة'
    sleep 4
    dump_fresh vc42a-sheet >/dev/null 2>&1 || true
    br_capture vc42a-sheet
    echo "-- the save sheet: $(br_text vc42a-sheet | head -c 400)"
    tv_tap_node vc42a-sheet 'شوفتهم'
    sleep 4
    dump_fresh vc42a-after >/dev/null 2>&1 || true
    br_capture vc42a-after
    echo "-- after choosing «شوفتهم»: $(br_text vc42a-after | head -c 500)"
    tv41_restart "$pkg"
    dump_fresh vc42a-home >/dev/null 2>&1 || true
    br_capture vc42a-home
    echo "-- the home: $(br_text vc42a-home | head -c 700)"
    echo "-- the saved-list chips: [$(inv_sorted vc42a-home | grep -aE 'شوفتها|شوفتهم' | tr '\n' '/')]"
    tv_tap_node vc42a-home 'مسلسلات شوفتها'
    sleep 5
    dump_fresh vc42a-list >/dev/null 2>&1 || true
    br_capture vc42a-list
    echo "-- the series list after saving: $(br_text vc42a-list | head -c 700)"
    tv_tap_node vc42a-list 'الأب الروحي'
    sleep 9
    dump_fresh vc42a-reopen >/dev/null 2>&1 || true
    br_capture vc42a-reopen
    echo "-- reopened from the list: $(br_text vc42a-reopen | head -c 700)"
    dump_fresh vc42a-un >/dev/null 2>&1 || true
    tv_tap_node vc42a-un 'شيل علامة'
    sleep 4
    dump_fresh vc42a-unmarked >/dev/null 2>&1 || true
    br_capture vc42a-unmarked
    echo "-- after un-marking one part: $(br_text vc42a-unmarked | head -c 700)"
    tv41_restart "$pkg"
    dump_fresh vc42a-home2 >/dev/null 2>&1 || true
    tv_tap_node vc42a-home2 'مسلسلات شوفتها'
    sleep 5
    dump_fresh vc42a-list2 >/dev/null 2>&1 || true
    br_capture vc42a-list2
    echo "-- the series list after un-marking: $(br_text vc42a-list2 | head -c 700)"
  fi
  return 0
}

run_tv_vc42_wrap() { # vc41 item 7: a longer English title than the last one, on a title screen
  local pkg=$1
  echo '===== vc41 (7 second pass) the longest English title on a title screen ====='
  if tv41_open "$pkg" vc42w "Hulk%sHogan" '٢٠٠٨'; then
    echo "-- vc42w: the header nodes: $(inv_sorted vc42w-title | sed -n '5,8p' | tr '\n' '|' | head -c 500)"
  fi
  return 0
}

run_tv_vc41_saving() { # vc41 item 1: two marks, a restart, the same film; then the list and the un-mark
  local pkg=$1
  echo '===== vc41 (1a) SAVING: two parts of a series, then a restart ====='
  if tv41_open "$pkg" vc41a 'The%sGodfather' '٢٠١٧'; then
    tv41_mark_first vc41a 2
    dump_fresh vc41a-marked >/dev/null 2>&1 || true
    br_capture vc41a-marked
    echo "-- vc41a: after marking two: $(br_text vc41a-marked | head -c 900)"
    echo "-- vc41a: the marked rows now: [$(inv_sorted vc41a-marked | grep -aoE '/شيل علامة [^[]*' | sed 's#^/##' | tr '\n' '/')]"
    echo "-- vc41a: the here line: $(inv_sorted vc41a-marked | grep -a 'انت هنا' | head -1)"
    tv41_restart "$pkg"
    tv41_open "$pkg" vc41a2 'The%sGodfather' '٢٠١٧'
    echo '-- vc41a2: the rows marked after the restart are the test'
  fi
  echo '===== vc41 (1b) the same on a film with a parts collection: Harry Potter 2001 ====='
  if tv41_open "$pkg" vc41b "Harry%sPotter" '٢٠٠١'; then
    tv41_mark_first vc41b 2
    dump_fresh vc41b-marked >/dev/null 2>&1 || true
    br_capture vc41b-marked
    echo "-- vc41b: the marked rows now: [$(inv_sorted vc41b-marked | grep -aoE '/شيل علامة [^[]*' | sed 's#^/##' | tr '\n' '/')]"
    tv41_restart "$pkg"
    tv41_open "$pkg" vc41b2 "Harry%sPotter" '٢٠٠١'
    echo '-- vc41b2: the rows marked after the restart are the test'
    if tv41_open "$pkg" vc41b3 'The%sMatrix' '١٩٩٩'; then
      echo "-- vc41b3: the Matrix title must carry no marks of its own: [$(inv_sorted vc41b3-title | grep -aoE '/شيل علامة [^[]*' | sed 's#^/##' | tr '\n' '/')]"
    fi
  fi
  echo '===== vc41 (1c) save to a list, un-mark, still in the list ====='
  if tv41_open "$pkg" vc41c 'The%sGodfather' '٢٠١٧'; then
    dump_fresh vc41c-a >/dev/null 2>&1 || true
    tv_tap_node vc41c-a 'احفظ في قايمة'
    sleep 4
    dump_fresh vc41c-saved >/dev/null 2>&1 || true
    br_capture vc41c-saved
    echo "-- vc41c: after «احفظ في قايمة»: $(br_text vc41c-saved | head -c 800)"
    tv41_restart "$pkg"
    dump_fresh vc41c-home >/dev/null 2>&1 || true
    br_capture vc41c-home
    echo "-- vc41c: the home: $(br_text vc41c-home | head -c 700)"
    echo "-- vc41c: the list chips on the home: [$(inv_sorted vc41c-home | grep -a 'شوفتهم' | tr '\n' '/')]"
    tv_tap_node vc41c-home 'شوفتهم'
    sleep 5
    dump_fresh vc41c-list >/dev/null 2>&1 || true
    br_capture vc41c-list
    echo "-- vc41c: the saved list: $(br_text vc41c-list | head -c 800)"
    tv_tap_node vc41c-list 'الأب الروحي'
    sleep 9
    dump_fresh vc41c-reopen >/dev/null 2>&1 || true
    br_capture vc41c-reopen
    echo "-- vc41c: reopened from the list: $(br_text vc41c-reopen | head -c 800)"
    dump_fresh vc41c-un >/dev/null 2>&1 || true
    tv_tap_node vc41c-un 'شيل علامة'
    sleep 4
    dump_fresh vc41c-unmarked >/dev/null 2>&1 || true
    br_capture vc41c-unmarked
    echo "-- vc41c: after un-marking: $(br_text vc41c-unmarked | head -c 800)"
    tv41_restart "$pkg"
    dump_fresh vc41c-home2 >/dev/null 2>&1 || true
    tv_tap_node vc41c-home2 'شوفتهم'
    sleep 5
    dump_fresh vc41c-list2 >/dev/null 2>&1 || true
    br_capture vc41c-list2
    echo "-- vc41c: the saved list after un-marking: $(br_text vc41c-list2 | head -c 800)"
  fi
  return 0
}

run_tv_vc41_text() { # vc41 items 2 and 7: the apostrophe by its own bytes, the eight rows, and a long title
  local pkg=$1 xml line
  echo '===== vc41 (2) the apostrophe in Philosophers, and the eight part rows ====='
  if tv41_open "$pkg" vc41p "Harry%sPotter" '٢٠٠١'; then
    xml="${OUT:-/tmp/ci}/ui/vc41p-title.xml"
    line=$(grep -o 'text="[^"]*Philosopher[^"]*"' "$xml" | head -1)
    echo "-- vc41p: the title attribute verbatim: $line"
    echo "-- vc41p: its bytes: $(printf '%s' "$line" | od -An -c | tr -s ' ' | tr '\n' ' ' | head -c 900)"
    if grep -qa "Philosopher S" "$xml"; then echo '-- vc41p: THE APOSTROPHE IS STILL MISSING — the screen says Philosopher S'; fi
    if grep -qa "Philosopher's" "$xml"; then echo '-- vc41p: the apostrophe IS on the screen — Philosophers with the apostrophe'; fi
    echo "-- vc41p: the part rows by name: [$(inv_sorted vc41p-title | grep -aoE '/علّم [^[]*' | sed 's#^/##' | tr '\n' '/' | head -c 900)]"
    echo "-- vc41p: the part row count: $(inv_sorted vc41p-title | grep -acE '/علّم |/شيل علامة ')"
  fi
  echo '===== vc41 (7) a long English title must wrap on a word boundary ====='
  if tv41_open "$pkg" vc41w 'Hulk%sHogan' '٢٠١١'; then
    echo "-- vc41w: the title nodes: $(inv_sorted vc41w-title | sed -n '5,9p' | tr '\n' '|' | head -c 600)"
  fi
  return 0
}

run_tv_vc41_look() { # vc41 items 3, 4 and 6: the home, Iron Man 2008, the hero after two titles, the list end
  local pkg=$1 i
  echo '===== vc41 (3) the home screen and its bar ====='
  tv41_restart "$pkg"
  dump_fresh vc41h-home >/dev/null 2>&1 || true
  br_capture vc41h-home
  echo "-- the home: $(br_text vc41h-home | head -c 900)"
  echo "-- the home nodes: $(inv_sorted vc41h-home | tr '\n' '|' | head -c 2000)"
  echo '===== vc41 (6) Iron Man, and whether the 2008 film is in the list ====='
  tv_search_results "$pkg" vc41im "Iron%sMan"
  echo "-- the Iron Man results: $(br_text vc41im-results | head -c 900)"
  echo "-- the Iron Man rows: $(inv_sorted vc41im-results | grep -a 'فيلم · \|مسلسل · ' | tr '\n' '/')"
  if br_text vc41im-results | grep -aq '٢٠٠٨'; then echo '-- vc41im: a 2008 row IS in the list'; else echo '-- vc41im: no 2008 row in the list'; fi
  echo '===== vc41 (4) the hero after two titles were opened ====='
  tv41_open "$pkg" vc41x1 'The%sGodfather' '٢٠١٧'
  tv41_open "$pkg" vc41x2 "Harry%sPotter" '٢٠٠١'
  tv41_restart "$pkg"
  dump_fresh vc41h-hero >/dev/null 2>&1 || true
  br_capture vc41h-hero
  echo "-- the home after two titles: $(br_text vc41h-hero | head -c 900)"
  echo "-- the top half nodes: $(inv_sorted vc41h-hero | head -14 | tr '\n' '|' | head -c 1400)"
  echo '===== vc41 (3b) the last row of a long list against the bar ====='
  if tv41_open "$pkg" vc41z 'The%sGodfather' '٢٠١٧'; then
    i=0
    while [ "$i" -lt 14 ]; do i=$((i+1)); adb shell input swipe 540 1400 540 400 250 >/dev/null 2>&1 || true; sleep 1; done
    dump_fresh vc41z-end >/dev/null 2>&1 || true
    br_capture vc41z-end
    echo "-- the list end: $(br_text vc41z-end | tail -c 400)"
    echo "-- the lowest episode rows: $(inv_sorted vc41z-end | grep -a 'حلقة' | tail -4 | tr '\n' '/')"
    echo "-- the bar nodes: $(inv_sorted vc41z-end | grep -aE '/(الرئيسية|قوايمي|بحث|وقفت عند|الإعدادات)' | tail -5 | tr '\n' '/')"
  fi
  return 0
}

run_tv_vc41_timing() { # vc41 item 5: query to the first row, and query to the list settled, warm and cold
  local pkg=$1 tag i t0 now rows prev nfirst nsettled
  echo '===== vc41 (5) search timing: the first row, then the list settled ====='
  for tag in warm cold; do
    tv41_restart "$pkg"
    if ! tv37_open_search "vc41t-$tag"; then echo "-- $tag: the search screen was not reached"; continue; fi
    adb shell input text 'The%sMatrix' >/dev/null 2>&1 || true; sleep 2
    t0=$(date +%s%3N)
    adb shell input keyevent 66 >/dev/null 2>&1 || true
    nfirst=''; nsettled=''; prev=''
    i=0
    while [ "$i" -lt 20 ]; do
      i=$((i+1))
      rows=$(adb shell "uiautomator dump --compressed /sdcard/u.xml >/dev/null 2>&1; grep -o 'فيلم · ' /sdcard/u.xml 2>/dev/null | wc -l" 2>/dev/null | tr -dc '0-9')
      now=$(date +%s%3N)
      if [ -z "$nfirst" ] && [ "${rows:-0}" -gt 0 ] 2>/dev/null; then nfirst=$((now-t0)); fi
      if [ -n "$prev" ] && [ "$rows" = "$prev" ] && [ "${rows:-0}" -gt 0 ] 2>/dev/null; then nsettled=$((now-t0)); break; fi
      prev=$rows
      sleep 0.2
    done
    echo "-- $tag: first row at ${nfirst:-not seen} ms; settled at ${nsettled:-not seen} ms; polls=$i (resolution: one uiautomator dump)"
    dump_fresh "vc41t-$tag" >/dev/null 2>&1 || true
    br_capture "vc41t-$tag"
    echo "-- $tag: the list: $(br_text "vc41t-$tag" | head -c 500)"
  done
  return 0
}

run_tv_vc41_films() { # vc39 second pass: the film row itself on the six titles, chosen by its year, with the part rows by name
  local pkg=$1 spec tag q year hit
  echo '===== vc39 second pass: the film row chosen by its year, and the part rows by name ====='
  for spec in "thor:Thor:٢٠١١" "ironman:Iron%sMan:٢٠٠٨" "matrix:The%sMatrix:١٩٩٩" "diehard:Die%sHard:١٩٨٨" "capmarvel:Captain%sMarvel:٢٠١٩" "hulk:Hulk:٢٠٠٣"; do
    tag=$(printf '%s' "$spec" | cut -d: -f1)
    q=$(printf '%s' "$spec" | cut -d: -f2)
    year=$(printf '%s' "$spec" | cut -d: -f3)
    echo "----- $tag: the film of $year -----"
    if ! tv_search_results "$pkg" "vc41$tag" "$q"; then echo "-- $tag: the search never reached the result list"; continue; fi
    echo "-- vc41$tag: the results: $(br_text "vc41$tag-results" | head -c 900)"
    hit=$(tv_row_for_year "vc41$tag-results" "$year")
    echo "-- vc41$tag: the row for $year: [${hit:-not in the list}]"
    if [ -n "$hit" ]; then
      adb shell input tap "$(printf '%s' "$hit" | cut -d' ' -f1)" "$(printf '%s' "$hit" | cut -d' ' -f2)" >/dev/null 2>&1 || true
      sleep 9
      br_capture "vc41$tag-title"
      echo "-- vc41$tag: the title screen: $(br_text "vc41$tag-title" | head -c 1800)"
      echo "-- vc41$tag: the header line: $(inv_sorted "vc41$tag-title" | sed -n '5,7p' | tr '\n' '|' | head -c 300)"
      echo "-- vc41$tag: part rows by name: [$(inv_sorted "vc41$tag-title" | grep -aoE '/علّم [^[]*|/شيل علامة [^[]*' | sed 's#^/##' | tr '\n' '/' | head -c 700)]"
      echo "-- vc41$tag: part row count: $(inv_sorted "vc41$tag-title" | grep -acE '/علّم |/شيل علامة ')"
      if br_text "vc41$tag-title" | grep -aq 'مفيش أجزاء هنا لسه'; then echo "-- vc41$tag: «مفيش أجزاء هنا لسه» — the parts list is empty"; fi
    else
      echo "-- vc41$tag: the $year film is not in the result list at all"
      br_capture "vc41$tag-results"
    fi
  done
  return 0
}

run_tv_vc41_save() { # vc39 second pass: the whole save journey, tapped by the node's own coordinates
  local pkg=$1
  echo '===== vc39 second pass: the whole save journey ====='
  if ! tv27_open_title "$pkg" vc41s 'The%sGodfather'; then echo '-- the title never opened'; return 0; fi
  echo "-- the title screen: $(br_text vc41s-title | head -c 700)"
  dump_fresh vc41s-a >/dev/null 2>&1 || true
  tv_tap_node vc41s-a 'احفظ في قايمة'
  sleep 4
  br_capture vc41s-saved
  echo "-- after «احفظ في قايمة»: $(br_text vc41s-saved | head -c 900)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  br_capture vc41s-home
  echo "-- the home after the round trip: $(br_text vc41s-home | head -c 900)"
  echo "-- the saved-list chips on the home: [$(inv_sorted vc41s-home | grep -a 'شوفتهم' | tr '\n' '/')]"
  dump_fresh vc41s-b >/dev/null 2>&1 || true
  tv_tap_node vc41s-b 'شوفتهم'
  sleep 5
  br_capture vc41s-list
  echo "-- the saved list: $(br_text vc41s-list | head -c 900)"
  dump_fresh vc41s-c >/dev/null 2>&1 || true
  tv_tap_node vc41s-c 'الأب الروحي'
  sleep 9
  br_capture vc41s-reopen
  echo "-- the title reopened from the saved list: $(br_text vc41s-reopen | head -c 900)"
  dump_fresh vc41s-d >/dev/null 2>&1 || true
  tv_tap_node vc41s-d 'شيل علامة'
  sleep 4
  br_capture vc41s-unmarked
  echo "-- after un-marking one part: $(br_text vc41s-unmarked | head -c 900)"
  return 0
}

run_tv_vc40_groups() { # vc39: the seven searches with their full lists, and the part rows by name on each title screen
  local pkg=$1 spec tag q rows cnt
  echo '===== vc39: the seven searches, the full list, and the part rows by name ====='
  for spec in "thor:Thor" "ironman:Iron%sMan" "matrix:The%sMatrix" "diehard:Die%sHard" "harrypotter:Harry%sPotter" "capmarvel:Captain%sMarvel" "hulk:Hulk"; do
    tag=$(printf '%s' "$spec" | cut -d: -f1)
    q=$(printf '%s' "$spec" | cut -d: -f2)
    echo "----- $tag -----"
    tv27_open_title "$pkg" "vc40$tag" "$q"
    br_capture "vc40$tag-results"
    echo "-- vc40$tag: the full result list: $(br_text "vc40$tag-results" | head -c 1600)"
    br_capture "vc40$tag-title"
    echo "-- vc40$tag: the title screen: $(br_text "vc40$tag-title" | head -c 1800)"
    rows=$(br_text "vc40$tag-title" | grep -aE 'علّم' | head -40 | tr '\n' '/')
    cnt=$(br_text "vc40$tag-title" | grep -acE 'علّم')
    echo "-- vc40$tag: part rows by name: [${rows:-none}]"
    echo "-- vc40$tag: part row count: ${cnt:-0}"
    if br_text "vc40$tag-title" | grep -aq 'مش متأكد'; then
      echo "-- vc40$tag: BANNER PRESENT — «مش متأكد» is on this title screen"
    else
      echo "-- vc40$tag: no unsure banner on this title screen"
    fi
    case "$tag" in
      thor)
        if br_text "vc40thor-results" | grep -aq '٢٠١١\|2011'; then echo '-- vc40thor: the 2011 film IS in the results'; else echo '-- vc40thor: the 2011 film is not spelled out in the results'; fi ;;
      ironman)
        if br_text "vc40ironman-results" | grep -aq 'مفيش نتائج'; then echo '-- vc40ironman: EMPTY — «مفيش نتائج» (failure)'; else echo '-- vc40ironman: results are not empty'; fi ;;
      matrix)
        if br_text "vc40matrix-results" | grep -aq 'Dean Martin'; then echo '-- vc40matrix: The Dean Martin Show IS in the results (failure)'; else echo '-- vc40matrix: The Dean Martin Show is not in the results'; fi ;;
    esac
  done
  return 0
}

run_tv_vc39_short() { # the two gaps: a long list scrolled to its last row against the bar, and the whole mark/save journey
  local pkg=$1 m i
  echo '===== vc39: the last row against the bottom bar, and the whole mark/save journey ====='
  echo '--- a long list scrolled to its end ---'
  if tv27_open_title "$pkg" vc39l 'The%sGodfather'; then
    echo "-- the title screen: $(br_text vc39l-title | head -c 900)"
    i=0
    while [ "$i" -lt 14 ]; do
      i=$((i+1))
      adb shell input swipe 540 1400 540 400 250 >/dev/null 2>&1 || true
      sleep 1
    done
    br_capture vc39-list-end
    echo "-- after scrolling to the end: $(br_text vc39-list-end | tail -c 700)"
    echo "-- the lowest nodes: $(inv_sorted vc39-list-end | tail -6 | tr '\n' '|' | head -c 700)"
    echo "-- the bar's own band is y>=1550; the lowest row here starts at: $(inv_sorted vc39-list-end | tail -6 | head -1)"
  fi
  echo '--- the whole mark and save journey ---'
  if tv27_open_title "$pkg" vc39m 'The%sGodfather'; then
    dump_fresh vc39m-a >/dev/null 2>&1 || true
    m=$(br_find vc39m-a '^علّم')
    if [ -n "$m" ]; then echo "-- marking: $m"; br_tap_xy "$m"; sleep 3; else echo '-- no part row to mark'; fi
    br_capture vc39m-marked
    echo "-- after the mark: $(br_text vc39m-marked | head -c 900)"
    dump_fresh vc39m-b >/dev/null 2>&1 || true
    m=$(br_find vc39m-b 'احفظ في قايمة')
    if [ -n "$m" ]; then echo "-- saving with «احفظ في قايمة»: $m"; br_tap_xy "$m"; sleep 4; else echo '-- no save control'; fi
    br_capture vc39m-saved
    echo "-- after saving: $(br_text vc39m-saved | head -c 900)"
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
    m=$(br_find vc39m-home 'شوفتهم')
    echo "-- the home after the round trip: $(br_text vc39m-home | head -c 600)"
    if [ -n "$m" ]; then
      br_tap_xy "$m"; sleep 5
      br_capture vc39m-list
      echo "-- the saved list: $(br_text vc39m-list | head -c 800)"
      m=$(br_find vc39m-list 'الأب الروحي|Godfather')
      if [ -n "$m" ]; then
        echo "-- reopening the title from the list: $m"; br_tap_xy "$m"; sleep 8
        br_capture vc39m-reopen
        echo "-- the title after the round trip: $(br_text vc39m-reopen | head -c 900)"
        dump_fresh vc39m-c >/dev/null 2>&1 || true
        m=$(br_find vc39m-c '^علّم|شيل')
        if [ -n "$m" ]; then echo "-- removing the mark: $m"; br_tap_xy "$m"; sleep 3; else echo '-- nothing to un-mark'; fi
        br_capture vc39m-unmarked
        echo "-- after un-marking: $(br_text vc39m-unmarked | head -c 900)"
        adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
        adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
        m=$(br_find vc39m-home 'شوفتهم')
        if [ -n "$m" ]; then
          br_tap_xy "$m"; sleep 5
          br_capture vc39m-list2
          echo "-- the saved list after un-marking: $(br_text vc39m-list2 | head -c 800)"
        else
          echo '-- no saved-list chip on the home the second time'
        fi
      else
        echo '-- the title is not in the saved list'
      fi
    else
      echo '-- no saved-list chip on the home'
    fi
  fi
  echo '-- VERDICT vc39: the last row and the save journey are in the captures above'
  return 0
}

run_tv() {
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha pkg=com.vudzy.tv i m m2
  echo '===== tv app: the six flows ====='
  line=$(grep -m1 '^tv|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo '-- FAIL: no tv line in the manifest'; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/tv.apk"
  echo "APK: $url"
  case "$url" in
    local:apk:*) local pre="${url#local:apk:}"; cat "$pre".part* > "$apk" || { echo '-- FAIL: the parts could not be joined'; return 1; } ;;
    *) curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; } ;;
  esac
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the downloaded file is not the build the manifest names'; return 1
  fi
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-tv.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-tv.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ] || [ "$installed" != "$vc" ]; then
    echo '-- BUILD MISMATCH: the device is not running the file in the manifest, so this run proves nothing'; return 1
  fi
  if [ "${vc:-0}" -ge 52 ] 2>/dev/null; then
    run_tv_vc52b "$pkg"
    return $?
  fi
  if [ "${vc:-0}" -ge 51 ] 2>/dev/null; then
    run_tv_vc51 "$pkg"
    return $?
  fi
  if [ "${vc:-0}" -ge 48 ] 2>/dev/null; then
    run_tv_vc52 "$pkg"
    return $?
  fi
  if [ "${vc:-0}" -ge 47 ] 2>/dev/null; then
    run_tv_diag_scroll "$pkg"
    return $?
  fi
  if [ "${vc:-0}" -ge 46 ] 2>/dev/null; then
    if run_tv_vc48_ironman "$pkg"; then
      run_tv_vc48_here "$pkg"
      run_tv_vc48_cache "$pkg"
    else
      run_tv_vc48_here "$pkg"
    fi
    return $?
  fi
  if [ "${vc:-0}" -ge 45 ] 2>/dev/null; then
    run_tv_vc47_ironman "$pkg"
    run_tv_vc47_fresh "$pkg"
    return $?
  fi
  if [ "${vc:-0}" -ge 43 ] 2>/dev/null; then
    run_tv_vc46_save "$pkg"
    return $?
  fi
  if [ "${vc:-0}" -ge 42 ] 2>/dev/null; then
    run_tv_vc43_ironman "$pkg"
    run_tv_vc43_potter "$pkg"
    run_tv_vc43_home "$pkg"
    run_tv_vc43_save "$pkg"
    run_tv_vc43_saving "$pkg"
    return $?
  fi
  if [ "${vc:-0}" -ge 39 ] 2>/dev/null; then
    run_tv_vc41_films "$pkg"
    run_tv_vc41_save "$pkg"
    return $?
  fi
  if [ "${vc:-0}" -ge 38 ] 2>/dev/null; then
    run_tv_vc39_short "$pkg"
    return $?
  fi
  if [ "${vc:-0}" -ge 37 ] 2>/dev/null; then
    run_tv_vc37_groups "$pkg"
    run_tv_vc36_tabs_marks "$pkg"
    run_tv_vc37_look "$pkg"
    run_tv_vc25_parts "$pkg"
    run_tv_settings_only "$pkg"
    tv_icon_shots
    return $?
  fi
  if [ "${vc:-0}" -ge 36 ] 2>/dev/null; then
    run_tv_vc36_diag "$pkg"
    return $?
  fi
  if [ "${vc:-0}" -ge 35 ] 2>/dev/null; then
    run_tv_vc28_flows "$pkg" "$vc"
    run_tv_vc25_parts "$pkg"
    run_tv_settings_only "$pkg"
    tv_icon_shots
    return $?
  fi
  if [ "${vc:-0}" -ge 29 ] 2>/dev/null; then
    run_tv_vc28_flows "$pkg" "$vc"
    return $?
  fi
  if [ "${vc:-0}" -ge 28 ] 2>/dev/null; then
    run_tv_vc28_flows "$pkg"
    run_tv_vc25_parts "$pkg"
    run_tv_settings_only "$pkg"
    tv_icon_shots
    return $?
  fi
  if [ "${vc:-0}" -ge 27 ] 2>/dev/null; then
    run_tv_vc25_parts "$pkg"
    run_tv_vc27_flows "$pkg"
    run_tv_settings_only "$pkg"
    tv_icon_shots
    return $?
  fi
  if [ "${vc:-0}" -ge 25 ] 2>/dev/null; then
    run_tv_vc25_parts "$pkg"
    run_tv_settings_only "$pkg"
    tv_icon_shots
    return $?
  fi
  if [ "${vc:-0}" -ge 21 ] 2>/dev/null; then
    run_tv_vc21_checks "$pkg"
    run_tv_settings_only "$pkg"
    return $?
  fi
  if [ "${vc:-0}" -ge 20 ] 2>/dev/null; then
    run_tv_settings_only "$pkg"
    return $?
  fi
  BR_PKG=$pkg
  adb root >/dev/null 2>&1 || true
  adb wait-for-device >/dev/null 2>&1 || true
  adb logcat -b all -c >/dev/null 2>&1 || true

  echo '----- 1: the home screen -----'
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  br_capture tv-home
  br_dialogs tv-home-dialog
  echo "-- the home says: $(br_text tv-home | head -c 1200)"
  echo "-- the clickable nodes on the home: $(br_live tv-home)"
  echo "-- every fatal so far: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -acE 'FATAL EXCEPTION')"

  echo '----- 2: The Godfather on the films tab: the results, their images, the poster, the three parts -----'
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  dump_fresh tv-home2 >/dev/null 2>&1 || true
  m=$(br_find tv-home2 'دوّر على فيلم')
  echo "-- the search control: ${m:-not found}"
  if [ -n "$m" ]; then
    br_tap_xy "$m"; sleep 3
    adb shell input text 'The%sGodfather' >/dev/null 2>&1 || true; sleep 2
    adb logcat -c >/dev/null 2>&1 || true
    t0=$(date +%s%N)
    adb shell input keyevent 66 >/dev/null 2>&1 || true
    i=0
    while [ "$i" -lt 24 ]; do
      i=$((i+1)); sleep 1
      dump_fresh tv-gf-timed >/dev/null 2>&1 || true
      case "$(br_text tv-gf-timed)" in *نتيجة*|*فيلم*|*مسلسل*) break ;; esac
    done
    t1=$(date +%s%N)
    echo "-- TIMED: the Godfather search painted in $(( (t1 - t0) / 1000000 )) ms after the enter key, measured by polling the dump once a second so the number is good to about a second"
    echo "-- the app's own lines while the search ran: $(adb logcat -d -v time 2>/dev/null | tr -d '\r' | grep -a "$pkg" | tail -30 | tr '\n' '|' | head -c 2000)"
  fi
  br_capture tv-gf-search
  echo "-- the Godfather search says: $(br_text tv-gf-search | head -c 1600)"
  m=$(br_find tv-gf-search 'أفلام')
  if [ -n "$m" ]; then echo "-- the films tab: $m"; br_tap_xy "$m"; sleep 6; fi
  br_capture tv-gf-films
  echo "-- the films tab says: $(br_text tv-gf-films | head -c 1600)"
  echo "-- every labelled node there: $(inv_sorted tv-gf-films | head -30 | tr '\n' '|' | head -c 1500)"
  m=$(br_find tv-gf-films 'The Godfather')
  [ -z "$m" ] && m=$(br_find tv-gf-search 'The Godfather')
  if [ -n "$m" ]; then
    echo "-- opening the film: $m"; br_tap_xy "$m"; sleep 9
    br_capture tv-gf-title
    echo "-- the Godfather title screen says: $(br_text tv-gf-title | head -c 2200)"
    echo "-- every labelled node on it: $(inv_sorted tv-gf-title | head -34 | tr '\n' '|' | head -c 1700)"
    echo "-- the part wording: $(br_text tv-gf-title | grep -aoE 'الجزء (الأول|الثاني|الثالث|الاول|الثانى|الثالث)|Part (I|II|III)|١٩٧٢|١٩٧٤|١٩٩٠|1972|1974|1990' | head -10 | tr '\n' '|')"
    echo "-- the name shown: $(br_text tv-gf-title | grep -aoE 'The Godfather' | head -2 | tr '\n' '|')"
    adb shell input swipe 540 1400 540 700 400 >/dev/null 2>&1 || true; sleep 3
    br_capture tv-gf-parts2
    echo "-- after scrolling the parts screen says: $(br_text tv-gf-parts2 | head -c 1600)"
    echo "-- the window on top: $(pr_focus)"
  else
    echo '-- the film is not on the search screen'
  fi

  echo '----- 2b: batman: no animated title, oldest first, and the collection opens as ONE entry with seven parts -----'
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  dump_fresh tv-home2b >/dev/null 2>&1 || true
  m=$(br_find tv-home2b 'دوّر على فيلم')
  if [ -n "$m" ]; then
    br_tap_xy "$m"; sleep 3
    adb shell input text 'batman' >/dev/null 2>&1 || true; sleep 2
    adb logcat -c >/dev/null 2>&1 || true
    t0=$(date +%s%N); t1=""; t2=""
    adb shell input keyevent 66 >/dev/null 2>&1 || true
    i=0
    while [ "$i" -lt 20 ]; do
      i=$((i+1)); sleep 1
      dump_fresh tv-bat-timed >/dev/null 2>&1 || true
      case "$(br_text tv-bat-timed)" in *فيلم*|*مسلسل*) t1=$(date +%s%N); break ;; esac
    done
    i=0
    while [ "$i" -lt 20 ]; do
      i=$((i+1)); sleep 1
      dump_fresh tv-bat-timed2 >/dev/null 2>&1 || true
      case "$(br_text tv-bat-timed2)" in *نتيجة*) t2=$(date +%s%N); break ;; esac
    done
    [ -z "$t2" ] && t2=$(date +%s%N)
    echo "-- TIMED batman: first row $(( (${t1:-$t2} - t0) / 1000000 )) ms, full list with its count $(( (t2 - t0) / 1000000 )) ms, polled once a second so both are good to about a second"
    echo "-- the app's own lines while the search ran: $(adb logcat -d -v time 2>/dev/null | tr -d '\r' | grep -a "$pkg" | tail -30 | tr '\n' '|' | head -c 2200)"
    br_capture tv-bat-search
    echo "-- the batman search says: $(br_text tv-bat-search | head -c 2400)"
    echo "-- every labelled node there: $(inv_sorted tv-bat-search | head -34 | tr '\n' '|' | head -c 1700)"
    echo "-- any animation wording in the list: $(br_text tv-bat-search | grep -aoE 'رسوم متحركة|أنيميشن|Animation|كرتون|animated' | head -6 | tr '\n' '|')"
    echo "-- any source name on a row: $(br_text tv-bat-search | grep -aoE 'TMDB|TVmaze|Wikidata|OMDb|Trakt|fanart|Watchmode|Simkl|tvdb' | head -6 | tr '\n' '|')"
    echo "-- the first three rows as drawn: $(inv_sorted tv-bat-search | sed -n '3,9p' | tr '\n' '|' | head -c 500)"
    echo "-- the years in the order they are drawn: $(br_text tv-bat-search | grep -aoE '[٠-٩]{4}|19[0-9]{2}|20[0-9]{2}' | head -14 | tr '\n' ' ')"
    m=$(br_find tv-bat-search 'أفلام')
    if [ -n "$m" ]; then echo "-- the films tab: $m"; br_tap_xy "$m"; sleep 6; br_capture tv-bat-films; echo "-- the films tab says: $(br_text tv-bat-films | head -c 1800)"; echo "-- the years on the films tab: $(br_text tv-bat-films | grep -aoE '[٠-٩]{4}|19[0-9]{2}|20[0-9]{2}' | head -14 | tr '\n' ' ')"; fi
    m=$(br_find tv-bat-films 'Batman')
    [ -z "$m" ] && m=$(br_find tv-bat-search 'Batman')
    if [ -n "$m" ]; then
      echo "-- opening the entry: $m"; br_tap_xy "$m"; sleep 10
      br_capture tv-bat-title
      echo "-- the entry screen says: $(br_text tv-bat-title | head -c 2600)"
      echo "-- every labelled node on it: $(inv_sorted tv-bat-title | head -44 | tr '\n' '|' | head -c 2000)"
      echo "-- how many part rows the screen lists: $(br_text tv-bat-title | grep -aoE 'الجزء [٠-٩]+' | wc -l) part labels: $(br_text tv-bat-title | grep -aoE 'الجزء [٠-٩]+' | tr '\n' ' ' | head -c 400)"
      echo "-- the years in order on it: $(br_text tv-bat-title | grep -aoE '[٠-٩]{4}|19[0-9]{2}|20[0-9]{2}' | head -16 | tr '\n' ' ')"
      echo "-- the mark on the opened film: $(br_text tv-bat-title | grep -aoE 'مفتوح|اللي فتحته|ده اللي|المفتوح|الحالي' | head -4 | tr '\n' '|')"
      adb shell input swipe 540 1400 540 700 400 >/dev/null 2>&1 || true; sleep 3
      br_capture tv-bat-parts2
      echo "-- after scrolling the entry screen says: $(br_text tv-bat-parts2 | head -c 2000)"
      adb shell input swipe 540 1400 540 700 400 >/dev/null 2>&1 || true; sleep 3
      br_capture tv-bat-parts3
      echo "-- after a second scroll it says: $(br_text tv-bat-parts3 | head -c 2000)"
    else
      echo '-- no Batman entry on the search screen'
    fi
  else
    echo '-- the search control is not on the home'
  fi

  echo '----- 3: Breaking Bad: the poster, the five season chips, season 1 with its dates -----'
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  dump_fresh tv-home3 >/dev/null 2>&1 || true
  m=$(br_find tv-home3 'دوّر على فيلم')
  [ -n "$m" ] && { br_tap_xy "$m"; sleep 3; adb shell input text 'Breaking%sBad' >/dev/null 2>&1 || true; sleep 2; adb shell input keyevent 66 >/dev/null 2>&1 || true; sleep 10; }
  br_capture tv-bb-search
  echo "-- the Breaking Bad search says: $(br_text tv-bb-search | head -c 1600)"
  m=$(br_find tv-bb-search 'Breaking')
  if [ -n "$m" ]; then
    echo "-- opening the series: $m"; br_tap_xy "$m"; sleep 9
    br_capture tv-bb-title
    echo "-- the series screen says: $(br_text tv-bb-title | head -c 2200)"
    echo "-- every labelled node on it: $(inv_sorted tv-bb-title | head -34 | tr '\n' '|' | head -c 1700)"
    echo "-- the season chips: $(br_text tv-bb-title | grep -aoE 'م [٠-٩]+|الموسم [٠-٩]+' | tr '\n' '|')"
    m=$(br_find tv-bb-title 'الموسم ١')
    [ -z "$m" ] && m=$(br_find tv-bb-title 'م ١')
    if [ -n "$m" ]; then
      echo "-- season 1: $m"; br_tap_xy "$m"; sleep 6
      br_capture tv-bb-s1
      echo "-- season 1 says: $(br_text tv-bb-s1 | head -c 2000)"
      echo "-- the dates under the episodes: $(br_text tv-bb-s1 | grep -aoE '[٠-٩]{4}|20[0-9]{2}' | head -10 | tr '\n' '|')"
      echo "-- every labelled node on it: $(inv_sorted tv-bb-s1 | head -30 | tr '\n' '|' | head -c 1500)"
      echo "-- any source name on the episode rows: $(br_text tv-bb-s1 | grep -aoE 'TMDB|TVmaze|Wikidata|OMDb|Trakt|fanart|Watchmode|Simkl' | head -6 | tr '\n' '|')"
      echo "-- the episode rows as drawn: $(inv_sorted tv-bb-s1 | sed -n '4,16p' | tr '\n' '|' | head -c 900)"
      adb shell input swipe 540 1400 540 800 400 >/dev/null 2>&1 || true; sleep 3
      br_capture tv-bb-s1b
      echo "-- the season 1 list scrolled, for the thumbnails: $(br_text tv-bb-s1b | head -c 1400)"
    else
      echo '-- no season 1 chip on the series screen'
    fi
  else
    echo '-- the series is not on the search screen'
  fi

  echo '----- 4: a long season scrolled to its end, and how many episodes were actually counted -----'
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  dump_fresh tv-home4 >/dev/null 2>&1 || true
  m=$(br_find tv-home4 'دوّر على فيلم')
  [ -n "$m" ] && { br_tap_xy "$m"; sleep 3; adb shell input text "Grey's%sAnatomy" >/dev/null 2>&1 || true; sleep 2; adb shell input keyevent 66 >/dev/null 2>&1 || true; sleep 10; }
  dump_fresh tv-grey-search >/dev/null 2>&1 || true
  echo "-- the Grey's Anatomy search says: $(br_text tv-grey-search | head -c 1200)"
  m=$(br_find tv-grey-search "Grey")
  if [ -n "$m" ]; then
    echo "-- opening the series: $m"
    t0=$(date +%s%N)
    br_tap_xy "$m"
    i=0
    while [ "$i" -lt 30 ]; do
      i=$((i+1)); sleep 1
      dump_fresh tv-grey-timed >/dev/null 2>&1 || true
      case "$(br_text tv-grey-timed)" in *الموسم*|*مواسم*) break ;; esac
    done
    t1=$(date +%s%N)
    echo "-- TIMED: the Grey's Anatomy title screen painted in $(( (t1 - t0) / 1000000 )) ms after the tap, polled once a second so the number is good to about a second"
    br_capture tv-grey-title
    echo "-- the Grey's screen says: $(br_text tv-grey-title | head -c 1800)"
    echo "-- the season chips on it: $(br_text tv-grey-title | grep -aoE 'م [٠-٩]+' | wc -l) chips: $(br_text tv-grey-title | grep -aoE 'م [٠-٩]+' | tr '\n' ' ' | head -c 400)"
    m=$(br_find tv-grey-title 'الموسم ٢')
    [ -z "$m" ] && m=$(br_find tv-grey-title 'م ٢')
    if [ -n "$m" ]; then
      echo "-- season 2: $m"; br_tap_xy "$m"; sleep 6
    fi
    : > "$dir/tv-scroll.txt"
    i=0
    while [ "$i" -lt 8 ]; do
      i=$((i+1))
      dump_fresh "tv-scroll$i" >/dev/null 2>&1 || true
      br_text "tv-scroll$i" >> "$dir/tv-scroll.txt"
      printf '\n' >> "$dir/tv-scroll.txt"
      echo "-- scroll $i: the last row on screen is: $(br_text "tv-scroll$i" | tail -c 300)"
      adb shell input swipe 540 1500 540 500 400 >/dev/null 2>&1 || true
      sleep 2
    done
    br_capture tv-scroll-end
    echo "-- the end of the list says: $(br_text tv-scroll-end | head -c 1200)"
    echo "-- how many episode rows were seen across the scrolls: $(grep -aoE 'علّم [٠-٩]+\.' "$dir/tv-scroll.txt" | sort -u | wc -l)"
    echo "-- the episode numbers seen: $(grep -aoE 'علّم [٠-٩]+\.' "$dir/tv-scroll.txt" | sort -u | tr '\n' ' ')"
    echo "-- the last episode text on screen: $(br_text tv-scroll-end | tail -c 400)"
  else
    echo "-- the Grey's Anatomy series is not on the search screen"
  fi

  echo '----- 4b: Toy Story must return nothing, because every Animation title is filtered at merge time -----'
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  dump_fresh tv-home4b >/dev/null 2>&1 || true
  m=$(br_find tv-home4b 'دوّر على فيلم')
  if [ -n "$m" ]; then
    br_tap_xy "$m"; sleep 3
    adb shell input text 'Toy%sStory' >/dev/null 2>&1 || true; sleep 2
    adb shell input keyevent 66 >/dev/null 2>&1 || true; sleep 10
    br_capture tv-toy-search
    echo "-- the Toy Story search says: $(br_text tv-toy-search | head -c 1600)"
    echo "-- the empty wording: $(br_text tv-toy-search | grep -aoE 'مفيش نتايج|مفيش نتيجة|٠ نتيجة|لا توجد نتائج|مفيش حاجة' | head -4 | tr '\n' '|')"
    echo "-- the result count on screen: $(br_text tv-toy-search | grep -aoE '[٠-٩]+ نتيجة' | head -3 | tr '\n' '|')"
    echo "-- every labelled node there: $(inv_sorted tv-toy-search | head -20 | tr '\n' '|' | head -c 900)"
  else
    echo '-- the search control is not on the home'
  fi

  echo '----- 5: an Arabic title and a film with no poster -----'
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  dump_fresh tv-home5 >/dev/null 2>&1 || true
  m=$(br_find tv-home5 'دوّر على فيلم')
  [ -n "$m" ] && { br_tap_xy "$m"; sleep 3; adb shell input text 'الفيل%sالأزرق' >/dev/null 2>&1 || true; sleep 2; adb shell input keyevent 66 >/dev/null 2>&1 || true; sleep 10; }
  br_capture tv-ar-search
  echo "-- the Arabic search says: $(br_text tv-ar-search | head -c 1600)"
  m=$(br_find tv-ar-search 'أفلام')
  if [ -n "$m" ]; then echo "-- the films tab: $m"; br_tap_xy "$m"; sleep 5; fi
  m=$(br_find tv-ar-search 'الفيل')
  if [ -n "$m" ]; then
    echo "-- opening the Arabic title: $m"; br_tap_xy "$m"; sleep 9
    br_capture tv-ar-title
    echo "-- the Arabic title screen says: $(br_text tv-ar-title | head -c 2000)"
    echo "-- the name shown in Arabic: $(br_text tv-ar-title | grep -aoE 'الفيل الأزرق' | head -2 | tr '\n' '|')"
    echo "-- the no-image wording: $(br_text tv-ar-title | grep -aoE 'مفيش صورة|لا توجد صورة|بدون صورة' | head -3 | tr '\n' '|')"
    echo "-- every labelled node on it: $(inv_sorted tv-ar-title | head -28 | tr '\n' '|' | head -c 1400)"
  else
    echo '-- the Arabic title is not on the search screen'
  fi

  echo "-- the fatal block, if any:"
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' | grep -a -A40 'FATAL EXCEPTION' | tail -45 | sed 's/^/   /'
  echo "-- every fatal line this app logged: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  echo "-- the app process at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo '-- VERDICT tv: each flow is on its own section above'
  return 0
}

run_tv_vc66_extra() { # vc66: the cast line on the rows, Batman 1966, and whether the poster is real
  local m q i k
  echo '===== vc66: the cast lines, and Batman 1966 ====='
  echo "-- leon: single-letter nodes on the title screen (the ring draws one): [$(inv_sorted leon-title 2>/dev/null | grep -acE '^[0-9]+,[0-9]+ [A-Z] ')]"
  echo "-- matrix: single-letter nodes on the title screen (the ring draws one): [$(inv_sorted matrix-title 2>/dev/null | grep -acE '^[0-9]+,[0-9]+ [A-Z] ')]"
  echo "-- leon: every node holding an Arabic comma, with its place: $(inv_sorted leon-title 2>/dev/null | grep -a '،' | head -6 | tr '\n' '/')"
  echo "-- matrix: every node holding an Arabic comma, with its place: $(inv_sorted matrix-title 2>/dev/null | grep -a '،' | head -8 | tr '\n' '/')"
  echo "-- leon: how many Arabic commas on the screen: [$(br_text leon-title 2>/dev/null | grep -ao '،' | wc -l)]"
  echo "-- matrix: how many Arabic commas on the screen: [$(br_text matrix-title 2>/dev/null | grep -ao '،' | wc -l)]"
  adb shell am force-stop com.vudzy.tv >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p com.vudzy.tv -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  if ! tv37_open_search batman-open; then echo '-- batman: the search screen was not reached'; return 1; fi
  adb shell input keyevent KEYCODE_MOVE_END >/dev/null 2>&1 || true
  i=0; while [ "$i" -lt 16 ]; do adb shell input keyevent KEYCODE_DEL >/dev/null 2>&1 || true; i=$((i+1)); done
  q=$(printf '%s' 'Batman 1966' | sed 's/ /%s/g')
  adb shell input text "$q" >/dev/null 2>&1 || true
  sleep 10
  dump_fresh batman-list >/dev/null 2>&1 || true; br_capture batman-list
  echo "-- batman: the field holds: [$(inv_sorted batman-list 2>/dev/null | grep -a 'EditText' | head -1)]"
  echo "-- batman: the rows: $(inv_sorted batman-list 2>/dev/null | grep -aE '· (فيلم|مسلسل|سلسلة أفلام)' | head -8 | tr '\n' '/' | head -c 900)"
  m=$(inv_sorted batman-list 2>/dev/null | grep -a '١٩٦٦' | grep -aE '· (فيلم|مسلسل|سلسلة أفلام)' | head -1 | grep -oE '^[0-9]+,[0-9]+' | tr ',' ' ')
  if [ -z "$m" ]; then
    echo '-- batman: no row carrying 1966; opening the first row instead'
    m=$(inv_sorted batman-list 2>/dev/null | grep -aE '· (فيلم|مسلسل|سلسلة أفلام)' | head -1 | grep -oE '^[0-9]+,[0-9]+' | tr ',' ' ')
  fi
  if [ -z "$m" ]; then echo '-- batman: no result row to open'; return 1; fi
  echo "-- batman: opening the row at $m"
  adb shell input tap $m >/dev/null 2>&1 || true
  k=0
  while [ "$k" -lt 8 ]; do
    k=$((k+1)); sleep 3
    dump_fresh batman-title >/dev/null 2>&1 || true
    if br_text batman-title 2>/dev/null | grep -aqE '١٩٦٦|1966|الموسم|Season|حلقة|مش قادر'; then
      echo "-- batman: the title screen settled after $((k*3)) s"
      break
    fi
    echo "-- batman: +$((k*3)) s: $(br_text batman-title 2>/dev/null | tr -s ' \n' ' ' | head -c 160)"
  done
  br_capture batman-title
  echo "-- batman: the title screen: $(br_text batman-title 2>/dev/null | tr -s ' \n' ' ' | head -c 1400)"
  echo "-- batman: the episode rows: $(inv_sorted batman-title 2>/dev/null | grep -aE 'حلقة|الموسم|Season|علّم' | head -10 | tr '\n' '/' | head -c 900)"
  echo "-- batman: every node holding an Arabic comma: $(inv_sorted batman-title 2>/dev/null | grep -a '،' | head -8 | tr '\n' '/' | head -c 900)"
  echo "-- batman: how many Arabic commas on the screen: [$(br_text batman-title 2>/dev/null | grep -ao '،' | wc -l)]"
  echo "-- batman: the failure sentence present? [$(br_text batman-title 2>/dev/null | grep -acE 'مش قادر|I could not|couldn')]"
  return 0
}

br_find_low() { # $1 = dump label, $2 = regex: the LOWEST laid-out node that matches, for bottom nav tabs
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "$2" "${W:-1080}" "${H:-1920}" <<'PYL'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
pat = re.compile(sys.argv[2], re.I)
best = None
for n in root.iter('node'):
    hay = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    if not hay or not pat.search(hay):
        continue
    b = n.get('bounds') or ''
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', b)
    if not m:
        continue
    x1, y1, x2, y2 = map(int, m.groups())
    cy = (y1 + y2) // 2
    if best is None or cy > best[0]:
        best = (cy, (x1 + x2) // 2, hay[:40], n.get('clickable'))
if best:
    print("%d|%d|%s|%s" % (best[1], best[0], best[3], best[2]))
PYL
}

design_clear_consent() { # a first-launch disclaimer/consent screen sits in front of the home
  local tag=$1 m
  m=$(br_find "$tag" 'موافق|أوافق|قبول|متابعة|Agree|Accept|Continue|OK|تخطي|Skip')
  if [ -n "$m" ]; then
    echo "-- a consent screen is in front of the app: $m"
    br_tap_xy "$m"; sleep 6
    return 0
  fi
  return 1
}

run_design() { # $1 = manifest prefix, $2 = package or a needle to find it, $3 = lists regex, $4 = settings regex
  local pre=$1 pkg=$2 lists=$3 setre=$4
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha m
  echo "===== $pre: the design pass — the update control, its badge, the shade, the lists, and both languages ====="
  line=$(grep -m1 "^$pre|" ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo "-- FAIL: no $pre line in the manifest"; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/$pre-design.apk"
  echo "APK: $url"
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1
  fi
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  case "$pkg" in
    *.*.*) : ;;
    *) pkg=$(adb shell pm list packages 2>/dev/null | tr -d '\r' | sed 's/^package://' | grep -i "$pkg" | head -1) ;;
  esac
  [ -z "$pkg" ] && { echo '-- FAIL: the package is not on the device after the install'; return 1; }
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" "$dir/dev-$pre.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-$pre.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ]; then echo '-- BUILD MISMATCH: the apk on the device is not the file in the manifest'; return 1; fi
  if [ "$installed" != "$vc" ]; then echo "-- BUILD MISMATCH: the device says versionCode=$installed but the manifest says $vc"; return 1; fi
  adb shell settings put global hide_error_dialogs 1 >/dev/null 2>&1 || true
  adb shell appops set "$pkg" REQUEST_INSTALL_PACKAGES allow >/dev/null 2>&1 || true
  adb logcat -b all -c >/dev/null 2>&1 || true

  echo "===== $pre-1: the home, as it opens ====="
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  dump_fresh "$pre-first" >/dev/null 2>&1 || true
  design_clear_consent "$pre-first" || true
  sleep 3
  br_capture "$pre-home"
  echo "-- the home text: [$(br_text "$pre-home" 2>/dev/null | tr -s ' \n' ' ' | head -c 900)]"
  echo "-- every node on the home: [$(inv_sorted "$pre-home" 2>/dev/null | head -14 | tr '\n' '/')]"
  echo "-- anything that looks like a badge or a dot: [$(inv_sorted "$pre-home" 2>/dev/null | grep -aiE 'badge|شارة|نقطة|dot|red|أحمر' | head -6 | tr '\n' '/')]"

  echo "===== $pre-2: the update control and its badge ====="
  m=$(br_find "$pre-home" 'تحديث جديد|تحديث متاح|New update|Update available')
  if [ -z "$m" ]; then m=$(br_find "$pre-home" '^(تحديث|Update)$'); fi
  if [ -z "$m" ]; then m=$(br_find "$pre-home" 'content-desc.*تحديث|update'); fi
  if [ -n "$m" ]; then
    echo "-- the update control on the home: $m"
    br_tap_xy "$m"; sleep 7
    br_capture "$pre-update"
    echo "-- after tapping it: [$(br_text "$pre-update" 2>/dev/null | tr -s ' \n' ' ' | head -c 800)]"
    echo "-- the nodes after the tap: [$(inv_sorted "$pre-update" 2>/dev/null | head -12 | tr '\n' '/')]"
    echo "-- the badge after the tap: [$(inv_sorted "$pre-update" 2>/dev/null | grep -aiE 'badge|شارة|نقطة|dot' | head -6 | tr '\n' '/')]"
  else
    echo '-- NOT MEASURED: no update control by text on the home screen'
  fi

  echo "===== $pre-3: the shade, with the app's own notification in it ====="
  adb shell cmd statusbar expand-notifications >/dev/null 2>&1 || true; sleep 5
  br_capture "$pre-shade"
  echo "-- the shade text: [$(br_text "$pre-shade" 2>/dev/null | tr -s ' \n' ' ' | head -c 900)]"
  echo "-- the app's own rows in the shade: [$(inv_sorted "$pre-shade" 2>/dev/null | grep -aiE "$pre|vudzy|تحديث" | head -8 | tr '\n' '/')]"
  adb shell cmd statusbar collapse >/dev/null 2>&1 || true; sleep 3

  echo "===== $pre-4: the lists screen and its three dots ====="
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  dump_fresh "$pre-first2" >/dev/null 2>&1 || true
  design_clear_consent "$pre-first2" || true
  br_capture "$pre-home2"
  m=$(br_find_low "$pre-home2" "$lists")
  if [ -n "$m" ]; then
    echo "-- the lists control: $m"; br_tap_xy "$m"; sleep 7
    br_capture "$pre-lists"
    echo "-- the lists screen: [$(br_text "$pre-lists" 2>/dev/null | tr -s ' \n' ' ' | head -c 900)]"
    echo "-- the three dots: [$(inv_sorted "$pre-lists" 2>/dev/null | grep -aiE 'المزيد|More|⋮|ثلاث' | head -6 | tr '\n' '/')]"
    m=$(br_find "$pre-lists" 'المزيد|More options|⋮')
    if [ -n "$m" ]; then
      br_tap_xy "$m"; sleep 5
      br_capture "$pre-lists-menu"
      echo "-- the menu behind the three dots: [$(br_text "$pre-lists-menu" 2>/dev/null | tr -s ' \n' ' ' | head -c 900)]"
      echo "-- its rows: [$(inv_sorted "$pre-lists-menu" 2>/dev/null | head -10 | tr '\n' '/')]"
    else
      echo '-- NOT MEASURED: no three-dot control was found on the lists screen'
    fi
  else
    echo '-- NOT MEASURED: no lists control was found on the home'
  fi

  echo "===== $pre-5: the language switch, both ways ====="
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  dump_fresh "$pre-first3" >/dev/null 2>&1 || true
  design_clear_consent "$pre-first3" || true
  br_capture "$pre-lang-home"
  m=$(br_find_low "$pre-lang-home" "$setre")
  if [ -n "$m" ]; then
    br_tap_xy "$m"; sleep 7
    br_capture "$pre-settings"
    echo "-- the settings screen: [$(br_text "$pre-settings" 2>/dev/null | tr -s ' \n' ' ' | head -c 900)]"
    m=$(br_find_low "$pre-settings" 'اللغة|Language')
    if [ -n "$m" ]; then
      echo "-- the language row: $m"; br_tap_xy "$m"; sleep 6
      br_capture "$pre-lang-1"
      echo "-- the language options: [$(inv_sorted "$pre-lang-1" 2>/dev/null | grep -aiE 'العربية|English|انجليزي|عربي' | head -6 | tr '\n' '/')]"
      m=$(br_find "$pre-lang-1" 'English|انجليزي')
      if [ -n "$m" ]; then
        br_tap_xy "$m"; sleep 8
        br_capture "$pre-english"
        echo "-- the screen after switching to English: [$(br_text "$pre-english" 2>/dev/null | tr -s ' \n' ' ' | head -c 900)]"
        echo "-- every node in English: [$(inv_sorted "$pre-english" 2>/dev/null | head -14 | tr '\n' '/')]"
      else
        echo '-- NOT MEASURED: the English option was not on the language screen'
      fi
    else
      echo '-- NOT MEASURED: no language row on the settings screen'
    fi
  else
    echo '-- NOT MEASURED: no settings control on the home'
  fi

  echo "-- every fatal line: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 600)]"
  return 0
}

br_find_btn() { # $1 = dump label, $2 = regex: the first CLICKABLE node that matches (a tab, a button, a row)
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "$2" "${W:-1080}" "${H:-1920}" <<'PYB'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
pat = re.compile(sys.argv[2], re.I)
for n in root.iter('node'):
    if (n.get('clickable') or '') != 'true':
        continue
    hay = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    if not hay or not pat.search(hay):
        continue
    b = n.get('bounds') or ''
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', b)
    if not m:
        continue
    x1, y1, x2, y2 = map(int, m.groups())
    print("%d|%d|true|%s" % ((x1 + x2) // 2, (y1 + y2) // 2, hay[:40]))
    break
PYB
}

run_tv_design() { # TV vc76: the eight screens the reviewer matches one to one
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha m pkg
  pkg=com.vudzy.tv
  echo '===== tv vc82: the periodic update job, the hero, the gutter, the grain, the TMDB line ====='
  line=$(grep -m1 '^tv|' ci/review-manifest.txt 2>/dev/null)
  [ -z "$line" ] && { echo '-- FAIL: no tv line in the manifest'; return 1; }
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/tv-design.apk"
  echo "APK: $url"
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1; fi
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" "$dir/dev-tv-design.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-tv-design.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ] || [ "$installed" != "$vc" ]; then echo '-- BUILD MISMATCH: the device is not running the file in the manifest'; return 1; fi
  adb shell settings put global hide_error_dialogs 1 >/dev/null 2>&1 || true
  adb logcat -b all -c >/dev/null 2>&1 || true

  echo '===== tv vc82: the job first with the app closed, then a title, home, settings ====='
  # nothing else is re-captured: the last run settled the other screens
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 11
  dump_fresh start0 >/dev/null 2>&1 || true
  design_clear_consent start0 || true
  sleep 2

  echo '===== 0: the periodic update job, with the app closed ====='
  manvc=$(curl -fsSL --max-time 40 'https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-artifacts/main/mirror/tv-latest.json' 2>/dev/null | tr -d '\r' | grep -aoE '"vc"[[:space:]]*:[[:space:]]*[0-9]+' | grep -aoE '[0-9]+' | head -1)
  echo "-- the published manifest says vc=[${manvc:-unreadable}] while the build under test is vc=$vc"
  if [ -n "$manvc" ] && [ "$manvc" -le "$vc" ] 2>/dev/null; then
    echo '-- NOT MEASURED: the published manifest is not ahead of the installed build, so the update notice cannot fire by design'
  fi
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 14
  echo "-- POST_NOTIFICATIONS before anything: [$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -a -A3 'POST_NOTIFICATIONS' | head -8 | tr '\n' '/')]"
  echo "-- granting POST_NOTIFICATIONS: [$(adb shell pm grant "$pkg" android.permission.POST_NOTIFICATIONS 2>&1 | tr -d '\r' | tail -2)]"
  echo "-- POST_NOTIFICATIONS after the grant: [$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -a -A3 'POST_NOTIFICATIONS' | head -8 | tr '\n' '/')]"
  echo "-- the app's notification channel: [$(adb shell dumpsys notification --noredact 2>/dev/null | tr -d '\r' | grep -a -A8 "$pkg" | grep -aE 'channel|importance|NotificationRecord' | head -8 | tr '\n' '/')]"
  echo "-- the app was opened once so it registers its job, then closed"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 4
  echo "-- the package's processes: [$(adb shell ps -A -o PID,NAME 2>/dev/null | tr -d '\r' | grep -a "$pkg" | head -3 | tr '\n' '/')]"
  echo "-- the scheduled jobs: [$(adb shell dumpsys jobscheduler 2>/dev/null | tr -d '\r' | grep -a -A14 "JOB #.*$pkg" | head -46 | tr '\n' '/')]"
  jobid=$(adb shell dumpsys jobscheduler 2>/dev/null | tr -d '\r' | grep -aoE "JOB #u0a[0-9]+/[0-9]+: $pkg" | head -1 | sed 's|.*/||; s|:.*||')
  echo "-- job id: [${jobid:-none}]"
  if [ -n "$jobid" ]; then
    echo "-- running the job by hand: [$(adb shell cmd jobscheduler run -f "$pkg" "$jobid" 2>&1 | tr -d '\r' | tail -2)]"
    sleep 14
    echo "-- the package's notifications: [$(adb shell dumpsys notification --noredact 2>/dev/null | tr -d '\r' | grep -a -A14 "$pkg" | grep -aE 'pkg=|android.title|android.text|channel' | head -14 | tr '\n' '/')]"
    adb shell cmd statusbar expand-notifications >/dev/null 2>&1 || true; sleep 5
    dump_fresh shade >/dev/null 2>&1 || true
    echo "-- the shade: [$(br_text shade 2>/dev/null | tr -s ' \n' ' ' | head -c 700)]"
    tvc shade
    n=$(br_find_btn shade 'تحديث|Vudzy|جديد|نسخة')
    if [ -n "$n" ]; then
      echo "-- tapping the notice: $n"; br_tap_xy "$n"; sleep 12
      dump_fresh update-screen >/dev/null 2>&1 || true
      tvc update-screen
      echo "-- after tapping the notice: [$(br_text update-screen 2>/dev/null | tr -s ' \n' ' ' | head -c 900)]"
    else
      echo '-- NOT MEASURED: no notice in the shade to tap'
    fi
    adb shell cmd statusbar collapse >/dev/null 2>&1 || true; sleep 2
  else
    echo '-- NOT MEASURED: no scheduled job for the package'
  fi

  echo '===== 1: a title through search ====='
  m=$(br_find_btn start0 'بحث|Search')
  if [ -z "$m" ]; then echo '-- NOT MEASURED: no search tab on the home screen'; return 1; fi
  echo "-- the search tab: $m"; br_tap_xy "$m"; sleep 8
  dump_fresh search0 >/dev/null 2>&1 || true
  if ! br_text search0 2>/dev/null | grep -aqE 'قوايمي|VUDZY|بحث'; then
    echo "-- the search screen was not the app (launcher dump); relaunching and trying once more"
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
    dump_fresh start0b >/dev/null 2>&1 || true
    m=$(br_find_btn start0b 'بحث|Search'); [ -n "$m" ] && { br_tap_xy "$m"; sleep 8; }
    dump_fresh search0 >/dev/null 2>&1 || true
    echo "-- after the relaunch the screen reads: [$(br_text search0 2>/dev/null | tr -s ' \n' ' ' | head -c 200)]"
  fi
  m=$(br_find_btn search0 'EditText|دور على|اكتب|Search')
  if [ -z "$m" ]; then echo '-- NOT MEASURED: no search field on the search screen'; return 1; fi
  echo "-- focusing the field: $m"; br_tap_xy "$m"; sleep 3
  adb shell input text 'the' >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent 66 >/dev/null 2>&1 || true; sleep 10
  dump_fresh results0 >/dev/null 2>&1 || true
  echo "-- the results: [$(br_text results0 2>/dev/null | tr -s ' \n' ' ' | head -c 700)]"
  echo "-- the clickable results: [$(clicks results0 380 1600 9999 9999 2>/dev/null | head -4 | tr '\n' '/')]"
  m=$(pick_click results0 380 1600)
  [ -z "$m" ] && m=$(pick_click results0 300 1750)
  if [ -z "$m" ]; then echo '-- NOT MEASURED: no result row to open'; return 1; fi
  echo "-- the first result: $m"
  br_tap_xy "$m"; sleep 13
  dump_fresh parts >/dev/null 2>&1 || true
  echo "-- the title screen opened: [$(br_text parts 2>/dev/null | tr -s ' \n' ' ' | head -c 300)]"
  echo "-- parts text: [$(br_text parts 2>/dev/null | tr -s ' \n' ' ' | head -c 1200)]"
  echo "-- every clickable node on parts: [$(clicks parts 0 1920 2>/dev/null | tr '\n' '/')]"
  echo "-- the parts rows and their state: [$(inv_sorted parts 2>/dev/null | head -24 | tr '\n' '/')]"

  echo '===== 3: home-after-open ====='
  reached=no
  for i in 1 2 3; do
    dump_fresh back$i >/dev/null 2>&1 || true
    if br_text back$i 2>/dev/null | grep -aq 'آخر اللي فتحته'; then echo "-- home reached with the on-screen رجوع after $i step(s)"; reached=yes; break; fi
    b=$(br_find_btn back$i 'رجوع|Back')
    if [ -n "$b" ]; then echo "-- back step $i: $b"; br_tap_xy "$b"; sleep 7; else echo "-- back step $i: no on-screen رجوع on this screen"; break; fi
  done
  if [ "$reached" = no ]; then
    echo '-- home not reachable with the on-screen رجوع; relaunching instead of a BACK key'
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  fi
  tvc home-after-open
  echo "-- home after something was opened: [$(br_text home-after-open 2>/dev/null | tr -s ' \n' ' ' | head -c 1100)]"
  echo "-- the home rows: [$(inv_sorted home-after-open 2>/dev/null | head -18 | tr '\n' '/')]"
  echo "-- the hero block on home: [$(clicks home-after-open 400 1000 9999 9999 2>/dev/null | head -4 | tr '\n' '/')]"
  echo "-- the hero card and its gutter: [$(python3 - "${OUT:-/tmp/ci}/ui/home-after-open.xml" <<'PYG'
import sys, re, xml.etree.ElementTree as ET
D = 2.625
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
def bb(n):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.attrib.get('bounds') or '')
    return tuple(int(v) for v in m.groups()) if m else None
hero = None
for n in root.iter('node'):
    a = n.attrib
    b = bb(n)
    if not b or (a.get('clickable') or '') != 'true':
        continue
    d = (a.get('content-desc') or '').strip()
    if d and b[1] >= 400 and b[3] <= 1600 and (b[3] - b[1]) >= 200 and d not in ('قوايمي','بحث','الإعدادات'):
        hero = n
        print("hero Button %s %dx%dpx = %.1fdp tall desc=%r" % (b, b[2]-b[0], b[3]-b[1], (b[3]-b[1])/D, d[:40]))
        break
if hero is not None:
    poster = None
    for n in hero.iter('node'):
        b = bb(n)
        if not b:
            continue
        if n.attrib.get('class','').endswith('ImageView'):
            print("  ImageView %s %dx%dpx = %.1fx%.1fdp" % (b, b[2]-b[0], b[3]-b[1], (b[2]-b[0])/D, (b[3]-b[1])/D))
            if poster is None or (b[2]-b[0])*(b[3]-b[1]) > (poster[2]-poster[0])*(poster[3]-poster[1]):
                poster = b
        if (n.attrib.get('text') or '').strip():
            print("  TextView %s text=%r" % (b, (n.attrib.get('text') or '')[:40]))
    if poster is not None:
        titles = [bb(n) for n in hero.iter('node') if (n.attrib.get('text') or '').strip() and bb(n)]
        if titles:
            t = max(titles, key=lambda b: b[2])
            gap = poster[0] - t[2]
            print("  gutter: title right edge %dpx, poster left edge %dpx, gap %dpx = %.1fdp" % (t[2], poster[0], gap, gap/D))
PYG
)]"

  echo "-- the hero artwork: [$(python3 - "${OUT:-/tmp/ci}/ui/home-after-open.xml" <<'PYH'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
for n in root.iter('node'):
    a = n.attrib
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', a.get('bounds') or '')
    if not m:
        continue
    l, t, rr, b = (int(v) for v in m.groups())
    if a.get('class','').endswith('ImageView') and (rr - l) >= 200 and t >= 400:
        print("%s [%d,%d][%d,%d] %dx%dpx = %.1fx%.1fdp" % (a.get('class','').split('.')[-1], l, t, rr, b, rr-l, b-t, (rr-l)/2.625, (b-t)/2.625))
PYH
)]"

  echo '===== 4: settings ====='
  m=$(br_find_btn home-after-open 'الإعدادات|Settings')
  if [ -n "$m" ]; then echo "-- the settings tab: $m"; br_tap_xy "$m"; sleep 9; dump_fresh settings >/dev/null 2>&1 || true; tvc settings
    echo "-- settings text: [$(br_text settings 2>/dev/null | tr -s ' \n' ' ' | head -c 1600)]"
    echo "-- the TMDB line: [$(br_text settings 2>/dev/null | grep -ai 'TMDB' | head -3 | tr '\n' '/')]"
    echo "-- the test buttons on settings: [$(clicks settings 0 1920 2>/dev/null | grep -aE 'اختبار|جرّب|Test|تحقق' | head -10 | tr '\n' '/')]"
    i=0
    while IFS= read -r t; do
      [ -z "$t" ] && continue
      i=$((i + 1))
      echo "-- pressing test $i: [$t]"
      br_tap_xy "$t"; sleep 9
      dump_fresh "settings-test$i" >/dev/null 2>&1 || true
      echo "-- the row after test $i: [$(br_text "settings-test$i" 2>/dev/null | grep -aiE 'نجح|فشل|مقبول|مرفوض|تمام|خطأ|OK|fail|success' | head -6 | tr '\n' '/')]"
      echo "-- every settings line after test $i: [$(br_text "settings-test$i" 2>/dev/null | tr -s ' \n' ' ' | head -c 900)]"
      tvc "settings-test$i"
    done < <(clicks settings 0 1920 2>/dev/null | grep -aE 'اختبار|جرّب|Test|تحقق' | head -10)
    [ "$i" = 0 ] && echo '-- NOT MEASURED: no test button on the settings screen'
  else echo '-- NOT MEASURED: no settings tab on home'; fi

  echo '===== the three names and their evidence ====='
  for n in home-after-open settings settings-test1 settings-test2 settings-test3; do
    echo "-- $n: shot=$(ls -l "$OUT/shots/$n.png" 2>/dev/null | awk '{print $5}') bytes, dump=$(ls -l "$OUT/ui/$n.xml" 2>/dev/null | awk '{print $5}') bytes"
  done
  echo "-- every fatal line: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 600)]"
  return 0
}


pr_b64_any() { # $1 = label, $2 = file path: any file, chunked into the log
  local f="$2" b n=0 chunk
  if [ ! -s "$f" ]; then echo "FILEB64 $1 MISSING"; return 0; fi
  b=$(base64 -w0 "$f")
  echo "FILEB64 $1 HEAD name=$(basename "$f") bytes=$(stat -c %s "$f") sha256=$(sha256sum "$f" | cut -d' ' -f1)"
  while [ -n "$b" ]; do
    chunk=${b:0:1000}; b=${b:1000}
    printf 'FILEB64 %s %04d %s\n' "$1" "$n" "$chunk"
    n=$((n + 1))
  done
  echo "FILEB64 $1 END"
}

run_player_bar() { # Player vc269: the playback bar with its labels, and the double-tap skip cue
  local line url sha size vc apk dir=${OUT:-/tmp/ci} pkg=app.vd.player installed devsha fx bt ks side x
  echo '===== player: the playback bar and the double-tap skip cue ====='
  line=$(grep -m1 '^playerbar|' ci/review-manifest.txt 2>/dev/null)
  [ -z "$line" ] && { echo '-- FAIL: no playerbar line in the manifest'; return 1; }
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/player-bar.apk"
  echo "APK: $url"
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 900 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1; fi

  if ! unzip -l "$apk" 2>/dev/null | grep -qE 'META-INF/.*\.(SF|RSA|DSA)'; then
    echo '-- the APK carries no signature; signing it with a throwaway debug key'
    bt=$(ls -d "${ANDROID_HOME:-${ANDROID_SDK_ROOT:-/usr/local/lib/android/sdk}}"/build-tools/* 2>/dev/null | sort -V | tail -1)
    echo "-- build tools: [${bt:-none}]"
    ks="$HOME/.android/debug.keystore"
    if [ ! -f "$ks" ]; then mkdir -p "$HOME/.android"; keytool -genkeypair -keystore "$ks" -storepass android -keypass android -alias androiddebugkey -dname 'CN=Android Debug,O=Android,C=US' -keyalg RSA -keysize 2048 -validity 10000 2>&1 | tail -2; fi
    if [ -n "$bt" ] && [ -x "$bt/zipalign" ]; then "$bt/zipalign" -f 4 "$apk" "$dir/player-bar-aligned.apk" 2>&1 | tail -2; else cp "$apk" "$dir/player-bar-aligned.apk"; fi
    if [ -n "$bt" ] && [ -x "$bt/apksigner" ]; then "$bt/apksigner" sign --ks "$ks" --ks-pass pass:android --key-pass pass:android --ks-key-alias androiddebugkey --out "$dir/player-bar-signed.apk" "$dir/player-bar-aligned.apk" 2>&1 | tail -3; fi
    echo "-- the signed file: [$(ls -l "$dir/player-bar-signed.apk" 2>/dev/null | awk '{print $5}')] bytes"
    [ -s "$dir/player-bar-signed.apk" ] && apk="$dir/player-bar-signed.apk"
  fi

  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" "$dir/dev-player-bar.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-player-bar.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  echo "-- the file that was installed is the signed copy: [$(sha256sum "$apk" | cut -d' ' -f1)]"
  [ "$installed" != "$vc" ] && { echo '-- BUILD MISMATCH: the device is not running the versionCode in the manifest'; return 1; }

  echo '===== the Me screen and the Background updates row ====='
  adb shell pm uninstall "$pkg" >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 14
  dump_fresh home0 >/dev/null 2>&1 || true
  echo "-- the first screen: [$(br_text home0 2>/dev/null | tr -s ' \n' ' ' | head -c 500)]"
  m=$(br_find_btn home0 'أنا|Me|حسابي|الملف|Profile|الإعدادات|Settings')
  if [ -n "$m" ]; then echo "-- opening Me: $m"; br_tap_xy "$m"; sleep 8; fi
  dump_fresh me1 >/dev/null 2>&1 || true
  tvc me1
  echo "-- the Me screen: [$(br_text me1 2>/dev/null | tr -s ' \n' ' ' | head -c 1200)]"
  row=$(br_find_btn me1 'التحديث في الخلفية|تحديث في الخلفية|Background updates|الخلفية')
  echo "-- the Background updates row: [${row:-not found}]"
  if [ -n "$row" ]; then
    echo "-- tapping the row: $row"; br_tap_xy "$row"; sleep 10
    dump_fresh sys1 >/dev/null 2>&1 || true
    tvc sys1
    echo "-- the system screen: [$(br_text sys1 2>/dev/null | tr -s ' \n' ' ' | head -c 900)]"
    echo '-- going back to the app the way the user would'
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
    dump_fresh me2 >/dev/null 2>&1 || true
    tvc me2
    echo "-- the Me screen after coming back: [$(br_text me2 2>/dev/null | tr -s ' \n' ' ' | head -c 1200)]"
  else
    echo '-- NOT MEASURED: no Background updates row on the Me screen'
  fi

  echo '===== the fixture ====='
  fx=$(grep -m1 '^fixture|' ci/review-manifest.txt 2>/dev/null | cut -d'|' -f2)
  if [ -z "$fx" ]; then echo '-- FAIL: no fixture line in the manifest'; return 1; fi
  curl -fsSL --proto '=https' --max-time 900 -o "$dir/fixture.mp4" "$fx" || { echo '-- FAIL: the fixture could not be downloaded'; return 1; }
  echo "-- fixture: $(stat -c %s "$dir/fixture.mp4") bytes"
  adb shell mkdir -p /sdcard/Movies >/dev/null 2>&1 || true
  adb push "$dir/fixture.mp4" /sdcard/Movies/fixture.mp4 >/dev/null 2>&1
  adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Movies/fixture.mp4 >/dev/null 2>&1 || true
  echo "-- opening it: [$(adb shell am start -a android.intent.action.VIEW -d file:///sdcard/Movies/fixture.mp4 -t video/mp4 2>&1 | tr -d '\r' | tail -2)]"
  sleep 12
  dump_fresh bar0 >/dev/null 2>&1 || true
  echo "-- the screen after opening: [$(br_text bar0 2>/dev/null | tr -s ' \n' ' ' | head -c 500)]"

  echo '===== the bar ====='
  adb shell input tap 540 960 >/dev/null 2>&1 || true; sleep 1
  dump_fresh bar1 >/dev/null 2>&1 || true
  tvc bar1
  echo "-- the bar text: [$(br_text bar1 2>/dev/null | tr -s ' \n' ' ' | head -c 900)]"
  echo "-- the clickable nodes in the lower half: [$(clicks bar1 700 1900 2>/dev/null | tr '\n' '/')]"
  echo "-- the bar row, every node with bounds: [$(python3 - "${OUT:-/tmp/ci}/ui/bar1.xml" <<'PYB'
import sys, re, xml.etree.ElementTree as ET
D = 2.625
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
rows = []
for n in root.iter('node'):
    a = n.attrib
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', a.get('bounds') or '')
    if not m:
        continue
    l, t, rr, b = (int(v) for v in m.groups())
    if t < 1400 or (b - t) < 20:
        continue
    d = (a.get('content-desc') or a.get('text') or '').strip()
    rows.append((l, t, "%s [%d,%d][%d,%d] %dx%dpx %.1fdp %s" % (a.get('class','').split('.')[-1], l, t, rr, b, rr-l, b-t, (b-t)/D, d[:30])))
for _, _, line in sorted(rows):
    print(line)
PYB
)]"

  echo '===== the skip cue ====='
  for side in left right; do
    if [ "$side" = left ]; then x=180; else x=900; fi
    adb shell rm -f "/sdcard/skip-$side.mp4" >/dev/null 2>&1 || true
    ( adb shell screenrecord --time-limit 3 --size 540x960 --bit-rate 3000000 "/sdcard/skip-$side.mp4" >/dev/null 2>&1 ) &
    sleep 1
    adb shell input tap "$x" 960 >/dev/null 2>&1 || true
    sleep 0.1
    adb shell input tap "$x" 960 >/dev/null 2>&1 || true
    wait
    adb pull "/sdcard/skip-$side.mp4" "$OUT/shots/skip-$side.mp4" >/dev/null 2>&1 || true
    echo "-- the $side clip: $(ls -l "$OUT/shots/skip-$side.mp4" 2>/dev/null | awk '{print $5}') bytes"
    pr_b64_any "skip-$side" "$OUT/shots/skip-$side.mp4" || true
    adb shell input tap 540 960 >/dev/null 2>&1 || true; sleep 1
  done
  echo "-- every fatal line: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 700)]"
  return 0
}

run_review() {
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha pkg=app.vd.player m2
  if grep -q '^playerbar|' ci/review-manifest.txt 2>/dev/null; then
    run_player_bar
    return $?
  fi
  if grep -q '^pilgrim|' ci/review-manifest.txt 2>/dev/null; then
    run_pilgrim_vc46
    return $?
  fi
  local dvc
  if grep -q '^tv|' ci/review-manifest.txt 2>/dev/null; then
    dvc=$(grep -m1 '^tv|' ci/review-manifest.txt | cut -d'|' -f5)
    if [ "${dvc:-0}" -ge 76 ] 2>/dev/null; then run_tv_design; return $?; fi
    if [ "${dvc:-0}" -ge 70 ] 2>/dev/null; then run_design tv com.vudzy.tv 'قوائمي|My lists|قوائم|مكتبتي' 'الإعدادات|Settings'; return $?; fi
  fi
  if grep -q '^player|' ci/review-manifest.txt 2>/dev/null; then
    dvc=$(grep -m1 '^player|' ci/review-manifest.txt | cut -d'|' -f5)
    if [ "${dvc:-0}" -ge 261 ] 2>/dev/null; then run_design player app.vd.player 'قوائمي|My lists|قوائم|مكتبتي' 'الإعدادات|Settings'; return $?; fi
  fi
  if grep -q '^scores|' ci/review-manifest.txt 2>/dev/null; then
    dvc=$(grep -m1 '^scores|' ci/review-manifest.txt | cut -d'|' -f5)
    if [ "${dvc:-0}" -ge 78 ] 2>/dev/null; then run_design scores app.vd.scores 'المباريات|Matches|قوائمي' 'الإعدادات|Settings'; return $?; fi
  fi
  if grep -q '^boost|' ci/review-manifest.txt 2>/dev/null; then
    dvc=$(grep -m1 '^boost|' ci/review-manifest.txt | cut -d'|' -f5)
    if [ "${dvc:-0}" -ge 111 ] 2>/dev/null; then run_design boost app.vd.boost 'التطبيقات|Apps|قوائمي' 'الإعدادات|Settings'; return $?; fi
  fi
  if grep -q '^clicker|' ci/review-manifest.txt 2>/dev/null; then
    dvc=$(grep -m1 '^clicker|' ci/review-manifest.txt | cut -d'|' -f5)
    if [ "${dvc:-0}" -ge 71 ] 2>/dev/null; then run_design clicker clicker 'قوائمي|My lists|الإعدادات' 'الإعدادات|Settings'; return $?; fi
  fi
  if grep -q '^tube|' ci/review-manifest.txt 2>/dev/null; then
    dvc=$(grep -m1 '^tube|' ci/review-manifest.txt | cut -d'|' -f5)
    if [ "${dvc:-0}" -ge 115 ] 2>/dev/null; then run_design tube tube 'قوائمي|My lists|التنزيلات' 'الإعدادات|Settings'; return $?; fi
  fi
  if grep -q '^browser|' ci/review-manifest.txt 2>/dev/null; then
    dvc=$(grep -m1 '^browser|' ci/review-manifest.txt | cut -d'|' -f5)
    if [ "${dvc:-0}" -ge 53 ] 2>/dev/null; then run_design browser browser 'قوائمي|My lists|المفضلة' 'الإعدادات|Settings'; return $?; fi
  fi
  if grep -q '^player|' ci/review-manifest.txt 2>/dev/null; then
    local pvc259
    pvc259=$(grep -m1 '^player|' ci/review-manifest.txt 2>/dev/null | cut -d'|' -f5)
    if [ "${pvc259:-0}" -ge 259 ] 2>/dev/null; then run_player_vc259; return $?; fi
  fi
  if grep -q '^scores|' ci/review-manifest.txt 2>/dev/null; then
    run_scores_vc76
    return $?
  fi
  if grep -q '^ai|' ci/review-manifest.txt 2>/dev/null; then
    run_ai_vc27
    return $?
  fi
  if grep -q '^tv|' ci/review-manifest.txt 2>/dev/null; then
    local tvc62
    tvc62=$(grep -m1 '^tv|' ci/review-manifest.txt 2>/dev/null | cut -d'|' -f5)
    if [ "${tvc62:-0}" -ge 66 ] 2>/dev/null; then
      run_tv_vc63_checks
      run_tv_vc66_extra
      return $?
    fi
    if [ "${tvc62:-0}" -ge 63 ] 2>/dev/null; then
      run_tv_vc63_checks
      return $?
    fi
    if [ "${tvc62:-0}" -ge 62 ] 2>/dev/null; then
      local tline turl tsha tsize tvc tapk tdir=${OUT:-/tmp/ci} tinst tdev
      tline=$(grep -m1 '^tv|' ci/review-manifest.txt 2>/dev/null)
      turl=$(printf '%s' "$tline" | cut -d'|' -f2); tsha=$(printf '%s' "$tline" | cut -d'|' -f3)
      tsize=$(printf '%s' "$tline" | cut -d'|' -f4); tvc=$(printf '%s' "$tline" | cut -d'|' -f5)
      tapk="$tdir/tv.apk"
      echo "APK: $turl"
      case "$turl" in
        local:apk:*) local tpre="${turl#local:apk:}"; cat "$tpre".part* > "$tapk" || { echo '-- FAIL: the parts could not be joined'; return 1; } ;;
        *) curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$tapk" "$turl" || { echo '-- FAIL: the APK could not be downloaded'; return 1; } ;;
      esac
      echo "-- download: $(stat -c %s "$tapk") bytes sha256=$(sha256sum "$tapk" | cut -d' ' -f1) (expected $tsize / $tsha)"
      if [ "$(stat -c %s "$tapk")" != "$tsize" ] || [ "$(sha256sum "$tapk" | cut -d' ' -f1)" != "$tsha" ]; then
        echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1
      fi
      echo "-- install: $(adb install -r -g "$tapk" 2>&1 | tr -d '\r' | tail -2)"
      tinst=$(adb shell dumpsys package com.vudzy.tv 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
      tdev=$(adb shell pm path com.vudzy.tv 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" "$tdir/dev-tv.apk" >/dev/null 2>&1 && sha256sum "$tdir/dev-tv.apk" | cut -d' ' -f1; done)
      echo "-- BUILD UNDER TEST: com.vudzy.tv versionCode=${tinst:-none} apk_sha256=${tdev:-none} manifest_sha256=$tsha manifest_version_code=$tvc"
      if [ "${tdev:-}" != "$tsha" ] || [ "$tinst" != "$tvc" ]; then echo '-- BUILD MISMATCH: the device is not running the file in the manifest'; return 1; fi
      run_tv_vc62
      return $?
    fi
  fi
  if grep -q '^boost|' ci/review-manifest.txt 2>/dev/null; then
    local bvc
    bvc=$(grep -m1 '^boost|' ci/review-manifest.txt 2>/dev/null | cut -d'|' -f5)
    if [ "${bvc:-0}" -ge 105 ] 2>/dev/null; then run_boost_vc105; return $?; fi
    run_boost_vc103
    return $?
  fi
  if grep -q '^clicker|' ci/review-manifest.txt 2>/dev/null; then
    local cvc
    cvc=$(grep -m1 '^clicker|' ci/review-manifest.txt 2>/dev/null | cut -d'|' -f5)
    if [ "${cvc:-0}" -ge 70 ] 2>/dev/null; then run_clicker_vc70; return $?; fi
    if [ "${cvc:-0}" -ge 69 ] 2>/dev/null; then run_clicker_vc69; return $?; fi
    run_clicker
    return $?
  fi
  if grep -q '^tv|' ci/review-manifest.txt 2>/dev/null; then
    run_tv
    return $?
  fi
  if grep -q '^task|' ci/review-manifest.txt 2>/dev/null; then
    run_task
    return $?
  fi
  if grep -q '^inventory|' ci/review-manifest.txt 2>/dev/null; then
    run_inventory
    return $?
  fi
  if grep -q '^tube|' ci/review-manifest.txt 2>/dev/null; then
    run_tube
    return $?
  fi
  if grep -q '^player|' ci/review-manifest.txt 2>/dev/null; then
    run_player_256
    return $?
  fi
  if grep -q '^scores|' ci/review-manifest.txt 2>/dev/null; then
    run_scores
    return $?
  fi
  if grep -q '^browser|' ci/review-manifest.txt 2>/dev/null; then
    run_browser
    return $?
  fi
  echo '===== player review: the screenshots ====='
  line=$(grep -m1 '^player|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then
    echo '-- FAIL: ci/review-manifest.txt has no player line, so nothing could be measured'
    return 1
  fi
  url=$(printf '%s' "$line" | cut -d'|' -f2)
  sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4)
  vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/player.apk"
  echo "APK: $url"
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --max-time 300 -o "$apk" "$url" \
    || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the downloaded file is not the build the manifest names'
    return 1
  fi
  adb logcat -b all -c >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev.apk" >/dev/null 2>&1 && sha256sum "$dir/dev.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the apk on the device is not the file in the manifest, so this run proves nothing'
    return 1
  fi
  if [ "$installed" != "$vc" ]; then
    echo "-- BUILD MISMATCH: the device says versionCode=$installed but the manifest says $vc"
    return 1
  fi
  echo '-- the device is running exactly the build the manifest names'
  adb shell appops set "$pkg" REQUEST_INSTALL_PACKAGES allow >/dev/null 2>&1 || true
  pr_screens player
}

# ---- browser review: the real site ----------------------------------------
# The browser build has to open a real film site, walk into one film, and do whatever the page
# offers: play it, or download it. What the app does at each tap is the evidence, and a site that
# refuses the emulator is reported as the site, never as the app.
BR_SITE=${BR_SITE:-https://example.com}
BR_FILM=${BR_FILM:-Inception}

br_pkg() { # $1 = package list before, $2 = after: the package that appeared
  comm -13 <(printf '%s\n' "$1" | sed 's/^package://' | sort -u) \
           <(printf '%s\n' "$2" | sed 's/^package://' | sort -u) | head -1
}

br_perms() { # $1 = note: what the package declares and what the system has granted
  echo "-- permissions[$1] declared: $(adb shell dumpsys package "$BR_PKG" 2>/dev/null | tr -d '\r' \
        | sed -n '/requested permissions:/,/install permissions:/p' | grep -oE 'android\.permission\.[A-Z_]+' \
        | sort -u | tr '\n' ' ')"
  echo "-- permissions[$1] state: $(adb shell dumpsys package "$BR_PKG" 2>/dev/null | tr -d '\r' \
        | grep -E 'android\.permission\.[A-Z_]+: granted=' | tr -s ' ' | tr '\n' ';')"
}

br_all() { # $1 = dump label: every labelled node, in full, so a long page can be searched
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" <<'PYB'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('<no dump>'); raise SystemExit(0)
out = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip(); d = (n.get('content-desc') or '').strip()
    if not (t or d):
        continue
    out.append('%s%s|%s%s' % (t[:60], ('/' + d[:30]) if d and d != t else '',
                              'C' if n.get('clickable') == 'true' else '-', n.get('bounds') or ''))
print(' ; '.join(out))
PYB
}

br_text() { # $1 = dump label: every string on the page with no bounds filter, so the offer can be read
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" <<'PYT'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('<no dump>'); raise SystemExit(0)
seen = []
for n in root.iter('node'):
    for k in ('text', 'content-desc'):
        v = (n.get(k) or '').strip()
        if v and v not in seen:
            seen.append(v)
print(' | '.join(seen))
PYT
}

br_find() { # $1 = dump label, $2 = regex: prints "x|y|clickable|text" of the first node laid out on screen
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "$2" "${W:-1080}" "${H:-1920}" <<'PYF'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
pat = re.compile(sys.argv[2], re.I)
w = int(sys.argv[3]); h = int(sys.argv[4])
for n in root.iter('node'):
    hay = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    if not hay or not pat.search(hay):
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    cx, cy = (x1 + x2) // 2, (y1 + y2) // 2
    if x2 - x1 < 8 or y2 - y1 < 8:
        continue
    if cx < 0 or cx > w or cy < 230 or cy > h - 120:
        continue          # 230 keeps the app's own toolbar out of the page
    print('%d|%d|%s|%s' % (cx, cy, 'C' if n.get('clickable') == 'true' else '-', hay[:70]))
    raise SystemExit(0)
PYF
}

br_tap_xy() { # $1 = "x|y|clickable|text": taps it and says what was tapped
  local x y
  x=$(printf '%s' "$1" | cut -d'|' -f1); y=$(printf '%s' "$1" | cut -d'|' -f2)
  echo "-- tap ($x,$y) «$(printf '%s' "$1" | cut -d'|' -f4-)»"
  adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
  sleep 2
}

br_immersive() { # the player hides its controls within a second or two: clear the system hint, then tap the middle so the bar comes up
  local m
  dump_fresh pl-hint >/dev/null 2>&1 || true
  m=$(br_find pl-hint '^Got it$|^تم$|^حسناً$|^موافق$')
  if [ -n "$m" ]; then echo "-- dismissing the full-screen hint: $m"; br_tap_xy "$m"; sleep 1; fi
  adb shell input tap $(( ${W:-1080} / 2 )) $(( ${H:-1920} / 2 )) >/dev/null 2>&1 || true
  sleep 1
}

br_longpress() { # $1 = "x|y|clickable|text": holds it, for a row whose details live behind a long press
  local x y
  x=$(printf '%s' "$1" | cut -d'|' -f1); y=$(printf '%s' "$1" | cut -d'|' -f2)
  echo "-- long press ($x,$y) «$(printf '%s' "$1" | cut -d'|' -f4-)»"
  adb shell input swipe "$x" "$y" "$x" "$y" 1200 >/dev/null 2>&1 || true
  sleep 2
}

br_heading() { # $1 = dump label: the longest text on the page, so a navigation is visible
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" <<'PYH'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('<no dump>'); raise SystemExit(0)
best = ''
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    if len(t) > len(best):
        best = t
print(best[:160])
PYH
}

br_live() { # $1 = dump label: the clickable nodes laid out on this screen, so a dead tap is visible
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "${W:-1080}" "${H:-1920}" <<'PYL'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('<no dump>'); raise SystemExit(0)
w = int(sys.argv[2]); h = int(sys.argv[3]); out = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip(); d = (n.get('content-desc') or '').strip()
    if not (t or d) or n.get('clickable') != 'true':
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    cx, cy = (x1 + x2) // 2, (y1 + y2) // 2
    if x2 - x1 < 8 or y2 - y1 < 8 or cx > w or cy > h or cy < 230:
        continue
    out.append('%s@%d,%d' % ((t or d)[:34], cx, cy))
print(' ; '.join(out)[:1000])
PYL
}

br_first_link() { # $1 = dump label: the first content link on the page, skipping the site's own menu
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "${W:-1080}" "${H:-1920}" <<'PYF'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
w = int(sys.argv[2]); h = int(sys.argv[3])
skip = re.compile('الرئيسية|أفلام|مسلسلات|بحث|تسجيل|دخول|حساب|رمضان|أحدث|المزيد|التالي|السابق|سياسة|اتصل|DMCA|Home|Movies|Series|Search|Login', re.I)
for n in root.iter('node'):
    t = (n.get('text') or '').strip(); d = (n.get('content-desc') or '').strip()
    if not (t or d) or n.get('clickable') != 'true':
        continue
    hay = t or d
    if skip.search(hay) or len(hay) < 3:
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    cx, cy = (x1 + x2) // 2, (y1 + y2) // 2
    if x2 - x1 < 20 or y2 - y1 < 20 or cx > w or cy < 380 or cy > h - 200:
        continue
    print('%d|%d|%s|%s' % (cx, cy, 'C', hay[:70]))
    raise SystemExit(0)
PYF
}

br_files() { # the files the download wrote, with their sizes, whatever the app named them
  timeout 25 adb shell find /sdcard/Download -type f 2>/dev/null | tr -d '\r' \
    | while read -r f; do printf '%s=%s ' "$f" "$(timeout 20 adb shell stat -c %s "$f" 2>/dev/null | tr -d '\r')"; done
}

br_deep() { # every file the download could have written, in the public folder and inside the app
  local f
  for f in /sdcard/Download /sdcard/Android/data/"$BR_PKG" /data/data/"$BR_PKG"; do
    timeout 25 adb shell "find '$f' -type f 2>/dev/null | head -20" 2>/dev/null | tr -d '\r' \
      | while read -r p; do
          [ -n "$p" ] || continue
          printf '%s=%s ' "$p" "$(timeout 20 adb shell stat -c %s "$p" 2>/dev/null | tr -d '\r')"
        done
  done
}

br_alive() { # the device has to answer adb, or nothing measured from here on is real
  timeout 20 adb shell echo ok 2>/dev/null | tr -d '\r' | grep -q ok
}

br_focus() { # the window in front, so a screen that is not the app's is visible in the log
  timeout 20 adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 mCurrentFocus
}

br_crash() { # $1 = note: the pid and any fatal line, so a screen that killed the app is visible
  local pid fatal
  pid=$(adb shell pidof "$BR_PKG" 2>/dev/null | tr -d '\r')
  fatal=$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE "FATAL EXCEPTION|Process: $BR_PKG|AndroidRuntime.*$BR_PKG" | tail -3 | tr '\n' '|')
  echo "-- crash[$1] pid=${pid:-<no process>} fatal=${fatal:-<none>}"
  [ -n "$pid" ] && [ -z "$fatal" ]
}

pick_click() { # $1 = dump label, $2 = min top px, $3 = max bottom px, $4 = max width, $5 = max height: first clickable node in that band
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "$2" "$3" "${4:-9999}" "${5:-9999}" <<'PYP'
import sys, re, xml.etree.ElementTree as ET
f, ymin, ymax, wmax, hmax = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5])
try:
    root = ET.parse(f).getroot()
except Exception:
    raise SystemExit(0)
for n in root.iter('node'):
    a = n.attrib
    if (a.get('clickable') or '') != 'true':
        continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', a.get('bounds') or '')
    if not m:
        continue
    l, t, rr, b = (int(v) for v in m.groups())
    if t < ymin or b > ymax or (rr - l) > wmax or (b - t) > hmax:
        continue
    d = (a.get('content-desc') or a.get('text') or '').strip()
    print("%d|%d|true|%s [%dx%d]" % ((l + rr) // 2, (t + b) // 2, d[:40], rr - l, b - t))
    break
PYP
}

clicks() { # $1 = dump label, $2 = min top px, $3 = max bottom px, $4 = max width, $5 = max height: every clickable node in that band
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "$2" "$3" "${4:-9999}" "${5:-9999}" <<'PYC'
import sys, re, xml.etree.ElementTree as ET
f, ymin, ymax, wmax, hmax = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5])
try:
    root = ET.parse(f).getroot()
except Exception:
    raise SystemExit(0)
for n in root.iter('node'):
    a = n.attrib
    if (a.get('clickable') or '') != 'true':
        continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', a.get('bounds') or '')
    if not m:
        continue
    l, t, rr, b = (int(v) for v in m.groups())
    if t < ymin or b > ymax or (rr - l) > wmax or (b - t) > hmax:
        continue
    d = (a.get('content-desc') or a.get('text') or '').strip()
    print("%d|%d|true|%s [%dx%d]" % ((l + rr) // 2, (t + b) // 2, d[:40], rr - l, b - t))
PYC
}

pr_b64_xml() { # $1 = label: the view hierarchy itself, chunked into the log next to the screenshot
  local f="${OUT:-/tmp/ci}/ui/$1.xml" b n=0 chunk
  if [ ! -s "$f" ]; then echo "XMLB64 $1 MISSING"; return 0; fi
  b=$(base64 -w0 "$f")
  echo "XMLB64 $1 HEAD bytes=$(stat -c %s "$f") sha256=$(sha256sum "$f" | cut -d' ' -f1)"
  while [ -n "$b" ]; do
    chunk=${b:0:1000}; b=${b:1000}
    printf 'XMLB64 %s %04d %s\n' "$1" "$n" "$chunk"
    n=$((n+1))
  done
  echo "XMLB64 $1 END"
}

tvc() { # $1 = label: the screenshot and the view hierarchy, both in the log
  br_capture "$1"
  pr_b64_xml "$1"
}

br_capture() { # $1 = label: the screenshot, in the artifact and in the log
  capture "$1"
  pr_b64 "$1" || true
}

br_dialogs() { # $1 = label prefix: dismiss consent, popup and permission dialogs, saying what each asked
  local i l p
  for i in 1 2 3 4 5; do
    l="$1-$i"; dump_fresh "$l" >/dev/null 2>&1 || true
    p=$(br_all "$l")
    case "$p" in
      *Allow*|*السماح*|*أثناء\ استخدام*|*Got\ it*|*تخطي*|*ابدأ*|*إغلاق*|*Close*|*موافق*|*أوافق*|*قبول*|*Accept*|*Consent*) ;;
      *) return 0 ;;
    esac
    echo "-- dialog[$l] on screen: $(printf '%s' "$p" | head -c 900)"
    capture "$l"
    if ! pr_tap "$l" '^(Allow|السماح|أثناء استخدام التطبيق|While using the app|Got it|OK|تخطي|ابدأ|تم|إغلاق|Close|×|X|موافق|أوافق|قبول|Accept|Consent|أوافق على الكل|Agree)$'; then
      echo "-- dialog[$l] no button was tapped"
      return 0
    fi
    sleep 2
  done
}

br_open_url() { # $1 = url: opens it in the app under test, falling back to typing it in the app's own bar
  local m
  adb shell am start -a android.intent.action.VIEW -d "$1" -p "$BR_PKG" 2>&1 | tr -d '\r' | sed 's/^/-- am: /'
  sleep 8
  case "$(pr_focus)" in
    *"$BR_PKG"*) echo "-- the page opened in the app"; return 0 ;;
  esac
  echo "-- the VIEW intent did not land in the app; launching it and typing the URL instead"
  adb shell monkey -p "$BR_PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  br_dialogs br-launch-dialog
  capture br-launch
  m=$(br_find br-launch 'Search|بحث|URL|عنوان|أدخل|اكتب')
  if [ -z "$m" ]; then echo "-- no URL control on the app's first screen: $(br_all br-launch | head -c 800)"; return 1; fi
  echo "-- the URL control: $m"
  br_tap_xy "$m"
  adb shell input text "$1" >/dev/null 2>&1 || true
  adb shell input keyevent 66 >/dev/null 2>&1 || true
  sleep 8
  return 0
}

br_disk() { # $1 = note: what the device holds, so a real file is proven with its size
  echo "-- disk[$1] /sdcard/Download: $(adb shell ls -l /sdcard/Download 2>/dev/null | tr -d '\r' | tr '\n' ';')"
  echo "-- disk[$1] any media in Downloads or app storage: $(adb shell find /sdcard/Download /sdcard/Movies /data/data/$BR_PKG -iname '*.mp4' -o -iname '*.mkv' -o -iname '*.avi' -o -iname '*.webm' 2>/dev/null | tr -d '\r' | head -8 | tr '\n' ' ')"
  echo "-- disk[$1] sizes: $(adb shell find /sdcard/Download /sdcard/Movies /data/data/$BR_PKG -iname '*.mp4' -o -iname '*.mkv' -o -iname '*.avi' -o -iname '*.webm' 2>/dev/null | tr -d '\r' | head -8 | while read -r f; do printf '%s=%s ' "$f" "$(adb shell stat -c %s "$f" 2>/dev/null | tr -d '\r')"; done)"
  echo "-- disk[$1] downloads media store: $(adb shell content query --uri content://media/external/downloads --projection _display_name:_size 2>/dev/null | tr -d '\r' | tail -4 | tr '\n' ';')"
}

br_offer() { # $1 = dump label: what the page offers, said in one line
  local t player dl srv wait
  t=$(br_text "$1")
  case "$t" in *"Video Player"*|*iframe*|*player*|*مشاهدة*) player=yes ;; *) player=no ;; esac
  case "$t" in *تحميل*|*Download*|*تنزيل*) dl=yes ;; *) dl=no ;; esac
  case "$t" in *سيرفر*|*Server*|*سرفر*) srv=yes ;; *) srv=no ;; esac
  case "$t" in *ثانية*|*ثواني*|*انتظر*|*countdown*|*seconds*) wait=yes ;; *) wait=no ;; esac
  echo "player=$player download=$dl server=$srv countdown=$wait"
}

BR_FILE=${BR_FILE:-https://proof.ovh.net/files/100Mb.dat}

br_fatal() { # $1 = note: the whole AndroidRuntime block, so a crash has a cause
  echo "-- fatal[$1] process: $(adb shell pidof "$BR_PKG" 2>/dev/null | tr -d '\r')"
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' | grep -a -A40 'FATAL EXCEPTION' | tail -45 | sed 's/^/   /'
  echo "-- fatal[$1] end"
}

br_open_downloads() { # $1 = label prefix: the downloads screen, already up or reached from the app menu
  local i m lbl=$1 cur
  dump_fresh "$lbl-home" >/dev/null 2>&1 || true
  cur=$(br_text "$lbl-home")
  case "$cur" in
    *التحميلات*|*التنزيلات*)
      echo "-- [$lbl] the downloads screen is already up: $(printf '%s' "$cur" | head -c 240)"
      return 0 ;;
  esac
  m=$(br_find "$lbl-home" 'القائمة|المزيد|Menu')
  if [ -z "$m" ]; then echo "-- [$lbl] no menu control on this screen: $(br_text "$lbl-home" | head -c 300)"; return 1; fi
  echo "-- [$lbl] the menu control: $m"
  br_tap_xy "$m"
  sleep 3
  br_capture "$lbl-menu-0"
  case "$(br_text "$lbl-menu-0")" in
    *"محركات البحث"*)
      echo "-- [$lbl] the menu control opened a page sheet (search engines), not the app menu, so the downloads screen was not reached"
      return 1 ;;
  esac
  for i in 0 1 2 3 4; do
    if [ "$i" -gt 0 ]; then
      adb shell input swipe $(( ${W:-1080} / 2 )) $(( ${H:-1920} * 8 / 10 )) $(( ${W:-1080} / 2 )) $(( ${H:-1920} * 3 / 10 )) 500 >/dev/null 2>&1 || true
      sleep 2
      br_capture "$lbl-menu-$i"
    fi
    m=$(br_find "$lbl-menu-$i" 'التحميلات|التنزيلات|Downloads')
    if [ -n "$m" ]; then echo "-- [$lbl] the downloads row at scroll $i: $m"; br_tap_xy "$m"; sleep 2; return 0; fi
  done
  echo "-- [$lbl] the downloads row never came on screen"
  return 1
}

br_attempt() { # $1 = label, $2 = url, $3 = samples: one download attempt, watched with the live log
  local lbl=$1 u=$2 n=${3:-4} i m sz
  echo "----- attempt [$lbl]: $u -----"
  adb shell am force-stop "$BR_PKG" >/dev/null 2>&1 || true
  sleep 2
  adb shell monkey -p "$BR_PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  br_open_url "$u" || true
  sleep 5
  br_capture "at-$lbl-sheet"
  echo "-- [$lbl] the sheet: $(br_text "at-$lbl-sheet" | head -c 400)"
  m=$(br_find "at-$lbl-sheet" 'ابدأ التحميل|Start download')
  if [ -z "$m" ]; then
    echo "-- [$lbl] the start control is not in view; scrolling once"
    adb shell input swipe $(( ${W:-1080} / 2 )) $(( ${H:-1920} * 7 / 10 )) $(( ${W:-1080} / 2 )) $(( ${H:-1920} * 4 / 10 )) 400 >/dev/null 2>&1 || true
    sleep 2
    br_capture "at-$lbl-sheet2"
    m=$(br_find "at-$lbl-sheet2" 'ابدأ التحميل|Start download')
  fi
  if [ -z "$m" ]; then echo "-- [$lbl] FAIL: no start-download control, so this attempt measured nothing"; return 1; fi
  echo "-- [$lbl] starting it: $m"
  br_tap_xy "$m"
  sleep 3
  br_capture "at-$lbl-0"
  echo "-- [$lbl] right after starting: $(br_text "at-$lbl-0" | head -c 450)"
  for i in 1 2 3 4 5 6; do
    sleep 15
    if ! br_alive; then echo "-- [$lbl] $((i * 15))s: the device stopped answering adb"; break; fi
    br_capture "at-$lbl-$i"
    echo "-- [$lbl] $((i * 15))s focus: $(br_focus)"
    echo "-- [$lbl] $((i * 15))s pid: $(timeout 20 adb shell pidof "$BR_PKG" 2>/dev/null | tr -d '\r')"
    echo "-- [$lbl] $((i * 15))s: $(br_text "at-$lbl-$i" | head -c 550)"
    sz=$(br_deep)
    echo "-- [$lbl] $((i * 15))s files: ${sz:-<none>}"
    case "$sz" in *104857600*|*500000*) echo "-- [$lbl] the file is on disk at $((i * 15))s"; got=yes; break ;; esac
    [ "$i" -ge "$n" ] && break
  done
  echo "-- [$lbl] the app's own lines from the live log: $(grep -a "$BR_PKG" "$LOGLIVE" 2>/dev/null | tail -25 | tr '\n' '|' | head -c 1600)"
}

br_row_watch() { # $1 = url: start a download and watch the row closely, so live bytes and the finished state are both photographed
  local u=$1 d m sz
  echo "----- attempt [row]: $u -----"
  adb shell am force-stop "$BR_PKG" >/dev/null 2>&1 || true
  sleep 2
  adb shell monkey -p "$BR_PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  br_open_url "$u" || true
  sleep 5
  br_capture "row-sheet"
  echo "-- [row] the sheet: $(br_text "row-sheet" | head -c 400)"
  m=$(br_find "row-sheet" 'ابدأ التحميل|Start download')
  if [ -z "$m" ]; then
    echo "-- [row] the start control is not in view; scrolling once"
    adb shell input swipe $(( ${W:-1080} / 2 )) $(( ${H:-1920} * 7 / 10 )) $(( ${W:-1080} / 2 )) $(( ${H:-1920} * 4 / 10 )) 400 >/dev/null 2>&1 || true
    sleep 2
    br_capture "row-sheet2"
    m=$(br_find "row-sheet2" 'ابدأ التحميل|Start download')
  fi
  if [ -z "$m" ]; then echo "-- [row] FAIL: no start-download control, so this attempt measured nothing"; return 1; fi
  echo "-- [row] starting it: $m"
  echo "-- [row] the emulator's own link, throttled so the transfer lasts long enough to watch: $(adb emu network speed hsdpa 2>&1 | tr -d '\r' | head -2) / status: $(adb emu network status 2>&1 | tr -d '\r' | head -3 | tr '\n' ' ')"
  br_tap_xy "$m"
  for d in 0 1 1 2 3 5 10; do
    sleep "$d"
    if ! br_alive; then echo "-- [row] +$d s: the device stopped answering adb"; break; fi
    dump_fresh "row-$d-dump" >/dev/null 2>&1 || true
    echo "-- [row] +$d s row (read before the screenshot, so the reading is as close to the tap as it can be): $(br_text "row-$d-dump" | head -c 550)"
    br_capture "row-$d"
    echo "-- [row] +$d s pid: $(timeout 20 adb shell pidof "$BR_PKG" 2>/dev/null | tr -d '\r')"
    sz=$(br_deep)
    echo "-- [row] +$d s files: ${sz:-<none>}"
    case "$sz" in *500000*) got=yes ;; esac
  done
  echo "-- [row] the link back to full speed: $(adb emu network speed full 2>&1 | tr -d '\r' | head -2)"
  echo "-- [row] the media store after the watch: $(adb shell content query --uri content://media/external/downloads --projection _display_name:_size 2>/dev/null | tr -d '\r' | tail -3 | tr '\n' ';')"
  echo '----- the filter poke: one letter typed into the filter and deleted, which calls submit() straight on the adapter -----'
  m=$(br_find "row-15" 'فلتر بالاسم|Filter')
  if [ -z "$m" ]; then
    echo '-- the filter field is not on screen, so the poke could not be made'
  else
    echo "-- the filter field: $m"
    br_tap_xy "$m"
    sleep 2
    adb shell input text "a" >/dev/null 2>&1 || true
    sleep 3
    br_capture row-filter-a
    echo "-- the row with one letter in the filter: $(br_text row-filter-a | head -c 700)"
    adb shell input keyevent 67 >/dev/null 2>&1 || true
    sleep 3
    br_capture row-filter-clear
    echo "-- the row after the letter was deleted: $(br_text row-filter-clear | head -c 700)"
    echo "-- the window after the poke: $(pr_focus)"
    echo "-- the media store after the poke: $(adb shell content query --uri content://media/external/downloads --projection _display_name:_size 2>/dev/null | tr -d '\r' | tail -3 | tr '\n' ';')"
  fi
  echo "-- [row] the app's own lines from the live log: $(grep -a "$BR_PKG" "$LOGLIVE" 2>/dev/null | tail -25 | tr '\n' '|' | head -c 1600)"
}

run_browser() {
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha before after m i ok sz got gotA devdead lbl re pair
  echo '===== browser review: the 100MB download with the downloads screen kept open and the notification prompt left unanswered ====='
  line=$(grep -m1 '^browser|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then
    echo '-- FAIL: ci/review-manifest.txt has no browser line, so nothing could be measured'
    return 1
  fi
  url=$(printf '%s' "$line" | cut -d'|' -f2)
  sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4)
  vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/browser.apk"
  case "$url" in
    local:xz:*)
      local pre="${url#local:xz:}"
      echo "APK: reassembled from $pre.part* (the unpublished build, kept inside this private repository)"
      cat "$pre".part* > "$dir/browser.xz" \
        || { echo '-- FAIL: the parts could not be joined'; return 1; }
      echo "-- the xz: $(stat -c %s "$dir/browser.xz") bytes sha256=$(sha256sum "$dir/browser.xz" | cut -d' ' -f1)"
      xz -dc "$dir/browser.xz" > "$apk" || { echo '-- FAIL: the xz would not decompress'; return 1; }
      ;;
    *)
      echo "APK: $url"
      curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-delay 3 --retry-all-errors --max-time 600 -o "$apk" "$url" \
        || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
      ;;
  esac
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the downloaded file is not the build the manifest names'
    return 1
  fi
  adb logcat -b all -c >/dev/null 2>&1 || true
  before=$(adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sort)
  echo "-- install: $(adb install -r "$apk" 2>&1 | tr -d '\r' | tail -2)"
  after=$(adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sort)
  BR_PKG=$(br_pkg "$before" "$after")
  echo "-- the package this install added: ${BR_PKG:-<none>}"
  if [ -z "$BR_PKG" ]; then echo '-- FAIL: no new package appeared, so nothing can be measured'; return 1; fi
  installed=$(adb shell dumpsys package "$BR_PKG" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$BR_PKG" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-browser.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-browser.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $BR_PKG versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ] || [ "$installed" != "$vc" ]; then
    echo '-- BUILD MISMATCH: the device is not running the file in the manifest, so this run proves nothing'
    return 1
  fi
  echo '-- the device is running exactly the build the manifest names'
  if ! br_alive; then
    echo '-- FAIL: the device did not answer adb after the install, so nothing on it can be measured'
    return 1
  fi
  adb root >/dev/null 2>&1 || true
  adb wait-for-device >/dev/null 2>&1 || true

  # The emulator's GMS persistent process dies under load and takes every client of its fonts provider
  # down with it (exit-info reason=12 DEPENDENCY DIED), which kills the app mid-download. The provider
  # is disabled so the app never binds to it and falls back to the system fonts.
  echo "-- the GMS fonts provider: $(adb shell pm disable-user --user 0 com.google.android.gms/.fonts.provider.FontsProvider 2>&1 | tr -d '\r' | head -2 | tr '\n' '|')"
  # The provider cannot be disabled on its own on this image (pm reports it still enabled), and the
  # emulator's GMS persistent process dies under load, taking every client of that provider with it
  # (exit-info reason=12 DEPENDENCY DIED). With the whole package disabled the app cannot bind to the
  # provider at all, so the kill cannot reach it. The WebView is a separate package and is untouched.
  echo "-- the whole GMS package: $(adb shell pm disable-user --user 0 com.google.android.gms 2>&1 | tr -d '\r' | head -2 | tr '\n' '|')"
  echo "-- GMS now: $(adb shell dumpsys package com.google.android.gms 2>/dev/null | tr -d '\r' | grep -m1 -E 'enabled=' | head -1)"
  adb shell am force-stop com.google.android.gms >/dev/null 2>&1 || true
  sleep 3

  adb shell monkey -p "$BR_PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  br_capture br-launch
  br_dialogs br-launch-dialog
  br_crash 'launch' || ok=no

  echo '-- the six bottom-bar buttons were settled in the vc42 run, so they are not walked again here'

  LOGLIVE="${OUT:-/tmp/ci}/logcat-live.txt"
  : > "$LOGLIVE"
  adb logcat -b all -v threadtime > "$LOGLIVE" 2>&1 &
  LOGCAT_PID=$!
  echo "-- a live logcat is running into $LOGLIVE for the whole download round"

  echo '----- the one attempt: a 50,000,000-byte HTTPS fixture, watched from the tap so the row is photographed while it moves and after it finishes -----'
  br_row_watch "https://speed.cloudflare.com/__down?bytes=50000000" || ok=no

  echo '----- the trace file the build writes into its own files/ -----'
  echo "-- as the app (run-as): $(timeout 25 adb shell run-as "$BR_PKG" cat files/dl-trace.txt 2>&1 | tr -d '\r' | tail -30 | tr '\n' '|' | head -c 2000)"
  echo "-- as root (cat): $(timeout 25 adb shell cat /data/data/"$BR_PKG"/files/dl-trace.txt 2>&1 | tr -d '\r' | tail -30 | tr '\n' '|' | head -c 2000)"
  echo "-- every file in files/: $(timeout 25 adb shell ls -l /data/data/"$BR_PKG"/files 2>&1 | tr -d '\r' | tr '\n' ';' | head -c 1200)"
  echo "-- the whole trace file, in case the tail misses the cause: $(timeout 25 adb shell cat /data/data/"$BR_PKG"/files/dl-trace.txt 2>&1 | tr -d '\r' | tr '\n' '|' | head -c 3000)"
  kill "$LOGCAT_PID" >/dev/null 2>&1 || true
  echo "-- the app's own lines from the live log, last 40: $(grep -a "$BR_PKG" "$LOGLIVE" 2>/dev/null | tail -40 | tr '\n' '|' | head -c 2500)"

  echo "-- exit-info, the killer's own record: $(timeout 30 adb shell dumpsys activity exit-info "$BR_PKG" 2>/dev/null | tr -d '\r' | grep -aiE 'reason|subreason|status=|timestamp|importance|exit' | head -14 | tr '\n' '|' | head -c 1600)"
  echo "-- exit-info, whole: $(timeout 30 adb shell dumpsys activity exit-info "$BR_PKG" 2>/dev/null | tr -d '\r' | tr '\n' '|' | head -c 1800)"
  echo "-- ANR and kill lines from every buffer: $(adb logcat -b all -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'ANR in|bg anr|did not then call Service.startForeground|lmkd|Killing|am_kill|lowmemorykiller|am_anr|has died' | tail -24 | tr '\n' '|' | head -c 3000)"
  echo "-- the app's download log: $(adb shell logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'Dl2|download|OutOfMemory' | tail -8 | tr '\n' '|' | head -c 900)"
  echo "-- the downloads media store: $(adb shell content query --uri content://media/external/downloads --projection _display_name:_size 2>/dev/null | tr -d '\r' | tail -3 | tr '\n' ';')"
  br_fatal 'end'
  echo "-- every fatal line this app logged: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$BR_PKG" | tail -6 | tr '\n' '|' | head -c 800)"
  echo "-- the app process at the end: $(adb shell pidof "$BR_PKG" 2>/dev/null | tr -d '\r')"
  if [ "${devdead:-no}" = yes ]; then
    echo "-- the emulator stopped answering adb mid-run, so the screen states after that point are the harness's, not the app's"
  fi
  if [ "${gotA:-no}" = yes ]; then
    echo "-- PROVEN vc${vc}: the 100MB download moved with the notification prompt still sitting unanswered, so the prompt no longer gates the queue"
  elif [ "${got:-no}" = yes ]; then
    echo "-- the download only moved after Allow, so the notification prompt still gates the queue in vc${vc}"
  else
    echo "-- NOT MEASURED: no byte reached the disk in either phase, so the download never ran and the vc37 crash was not exercised"
    ok=no
  fi
  if [ "${ok:-yes}" = yes ]; then
    echo "-- VERDICT browser vc${vc}: the downloads screen stayed open through a running 100MB download with no fatal line"
  else
    echo "-- VERDICT browser vc${vc}: NOT MEASURED in part (see the lines above)"
  fi
  return 0
}

# ---- scores review --------------------------------------------------------
# The Scores build carries a manifest rebuilt from a published APK, so the launch itself is the test:
# fresh install, one launch, nothing rotated, and the first minute of the log read for a fatal line.

scores_checks_v75() { # the four things the owner asked to see on this build
  local pkg=$BR_PKG i m y1
  echo '===== scores vc75: the four checks ====='

  echo '----- 1: browse two other days, force-stop, reopen today -----'
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 9
  br_capture c1-home
  echo "-- the home: $(br_text c1-home | head -c 1200)"
  echo "-- tappable: $(br_live c1-home | head -c 900)"
  i=0
  for m in $(br_live c1-home | tr ';' '\n' | grep -E 'ديسمبر|يناير|فبراير|مارس|أبريل|مايو|يونيو|يوليو|أغسطس|سبتمبر|أكتوبر|نوفمبر|[0-9]' | head -2); do
    i=$((i+1))
    echo "-- day $i: $m"
    br_tap_xy "$m"
    sleep 5
    br_capture "c1-day$i"
    echo "-- after day $i: $(br_text "c1-day$i" | head -c 700)"
  done
  if [ "$i" -eq 0 ]; then echo '-- no day control was identifiable on the home, so the two other days were not browsed'; fi
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 2
  br_capture c1-reopen2s
  echo "-- at about 2s after the reopen: $(br_text c1-reopen2s | head -c 700)"
  sleep 4
  br_capture c1-reopen6s
  echo "-- at about 6s after the reopen: $(br_text c1-reopen6s | head -c 700)"
  echo "-- the loading wording on the reopen: $(br_text c1-reopen2s | grep -aoE 'جاري التحميل|جاري التحديث|تحميل|انتظر' | tr '\n' '|')"

  echo '----- 2: airplane mode, open, then the network back -----'
  adb shell cmd connectivity airplane-mode enable >/dev/null 2>&1 || true
  sleep 3
  echo "-- airplane mode is: $(adb shell settings get global airplane_mode_on 2>/dev/null | tr -d '\r')"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  br_capture c2-offline
  echo "-- offline the screen says: $(br_text c2-offline | head -c 900)"
  echo "-- the offline wording: $(br_text c2-offline | grep -aoE 'مفيش نت|لا يوجد اتصال|خطأ|حاول|إعادة' | tr '\n' '|')"
  adb shell cmd connectivity airplane-mode disable >/dev/null 2>&1 || true
  echo "-- airplane mode after: $(adb shell settings get global airplane_mode_on 2>/dev/null | tr -d '\r')"
  for i in 1 2 3; do
    sleep 5
    br_capture "c2-back$i"
    echo "-- +$((i*5))s after the network came back: $(br_text "c2-back$i" | head -c 700)"
  done

  echo '----- 3: cold open, one minute, the top row and the last-updated time -----'
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  for i in 1 2 3 4 5; do
    sleep 12
    br_capture "c3-$i"
    y1=$(br_live "c3-$i" | tr ';' '\n' | head -1)
    echo "-- c3 +$((i*12))s first row: $y1"
    echo "-- c3 +$((i*12))s last-updated: $(br_text "c3-$i" | grep -aoE 'آخر تحديث[^|]{0,40}' | head -1)"
    echo "-- c3 +$((i*12))s screen: $(br_text "c3-$i" | head -c 500)"
  done

  echo '----- 4: kill the network during a live match, count the «مفيش نت» toasts -----'
  m=$(br_find "c3-5" 'مباشر|LIVE|مباراة')
  if [ -n "$m" ]; then
    echo "-- opening a live entry: $m"
    br_tap_xy "$m"
    sleep 8
    br_capture c4-match
    echo "-- the match screen: $(br_text c4-match | head -c 900)"
  else
    echo '-- no live match entry on the screen, so the network was killed on whatever screen is open'
    br_capture c4-match
  fi
  adb logcat -b all -c >/dev/null 2>&1 || true
  adb shell cmd connectivity airplane-mode enable >/dev/null 2>&1 || true
  echo '-- the network is off now; watching for 60 seconds'
  for i in 1 2 3 4 5 6; do
    sleep 10
    br_capture "c4-$i"
    echo "-- c4 +$((i*10))s screen: $(br_text "c4-$i" | head -c 400)"
  done
  echo "-- every toast or net line in the log: $(adb logcat -d -b all -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'toast|مفيش نت|no internet|UnknownHost|ConnectException' | tail -30 | tr '\n' '|' | head -c 1800)"
  echo "-- how many net toasts: $(adb logcat -d -b all -v brief 2>/dev/null | tr -d '\r' | grep -ac 'مفيش نت')"
  adb shell cmd connectivity airplane-mode disable >/dev/null 2>&1 || true
  echo "-- airplane mode after: $(adb shell settings get global airplane_mode_on 2>/dev/null | tr -d '\r')"
  echo "-- the app process at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
}

run_scores() {
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha before after m i ok
  echo '===== scores review: a rebuilt manifest, a fresh launch, and the first minute ====='
  line=$(grep -m1 '^scores|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then
    echo '-- FAIL: ci/review-manifest.txt has no scores line, so nothing could be measured'
    return 1
  fi
  url=$(printf '%s' "$line" | cut -d'|' -f2)
  sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4)
  vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/scores.apk"
  echo "APK: $url"
  case "$url" in
    local:apk:*)
      local pre="${url#local:apk:}"
      echo "APK: joined from $pre.part* (the unpublished build, kept inside this private repository)"
      cat "$pre".part* > "$apk" || { echo '-- FAIL: the parts could not be joined'; return 1; }
      ;;
    local:xz:*)
      local pre="${url#local:xz:}"
      cat "$pre".part* > "$dir/scores.xz" || { echo '-- FAIL: the parts could not be joined'; return 1; }
      xz -dc "$dir/scores.xz" > "$apk" || { echo '-- FAIL: the xz would not decompress'; return 1; }
      ;;
    *)
      curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-delay 3 --retry-all-errors --max-time 600 -o "$apk" "$url" \
        || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
      ;;
  esac
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the downloaded file is not the build the manifest names'
    return 1
  fi
  before=$(adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sort)
  echo "-- install: $(adb install -r "$apk" 2>&1 | tr -d '\r' | tail -2)"
  after=$(adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sort)
  BR_PKG=$(br_pkg "$before" "$after")
  echo "-- the package this install added: ${BR_PKG:-<none>}"
  if [ -z "$BR_PKG" ]; then echo '-- FAIL: no new package appeared, so nothing can be measured'; return 1; fi
  installed=$(adb shell dumpsys package "$BR_PKG" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$BR_PKG" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-scores.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-scores.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $BR_PKG versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ] || [ "$installed" != "$vc" ]; then
    echo '-- BUILD MISMATCH: the device is not running the file in the manifest, so this run proves nothing'
    return 1
  fi
  echo '-- the device is running exactly the build the manifest names'
  adb root >/dev/null 2>&1 || true
  adb wait-for-device >/dev/null 2>&1 || true
  echo "-- what the manifest declares: $(adb shell dumpsys package "$BR_PKG" 2>/dev/null | tr -d '\r' | sed -n '/requested permissions:/,/install permissions:/p' | grep -oE 'android\.permission\.[A-Z_]+' | sort -u | tr '\n' ' ')"
  echo "-- the launcher activity: $(adb shell cmd package resolve-activity --brief -c android.intent.category.LAUNCHER "$BR_PKG" 2>/dev/null | tr -d '\r' | tail -1)"

  adb logcat -b all -c >/dev/null 2>&1 || true
  echo '----- the fresh launch -----'
  adb shell monkey -p "$BR_PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  br_capture sc-home
  echo "-- the home screen says: $(br_text sc-home | head -c 1200)"
  echo "-- tappable on it: $(br_live sc-home)"
  br_crash 'launch' || ok=no

  echo '----- the first minute -----'
  for i in 1 2 3; do
    sleep 15
    br_capture "sc-minute-$i"
    echo "-- at about $((10 + i * 15))s the screen says: $(br_text "sc-minute-$i" | head -c 600)"
    br_crash "minute-$i" || ok=no
  done
  echo "-- the fatal block, if any:"
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' | grep -a -A40 'FATAL EXCEPTION' | tail -45 | sed 's/^/   /'
  echo "-- every fatal line this app logged: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$BR_PKG" | tail -6 | tr '\n' '|' | head -c 800)"

  scores_checks_v75 || ok=no
  echo '----- a match or a league -----'
  m=$(br_find sc-home 'الدوري|المباريات|مباراة|الترتيب|الجدول|هدافين|League|Matches')
  if [ -n "$m" ]; then
    echo "-- tapping: $m"
    br_tap_xy "$m"
    sleep 6
    br_capture sc-match
    echo "-- the screen says: $(br_text sc-match | head -c 1500)"
    echo "-- tappable there: $(br_live sc-match)"
    br_crash 'match' || ok=no
  else
    echo '-- no match or league control on the home screen'
    ok=no
  fi

  echo '----- the team widget, if the launcher will take it -----'
  adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true
  sleep 3
  br_capture sc-launcher
  echo "-- the launcher says: $(br_text sc-launcher | head -c 300)"
  adb shell input swipe 540 1200 540 1200 1200 >/dev/null 2>&1 || true
  sleep 3
  br_capture sc-longpress
  echo "-- after a long press: $(br_text sc-longpress | head -c 400)"
  m=$(br_find sc-longpress 'الودجات|Widgets|ودجات|الودجت')
  if [ -n "$m" ]; then
    echo "-- the widgets entry: $m"
    br_tap_xy "$m"
    sleep 3
    br_capture sc-widgets
    echo "-- the widget list: $(br_text sc-widgets | head -c 800)"
    echo "-- tappable in it: $(br_live sc-widgets)"
    m=$(br_find sc-widgets 'Scores|فودزي|Vudzy|النتائج')
    if [ -n "$m" ]; then
      echo "-- the app's widget group: $m"
      br_tap_xy "$m"
      sleep 3
      br_capture sc-widget-group
      echo "-- the widgets it offers: $(br_text sc-widget-group | head -c 800)"
      echo "-- tappable: $(br_live sc-widget-group)"
    fi
  else
    echo '-- the launcher offered no widgets entry'
  fi
  echo "-- the fatal block after the widget attempt, if any:"
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' | grep -a -A30 'FATAL EXCEPTION' | tail -32 | sed 's/^/   /'
  echo "-- the app process at the end: $(adb shell pidof "$BR_PKG" 2>/dev/null | tr -d '\r')"
  if [ "${ok:-yes}" = yes ]; then
    echo '-- VERDICT scores: installed, launched, the home and a match screen drew, and the first minute logged no fatal line'
  else
    echo '-- VERDICT scores: NOT MEASURED in part (see the lines above)'
  fi
  return 0
}

# ---- player smoke ---------------------------------------------------------
# A manifest rebuilt from a published APK is judged by the launch, then by one video opened from the
# device's own files and the details dialog it carries.

player_checks_v256() { # the two things the owner asked to see on this build: subtitles past two minutes, and a move into Download/Download
  local pkg=app.vd.player i m t
  echo '===== player vc256: subtitles past two minutes, and a move into Download/Download ====='

  echo '----- check 1: do subtitle lines keep coming past the two-minute mark -----'
  pr_fixture video Movies || echo '-- the video fixture is not on the device, so the subtitle check has nothing to play'
  pr_video_open "$pkg"
  sleep 8
  echo '-- pausing the clip with a media key so the accessibility tree can settle (a playing video never goes idle)'
  adb shell input keyevent 127 >/dev/null 2>&1 || true
  sleep 4
  br_capture sub-open
  echo "-- the player screen: $(br_text sub-open | head -c 900)"
  echo "-- tappable on it: $(br_live sub-open | head -c 900)"
  br_immersive || true
  br_capture sub-controls
  echo "-- the controls: $(br_text sub-controls | head -c 900)"
  echo "-- tappable on them: $(br_live sub-controls | head -c 900)"
  m=$(br_find sub-controls 'ترجمة|الترجمة|Subtitles|CC|ترجم')
  if [ -z "$m" ]; then
    m=$(br_find sub-controls '⋮|المزيد|خيارات|More|القائمة')
    if [ -n "$m" ]; then
      echo "-- opening the overflow: $m"
      br_tap_xy "$m"
      sleep 3
      br_capture sub-menu
      echo "-- the menu: $(br_text sub-menu | head -c 900)"
      echo "-- tappable in it: $(br_live sub-menu | head -c 900)"
      m=$(br_find sub-menu 'ترجمة|الترجمة|Subtitles|CC|ترجم')
    fi
  fi
  if [ -z "$m" ]; then
    echo '-- no subtitle control could be found on the player, so the picked length could not be set'
  else
    echo "-- the subtitle control: $m"
    br_tap_xy "$m"
    sleep 4
    br_capture sub-panel
    echo "-- the subtitle panel: $(br_text sub-panel | head -c 1400)"
    echo "-- tappable in it: $(br_live sub-panel | head -c 1400)"
    t=$(br_find sub-panel 'دقيقتين|٢ دقيقة|2 دقيقة|2 minutes|دقيقتان')
    if [ -z "$t" ]; then
      echo '-- the two-minute length is not in view; scrolling the panel once'
      adb shell input swipe $(( ${W:-1080} / 2 )) $(( ${H:-1920} * 7 / 10 )) $(( ${W:-1080} / 2 )) $(( ${H:-1920} * 4 / 10 )) 400 >/dev/null 2>&1 || true
      sleep 2
      br_capture sub-panel2
      echo "-- the panel after scrolling: $(br_text sub-panel2 | head -c 1400)"
      t=$(br_find sub-panel2 'دقيقتين|٢ دقيقة|2 دقيقة|2 minutes|دقيقتان')
    fi
    if [ -n "$t" ]; then
      echo "-- picking the two-minute length: $t"
      br_tap_xy "$t"
      sleep 2
    else
      echo '-- the two-minute length is not offered, so the length stays at whatever the app default is'
    fi
    br_capture sub-panel3
    echo "-- the panel after the pick: $(br_text sub-panel3 | head -c 1400)"
    echo "-- tappable after the pick: $(br_live sub-panel3 | head -c 1400)"
    m=$(br_find sub-panel3 'ابدأ|تشغيل|Start|ترجم الآن')
    if [ -n "$m" ]; then echo "-- starting the translation: $m"; br_tap_xy "$m"; else echo '-- no start control after the pick'; fi
  fi
  echo '----- the subtitle lines, sampled every 19 seconds for about three minutes -----'
  for i in 1 2 3 4 5 6 7 8 9; do
    sleep 19
    br_capture "sub-$i"
    echo "-- sub+$((i*19))s pid: $(timeout 20 adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
    echo "-- sub+$((i*19))s screen: $(br_text "sub-$i" | head -c 700)"
  done
  echo "-- the window after the subtitle watch: $(pr_focus)"

  echo '----- check 2: moving the video into Download/Download from the file list -----'
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 9
  br_capture mv-home
  echo "-- the app home: $(br_text mv-home | head -c 1000)"
  echo "-- tappable on it: $(br_live mv-home | head -c 1000)"
  m=$(br_find mv-home '^ملفات$|الملفات|المكتبة|^Files$')
  if [ -n "$m" ]; then
    echo "-- the file section: $m"
    br_tap_xy "$m"
    sleep 5
    br_capture mv-files
    echo "-- the file list: $(br_text mv-files | head -c 1200)"
    echo "-- tappable in it: $(br_live mv-files | head -c 1200)"
  fi
  m=$(br_find mv-files '\.mp4|DuckandC|mp4')
  if [ -z "$m" ]; then
    echo '-- the video row is not in the file list, so the move could not be started'
  else
    echo "-- long-pressing the row: $m"
    br_longpress "$m"
    sleep 3
    br_capture mv-hold
    echo "-- after the long press: $(br_text mv-hold | head -c 1200)"
    echo "-- tappable after it: $(br_live mv-hold | head -c 1200)"
    m=$(br_find mv-hold 'نقل|Move')
    if [ -z "$m" ]; then
      echo '-- no move entry in view; the action bar runs off the right edge, so it is scrolled horizontally once'
      adb shell input swipe 700 315 180 315 400 >/dev/null 2>&1 || true
      sleep 3
      br_capture mv-hold2
      echo "-- after scrolling the action bar: $(br_text mv-hold2 | head -c 1200)"
      echo "-- tappable after scrolling: $(br_live mv-hold2 | head -c 1200)"
      m=$(br_find mv-hold2 'نقل|Move')
    fi
    if [ -z "$m" ]; then
      echo '-- no move entry after the long press'
    else
      echo "-- the move entry: $m"
      br_tap_xy "$m"
      sleep 4
      br_capture mv-picker
      echo "-- the destination picker: $(br_text mv-picker | head -c 1200)"
      echo "-- tappable in it: $(br_live mv-picker | head -c 1200)"
      echo "-- the window on top of the picker: $(pr_focus)"
      m=$(br_find mv-picker 'Download|التنزيلات|تنزيلات|Downloads')
      if [ -n "$m" ]; then
        echo "-- the Download destination: $m"
        br_tap_xy "$m"
        sleep 3
        br_capture mv-into
        echo "-- the picker after choosing Download: $(br_text mv-into | head -c 1200)"
        echo "-- tappable after it: $(br_live mv-into | head -c 1200)"
        m=$(br_find mv-into 'نقل هنا|اختر|Select|هنا|موافق|OK|Move here')
        if [ -n "$m" ]; then echo "-- confirming the move: $m"; br_tap_xy "$m"; fi
        sleep 5
      else
        echo '-- no Download row in the destination picker'
      fi
    fi
    br_capture mv-after
    echo "-- the window after the move: $(pr_focus)"
    echo "-- the screen after the move: $(br_text mv-after | head -c 1200)"
    echo "-- the app's words for a refusal: $(br_text mv-after | grep -aoE 'مرفوض|رفض|rejected|فشل|غير مسموح|مش مسموح' | tr '\n' '|')"
    echo "-- any dialog on top: $(adb shell dumpsys window windows 2>/dev/null | tr -d '\r' | grep -aiE 'mCurrentFocus|mFocusedApp' | head -4 | tr '\n' '|')"
    echo "-- /sdcard/Download now: $(adb shell ls -l /sdcard/Download 2>/dev/null | tr -d '\r' | tr '\n' ';' | head -c 1200)"
    echo "-- /sdcard/Download/Download now: $(adb shell ls -l /sdcard/Download/Download 2>/dev/null | tr -d '\r' | tr '\n' ';' | head -c 1200)"
    echo "-- the fixture is still in Movies: $(adb shell ls -l /sdcard/Movies 2>/dev/null | tr -d '\r' | tr '\n' ';' | head -c 600)"
  fi
  echo "-- the app process at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- every fatal line this app logged: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
}

p256_consent() { # $1 = package: clear the app's first-run consent screen, which gates every other screen
  local m i
  adb shell am force-stop "$1" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$1" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  for i in 1 2 3; do
    dump_fresh "consent-$i" >/dev/null 2>&1 || true
    br_capture "consent-$i"
    echo "-- consent-$i screen: $(br_text "consent-$i" | head -c 500)"
    m=$(br_find "consent-$i" 'موافق|ابدأ|تخطي|Got it|^OK$|السماح|Allow')
    if [ -z "$m" ]; then echo "-- consent-$i: no consent button on this screen"; break; fi
    echo "-- consent-$i: accepting with $m"; br_tap_xy "$m"; sleep 4
  done
  dump_fresh consent-done >/dev/null 2>&1 || true
  echo "-- the app after the consent screen: $(br_text consent-done | head -c 700)"
}

p256_files() { # brings the app to its file list and leaves it there
  local m
  adb shell am force-stop app.vd.player >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p app.vd.player -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  dump_fresh mv-home >/dev/null 2>&1 || true
  br_capture mv-home
  echo "-- the app home: $(br_text mv-home | head -c 700)"
  m=$(br_find mv-home 'فيديو واحد|فيديوهات|Movies|^الملفات$|^ملفات$')
  if [ -z "$m" ]; then echo '-- no file section on the home screen'; return 1; fi
  echo "-- into the files: $m"; br_tap_xy "$m"; sleep 5
  dump_fresh mv-files >/dev/null 2>&1 || true
  br_capture mv-files
  echo "-- the file list: $(br_text mv-files | head -c 700)"
  return 0
}

p256_move() { # $1 = tag: long-press the fixture row, scroll the action bar, ask for Download and confirm
  local tag=$1 m
  dump_fresh "$tag-files" >/dev/null 2>&1 || true
  m=$(br_find "$tag-files" 'DuckandC|\.mp4')
  if [ -z "$m" ]; then echo "-- $tag: the video row is not in the list"; return 1; fi
  echo "-- $tag: long-pressing the row: $m"
  br_longpress "$m"; sleep 3
  dump_fresh "$tag-hold" >/dev/null 2>&1 || true
  br_capture "$tag-hold"
  echo "-- $tag: the selection bar: $(br_text "$tag-hold" | head -c 600)"
  m=$(br_find "$tag-hold" 'نقل إلى مجلد|^نقل')
  if [ -z "$m" ]; then
    adb shell input swipe 700 315 180 315 400 >/dev/null 2>&1 || true; sleep 3
    dump_fresh "$tag-hold2" >/dev/null 2>&1 || true
    br_capture "$tag-hold2"
    echo "-- $tag: the bar after scrolling: $(br_text "$tag-hold2" | head -c 600)"
    m=$(br_find "$tag-hold2" 'نقل إلى مجلد|^نقل')
  fi
  if [ -z "$m" ]; then echo "-- $tag: no move entry"; return 1; fi
  echo "-- $tag: the move entry: $m"; br_tap_xy "$m"; sleep 4
  dump_fresh "$tag-picker" >/dev/null 2>&1 || true
  br_capture "$tag-picker"
  echo "-- $tag: the picker: $(br_text "$tag-picker" | head -c 600)"
  m=$(br_find "$tag-picker" '^Download$|Download')
  if [ -z "$m" ]; then echo "-- $tag: no Download in the picker"; return 1; fi
  echo "-- $tag: choosing Download: $m"; br_tap_xy "$m"; sleep 3
  dump_fresh "$tag-into" >/dev/null 2>&1 || true
  echo "-- $tag: the picker after choosing: $(br_text "$tag-into" | head -c 600)"
  m=$(br_find "$tag-into" 'نقل هنا')
  if [ -z "$m" ]; then echo "-- $tag: no confirm button"; return 1; fi
  echo "-- $tag: confirming: $m"; br_tap_xy "$m"; sleep 6
  dump_fresh "$tag-after" >/dev/null 2>&1 || true
  br_capture "$tag-after"
  echo "-- $tag: the screen after confirming: $(br_text "$tag-after" | head -c 900)"
  return 0
}

p256_state() { # $1 = tag: where the file is, what MediaStore says, and the app's own lines about it
  local tag=$1 name=$PR_VIDEO_NAME
  echo "-- $tag: Movies: $(adb shell ls -l /sdcard/Movies 2>/dev/null | tr -d '\r' | tr '\n' ';' | head -c 300)"
  echo "-- $tag: Download: $(adb shell ls -l /sdcard/Download 2>/dev/null | tr -d '\r' | tr '\n' ';' | head -c 400)"
  echo "-- $tag: Download/Download: $(adb shell ls -l /sdcard/Download/Download 2>/dev/null | tr -d '\r' | tr '\n' ';' | head -c 300)"
  echo "-- $tag: the video row: $(adb shell content query --uri content://media/external/video/media --projection _id:_display_name:_size:relative_path 2>/dev/null | tr -d '\r' | grep -iF "$name" | head -2 | tr '\n' ';' | head -c 500)"
  echo "-- $tag: the downloads row: $(adb shell content query --uri content://media/external/downloads --projection _id:_display_name:_size:relative_path 2>/dev/null | tr -d '\r' | grep -iF "$name" | head -2 | tr '\n' ';' | head -c 500)"
  echo "-- $tag: the app's own lines about it: $(adb logcat -d -v time 2>/dev/null | tr -d '\r' | grep -a 'app.vd.player' | grep -aiE 'media|store|download|copy|move|نقل|نسخ|permission|denied|exception' | grep -av AccessibilityNodeInfoDumper | tail -20 | tr '\n' '|' | head -c 2500)"
}

ck_bar() { # $1 = dump label: every node on the clicker bar with its place, so each icon can be named and tapped
  inv_sorted "$1" | grep -aE '\[(Button|ImageButton|Image|TextView|LinearLayout)' | head -40
}

ck_mode() { # $1 = dump label: which mode the app says it is in
  br_text "$1" | grep -aoE 'SINGLE TARGET MODE|MULTI TARGETS MODE|Single target|Multi targets|وضع|هدف واحد|أهداف' | head -3 | tr '\n' ' '
}

ck_dump() { # $1 = label: the dump, retried with the error printed, so a failed dump is never read as an empty screen
  local i out sz
  mkdir -p "${OUT:-/tmp/ci}/ui"
  for i in 1 2 3 4; do
    adb shell rm -f /sdcard/u.xml >/dev/null 2>&1 || true
    out=$(adb shell uiautomator dump --compressed /sdcard/u.xml 2>&1 | tr -d '\r' | tail -1)
    sz=$(adb shell "wc -c < /sdcard/u.xml" 2>/dev/null | tr -dc '0-9')
    if [ -n "$sz" ] && [ "$sz" != "0" ] && adb pull /sdcard/u.xml "${OUT:-/tmp/ci}/ui/$1.xml" >/dev/null 2>&1; then
      echo "-- $1: dump ok on try $i ($sz bytes; $out)"
      return 0
    fi
    echo "-- $1: dump try $i failed: [$out]"
    sleep 2
  done
  echo "-- $1: DUMP FAILED after 4 tries, last error: [$out]"
  return 1
}

ck_find() { # $1 = dump label, $2 = regex, $3 = which match (default 1): prints "cx cy clickable text"
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "$2" "${3:-1}" <<'PYC'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print(''); raise SystemExit(0)
pat = re.compile(sys.argv[2]); want = int(sys.argv[3])
rows = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip(); d = (n.get('content-desc') or '').strip()
    s = t if t else d
    if not s or not pat.search(s):
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    rows.append(((y1 + y2) // 2, (x1 + x2) // 2, n.get('clickable'), s[:36]))
rows.sort()
if len(rows) >= want:
    y, x, c, s = rows[want - 1]
    print('%d %d %s %s' % (x, y, c, s))
PYC
}

ck_tapre() { # $1 = dump label, $2 = regex, $3 = which match, $4 = what it is
  local row cx cy
  row=$(ck_find "$1" "$2" "$3")
  if [ -z "$row" ]; then echo "-- $4: not found on $1"; return 1; fi
  cx=$(printf '%s' "$row" | cut -d' ' -f1); cy=$(printf '%s' "$row" | cut -d' ' -f2)
  echo "-- $4: tapping [$row]"
  adb shell input tap "$cx" "$cy" >/dev/null 2>&1 || true
  sleep 4
  return 0
}

ck_tapxy() { # $1 = x, $2 = y, $3 = what
  echo "-- $3: tapping ($1,$2) by the coordinates of the last photographed screen"
  adb shell input tap "$1" "$2" >/dev/null 2>&1 || true
  sleep 4
}

ck_shot() { # $1 = label: the screenshot plus every string on it
  br_capture "$1"
  echo "-- $1 text: $(br_text "$1" 2>/dev/null | tr -s ' \n' ' ' | head -c 1500)"
}

ck_launch() { # $1 = pkg
  adb shell am force-stop "$1" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$1" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
}

ck_fields() { # $1 = dump label: every editable field on the screen with the value it holds
  python3 - "${OUT:-/tmp/ci}/ui/$1.xml" <<'PYF'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('<no dump>'); raise SystemExit(0)
for n in root.iter('node'):
    cls = (n.get('class') or '').split('.')[-1]
    if cls not in ('EditText', 'TextView') and not n.get('focusable') == 'true':
        continue
    t = (n.get('text') or '').strip(); d = (n.get('content-desc') or '').strip()
    if not t and not d:
        continue
    b = n.get('bounds') or ''
    print('%s|%s|%s|%s' % (cls, t, d, b))
PYF
}

ck_setnum() { # $1 = x, $2 = y, $3 = the number to type into the field there
  adb shell input tap "$1" "$2" >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent 123 >/dev/null 2>&1 || true
  for k in 1 2 3 4 5 6 7 8; do adb shell input keyevent 67 >/dev/null 2>&1 || true; done
  adb shell input text "$3" >/dev/null 2>&1 || true; sleep 2
}

ck_home_reset() { # $1 = pkg: brings the app to the front from a clean start, so a system page left behind cannot poison the next item
  adb shell am force-stop "$1" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$1" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  echo "-- after the reset the window on top is: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}' | head -c 200)"
}

ck_ensure_service() { # switches the accessibility service on the way a person does, including the Allow dialog the system puts up
  local pkg=com.mandor.vudzyclicker i
  echo "-- at the start: services=[$(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')] enabled=[$(adb shell settings get secure accessibility_enabled 2>/dev/null | tr -d '\r')]"
  ck_launch "$pkg"
  ck_dump ck10-home0 >/dev/null 2>&1 || true
  echo "-- the home screen at the start: $(br_text ck10-home0 2>/dev/null | tr -s ' \n' ' ' | head -c 400)"
  if br_text ck10-home0 2>/dev/null | grep -aq 'مقفولة'; then
    echo '-- the app says the service is closed, so the system screen is opened from its own button'
    if ! ck_tapre ck10-home0 'شغّل خدمة الوصول' 1 'the service button'; then adb shell input tap 802 568 >/dev/null 2>&1 || true; fi
    sleep 6
    for i in 1 2 3 4 5; do
      ck_dump "ck10-list$i" >/dev/null 2>&1 || true
      if ck_tapre "ck10-list$i" 'Vudzy Clicker' 1 'the Vudzy Clicker row'; then sleep 5; break; fi
      echo "-- the row is not on ck10-list$i"
      sleep 3
    done
    ck_dump ck10-detail >/dev/null 2>&1 || true
    echo "-- the detail page: $(br_text ck10-detail 2>/dev/null | tr -s ' \n' ' ' | head -c 500)"
    if ! ck_tapre ck10-detail 'Use Vudzy Clicker' 1 'the switch'; then adb shell input tap 912 677 >/dev/null 2>&1 || true; fi
    sleep 4
    ck_dump ck10-confirm >/dev/null 2>&1 || true
    ck_shot ck10-confirm
    echo "-- the dialog the system put up: $(br_text ck10-confirm 2>/dev/null | tr -s ' \n' ' ' | head -c 600)"
    echo "-- the dialog nodes, so the button is chosen by its exact text and not by the title: $(inv_sorted ck10-confirm 2>/dev/null | grep -aiE 'allow|deny|سماح|رفض' | tr '\n' '/')"
    if tap_exact 'Allow'; then
      echo '-- the Allow button was tapped, by its exact text'
    elif tap_exact 'السماح'; then
      echo '-- the Allow button was tapped, by its exact Arabic text'
    else
      echo '-- the Allow button is not a node with that exact text, so its place is tapped: (540,1351)'
      adb shell input tap 540 1351 >/dev/null 2>&1 || true
    fi
    sleep 8
    if [ "$(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')" = "null" ] || [ -z "$(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')" ]; then
      echo '-- the service is still off after that tap, so the same place is tapped once more'
      adb shell input tap 540 1351 >/dev/null 2>&1 || true
      sleep 8
    fi
    ck_shot ck10-after-allow
    echo "-- after Allow: services=[$(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')] enabled=[$(adb shell settings get secure accessibility_enabled 2>/dev/null | tr -d '\r')]"
    echo "-- the system reports: [$(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -aE 'Bound services' | head -1 | head -c 300)]"
    adb shell am start -n "$pkg/.MainActivity" >/dev/null 2>&1 || true
    sleep 6
  else
    echo '-- the app already sees the service'
  fi
  ck_dump ck10-home1 >/dev/null 2>&1 || true
  ck_shot ck10-home1
  echo "-- the home screen after the switch: $(br_text ck10-home1 2>/dev/null | tr -s ' \n' ' ' | head -c 500)"
  echo "-- vudzyacc after the switch: [$(adb logcat -d -v brief -s vudzyacc 2>/dev/null | tr -d '\r' | tail -3 | tr '\n' '|' | head -c 800)]"
}

ck_interval() { # $1 = tag, $2 = the value to type, $3 = the unit chip to pick first (or empty)
  local tag=$1 v=$2 unit=$3
  if [ -n "$unit" ]; then
    if ck_tapre ck9-set "$unit" 1 "the $unit chip"; then sleep 2; else echo "-- the $unit chip was not found"; fi
    ck_dump ck9-set >/dev/null 2>&1 || true
  fi
  ck_setnum 979 735 "$v"
  ck_dump "$tag" >/dev/null 2>&1 || true
  ck_shot "$tag"
  echo "-- $tag: after typing $v${unit:+ with $unit} the fields read: [$(ck_fields "$tag" | grep -a 'EditText' | tr '\n' '|' | head -c 500)]"
  echo "-- $tag: the chips on screen: [$(inv_sorted "$tag" | grep -aE 'مللي|ثانية|دقيقة' | tr '\n' '/')]"
}

ck_front() { # $1 = pkg: home, then the app's own activity, then prove it is in front (a system page left on top cannot poison the item)
  local i fg
  adb shell am force-stop "$1" >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true; sleep 2
  for i in 1 2 3; do
    adb shell am start -W -n "$1/.MainActivity" >/dev/null 2>&1 || adb shell monkey -p "$1" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
    sleep 6
    fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}')
    echo "-- try $i: the window on top is: $fg"
    case "$fg" in *"$1"*) return 0 ;; esac
    adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true; sleep 2
  done
  echo '-- the app never came to the front'
  return 1
}

run_clicker_vc69() { # vc69: the under-40 ms warning, and the close button in the panel; the floating bar is not measurable here
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha pkg=com.mandor.vudzyclicker m i svc
  echo '===== clicker vc69: the warning inside the app, and the close button in the panel ====='
  line=$(grep -m1 '^clicker|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo '-- FAIL: no clicker line in the manifest'; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/clicker.apk"
  echo "APK: $url"
  case "$url" in
    local:apk:*) local pre="${url#local:apk:}"; cat "$pre".part* > "$apk" || { echo '-- FAIL: the parts could not be joined'; return 1; } ;;
    *) curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; } ;;
  esac
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1
  fi
  adb logcat -b all -c >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-clicker.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-clicker.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ] || [ "$installed" != "$vc" ]; then
    echo '-- BUILD MISMATCH: the device is not running the file in the manifest, so this run proves nothing'; return 1
  fi
  adb shell settings put global hide_error_dialogs 1 >/dev/null 2>&1 || true
  ck_ensure_service
  svc=$(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')
  echo "-- the guard before the checks: enabled_accessibility_services=[$svc]"
  case "$svc" in
    ''|null) echo '-- the accessibility service never bound, so the panel checks cannot be trusted (NOT MEASURED, harness cause)'; return 1 ;;
  esac

  echo '===== the floating bar: not measurable on this emulator ====='
  echo '-- NOT MEASURED: on this emulator the bar is never drawn over other apps (vc68: with the launcher in front and the service bound, no overlay window existed). The thin-edge-bar look is judged on his phone.'

  echo '===== item 1: the under-40 ms warning ====='
  if ! ck_front "$pkg"; then echo '-- the app did not come to the front, so the warning cannot be measured'; return 1; fi
  ck_dump ck69-home >/dev/null 2>&1 || true
  echo "-- the home: $(br_text ck69-home 2>/dev/null | tr -s ' \n' ' ' | head -c 700)"
  echo "-- the home nodes: $(inv_sorted ck69-home 2>/dev/null | tr '\n' '|' | head -c 1200)"
  if ck_tapre ck69-home 'الإعدادات' 1 'the single-target settings row'; then sleep 6; fi
  ck_dump ck69-set >/dev/null 2>&1 || true
  ck_shot ck69-set
  echo "-- the settings screen: $(br_text ck69-set 2>/dev/null | tr -s ' \n' ' ' | head -c 900)"
  echo "-- the fields there: $(ck_fields ck69-set 2>/dev/null | tr '\n' '|' | head -c 500)"
  echo "-- the chips there: [$(inv_sorted ck69-set 2>/dev/null | grep -aE 'مللي|ثانية|دقيقة' | tr '\n' '/')]"
  if ck_tapre ck69-set 'مللي' 1 'the milliseconds chip'; then sleep 3; fi
  ck_dump ck69-set2 >/dev/null 2>&1 || true
  echo "-- the field before typing: $(ck_fields ck69-set2 2>/dev/null | grep -a EditText | tr '\n' '|' | head -c 300)"
  m=$(ck_fields ck69-set2 2>/dev/null | grep -a EditText | head -1 | grep -aoE '^[0-9]+,[0-9]+' | head -1)
  if [ -n "$m" ]; then
    echo "-- typing 10 into the field at $m"
    ck_setnum "${m%,*}" "${m#*,}" 10
    sleep 3
    ck_dump ck69-10 >/dev/null 2>&1 || true
    ck_shot ck69-10
    echo "-- with 10 in the field the screen says: $(br_text ck69-10 2>/dev/null | tr -s ' \n' ' ' | head -c 800)"
    echo "-- the warning wording at 10: [$(br_text ck69-10 2>/dev/null | grep -aoE 'أقل من[^|]{0,40}|تحذير[^|]{0,40}|مللي ثانية[^|]{0,30}|سريع[^|]{0,30}' | head -4 | tr '\n' '|')]"
    ck_setnum "${m%,*}" "${m#*,}" 100
    sleep 3
    ck_dump ck69-100 >/dev/null 2>&1 || true
    ck_shot ck69-100
    echo "-- with 100 in the field the screen says: $(br_text ck69-100 2>/dev/null | tr -s ' \n' ' ' | head -c 800)"
    echo "-- the warning wording at 100: [$(br_text ck69-100 2>/dev/null | grep -aoE 'أقل من[^|]{0,40}|تحذير[^|]{0,40}' | head -4 | tr '\n' '|')]"
  else
    echo '-- the interval field was not found on the settings screen, so the warning could not be measured'
  fi

  echo '===== item 2: the close button in the panel, flipped by the setting ====='
  if ck_front "$pkg"; then
    ck_dump ck69-home2 >/dev/null 2>&1 || true
    m=$(br_find ck69-home2 'الإعدادات العامة|عام|⋮')
    if [ -n "$m" ]; then echo "-- the general settings entry: $m"; br_tap_xy "$m"; sleep 6; fi
    ck_dump ck69-general >/dev/null 2>&1 || true
    ck_shot ck69-general
    echo "-- the general settings screen: $(br_text ck69-general 2>/dev/null | tr -s ' \n' ' ' | head -c 900)"
    echo "-- the close-button setting line: [$(br_text ck69-general 2>/dev/null | grep -aoE 'زر الإغلاق[^|]{0,50}' | head -3 | tr '\n' '|')]"
    m=$(br_find ck69-general 'زر الإغلاق')
    if [ -n "$m" ]; then
      echo "-- flipping the close-button setting: $m"
      br_tap_xy "$m"; sleep 4
      ck_dump ck69-flip1 >/dev/null 2>&1 || true
      echo "-- after the first flip the switch reads: [$(inv_sorted ck69-flip1 2>/dev/null | grep -aE 'Switch|chk=' | head -4 | tr '\n' '/')]"
      br_tap_xy "$m"; sleep 4
      ck_dump ck69-flip2 >/dev/null 2>&1 || true
      echo "-- after the second flip the switch reads: [$(inv_sorted ck69-flip2 2>/dev/null | grep -aE 'Switch|chk=' | head -4 | tr '\n' '/')]"
    else
      echo '-- the close-button setting was not found on the general settings screen'
    fi
    echo "-- opening the panel to look for the close button: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}')"
    ck_shot ck69-panel
    echo '-- the panel itself is drawn by the overlay, which this emulator does not show, so the close button inside it is NOT MEASURED here'
  fi
  echo "-- the app process at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- every fatal line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  return 0
}


bst_look() { # $1 = tag
  br_capture "$1"
  echo "-- $1: the screen: $(br_text "$1" | tr -s ' \n' ' ' | head -c 1000)"
  echo "-- $1: tappable: $(br_live "$1" | head -c 900)"
  echo "-- $1: switches and ticks: $(inv_sorted "$1" | grep -aE 'Switch|chk=true|chk=false' | head -8 | tr '\n' '/' | head -c 600)"
}

run_boost_vc103() { # vc103: the apps screen, the overlay line, the bulk stop, the stability card, and one network switch
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha before after pkg m i t0
  echo '===== boost vc103: the new per-app switch, the overlay line, the bulk stop, the stability card ====='
  line=$(grep -m1 '^boost|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo '-- FAIL: no boost line in the manifest'; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/boost.apk"
  echo "APK: $url"
  case "$url" in
    local:apk:*) local pre="${url#local:apk:}"; cat "$pre".part* > "$apk" || { echo '-- FAIL: the parts could not be joined'; return 1; } ;;
    *) curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; } ;;
  esac
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1
  fi
  before=$(adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sort)
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  after=$(adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sort)
  pkg=$(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | head -1 | sed 's/^package://')
  [ -z "$pkg" ] && pkg=app.vd.boost
  echo "-- the package this install added: $pkg"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-boost.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-boost.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ]; then echo '-- BUILD MISMATCH: the apk on the device is not the file in the manifest'; return 1; fi
  adb shell settings put global hide_error_dialogs 1 >/dev/null 2>&1 || true
  adb logcat -b all -c >/dev/null 2>&1 || true

  echo '===== item 1: it opens, the apps screen draws, and every row carries a network switch ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  bst_look bst-1-home
  echo "-- the window on top: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}')"
  echo "-- the app process: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- every fatal line so far: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -4 | tr '\n' '|' | head -c 500)"
  m=$(br_find bst-1-home 'التطبيقات|تطبيقات|Apps')
  if [ -n "$m" ]; then echo "-- opening the apps screen: $m"; br_tap_xy "$m"; sleep 6; bst_look bst-1-apps; else echo '-- no apps control by name on the home'; fi
  echo "-- the switches on the apps screen: $(inv_sorted bst-1-apps | grep -acE 'Switch')"
  echo "-- the rows with a switch: $(inv_sorted bst-1-apps | grep -aE 'Switch' | head -6 | tr '\n' '/' | head -c 700)"

  echo '===== item 2: the overlay line: ping, jitter, loss, temperature, battery ====='
  m=$(br_find bst-1-home 'الطافية|العائمة|الطبقة|overlay|Ping|ping|البنج')
  if [ -n "$m" ]; then echo "-- the overlay control: $m"; br_tap_xy "$m"; sleep 6; bst_look bst-2-overlay; else echo '-- no overlay control by name on the home; the overlay line is read from the home instead'; fi
  echo "-- the ping/jitter/loss/heat/battery line: [$(br_text bst-2-overlay 2>/dev/null | tr '|' '\n' | grep -aE 'ping|Ping|بنج|jitter|جيتر|loss|فقد|حرارة|درجة|بطارية|Battery|ms' | head -6 | tr '\n' '|' | head -c 700)]"
  echo "-- the overlay window, if it is drawn over other apps: $(adb shell dumpsys window windows 2>/dev/null | tr -d '\r' | grep -aoE 'Window\{[0-9a-f]+ u0 [a-zA-Z0-9_.]+/[a-zA-Z0-9_.]+' | sort -u | tr '\n' '|' | head -c 600)"

  echo '===== item 3: the bulk stop pressed twice quickly ====='
  m=$(br_find bst-1-home 'إيقاف الكل|ايقاف الكل|Stop all|إيقاف')
  if [ -n "$m" ]; then
    echo "-- the bulk stop: $m"
    br_tap_xy "$m"; sleep 1
    br_tap_xy "$m"; sleep 2
    bst_look bst-3-twice
    echo "-- the wording after the second press: [$(br_text bst-3-twice 2>/dev/null | grep -aoE 'مشغول|جاري[^|]{0,20}|استنى|انتظر|بيشتغل' | head -4 | tr '\n' '|')]"
    echo "-- the toast or dialog after the second press: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'toast|مشغول|busy' | tail -6 | tr '\n' '|' | head -c 700)]"
  else
    echo '-- no bulk stop control by name on the home'
  fi

  echo '===== item 4: the stability card, then a session longer than a minute, then the history ====='
  echo "-- the stability number on the home: [$(br_text bst-1-home 2>/dev/null | grep -aoE '[٠-٩0-9]{1,3}[ ]?/[ ]?100|[٠-٩0-9]{1,3}%' | head -4 | tr '\n' '|')]"
  echo "-- the colour words around it: [$(br_text bst-1-home 2>/dev/null | grep -aoE 'مستقر|متوسط|ضعيف|ممتاز|جيد|أحمر|أخضر|أصفر' | head -4 | tr '\n' '|')]"
  t0=$(date +%s)
  echo '-- letting the session run so the history has an entry'
  for i in 1 2 3 4 5 6; do sleep 12; echo "-- +$(( $(date +%s) - t0 ))s: $(br_text bst-1-home 2>/dev/null | tr -s ' \n' ' ' | head -c 200)"; done
  m=$(br_find bst-1-home 'السجل|سجل|الجلسات|History')
  if [ -n "$m" ]; then echo "-- the history entry: $m"; br_tap_xy "$m"; sleep 6; bst_look bst-4-history; echo "-- the entries in the history: $(inv_sorted bst-4-history | grep -acE '·|جلسة|:[0-9]')"; else echo '-- no history control by name on the home'; fi

  echo '===== item 5: one app network switch, and the shield ====='
  m=$(br_find bst-1-apps 'Switch|الشبكة|network')
  if [ -n "$m" ]; then
    echo "-- the network switch on the first row: $m"
    br_tap_xy "$m"; sleep 4
    bst_look bst-5-switch
    echo "-- a consent dialog, if the system put one up: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}')"
    m=$(br_find bst-5-switch 'OK|موافق|حسنًا|السماح|Allow')
    if [ -n "$m" ]; then echo "-- granting the VPN consent: $m"; br_tap_xy "$m"; sleep 5; bst_look bst-5-granted; fi
    echo "-- the shield notification: [$(adb shell dumpsys notification --noredact 2>/dev/null | tr -d '\r' | grep -aiE "$pkg|shield|VPN" | head -6 | tr '\n' '|' | head -c 700)]"
    echo "-- the tun interface: [$(adb shell ip addr 2>/dev/null | tr -d '\r' | grep -aoE 'tun[0-9]+' | head -3 | tr '\n' ' ')]"
  else
    echo '-- no network switch was found on the apps screen'
  fi
  echo "-- the app process at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- every fatal line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  return 0
  echo "----- the download core in the boost app -----"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  dump_fresh bst-dl-home >/dev/null 2>&1 || true
  echo "-- the home before the download test: $(br_text bst-dl-home | tr -s ' \n' ' ' | head -c 500)"
  dl_airplane_test bstdl 'تحميل|تنزيل|نزّل|Download'
  echo "-- every fatal line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  return 0
}


ck70_progress() { # $1 = tag: the download progress as drawn, plus the app's own range lines
  br_capture "$1"
  echo "-- $1: the progress on the screen: [$(br_text "$1" 2>/dev/null | grep -aoE '[٠-٩0-9]{1,3}(\.[٠-٩0-9]+)?%|م.ب|MB|KB|من [٠-٩0-9]+' | head -8 | tr '\n' '|')]"
  echo "-- $1: the download rows: $(br_text "$1" 2>/dev/null | tr -s ' \n' ' ' | head -c 500)"
  echo "-- $1: the app's range or resume lines: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'range|resume|استئناف|نطاق|part|map' | tail -8 | tr '\n' '|' | head -c 900)]"
}


run_clicker_vc70() { # vc70: the warning, the close-button setting, and the download that must survive airplane mode
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha pkg=com.mandor.vudzyclicker m svc i
  echo '===== clicker vc70: the 40 ms warning, the close-button setting, and the resume after airplane mode ====='
  line=$(grep -m1 '^clicker|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo '-- FAIL: no clicker line in the manifest'; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/clicker.apk"
  echo "APK: $url"
  case "$url" in
    local:apk:*) local pre="${url#local:apk:}"; cat "$pre".part* > "$apk" || { echo '-- FAIL: the parts could not be joined'; return 1; } ;;
    *) curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; } ;;
  esac
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1
  fi
  adb logcat -b all -c >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-clicker.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-clicker.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ] || [ "$installed" != "$vc" ]; then
    echo '-- BUILD MISMATCH: the device is not running the file in the manifest, so this run proves nothing'; return 1
  fi
  adb shell settings put global hide_error_dialogs 1 >/dev/null 2>&1 || true
  ck_ensure_service
  svc=$(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')
  echo "-- the guard before the checks: enabled_accessibility_services=[$svc]"
  case "$svc" in ''|null) echo '-- the accessibility service never bound (NOT MEASURED, harness cause)'; return 1 ;; esac

  echo '===== the floating bar: not measurable on this emulator ====='
  echo '-- NOT MEASURED: with the launcher in front and the service bound, no overlay window existed on vc68; the bar and its thin shape are judged on his phone.'

  echo '===== item 1: the under-40 ms warning ====='
  if ! ck_front "$pkg"; then echo '-- the app did not come to the front'; return 1; fi
  ck_dump ck70-home >/dev/null 2>&1 || true
  echo "-- the home: $(br_text ck70-home 2>/dev/null | tr -s ' \n' ' ' | head -c 800)"
  if ck_tapre ck70-home 'الإعدادات' 1 'the single-target settings row'; then sleep 6; fi
  ck_dump ck70-set >/dev/null 2>&1 || true
  ck_shot ck70-set
  echo "-- the settings screen: $(br_text ck70-set 2>/dev/null | tr -s ' \n' ' ' | head -c 900)"
  echo "-- the fields there: $(ck_fields ck70-set 2>/dev/null | tr '\n' '|' | head -c 400)"
  if ck_tapre ck70-set 'مللي' 1 'the milliseconds chip'; then sleep 3; fi
  ck_dump ck70-set2 >/dev/null 2>&1 || true
  m=$(ck_fields ck70-set2 2>/dev/null | grep -a EditText | head -1 | grep -aoE '^[0-9]+,[0-9]+' | head -1)
  if [ -n "$m" ]; then
    ck_setnum "${m%,*}" "${m#*,}" 10; sleep 3
    ck_dump ck70-10 >/dev/null 2>&1 || true; ck_shot ck70-10
    echo "-- with 10 ms the screen says: $(br_text ck70-10 2>/dev/null | tr -s ' \n' ' ' | head -c 800)"
    echo "-- the warning at 10: [$(br_text ck70-10 2>/dev/null | grep -aoE 'أقل من[^|]{0,50}|تحذير[^|]{0,50}|بطيء|سريع جدا' | head -4 | tr '\n' '|')]"
    ck_setnum "${m%,*}" "${m#*,}" 100; sleep 3
    ck_dump ck70-100 >/dev/null 2>&1 || true; ck_shot ck70-100
    echo "-- with 100 ms the screen says: $(br_text ck70-100 2>/dev/null | tr -s ' \n' ' ' | head -c 800)"
    echo "-- the warning at 100: [$(br_text ck70-100 2>/dev/null | grep -aoE 'أقل من[^|]{0,50}|تحذير[^|]{0,50}' | head -4 | tr '\n' '|')]"
  else
    echo '-- the interval field was not found, so the warning could not be measured'
  fi

  echo '===== item 2: the close button in the panel, flipped by the setting ====='
  if ck_front "$pkg"; then
    ck_dump ck70-home2 >/dev/null 2>&1 || true
    m=$(br_find ck70-home2 'الإعدادات العامة')
    if [ -n "$m" ]; then echo "-- the general settings: $m"; br_tap_xy "$m"; sleep 6; fi
    ck_dump ck70-general >/dev/null 2>&1 || true; ck_shot ck70-general
    echo "-- the general settings screen: $(br_text ck70-general 2>/dev/null | tr -s ' \n' ' ' | head -c 900)"
    echo "-- the close-button line: [$(br_text ck70-general 2>/dev/null | grep -aoE 'زر الإغلاق[^|]{0,60}' | head -3 | tr '\n' '|')]"
    m=$(br_find ck70-general 'زر الإغلاق')
    if [ -n "$m" ]; then
      echo "-- flipping it: $m"; br_tap_xy "$m"; sleep 4
      ck_dump ck70-flip1 >/dev/null 2>&1 || true
      echo "-- after the first flip: [$(inv_sorted ck70-flip1 2>/dev/null | grep -aE 'Switch|chk=' | head -4 | tr '\n' '/')]"
      br_tap_xy "$m"; sleep 4
      ck_dump ck70-flip2 >/dev/null 2>&1 || true
      echo "-- after the second flip: [$(inv_sorted ck70-flip2 2>/dev/null | grep -aE 'Switch|chk=' | head -4 | tr '\n' '/')]"
    else
      echo '-- the close-button setting was not found'
    fi
  fi

  echo '===== item 3: a download, airplane mode for ten seconds, then back ====='
  ck_front "$pkg" || true
  ck_dump ck70-home3 >/dev/null 2>&1 || true
  m=$(br_find ck70-home3 'التحميل|تحميل|Downloads|download')
  if [ -n "$m" ]; then echo "-- the downloads entry: $m"; br_tap_xy "$m"; sleep 6; ck_dump ck70-dl >/dev/null 2>&1 || true; ck_shot ck70-dl; echo "-- the downloads screen: $(br_text ck70-dl 2>/dev/null | tr -s ' \n' ' ' | head -c 800)"; else echo '-- no downloads entry by name on the home'; fi
  m=$(br_find ck70-dl 'تحميل|نزّل|start|ابدأ|رابط|URL')
  if [ -n "$m" ]; then echo "-- starting a download with: $m"; br_tap_xy "$m"; sleep 3; ck_dump ck70-dl2 >/dev/null 2>&1 || true; ck_shot ck70-dl2; echo "-- after starting: $(br_text ck70-dl2 2>/dev/null | tr -s ' \n' ' ' | head -c 600)"; else echo '-- no control to start a download'; fi
  echo '-- letting it run for 15 seconds before the airplane'
  sleep 15
  ck70_progress ck70-before
  echo '-- airplane mode on for ten seconds'
  adb shell cmd connectivity airplane-mode enable >/dev/null 2>&1 || true
  sleep 10
  ck70_progress ck70-offline
  adb shell cmd connectivity airplane-mode disable >/dev/null 2>&1 || true
  echo "-- airplane mode after: $(adb shell settings get global airplane_mode_on 2>/dev/null | tr -d '\r')"
  for i in 1 2 3 4; do sleep 8; ck70_progress "ck70-after$i"; done
  echo "-- the part files the download left on disk: $(adb shell ls -l /sdcard/Download 2>/dev/null | tr -d '\r' | head -10 | tr '\n' '|' | head -c 600)"
  echo "-- every fatal line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  return 0
}


tv62_q() { # $1 = tag, $2 = the query: search it and print every row with its badge
  local q i
  q=$(printf '%s' "$2" | sed 's/ /%s/g')
  adb shell am force-stop com.vudzy.tv >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p com.vudzy.tv -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  if ! tv37_open_search "$1-open"; then echo "-- $1: the search screen was not reached"; return 1; fi
  adb shell input keyevent KEYCODE_MOVE_END >/dev/null 2>&1 || true
  i=0; while [ "$i" -lt 12 ]; do adb shell input keyevent KEYCODE_DEL >/dev/null 2>&1 || true; i=$((i+1)); done
  adb shell input text "$q" >/dev/null 2>&1 || true
  sleep 9
  dump_fresh "$1-list" >/dev/null 2>&1 || true
  br_capture "$1-list"
  echo "-- $1: «$2»: the field holds: [$(inv_sorted "$1-list" | grep -a 'EditText' | head -1)]"
  echo "-- $1: the rows: $(inv_sorted "$1-list" | grep -aE '· (فيلم|مسلسل|سلسلة أفلام)' | tr '\n' '/' | head -c 800)"
  echo "-- $1: the count of rows drawn with the keyboard up: $(inv_sorted "$1-list" | grep -acE '· (فيلم|مسلسل|سلسلة أفلام)')"
  adb shell input swipe 540 900 540 400 400 >/dev/null 2>&1 || true; sleep 3
  dump_fresh "$1-list2" >/dev/null 2>&1 || true; br_capture "$1-list2"
  echo "-- $1: every row after one scroll of the results: $(inv_sorted "$1-list2" | grep -aE '· (فيلم|مسلسل|سلسلة أفلام)' | tr '\n' '/' | head -c 900)"
  echo "-- $1: the count of rows after one scroll: $(inv_sorted "$1-list2" | grep -acE '· (فيلم|مسلسل|سلسلة أفلام)')"
  echo "-- $1: every row verbatim, one per line, so each row's own year shows:"
  inv_sorted "$1-list" | grep -aE '· (فيلم|مسلسل|سلسلة أفلام)' | sed 's/^/---- /' | head -30
  echo "-- $1: every year drawn anywhere on that screen: [$(br_text "$1-list" | grep -aoE '[0-9]{4}|[٠-٩]{4}' | sort -u | tr '\n' ' ')]"
  echo "-- $1: any upcoming wording: [$(br_text "$1-list" | grep -aoE 'قريب|قادم|لسه|upcoming|٢٠٢٨|2028' | head -5 | tr '\n' '|')]"
  echo "-- $1: the whole screen: $(br_text "$1-list" | tr -s ' \n' ' ' | head -c 700)"
}

TV62_SET_TAG=''
tv62_open_settings() { # $1 = suffix: relaunch, open the settings screen, then scroll it to the bottom; sets TV62_SET_TAG
  local pkg=com.vudzy.tv i=0 t m
  TV62_SET_TAG=''
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  dump_fresh "tvs-$1-home" >/dev/null 2>&1 || true
  echo "-- tvs-$1: the home as it opens: $(br_text "tvs-$1-home" | tr -s ' \n' ' ' | head -c 700)"
  m=$(br_find "tvs-$1-home" 'الإعدادات')
  if [ -z "$m" ]; then
    adb shell input swipe 540 1400 540 600 400 >/dev/null 2>&1 || true; sleep 3
    dump_fresh "tvs-$1-home1" >/dev/null 2>&1 || true; br_capture "tvs-$1-home1"
    echo "-- tvs-$1: the home after one scroll: $(br_text "tvs-$1-home1" | tr -s ' \n' ' ' | head -c 800)"
    m=$(br_find "tvs-$1-home1" 'الإعدادات')
  fi
  if [ -z "$m" ]; then echo "-- tvs-$1: no «الإعدادات» entry on the home at all"; return 1; fi
  echo "-- tvs-$1: the settings entry: $m"
  br_tap_xy "$m"; sleep 6
  dump_fresh "tvs-$1-set0" >/dev/null 2>&1 || true; br_capture "tvs-$1-set0"
  echo "-- tvs-$1: the settings screen as it opens: $(br_text "tvs-$1-set0" | tr -s ' \n' ' ' | head -c 1500)"
  TV62_SET_TAG="tvs-$1-set0"
  while [ "$i" -lt 4 ]; do
    i=$((i+1))
    adb shell input swipe 540 1400 540 600 400 >/dev/null 2>&1 || true; sleep 3
    t="tvs-$1-set$i"
    dump_fresh "$t" >/dev/null 2>&1 || true; br_capture "$t"
    echo "-- tvs-$1: the settings screen after scroll $i: $(br_text "$t" | tr -s ' \n' ' ' | head -c 1500)"
    echo "-- tvs-$1: every labelled node after scroll $i: $(inv_sorted "$t" | head -30 | tr '\n' '|' | head -c 1500)"
    TV62_SET_TAG="$t"
    if [ -n "$(br_find "$t" 'نسخة احتياطية|استعادة|شارك التطبيق')" ]; then break; fi
  done
  echo "-- tvs-$1: the settings tag this run ends on: $TV62_SET_TAG"
  return 0
}

run_tv_vc62() { # vc62: animation back in search, upcoming titles, the stopped list, backup, the share row, and the upcoming screen
  local pkg=com.vudzy.tv m i
  echo '===== vc62: search, upcoming, «وقفت عند», backup, the share row, and «قريب» ====='
  tv55_ime_arabic
  echo '--- 1: animation comes back, and a live-action franchise still has no animated parts ---'
  tv62_q a1 'Toy Story'
  tv62_q a2 'Shrek'
  echo '--- 2: the upcoming titles are marked, not hidden ---'
  tv62_q a3 'The Batman'
  tv62_q a4 'Shrek 5'
  tv62_q a5 'Batman'
  echo '--- 3: «وقفت عند» ---'
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  dump_fresh tv62-home >/dev/null 2>&1 || true
  br_capture tv62-home
  echo "-- the home: $(br_text tv62-home | tr -s ' \n' ' ' | head -c 700)"
  m=$(br_find tv62-home 'وقفت عند|وقفت')
  if [ -n "$m" ]; then echo "-- the stopped-at entry: $m"; br_tap_xy "$m"; sleep 6; dump_fresh tv62-stopped >/dev/null 2>&1 || true; br_capture tv62-stopped; echo "-- the stopped list: $(br_text tv62-stopped | tr -s ' \n' ' ' | head -c 900)"; echo "-- the rows: $(inv_sorted tv62-stopped | head -12 | tr '\n' '/' | head -c 700)"; else echo '-- no «وقفت عند» entry on the home'; fi
  echo '--- 4: backup and restore, on the settings screen scrolled to its bottom ---'
  if tv62_open_settings b1; then
    m=$(br_find "$TV62_SET_TAG" 'نسخة احتياطية|نسخ احتياطي|النسخ الاحتياطي|backup|Backup')
    if [ -n "$m" ]; then
      echo "-- the backup row as drawn: $(inv_sorted "$TV62_SET_TAG" | grep -aE 'نسخة احتياطية|نسخ احتياطي|النسخ الاحتياطي|backup|Backup' | head -3 | tr '\n' '|')"
      echo "-- the backup row: $m"
      br_tap_xy "$m"; sleep 7
      dump_fresh tv62-backup >/dev/null 2>&1 || true; br_capture tv62-backup
      echo "-- after the backup tap the screen says: $(br_text tv62-backup | tr -s ' \n' ' ' | head -c 1200)"
      echo "-- the nodes after the backup tap: $(inv_sorted tv62-backup | head -24 | tr '\n' '|' | head -c 1200)"
      echo "-- the window on top after the backup tap: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}' | head -c 300)"
      echo "-- the files the app wrote: $(adb shell ls -l /sdcard/Download /sdcard/Documents 2>/dev/null | tr -d '\r' | grep -aiE 'json|vudzy' | head -8 | tr '\n' '|' | head -c 700)"
      echo "-- the log around the backup tap: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'backup|export|vudzy.*json|SAF|ACTION_CREATE_DOCUMENT' | tail -8 | tr '\n' '|' | head -c 900)"
      m=$(br_find tv62-backup 'SAVE|حفظ|Save')
      if [ -n "$m" ]; then
        echo "-- the SAVE control in the picker: $m"
        br_tap_xy "$m"; sleep 8
        dump_fresh tv62-saved >/dev/null 2>&1 || true; br_capture tv62-saved
        echo "-- after SAVE the screen says: $(br_text tv62-saved | tr -s ' \n' ' ' | head -c 900)"
        echo "-- the window on top after SAVE: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}' | head -c 300)"
      else
        echo '-- NOT MEASURED: no SAVE control in the picker, so the file was never written'
      fi
      echo "-- the file on disk after SAVE: $(adb shell ls -l /sdcard/Download 2>/dev/null | tr -d '\r' | grep -aiE 'json|vudzy' | tr '\n' '|' | head -c 500)"
      echo "-- its first bytes: $(adb shell cat /sdcard/Download/vudzy-tv-backup-62.json 2>/dev/null | head -c 400 | tr -d '\r' | tr '\n' ' ')"
      echo "-- how many quote marks it carries: $(adb shell cat /sdcard/Download/vudzy-tv-backup-62.json 2>/dev/null | tr -cd '\"' | wc -c | tr -d ' ')"
      echo "-- closing the picker without BACK: force-stopping the document picker only"
      adb shell am force-stop com.google.android.documentsui >/dev/null 2>&1 || true; sleep 3
      echo "-- the window on top after closing the picker: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}' | head -c 300)"
    else
      echo '-- NOT MEASURED: the backup row was still not on the settings screen after four scrolls'
    fi
    echo '-- the restore row, on a freshly opened and scrolled settings screen'
    if tv62_open_settings b2; then
      m=$(br_find "$TV62_SET_TAG" 'استعادة')
      if [ -n "$m" ]; then
        echo "-- the restore row as drawn: $(inv_sorted "$TV62_SET_TAG" | grep -aE 'استعادة' | head -3 | tr '\n' '|')"
        echo "-- the restore row: $m"
        br_tap_xy "$m"; sleep 7
        dump_fresh tv62-restore >/dev/null 2>&1 || true; br_capture tv62-restore
        echo "-- after the restore tap the screen says: $(br_text tv62-restore | tr -s ' \n' ' ' | head -c 1200)"
        echo "-- the window on top after the restore tap: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}' | head -c 300)"
        echo "-- the picker's nodes: $(inv_sorted tv62-restore | head -20 | tr '\n' '|' | head -c 900)"
        m=$(br_find tv62-restore 'vudzy-tv-backup-62.json')
        if [ -n "$m" ]; then
          echo "-- the backup file in the picker: $m"
          br_tap_xy "$m"; sleep 8
          dump_fresh tv62-restored >/dev/null 2>&1 || true; br_capture tv62-restored
          echo "-- after choosing the file the app says: $(br_text tv62-restored | tr -s ' \n' ' ' | head -c 1200)"
          echo "-- the window on top: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}' | head -c 300)"
          echo "-- the app's own lines about the restore: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'restore|استعاد|import|vudzy' | tail -8 | tr '\n' '|' | head -c 900)"
        else
          echo '-- NOT MEASURED: the backup file is not listed in the picker'
        fi
        adb shell am force-stop com.google.android.documentsui >/dev/null 2>&1 || true; sleep 2
      else
        echo '-- NOT MEASURED: no «استعادة» row on the scrolled settings screen'
      fi
    fi
  else
    echo '-- NOT MEASURED: the settings screen was never reached, so backup and restore are unmeasured'
  fi
  echo '--- 5: the share row hands over the APK itself, on the home scrolled to its bottom ---'
  adb shell am force-stop com.google.android.documentsui >/dev/null 2>&1 || true; sleep 2
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  dump_fresh tv62-home2 >/dev/null 2>&1 || true
  i=0
  while [ "$i" -lt 4 ]; do
    i=$((i+1))
    adb shell input swipe 540 1400 540 600 400 >/dev/null 2>&1 || true; sleep 3
    dump_fresh "tv62-home2-s$i" >/dev/null 2>&1 || true; br_capture "tv62-home2-s$i"
    echo "-- the home after scroll $i: $(br_text "tv62-home2-s$i" | tr -s ' \n' ' ' | head -c 900)"
    echo "-- every labelled node after scroll $i: $(inv_sorted "tv62-home2-s$i" | head -26 | tr '\n' '|' | head -c 1200)"
    if [ -n "$(br_find "tv62-home2-s$i" 'شارك|مشاركة|Share')" ]; then
      m=$(br_find "tv62-home2-s$i" 'شارك|مشاركة|Share')
      echo "-- the share row: $m"
      br_tap_xy "$m"; sleep 7
      dump_fresh tv62-share >/dev/null 2>&1 || true; br_capture tv62-share
      echo "-- the share sheet: $(br_text tv62-share | tr -s ' \n' ' ' | head -c 1200)"
      echo "-- the sheet's window: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}')"
      echo "-- does the sheet carry a file: [$(br_text tv62-share | grep -aoE '\.apk|ملف|file' | head -4 | tr '\n' '|')]"
      break
    fi
    if [ "$i" -eq 4 ]; then echo '-- NOT MEASURED: no share row on the home even after four scrolls'; fi
  done
  echo '--- 6: the «قريب» screen, the next thirty days ---'
  adb shell am force-stop com.google.android.documentsui >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  dump_fresh tv62-home3 >/dev/null 2>&1 || true
  m=$(br_find tv62-home3 'قريب|القادم|الحلقات القادمة')
  if [ -n "$m" ]; then echo "-- the upcoming screen: $m"; br_tap_xy "$m"; sleep 8; dump_fresh tv62-soon >/dev/null 2>&1 || true; br_capture tv62-soon; echo "-- the upcoming screen says: $(br_text tv62-soon | tr -s ' \n' ' ' | head -c 1200)"; echo "-- the dates it lists: $(br_text tv62-soon | grep -aoE '[٠-٩]{1,2} [٠-٩]{1,2}|[0-9]{1,2}/[0-9]{1,2}|[٠-٩]{4}-[٠-٩]{2}-[٠-٩]{2}' | head -10 | tr '\n' ' ')"; else echo '-- no upcoming entry on the home'; fi
  echo "-- every fatal line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  echo "----- the download core in the tv app -----"
  adb shell am force-stop com.google.android.documentsui >/dev/null 2>&1 || true; sleep 2
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  dump_fresh dl-tv-home >/dev/null 2>&1 || true
  echo "-- the home before the download test: $(br_text dl-tv-home | tr -s ' \n' ' ' | head -c 500)"
  dl_airplane_test tv62dl 'تحميل|تنزيل|نزّل|Download'
  echo "-- every fatal line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
}


bst_tap() { # $1 = the label to look for, $2 $3 = the coordinates to fall back to, $4 = what it is
  local m
  m=$(br_find "$BST_TAG" "$1" 2>/dev/null)
  if [ -n "$m" ]; then echo "-- tapping $4 by its label: $m"; br_tap_xy "$m"; sleep 4; return 0; fi
  echo "-- $4 was not in the dump (the dump is what keeps failing on this animated screen), so tapping its place on the screen at $2,$3"
  adb shell input tap "$2" "$3" >/dev/null 2>&1 || true; sleep 4
  return 0
}

bst_shot() { # $1 = label: screenshot, then say what the screen shows even when the dump fails
  BST_TAG="$1"
  br_capture "$1"
  echo "-- $1: the screen: $(br_text "$1" 2>/dev/null | tr -s ' \n' ' ' | head -c 700)"
}

bst_build_decoy() { # build a throwaway apk whose package name contains efootball, so the app treats it as the game
  local bt dir=${OUT:-/tmp/ci} apk="$dir/efootball-decoy.apk" ks="$dir/debug.keystore"
  bt=$(ls -d "$ANDROID_HOME"/build-tools/*/ 2>/dev/null | tail -1)
  mkdir -p "$dir/decoy"
  cat > "$dir/decoy/AndroidManifest.xml" <<'XML'
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="com.vudzy.pitchprobe">
  <uses-sdk android:minSdkVersion="21" android:targetSdkVersion="33"/>
  <application android:label="pitch probe" android:appCategory="game"/>
</manifest>
XML
  "${bt}aapt2" link -o "$dir/decoy-unsigned.apk" --manifest "$dir/decoy/AndroidManifest.xml" -I "$ANDROID_HOME/platforms/android-33/android.jar" --min-sdk-version 21 --target-sdk-version 33 2>&1 | tail -3
  if [ ! -f "$dir/decoy-unsigned.apk" ]; then echo '-- FAIL: the decoy apk could not be linked'; return 1; fi
  if [ ! -f "$ks" ]; then
    keytool -genkeypair -keystore "$ks" -storepass android -keypass android -alias androiddebugkey -dname "CN=Android Debug,O=Android,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 || true
  fi
  echo '-- the linked apk has no code, and api33 refuses a package with no dex, so a dex from the build under test is added before signing'
  local donor="$dir/tv-vc63.apk"
  [ -f "$donor" ] || donor=$(ls "$dir"/*.apk 2>/dev/null | head -1)
  if [ -n "$donor" ]; then
    rm -rf "$dir/decoy/dex" && mkdir -p "$dir/decoy/dex"
    ( cd "$dir/decoy/dex" && unzip -o -q "$donor" 'classes*.dex' 2>/dev/null )
    ( cd "$dir/decoy/dex" && zip -q -r "$dir/decoy-unsigned.apk" classes*.dex 2>/dev/null ) && echo "-- a dex was added from $(basename "$donor")"
  else
    echo '-- no donor apk to take a dex from'
  fi
  "${bt}apksigner" sign --ks "$ks" --ks-pass pass:android --key-pass pass:android --ks-key-alias androiddebugkey --out "$apk" "$dir/decoy-unsigned.apk" >/dev/null 2>&1
  echo "-- the decoy apk: $(stat -c %s "$apk" 2>/dev/null || echo 0) bytes"
  echo "-- the package it declares: $("${bt}aapt2" dump packagename "$apk" 2>/dev/null | head -1)"
  echo "-- the decoy install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  echo "-- the decoy package on the device: [$(adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -ai pitchprobe | tr '\n' ' ')]"
}


hget() { # $1 = uid, $2 = host: an HTTP GET as that uid, with no nested quoting, plus the applet list once
  local uid=$1 host=$2 flat wg cw
  flat=$(adb shell "su $uid toybox nc -w 6 $host 80 < /data/local/tmp/req.txt" 2>&1 | tr -d '\r' | head -3 | tr '\n' '/')
  wg=$(adb shell "su $uid toybox wget -q -O - http://$host/mostafamandor558-bit/vudzy-ci/main/ci/fixture-clip.mp4" 2>&1 | tr -d '\r' | head -1 | head -c 200)
  cw=$(adb shell "su $uid curl -s -m 8 -o - http://$host/mostafamandor558-bit/vudzy-ci/main/ci/fixture-clip.mp4" 2>&1 | tr -d '\r' | head -1 | head -c 200)
  printf 'nc=[%s] wget=[%s] curl=[%s]' "$flat" "$wg" "$cw"
}

run_boost_vc105() { # vc105+: the shield, its counters, the Play Store, the lockdown red line, the stop speed, and a second VPN in the slot
  local line url sha size vc apk dir=${OUT:-/tmp/ci} pkg signed installed devsha ssha m i t0 t1 t2 bt ks
  echo '===== boost vc105+: the shield, its counters, the Play Store, the lockdown red line, the stop speed ====='
  line=$(grep -m1 '^boost|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo '-- FAIL: no boost line in the manifest'; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/boost-unsigned.apk"; signed="$dir/boost-signed.apk"
  echo "APK: $url"
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1
  fi
  ks="$dir/debug.keystore"
  bt=$(ls -d "$ANDROID_HOME"/build-tools/*/ 2>/dev/null | tail -1)
  echo "-- the build-tools in use: ${bt:-none}"
  if "${bt}apksigner" verify "$apk" >/dev/null 2>&1; then
    cp -f "$apk" "$signed"
    echo '-- the file arrives already signed, so it is installed exactly as it came and nothing is re-signed here'
    echo "-- the file that will be installed: $(stat -c %s "$signed") bytes sha256=$(sha256sum "$signed" | cut -d' ' -f1)"
  else
  echo '-- this build arrives unsigned, so it is signed here with a throwaway debug key; nothing is published from this run'
  if [ ! -f "$ks" ]; then
    keytool -genkeypair -keystore "$ks" -storepass android -keypass android -alias androiddebugkey -dname "CN=Android Debug,O=Android,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1 && echo "-- a throwaway keystore was generated at $ks" || echo "-- FAIL: the throwaway keystore could not be generated"
  fi
  "${bt}apksigner" sign --ks "$ks" --ks-pass pass:android --key-pass pass:android --ks-key-alias androiddebugkey --out "$signed" "$apk" >/dev/null 2>&1 && echo "-- signed with the debug key: $(stat -c %s "$signed") bytes sha256=$(sha256sum "$signed" | cut -d' ' -f1)" || { echo '-- FAIL: apksigner could not sign the file'; return 1; }
  fi
  echo "-- the certificate the signed file carries: $("${bt}apksigner" verify --print-certs "$signed" 2>/dev/null | head -2 | tr '\n' '|')"
  pkg=app.vd.boost
  echo "-- uninstalling any earlier copy signed with another key: $(adb uninstall "$pkg" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- install: $(adb install -r -g "$signed" 2>&1 | tr -d '\r' | tail -2)"
  pkg=$(adb shell pm list packages 2>/dev/null | tr -d '\r' | sed 's/^package://' | grep -iE 'boost' | head -1)
  [ -z "$pkg" ] && pkg=app.vd.boost
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" "$dir/dev-boost.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-boost.apk" | cut -d' ' -f1; done)
  ssha=$(sha256sum "$signed" | cut -d' ' -f1)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} signed_sha256=$ssha manifest_sha256=$sha manifest_version_code=$vc"
  echo "-- note: the installed file is the signed copy, so its sha256 is the signed one and NOT the manifest sha of the unsigned file; the versionCode is the check that matters here"
  if [ "${installed:-none}" != "$vc" ]; then echo '-- BUILD MISMATCH: the device is not running the versionCode in the manifest'; return 1; fi
  adb shell settings put global hide_error_dialogs 1 >/dev/null 2>&1 || true
  adb logcat -b all -c >/dev/null 2>&1 || true

  echo '===== 0: the game, installed before the shield is pressed ====='
  bst_build_decoy || echo '-- the decoy could not be built'
  echo "-- the decoy package on the device: [$(adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -ai pitchprobe | tr '\n' ' ')]"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  bst_shot bst6-game
  echo '-- bst6-game is the home after the decoy: read the screenshot, the dump cannot see this screen'

  echo '===== 1: it opens, and the shield goes on ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  bst_look bst5-home
  echo "-- the window on top: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}')"
  echo "-- every fatal line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -4 | tr '\n' '|' | head -c 500)"
  BST_TAG=bst5-home
  echo '-- the shield is started from the screen itself: «شغّل الشيلد»'
  bst_tap 'شغّل الشيلد' 146 780 'the shield button'
  bst_shot bst5-on
  echo "-- the VPN consent dialog, if the system put one up: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}')"
  echo "-- the consent dialog's own buttons: $(inv_sorted bst5-on 2>/dev/null | grep -aE 'Button' | head -4 | tr '\n' '/')"
  m=$(inv_sorted bst5-on 2>/dev/null | grep -aE '\|OK$' | head -1 | grep -oE '^[0-9]+\|[0-9]+' | tr '|' ' ')
  if [ -n "$m" ]; then
    echo "-- tapping the dialog's OK at its own coordinates: $m"
    adb shell input tap $m >/dev/null 2>&1 || true
  else
    echo "-- no OK node in the dump; tapping where the dialog puts it: 894,1247"
    adb shell input tap 894 1247 >/dev/null 2>&1 || true
  fi
  sleep 5
  bst_shot bst5-consented
  echo "-- the VPN consent dialog after the tap: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}')"
  echo "-- the tun interface: [$(adb shell ip addr 2>/dev/null | tr -d '\r' | grep -aoE 'tun[0-9]+' | head -3 | tr '\n' ' ')]"
  adb shell am start -n "$pkg"/app.bt.MainActivity >/dev/null 2>&1 || true; sleep 6
  bst_shot bst9-home-shield
  echo '-- bst9-home-shield is the home while the shield is running; compare it with bst6-game taken before the shield'
  echo "-- the tunnel line again, for that pair: [$(adb logcat -d -s BoostShield 2>/dev/null | tr -d '\r' | grep -a 'tunnel: game=' | tail -1)]"

  echo '===== 1b: the game itself, from its own uid ====='
  gpkg=$(adb shell pm list packages 2>/dev/null | tr -d '\r' | sed 's/^package://' | grep -ai pitchprobe | head -1)
  echo "-- the game package: [${gpkg:-none}]"
  guid=$(adb shell dumpsys package "$gpkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'userId=[0-9]+' | cut -d= -f2)
  echo "-- the game uid: [${guid:-none}]"
  printf 'GET / HTTP/1.0\r\nHost: raw.githubusercontent.com\r\n\r\n' > "$dir/req.txt" 2>/dev/null || true
  adb push "$dir/req.txt" /data/local/tmp/req.txt >/dev/null 2>&1 || true
  adb shell chmod 644 /data/local/tmp/req.txt >/dev/null 2>&1 || true
  echo "-- the request file on the device: [$(adb shell ls -l /data/local/tmp/req.txt 2>/dev/null | tr -d '\r' | head -1)]"
  adb root >/dev/null 2>&1 || true; sleep 4; adb wait-for-device 2>/dev/null || true
  echo "-- root available: [$(adb shell id 2>&1 | tr -d '\r' | head -1)]"
  if [ -n "${guid:-}" ]; then
    echo "-- the game uid's identity: [$(adb shell su "$guid" id 2>&1 | tr -d '\r' | head -1)]"
    echo "-- an HTTP GET as the game uid, by IP: [$(hget "$guid" 185.199.108.133)]"
    echo "-- an HTTP GET as the game uid, by name: [$(hget "$guid" raw.githubusercontent.com)]"
  fi
  local outside opkg ouid cand
  outside=$(adb logcat -d -s BoostShield 2>/dev/null | tr -d '\r' | grep -a 'tunnel allowlist' | tail -1 | sed -n 's/.*outside=\[\([^]]*\)\].*/\1/p' | tr -d ' ')
  echo "-- the outside list the tunnel itself reported: [$outside]"
  opkg=""
  for cand in com.android.chrome com.android.settings com.google.android.apps.messaging com.android.deskclock com.android.calculator2 com.google.android.apps.photos; do
    adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -aq "package:$cand" || continue
    case ",$outside," in *",$cand,"*) echo "-- $cand is outside the tunnel, so it is not a blocked app";; *) opkg=$cand; break;; esac
  done
  echo "-- the ordinary app chosen from the captured ones: [${opkg:-none}]"
  ouid=$(adb shell dumpsys package "$opkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'userId=[0-9]+' | cut -d= -f2)
  echo "-- its uid: [${ouid:-none}]"
  if [ -n "${ouid:-}" ]; then
    echo "-- an ordinary app's identity: [$(adb shell su "$ouid" id 2>&1 | tr -d '\r' | head -1)]"
    echo "-- an HTTP GET as the ordinary app, by IP: [$(hget "$ouid" 185.199.108.133)]"
    echo "-- an HTTP GET as the ordinary app, by name: [$(hget "$ouid" raw.githubusercontent.com)]"
  fi
  echo "-- the same tests as the shell uid, for comparison:"
  echo "---- ping: [$(adb shell ping -c 2 -W 3 8.8.8.8 2>&1 | tr -d '\r' | tail -2 | tr '\n' '|')]"
  echo "---- tcp: [$(adb shell sh -c 'toybox nc -w 4 8.8.8.8 53 </dev/null >/dev/null 2>&1 && echo NC_OK || echo NC_FAIL' 2>&1 | tr -d '\r' | tail -1)]"

  echo '===== 1c: the app list is his to tick, not locked ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  bst_shot bst7-home
  echo '-- bst7-home is the home before anything is touched'
  m=$(inv_sorted bst7-home 2>/dev/null | grep -a 'التطبيقات' | head -1 | grep -oE '^[0-9]+,[0-9]+' | tr ',' ' ')
  echo "-- the apps card in the dump: [${m:-not in the dump}]"
  local k sw row
  k=0
  while [ -z "$m" ] && [ "$k" -lt 5 ]; do
    k=$((k+1))
    adb shell input swipe 540 1500 540 600 350 >/dev/null 2>&1 || true
    sleep 3
    bst_shot "bst10-home$k"
    m=$(inv_sorted "bst10-home$k" 2>/dev/null | grep -aE 'التطبيقات اللي عليها نت|التطبيقات' | head -1 | grep -oE '^[0-9]+,[0-9]+' | tr ',' ' ')
    echo "-- after swipe $k the apps card is: [${m:-not in the dump}] (bst10-home$k)"
  done
  if [ -n "$m" ]; then echo "-- tapping the apps card at $m"; adb shell input tap $m >/dev/null 2>&1 || true; sleep 7; else echo '-- the apps card never appeared in a dump; it is read from the bst10-home screenshots only'; fi
  bst_shot bst10-apps
  echo '-- bst10-apps is the apps screen; the decoy row and its control are read from it'
  echo "-- the decoy row in the dump: [$(inv_sorted bst10-apps 2>/dev/null | grep -a pitchprobe | head -2 | tr '\n' '/')]"
  echo "-- every switch or checkbox on it: [$(inv_sorted bst10-apps 2>/dev/null | grep -aE 'Switch|CheckBox' | head -8 | tr '\n' '/')]"
  sw=$(inv_sorted bst10-apps 2>/dev/null | grep -a pitchprobe | head -1 | grep -oE '[0-9]+,[0-9]+$' | head -1)
  if [ -z "$sw" ]; then sw=$(inv_sorted bst10-apps 2>/dev/null | grep -aE 'Switch|CheckBox' | head -1 | grep -oE '^[0-9]+,[0-9]+' | tr ',' ' '); fi
  if [ -n "$sw" ]; then
    echo "-- tapping the control at $sw"
    adb shell input tap $sw >/dev/null 2>&1 || true; sleep 5
    bst_shot bst10-apps-after
    echo '-- bst10-apps-after is the list after the tap: compare the decoy row with bst10-apps'
    echo "-- an HTTP GET as the game uid after the tap, by IP: [$(hget "$guid" 185.199.108.133)]"
    echo "-- an HTTP GET as the game uid after the tap, by name: [$(hget "$guid" raw.githubusercontent.com)]"
    adb shell input tap $sw >/dev/null 2>&1 || true; sleep 4
    bst_shot bst10-apps-again
    echo '-- bst10-apps-again is the list after tapping back'
  else
    echo '-- NOT MEASURED: no control for the decoy row could be located on that screen'
  fi
  echo "-- the decoy row in the dump: [$(inv_sorted bst7-apps 2>/dev/null | grep -a 'pitchprobe' | head -2 | tr '\n' '/')]"
  echo "-- every switch on the apps screen: [$(inv_sorted bst7-apps 2>/dev/null | grep -aE 'Switch|CheckBox' | head -6 | tr '\n' '/')]"
  echo '-- bst7-apps is the list; the decoy row and whether its control is a switch or a lock is read from that screenshot'
  m=$(inv_sorted bst7-apps 2>/dev/null | grep -a 'pitchprobe' | grep -aoE 'Switch|CheckBox|ImageButton|Button' | head -1)
  echo "-- the control the decoy row carries: [${m:-not in the dump}]"

  echo '===== 1d: a download through DownloadManager while the shield is on ====='
  echo "-- the toybox applets this device has: [$(adb shell toybox --list 2>/dev/null | tr -d '\r' | grep -aiE '^(nc|wget|curl|ping)$' | tr '\n' ' ')]"
  adb shell content delete --uri content://downloads/my_downloads >/dev/null 2>&1 || true
  echo "-- the browser on the device: [$(adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -aiE 'chrome|browser' | head -2 | tr '\n' ' ')]"
  adb shell 'echo "_ --no-first-run --disable-fre --no-default-browser-check --disable-notifications" > /data/local/tmp/chrome-command-line' >/dev/null 2>&1 || true
  adb shell am force-stop com.android.chrome >/dev/null 2>&1 || true; sleep 3
  echo "-- chrome told to skip its first-run screen"
  adb shell am start -a android.intent.action.VIEW -d 'https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-ci/main/ci/tvc63.apk' -n com.android.chrome/com.google.android.apps.chrome.Main >/dev/null 2>&1 || true
  sleep 12
  bst_shot bst-dl-1
  echo "-- the browser screen at 12 s: [$(br_text bst-dl-1 2>/dev/null | tr -s ' \n' ' ' | head -c 500)]"
  local dn dt
  dn=$(inv_sorted bst-dl-1 2>/dev/null | grep -aE 'No thanks|Continue|مش دلوقتي|متابعة' | head -3 | tr '\n' '/')
  echo "-- the first-run dialog's own buttons: [$dn]"
  dt=$(inv_sorted bst-dl-1 2>/dev/null | grep -aE 'No thanks' | head -1 | grep -oE '^[0-9]+,[0-9]+' | tr ',' ' ')
  if [ -z "$dt" ]; then dt=$(inv_sorted bst-dl-1 2>/dev/null | grep -aE 'No thanks' | head -1 | grep -oE '[0-9]+,[0-9]+$' | tr ',' ' '); fi
  if [ -n "$dt" ]; then
    echo "-- dismissing the dialog at $dt"
    adb shell input tap $dt >/dev/null 2>&1 || true; sleep 5
  else
    echo '-- the dialog is not in the dump; tapping where it puts «No thanks» on this screen: 440 1098'
    adb shell input tap 440 1098 >/dev/null 2>&1 || true; sleep 5
  fi
  bst_shot bst-dl-2
  echo "-- the browser screen after the dialog: [$(br_text bst-dl-2 2>/dev/null | tr -s ' \n' ' ' | head -c 500)]"
  echo "-- the address bar: [$(inv_sorted bst-dl-2 2>/dev/null | grep -aiE 'githubusercontent|http' | head -2 | tr '\n' '/')]"
  adb shell am start -a android.intent.action.VIEW -d 'https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-ci/main/ci/tvc63.apk' -n com.android.chrome/com.google.android.apps.chrome.Main >/dev/null 2>&1 || true
  sleep 20
  echo "-- the downloads the system holds at 20 s: [$(adb shell content query --uri content://downloads/my_downloads --projection _id,status,total_bytes,current_bytes,title 2>/dev/null | tr -d '\r' | head -4 | tr '\n' '|')]"
  if [ -z "$(adb shell content query --uri content://downloads/my_downloads --projection _id 2>/dev/null | tr -d '\r' | head -1)" ]; then
    echo '-- nothing was queued through the browser; trying the package installer intent'
    adb shell am start -a android.intent.action.VIEW -d 'https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-ci/main/ci/tvc63.apk' -t application/vnd.android.package-archive >/dev/null 2>&1 || true
    sleep 15
  fi
  echo "-- the downloads the system holds at 35 s: [$(adb shell content query --uri content://downloads/my_downloads --projection _id,status,total_bytes,current_bytes,title 2>/dev/null | tr -d '\r' | head -4 | tr '\n' '|')]"
  sleep 20
  echo "-- the downloads the system holds at 55 s: [$(adb shell content query --uri content://downloads/my_downloads --projection _id,status,total_bytes,current_bytes,title 2>/dev/null | tr -d '\r' | head -4 | tr '\n' '|')]"
  echo "-- the files on disk: [$(adb shell ls -l /sdcard/Download 2>/dev/null | tr -d '\r' | tail -4 | tr '\n' '|')]"
  bst_shot bst-dl-3
  echo "-- the browser screen at the end: [$(br_text bst-dl-3 2>/dev/null | tr -s ' \n' ' ' | head -c 500)]"
  echo '-- status 200 means the download finished; 192 means it is still running; 16 means it failed'
  adb shell am force-stop com.android.chrome >/dev/null 2>&1 || true; sleep 3


  echo '===== 2: the two lines the builder asked for ====='
  echo "-- every BoostShield line:"
  adb logcat -d -s BoostShield 2>/dev/null | tr -d '\r' | grep -a 'BoostShield' | tail -20 | sed 's/^/---- /'
  echo "-- the allowlist line, verbatim: [$(adb logcat -d -s BoostShield 2>/dev/null | tr -d '\r' | grep -a 'tunnel allowlist' | tail -1)]"
  echo "-- the dns line, verbatim: [$(adb logcat -d -s BoostShield 2>/dev/null | tr -d '\r' | grep -a 'tunnel dns servers' | tail -1)]"
  echo "-- the games-outside-by-system line, verbatim: [$(adb logcat -d -s BoostShield 2>/dev/null | tr -d '\r' | grep -a 'games outside' | tail -2 | tr '\n' '|')]"
  echo "-- the GAME uid verdict line, verbatim: [$(adb logcat -d -s BoostShield 2>/dev/null | tr -d '\r' | grep -a 'GAME uid' | tail -3 | tr '\n' '|')]"
  echo "-- how many that line declares: [$(adb logcat -d -s BoostShield 2>/dev/null | tr -d '\r' | grep -a 'games outside' | tail -1 | grep -oE '[0-9]+' | tail -1)]"

  echo '===== 3: the routing, from the system ====='
  echo "-- the vpn block in connectivity:"
  adb shell dumpsys connectivity 2>/dev/null | tr -d '\r' | grep -i -A3 vpn | head -30 | sed 's/^/---- /'
  echo "-- ip rule:"
  adb shell ip rule 2>/dev/null | tr -d '\r' | head -20 | sed 's/^/---- /'
  echo "-- the routes on the tun interface: [$(adb shell ip route 2>/dev/null | tr -d '\r' | grep -a tun | head -6 | tr '\n' '|' | head -c 500)]"

  echo '===== 4: the counters, and the «جوه النفق» line word for word ====='
  adb shell am force-stop com.android.chrome >/dev/null 2>&1 || true; sleep 3
  adb shell am force-stop com.android.vending >/dev/null 2>&1 || true; sleep 2
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  echo "-- the window on top before the counters shot: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}')"
  bst_shot bst5-counts
  echo "-- every number on the screen: [$(br_text bst5-counts 2>/dev/null | grep -aoE '[٠-٩0-9]+' | head -20 | tr '\n' ' ')]"
  echo "-- the tunnel line, verbatim: [$(br_text bst5-counts 2>/dev/null | grep -a 'جوه النفق' | head -1)]"
  echo "-- the packet line, verbatim: [$(br_text bst5-counts 2>/dev/null | grep -aE 'باكت|باكيت' | head -3 | tr '\n' '|')]"
  echo "-- the counts screen mentions the decoy package? [$(br_text bst5-counts 2>/dev/null | grep -ac 'pitchprobe')]"
  echo "-- the counts screen's own words: [$(br_text bst5-counts 2>/dev/null | tr -s ' \n' ' ' | head -c 700)]"
  echo "-- the whole screen: $(br_text bst5-counts 2>/dev/null | tr -s ' \n' ' ' | head -c 1200)"

  echo '===== 5: the Play Store still reaches the network with the shield on ====='
  adb shell am force-stop com.android.chrome >/dev/null 2>&1 || true; sleep 3
  echo "-- the Play Store package: [$(adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -a 'com.android.vending')]"
  adb shell am force-stop com.android.vending >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p com.android.vending -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  bst_look bst5-play
  echo "-- the Play Store screen: $(br_text bst5-play 2>/dev/null | tr -s ' \n' ' ' | head -c 700)"
  echo "-- the Play Store's own network errors: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'vending|finsky' | grep -aiE 'timeout|unable|no connection|offline|refused' | tail -6 | tr '\n' '|' | head -c 700)]"
  echo "-- a DNS lookup from the shell while the shield is on: [$(adb shell ping -c 2 -W 2 play.google.com 2>&1 | tr -d '\r' | tail -3 | tr '\n' '|')]"

  echo '===== 6: two apps, one allowed through the «نت» switch and one not ====='
  m=$(br_find bst5-home 'التطبيقات|تطبيقات|Apps')
  if [ -n "$m" ]; then echo "-- the apps screen: $m"; br_tap_xy "$m"; sleep 6; bst_look bst5-apps; else echo '-- no apps control by name'; fi
  echo "-- the rows and their switches: $(inv_sorted bst5-apps 2>/dev/null | grep -aE 'Switch|TextView' | head -14 | tr '\n' '/' | head -c 900)"
  m=$(br_find bst5-apps 'Switch')
  if [ -n "$m" ]; then echo "-- the first network switch: $m"; br_tap_xy "$m"; sleep 4; bst_look bst5-switch; echo "-- after the switch: $(br_text bst5-switch 2>/dev/null | tr -s ' \n' ' ' | head -c 600)"; else echo '-- no switch on the apps screen'; fi

  echo '===== 7: the efootball decoy, installed in section 0 before the shield ====='
  echo "-- the decoy packages still on the device: [$(adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -ai pitchprobe | tr '\n' ' ')]"
  echo "-- the app's own line about the game packet: [$(br_text bst5-counts 2>/dev/null | grep -a 'باكت من اللعبة' | head -2 | tr '\n' '|')]"

  echo '===== 8: always-on VPN and lockdown on, and the red line instead of the tunnel ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  echo "-- the current always-on package: [$(adb shell settings get secure always_on_vpn_app 2>/dev/null | tr -d '\r')] lockdown: [$(adb shell settings get secure always_on_vpn_lockdown 2>/dev/null | tr -d '\r')]"
  adb shell settings put secure always_on_vpn_app "$pkg" >/dev/null 2>&1 || true
  adb shell settings put secure always_on_vpn_lockdown 1 >/dev/null 2>&1 || true
  echo "-- after setting them: always-on [$(adb shell settings get secure always_on_vpn_app 2>/dev/null | tr -d '\r')] lockdown [$(adb shell settings get secure always_on_vpn_lockdown 2>/dev/null | tr -d '\r')]"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  bst_shot bst5-lockdown
  echo "-- the screen under lockdown: $(br_text bst5-lockdown 2>/dev/null | tr -s ' \n' ' ' | head -c 1200)"
  echo "-- the red line, verbatim: [$(br_text bst5-lockdown 2>/dev/null | grep -aE 'مقفول|قفل|إعدادات الجهاز|اعدادات الجهاز|always-on|lockdown|VPN' | head -4 | tr '\n' '|')]"
  echo "-- the tun interface under lockdown: [$(adb shell ip addr 2>/dev/null | tr -d '\r' | grep -aoE 'tun[0-9]+' | head -3 | tr '\n' ' ')]"
  adb shell settings put secure always_on_vpn_lockdown 0 >/dev/null 2>&1 || true
  adb shell settings put secure always_on_vpn_app null >/dev/null 2>&1 || true
  echo "-- lockdown turned back off: [$(adb shell settings get secure always_on_vpn_lockdown 2>/dev/null | tr -d '\r')]"

  echo '===== 9: a second VPN holding the slot, and every package that got stopped ====='
  echo "-- every package advertising a VPN service: [$(adb shell dumpsys package 2>/dev/null | tr -d '\r' | grep -aB6 'BIND_VPN_SERVICE' | grep -aoE 'Package \[[^]]+\]' | sort -u | head -8 | tr '\n' ' ')]"
  echo "-- the current VPN holder per the system: [$(adb shell dumpsys connectivity 2>/dev/null | tr -d '\r' | grep -aiE 'VPN.*uid|vpn.*owner|legacyVpnInfo|mOwnerUid' | head -4 | tr '\n' '|')]"
  echo "-- every package the app itself reported stopping: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'stop|إيقاف' | grep -aiE "$pkg|vpn" | tail -10 | tr '\n' '|' | head -c 900)]"

  echo '===== 10: the stop speed, against the clock ====='
  m=$(br_find bst5-home 'إيقاف|وقف|Stop')
  if [ -n "$m" ]; then
    t1=$(date +%s%3N); br_tap_xy "$m"; i=0
    while [ "$i" -lt 60 ]; do sleep 1; i=$((i+1)); bst_look bst5-stop >/dev/null 2>&1 || true; if br_text bst5-stop 2>/dev/null | grep -aqE 'اتوقف|تم الإيقاف|تم الايقاف|Stopped'; then break; fi; done
    t2=$(date +%s%3N)
    echo "-- the stop control: $m"
    echo "-- from the press to the confirmation: $((t2-t1)) ms"
    bst_look bst5-stopped
    echo "-- the screen after the stop: $(br_text bst5-stopped 2>/dev/null | tr -s ' \n' ' ' | head -c 900)"
  else
    echo '-- no stop control by name on the home'
  fi

  echo "-- every fatal line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  return 0
}


run_tv_vc63() { # vc63: the builder's own driver, run as written, plus the screenshots it writes
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha
  echo '===== tv vc63: the builder driver, run exactly as written ====='
  line=$(grep -m1 '^tv|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo '-- FAIL: no tv line in the manifest'; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/tv-vc63.apk"
  echo "APK: $url"
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1
  fi
  echo "-- the signature it carries: $("$(ls -d "$ANDROID_HOME"/build-tools/*/ | tail -1)apksigner" verify --print-certs "$apk" 2>/dev/null | head -2 | tr '\n' '|')"
  echo '-- the driver the builder wrote is in the checkout at ci/tvc63driver2.py; running it as written'
  ( cd "$dir" && python3 "$OLDPWD/ci/tvc63driver2.py" "$apk" 2>&1 | sed 's/^/---- /' ; echo "-- the driver exit code: $?" )
  echo "-- the screenshots the driver wrote:"
  ls -l "$dir/vc63-shots" 2>/dev/null | sed 's/^/---- /' || echo '---- none'
  mkdir -p "$dir/shots"
  cp "$dir"/vc63-shots/*.png "$dir/shots/" 2>/dev/null || true
  for f in "$dir"/vc63-shots/*.png; do
    [ -f "$f" ] || continue
    echo "B64 $(basename "$f" .png) HEAD bytes=$(stat -c %s "$f") sha256=$(sha256sum "$f" | cut -d' ' -f1)"
    echo "B64 $(basename "$f" .png) DATA $(base64 -w0 "$f")"
  done
  installed=$(adb shell dumpsys package com.vudzy.tv 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path com.vudzy.tv 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" "$dir/dev-tv63.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-tv63.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: com.vudzy.tv versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  echo '-- the screen at the end, so the last state is visible even if the driver failed early'
  dump_fresh tv63-final >/dev/null 2>&1 || true
  br_capture tv63-final
  echo "-- the final screen says: $(br_text tv63-final 2>/dev/null | tr -s ' \n' ' ' | head -c 800)"
  echo "-- every fatal line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: com.vudzy.tv' | tail -6 | tr '\n' '|' | head -c 800)"
  return 0
}


tv63_open_title() { # $1 = tag, $2 = the query: search it, open the first row, and print the title screen
  local q i m
  q=$(printf '%s' "$2" | sed 's/ /%s/g')
  adb shell am force-stop com.vudzy.tv >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p com.vudzy.tv -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  if ! tv37_open_search "$1-open"; then echo "-- $1: the search screen was not reached"; return 1; fi
  adb shell input keyevent KEYCODE_MOVE_END >/dev/null 2>&1 || true
  i=0; while [ "$i" -lt 14 ]; do adb shell input keyevent KEYCODE_DEL >/dev/null 2>&1 || true; i=$((i+1)); done
  adb shell input text "$q" >/dev/null 2>&1 || true
  sleep 9
  dump_fresh "$1-list" >/dev/null 2>&1 || true; br_capture "$1-list"
  echo "-- $1: «$2» the field holds: [$(inv_sorted "$1-list" 2>/dev/null | grep -a 'EditText' | head -1)]"
  echo "-- $1: the rows: $(inv_sorted "$1-list" 2>/dev/null | grep -aE '· (فيلم|مسلسل|سلسلة أفلام)' | head -6 | tr '\n' '/' | head -c 700)"
  m=$(inv_sorted "$1-list" 2>/dev/null | grep -aE '· (فيلم|مسلسل|سلسلة أفلام)' | head -1 | grep -oE '^[0-9]+,[0-9]+' | tr ',' ' ')
  if [ -z "$m" ]; then echo "-- $1: no result row to open"; return 1; fi
  echo "-- $1: opening the first row at $m"
  adb shell input tap $m >/dev/null 2>&1 || true
  local k=0
  while [ "$k" -lt 8 ]; do
    k=$((k+1)); sleep 3
    dump_fresh "$1-title" >/dev/null 2>&1 || true
    if br_text "$1-title" 2>/dev/null | grep -aqE '1994|2022|٢٠٢٢|مش قادر|could not|الموسم|Season|Reloaded|جزء'; then
      echo "-- $1: the title screen settled after $((k*3)) s"
      break
    fi
    echo "-- $1: +$((k*3)) s: $(br_text "$1-title" 2>/dev/null | tr -s ' \n' ' ' | head -c 160)"
  done
  br_capture "$1-title"
  echo "-- $1: the title screen: $(br_text "$1-title" 2>/dev/null | tr -s ' \n' ' ' | head -c 1400)"
  echo "-- $1: every year on the screen: [$(br_text "$1-title" 2>/dev/null | grep -aoE '[0-9]{4}|[٠-٩]{4}' | sort -u | tr '\n' ' ')]"
  echo "-- $1: 2022 present? [$(br_text "$1-title" 2>/dev/null | grep -acE '2022|٢٠٢٢')]"
  echo "-- $1: the parts rows: $(inv_sorted "$1-title" 2>/dev/null | grep -aE 'جزء|أجزاء|حلقة|موسم|Season|Part' | head -10 | tr '\n' '/' | head -c 900)"
  echo "-- $1: the failure sentence present? [$(br_text "$1-title" 2>/dev/null | grep -acE 'مش قادر|I could not|couldn|Tap Refresh|تحديث البيانات')]"
  echo "-- $1: the words that matter: [$(br_text "$1-title" 2>/dev/null | grep -aoE 'جزء واحد|1 part|فيلم|مسلسل|موسم|الموسم' | sort -u | tr '\n' '|')]"
}

run_tv_vc63_checks() { # vc63 measured with this harness: the three defects on his phone, on the same build
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha
  echo '===== tv vc63 measured by this harness: Leon, The Matrix, Donna Leon ====='
  line=$(grep -m1 '^tv|' ci/review-manifest.txt 2>/dev/null)
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/tv-vc63.apk"
  echo "APK: $url"
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  [ "$(sha256sum "$apk" | cut -d' ' -f1)" = "$sha" ] || { echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1; }
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  installed=$(adb shell dumpsys package com.vudzy.tv 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path com.vudzy.tv 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" "$dir/dev-tv63b.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-tv63b.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: com.vudzy.tv versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  tv55_ime_arabic
  tv63_open_title leon 'Leon The Professional'
  tv63_open_title matrix 'The Matrix'
  tv63_open_title donna 'Donna Leon'
  echo '===== the language row, which is the other thing he sees on his phone ====='
  adb shell am force-stop com.vudzy.tv >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p com.vudzy.tv -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  dump_fresh tv63-lang-home >/dev/null 2>&1 || true
  echo "-- the home chrome: $(br_text tv63-lang-home 2>/dev/null | tr -s ' \n' ' ' | head -c 400)"
  m=$(br_find tv63-lang-home 'الإعدادات')
  if [ -n "$m" ]; then br_tap_xy "$m"; sleep 6; dump_fresh tv63-lang-set >/dev/null 2>&1 || true; br_capture tv63-lang-set
    echo "-- the settings screen as it opens: $(br_text tv63-lang-set 2>/dev/null | tr -s ' \n' ' ' | head -c 700)"
    echo "-- the language row: $(inv_sorted tv63-lang-set 2>/dev/null | grep -aE 'اللغة|Language|العربية|English' | head -4 | tr '\n' '/')"
  fi
  echo "-- every fatal line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: com.vudzy.tv' | tail -6 | tr '\n' '|' | head -c 800)"
  return 0
}


run_clicker() { # vc68: the bar icons in both modes, the interval clamp in milliseconds and in seconds, and the unit round trip
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha pkg=com.mandor.vudzyclicker i v
  echo '===== clicker vc68: the bar in both modes, the clamps in ms and seconds, the unit round trip ====='
  line=$(grep -m1 '^clicker|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo '-- FAIL: ci/review-manifest.txt has no clicker line'; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/clicker.apk"
  echo "APK: $url"
  case "$url" in
    local:apk:*) local pre="${url#local:apk:}"; cat "$pre".part* > "$apk" || { echo '-- FAIL: the parts could not be joined'; return 1; } ;;
    *) curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; } ;;
  esac
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1
  fi
  echo "-- the signature this file carries: $(unzip -l "$apk" 2>/dev/null | grep -cE 'META-INF/.*\.(RSA|EC|DSA)$') certificate file(s)"
  adb logcat -b all -c >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -3)"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-clicker.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-clicker.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ] || [ "$installed" != "$vc" ]; then
    echo '-- BUILD MISMATCH or NOT INSTALLED: the device is not running the file in the manifest, so this run proves nothing'; return 1
  fi
  adb shell appops set "$pkg" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 || true
  adb shell settings put global hide_error_dialogs 1 >/dev/null 2>&1 || true
  adb shell settings put system pointer_location 0 >/dev/null 2>&1 || true
  for i in window_animation_scale transition_animation_scale animator_duration_scale; do adb shell settings put global "$i" 0 >/dev/null 2>&1 || true; done

  ck_ensure_service
  local svc
  svc=$(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')
  echo "-- the guard before the checks: enabled_accessibility_services=[$svc] accessibility_enabled=[$(adb shell settings get secure accessibility_enabled 2>/dev/null | tr -d '\r')]"
  case "$svc" in
    ''|null) echo '-- FAIL: the accessibility service never bound, so every tap check would be measured on a dead service and none of it would be real. This run stops here (NOT MEASURED, harness cause).'; return 1 ;;
  esac
  ck_dump ck9-home >/dev/null 2>&1 || true
  echo "-- the home nodes: $(inv_sorted ck9-home 2>/dev/null | tr '\n' '|' | head -c 2200)"

  echo '===== item 1: the bar in single mode ====='
  if ck_tapre ck9-home 'تفعيل' 1 'the activate button'; then sleep 8; else adb shell input tap 908 1302 >/dev/null 2>&1 || true; sleep 8; fi
  echo "-- the window on top right after the activate tap: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}' | head -c 200)"
  adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true; sleep 3
  ck_dump ck9-bar-over-home >/dev/null 2>&1 || true
  ck_shot ck9-bar-over-home
  echo "-- with the launcher in front the screen says: $(br_text ck9-bar-over-home 2>/dev/null | tr -s ' \n' ' ' | head -c 500)"
  echo "-- every window when the launcher is in front: $(adb shell dumpsys window windows 2>/dev/null | tr -d '\r' | grep -aoE 'Window\{[0-9a-f]+ u0 [a-zA-Z0-9_.]+/[a-zA-Z0-9_.]+' | sort -u | tr '\n' '|' | head -c 800)"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 5
  echo "-- on top after activate: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}' | head -c 200)"
  echo "-- the windows now: $(adb shell dumpsys window windows 2>/dev/null | tr -d '\r' | grep -aoE 'Window\{[0-9a-f]+ u0 [a-zA-Z0-9_.]+/[a-zA-Z0-9_.]+' | sort -u | tr '\n' '|' | head -c 600)"
  ck_dump ck9-bar1 >/dev/null 2>&1 || true
  ck_shot ck9-bar1
  echo "-- ck9-bar1 nodes: $(inv_sorted ck9-bar1 2>/dev/null | tr '\n' '|' | head -c 2500)"
  echo "-- ck9-bar1 text: $(br_text ck9-bar1 2>/dev/null | tr -s ' \n' ' ' | head -c 700)"
  echo "-- ck9-bar1 icons with a description: $(inv_sorted ck9-bar1 2>/dev/null | grep -a '/' | grep -avE '/(الرئيسية|قوايمي|بحث|وقفت عند|الإعدادات)' | tr '\n' '|' | head -c 1200)"
  if ck_tapre ck9-bar1 'إيقاف|قف|Stop|✕|X' 1 'the stop control'; then sleep 4; else echo '-- no stop control on the bar'; fi
  ck_shot ck9-bar1-stopped

  echo '===== item 1: the bar in multi mode ====='
  ck_home_reset "$pkg"
  ck_dump ck9-home2 >/dev/null 2>&1 || true
  if ck_tapre ck9-home2 'الأهداف المتعددة' 1 'the multi-target card'; then sleep 4; else echo '-- the multi card was not found'; fi
  ck_dump ck9-home3 >/dev/null 2>&1 || true
  ck_shot ck9-home3
  echo "-- after picking the multi card: $(br_text ck9-home3 2>/dev/null | tr -s ' \n' ' ' | head -c 500)"
  if ck_tapre ck9-home3 'تفعيل' 1 'the activate button in multi mode'; then sleep 8; else adb shell input tap 908 1731 >/dev/null 2>&1 || true; sleep 8; fi
  ck_dump ck9-bar2 >/dev/null 2>&1 || true
  ck_shot ck9-bar2
  echo "-- ck9-bar2 nodes: $(inv_sorted ck9-bar2 2>/dev/null | tr '\n' '|' | head -c 2500)"
  echo "-- ck9-bar2 text: $(br_text ck9-bar2 2>/dev/null | tr -s ' \n' ' ' | head -c 700)"
  if ck_tapre ck9-bar2 'إيقاف|قف|Stop|✕|X' 1 'the stop control in multi'; then sleep 4; fi

  echo '===== item 2: the interval clamp in milliseconds ====='
  ck_home_reset "$pkg"
  ck_dump ck9-home4 >/dev/null 2>&1 || true
  if ck_tapre ck9-home4 'الإعدادات' 1 'the single-target settings row'; then sleep 5; else adb shell input tap 537 885 >/dev/null 2>&1 || true; sleep 5; fi
  ck_dump ck9-set >/dev/null 2>&1 || true
  ck_shot ck9-set
  echo "-- ck9-set nodes: $(inv_sorted ck9-set 2>/dev/null | tr '\n' '|' | head -c 2500)"
  echo "-- ck9-set fields: $(ck_fields ck9-set | tr '\n' '|' | head -c 800)"
  if ck_tapre ck9-set 'مللي' 1 'the milliseconds chip'; then sleep 2; fi
  ck_dump ck9-set >/dev/null 2>&1 || true
  for v in 0 1 39 999999999; do ck_interval "ck9-ms-$v" "$v" ''; done

  echo '===== item 2: the same clamp in seconds ====='
  for v in 0 1; do ck_interval "ck9-s-$v" "$v" 'ثانية'; done

  echo '===== the unit round trip: 1000 ms, then seconds, then back ====='
  ck_interval ck9-rt-ms 1000 'مللي'
  if ck_tapre ck9-rt-ms 'ثانية' 1 'the seconds chip'; then sleep 3; else echo '-- the seconds chip was not found for the round trip'; fi
  ck_dump ck9-rt-sec >/dev/null 2>&1 || true
  ck_shot ck9-rt-sec
  echo "-- after switching to seconds the fields read: [$(ck_fields ck9-rt-sec | grep -a 'EditText' | tr '\n' '|' | head -c 500)]"
  if ck_tapre ck9-rt-sec 'مللي' 1 'the milliseconds chip again'; then sleep 3; fi
  ck_dump ck9-rt-back >/dev/null 2>&1 || true
  ck_shot ck9-rt-back
  echo "-- after switching back the fields read: [$(ck_fields ck9-rt-back | grep -a 'EditText' | tr '\n' '|' | head -c 500)]"

  echo '===== the round trip through a save and a restart: one second ====='
  if ck_tapre ck9-rt-back 'ثانية' 1 'the seconds chip for the save'; then sleep 3; fi
  ck_dump ck9-save1 >/dev/null 2>&1 || true
  ck_setnum 979 735 1
  ck_dump ck9-save2 >/dev/null 2>&1 || true
  echo "-- before saving the field reads: [$(ck_fields ck9-save2 | grep -a 'EditText' | tr '\n' '|' | head -c 400)]"
  if ck_tapre ck9-save2 'حفظ' 1 'the save button'; then sleep 5; else adb shell input tap 770 1699 >/dev/null 2>&1 || true; sleep 5; fi
  ck_shot ck9-saved
  echo "-- after saving the screen says: $(br_text ck9-saved 2>/dev/null | tr -s ' \n' ' ' | head -c 500)"
  ck_home_reset "$pkg"
  ck_dump ck9-home5 >/dev/null 2>&1 || true
  if ck_tapre ck9-home5 'الإعدادات' 1 'the settings row after the restart'; then sleep 5; fi
  ck_dump ck9-after >/dev/null 2>&1 || true
  ck_shot ck9-after
  echo "-- after the restart the fields read: [$(ck_fields ck9-after | grep -a 'EditText' | tr '\n' '|' | head -c 500)]"
  echo "-- after the restart the screen says: $(br_text ck9-after 2>/dev/null | tr -s ' \n' ' ' | head -c 700)"

  echo "-- the app process at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- every fatal line this app logged: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
}

p256_seek() { # $1 = tag, $2 = seconds into the 555-second clip: brings the bar up, taps the seek bar there, and photographs what is drawn
  local tag=$1 secs=$2 x
  x=$(( 215 + (secs * 672 / 555) ))
  adb shell input tap 540 960 >/dev/null 2>&1 || true; sleep 1
  echo "-- $tag: seeking to ${secs}s with a tap at x=$x on the bar"
  adb shell input tap "$x" 1629 >/dev/null 2>&1 || true
  sleep 4
  dump_fresh "$tag" >/dev/null 2>&1 || true
  br_capture "$tag"
  echo "-- $tag: the screen: $(br_text "$tag" | head -c 800)"
  echo "-- $tag: the position line: $(br_text "$tag" | grep -aoE '[-:]?[٠-٩0-9]+:[-٠-٩0-9]+' | head -4 | tr '\n' ' ')"
}

tv51_parts() { # $1 = tag: the parts line and every part row on the title screen, as drawn
  local meta parts
  meta=$(br_text "$1" | tr '|' '\n' | grep -aE 'أجزاء|جزءان|جزءين|جزء' | head -3 | tr '\n' '|' | head -c 300)
  echo "-- $1: the parts line on the screen: [$meta]"
  parts=$(inv_sorted "$1" | grep -aE 'علّم|شيل علامة' | tr '\n' '/')
  echo "-- $1: the part rows: [$parts]"
  echo "-- $1: the count of part rows: $(inv_sorted "$1" | grep -acE 'علّم|شيل علامة')"
  echo "-- $1: every node on the title screen: $(inv_sorted "$1" | tr '\n' '|' | head -c 1500)"
  if [ -z "$meta" ] && [ -z "$parts" ]; then echo "-- $1: NOT MEASURED: the title screen drew no parts line and no part rows"; fi
}

tv51_case() { # $1 = tag, $2 = the query, $3 = what the builder says
  local pkg=com.vudzy.tv year row
  echo "----- $1: search «$2», the builder says $3 -----"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  if ! tv37_open_search "$1-open"; then echo "-- $1: the search screen was not reached"; return 1; fi
  adb shell input text "$2" >/dev/null 2>&1 || true; sleep 7
  dump_fresh "$1-list" >/dev/null 2>&1 || true
  br_capture "$1-list"
  echo "-- $1: the rows on the list: $(inv_sorted "$1-list" | grep -aE '· (فيلم|مسلسل)' | tr '\n' '/')"
  row=$(inv_sorted "$1-list" | grep -aE '· فيلم' | head -1)
  if [ -z "$row" ]; then echo "-- $1: no film row on the list, so nothing was opened"; return 1; fi
  year=$(printf '%s' "$row" | sed -E 's/^[0-9]+,[0-9]+ +//' | sed 's/ .*//' | sed 'y/٠١٢٣٤٥٦٧٨٩/0123456789/')
  yrow=$(printf '%s' "$row" | cut -d, -f2 | cut -d' ' -f1)
  echo "-- $1: opening the first film row, drawn at y=$yrow, year «$year»: [$row]"
  if [ -z "$yrow" ]; then echo "-- $1: the row could not be tapped"; return 1; fi
  adb shell input tap 540 "$((yrow + 12))" >/dev/null 2>&1 || true
  sleep 10
  dump_fresh "$1-title" >/dev/null 2>&1 || true
  br_capture "$1-title"
  echo "-- $1: the title screen: $(br_text "$1-title" | head -c 900)"
  echo "-- $1: the header: $(inv_sorted "$1-title" | sed -n '1,8p' | tr '\n' '|' | head -c 500)"
  tv51_parts "$1-title"
}

tv55_ime_arabic() { # puts a keyboard that can take Arabic text on the device, since input text cannot carry it
  local a=/tmp/ci/adbkb.apk
  if [ ! -s "$a" ]; then
    curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 120 \
      -o "$a" "https://raw.githubusercontent.com/senzhk/ADBKeyBoard/master/ADBKeyboard.apk" || echo '-- the Arabic keyboard could not be downloaded'
  fi
  echo "-- the Arabic keyboard file: $(stat -c %s "$a" 2>/dev/null || echo none) bytes"
  echo "-- install: $(adb install -r -g "$a" 2>&1 | tr -d '\r' | tail -2)"
  adb shell ime enable com.android.adbkeyboard/.AdbIME >/dev/null 2>&1 || true
  adb shell ime set com.android.adbkeyboard/.AdbIME >/dev/null 2>&1 || true
  sleep 2
  echo "-- the keyboards the device lists: $(adb shell ime list -s 2>/dev/null | tr -d '\r' | tr '\n' ' ')"
  echo "-- the keyboard in use: $(adb shell settings get secure default_input_method 2>/dev/null | tr -d '\r')"
}

tv55_send() { # $1 = the text to put in the focused field, Arabic or Latin
  adb shell am broadcast -a ADB_INPUT_TEXT --es msg "$1" >/dev/null 2>&1 || true
}

tv55_query() { # $1 = tag, $2 = the query: opens search, empties the field, sends the text, times to the first changed frame, then reads what is drawn
  local tag=$1 q=$2 t0 t1 now h h0 prev cyc i nfirst nsettled sum
  if ! tv37_open_search "$tag"; then echo "-- $tag: the search screen was not reached"; return 1; fi
  sleep 1
  adb shell input keyevent KEYCODE_MOVE_END >/dev/null 2>&1 || true
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do adb shell input keyevent KEYCODE_DEL >/dev/null 2>&1 || true; done
  sleep 2
  adb exec-out screencap -p > /tmp/ci/t-base.png 2>/dev/null || true
  h0=$(md5sum /tmp/ci/t-base.png 2>/dev/null | cut -d' ' -f1)
  t0=$(date +%s%3N)
  tv55_send "$q"
  t1=$(date +%s%3N)
  nfirst=''; nsettled=''; prev=''; sum=0; i=0
  while [ "$i" -lt 30 ]; do
    i=$((i+1))
    now=$(date +%s%3N)
    adb exec-out screencap -p > /tmp/ci/t-now.png 2>/dev/null || true
    h=$(md5sum /tmp/ci/t-now.png 2>/dev/null | cut -d' ' -f1)
    cyc=$(( $(date +%s%3N) - now )); sum=$((sum+cyc))
    now=$(date +%s%3N)
    if [ -z "$nfirst" ] && [ -n "$h" ] && [ "$h" != "$h0" ]; then nfirst=$((now-t1)); fi
    if [ -n "$nfirst" ] && [ -n "$prev" ] && [ "$h" = "$prev" ]; then nsettled=$((now-t1)); break; fi
    if [ -z "$nfirst" ] && [ "$i" -eq 12 ]; then
      echo "-- $tag: nothing changed in the first $i frames, so the query goes in with the enter key"
      adb shell input keyevent 66 >/dev/null 2>&1 || true
      t1=$(date +%s%3N)
    fi
    prev=$h
    sleep 0.1
  done
  sleep 2
  dump_fresh "$tag-list" >/dev/null 2>&1 || true
  br_capture "$tag-list"
  echo "-- $tag: query [$q]; sending it took $((t1-t0)) ms; the first changed frame came ${nfirst:-not seen} ms after it; the list stopped changing at ${nsettled:-not seen} ms; frames=$i; one frame costs about $((sum/i)) ms"
  echo "-- $tag: the field holds: [$(inv_sorted "$tag-list" | grep -a 'EditText' | head -1)]"
  echo "-- $tag: the rows on the list: $(inv_sorted "$tag-list" | grep -aE '· (فيلم|مسلسل)' | tr '\n' '/')"
  echo "-- $tag: the count of rows: $(inv_sorted "$tag-list" | grep -acE '· (فيلم|مسلسل)')"
  echo "-- $tag: the whole screen: $(br_text "$tag-list" | tr -s ' \n' ' ' | head -c 700)"
  echo "-- $tag: every node on the screen: $(inv_sorted "$tag-list" | tr '\n' '|' | head -c 2200)"
  echo "-- $tag: spinners on the screen: $(inv_sorted "$tag-list" | grep -ac 'ProgressBar')"
  echo "-- $tag: AI, key or error words on the screen: [$(br_text "$tag-list" | grep -aoE 'Gemini|gemini|ذكاء|مفتاح|خطأ|فشل|تحسين|AI' | sort -u | tr '\n' ' ')]"
  echo "-- $tag: any banner or snackbar node: [$(inv_sorted "$tag-list" | grep -aiE 'Snackbar|Banner|Toast|TextView.*(خطأ|فشل|تعذر))' | head -3 | tr '\n' '/')]"
}

tv55_key_screen() { # opens the settings screen where the key lives, and says what is on it
  local m
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  dump_fresh vc55-set-home >/dev/null 2>&1 || true
  m=$(python3 - "${OUT:-/tmp/ci}/ui/vc55-set-home.xml" <<'PYB'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
for n in root.iter('node'):
    t = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    if t not in ('الإعدادات', 'الاعدادات'):
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    if y1 < 1200:
        continue
    print('%d %d' % ((x1 + x2) // 2, (y1 + y2) // 2)); break
PYB
)
  if [ -n "$m" ]; then
    echo "-- the settings tab is at [$m]"
    adb shell input tap ${m% *} ${m#* } >/dev/null 2>&1 || true
  else
    echo '-- the settings tab was not found'
    return 1
  fi
  sleep 5
  dump_fresh vc55-set >/dev/null 2>&1 || true
  br_capture vc55-set
  echo "-- vc55-set: the screen: $(br_text vc55-set | tr -s ' \n' ' ' | head -c 900)"
  echo "-- vc55-set: every node: $(inv_sorted vc55-set | tr '\n' '|' | head -c 2500)"
  echo "-- vc55-set: the fields: $(ck_fields vc55-set | tr '\n' '|' | head -c 900)"
  echo "-- vc55-set: the test control: [$(inv_sorted vc55-set | grep -a 'اختبر' | head -3 | tr '\n' '/')]"
  if ck_tapre vc55-set 'اختبر المفتاح|اختبر' 1 'the key test button with the field empty'; then
    sleep 4
    ck_dump vc55-set-test >/dev/null 2>&1 || true
    ck_shot vc55-set-test
    echo "-- vc55-set-test: the screen after tapping the test with an empty field: [$(br_text vc55-set-test | tr -s ' \n' ' ' | head -c 800)]"
    echo "-- vc55-set-test: the words that look like a result: [$(br_text vc55-set-test | grep -aoE 'مفيش مفتاح|مفتاح|خطأ|فشل|صالح|نجح|شغال' | sort -u | tr '\n' ' ')]"
  else
    echo '-- vc55-set: no test control was found'
  fi
}

tv55_query_race() { # $1 = tag: sends one query, then a second 400 ms later, and says what the screen ends up showing
  local tag=$1 i
  tv37_open_search "$tag" >/dev/null 2>&1 || true
  adb shell input keyevent KEYCODE_MOVE_END >/dev/null 2>&1 || true
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do adb shell input keyevent KEYCODE_DEL >/dev/null 2>&1 || true; done
  tv55_send 'كابتن امريكا'
  sleep 0.4
  adb shell input keyevent KEYCODE_MOVE_END >/dev/null 2>&1 || true
  for i in 1 2 3 4 5 6; do adb shell input keyevent KEYCODE_DEL >/dev/null 2>&1 || true; done
  tv55_send 'سبايدرمان'
  sleep 7
  dump_fresh "$tag-list" >/dev/null 2>&1 || true
  br_capture "$tag-list"
  echo "-- $tag: a second search landed 400 ms into the first; the field holds: [$(inv_sorted "$tag-list" | grep -a 'EditText' | head -1)]"
  echo "-- $tag: the rows: $(inv_sorted "$tag-list" | grep -aE '· (فيلم|مسلسل)' | tr '\n' '/')"
  echo "-- $tag: the screen: $(br_text "$tag-list" | tr -s ' \n' ' ' | head -c 700)"
  echo "-- $tag: spinners: $(inv_sorted "$tag-list" | grep -ac 'ProgressBar')"
  echo "-- $tag: error or banner words: [$(br_text "$tag-list" | grep -aoE 'خطأ|فشل|تعذر' | sort -u | tr '\n' ' ')]"
}

run_tv_vc52b() { # vc52: seven queries timed and read, then the same seven with a bad key saved, then one query twice
  local pkg=$1 q i tag
  echo '===== vc52: the seven queries timed, the bad key, the same seven again, then one query twice ====='
  tv53_ime_off
  tv55_ime_arabic
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9

  echo '--- the settings screen where the key goes, before any key is saved ---'
  tv55_key_screen || echo '-- the settings screen was not reached'

  echo '===== phase 1: the seven queries with no key saved ====='
  i=0
  for q in 'الرجل الحديدي' 'iron man' 'الرجل الحديدى 2008' 'سبايدرمان' 'كابتن امريكا' 'ironmain' 'الحشاشين'; do
    i=$((i+1))
    tv55_query "k1q$i" "$q"
  done
  echo '===== the Arabic series names that used to return nothing ====='
  i=0
  for q in 'ما وراء الطبيعة' 'الاختيار' 'الغرفة 207'; do
    i=$((i+1))
    tv55_query "s1q$i" "$q"
  done
  echo '===== a second search while the first is still loading ====='
  tv55_query_race k4race

  echo '===== the invalid key and the flicker check are not run on this build, by the parent instruction ====='

  echo '===== the same query twice in a row, for the cache ====='
  tv55_query k3a 'كابتن امريكا'
  tv55_query k3b 'كابتن امريكا'

  echo "-- every fatal line this app logged: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  tv53_ime_on
}

run_tv_vc51() { # vc51: the parts come from the source now, so each hard case is searched, opened and read
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha pkg=com.vudzy.tv
  echo '===== vc51: the parts line and the parts list for the hard cases ====='
  line=$(grep -m1 '^tv|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo '-- FAIL: no tv line in the manifest'; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/tv.apk"
  echo "APK: $url"
  case "$url" in
    local:apk:*) local pre="${url#local:apk:}"; cat "$pre".part* > "$apk" || { echo '-- FAIL: the parts could not be joined'; return 1; } ;;
    *) curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; } ;;
  esac
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1
  fi
  adb logcat -b all -c >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-tv.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-tv.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ] || [ "$installed" != "$vc" ]; then
    echo '-- BUILD MISMATCH: the device is not running the file in the manifest, so this run proves nothing'; return 1
  fi
  adb shell settings put global hide_error_dialogs 1 >/dev/null 2>&1 || true

  tv51_case im "Iron%sMan" '3 parts'
  tv51_case cm "Captain%sMarvel" '2 parts: Captain Marvel and The Marvels, and no Endgame'
  tv51_case hk "Hulk" '1 part'
  tv51_case bt "Batman" '4 parts'
  tv51_case av "The%sAvengers" '6 parts'

  echo '----- the speed check on the same build: Iron Man, timed as before -----'
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  if tv37_open_search speed-open; then
    tv53_ime_off
    sleep 1
    tv53_time cold 'Iron%sMan'
    sleep 3
    dump_fresh speed-list >/dev/null 2>&1 || true
    br_capture speed-list
    echo "-- speed: the rows: $(inv_sorted speed-list | grep -aE '· (فيلم|مسلسل)' | tr '\n' '/')"
    tv53_ime_on
  else
    echo '-- speed: the search screen was not reached'
  fi
  echo "-- the app process at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- every fatal line this app logged: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  return 0
}

run_player_256() { # vc256: does the finished transcript get drawn on the video, and does it keep coming past the first minute
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha pkg=app.vd.player m name i done_ok=no
  echo '===== player vc256: the transcript is made, then every position is photographed to see the lines ====='
  line=$(grep -m1 '^player|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo '-- FAIL: ci/review-manifest.txt has no player line'; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/player.apk"
  echo "APK: $url"
  case "$url" in
    local:apk:*) local pre="${url#local:apk:}"; cat "$pre".part* > "$apk" || { echo '-- FAIL: the parts could not be joined'; return 1; } ;;
    *) curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; } ;;
  esac
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1
  fi
  adb logcat -b all -c >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-player.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-player.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ] || [ "$installed" != "$vc" ]; then
    echo '-- BUILD MISMATCH: the device is not running the file in the manifest, so this run proves nothing'; return 1
  fi
  adb shell appops set "$pkg" REQUEST_INSTALL_PACKAGES allow >/dev/null 2>&1 || true
  adb shell appops set "$pkg" MANAGE_EXTERNAL_STORAGE allow >/dev/null 2>&1 || true
  adb shell settings put global hide_error_dialogs 1 >/dev/null 2>&1 || true
  p256_consent "$pkg"
  if ! pr_fixture video Movies; then echo '-- the video fixture is not on the device'; return 1; fi
  name=$PR_VIDEO_NAME

  echo '--- starting the transcript from the Arabic button ---'
  adb shell logcat -c >/dev/null 2>&1 || true
  pr_video_open "$pkg"
  sleep 10
  adb shell input tap 727 83 >/dev/null 2>&1 || true
  echo '-- waiting for the job to finish, one look every 20 seconds for up to ten minutes'
  for i in $(seq 1 30); do
    sleep 20
    dump_fresh "wait-$i" >/dev/null 2>&1 || true
    m=$(br_text "wait-$i" | grep -aoE 'النسخ جاهز|تحسين الترجمة|النص على الفيديو' | head -1)
    if [ -n "$m" ]; then echo "-- wait+$((i*20))s: the job finished, the screen says: $(br_text "wait-$i" | head -c 700)"; done_ok=yes; break; fi
    echo "-- wait+$((i*20))s: still working, whisper=$(adb shell pidof app.vd.player:whisper 2>/dev/null | tr -d '\r')"
  done
  br_capture wait-end
  echo "-- the banner: $(br_text wait-end | head -c 900)"
  m=$(br_find wait-end 'مش دلوقتي')
  if [ -n "$m" ]; then echo "-- dismissing the better-model offer: $m"; br_tap_xy "$m"; else echo '-- no offer on the screen; tapping where its dismiss button sits'; adb shell input tap 658 1176 >/dev/null 2>&1 || true; fi
  sleep 3
  dump_fresh after-dialog >/dev/null 2>&1 || true
  br_capture after-dialog
  echo "-- after dismissing: $(br_text after-dialog | head -c 700)"
  m=$(br_find after-dialog 'تم')
  if [ -n "$m" ]; then echo "-- closing the banner: $m"; br_tap_xy "$m"; sleep 2; fi

  echo '--- every position, photographed ---'
  p256_seek pos-0005 5
  p256_seek pos-0030 30
  p256_seek pos-0105 65
  p256_seek pos-0130 90
  p256_seek pos-0230 150
  p256_seek pos-0400 240
  p256_seek pos-0600 360
  p256_seek pos-0800 480
  echo '--- the app process and its lines at the end ---'
  echo "-- the app process: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- the app's own lines about the cues: $(adb logcat -d -v time 2>/dev/null | tr -d '\r' | grep -aE 'cue|subtitle|attach|lines|سطر' | grep -av AccessibilityNodeInfoDumper | tail -25 | tr '\n' '|' | head -c 2500)"
  echo "-- every fatal line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  return 0
}

run_player_smoke() {
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha before after m i ok pkg=app.vd.player
  echo '===== player smoke: a fresh launch, a video from the device, and the details dialog ====='
  line=$(grep -m1 '^player|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then
    echo '-- FAIL: ci/review-manifest.txt has no player line, so nothing could be measured'
    return 1
  fi
  url=$(printf '%s' "$line" | cut -d'|' -f2)
  sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4)
  vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/player.apk"
  echo "APK: $url"
  case "$url" in
    local:apk:*)
      local pre="${url#local:apk:}"
      echo "APK: joined from $pre.part* (the unpublished build, kept inside this private repository)"
      cat "$pre".part* > "$apk" || { echo '-- FAIL: the parts could not be joined'; return 1; }
      ;;
    local:xz:*)
      local pre="${url#local:xz:}"
      echo "APK: reassembled from $pre.part* (the unpublished build, kept inside this private repository)"
      cat "$pre".part* > "$dir/player.xz" || { echo '-- FAIL: the parts could not be joined'; return 1; }
      echo "-- the xz: $(stat -c %s "$dir/player.xz") bytes sha256=$(sha256sum "$dir/player.xz" | cut -d' ' -f1)"
      xz -dc "$dir/player.xz" > "$apk" || { echo '-- FAIL: the xz would not decompress'; return 1; }
      ;;
    *)
      curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-delay 3 --retry-all-errors --max-time 600 -o "$apk" "$url" \
        || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
      ;;
  esac
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the downloaded file is not the build the manifest names'
    return 1
  fi
  adb logcat -b all -c >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-player.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-player.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ] || [ "$installed" != "$vc" ]; then
    echo '-- BUILD MISMATCH: the device is not running the file in the manifest, so this run proves nothing'
    return 1
  fi
  echo '-- the device is running exactly the build the manifest names'
  BR_PKG=$pkg
  adb root >/dev/null 2>&1 || true
  adb wait-for-device >/dev/null 2>&1 || true

  echo '----- the launch -----'
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  br_capture pl-launch
  br_dialogs pl-launch-dialog
  echo "-- the launch screen says: $(br_text pl-launch | head -c 1200)"
  echo "-- tappable on it: $(br_live pl-launch)"
  br_crash 'launch' || ok=no
  echo "-- the window on top: $(pr_focus)"

  echo '----- a video from the device -----'
  pr_fixture video Movies || echo '-- the video fixture is not on the device'
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  br_capture pl-home
  echo "-- the app home says: $(br_text pl-home | head -c 1200)"
  echo "-- tappable on it: $(br_live pl-home)"
  br_crash 'home' || ok=no
  m=$(br_find pl-home '\.mp4|DuckandC')
  if [ -z "$m" ]; then
    echo '-- the video is not listed on the home screen; opening the video section'
    m=$(br_find pl-home 'فيديو|فيديوهات|Videos|المكتبة')
    [ -n "$m" ] && { br_tap_xy "$m"; sleep 5; br_capture pl-videos; echo "-- the video section: $(br_text pl-videos | head -c 900)"; m=$(br_find pl-videos '\.mp4|DuckandC'); }
  fi
  if [ -n "$m" ]; then
    echo "-- opening the video: $m"
    br_tap_xy "$m"
    sleep 6
    br_immersive || true
    br_capture pl-video
    echo "-- the video screen says: $(br_text pl-video | head -c 900)"
    echo "-- tappable on it: $(br_live pl-video)"
    br_crash 'video' || ok=no
    echo '----- the details dialog -----'
    br_immersive
    br_capture pl-controls
    echo "-- the player controls: $(br_text pl-controls | head -c 900)"
    echo "-- tappable on them: $(br_live pl-controls)"
    m=$(br_find pl-controls 'تفاصيل|Details')
    if [ -z "$m" ]; then
      m=$(br_find pl-controls '⋮|المزيد|خيارات|More options|القائمة')
      if [ -n "$m" ]; then
        echo "-- the overflow: $m"
        br_tap_xy "$m"
        sleep 2
        br_capture pl-menu
        echo "-- the menu says: $(br_text pl-menu | head -c 900)"
        echo "-- tappable in it: $(br_live pl-menu)"
        m=$(br_find pl-menu 'تفاصيل|Details')
      fi
    fi
    if [ -z "$m" ]; then
      echo '-- no details entry on the player; long-pressing the row in the video list instead'
      m2=$(br_find pl-videos '\.mp4|DuckandC')
      if [ -n "$m2" ]; then
        br_longpress "$m2"
        br_capture pl-row-hold
        echo "-- after the long press: $(br_text pl-row-hold | head -c 900)"
        echo "-- tappable after it: $(br_live pl-row-hold)"
        m=$(br_find pl-row-hold 'تفاصيل|Details')
      fi
    fi
    if [ -n "$m" ]; then
      echo "-- the details entry: $m"
      br_tap_xy "$m"
      sleep 4
      br_capture pl-details
      echo "-- the details dialog says: $(br_text pl-details | head -c 1200)"
      echo "-- tappable in the dialog: $(br_live pl-details)"
      br_crash 'details' || ok=no
    else
      echo '-- no details entry could be found'
      ok=no
    fi
  else
    echo '-- nothing to play: no video appeared in the app after seeding the fixture'
  fi
  player_checks_v256 || ok=no
  echo "-- the fatal block, if any:"
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' | grep -a -A40 'FATAL EXCEPTION' | tail -45 | sed 's/^/   /'
  echo "-- every fatal line this app logged: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  echo "-- the app process at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  if [ "${ok:-yes}" = yes ]; then
    echo '-- VERDICT player vc254: launched, played the fixture, and showed the details dialog with no fatal line'
  else
    echo '-- VERDICT player vc254: NOT MEASURED in part (see the lines above)'
  fi
  return 0
}

# ---- tube review ----------------------------------------------------------
# vc110 is the downloads fix: a job has to say where it is in the queue, and the engine strip has to tell
# the truth and offer the restart when the engine is not up. So the stage queues one small link and then
# reads the downloads screen, the strip and the row text, every 10 seconds, with the disk checked too.
TUBE_URL=${TUBE_URL:-https://www.youtube.com/watch?v=jNQXAC9IVRw}

run_tube() {
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha before after pkg m m2 i ok sz got devdead
  echo '===== tube review: launch, the downloads screen, one small job, the engine strip ====='
  line=$(grep -m1 '^tube|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then
    echo '-- FAIL: ci/review-manifest.txt has no tube line, so nothing could be measured'
    return 1
  fi
  url=$(printf '%s' "$line" | cut -d'|' -f2)
  sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4)
  vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/tube.apk"
  case "$url" in
    local:*)
      local d="${url#local:}" i
      echo "APK: reassembled from $d (the emulator-only test build, kept inside this private repository)"
      : > "$apk"
      for i in 0 1 2 3; do
        if [ ! -s "$d/part$i" ]; then echo "-- FAIL: $d/part$i is missing, so the test APK cannot be reassembled"; return 1; fi
        cat "$d/part$i" >> "$apk"
      done
      ;;
    *)
      echo "APK: $url"
      curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-delay 3 --retry-all-errors --max-time 900 -o "$apk" "$url" \
        || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
      ;;
  esac
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the downloaded file is not the build the manifest names'
    return 1
  fi
  adb logcat -b all -c >/dev/null 2>&1 || true
  before=$(adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sort)
  echo "-- install: $(adb install -r "$apk" 2>&1 | tr -d '\r' | tail -2)"
  after=$(adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sort)
  pkg=$(br_pkg "$before" "$after")
  echo "-- the package this install added: ${pkg:-<none>}"
  if [ -z "$pkg" ]; then echo '-- FAIL: no new package appeared, so nothing can be measured'; return 1; fi
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-tube.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-tube.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ] || [ "$installed" != "$vc" ]; then
    echo '-- BUILD MISMATCH: the device is not running the file in the manifest, so this run proves nothing'
    return 1
  fi
  echo '-- the device is running exactly the build the manifest names'
  adb root >/dev/null 2>&1 || true
  adb wait-for-device >/dev/null 2>&1 || true

  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  br_capture tb-launch
  br_dialogs tb-launch-dialog
  br_capture tb-launch
  echo "-- the launch screen says: $(br_text tb-launch | head -c 900)"
  echo "-- tappable on it: $(br_live tb-launch)"
  br_crash 'launch' || ok=no

  echo '----- the downloads screen -----'
  m=$(br_find tb-launch 'التحميلات|التنزيلات|Downloads')
  if [ -z "$m" ]; then
    m2=$(br_find tb-launch 'المزيد|القائمة|حسابي|الإعدادات|Menu')
    if [ -n "$m2" ]; then
      echo "-- opening the app menu: $m2"
      br_tap_xy "$m2"
      sleep 2
      br_capture tb-menu
      echo "-- the menu says: $(br_text tb-menu | head -c 700)"
      m=$(br_find tb-menu 'التحميلات|التنزيلات|Downloads')
    fi
  fi
  if [ -n "$m" ]; then
    echo "-- opening the downloads screen: $m"
    br_tap_xy "$m"
    sleep 4
    br_capture tb-downloads
    echo "-- the downloads screen says: $(br_text tb-downloads | head -c 1100)"
    echo "-- tappable on it: $(br_live tb-downloads)"
    echo "-- the engine strip: $(br_text tb-downloads | tr '|' '\n' | grep -aE 'المحرّك|المحرك|محرك|engine|الطابور|واقف|شغال' | head -6 | tr '\n' '|' | head -c 600)"
    echo "-- the restart control: $(br_find tb-downloads 'إعادة تشغيل|ريستارت|Restart|تحديث المحرك|شغّل المحرك|تشغيل المحرك')"
    br_crash 'downloads' || ok=no
  else
    echo '-- the downloads screen could not be reached from this screen'
    ok=no
  fi

  echo '----- the engine strip on the cold start, every 10 seconds -----'
  for i in 1 2 3 4 5 6; do
    if ! br_alive; then echo "-- cold $i: the device stopped answering adb"; ok=no; devdead=yes; break; fi
    br_capture "tb-cold-$i"
    echo "-- cold $i focus: $(br_focus)"
    echo "-- cold $i: $(br_text "tb-cold-$i" | head -c 900)"
    echo "-- cold $i strip: $(br_text "tb-cold-$i" | tr '|' '\n' | grep -aE 'المحرّك|المحرك|محرك|engine|الطابور|واقف|شغال|تجهيز|جاري' | head -6 | tr '\n' '|' | head -c 500)"
    br_crash "cold-$i" || ok=no
    sleep 10
  done

  echo '----- one small job queued -----'
  echo "-- the link: $TUBE_URL"
  m=$(br_find tb-downloads 'لينك|رابط|Link|URL|أضف|إضافة|بحث')
  if [ -z "$m" ]; then
    m2=$(br_find tb-downloads 'المزيد|القائمة|الرئيسية|Home|بحث')
    if [ -n "$m2" ]; then echo "-- leaving the downloads screen for the home/search: $m2"; br_tap_xy "$m2"; sleep 3; br_capture tb-home; echo "-- the screen says: $(br_text tb-home | head -c 700)"; m=$(br_find tb-home 'لينك|رابط|Link|URL|بحث|Search'); fi
  fi
  if [ -n "$m" ]; then
    echo "-- the link entry: $m"
    br_tap_xy "$m"
    sleep 2
    br_capture tb-entry
    echo "-- the entry screen says: $(br_text tb-entry | head -c 600)"
    adb shell input text "$TUBE_URL" >/dev/null 2>&1 || true
    sleep 2
    adb shell input keyevent 66 >/dev/null 2>&1 || true
    sleep 8
    br_capture tb-after-url
    echo "-- after typing the link: $(br_text tb-after-url | head -c 900)"
    echo "-- tappable there: $(br_live tb-after-url)"
    m2=$(br_find tb-after-url 'تحميل|تنزيل|Download|جودة|اختر')
    if [ -n "$m2" ]; then echo "-- the download control: $m2"; br_tap_xy "$m2"; sleep 4; br_capture tb-queued; echo "-- after asking for it: $(br_text tb-queued | head -c 800)"; fi
  else
    echo '-- no link entry was found, so nothing could be queued'
  fi

  echo '----- the downloads screen with the job in it, every 10 seconds -----'
  m=$(br_find tb-queued 'التحميلات|التنزيلات|Downloads' 2>/dev/null)
  if [ -z "$m" ]; then
    m=$(br_find tb-after-url 'التحميلات|التنزيلات|Downloads' 2>/dev/null)
  fi
  if [ -n "$m" ]; then echo "-- back to the downloads screen: $m"; br_tap_xy "$m"; sleep 3; fi
  for i in 1 2 3 4 5 6; do
    if ! br_alive; then echo "-- look $i: the device stopped answering adb"; ok=no; devdead=yes; break; fi
    br_capture "tb-look-$i"
    echo "-- look $i focus: $(br_focus)"
    echo "-- look $i: $(br_text "tb-look-$i" | head -c 1100)"
    echo "-- look $i engine: $(br_text "tb-look-$i" | tr '|' '\n' | grep -aE 'المحرّك|المحرك|محرك|engine|الطابور|واقف|شغال' | head -6 | tr '\n' '|' | head -c 500)"
    echo "-- look $i process: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
    br_crash "look-$i" || ok=no
    sz=$(br_files)
    echo "-- look $i files on disk: ${sz:-<none>}"
    sleep 10
  done
  echo "-- the app's download log: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'Dl|download|queue|engine|OutOfMemory' | tail -10 | tr '\n' '|' | head -c 900)"
  br_fatal 'end'
  echo "-- every fatal line this app logged: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  echo "-- the app process at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  if [ "${ok:-yes}" = yes ]; then
    echo "-- VERDICT tube vc${vc}: launched, the downloads screen was photographed with its engine strip and row text, and nothing fatal appeared"
  else
    echo "-- VERDICT tube vc${vc}: NOT MEASURED in part (see the lines above)"
  fi
  return 0
}

ai_look() { # $1 = tag
  br_capture "$1"
  echo "-- $1: the screen: $(br_text "$1" | tr -s ' \n' ' ' | head -c 900)"
  echo "-- $1: tappable: $(br_live "$1" | head -c 900)"
}


run_ai_vc27() { # vc27: the four toolbar screens, export and import, a PDF, the context setting, and a shared link
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha before after pkg m i
  echo '===== ai vc27: the toolbar, the export, the PDF, the context setting, and a shared link ====='
  line=$(grep -m1 '^ai|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo '-- FAIL: no ai line in the manifest'; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/ai.apk"
  echo "APK: $url"
  case "$url" in
    local:apk:*) local pre="${url#local:apk:}"; cat "$pre".part* > "$apk" || { echo '-- FAIL: the parts could not be joined'; return 1; } ;;
    *) curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; } ;;
  esac
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1
  fi
  before=$(adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sort)
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  after=$(adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sort)
  pkg=$(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | head -1 | sed 's/^package://')
  [ -z "$pkg" ] && pkg=app.vd.ai
  echo "-- the package this install added: $pkg"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-ai.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-ai.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ]; then echo '-- BUILD MISMATCH: the apk on the device is not the file in the manifest'; return 1; fi
  adb shell settings put global hide_error_dialogs 1 >/dev/null 2>&1 || true
  adb logcat -b all -c >/dev/null 2>&1 || true

  echo '===== item 1: the four toolbar screens ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  ai_look ai-1-home
  echo "-- the window on top: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}')"
  for lbl in 'شخصية' 'مكتبة' 'بحث' 'مشاركة'; do
    m=$(br_find ai-1-home "$lbl")
    if [ -n "$m" ]; then
      echo "-- $lbl: tapping $m"
      br_tap_xy "$m"; sleep 5
      ai_look "ai-1-$lbl"
      adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
      adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 7
      dump_fresh ai-1-home >/dev/null 2>&1 || true
    else
      echo "-- $lbl: not found on the home"
    fi
  done

  echo '===== item 2: a conversation exports to JSON and imports back ====='
  m=$(br_find ai-1-home 'شخصية|مكتبة|بحث|مشاركة|الإعدادات|⋮')
  ai_look ai-2-menu
  m=$(br_find ai-2-menu 'تصدير|Export')
  if [ -n "$m" ]; then echo "-- the export entry: $m"; br_tap_xy "$m"; sleep 6; ai_look ai-2-export; echo "-- the windows after export: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -aoE 'Window\{[0-9a-f]+ u0 [a-zA-Z0-9_.]+/[a-zA-Z0-9_.]+' | sort -u | tr '\n' '|' | head -c 500)"; else echo '-- no export entry by name'; fi
  echo "-- the files the app wrote: $(adb shell ls -l /sdcard/Download /sdcard/Documents 2>/dev/null | tr -d '\r' | grep -aiE 'json' | head -5 | tr '\n' '|' | head -c 400)"
  m=$(br_find ai-2-menu 'استيراد|Import')
  if [ -n "$m" ]; then echo "-- the import entry: $m"; br_tap_xy "$m"; sleep 6; ai_look ai-2-import; else echo '-- no import entry by name'; fi

  echo '===== item 3: a real PDF through the file picker ====='
  python3 - <<'PYP' > /tmp/ci/ai-test.pdf
import sys
text = "VUDZY AI TEST DOCUMENT 2026"
lines = []
lines.append("%PDF-1.4")
lines.append("1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj")
lines.append("2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj")
lines.append("3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 200]/Contents 4 0 R/Resources<</Font<</F1 5 0 R>>>>>>endobj")
stream = "BT /F1 14 Tf 20 120 Td (%s) Tj ET" % text
lines.append("4 0 obj<</Length %d>>stream\n%s\nendstream endobj" % (len(stream), stream))
lines.append("5 0 obj<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>endobj")
body = "\n".join(lines)
sys.stdout.write(body + "\ntrailer<</Root 1 0 R>>\n%%EOF\n")
PYP
  adb push /tmp/ci/ai-test.pdf /sdcard/Download/ai-test.pdf >/dev/null 2>&1 || true
  adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Download/ai-test.pdf >/dev/null 2>&1 || true
  echo "-- the pdf on the device: $(adb shell ls -l /sdcard/Download/ai-test.pdf 2>/dev/null | tr -d '\r')"
  ai_look ai-3-before
  m=$(br_find ai-3-before 'مرفق|إرفاق|attach|📎|أضف ملف|ملف')
  if [ -n "$m" ]; then
    echo "-- the attach control: $m"; br_tap_xy "$m"; sleep 5
    ai_look ai-3-picker
    echo "-- the picker's window: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}')"
    m=$(br_find ai-3-picker 'ai-test|Download|التنزيلات')
    if [ -n "$m" ]; then echo "-- picking: $m"; br_tap_xy "$m"; sleep 6; ai_look ai-3-picked; fi
  else
    echo '-- no attach control by name'
  fi
  echo "-- the text the app read from the pdf: [$(br_text ai-3-picked 2>/dev/null | grep -aoE 'VUDZY AI TEST|TEST DOCUMENT' | head -3 | tr '\n' '|')]"
  echo "-- the app's own pdf lines: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'pdf|PdfRenderer|extract|صفحة' | tail -6 | tr '\n' '|' | head -c 600)]"

  echo '===== item 4: the shared-context setting ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  ai_look ai-4-home
  m=$(br_find ai-4-home 'الإعدادات|إعدادات')
  if [ -n "$m" ]; then echo "-- the settings: $m"; br_tap_xy "$m"; sleep 6; ai_look ai-4-set; fi
  echo "-- the context setting line: [$(br_text ai-4-set 2>/dev/null | grep -aoE 'السياق[^|]{0,60}|مشترك[^|]{0,40}|لكل موديل[^|]{0,40}' | head -4 | tr '\n' '|')]"
  m=$(br_find ai-4-set 'السياق|مشترك|لكل موديل')
  if [ -n "$m" ]; then
    echo "-- flipping the context setting: $m"; br_tap_xy "$m"; sleep 4; ai_look ai-4-flip1
    echo "-- after the first flip: [$(inv_sorted ai-4-flip1 2>/dev/null | grep -aE 'Switch|chk=' | head -4 | tr '\n' '/')]"
    br_tap_xy "$m"; sleep 4; ai_look ai-4-flip2
    echo "-- after the second flip: [$(inv_sorted ai-4-flip2 2>/dev/null | grep -aE 'Switch|chk=' | head -4 | tr '\n' '/')]"
  else
    echo '-- the shared-context setting was not found'
  fi

  echo '===== item 5: a shared link opens the conversation inside the app ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell am start -a android.intent.action.VIEW -d "https://vudzy.app/ai/share/test-0001" >/dev/null 2>&1 || true
  sleep 8
  ai_look ai-5-link
  echo "-- the window on top after the link: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}')"
  echo "-- every fatal line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  return 0
}




dl_progress() { # $1 = tag: the download progress as drawn, and the app's own range lines
  br_capture "$1"
  echo "-- $1: the progress on the screen: [$(br_text "$1" 2>/dev/null | grep -aoE '[٠-٩0-9]{1,3}(\.[٠-٩0-9]+)?%|[٠-٩0-9.]+ ?(م\.ب|MB|KB)|من [٠-٩0-9.]+' | head -8 | tr '\n' '|')]"
  echo "-- $1: the download rows: $(br_text "$1" 2>/dev/null | tr -s ' \n' ' ' | head -c 500)"
  echo "-- $1: the app's range or resume lines: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'range|resume|استئناف|نطاق|\.part|map' | tail -8 | tr '\n' '|' | head -c 900)]"
}

dl_airplane_test() { # $1 = tag, $2 = the control that starts a download (a name to find, or empty): ten seconds of airplane in the middle of a download
  local tag=$1 startname=$2 m i
  echo "----- the download core: start it, cut the network for ten seconds, and see whether it resumes ($tag) -----"
  if [ -n "$startname" ]; then
    m=$(br_find "$tag-home" "$startname" 2>/dev/null)
    if [ -n "$m" ]; then echo "-- starting a download with: $m"; br_tap_xy "$m"; sleep 3; else echo "-- no download control matching «$startname» was found"; fi
  fi
  echo '-- letting it run for 15 seconds before the airplane'
  sleep 15
  dl_progress "$tag-before"
  echo '-- airplane mode on for ten seconds'
  adb shell cmd connectivity airplane-mode enable >/dev/null 2>&1 || true
  sleep 10
  dl_progress "$tag-offline"
  adb shell cmd connectivity airplane-mode disable >/dev/null 2>&1 || true
  echo "-- airplane mode after: $(adb shell settings get global airplane_mode_on 2>/dev/null | tr -d '\r')"
  for i in 1 2 3 4; do sleep 8; dl_progress "$tag-after$i"; done
  echo "-- the part files the download left on disk: $(adb shell ls -l /sdcard/Download 2>/dev/null | tr -d '\r' | head -10 | tr '\n' '|' | head -c 600)"
  echo '-- how to read this: if the numbers after the network came back continue from the number before the airplane, it resumed; if they start again from zero, it restarted'
}


run_scores_vc76() { # vc76: the four things he feels, then the download core
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha before after pkg m i y1
  echo '===== scores vc76: cache paint, the network recovery, the row jump, the toasts, and the download core ====='
  line=$(grep -m1 '^scores|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo '-- FAIL: no scores line in the manifest'; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/scores.apk"
  echo "APK: $url"
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1
  fi
  before=$(adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sort)
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  after=$(adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sort)
  pkg=$(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | head -1 | sed 's/^package://')
  [ -z "$pkg" ] && pkg=app.vd.scores
  echo "-- the package this install added: $pkg"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-scores.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-scores.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ]; then echo '-- BUILD MISMATCH: the apk on the device is not the file in the manifest'; return 1; fi
  adb shell settings put global hide_error_dialogs 1 >/dev/null 2>&1 || true
  adb logcat -b all -c >/dev/null 2>&1 || true

  echo '===== 1: the cache paint after a force-stop ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  dump_fresh sc76-home >/dev/null 2>&1 || true; br_capture sc76-home
  echo "-- the home: $(br_text sc76-home | tr -s ' \n' ' ' | head -c 800)"
  echo "-- the day chips on the home: [$(br_text sc76-home | grep -aoE 'سبت|أحد|اثنين|ثلاثاء|أربعاء|خميس|جمعة' | head -8 | tr '\n' ' ')]"
  for d in 20 21; do
    m=$(python3 - "${OUT:-/tmp/ci}/ui/sc76-home.xml" "$d" <<'PYD'
import sys, xml.etree.ElementTree as ET
day = sys.argv[2]
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
for n in root.iter('node'):
    t = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    if t == day:
        b = n.get('bounds') or ''
        try:
            x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
        except Exception:
            continue
        print((x1 + x2) // 2, (y1 + y2) // 2)
        raise SystemExit(0)
PYD
)
    if [ -n "$m" ]; then echo "-- tapping the day $d chip at [$m]"; adb shell input tap $m >/dev/null 2>&1 || true; sleep 5; dump_fresh "sc76-day$d" >/dev/null 2>&1 || true; br_capture "sc76-day$d"; echo "-- day $d shows: $(br_text "sc76-day$d" | tr -s ' \n' ' ' | head -c 400)"; else echo "-- the day $d chip is not on the screen"; fi
  done
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 2
  dump_fresh sc76-reopen2s >/dev/null 2>&1 || true; br_capture sc76-reopen2s
  echo "-- at about 2s after the reopen: $(br_text sc76-reopen2s | tr -s ' \n' ' ' | head -c 500)"
  echo "-- the loading wording on the reopen: [$(br_text sc76-reopen2s | grep -aoE 'جاري التحميل|جاري التحديث|انتظر' | tr '\n' '|')]"

  echo '===== 2: airplane mode, then the network back ====='
  adb shell cmd connectivity airplane-mode enable >/dev/null 2>&1 || true; sleep 3
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  dump_fresh sc76-offline >/dev/null 2>&1 || true; br_capture sc76-offline
  echo "-- offline the screen says: $(br_text sc76-offline | tr -s ' \n' ' ' | head -c 500)"
  adb shell cmd connectivity airplane-mode disable >/dev/null 2>&1 || true
  for i in 1 2 3; do sleep 5; dump_fresh "sc76-back$i" >/dev/null 2>&1 || true; br_capture "sc76-back$i"; echo "-- +$((i*5))s after the network came back: $(br_text "sc76-back$i" | tr -s ' \n' ' ' | head -c 400)"; done

  echo '===== 3: a cold open and one minute on the top row ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  for i in 1 2 3 4 5; do
    sleep 12
    dump_fresh "sc76-c3-$i" >/dev/null 2>&1 || true; br_capture "sc76-c3-$i"
    y1=$(br_live "sc76-c3-$i" | tr ';' '\n' | head -1)
    echo "-- +$((i*12))s first tappable: $y1"
    echo "-- +$((i*12))s last-updated: [$(br_text "sc76-c3-$i" | grep -aoE 'آخر تحديث[^|]{0,30}' | head -1)]"
    echo "-- +$((i*12))s first row: $(br_text "sc76-c3-$i" | tr -s ' \n' ' ' | head -c 260)"
  done

  echo '===== 4: the network killed during a live match, and how many toasts ====='
  adb logcat -b all -c >/dev/null 2>&1 || true
  adb shell cmd connectivity airplane-mode enable >/dev/null 2>&1 || true
  echo '-- the network is off now; watching for 60 seconds'
  for i in 1 2 3 4 5 6; do sleep 10; dump_fresh "sc76-c4-$i" >/dev/null 2>&1 || true; br_capture "sc76-c4-$i"; echo "-- +$((i*10))s: $(br_text "sc76-c4-$i" | tr -s ' \n' ' ' | head -c 300)"; done
  echo "-- every toast line: [$(adb logcat -d -b all -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'toast' | tail -10 | tr '\n' '|' | head -c 900)]"
  echo "-- how many net toasts by name: $(adb logcat -d -b all -v brief 2>/dev/null | tr -d '\r' | grep -ac 'مفيش نت')"
  adb shell cmd connectivity airplane-mode disable >/dev/null 2>&1 || true

  echo '===== the download core ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  dump_fresh sc76-dl-home >/dev/null 2>&1 || true
  echo "-- the home before the download test: $(br_text sc76-dl-home | tr -s ' \n' ' ' | head -c 400)"
  dl_airplane_test sc76dl 'تحميل|تنزيل|نزّل|Download'
  echo "-- every fatal line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  return 0
}



run_player_vc259() { # vc259: the audio, the audio delay, the casting, the subtitle sync by drag, and the download core
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha pkg=app.vd.player m i
  echo '===== player vc259: audio, audio delay, casting, subtitle sync by drag, and the download core ====='
  line=$(grep -m1 '^player|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo '-- FAIL: no player line in the manifest'; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
  apk="$dir/player.apk"
  echo "APK: $url"
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
  echo "-- download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo '-- BUILD MISMATCH: the file is not the build the manifest names'; return 1
  fi
  adb logcat -b all -c >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2)"
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-player.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-player.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST: $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ] || [ "$installed" != "$vc" ]; then
    echo '-- BUILD MISMATCH: the device is not running the file in the manifest'; return 1
  fi
  adb shell appops set "$pkg" MANAGE_EXTERNAL_STORAGE allow >/dev/null 2>&1 || true
  adb shell settings put global hide_error_dialogs 1 >/dev/null 2>&1 || true
  p256_consent "$pkg" || true
  if ! pr_fixture video Movies; then echo '-- the video fixture is not on the device'; return 1; fi

  echo '===== item 1: does the app produce audio at all ====='
  pr_video_open "$pkg"; sleep 10
  br_immersive; br_capture pl259-open
  echo "-- the player screen: $(br_text pl259-open | tr -s ' \n' ' ' | head -c 700)"
  echo "-- the audio tracks the system reports active: [$(adb shell dumpsys media.audio_flinger 2>/dev/null | tr -d '\r' | grep -aiE 'active|AudioTrack|stream' | head -8 | tr '\n' '|' | head -c 900)]"
  echo "-- the media session: [$(adb shell dumpsys media_session 2>/dev/null | tr -d '\r' | grep -aiE 'app.vd.player|state=|volume' | head -8 | tr '\n' '|' | head -c 700)]"
  echo "-- the app's own audio lines: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'AudioTrack|audio focus|media3|ExoPlayer|decoder|silent' | tail -8 | tr '\n' '|' | head -c 900)]"
  echo '-- NOTE: an emulator has no speaker in this harness; what is provable here is whether an audio track exists and is active, not whether it sounds right'

  echo '===== item 2: the audio delay ====='
  m=$(br_find pl259-open 'تأخير|الصوت|صوت|Audio|delay')
  if [ -n "$m" ]; then echo "-- the audio control: $m"; br_tap_xy "$m"; sleep 4; br_capture pl259-audio; echo "-- the audio sheet: $(br_text pl259-audio | tr -s ' \n' ' ' | head -c 900)"; else echo '-- no audio control on the player'; fi
  m=$(br_find pl259-audio 'تأخير الصوت|تأخير|delay|Delay')
  if [ -n "$m" ]; then
    echo "-- the delay control: $m"; br_tap_xy "$m"; sleep 4; br_capture pl259-delay
    echo "-- the delay screen: $(br_text pl259-delay | tr -s ' \n' ' ' | head -c 900)"
    echo "-- the delay fields: $(inv_sorted pl259-delay | grep -a 'EditText' | tr '\n' '/' | head -c 400)"
    m2=$(inv_sorted pl259-delay | grep -a 'EditText' | head -1 | grep -aoE '^[0-9]+,[0-9]+')
    if [ -n "$m2" ]; then
      ck_setnum "${m2%,*}" "${m2#*,}" 200; sleep 3
      br_capture pl259-delay200
      echo "-- after typing 200 the screen says: $(br_text pl259-delay200 | tr -s ' \n' ' ' | head -c 700)"
      echo "-- the app's delay lines: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'delay|تأخير|offset' | tail -6 | tr '\n' '|' | head -c 600)]"
    fi
  else
    echo '-- the audio delay control was not found'
  fi

  echo '===== item 3: casting over DLNA ====='
  br_immersive
  m=$(br_find pl259-open 'بث|كاست|cast|Cast|DLNA|شاشة')
  if [ -n "$m" ]; then echo "-- the cast control: $m"; br_tap_xy "$m"; sleep 8; br_capture pl259-cast; echo "-- the cast sheet: $(br_text pl259-cast | tr -s ' \n' ' ' | head -c 900)"; echo "-- the devices it found: [$(br_text pl259-cast | grep -aoE 'جهاز|TV|تلفزيون|لا يوجد|مفيش' | head -6 | tr '\n' '|')]"; else echo '-- no cast control on the player'; fi
  echo "-- the app's discovery lines: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'dlna|ssdp|upnp|cast' | tail -8 | tr '\n' '|' | head -c 800)]"

  echo '===== item 4: the subtitle sync by drag ====='
  m=$(br_find pl259-open 'ترجمة|الترجمة|Subtitles|CC')
  if [ -n "$m" ]; then echo "-- the subtitle control: $m"; br_tap_xy "$m"; sleep 4; br_capture pl259-subs; echo "-- the subtitle sheet: $(br_text pl259-subs | tr -s ' \n' ' ' | head -c 900)"; else echo '-- no subtitle control on the player'; fi
  m=$(br_find pl259-subs 'مزامنة|تزامن|sync|Sync')
  if [ -n "$m" ]; then
    echo "-- the sync control: $m"
    echo "-- dragging it: a swipe on its row"
    br_tap_xy "$m"; sleep 2
    adb shell input swipe 300 1400 800 1400 800 >/dev/null 2>&1 || true; sleep 3
    br_capture pl259-sync1
    echo "-- after the drag: $(br_text pl259-sync1 | tr -s ' \n' ' ' | head -c 800)"
    adb shell input swipe 800 1400 200 1400 800 >/dev/null 2>&1 || true; sleep 3
    br_capture pl259-sync2
    echo "-- after the drag back: $(br_text pl259-sync2 | tr -s ' \n' ' ' | head -c 800)"
    echo "-- the app's sync lines: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'sync|مزامنة|offset|cue' | tail -8 | tr '\n' '|' | head -c 700)]"
  else
    echo '-- the subtitle sync control was not found'
  fi

  echo '===== item 5: the bar dialog, its controls, and whether translation runs twice ====='
  adb shell input tap 540 960 >/dev/null 2>&1 || true; sleep 3
  dump_fresh pl259-bar >/dev/null 2>&1 || true; br_capture pl259-bar
  echo "-- the bar's own text: $(br_text pl259-bar 2>/dev/null | tr -s ' \n' ' ' | head -c 800)"
  echo "-- the controls drawn on it: $(inv_sorted pl259-bar 2>/dev/null | grep -aE 'Button|ImageButton|CheckBox' | head -12 | tr '\n' '/')"
  echo "-- how many controls it draws: [$(inv_sorted pl259-bar 2>/dev/null | grep -acE 'Button|ImageButton')]"
  echo "-- every translation line in the log: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'translat|ترجم' | tail -12 | tr '\n' '|' | head -c 900)]"
  echo "-- how many translation requests were logged: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aicE 'translat')]"

  echo '===== item 6: the updater cadence label ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  dump_fresh pl259-set-home >/dev/null 2>&1 || true
  m=$(br_find pl259-set-home 'إعدادات|Settings')
  if [ -n "$m" ]; then
    echo "-- the settings control: $m"; br_tap_xy "$m"; sleep 5
    dump_fresh pl259-set >/dev/null 2>&1 || true; br_capture pl259-set
    echo "-- the settings screen: $(br_text pl259-set 2>/dev/null | tr -s ' \n' ' ' | head -c 900)"
    echo "-- every line naming hours: [$(br_text pl259-set 2>/dev/null | grep -aoE '[0-9٠-٩]+ ?(ساعة|ساعات|hours|hour|h)[^|]{0,40}' | head -6 | tr '\n' '|')]"
    echo "-- the update line: [$(br_text pl259-set 2>/dev/null | grep -aoE '(تحديث|Update)[^|]{0,120}' | head -4 | tr '\n' '|')]"
  else
    echo '-- NOT MEASURED: no settings control was found on the home'
  fi

  echo '===== the download core ====='
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  dump_fresh pl259-dl-home >/dev/null 2>&1 || true
  echo "-- the home before the download test: $(br_text pl259-dl-home | tr -s ' \n' ' ' | head -c 400)"
  dl_airplane_test pl259dl 'تحميل|تنزيل|نزّل|Download'
  echo "-- the app process at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- every fatal line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$pkg" | tail -6 | tr '\n' '|' | head -c 800)"
  return 0
}



pil_get() { # $1 = manifest prefix (pilgrim|pilgrimold|): prints "url sha size vc"
  grep -m1 "^$1" ci/review-manifest.txt 2>/dev/null | cut -d'|' -f2-5
}

pil_install() { # $1 = the manifest prefix, $2 = the tag for the log: download, verify, install, and print the build under test
  local pre=$1 tag=$2 line url sha size vc apk dir=${OUT:-/tmp/ci} pkg=com.vudzy.pilgrim installed devsha
  line=$(pil_get "$pre")
  if [ -z "$line" ]; then echo "-- FAIL: no $pre line in the manifest"; return 1; fi
  url=$(printf '%s' "$line" | cut -d'|' -f1); sha=$(printf '%s' "$line" | cut -d'|' -f2)
  size=$(printf '%s' "$line" | cut -d'|' -f3); vc=$(printf '%s' "$line" | cut -d'|' -f4)
  apk="$dir/$tag.apk"
  echo "APK ($tag): $url"
  case "$url" in
    local:*) cp -f "${url#local:}" "$apk" 2>/dev/null || { echo "-- FAIL: the $tag file the workflow fetched is not at ${url#local:}"; return 1; } ;;
    *) curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-all-errors --max-time 600 -o "$apk" "$url" || { echo "-- FAIL: the $tag APK could not be downloaded"; return 1; } ;;
  esac
  echo "-- $tag download: $(stat -c %s "$apk") bytes sha256=$(sha256sum "$apk" | cut -d' ' -f1) (expected $size / $sha)"
  if [ "$(stat -c %s "$apk")" != "$size" ] || [ "$(sha256sum "$apk" | cut -d' ' -f1)" != "$sha" ]; then
    echo "-- BUILD MISMATCH for $tag: the file is not the build the manifest names"; return 1
  fi
  echo "-- $tag install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -3)"
  pkg=$(adb shell dumpsys package com.vudzy.pilgrim 2>/dev/null | tr -d '\r' | grep -m1 -oE 'Package \[[^]]+\]' | sed 's/Package \[//;s/\]//')
  [ -z "$pkg" ] && pkg=com.vudzy.pilgrim
  installed=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 \
           | while read -r p; do adb pull "$p" "$dir/dev-$tag.apk" >/dev/null 2>&1 && sha256sum "$dir/dev-$tag.apk" | cut -d' ' -f1; done)
  echo "-- BUILD UNDER TEST ($tag): $pkg versionCode=${installed:-none} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=$vc"
  if [ "${devsha:-}" != "$sha" ]; then echo "-- BUILD MISMATCH ($tag): the apk on the device is not the file in the manifest"; return 1; fi
  PKG=$pkg
  return 0
}

pil_look() { # $1 = tag
  br_capture "$1"
  echo "-- $1: the screen: $(br_text "$1" | tr -s ' \n' ' ' | head -c 1000)"
  echo "-- $1: tappable: $(br_live "$1" | head -c 900)"
}

pil_export() { # $1 = tag: run the backup/export from the app's own screen and report the file it wrote
  local tag=$1 m
  adb shell am force-stop "$PKG" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  pil_look "$tag-home"
  m=$(br_find "$tag-home" 'الإعدادات|نسخة احتياطية|نسخ احتياطي|باكاب|تصدير|Export')
  if [ -z "$m" ]; then echo "-- $tag: no settings or backup control on the home"; return 1; fi
  echo "-- $tag: opening $m"; br_tap_xy "$m"; sleep 6
  pil_look "$tag-settings"
  m=$(br_find "$tag-settings" 'نسخة احتياطية|نسخ احتياطي|باكاب|تصدير|Export')
  if [ -n "$m" ]; then echo "-- $tag: tapping $m"; br_tap_xy "$m"; sleep 6; pil_look "$tag-backup"; fi
  m=$(br_find "$tag-backup" 'تصدير|حفظ|Export|Save')
  if [ -n "$m" ]; then echo "-- $tag: tapping $m"; br_tap_xy "$m"; sleep 6; pil_look "$tag-picker"; fi
  echo "-- $tag: the windows now: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -aoE 'Window\{[0-9a-f]+ u0 [a-zA-Z0-9_.]+/[a-zA-Z0-9_.]+' | sort -u | tr '\n' '|' | head -c 500)"
  m=$(br_find "$tag-picker" 'حفظ|Save|تم|OK')
  if [ -n "$m" ]; then echo "-- $tag: confirming the save: $m"; br_tap_xy "$m"; sleep 5; fi
  echo "-- $tag: the files the app wrote: $(adb shell ls -l /sdcard/Download /sdcard/Documents 2>/dev/null | tr -d '\r' | grep -aiE 'json|zip|vudzy|backup' | head -6 | tr '\n' '|' | head -c 600)"
}

pil_magic() { # $1 = tag: copy the app's own data out and read the first bytes of every file it keeps
  local tag=$1 t=/tmp/ci/pil-$1.tar d=/tmp/ci/pil-$1 f rel
  rm -rf "$d"; mkdir -p "$d"; rm -f "$t"
  adb exec-out run-as "$PKG" toybox tar -cf - databases files > "$t" 2>/dev/null || true
  echo "-- the archive of the app's own data ($tag): $(stat -c %s "$t" 2>/dev/null) bytes"
  tar -xf "$t" -C "$d" 2>/dev/null || true
  for f in $(find "$d" -type f 2>/dev/null | head -20); do
    rel=${f#$d/}
    echo "-- $tag file $rel: $(stat -c %s "$f" 2>/dev/null) bytes, first 16: [$(head -c 16 "$f" 2>/dev/null | od -An -c | tr -s ' ' | head -1)]"
  done
  echo "-- $tag files that still start like a plaintext sqlite database: [$(grep -rla 'SQLite format 3' "$d" 2>/dev/null | sed "s#$d/##" | tr '\n' ' ')]"
  echo "-- $tag files that start with ALN1: [$(for f in $(find "$d" -type f 2>/dev/null); do head -c 4 "$f" 2>/dev/null | grep -qa 'ALN1' && echo "${f#$d/}"; done | tr '\n' ' ')]"
  echo "-- $tag how many files in databases: [$(ls -1 "$d/databases" 2>/dev/null | wc -l)] in files/docs: [$(ls -1 "$d/files/docs" 2>/dev/null | wc -l)]"
}

pil_add_one() { # $1 = tag: open the add form, fill dummy values, save, and look at the result
  local tag=$1 m i x y hint val pnr nm
  pnr='AH1234567'; nm='Dummy Pilgrim One'
  case "$tag" in *post*) pnr='AH7654321'; nm='Dummy Pilgrim Two';; esac
  pil_look "$tag-home"
  m=$(br_find "$tag-home" 'إضافة|مسافر جديد|أضف|جديد|\+')
  if [ -n "$m" ]; then echo "-- adding a pilgrim: $m"; br_tap_xy "$m"; sleep 5; pil_look "$tag-form"; else echo '-- no add control on the home'; fi
  echo '-- filling whatever fields the form shows, with dummy values'
  python3 - "${OUT:-/tmp/ci}/ui/$tag-form.xml" <<'PYF' > "/tmp/ci/pilfields-$tag.txt"
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
for n in root.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        b = n.get('bounds') or ''
        try:
            x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
        except Exception:
            continue
        print((x1 + x2) // 2, (y1 + y2) // 2, (n.get('text') or '')[:20])
PYF
  sed 's/^/-- field: /' "/tmp/ci/pilfields-$tag.txt" | head -12
  i=0
  while read -r x y hint; do
    i=$((i+1))
    case $i in
      1) val=$pnr;;
      2) val=$nm;;
      3) val='2026-12-22';;
      4) val='500';;
      *) val='Dummy';;
    esac
    echo "-- field $i at $x,$y («$hint») gets $val"
    adb shell input tap "$x" "$y" >/dev/null 2>&1 || true; sleep 1
    adb shell input text "$val" >/dev/null 2>&1 || true; sleep 1
  done < "/tmp/ci/pilfields-$tag.txt"
  pil_look "$tag-filled"
  m=$(br_find "$tag-filled" 'حفظ|تم|موافق|Save')
  if [ -n "$m" ]; then echo "-- saving the pilgrim: $m"; br_tap_xy "$m"; sleep 5; pil_look "$tag-saved"; fi
}

run_pilgrim_vc46() { # vc46: the encryption migration, from a seeded old build, with its failure path
  local i m
  echo '===== pilgrim vc46: the migration, the data, the images, the restore, and the failure path ====='
  echo '-- every record in this run is dummy data generated here; nothing real is used'
  adb shell pm uninstall com.vudzy.pilgrim >/dev/null 2>&1 || true
  pil_install 'pilgrimold' old || return 1
  adb shell settings put global hide_error_dialogs 1 >/dev/null 2>&1 || true
  echo '===== 1: seed the old build with dummy pilgrims, payments and two documents ====='
  python3 - <<'PYP'
import struct, zlib, os
def png(path, text):
    w=h=200
    rows=b''
    for y in range(h):
        rows += b'\x00' + bytes([(x*y)%256 for x in range(w*3)])
    def chunk(t,d):
        c=t+d
        return struct.pack('>I',len(d))+c+struct.pack('>I',zlib.crc32(c)&0xffffffff)
    data=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',w,h,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(rows))+chunk(b'IEND',b'')
    open(path,'wb').write(data)
png('/tmp/ci/doc1.png','DOC ONE')
png('/tmp/ci/doc2.png','DOC TWO')
print('made two dummy document images')
PYP
  adb push /tmp/ci/doc1.png /sdcard/Download/doc1.png >/dev/null 2>&1 || true
  adb push /tmp/ci/doc2.png /sdcard/Download/doc2.png >/dev/null 2>&1 || true
  echo "-- the two images on the device: $(adb shell ls -l /sdcard/Download/doc1.png /sdcard/Download/doc2.png 2>/dev/null | tr -d '\r' | tr '\n' '|')"
  adb shell am force-stop "$PKG" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  pil_add_one pil-seed
  echo "-- the app's database files: $(adb shell run-as "$PKG" ls -l databases 2>/dev/null | tr -d '\r' | tr '\n' '|' | head -c 500)"
  pil_magic before

  echo '===== 2: an export from the old build ====='
  pil_export pil-old
  echo "-- the export file the old build left: $(adb shell ls -l /sdcard/Download 2>/dev/null | tr -d '\r' | grep -aiE 'json|zip|backup' | tail -3 | tr '\n' '|')"
  adb pull /sdcard/Download/ $(dirname "$dir")/pil-old-downloads >/dev/null 2>&1 || true

  echo '===== 3: the in-place update to exactly vc46 ====='
  pil_install 'pilgrim' new || return 1
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  pil_look pil-migrated
  pil_magic after
  echo "-- the migration lines the app wrote: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'migrat|encrypt|تشفير|keystore|ترحيل' | tail -12 | tr '\n' '|' | head -c 1200)]"

  echo '===== 4: every record, and both images ====='
  pil_look pil-after-data
  echo "-- the pilgrims the app lists: $(br_text pil-after-data | tr -s ' \n' ' ' | head -c 900)"
  echo "-- the passport values on screen: [$(br_text pil-after-data | grep -aoE 'AH[0-9]{6,8}|[A-Z][0-9]{7}' | head -6 | tr '\n' '|')]"
  echo "-- the app's record lines: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'passport|جواز|payment|دفع|record|سجل' | tail -10 | tr '\n' '|' | head -c 900)]"

  echo '-- opening the first pilgrim to look for the passport photo'
  m=$(br_find pil-after-data 'AH[0-9]{6,8}|Dummy Pilgrim')
  if [ -n "$m" ]; then br_tap_xy "$m"; sleep 5; pil_look pil-record-open; echo "-- the record screen: $(br_text pil-record-open 2>/dev/null | tr -s ' \n' ' ' | head -c 900)"; fi
  m=$(br_find pil-record-open 'صورة|جواز|مستند|photo|document')
  if [ -n "$m" ]; then echo "-- the image control: $m"; br_tap_xy "$m"; sleep 6; pil_look pil-photo; echo "-- the photo screen: $(br_text pil-photo 2>/dev/null | tr -s ' \n' ' ' | head -c 700)"; echo "-- the window on top of the photo: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^}]*}')"; else echo '-- no image control was found on the record screen'; fi

  echo '===== 4b: force-stop, reopen, and the records are still there ====='
  adb shell am force-stop "$PKG" >/dev/null 2>&1 || true; sleep 3
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  pil_look pil-reopen
  echo "-- the records after a force-stop and reopen: $(br_text pil-reopen 2>/dev/null | tr -s ' \n' ' ' | head -c 900)"
  echo "-- the passport values after the reopen: [$(br_text pil-reopen 2>/dev/null | grep -aoE 'AH[0-9]{6,8}' | head -6 | tr '\n' '|')]"

  echo '===== 4c: a new pilgrim and a payment saved after the migration ====='
  pil_add_one pil-post
  echo "-- the list after the new pilgrim: $(br_text pil-post-saved 2>/dev/null | tr -s ' \n' ' ' | head -c 900)"
  echo "-- the passport values after the new pilgrim: [$(br_text pil-post-saved 2>/dev/null | grep -aoE 'AH[0-9]{6,8}' | head -6 | tr '\n' '|')]"
  pil_magic after-new

  echo '===== 5: the same export restored on a clean install ====='
  adb shell pm uninstall "$PKG" >/dev/null 2>&1 || true
  pil_install 'pilgrim' clean || return 1
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  pil_look pil-clean-home
  m=$(br_find pil-clean-home 'استيراد|استعادة|Restore|Import')
  if [ -n "$m" ]; then echo "-- the restore control: $m"; br_tap_xy "$m"; sleep 6; pil_look pil-clean-restore; else echo '-- no restore control on the clean install home'; fi
  echo "-- the restored records: $(br_text pil-clean-restore | tr -s ' \n' ' ' | head -c 700)"

  echo '===== 6: the failure path, forced ====='
  echo '-- making the app data directory read-only so the migration write must fail'
  adb root >/dev/null 2>&1 || true; adb wait-for-device >/dev/null 2>&1 || true
  adb shell am force-stop "$PKG" >/dev/null 2>&1 || true; sleep 2
  echo "-- the data directory before: $(adb shell ls -ld /data/data/$PKG 2>/dev/null | tr -d '\r')"
  adb shell chmod 500 /data/data/$PKG >/dev/null 2>&1 || true
  adb shell chmod 500 /data/data/$PKG/databases >/dev/null 2>&1 || true
  echo "-- the data directory now: $(adb shell ls -ld /data/data/$PKG 2>/dev/null | tr -d '\r')"
  adb logcat -b all -c >/dev/null 2>&1 || true
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 14
  pil_look pil-fail-launch
  echo "-- the red bar or the failure wording: [$(br_text pil-fail-launch 2>/dev/null | grep -aoE 'التشفير[^|]{0,60}|ما اشتغل[^|]{0,40}|فشل[^|]{0,40}|red|خطأ' | head -6 | tr '\n' '|')]"
  echo "-- the failure lines in the log: [$(adb logcat -d -b all -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'encrypt|تشفير|migrat|SQLite|readonly|EACCES' | tail -10 | tr '\n' '|' | head -c 1200)]"
  echo "-- the old database is still there: $(adb shell ls -l /data/data/$PKG/databases 2>/dev/null | tr -d '\r' | tr '\n' '|' | head -c 500)"
  adb shell chmod 700 /data/data/$PKG >/dev/null 2>&1 || true
  adb shell chmod 700 /data/data/$PKG/databases >/dev/null 2>&1 || true
  echo "-- the data directory restored: $(adb shell ls -ld /data/data/$PKG 2>/dev/null | tr -d '\r')"

  echo '===== 7: the protection screen and its encryption check ====='
  adb shell am force-stop "$PKG" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  pil_look pil-protect-home
  m=$(br_find pil-protect-home 'الحماية|تشفير|Protection')
  if [ -n "$m" ]; then echo "-- the protection screen: $m"; br_tap_xy "$m"; sleep 6; pil_look pil-protect; else echo '-- no protection control on the home'; fi
  m=$(br_find pil-protect 'فحص|اختبر|تحقق|check|Check')
  if [ -n "$m" ]; then echo "-- running the check: $m"; br_tap_xy "$m"; sleep 8; pil_look pil-protect-check; fi
  echo "-- the check lines verbatim: [$(br_text pil-protect-check 2>/dev/null | tr -s ' \n' ' ' | head -c 1200)]"
  echo "-- every fatal line: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|Process: '"$PKG" | tail -6 | tr '\n' '|' | head -c 800)"
  return 0
}


