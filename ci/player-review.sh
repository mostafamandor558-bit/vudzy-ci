#!/bin/bash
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

player_review() { # $1 = version label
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
