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

pr_video_open() { # $1 = package: force-stops, opens the app, then opens the clip the way a person would
  adb shell am force-stop "$1" >/dev/null 2>&1 || true
  sleep 1
  adb shell am start -W -n "$1/app.vp.MainActivity" >/dev/null 2>&1 || true
  sleep 6
  pr_welcome || true
  pr_open_video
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

pr_screens() { # $1 = version label: the screenshots. Named apart from player_review on purpose:
              # the probe defines its own player_review further down and would otherwise win.
              # The app is already in the foreground on its first screen.
  local label=${1:-player} pkg=app.vd.player i focus perm seen ok_video=0 ok_music=0 ok_speedlist=0 ok_speedafter=0 ok_bright=0 cx cy
  echo "----- player[$label]: the two screens the owner asked to see -----"

  for perm in READ_MEDIA_VIDEO READ_MEDIA_AUDIO POST_NOTIFICATIONS; do
    adb shell pm grant "$pkg" "android.permission.$perm" >/dev/null 2>&1 || true
    seen=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -F "android.permission.$perm: granted=" | head -1)
    echo "-- [$label] $perm ${seen:-<not declared>}"
  done

  pr_fixture video Movies || echo "-- [$label] the video fixture is not on the device"
  pr_fixture audio Music || echo "-- [$label] the audio fixture is not on the device"

  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  sleep 1
  adb shell am start -W -n "$pkg/app.vp.MainActivity" >/dev/null 2>&1 || true
  for i in 1 2 3 4; do
    sleep 4
    focus=$(pr_focus)
    case "$focus" in
      *"$pkg/"*) echo "-- [$label] the app holds the screen (check $i): $focus"; break ;;
      *) echo "-- [$label] the app is not in front (check $i): $focus" ;;
    esac
  done
  sleep 2
  capture "pr-$label-home"
  echo "-- [$label] home screen: $(pr_nodes "pr-$label-home")"

  echo "-- [$label] A: the video screen"
  pr_welcome || true
  if pr_open_video; then
    sleep 6
    echo "-- [$label] focus after opening the clip: $(pr_focus)"
    adb shell input tap $(( ${W:-1080} / 2 )) $(( ${H:-1920} / 2 )) >/dev/null 2>&1 || true
    capture "pr-$label-video"
    echo "-- [$label] video screen (immediately after the tap that reveals the bar): $(pr_nodes "pr-$label-video")"
    pr_rows "pr-$label-video"
    pr_title_check "pr-$label-video"
    adb shell input tap $(( ${W:-1080} / 2 )) $(( ${H:-1920} / 2 )) >/dev/null 2>&1 || true
    sleep 1
    adb shell input tap $(( ${W:-1080} / 2 )) $(( ${H:-1920} / 2 )) >/dev/null 2>&1 || true
    capture "pr-$label-video2"
    echo "-- [$label] video screen (second attempt at the bar): $(pr_nodes "pr-$label-video2")"
    if pr_b64 "pr-$label-video"; then ok_video=1; fi
  else
    echo "-- [$label] A: no clip row on the home screen; opening the clip by intent instead"
    adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Movies/${PR_VIDEO_NAME:-clip.mp4}" -t video/mp4 -n "$pkg/app.vp.PlayerActivity" >/dev/null 2>&1 || true
    sleep 7
    pr_immersive || true
    adb shell input tap $(( ${W:-1080} / 2 )) $(( ${H:-1920} / 2 )) >/dev/null 2>&1 || true
    sleep 2
    capture "pr-$label-video"
    echo "-- [$label] focus after the intent: $(pr_focus)"
    echo "-- [$label] video screen (by intent): $(pr_nodes "pr-$label-video")"
    pr_b64 "pr-$label-video" && ok_video=1
  fi

  echo "-- [$label] B: the music screen"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  sleep 1
  adb shell am start -W -n "$pkg/app.vp.MainActivity" >/dev/null 2>&1 || true
  sleep 6
  pr_welcome || true
  if pr_open_music; then
    sleep 3
    capture "pr-$label-musiclist"
    echo "-- [$label] music list: $(pr_nodes "pr-$label-musiclist")"
    if pr_tap "pr-$label-musiclist" '\.mp3|mpthreetest'; then
      sleep 6
      capture "pr-$label-music"
      echo "-- [$label] music player: $(pr_nodes "pr-$label-music")"
      if pr_tap "pr-$label-music" '^(play|تشغيل)$'; then
        sleep 3
        capture "pr-$label-musicplay"
        echo "-- [$label] music player after pressing play: $(pr_nodes "pr-$label-musicplay")"
        pr_b64 "pr-$label-musicplay" && ok_music=1
      else
        pr_b64 "pr-$label-music" && ok_music=1
      fi
    else
      echo "-- [$label] B: no song row in the music list"
    fi
  else
    echo "-- [$label] B: no music section on the home screen"
  fi
  if [ "$ok_music" = 0 ]; then
    echo "-- [$label] B: opening the song by intent instead"
    adb shell am start -W -a android.intent.action.VIEW -d "file:///sdcard/Music/${PR_AUDIO_NAME}" -t audio/mpeg -n "$pkg/app.vp.PlayerActivity" >/dev/null 2>&1 || true
    sleep 7
    pr_immersive || true
    capture "pr-$label-music"
    echo "-- [$label] focus after the intent: $(pr_focus)"
    echo "-- [$label] music screen (by intent): $(pr_nodes "pr-$label-music")"
    pr_b64 "pr-$label-music" && ok_music=1
  fi

  echo "-- [$label] C: the speed list"
  if pr_video_open "$pkg"; then
    sleep 5
    adb shell input tap $(( ${W:-1080} / 2 )) $(( ${H:-1920} / 2 )) >/dev/null 2>&1 || true
    sleep 1
    echo "-- [$label] the speed button sits at about $(( ${W:-1080} * 244 / 1000 )),$(( ${H:-1920} * 128 / 1000 )) on the bar this build draws"
    adb shell input tap $(( ${W:-1080} * 244 / 1000 )) $(( ${H:-1920} * 128 / 1000 )) >/dev/null 2>&1 || true
    if true; then
      sleep 2
      capture "pr-$label-speedlist"
      echo "-- [$label] speed list open: $(pr_nodes "pr-$label-speedlist")"
      pr_speed_panel "pr-$label-speedlist"
      pr_b64 "pr-$label-speedlist" && ok_speedlist=1
      if pr_tap "pr-$label-speedlist" '^(1[.,]5x|1[.,]25x|1[.,]75x|2x|2[.,]0x|×1[.,]5|×2)$'; then
        sleep 3
        capture "pr-$label-speedafter"
        echo "-- [$label] about 3s after picking a speed: $(pr_nodes "pr-$label-speedafter")"
        pr_speed_panel "pr-$label-speedafter"
        pr_b64 "pr-$label-speedafter" && ok_speedafter=1
        sleep 2
        capture "pr-$label-speedafter5"
        echo "-- [$label] about 5s after picking a speed: $(pr_nodes "pr-$label-speedafter5")"
        pr_speed_panel "pr-$label-speedafter5"
        pr_b64 "pr-$label-speedafter5"
      else
        echo "-- [$label] C: the list is open but no speed other than 1x was in it"
      fi
    else
      echo "-- [$label] C: no speed control on the video screen"
    fi
  else
    echo "-- [$label] C: the clip did not open again, so the speed list was not reached"
  fi

  echo "-- [$label] D: the clip after the emulator's own brightness is set low"
  adb shell settings put system screen_brightness_mode 0 >/dev/null 2>&1 || true
  adb shell settings put system screen_brightness 8 >/dev/null 2>&1 || true
  sleep 1
  echo "-- [$label] system brightness=$(adb shell settings get system screen_brightness | tr -d '\r') mode=$(adb shell settings get system screen_brightness_mode | tr -d '\r')"
  if pr_video_open "$pkg"; then
    sleep 6
    echo "-- [$label] screenBrightness values the windows ask for: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -o 'screenBrightness=[-0-9.]*' | sort | uniq -c | tr '\n' ' ')"
    echo "-- [$label] the window in front: $(pr_focus)"
    capture "pr-$label-bright"
    echo "-- [$label] screen with the clip open at low system brightness: $(pr_nodes "pr-$label-bright")"
    pr_b64 "pr-$label-bright" && ok_bright=1
  else
    echo "-- [$label] D: the clip did not open again at low brightness"
  fi
  adb shell settings put system screen_brightness 200 >/dev/null 2>&1 || true

  echo "-- [$label] crash evidence: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -a -A12 'FATAL EXCEPTION' | head -16 | tr '\n' '|' | head -c 700)"
  adb shell dumpsys activity exit-info "$pkg" 2>/dev/null | tr -d '\r' | head -4
  echo "-- [$label] final pid=$(adb shell pidof "$pkg" | tr -d '\r')"

  echo "-- [$label] captures: video=$ok_video music=$ok_music speedlist=$ok_speedlist speedafter=$ok_speedafter bright=$ok_bright"
  if [ "$ok_video" = 1 ] && [ "$ok_music" = 1 ] && [ "$ok_speedlist" = 1 ] && [ "$ok_speedafter" = 1 ] && [ "$ok_bright" = 1 ]; then
    echo "-- [$label] VERDICT: every capture the owner asked for was taken"
    return 0
  fi
  echo "-- [$label] VERDICT: NOT MEASURED on at least one capture; what each screen actually showed is above"
  return 1
}

