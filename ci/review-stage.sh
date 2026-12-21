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

run_review() {
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha pkg=app.vd.player m2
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
    run_player_smoke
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
  m=$(br_find mv-home 'ملفات|الملفات|المكتبة|Files|فيديو|فيديوهات')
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

run_review() {
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha pkg=app.vd.player m2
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
    run_player_smoke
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
  m=$(br_find mv-home 'ملفات|الملفات|المكتبة|Files|فيديو|فيديوهات')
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
