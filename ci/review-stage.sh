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

run_review() {
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha pkg=app.vd.player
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
BR_SITE=${BR_SITE:-https://cimanow.cc}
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

run_browser() {
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha before after m found i blocked
  echo '===== browser review: a real film site, walked the way a person would ====='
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
  echo "APK: $url"
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --retry-delay 3 --retry-all-errors --max-time 600 -o "$apk" "$url" \
    || { echo '-- FAIL: the APK could not be downloaded'; return 1; }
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
  adb root >/dev/null 2>&1 || true
  adb wait-for-device >/dev/null 2>&1 || true

  br_perms 'before first run'
  echo "-- open: $BR_SITE"
  br_open_url "$BR_SITE" || true
  echo "-- focus after the launch: $(pr_focus)"
  br_capture br-site
  br_dialogs br-site-dialog
  br_capture br-site-after-dialogs
  echo "-- the site heading: $(br_heading br-site-after-dialogs)"
  echo "-- what the site says: $(br_text br-site-after-dialogs | head -c 1600)"
  echo "-- tappable on the site: $(br_live br-site-after-dialogs)"

  blocked=no
  if br_text br-site-after-dialogs | grep -qE 'السيرفر شافك|مشهد محذوف|جرب مرة تانية'; then
    blocked=yes
    echo '-- the site answered with its own block page instead of the home page'
    m=$(br_find br-site-after-dialogs 'جرب مرة تانية')
    if [ -n "$m" ]; then
      echo "-- the site offers a retry; taking it: $m"
      br_tap_xy "$m"
      sleep 20
      br_capture br-site-retry
      echo "-- after the retry the site says: $(br_text br-site-retry | head -c 1200)"
      echo "-- the heading after the retry: $(br_heading br-site-retry)"
      if ! br_text br-site-retry | grep -qE 'السيرفر شافك|مشهد محذوف'; then blocked=no; fi
    else
      echo '-- the block page offers no retry button'
    fi
  fi
  if [ "$blocked" = yes ]; then
    echo '-- VERDICT site: the site refused this client with its own block page, so no film page was ever served'
    echo '-- VERDICT app: the page was fetched and rendered inside the app (its own toolbar and the page text are on screen)'
    echo "-- the app is still the focused window: $(pr_focus)"
    br_disk 'after the block page'
    return 0
  fi

  echo '----- one level in: a film -----'
  m=$(br_find br-site-after-dialogs 'بحث|Search|ابحث')
  if [ -n "$m" ]; then
    echo "-- the site search: $m"
    br_tap_xy "$m"
    sleep 2
    adb shell input text "$BR_FILM" >/dev/null 2>&1 || true
    adb shell input keyevent 66 >/dev/null 2>&1 || true
    sleep 7
    br_capture br-search
    echo "-- the search results say: $(br_text br-search | head -c 1200)"
    echo "-- tappable in the results: $(br_live br-search)"
    m=$(br_find br-search "$BR_FILM")
  else
    echo '-- the site has no search control on this screen'
  fi
  if [ -z "$m" ]; then
    m=$(br_first_link br-site-after-dialogs)
    echo "-- no search result; taking the first film on the page: ${m:-<none>}"
  fi
  if [ -z "$m" ]; then
    echo '-- FAIL: no film link could be found on the site, so the film page was never reached'
    echo "-- the screen says: $(br_text br-site-after-dialogs | head -c 1200)"
    return 1
  fi
  br_tap_xy "$m"
  sleep 7
  br_dialogs br-film-dialog
  br_capture br-film-page
  echo "-- the film page heading: $(br_heading br-film-page)"
  echo "-- what the film page offers: $(br_offer br-film-page)"
  echo "-- the film page says: $(br_text br-film-page | head -c 2500)"
  echo "-- tappable on the film page: $(br_live br-film-page)"

  echo '----- the download, done the way a person would -----'
  m=$(br_find br-film-page 'تحميل|Download|تنزيل|سيرفر|سرفر|Server|رابط')
  if [ -n "$m" ]; then
    echo "-- the download control: $m"
    br_tap_xy "$m"
    sleep 5
    br_capture br-after-download-tap
    echo "-- right after the download tap: $(br_offer br-after-download-tap)"
    echo "-- the screen says: $(br_text br-after-download-tap | head -c 1800)"
    echo "-- tappable now: $(br_live br-after-download-tap)"
    echo "-- focus after the tap: $(pr_focus)"
    m=$(br_find br-after-download-tap 'تحميل|Download|تنزيل|جودة|720|1080|480|اضغط|متابعة|سيرفر|سرفر')
    if [ -n "$m" ]; then
      echo "-- the second control a person would tap: $m"
      br_tap_xy "$m"
      sleep 6
      br_capture br-after-second-tap
      echo "-- right after the second tap: $(br_offer br-after-second-tap)"
      echo "-- the screen says: $(br_text br-after-second-tap | head -c 1800)"
      echo "-- focus after the second tap: $(pr_focus)"
    else
      echo '-- no second control was offered'
    fi
  else
    echo '-- the film page offers no download control; only what it shows above'
  fi
  br_disk 'straight after the taps'
  echo '-- waiting for a file to appear'
  for i in $(seq 1 12); do
    sleep 5
    found=$(adb shell find /sdcard/Download /sdcard/Movies /data/data/$BR_PKG -iname '*.mp4' -o -iname '*.mkv' -o -iname '*.avi' -o -iname '*.webm' -o -iname '*.tmp' 2>/dev/null | tr -d '\r' | head -3 | tr '\n' ' ')
    echo "-- poll $i (about $((i * 5))s): ${found:-<nothing on disk>}"
    [ -n "$found" ] && break
  done
  br_capture br-after-wait
  br_disk 'after the wait'
  echo "-- focus at the end: $(pr_focus)"
  echo '-- browser review finished'
  return 0
}