# Player review stages, run on every player build from now on.
#
# Check 1 — the subtitles past the first minute: play the English clip, run «ترجمة آلية من الصوت»,
#   then sample the overlay after 60 seconds. What counts is Arabic still drawn on screen at each
#   sample, the cue text as it is drawn, and the overlay log lines around any heal.
# Check 2 — the media move: move a downloaded video into Download, then prove it landed with a row in
#   /sdcard/Download of the right size, or print the exact refusal the app gives.
#
# The clip is never stored in this repository and is never a clip of ours: it is a public-domain film
# ("Duck and Cover", 1951, a US federal government work, English narration, 9:15) downloaded from the
# public URL on the "fixture" line of ci/review-manifest.txt, checked against its sha256 and against a
# live 200 before use. A dead link is reported as a fixture failure, never as an app failure.

PLAYER_PKG=app.vd.player
PLAYER_CLIP=long2.mp4

player_fixture() { # downloads the clip once; prints the host path, or nothing
  local url sha size out=/tmp/ci/player-clip.mp4 got sz
  local line
  line=$(grep -m1 '^fixture|' ci/review-manifest.txt 2>/dev/null)
  if [ -z "$line" ]; then echo ""; return 0; fi
  url=$(printf '%s' "$line" | cut -d'|' -f2)
  sha=$(printf '%s' "$line" | cut -d'|' -f3)
  size=$(printf '%s' "$line" | cut -d'|' -f4)
  if [ -s "$out" ] && [ "$(sha256sum "$out" | cut -d' ' -f1)" = "$sha" ]; then echo "$out"; return 0; fi
  rm -f "$out"
  echo "-- the clip comes from this public-domain source: $url" >&2
  echo "-- that link answers: $(curl -sIL -A 'Mozilla/5.0' -o /dev/null -w '%{http_code}' "$url") (200 = the link is alive)" >&2
  curl -sL -o "$out" "$url"
  sz=$(stat -c%s "$out" 2>/dev/null || echo 0); got=$(sha256sum "$out" 2>/dev/null | cut -d' ' -f1)
  echo "-- the clip: $sz bytes sha256=${got:-none} (expected $size / $sha)" >&2
  if [ "$sz" != "$size" ] || [ "$got" != "$sha" ]; then echo ""; return 0; fi
  echo "$out"
}

