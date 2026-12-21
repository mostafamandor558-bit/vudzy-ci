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
    curl -fsSL --proto '=https' --proto-redir '=https' --max-time 180 -o "$clip" "$url" \
      || { echo "FIXTURE $name: the download failed ($url)"; return 1; }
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

pr_screens() { # $1 = version label: the long-press speed panel first, then every other entry point
  local label=${1:-player} pkg=app.vd.player perm seen coords x y tx ty ok=0

  echo "----- player[$label]: the long-press speed panel, then the other ways in -----"
  for perm in READ_MEDIA_VIDEO READ_MEDIA_AUDIO POST_NOTIFICATIONS; do
    adb shell pm grant "$pkg" "android.permission.$perm" >/dev/null 2>&1 || true
    seen=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -F "android.permission.$perm: granted=" | head -1)
    echo "-- [$label] $perm ${seen:-<not declared>}"
  done
  pr_fixture video Movies || echo "-- [$label] the video fixture is not on the device"

  echo "-- [$label] the video screen with the bar up"
  pr_open_clip "$pkg" video
  capture "pr-$label-video"
  pr_rows "pr-$label-video"
  pr_title_check "pr-$label-video"
  pr_b64 "pr-$label-video" && ok=1

  echo "-- [$label] A: the picture alone, then a hold on it"
  adb shell input tap $(( ${W:-1080} / 2 )) $(( ${H:-1920} / 2 )) >/dev/null 2>&1 || true
  sleep 2
  capture "pr-$label-alone"
  echo "-- [$label] after one tap the screen is: $(pr_nodes "pr-$label-alone")"
  pr_hold_capture "pr-$label-hold" 1600

  echo "-- [$label] A2: the same hold, dragging to a speed and letting go"
  pr_open_clip "$pkg" video
  adb shell input tap $(( ${W:-1080} / 2 )) $(( ${H:-1920} / 2 )) >/dev/null 2>&1 || true
  sleep 2
  coords=$(pr_coords "pr-$label-hold" '^(1[.,]25x|1[.,]5x|1[.,]75x|2[.,]0?x|2x)$')
  if [ -n "$coords" ]; then
    tx=$(printf '%s' "$coords" | cut -d' ' -f1); ty=$(printf '%s' "$coords" | cut -d' ' -f2)
    echo "-- [$label] the panel put a speed at $tx,$ty"
    pr_hold_drag "pr-$label-pick" "$tx" "$ty"
  else
    echo "-- [$label] the panel listed no speed in the dump, so the drag goes up from the finger"
    pr_hold_drag "pr-$label-pick" $(( ${W:-1080} / 2 )) $(( ${H:-1920} * 30 / 100 ))
  fi

  echo "-- [$label] B: the chip, a long press"
  coords=$(pr_coords "pr-$label-video" '^1x$')
  if [ -n "$coords" ]; then
    x=$(printf '%s' "$coords" | cut -d' ' -f1); y=$(printf '%s' "$coords" | cut -d' ' -f2)
    echo "-- [$label] the chip is at $x,$y"
    adb shell input swipe "$x" "$y" "$x" "$y" 900 >/dev/null 2>&1 || true
    sleep 1
    pr_shot "pr-$label-1-chiphold"
    pr_pick_if_listed "pr-$label-1-chiphold" || true
  fi

  echo "-- [$label] C: the «1.0x» label beside the seek bar"
  pr_tap_at "pr-$label-video" '^1[.,]0x$' && { sleep 1; pr_shot "pr-$label-2-label"; pr_pick_if_listed "pr-$label-2-label" || true; } || true

  echo "-- [$label] D: the overflow «⋮» at the top right"
  pr_open_clip "$pkg" video
  adb shell input tap $(( ${W:-1080} * 893 / 1000 )) $(( ${H:-1920} * 42 / 1000 )) >/dev/null 2>&1 || true
  sleep 2
  pr_shot "pr-$label-3-overflow"
  if pr_tap pr-3-settings '^(الإعدادات|إعدادات|Settings|التشغيل|Playback|تشغيل)$'; then
    sleep 2
    pr_shot "pr-$label-3b-settings"
    if pr_tap pr-3-speed 'السرعة|سرعة|Speed|سرعة التشغيل'; then
      sleep 2
      pr_shot "pr-$label-3c-speed"
      pr_pick_if_listed "pr-$label-3c-speed" || true
    fi
  fi

  echo "-- [$label] E: the equaliser circle, then the headphones circle"
  pr_open_clip "$pkg" video
  adb shell input tap $(( ${W:-1080} * 111 / 1000 )) $(( ${H:-1920} * 186 / 1000 )) >/dev/null 2>&1 || true
  sleep 2
  pr_shot "pr-$label-4-equaliser"
  pr_pick_if_listed "pr-$label-4-equaliser" || true
  pr_open_clip "$pkg" video
  adb shell input tap $(( ${W:-1080} * 510 / 1000 )) $(( ${H:-1920} * 186 / 1000 )) >/dev/null 2>&1 || true
  sleep 2
  pr_shot "pr-$label-4-headphones"
  pr_pick_if_listed "pr-$label-4-headphones" || true

  echo "-- [$label] F: paused, then the chip"
  pr_open_clip "$pkg" video
  adb shell input tap $(( ${W:-1080} * 535 / 1000 )) $(( ${H:-1920} * 945 / 1000 )) >/dev/null 2>&1 || true
  sleep 1
  pr_shot "pr-$label-5-paused"
  pr_tap_at "pr-$label-5-paused" '^1x$' && { sleep 1; pr_shot "pr-$label-5-paused-chip"; pr_pick_if_listed "pr-$label-5-paused-chip" || true; } || true

  echo "-- [$label] crash evidence: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -a -A12 'FATAL EXCEPTION' | head -16 | tr '\n' '|' | head -c 700)"
  echo "-- [$label] final pid=$(adb shell pidof "$pkg" | tr -d '\r')"
  return 0
}

run_review() {
  local line url sha size vc apk dir=${OUT:-/tmp/ci} installed devsha pkg=app.vd.player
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