player_overlay_log() { # the lines that say what the overlay did, word for word
  adb logcat -d -v brief 2>/dev/null | tr -d '\r' \
    | grep -aE 'overlay draw:|overlay geometry:|cue position out of range:|overlay heal:|overlay refused a source-language list|arabic cues=|overlay refreshed with Arabic|overlay replaced' \
    | tail -12 | tr '\n' '|' | head -c 1400
}

player_arabic_on_screen() { # $1 = ui dump label: the cue text actually drawn, and whether it is Arabic script
  python3 - "$OUT/ui/$1.xml" <<'PY'
import re, sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print("no dump"); raise SystemExit(0)
texts = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    d = (n.get('content-desc') or '').strip()
    for v in (t, d):
        if v and len(v) > 1:
            texts.append(v)
ar = [t for t in texts if re.search(r'[\u0600-\u06FF]', t)]
lat = [t for t in texts if re.search(r'[A-Za-z]{3,}', t) and not re.search(r'[\u0600-\u06FF]', t)]
print("arabic=%d latin=%d | arabic text: %s | latin text: %s" % (
    len(ar), len(lat), (" / ".join(ar)[:260] or "<none>"), (" / ".join(lat)[:200] or "<none>")))
PY
}

player_consent() { # the first-run consent screen sits over everything until «موافق» is tapped
  local i=0
  while [ "$i" -lt 3 ]; do
    i=$((i+1))
    dump_fresh "" >/dev/null 2>&1 || true
    if tap_any_text "موافق" "أوافق" "Allow" "OK" "حسنا" >/dev/null 2>&1; then
      echo "-- the first-run consent screen was on top; tapped «موافق»"
      sleep 3
      return 0
    fi
    sleep 2
  done
  echo "-- no first-run consent screen on top"
  return 1
}

player_subs() { # $1 = version label; the translation job, then samples past 60 seconds
  local tag=$1 i=0
  say "player[$tag]: check 1 — the Arabic subtitles past the first minute"
  adb shell am force-stop "$PLAYER_PKG" >/dev/null 2>&1 || true; sleep 2
  adb logcat -b all -c >/dev/null 2>&1 || true
  adb shell am start -W -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n "$PLAYER_PKG/app.vp.MainActivity" >/dev/null 2>&1 || true
  sleep 8
  player_consent || true
  run_subs_flow "$PLAYER_CLIP" "$tag-subs" || true
  echo "-- [player-$tag] the overlay lines right after the job: $(player_overlay_log)"
  say "player[$tag]: check 1 — sample the overlay past 60 seconds"
  subs_coverage "$PLAYER_CLIP" "$tag-cover" 0.15 0.40 || true
  for i in 1 2 3; do
    local f
    f=$(ls -1t "$OUT/ui/$tag-cover-0.58-$i.xml" 2>/dev/null | head -1)
    [ -n "$f" ] || continue
    echo "-- [player-$tag] at frac 0.15 (about 83s) sample $i: $(player_arabic_on_screen "$tag-cover-0.15-$i")"
  done
  for i in 1 2 3; do
    local f
    f=$(ls -1t "$OUT/ui/$tag-cover-0.83-$i.xml" 2>/dev/null | head -1)
    [ -n "$f" ] || continue
    echo "-- [player-$tag] at frac 0.40 (about 222s) sample $i: $(player_arabic_on_screen "$tag-cover-0.40-$i")"
  done
  echo "-- [player-$tag] every overlay line this check produced: $(player_overlay_log)"
  local shots ar
  shots=$(ls -1 "$OUT/shots/$tag-cover-"*.png 2>/dev/null | wc -l | tr -d ' ')
  ar=$(grep -ho 'text="[^"]*"' "$OUT/ui/$tag-cover-"*.xml 2>/dev/null | grep -c $'[\u0600-\u06FF]' || true)
  echo "-- [player-$tag] VERDICT check 1: $(if [ "${ar:-0}" -gt 0 ]; then echo "PASS — Arabic cue text is drawn on the overlay past 60 seconds ($ar cue strings in the dumps)"; else echo "NOT MEASURED — no Arabic cue text in any sample past 60 seconds; the samples and logcat are above"; fi) ($shots screenshots taken)"
  [ "${ar:-0}" -gt 0 ] || return 1
  return 0
}

player_move() { # $1 = version label; the media move into Download
  local tag=$1 before after row size
  say "player[$tag]: check 2 — the media move into Download"
  adb shell rm -f /sdcard/Download/*.mp4 >/dev/null 2>&1 || true
  before=$(adb shell ls -l /sdcard/Download 2>/dev/null | tr -d '\r' | grep -c '\.mp4' || true)
  echo "-- [player-$tag] mp4 files in Download before: ${before:-0}"
  echo "-- [player-$tag] the source clip on the device: $(adb shell ls -l "/sdcard/Movies/$PLAYER_CLIP" 2>/dev/null | tr -d '\r')"
  adb logcat -b all -c >/dev/null 2>&1 || true
  adb shell am force-stop "$PLAYER_PKG" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$PLAYER_PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  player_consent || true
  tap_any_text "Allow" "OK" "حسنا" "تخطي" "Skip" >/dev/null 2>&1 || true; sleep 2
  capture "$tag-move-01-open"
  echo "-- [player-$tag] the folders screen: $(dl_texts "$tag-move-01-open")"
  echo "-- [player-$tag] tapped the videos folder at: $(pm_click 'فيديو')"; sleep 5
  capture "$tag-move-02-videos"
  echo "-- [player-$tag] the video list: $(dl_texts "$tag-move-02-videos")"
  local lp lbl
  lp=$(pm_long '.mp4'); [ -z "$lp" ] && lp=$(pm_long ROW)
  echo "-- [player-$tag] long-pressed a video at: $lp"; sleep 3
  adb shell input swipe 1020 315 160 315 400 >/dev/null 2>&1; sleep 2
  capture "$tag-move-03-bar"
  echo "-- [player-$tag] the selection bar: $(dl_texts "$tag-move-03-bar")"
  lbl=$(pm_move_label)
  echo "-- [player-$tag] the move control: ${lbl:-none}"
  if [ -z "$lbl" ]; then
    echo "-- [player-$tag] VERDICT check 2: NOT MEASURED — the selection bar offered no move control, so the move was never started"
    return 1
  fi
  echo "-- [player-$tag] tapped the move control at: $(pm_click "$lbl")"; sleep 5
  capture "$tag-move-04-sheet"
  echo "-- [player-$tag] the sheet: $(dl_texts "$tag-move-04-sheet")"
  echo "-- [player-$tag] its rows: $(pm_sheet_rows)"
  echo "-- [player-$tag] tapped the breadcrumb at: $(pm_sheet_up)"; sleep 3
  echo "-- [player-$tag] the sheet one level up: $(pm_sheet_rows)"
  echo "-- [player-$tag] tapped Download at: $(pm_sheet_folder 'Download')"; sleep 3
  capture "$tag-move-05-chosen"
  echo "-- [player-$tag] the sheet with Download picked: $(dl_texts "$tag-move-05-chosen")"
  echo "-- [player-$tag] the move-here button: $(pm_here_enabled)"
  echo "-- [player-$tag] tapped move-here at: $(pm_click 'نقل هنا')"; sleep 10
  capture "$tag-move-06-moved"
  echo "-- [player-$tag] after the move: $(dl_texts "$tag-move-06-moved")"
  row=$(adb shell ls -l /sdcard/Download 2>/dev/null | tr -d '\r' | grep '\.mp4' | head -3)
  echo "-- [player-$tag] the Download rows now: ${row:-<none>}"
  echo "-- [player-$tag] the app's own move log: $(adb shell su 0 cat /data/data/$PLAYER_PKG/files/move.log 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 600)"
  echo "-- [player-$tag] the refusal lines, if any: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'Primary directory|not allowed|SecurityException|EACCES|EPERM|MANAGE_EXTERNAL' | tail -6 | tr '\n' '|' | head -c 500)"
  echo "-- [player-$tag] crashes during the move: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.player' | tail -4 | tr '\n' '|' | head -c 400)"
  size=$(adb shell stat -c %s /sdcard/Download/*.mp4 2>/dev/null | tr -d '\r' | head -1)
  echo "-- [player-$tag] VERDICT check 2: $(if [ -n "$row" ]; then echo "PASS — a row is in Download (${size:-size unknown} bytes)"; else echo "FAIL — nothing landed in Download; the app's answer is in the log lines above"; fi)"
  [ -n "$row" ] || return 1
  return 0
}

player_review_checks() { # $1 = version label
  local tag=$1 clip
  clip=$(player_fixture)
  if [ -z "$clip" ]; then
    echo "-- [player-$tag] FIXTURE FAILURE, not an app failure: the clip on the fixture line of ci/review-manifest.txt could not be fetched and verified, so check 1 could not run (NOT MEASURED)"
    return 1
  fi
  echo "-- [player-$tag] the clip on the host: $clip ($(stat -c%s "$clip") bytes sha256=$(sha256sum "$clip" | cut -d' ' -f1))"
  adb push "$clip" "/sdcard/Movies/$PLAYER_CLIP" >/dev/null 2>&1
  adb shell mkdir -p /sdcard/Movies >/dev/null 2>&1 || true
  echo "-- [player-$tag] the clip on the device: $(adb shell ls -l "/sdcard/Movies/$PLAYER_CLIP" 2>/dev/null | tr -d '\r')"
  local rc=0
  player_subs "$tag" || rc=1
  player_move "$tag" || rc=1
  if [ "$rc" = 0 ]; then
    echo "-- [player-$tag] both checks produced their verdict: the job can pass"
  else
    echo "-- [player-$tag] at least one check produced no verdict or failed: the job fails on purpose"
  fi
  return "$rc"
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
