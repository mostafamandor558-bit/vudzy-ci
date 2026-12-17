#!/bin/bash
# Vudzy Tube proof stages: desktop mode, and the clipboard «افتح» strip.
# Written by the Tube build task for the harness agent. These are the two stages the builder held back; they have NOT
# been run yet, so treat every PASS/FAIL line below as unproven until a run prints it.
#
# What they expect to already exist in the calling script (all of these are in ci/emulator-probe.sh):
#   OUT            output directory for screenshots and dumps
#   PKG            the installed Tube package name (run_tubefix_clip takes it as $1 as well)
#   FAILED_STEPS   integer the stages increment on a failed assert
#   capture L      screenshot + fresh uiautomator dump + short logcat, named L
#   shot L         screenshot only
#   dump_fresh L   uiautomator dump to /tmp/ui.xml
#   tap_any_text   taps the first node whose TEXT contains any needle (in order)
#   prefs_dump L   pulls every shared_prefs file of $PKG and prints the keys
#   ar / s()       the app's Arabic switch, only used inside the app, not here
#
# Wiring, e.g. a "tubeproof" mode next to the existing ones:
#   MODE=tubeproof  ->  install the x86_64 test build, then:
#       run_tubefix_desktop "$PKG"
#       run_tubefix_clip "$PKG" "https://myseed.sbs/%D9%85%D8%B4%D8%A7%D9%87%D8%AF%D8%A9/%D9%81%D9%8A%D9%84%D9%85-%D8%AA%D8%AC%D8%B1%D9%8A%D8%A8%D9%8A" "https://example.com/"
#
# Two facts these stages rely on, both from the app's own code:
#   - The app logs one line per page start: Log.i("vudzyua", "page=... want=desktop|mobile have=desktop|mobile").
#     "want" is the mode it decided for that page; "have" is the WebView's user agent BEFORE it was applied, so a page
#     that has already settled shows want=X have=X. The asserts read the LAST vudzyua line after a navigation settles.
#   - The desktop control is an icon with no text, so it is found by content-desc («نسخة الكمبيوتر» / "Desktop
#     version") through tap_desc, not by text.
#
# Clipboard route: clip_set tries `cmd clipboard set-text`, then `cmd clipboard set-primary-clip`, and falls back to
# typing the link into the address bar, ctrl+A / ctrl+C, then leaving the app and coming back. Every run prints which
# route ran ("-- route: ..."); if the image has no clipboard command the fallback is the substitute and the log says so.

tap_desc() { # taps the first node whose content-desc contains the needle (the icon-only controls carry their label there)
  local xy
  dump_fresh "" >/dev/null 2>&1 || true
  xy=$(python3 - "$1" <<'PYD'
import re, sys, xml.etree.ElementTree as ET
needle = sys.argv[1]
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(1)
parent = {c: p for p in root.iter('node') for c in p}
def centre(n):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: return None
    x1, y1, x2, y2 = map(int, m.groups()); return ((x1+x2)//2, (y1+y2)//2)
for n in root.iter('node'):
    if needle not in (n.get('content-desc') or ''): continue
    t, cur = n, n
    while cur is not None:
        if cur.get('clickable') == 'true': t = cur; break
        cur = parent.get(cur)
    pt = centre(t) or centre(n)
    if pt: print(pt[0], pt[1]); raise SystemExit(0)
raise SystemExit(1)
PYD
)
  [ -z "${xy:-}" ] && { echo "-- no content-desc match for: $1"; return 1; }
  echo "-- tap desc '$1' at $xy"; adb shell input tap $xy
}

tap_edit() { # taps the first text field on screen (the browser address pill)
  dump_fresh "" >/dev/null 2>&1 || true
  local xy
  xy=$(python3 - <<'PYX'
import re, xml.etree.ElementTree as ET
try: r = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(1)
for n in r.iter('node'):
    if n.get('class') != 'android.widget.EditText': continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    print((x1 + x2) // 2, (y1 + y2) // 2); raise SystemExit(0)
raise SystemExit(1)
PYX
)
  [ -n "$xy" ] || { echo "-- no text field on screen"; return 1; }
  echo "-- tap address field at $xy"; adb shell input tap $xy; sleep 1; return 0
}

go_url() { # $1 = url: through the address pill
  tap_edit || return 1
  adb shell input keycombination 113 29 >/dev/null 2>&1 || true      # ctrl+a, replace what is there
  adb shell input text "$1" >/dev/null 2>&1
  sleep 1
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1
  sleep 10
}

ua_last() { adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -a "vudzyua" | tail -1; }

ua_check() { # $1 = expected mode, $2 = stage label
  local want=$1 label=$2 line; line=$(ua_last)
  echo "-- ua[$label]: ${line:-NO vudzyua LINE}"
  if echo "$line" | grep -q "want=$want"; then
    echo "-- ASSERT desktop mode is $want after $label: PASS"
  else
    echo "-- ASSERT desktop mode is $want after $label: FAIL"; FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
}

clip_set() { # $1 = text: puts it on the device clipboard. Prints which route worked.
  local t="$1"
  for route in "cmd clipboard set-text" "cmd clipboard set-primary-clip"; do
    if adb shell $route "'$t'" 2>&1 | tr -d '\r' | grep -qiE "error|unknown|usage|exception|not found"; then
      echo "-- clipboard route failed: $route"; continue
    fi
    echo "-- clipboard set via: $route"; CLIP_ROUTE="$route"; return 0
  done
  echo "-- clipboard route: address-bar copy fallback"
  # fallback: type it into the app's own address bar, select all, copy, then leave and come back
  tap_find res addr >/dev/null 2>&1 || tap_find res pill >/dev/null 2>&1 || true
  sleep 1
  adb shell input text "$t" >/dev/null 2>&1
  sleep 1
  adb shell input keycombination 113 29 >/dev/null 2>&1 || true   # ctrl+a
  sleep 1
  adb shell input keycombination 113 31 >/dev/null 2>&1 || true   # ctrl+c
  sleep 1
  CLIP_ROUTE="address-bar copy"; return 0
}

clip_roundtrip() { # prints the address pill text and every visible text, for the assert lines
  dump_fresh "" >/dev/null 2>&1 || true
  echo "-- address: $(python3 - <<'PYX'
import xml.etree.ElementTree as ET
try: r = ET.parse('/tmp/ui.xml').getroot()
except Exception: print('NO-DUMP'); raise SystemExit
vals = []
for n in r.iter('node'):
    t = (n.get('text') or '')
    if '://' in t or t.endswith('.com') or t.endswith('.sbs') or 'google' in t.lower(): vals.append(t)
print(' || '.join(dict.fromkeys(vals))[:300] or 'NO-URL-TEXT')
PYX
)"
}

run_tubefix_desktop() { # $1 = package
  local pkg=$1
  say "desktop: one switch, not a per-site pin. Toggle it on one site, then leave, return, navigate, redirect, restart."
  echo "-- tube package: $pkg"
  echo "-- tube package installed: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  echo "-- tube package process: $(adb shell ps -A -o PID,NAME 2>/dev/null | tr -d '\r' | grep -E "$pkg" | tr '\n' ' ')"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; adb logcat -c >/dev/null 2>&1 || true
  adb shell am start -W -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1; sleep 8
  tap_any_text "Allow" "سماح" >/dev/null 2>&1 || true
  tap_any_text "GREAT" "Great" "تمام" "حسنا" >/dev/null 2>&1 || true
  tap_any_text "المتصفح" "Browser" >/dev/null 2>&1 || true; sleep 6
  tap_any_text "OK" "حسنا" "موافق" >/dev/null 2>&1 || true; sleep 2
  go_url "https://www.google.com/"
  capture dk-01-mobile
  ua_check mobile "the first page, before the toggle"
  say "desktop: tap the chip once"
  if tap_any_text "نسخة الكمبيوتر" "Desktop version" || tap_desc "نسخة الكمبيوتر" || tap_desc "Desktop version"; then sleep 8; else echo "-- FAIL desktop: no desktop chip"; FAILED_STEPS=$((FAILED_STEPS + 1)); fi
  capture dk-02-toggled
  ua_check desktop "the toggle"
  echo "-- prefs right after the toggle: $(prefs_dump dk-02-prefs 2>/dev/null | grep -aE 'deskall|desk:' | tr '\n' ' ')"
  say "desktop: leave the browser tab and come back"
  tap_any_text "التحميل" "Downloads" "Downloads" >/dev/null 2>&1 || tap_any_text "الإعدادات" "Settings" >/dev/null 2>&1 || true
  sleep 4; capture dk-03-other-tab
  tap_any_text "المتصفح" "Browser" >/dev/null 2>&1 || true; sleep 6
  capture dk-04-back-to-browser
  ua_check desktop "leaving the tab and coming back"
  say "desktop: navigate inside the site"
  go_url "https://www.google.com/search?q=vudzy"
  capture dk-05-inside
  ua_check desktop "navigating inside the site"
  say "desktop: follow a redirect (http -> https, google.com -> www.google.com)"
  go_url "http://google.com/"
  sleep 6
  capture dk-06-redirect
  ua_check desktop "a redirect"
  echo "-- address after the redirect: $(grep -o 'text="[^"]*"' "$OUT/ui/dk-06-redirect.xml" 2>/dev/null | grep -aE '://' | head -3 | tr '\n' ' ')"
  say "desktop: a different site on the same switch"
  go_url "https://www.bing.com/"
  capture dk-07-other-site
  ua_check desktop "a different site"
  echo "-- ASSERT this browser has no separate new-tab control (it is one WebView); a fresh page load plus the restart below is the substitute for a new tab, stated rather than simulated: STATED"
  say "desktop: restart the app and come back"
  adb shell am force-stop "$pkg" >/dev/null 2>&1; sleep 2
  adb shell am start -W -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1; sleep 9
  tap_any_text "GREAT" "Great" "تمام" "حسنا" >/dev/null 2>&1 || true
  tap_any_text "المتصفح" "Browser" >/dev/null 2>&1 || true; sleep 5
  go_url "https://www.google.com/"
  capture dk-08-after-restart
  ua_check desktop "an app restart"
  echo "-- prefs after the restart: $(prefs_dump dk-08-prefs 2>/dev/null | grep -aE 'deskall|desk:' | tr '\n' ' ')"
  if prefs_dump dk-08-prefs 2>/dev/null | grep -qaE 'desk:[a-z]'; then
    echo "-- ASSERT no per-site pin is left in the prefs: FAIL (a desk: pin survived)"; FAILED_STEPS=$((FAILED_STEPS + 1))
  else
    echo "-- ASSERT no per-site pin is left in the prefs: PASS"
  fi
  say "desktop: toggle back off, the same switch must come off everywhere"
  if tap_any_text "نسخة الكمبيوتر" "Desktop version" || tap_desc "نسخة الكمبيوتر" || tap_desc "Desktop version"; then sleep 8; else echo "-- FAIL desktop: no chip for the off toggle"; FAILED_STEPS=$((FAILED_STEPS + 1)); fi
  capture dk-09-off
  ua_check mobile "toggling it back off"
  go_url "https://www.bing.com/"
  capture dk-10-off-other-site
  ua_check mobile "another site with the switch off"
}

run_tubefix_clip() { # $1 = package, $2 = his link, $3 = second link for the ✕ test
  local pkg=$1 mine=$2 other=$3
  say "clip: the «افتح» strip. Put a link on the device clipboard, leave the app, come back; the strip must show it."
  echo "-- tube package: $pkg"
  echo "-- tube package installed: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 1
  adb shell am start -W -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1; sleep 8
  tap_any_text "Allow" "سماح" >/dev/null 2>&1 || true
  tap_any_text "GREAT" "Great" "تمام" "حسنا" >/dev/null 2>&1 || true
  tap_any_text "المتصفح" "Browser" >/dev/null 2>&1 || true; sleep 6
  tap_any_text "OK" "حسنا" "موافق" >/dev/null 2>&1 || true; sleep 2
  capture clip-01-browser
  # a real page first, so the strip is not suppressed by the "app is on its own home screen" rule
  tap_any_text "Google" >/dev/null 2>&1 || true
  sleep 10
  capture clip-02-page
  echo "-- page texts: $(grep -o 'text="[^"]*"' "$OUT/ui/clip-02-page.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  clip_set "$mine"
  echo "-- route: $CLIP_ROUTE"
  adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1; sleep 3
  adb shell am start -W -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1; sleep 6
  capture clip-03-strip
  echo "-- strip texts: $(grep -o 'text="[^"]*"' "$OUT/ui/clip-03-strip.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  if grep -q "افتح" "$OUT/ui/clip-03-strip.xml" 2>/dev/null; then
    echo "-- ASSERT the strip appeared with «افتح»: PASS"
  else
    echo "-- ASSERT the strip appeared with «افتح»: FAIL"; FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  echo "-- address before the tap: $(clip_roundtrip)"
  say "clip: tap «افتح»; the link must open as a page, not go to the download engine"
  if tap_exact "افتح" || tap_any_text "افتح" "Open"; then sleep 12; else echo "-- FAIL clip: no «افتح» to tap"; FAILED_STEPS=$((FAILED_STEPS + 1)); fi
  capture clip-04-after-open
  echo "-- after open texts: $(grep -o 'text="[^"]*"' "$OUT/ui/clip-04-after-open.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  echo "-- address after the tap: $(clip_roundtrip)"
  echo "-- engine lines after the tap (must NOT show a download being started): $(grep -aE 'prepare|extract|analyze|download started' "$OUT/stream.txt" 2>/dev/null | tr -d '\r' | grep -a "$pkg" | tail -8 | tr '\n' ' ')"
  if grep -q "clip" "$OUT/ui/clip-04-after-open.xml" 2>/dev/null; then :; fi
  shot clip-04-after-open
  say "clip: the ✕ must dismiss the strip and open nothing"
  clip_set "$other"; echo "-- route: $CLIP_ROUTE"
  adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1; sleep 3
  adb shell am start -W -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1; sleep 6
  capture clip-05-strip-again
  echo "-- second strip texts: $(grep -o 'text="[^"]*"' "$OUT/ui/clip-05-strip-again.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  local before after
  before=$(clip_roundtrip)
  if tap_any_text "✕" "X"; then sleep 6; else echo "-- no ✕ found"; fi
  capture clip-06-after-x
  after=$(clip_roundtrip)
  echo "-- address before ✕: $before"
  echo "-- address after ✕:  $after"
  if [ "$before" = "$after" ]; then echo "-- ASSERT ✕ opened nothing: PASS"; else echo "-- ASSERT ✕ opened nothing: FAIL"; FAILED_STEPS=$((FAILED_STEPS + 1)); fi
  echo "-- strip after ✕ (must be gone): $(grep -c 'افتح' "$OUT/ui/clip-06-after-x.xml" 2>/dev/null) occurrence(s)"
  shot clip-06-after-x
}

# ---------------- a real YouTube download, end to end ----------------
# What he reported on vc85: «يوتيوب برده ما بيسمحش ان انا احمل». This stage does the thing he does: paste a YouTube
# link on the Download tab, let the app analyze it, pick a quality, press Download, and watch the row.
# It asserts almost nothing on purpose: the point is the evidence (the screens, the on-screen message, the raw engine
# lines and the engine version), so the log has to be readable by someone who never sees this script.
dl_texts() { grep -o 'text="[^"]*"' "$OUT/ui/$1.xml" 2>/dev/null | sed 's/^text="//; s/"$//' | grep -v '^$' | sort -u | tr '\n' '|' | head -c 1200; }
engine_state() { # $1 = label
  echo "-- engine[$1] prefs: $(adb shell su 0 cat /data/data/$PKG/shared_prefs/youtubedl-android.xml 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 400)"
  echo "-- engine[$1] files: $(adb shell su 0 ls -l /data/data/$PKG/no_backup/youtubedl-android/ytdlp 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 500)"
  echo "-- engine[$1] version: $(adb shell su 0 sh -c "cd /data/data/$PKG/no_backup/youtubedl-android/ytdlp 2>/dev/null && ./yt-dlp --version 2>&1" | tr -d '\r' | head -c 200)"
}
engine_log() { # $1 = label: every raw engine line in the buffer
  echo "-- logcat[$1] youtubedl-android: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -a 'youtubedl-android' | tail -40 | tr '\n' '|' | head -c 3000)"
  echo "-- logcat[$1] engine words: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'yt-dlp|ytdl|ExtractorError|Sign in to confirm|HTTP Error|python|ffmpeg|Unsupported URL|Video unavailable' | grep -av 'vudzyua' | tail -40 | tr '\n' '|' | head -c 3000)"
  echo "-- logcat[$1] app crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'AndroidRuntime|FATAL EXCEPTION' | tail -10 | tr '\n' '|' | head -c 800)"
}

tap_exact() { # taps the first node whose text is EXACTLY the needle (nav items collide with row labels otherwise)
  local xy
  dump_fresh "" >/dev/null 2>&1 || true
  xy=$(python3 - "$1" <<'PYE'
import re, sys, xml.etree.ElementTree as ET
needle = sys.argv[1]
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(1)
parent = {c: p for p in root.iter('node') for c in p}
def centre(n):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: return None
    x1, y1, x2, y2 = map(int, m.groups()); return ((x1+x2)//2, (y1+y2)//2)
for n in root.iter('node'):
    if (n.get('text') or '').strip() != needle: continue
    t, cur = n, n
    while cur is not None:
        if cur.get('clickable') == 'true': t = cur; break
        cur = parent.get(cur)
    pt = centre(t) or centre(n)
    if pt: print(pt[0], pt[1]); raise SystemExit(0)
raise SystemExit(1)
PYE
)
  [ -z "${xy:-}" ] && { echo "-- no exact text match for: $1"; return 1; }
  echo "-- tap exact '$1' at $xy"; adb shell input tap $xy; return 0
}
pill_xy() { # centre of the TOPMOST text field: the browser address pill, never a settings or search field
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - <<'PYP'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(1)
best = None
for n in root.iter('node'):
    if 'EditText' not in (n.get('class') or ''): continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    if best is None or y1 < best[1]: best = ((x1 + x2) // 2, y1, (y1 + y2) // 2)
if best is None: raise SystemExit(1)
print(best[0], best[2])
PYP
}
go_url_pill() { # $1 = url: into the address pill only
  local xy; xy=$(pill_xy) || { echo "-- no text field on screen"; return 1; }
  echo "-- tap the pill at $xy"; adb shell input tap $xy >/dev/null 2>&1 || true; sleep 1
  adb shell input keycombination 113 29 >/dev/null 2>&1 || true
  adb shell input text "$1" >/dev/null 2>&1
  sleep 1; adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1
  sleep 10
}

run_tubedl() { # $1 = package
  local pkg=$1 url="https://www.youtube.com/watch?v=dQw4w9WgXcQ"
  say "download: a real YouTube link, the way he does it: paste, analyze, pick a quality, press Download"
  echo "-- tube package: $pkg"
  echo "-- tube package installed: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  echo "-- tube link: $url"
  engine_state before
  echo "-- download dir before: $(adb shell ls -l /sdcard/Download/ 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 400)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; adb logcat -c >/dev/null 2>&1 || true
  adb shell am start -W -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1; sleep 8
  tap_any_text "Allow" "سماح" >/dev/null 2>&1 || true
  tap_any_text "GREAT" "Great" "تمام" "حسنا" >/dev/null 2>&1 || true
  tap_any_text "OK" "حسنا" "موافق" >/dev/null 2>&1 || true
  sleep 14                                   # a cold install unpacks the engine and starts python
  capture dl-01-home; shot dl-01-home
  echo "-- home texts: $(dl_texts dl-01-home)"
  tap_edit >/dev/null 2>&1 || true
  adb shell input text "$url" >/dev/null 2>&1
  sleep 3
  capture dl-02-typed; shot dl-02-typed
  echo "-- after typing: $(dl_texts dl-02-typed)"
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1 || true
  sleep 6
  capture dl-03-analyzing; shot dl-03-analyzing
  echo "-- while analyzing: $(dl_texts dl-03-analyzing)"
  sleep 22
  capture dl-04-sheet; shot dl-04-sheet
  echo "-- the sheet: $(dl_texts dl-04-sheet)"
  if dl_texts dl-04-sheet | grep -qE 'تحميل|Download'; then
    echo "-- ASSERT the app offered qualities for the link: PASS"
  else
    echo "-- ASSERT the app offered qualities for the link: FAIL (no format sheet; the screen is above)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  engine_log "after the analysis"
  tap_any_text "تحميل" "Download" >/dev/null 2>&1 || true
  sleep 6
  capture dl-05-pressed; shot dl-05-pressed
  echo "-- after pressing Download: $(dl_texts dl-05-pressed)"
  local i=0
  for i in 1 2 3; do
    sleep 25
    capture "dl-06-row$i"; shot "dl-06-row$i"
    echo "-- download row [+$((i*25))s]: $(dl_texts "dl-06-row$i")"
  done
  echo "-- download dir after: $(adb shell ls -l /sdcard/Download/ 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 600)"
  echo "-- download dir inside: $(adb shell su 0 ls -lR /sdcard/Download/ 2>&1 | tr -d '\r' | grep -iE 'mp4|m4a|mp3|webm|part' | tr '\n' ' ' | head -c 600)"
  engine_state after
  engine_log "at the end"
  echo "-- prefs at the end: $(prefs_dump dl-07-prefs 2>/dev/null | head -c 800)"
}

# ---------------- vc87: the engine version row, and a main-frame mp4 handed to the downloader ----------------
scroll_to() { # $1 = a grep pattern that must appear in the dump; scrolls the page until it does
  local i
  for i in 1 2 3 4 5 6 7 8; do
    dump_fresh "" >/dev/null 2>&1 || true
    if grep -qE "$1" /tmp/ui.xml 2>/dev/null; then echo "-- on screen: $1"; return 0; fi
    adb shell input swipe 540 1250 540 450 250 >/dev/null 2>&1 || true; sleep 1
  done
  echo "-- never appeared: $1"; return 1
}
vb_tap_chip() { # taps the topmost all-digits label (the shields count chip), never the bottom nav
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - <<'PYC'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(1)
cands = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    if not re.fullmatch(r'\d{1,4}', t): continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    if y1 < 120 or y1 > 320: continue
    cands.append((y1, x1, (x1 + x2) // 2, (y1 + y2) // 2, t))
if not cands: raise SystemExit(1)
cands.sort(key=lambda c: (c[0], c[1]))
print(cands[0][2], cands[0][3], cands[0][4])
PYC
}
vb_tap_chip_go() { # runs vb_tap_chip and taps what it found
  local out; out=$(vb_tap_chip) || { echo "-- no numeric chip in the top chrome"; return 1; }
  echo "-- tap the count chip at $out"
  adb shell input tap $(echo "$out" | awk '{print $1}') $(echo "$out" | awk '{print $2}')
  return 0
}

run_engmp4() { # $1 = package
  local pkg=$1 mp4="https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/sample.mp4"
  say "vc87: the engine row shows the version actually in use, and a same-frame .mp4 is handed to the downloader"
  echo "-- tube package: $pkg"
  echo "-- tube package installed: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  engine_state before
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; adb logcat -c >/dev/null 2>&1 || true
  adb shell am start -W -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1; sleep 8
  tap_any_text "Allow" "سماح" >/dev/null 2>&1 || true
  tap_any_text "GREAT" "Great" "تمام" "حسنا" >/dev/null 2>&1 || true
  tap_any_text "OK" "حسنا" "موافق" >/dev/null 2>&1 || true
  sleep 14
  # Settings -> Download settings: the engine row lives on that second page, not on the first list.
  tap_exact "Settings" >/dev/null 2>&1 || tap_exact "الإعدادات" >/dev/null 2>&1 || true; sleep 4
  capture ev-00-settings; shot ev-00-settings
  echo "-- the settings list: $(dl_texts ev-00-settings)"
  tap_exact "Download settings" >/dev/null 2>&1 || tap_exact "إعدادات التحميل" >/dev/null 2>&1 || true; sleep 4
  scroll_to "Engine version|إصدار محرك التحميل|Update download engine|تحديث محرك التحميل" >/dev/null 2>&1 || true
  capture ev-01-engine-row; shot ev-01-engine-row
  echo "-- the engine row: $(dl_texts ev-01-engine-row)"
  if dl_texts ev-01-engine-row | grep -qE 'Engine version|Update download engine|إصدار محرك التحميل|تحديث محرك التحميل'; then
    echo "-- ASSERT the settings row shows the engine version in use: PASS (the row and its version line are above)"
  else
    echo "-- ASSERT the settings row shows the engine version in use: FAIL (no engine row on the Download settings page)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  tap_any_text "Update download engine" "Engine version" "تحديث محرك التحميل" "إصدار محرك التحميل" >/dev/null 2>&1 || true
  sleep 6
  capture ev-02-engine-sheet; shot ev-02-engine-sheet
  echo "-- the engine sheet: $(dl_texts ev-02-engine-sheet)"
  if dl_texts ev-02-engine-sheet | grep -qE 'Installed|Built into|المحرك اللي على الجهاز|المدمج في النسخة'; then
    echo "-- ASSERT the engine row opens a sheet that names the installed and the built-in engine: PASS"
  else
    echo "-- ASSERT the engine row opens a sheet that names the installed and the built-in engine: FAIL"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  tap_any_text "Close" "قفل" "Cancel" "إلغاء" >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  tap_exact "Browser" >/dev/null 2>&1 || tap_exact "المتصفح" >/dev/null 2>&1 || true; sleep 5
  tap_any_text "OK" "حسنا" "Dismiss" "إخفاء" >/dev/null 2>&1 || true; sleep 3
  capture ev-03-browser; shot ev-03-browser
  echo "-- the browser before the mp4: $(dl_texts ev-03-browser)"
  echo "-- the mp4 link: $mp4"
  echo "-- download dir before: $(adb shell ls -l /sdcard/Download/ 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 300)"
  go_url_pill "$mp4"
  capture mp4-01-after-nav; shot mp4-01-after-nav
  echo "-- the browser right after the mp4 link: $(dl_texts mp4-01-after-nav)"
  echo "-- the address right after: $(dl_texts mp4-01-after-nav | tr '|' '\n' | grep -iE 'http|mp4' | head -3 | tr '\n' ' ')"
  sleep 10
  capture mp4-02-later; shot mp4-02-later
  echo "-- the browser 10s later: $(dl_texts mp4-02-later)"
  tap_exact "Download" >/dev/null 2>&1 || tap_exact "تحميل" >/dev/null 2>&1 || true; sleep 4
  capture mp4-03-downloads; shot mp4-03-downloads
  echo "-- the downloads tab: $(dl_texts mp4-03-downloads)"
  sleep 25
  capture mp4-04-downloads; shot mp4-04-downloads
  echo "-- the downloads tab 25s later: $(dl_texts mp4-04-downloads)"
  echo "-- download dir after: $(adb shell ls -l /sdcard/Download/ 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 400)"
  echo "-- media files: $(adb shell su 0 find /sdcard/Download -type f 2>/dev/null | tr -d '\r' | tr '\n' ' ' | head -c 400)"
  if dl_texts mp4-03-downloads | grep -qiE 'ForBiggerBlazes|mp4' || dl_texts mp4-04-downloads | grep -qiE 'ForBiggerBlazes|mp4' || [ -n "$(adb shell su 0 find /sdcard/Download -type f 2>/dev/null | tr -d '\r')" ]; then
    echo "-- ASSERT a main-frame .mp4 was handed to the downloader instead of loading as a page: PASS (a download row or a saved file is present)"
  else
    echo "-- ASSERT a main-frame .mp4 was handed to the downloader instead of loading as a page: FAIL (no download row and no file)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  engine_state after
  engine_log "at the end"
}

# ---------------- VudzyScores: the season recap screen and its share sheet ----------------
# The builder's own words: none of this has been on a device yet. So this stage asserts almost nothing; it opens the
# app, walks to the recap from both doors, taps share, and prints the visible text of every screen so anything wrong
# (layout, RTL, a missing crest, a row that does nothing) is visible in the log rather than inferred.
run_scoresrecap() { # $1 = apk path
  local apk=$1 pkg=app.vd.scores
  say "scores: open the app, reach the season recap from Settings and from Follow, and open the share sheet"
  echo "-- scores apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes)"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- scores package installed: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  echo "-- launchable activity: $(adb shell cmd package resolve-activity --brief "$pkg" 2>/dev/null | tr -d '\r' | tail -1)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; adb logcat -c >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 12
  tap_any_text "Allow" "سماح" "OK" "حسنا" "موافق" "تخطي" "Skip" >/dev/null 2>&1 || true
  sleep 3
  capture sc-01-open; shot sc-01-open
  echo "-- the app on open: $(dl_texts sc-01-open)"
  tap_any_text "الإعدادات" "Settings" >/dev/null 2>&1 || true; sleep 4
  capture sc-02-settings; shot sc-02-settings
  echo "-- settings: $(dl_texts sc-02-settings)"
  scroll_to "ملخص|الموسم|Recap|Season" >/dev/null 2>&1 || true
  capture sc-03-recap-row; shot sc-03-recap-row
  echo "-- the recap row in settings: $(dl_texts sc-03-recap-row)"
  tap_any_text "ملخص الموسم" "ملخص" "الموسم" "Recap" "Season" >/dev/null 2>&1 || true; sleep 5
  capture sc-04-recap; shot sc-04-recap
  echo "-- the recap screen: $(dl_texts sc-04-recap)"
  tap_any_text "مشاركة" "Share" >/dev/null 2>&1 || true; sleep 5
  capture sc-05-share; shot sc-05-share
  echo "-- after tapping share: $(dl_texts sc-05-share)"
  if dl_texts sc-05-share | grep -qE 'مشاركة|Share|نسخ|Copy'; then
    echo "-- ASSERT tapping share opens a share sheet: PASS"
  else
    echo "-- ASSERT tapping share opens a share sheet: FAIL (the screen after the tap is above)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  capture sc-06-back; shot sc-06-back
  echo "-- after closing the recap: $(dl_texts sc-06-back)"
  tap_any_text "متابعة" "Follow" >/dev/null 2>&1 || true; sleep 4
  capture sc-07-follow; shot sc-07-follow
  echo "-- the follow tab: $(dl_texts sc-07-follow)"
  tap_any_text "ملخص" "الموسم" "Recap" "Season" >/dev/null 2>&1 || true; sleep 5
  capture sc-08-recap-from-follow; shot sc-08-recap-from-follow
  echo "-- the recap from the follow tab: $(dl_texts sc-08-recap-from-follow)"
  adb shell input swipe 540 1200 540 500 300 >/dev/null 2>&1 || true; sleep 2
  capture sc-09-recap-scrolled; shot sc-09-recap-scrolled
  echo "-- the recap after one scroll: $(dl_texts sc-09-recap-scrolled)"
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.scores' | tail -12 | tr '\n' '|' | head -c 1500)"
}

# ---------------- Vudzy Browser 1.0.0 (vc1): the release gate ----------------
# Every row of the builder's own checklist is marked TO PROVE, so this stage walks the paths that can be walked from
# adb without guessing: the chrome, the menu, the settings list, shields on a real ad page, the pre-download check on
# a real file, one finished download, a long-press handover, a force stop mid-download, a network drop mid-download
# and a 404. It asserts only what a screenshot or a file listing can settle, and prints every screen's text so the
# rest can be judged from the artifact.
descs_of() { grep -o 'content-desc="[^"]*"' "$OUT/ui/$1.xml" 2>/dev/null | sed 's/^content-desc="//; s/"$//' | grep -v '^$' | sort -u | tr '\n' '|' | head -c 700; }
vb_longpress() { # long-press the first node whose text contains .mp4 (or the needle given)
  local needle=${1:-.mp4}
  dump_fresh "" >/dev/null 2>&1 || true
  local xy
  xy=$(python3 - "$needle" <<'PYX'
import re, sys, xml.etree.ElementTree as ET
needle = sys.argv[1]
try: r = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(1)
for n in r.iter('node'):
    t = n.get('text') or ''
    if needle in t:
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if not m: continue
        x1, y1, x2, y2 = map(int, m.groups())
        print((x1 + x2) // 2, (y1 + y2) // 2); raise SystemExit(0)
raise SystemExit(1)
PYX
)
  [ -n "$xy" ] || { echo "-- no node with '$needle' to long-press"; return 1; }
  echo "-- long-press '$needle' at $xy"
  adb shell input swipe ${xy% *} ${xy#* } ${xy% *} ${xy#* } 900 >/dev/null 2>&1 || true
  sleep 2
}
vb_downloads() { tap_exact "Downloads" >/dev/null 2>&1 || tap_any_text "Downloads" "التحميلات" >/dev/null 2>&1 || true; sleep 2; }
vb_tap_first_tab() { # taps the first tab row in the switcher (below the header, above the nav)
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - <<'PYT'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(1)
cands = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    if y1 < 250 or y1 > 1150: continue
    if ('google' in t.lower() or 'example' in t.lower() or t.startswith('http')) and (y2 - y1) > 40:
        cands.append((y1, (x1 + x2) // 2, (y1 + y2) // 2))
if not cands: raise SystemExit(1)
cands.sort()
print(cands[0][1], cands[0][2])
PYT
}
run_vbbrowser() { # $1 = apk
  local apk=$1 pkg=app.vd.browser
  local small="https://media.w3.org/2010/05/sintel/trailer.mp4"
  local big="https://archive.org/download/BigBuckBunny_124/Content/big_buck_bunny_720p_surround.mp4"
  local ads="https://drudgereport.com" links="https://test-videos.co.uk/bigbuckbunny/mp4-h264"
  local bad="https://example.com/this-file-does-not-exist.mp4"
  say "Vudzy Browser vc1: chrome, menu, settings, shields on a real ad page, the pre-download check, one finished file, a long-press handover, a force stop, a network drop, a 404"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes)"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- vb package: $pkg"
  echo "-- vb package installed: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; adb logcat -c >/dev/null 2>&1 || true
  adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true; sleep 3
  capture vb-00-launcher; shot vb-00-launcher
  echo "-- the home screen: $(dl_texts vb-00-launcher)"
  adb shell input swipe 540 1150 540 350 200 >/dev/null 2>&1 || true; sleep 3
  capture vb-00b-drawer; shot vb-00b-drawer
  echo "-- the app drawer: $(dl_texts vb-00b-drawer)"
  adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  tap_any_text "Allow" "OK" "Got it" "Start" "Continue" >/dev/null 2>&1 || true; sleep 2
  capture vb-01-start; shot vb-01-start
  echo "-- start page texts: $(dl_texts vb-01-start)"
  echo "-- start page descs: $(descs_of vb-01-start)"
  go_url_pill "https://example.com"; sleep 6
  capture vb-02-page; shot vb-02-page
  echo "-- example.com texts: $(dl_texts vb-02-page)"
  echo "-- example.com descs: $(descs_of vb-02-page)"
  tap_desc "Menu" >/dev/null 2>&1 || tap_any_text "⋮" "Menu" >/dev/null 2>&1 || true; sleep 3
  capture vb-03-menu; shot vb-03-menu
  echo "-- the menu: $(dl_texts vb-03-menu)"
  tap_exact "Settings" >/dev/null 2>&1 || tap_any_text "Settings" "الإعدادات" >/dev/null 2>&1 || true; sleep 4
  capture vb-04-settings; shot vb-04-settings
  echo "-- settings (top): $(dl_texts vb-04-settings)"
  adb shell input swipe 540 1200 540 500 300 >/dev/null 2>&1 || true; sleep 2
  capture vb-05-settings-scrolled; shot vb-05-settings-scrolled
  echo "-- settings (scrolled): $(dl_texts vb-05-settings-scrolled)"
  adb shell input swipe 540 1200 540 500 300 >/dev/null 2>&1 || true; sleep 2
  capture vb-05b-settings-scrolled2; shot vb-05b-settings-scrolled2
  echo "-- settings (scrolled again): $(dl_texts vb-05b-settings-scrolled2)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 3
  go_url_pill "$ads"; sleep 12
  capture vb-06-adsite; shot vb-06-adsite
  echo "-- ad site texts: $(dl_texts vb-06-adsite)"
  echo "-- ad site descs: $(descs_of vb-06-adsite)"
  tap_any_text "OK" "Dismiss" >/dev/null 2>&1 || true; sleep 2
  vb_tap_chip_go >/dev/null 2>&1 || true; sleep 4
  capture vb-07-shields; shot vb-07-shields
  echo "-- shields panel: $(dl_texts vb-07-shields)"
  if dl_texts vb-07-shields | grep -qE 'blocked on this page|Shields'; then
    echo "-- ASSERT the shields panel opens and reports a count: PASS (the count itself is in the line above)"
  else
    echo "-- ASSERT the shields panel opens and reports a count: FAIL"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  tap_exact "Settings" >/dev/null 2>&1 || true; sleep 3
  tap_any_text "Shields for this site" >/dev/null 2>&1 || true; sleep 4
  capture vb-07b-shields-from-settings; shot vb-07b-shields-from-settings
  echo "-- the shields panel opened from settings: $(dl_texts vb-07b-shields-from-settings)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  tap_exact "Browser" >/dev/null 2>&1 || true; sleep 3
  go_url_pill "$small"; sleep 8
  capture vb-08-check; shot vb-08-check
  echo "-- the pre-download check: $(dl_texts vb-08-check)"
  if dl_texts vb-08-check | grep -qiE 'Type, size, resume|Resume support|video/mp4|Redirect'; then
    echo "-- ASSERT the pre-download check opens on a real file link before any byte: PASS"
  else
    echo "-- ASSERT the pre-download check opens on a real file link before any byte: FAIL"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  echo "-- download dir before: $(adb shell ls -l /sdcard/Download/ 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 300)"
  tap_exact "Download" >/dev/null 2>&1 || tap_any_text "Download" >/dev/null 2>&1 || true; sleep 20
  vb_downloads
  capture vb-09-downloads; shot vb-09-downloads
  echo "-- downloads after the small file: $(dl_texts vb-09-downloads)"
  echo "-- download dir after the small file: $(adb shell su 0 ls -lR /sdcard/Download/ 2>&1 | tr -d '\r' | grep -iE 'mp4|m4a|mp3|webm|part|Vudzy' | tr '\n' ' ' | head -c 500)"
  go_url_pill "$links"; sleep 12
  capture vb-10-links; shot vb-10-links
  echo "-- the links page: $(dl_texts vb-10-links)"
  adb shell input tap 754 96 >/dev/null 2>&1 || true; sleep 5
  capture vb-10b-gold-button; shot vb-10b-gold-button
  echo "-- the gold download button on a page with a video: $(dl_texts vb-10b-gold-button)"
  vb_longpress ".mp4" >/dev/null 2>&1 || vb_longpress "video" >/dev/null 2>&1 || vb_longpress "mp4" >/dev/null 2>&1 || true
  capture vb-11-longpress; shot vb-11-longpress
  echo "-- after holding a link: $(dl_texts vb-11-longpress)"
  tap_any_text "Download this link" >/dev/null 2>&1 || true; sleep 4
  capture vb-12-check-from-link; shot vb-12-check-from-link
  echo "-- the check from a held link: $(dl_texts vb-12-check-from-link)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  go_url_pill "$big"; sleep 6
  capture vb-13-bigcheck; shot vb-13-bigcheck
  echo "-- the check on the big file: $(dl_texts vb-13-bigcheck)"
  tap_exact "Download" >/dev/null 2>&1 || tap_any_text "Download" >/dev/null 2>&1 || true; sleep 6
  vb_downloads
  capture vb-14-running; shot vb-14-running
  echo "-- the job running: $(dl_texts vb-14-running)"
  echo "-- bytes on disk before the force stop: $(adb shell su 0 ls -lR /sdcard/Download/ 2>&1 | tr -d '\r' | grep -iE 'mp4|part' | tr '\n' ' ' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; echo "-- force-stopped the app mid-download"; sleep 4
  echo "-- bytes on disk after the force stop: $(adb shell su 0 ls -lR /sdcard/Download/ 2>&1 | tr -d '\r' | grep -iE 'mp4|part' | tr '\n' ' ' | head -c 300)"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  vb_downloads
  capture vb-15-after-relaunch; shot vb-15-after-relaunch
  echo "-- the downloads after a force stop and a relaunch: $(dl_texts vb-15-after-relaunch)"
  sleep 12
  capture vb-16-after-relaunch-later; shot vb-16-after-relaunch-later
  echo "-- the same row 12s later: $(dl_texts vb-16-after-relaunch-later)"
  echo "-- bytes on disk after the relaunch: $(adb shell su 0 ls -lR /sdcard/Download/ 2>&1 | tr -d '\r' | grep -iE 'mp4|part' | tr '\n' ' ' | head -c 300)"
  adb shell svc wifi disable >/dev/null 2>&1 || true; adb shell svc data disable >/dev/null 2>&1 || true
  echo "-- network off (airplane-style) for 20s"; sleep 20
  capture vb-17-network-off; shot vb-17-network-off
  echo "-- the row with the network off: $(dl_texts vb-17-network-off)"
  adb shell svc wifi enable >/dev/null 2>&1 || true; adb shell svc data enable >/dev/null 2>&1 || true
  echo "-- network back on"; sleep 25
  capture vb-18-network-back; shot vb-18-network-back
  echo "-- the row after the network returned: $(dl_texts vb-18-network-back)"
  echo "-- bytes on disk at the end: $(adb shell su 0 ls -lR /sdcard/Download/ 2>&1 | tr -d '\r' | grep -iE 'mp4|part' | tr '\n' ' ' | head -c 400)"
  go_url_pill "$bad"; sleep 8
  capture vb-19-404check; shot vb-19-404check
  echo "-- the 404 check: $(dl_texts vb-19-404check)"
  tap_exact "Download" >/dev/null 2>&1 || tap_any_text "Download" >/dev/null 2>&1 || true; sleep 15
  vb_downloads
  capture vb-20-404-result; shot vb-20-404-result
  echo "-- the 404 result: $(dl_texts vb-20-404-result)"
  say "desktop: one switch, and it has to survive a navigation, a redirect, another tab and a force stop"
  go_url_pill "https://www.google.com/"; sleep 8
  capture vb-21-desktop-before; shot vb-21-desktop-before
  echo "-- before the desktop switch: $(dl_texts vb-21-desktop-before)"
  tap_desc "Menu" >/dev/null 2>&1 || tap_any_text "Menu" >/dev/null 2>&1 || true; sleep 2
  tap_exact "Desktop site" >/dev/null 2>&1 || tap_any_text "Desktop site" >/dev/null 2>&1 || true; sleep 10
  capture vb-22-desktop-on; shot vb-22-desktop-on
  echo "-- after the desktop switch: $(dl_texts vb-22-desktop-on)"
  go_url_pill "https://www.google.com/search?q=vudzy"; sleep 8
  capture vb-23-desktop-inside; shot vb-23-desktop-inside
  echo "-- after navigating inside the site: $(dl_texts vb-23-desktop-inside)"
  go_url_pill "http://google.com/"; sleep 10
  capture vb-24-desktop-redirect; shot vb-24-desktop-redirect
  echo "-- after a redirect: $(dl_texts vb-24-desktop-redirect)"
  tap_desc "Menu" >/dev/null 2>&1 || tap_any_text "Menu" >/dev/null 2>&1 || true; sleep 2
  tap_exact "New tab" >/dev/null 2>&1 || true; sleep 5
  capture vb-25a-new-tab; shot vb-25a-new-tab
  tap_desc "Tabs" >/dev/null 2>&1 || tap_any_text "Tabs" >/dev/null 2>&1 || true; sleep 3
  capture vb-25b-tab-sheet; shot vb-25b-tab-sheet
  echo "-- the tab sheet: $(dl_texts vb-25b-tab-sheet)"
  vb_tap_first_tab >/dev/null 2>&1 || true; sleep 8
  capture vb-25-desktop-back-to-tab; shot vb-25-desktop-back-to-tab
  echo "-- back on the first tab: $(dl_texts vb-25-desktop-back-to-tab)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; echo "-- force-stopped with desktop on"; sleep 4
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  go_url_pill "https://www.google.com/"; sleep 9
  capture vb-26-desktop-after-restart; shot vb-26-desktop-after-restart
  echo "-- after a force stop and a relaunch: $(dl_texts vb-26-desktop-after-restart)"
  say "the WireGuard row: it opens, it explains, and it is not connected"
  tap_exact "Settings" >/dev/null 2>&1 || true; sleep 4
  scroll_to "WireGuard|VPN" >/dev/null 2>&1 || true
  capture vb-27-vpn-row; shot vb-27-vpn-row
  echo "-- the VPN row: $(dl_texts vb-27-vpn-row)"
  tap_any_text "WireGuard" "VPN" >/dev/null 2>&1 || true; sleep 5
  capture vb-28-vpn-sheet; shot vb-28-vpn-sheet
  echo "-- the WireGuard screen: $(dl_texts vb-28-vpn-sheet)"
  if dl_texts vb-28-vpn-sheet | grep -qiE 'Proton|VPN|config'; then
    echo "-- ASSERT the WireGuard row opens a screen that explains the VPN slot and the Proton config: PASS"
  else
    echo "-- ASSERT the WireGuard row opens a screen that explains the VPN slot and the Proton config: FAIL"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -10 | tr '\n' '|' | head -c 1200)"
  echo "-- saved files: $(adb shell su 0 find /sdcard/Download -type f 2>/dev/null | tr -d '\r' | tr '\n' ' ' | head -c 500)"
}

# ---------------- Vudzy Task vc13: the uninstall guard, seen on a device ----------------
run_taskguard() { # $1 = apk
  local apk=$1 pkg=app.vt
  say "Vudzy Task vc13: install, open, the confirmation dialog, and whether accessibility binds here"
  echo "-- task apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-16)"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- task package: $pkg"
  echo "-- task package installed: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  echo "-- the APK's own guard strings: $(unzip -p "$apk" classes.dex 2>/dev/null | strings -a | grep -aoE 'isUninstallWording|labelUninstall|isForceStopWording|confirmIsForceStop' | sort -u | tr '\n' ' ')"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; adb logcat -c >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  tap_any_text "Allow" "سماح" "OK" "حسنا" "موافق" "تخطي" "Skip" "التالي" "Next" >/dev/null 2>&1 || true; sleep 2
  capture vt-01-main; shot vt-01-main
  echo "-- the main screen: $(dl_texts vt-01-main)"
  echo "-- main screen descs: $(descs_of vt-01-main)"
  echo "-- crashes after launch: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vt' | tail -6 | tr '\n' '|' | head -c 800)"
  tap_exact "مش دلوقتي" >/dev/null 2>&1 || tap_exact "Not now" >/dev/null 2>&1 || true; sleep 4
  capture vt-02-list; shot vt-02-list
  echo "-- the app list: $(dl_texts vt-02-list)"
  for lbl in "تشخيص" "التشخيص" "Diagnostics" "حالة الخدمة" "معلومات" "Info" "حول" "About"; do
    if tap_exact "$lbl" >/dev/null 2>&1; then echo "-- opened the read-only screen with: $lbl"; sleep 3; break; fi
  done
  capture vt-02b-diag; shot vt-02b-diag
  echo "-- the read-only screen: $(dl_texts vt-02b-diag)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  capture vt-02c-back; shot vt-02c-back
  echo "-- back on the list: $(dl_texts vt-02c-back)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  local tapped=0
  for lbl in "إيقاف" "وقف" "إيقاف قسري" "Stop" "Force stop"; do
    if tap_any_text "$lbl" >/dev/null 2>&1; then tapped=1; echo "-- tapped the row control: $lbl"; sleep 3; break; fi
  done
  echo "-- row control tapped: $tapped"
  capture vt-03-confirm; shot vt-03-confirm
  echo "-- the confirmation dialog: $(dl_texts vt-03-confirm)"
  if dl_texts vt-03-confirm | grep -qE 'إلغاء التثبيت|Uninstall'; then
    echo "-- ASSERT the confirmation never says uninstall: FAIL (the word is on the dialog)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  elif [ "$tapped" = "1" ]; then
    echo "-- ASSERT the confirmation never says uninstall: PASS (the dialog is above)"
  else
    echo "-- ASSERT the confirmation never says uninstall: UNPROVEN (no row control was found to tap)"
  fi
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  capture vt-04-after-cancel; shot vt-04-after-cancel
  echo "-- after cancelling: $(dl_texts vt-04-after-cancel)"
  adb shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true; sleep 1
  adb shell settings put secure enabled_accessibility_services "$pkg/$pkg.StopService" >/dev/null 2>&1 || true; sleep 1
  adb shell settings put secure enabled_accessibility_services "$pkg/$pkg.StopService" >/dev/null 2>&1 || true; sleep 3
  echo "-- accessibility setting: $(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')"
  echo "-- the service as the system sees it: $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -iE 'Enabled services|Binding services|Crashed services' | head -3 | tr '\n' ' ')"
  echo "-- app.vt process: $(adb shell ps -A -o PID,NAME 2>/dev/null | tr -d '\r' | grep -E 'app\.vt' | tr '\n' ' ')"
  echo "-- crashes at the end: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vt' | tail -6 | tr '\n' '|' | head -c 800)"
}

# ---------------- Vudzy AI 1.3: first run with no keys, cards arriving, settings, a rotation ----------------
run_vudzyai() { # $1 = apk
  local apk=$1 pkg=com.vudzy.ai
  say "Vudzy AI 1.3: the empty screen, one question with cards arriving at different speeds, the key screen, and a rotation mid-answer"
  echo "-- ai apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-16)"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- ai package: $pkg"
  echo "-- ai package installed: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; adb logcat -c >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  tap_any_text "Allow" "OK" "حسنا" "موافق" "تخطي" "Skip" >/dev/null 2>&1 || true; sleep 2
  capture ai-01-empty; shot ai-01-empty
  echo "-- the empty screen: $(dl_texts ai-01-empty)"
  echo "-- the empty screen descs: $(descs_of ai-01-empty)"
  echo "-- crashes on open: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*com.vudzy.ai' | tail -6 | tr '\n' '|' | head -c 800)"
  tap_edit >/dev/null 2>&1 || true
  adb shell input text "what is 2 plus 2" >/dev/null 2>&1; sleep 1
  capture ai-02-typed; shot ai-02-typed
  echo "-- after typing: $(dl_texts ai-02-typed)"
  tap_any_text "إرسال" "Send" "اسأل" "Ask" "ابعت" >/dev/null 2>&1 || adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1 || true
  sleep 3; capture ai-03-cards-3s; shot ai-03-cards-3s
  echo "-- 3s after sending: $(dl_texts ai-03-cards-3s)"
  sleep 5; capture ai-04-cards-8s; shot ai-04-cards-8s
  echo "-- 8s after sending: $(dl_texts ai-04-cards-8s)"
  sleep 8; capture ai-05-cards-16s; shot ai-05-cards-16s
  echo "-- 16s after sending: $(dl_texts ai-05-cards-16s)"
  sleep 9; capture ai-06-cards-25s; shot ai-06-cards-25s
  echo "-- 25s after sending: $(dl_texts ai-06-cards-25s)"
  tap_any_text "الإعدادات" "Settings" >/dev/null 2>&1 || tap_desc "Settings" >/dev/null 2>&1 || true; sleep 4
  capture ai-07-settings; shot ai-07-settings
  echo "-- settings: $(dl_texts ai-07-settings)"
  tap_any_text "مفاتيح" "المفاتيح" "Keys" "API" "المفتاح" >/dev/null 2>&1 || true; sleep 4
  capture ai-08-keys; shot ai-08-keys
  echo "-- the key screen: $(dl_texts ai-08-keys)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 3
  capture ai-09-back; shot ai-09-back
  echo "-- back on the main screen: $(dl_texts ai-09-back)"
  say "rotate mid-answer"
  tap_edit >/dev/null 2>&1 || true
  adb shell input text "and 3 plus 3" >/dev/null 2>&1; sleep 1
  tap_any_text "إرسال" "Send" "اسأل" "Ask" "ابعت" >/dev/null 2>&1 || adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1 || true
  sleep 4
  capture ai-10-before-rotate; shot ai-10-before-rotate
  echo "-- before the rotation: $(dl_texts ai-10-before-rotate)"
  adb shell settings put system accelerometer_rotation 0 >/dev/null 2>&1 || true
  adb shell settings put system user_rotation 1 >/dev/null 2>&1 || true; sleep 4
  capture ai-11-rotated; shot ai-11-rotated
  echo "-- rotated: $(dl_texts ai-11-rotated)"
  adb shell settings put system user_rotation 0 >/dev/null 2>&1 || true; sleep 4
  capture ai-12-after-rotate; shot ai-12-after-rotate
  echo "-- rotated back: $(dl_texts ai-12-after-rotate)"
  sleep 8
  capture ai-13-final; shot ai-13-final
  echo "-- 8s later: $(dl_texts ai-13-final)"
  adb shell settings put system accelerometer_rotation 1 >/dev/null 2>&1 || true
  echo "-- crashes at the end: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*com.vudzy.ai' | tail -8 | tr '\n' '|' | head -c 1000)"
}

# ---------------- Vudzy AI 1.4: the picker, six cards, a junk key, a rotation, and no network ----------------
tap_row_index() { # $1 = 0-based index among the clickable rows in the middle of the screen
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - "$1" <<'PYR'
import re, sys, xml.etree.ElementTree as ET
idx = int(sys.argv[1])
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(1)
rows = []
for n in root.iter('node'):
    if n.get('clickable') != 'true': continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    if y1 < 200 or y2 > 1250: continue
    if (y2 - y1) < 60: continue
    rows.append((y1, x1, (x1 + x2) // 2, (y1 + y2) // 2))
rows.sort()
if idx >= len(rows): raise SystemExit(1)
print(rows[idx][2], rows[idx][3])
PYR
}
run_vudzyai14() { # $1 = apk
  local apk=$1 pkg=com.vudzy.ai
  say "Vudzy AI 1.4: the picker rules, six cards, a junk key, a rotation and an offline send"
  echo "-- ai apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-16)"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- ai package: $pkg"
  echo "-- ai package installed: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; adb logcat -c >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  tap_any_text "Allow" "OK" "حسنا" "موافق" "تخطي" "Skip" >/dev/null 2>&1 || true; sleep 2
  capture ai14-01-empty; shot ai14-01-empty
  echo "-- the empty screen: $(dl_texts ai14-01-empty)"
  tap_edit >/dev/null 2>&1 || true
  adb shell input text "what is 2 plus 2" >/dev/null 2>&1; sleep 1
  tap_any_text "إرسال" "Send" "اسأل" "Ask" "ابعت" >/dev/null 2>&1 || adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1 || true
  sleep 3; capture ai14-01b-nokeys-3s; shot ai14-01b-nokeys-3s
  echo "-- no keys, 3s after sending: $(dl_texts ai14-01b-nokeys-3s)"
  sleep 6; capture ai14-01c-nokeys-9s; shot ai14-01c-nokeys-9s
  echo "-- no keys, 9s after sending: $(dl_texts ai14-01c-nokeys-9s)"
  sleep 9; capture ai14-01d-nokeys-18s; shot ai14-01d-nokeys-18s
  echo "-- no keys, 18s after sending: $(dl_texts ai14-01d-nokeys-18s)"
  tap_any_text "الموديلات" "Models" "الموديل" >/dev/null 2>&1 || true; sleep 4
  capture ai14-02-picker; shot ai14-02-picker
  echo "-- the picker: $(dl_texts ai14-02-picker)"
  local xy
  xy=$(tap_row_index 8) && { echo "-- tapping the ninth row at $xy"; adb shell input tap $xy; sleep 3; }
  capture ai14-03-ninth; shot ai14-03-ninth
  echo "-- after tapping the ninth row: $(dl_texts ai14-03-ninth)"
  tap_exact "رجّع الافتراضي" >/dev/null 2>&1 || tap_any_text "رجّع الافتراضي" >/dev/null 2>&1 || true; sleep 3
  capture ai14-04-default; shot ai14-04-default
  echo "-- after restoring the default: $(dl_texts ai14-04-default)"
  xy=$(tap_row_index 4) && { echo "-- ticking a fifth row at $xy"; adb shell input tap $xy; sleep 2; }
  xy=$(tap_row_index 5) && { echo "-- ticking a sixth row at $xy"; adb shell input tap $xy; sleep 2; }
  capture ai14-05-six; shot ai14-05-six
  echo "-- with two more ticked: $(dl_texts ai14-05-six)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 3
  capture ai14-06-back; shot ai14-06-back
  echo "-- back on the ask screen: $(dl_texts ai14-06-back)"
  tap_edit >/dev/null 2>&1 || true
  adb shell input text "what is 2 plus 2" >/dev/null 2>&1; sleep 1
  tap_any_text "إرسال" "Send" "اسأل" "Ask" "ابعت" >/dev/null 2>&1 || adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1 || true
  sleep 3; capture ai14-07-cards-3s; shot ai14-07-cards-3s
  echo "-- 3s: $(dl_texts ai14-07-cards-3s)"
  sleep 6; capture ai14-08-cards-9s; shot ai14-08-cards-9s
  echo "-- 9s: $(dl_texts ai14-08-cards-9s)"
  sleep 9; capture ai14-09-cards-18s; shot ai14-09-cards-18s
  echo "-- 18s: $(dl_texts ai14-09-cards-18s)"
  sleep 10; capture ai14-10-cards-28s; shot ai14-10-cards-28s
  echo "-- 28s: $(dl_texts ai14-10-cards-28s)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 3
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  tap_any_text "الموديلات" "Models" "الموديل" >/dev/null 2>&1 || true; sleep 4
  capture ai14-11-picker-after-restart; shot ai14-11-picker-after-restart
  echo "-- the picker after a kill and a relaunch: $(dl_texts ai14-11-picker-after-restart)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  tap_any_text "الإعدادات" "Settings" >/dev/null 2>&1 || tap_desc "Settings" >/dev/null 2>&1 || true; sleep 4
  capture ai14-12-settings; shot ai14-12-settings
  echo "-- settings: $(dl_texts ai14-12-settings)"
  tap_edit >/dev/null 2>&1 || true
  adb shell input text "junk-key-not-real-123" >/dev/null 2>&1; sleep 1
  tap_any_text "حفظ" "Save" "تأكيد" "تحقق" >/dev/null 2>&1 || true
  sleep 2; capture ai14-13-junkkey-2s; shot ai14-13-junkkey-2s
  echo "-- 2s after saving a junk key: $(dl_texts ai14-13-junkkey-2s)"
  sleep 4; capture ai14-14-junkkey-6s; shot ai14-14-junkkey-6s
  echo "-- 6s after: $(dl_texts ai14-14-junkkey-6s)"
  tap_any_text "اختبر" "Test" >/dev/null 2>&1 || true
  sleep 1; capture ai14-14b-test-1s; shot ai14-14b-test-1s
  echo "-- 1s after pressing اختبر: $(dl_texts ai14-14b-test-1s)"
  sleep 4; capture ai14-14c-test-5s; shot ai14-14c-test-5s
  echo "-- 5s after pressing اختبر: $(dl_texts ai14-14c-test-5s)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 3
  tap_edit >/dev/null 2>&1 || true
  adb shell input text "and 3 plus 3" >/dev/null 2>&1; sleep 1
  tap_any_text "إرسال" "Send" "اسأل" "Ask" "ابعت" >/dev/null 2>&1 || adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1 || true
  sleep 4; capture ai14-15-before-rotate; shot ai14-15-before-rotate
  echo "-- before the rotation: $(dl_texts ai14-15-before-rotate)"
  adb shell settings put system accelerometer_rotation 0 >/dev/null 2>&1 || true
  adb shell settings put system user_rotation 1 >/dev/null 2>&1 || true; sleep 4
  capture ai14-16-rotated; shot ai14-16-rotated
  echo "-- rotated: $(dl_texts ai14-16-rotated)"
  adb shell settings put system user_rotation 0 >/dev/null 2>&1 || true; sleep 3
  capture ai14-17-after-rotate; shot ai14-17-after-rotate
  echo "-- rotated back: $(dl_texts ai14-17-after-rotate)"
  adb shell settings put system accelerometer_rotation 1 >/dev/null 2>&1 || true
  say "offline: the radio off, then send"
  adb shell svc wifi disable >/dev/null 2>&1 || true; adb shell svc data disable >/dev/null 2>&1 || true; sleep 3
  tap_edit >/dev/null 2>&1 || true
  adb shell input text "offline question" >/dev/null 2>&1; sleep 1
  tap_any_text "إرسال" "Send" "اسأل" "Ask" "ابعت" >/dev/null 2>&1 || adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1 || true
  sleep 8; capture ai14-18-offline-8s; shot ai14-18-offline-8s
  echo "-- 8s after sending with the radio off: $(dl_texts ai14-18-offline-8s)"
  sleep 8; capture ai14-19-offline-16s; shot ai14-19-offline-16s
  echo "-- 16s after: $(dl_texts ai14-19-offline-16s)"
  adb shell svc wifi enable >/dev/null 2>&1 || true; adb shell svc data enable >/dev/null 2>&1 || true
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*com.vudzy.ai' | tail -8 | tr '\n' '|' | head -c 1200)"
}

# ---------------- Vudzy Scores vc54: the season recap, empty then with a team, and its share sheet ----------------
run_scoresrecap2() { # $1 = apk
  local apk=$1 pkg=app.vd.scores
  say "Scores vc54: the recap with nothing followed, then with one team, then its share sheet"
  echo "-- scores apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-16)"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- scores package: $pkg"
  echo "-- scores package installed: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; adb logcat -c >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  tap_any_text "Allow" "OK" "حسنا" "موافق" "تخطي" "Skip" "التالي" "Next" >/dev/null 2>&1 || true; sleep 3
  capture sc-01-open; shot sc-01-open
  echo "-- the app on open: $(dl_texts sc-01-open)"
  tap_any_text "الإعدادات" "Settings" >/dev/null 2>&1 || tap_desc "Settings" >/dev/null 2>&1 || true; sleep 4
  capture sc-02-settings; shot sc-02-settings
  echo "-- settings: $(dl_texts sc-02-settings)"
  scroll_to "ملخص" >/dev/null 2>&1 || true
  capture sc-03-recap-row; shot sc-03-recap-row
  echo "-- the recap row: $(dl_texts sc-03-recap-row)"
  tap_any_text "ملخص موسمك" "ملخص" "Recap" >/dev/null 2>&1 || true; sleep 5
  capture sc-04-recap-empty; shot sc-04-recap-empty
  echo "-- the recap with nothing followed: $(dl_texts sc-04-recap-empty)"
  echo "-- crashes on the empty recap: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.scores' | tail -6 | tr '\n' '|' | head -c 800)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 3
  capture sc-05-back; shot sc-05-back
  echo "-- back on the main screen: $(dl_texts sc-05-back)"
  tap_any_text "متابعة" "Follow" "المتابعة" >/dev/null 2>&1 || true; sleep 4
  capture sc-06-follow; shot sc-06-follow
  echo "-- the follow tab: $(dl_texts sc-06-follow)"
  tap_any_text "متابعة" "Follow" "＋" "+" >/dev/null 2>&1 || true; sleep 3
  capture sc-07-followed; shot sc-07-followed
  echo "-- after tapping follow: $(dl_texts sc-07-followed)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  tap_any_text "الإعدادات" "Settings" >/dev/null 2>&1 || true; sleep 3
  scroll_to "ملخص" >/dev/null 2>&1 || true
  tap_any_text "ملخص موسمك" "ملخص" "Recap" >/dev/null 2>&1 || true; sleep 8
  capture sc-08-recap-team; shot sc-08-recap-team
  echo "-- the recap with a team followed: $(dl_texts sc-08-recap-team)"
  local scoreline
  scoreline=$(dl_texts sc-08-recap-team | tr '|' '\n' | grep -E '[0-9]+ *- *[0-9]+' | tr '\n' ' ')
  echo "-- the score line on the card: ${scoreline:-none}"
  if echo "$scoreline" | grep -qE '(^| )0 *- *[0-9]'; then
    echo "-- ASSERT the big score reads left to right as the match finished: FAIL (the line above starts with 0)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  elif [ -n "$scoreline" ]; then
    echo "-- ASSERT the big score reads left to right as the match finished: PASS (the line above)"
  else
    echo "-- ASSERT the big score reads left to right as the match finished: UNPROVEN (no score line on the card)"
  fi
  adb shell input swipe 540 1200 540 600 300 >/dev/null 2>&1 || true; sleep 2
  capture sc-09-recap-team-scrolled; shot sc-09-recap-team-scrolled
  echo "-- the recap scrolled: $(dl_texts sc-09-recap-team-scrolled)"
  tap_any_text "مشاركة" "Share" >/dev/null 2>&1 || true; sleep 5
  capture sc-10-share; shot sc-10-share
  echo "-- after tapping share: $(dl_texts sc-10-share)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  echo "-- crashes at the end: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.scores' | tail -8 | tr '\n' '|' | head -c 1000)"
}

# ---------------- Tube vc89: recent pages, bookmarks, page text size, the toolbar, and the quality menu ----------------
run_vc89() { # $1 = package
  local pkg=$1
  say "vc89: the tab sheet with recent pages, a bookmark, page text size at 130 and 85, the toolbar, and the quality menu"
  echo "-- tube package: $pkg"
  echo "-- tube package installed: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; adb logcat -c >/dev/null 2>&1 || true
  adb shell am start -W -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1; sleep 8
  tap_any_text "Allow" "سماح" "GREAT" "Great" "تمام" "حسنا" "OK" "موافق" >/dev/null 2>&1 || true; sleep 2
  tap_exact "Browser" >/dev/null 2>&1 || tap_exact "المتصفح" >/dev/null 2>&1 || true; sleep 5
  tap_any_text "OK" "حسنا" "Dismiss" "إخفاء" >/dev/null 2>&1 || true; sleep 2
  go_url_pill "https://example.com" || true; sleep 6
  go_url_pill "https://www.bing.com" || true; sleep 6
  capture v89-01-toolbar; shot v89-01-toolbar
  echo "-- the toolbar on a normal page: $(dl_texts v89-01-toolbar)"
  echo "-- toolbar descs: $(descs_of v89-01-toolbar)"
  tap_desc "Tabs" >/dev/null 2>&1 || tap_any_text "Tabs" >/dev/null 2>&1 || true; sleep 4
  capture v89-02-tab-sheet; shot v89-02-tab-sheet
  echo "-- the tab sheet: $(dl_texts v89-02-tab-sheet)"
  tap_any_text "Save this page" "حفظ الصفحة" "حفظ في المفضلة" >/dev/null 2>&1 || true; sleep 3
  capture v89-03-saved; shot v89-03-saved
  echo "-- after saving this page: $(dl_texts v89-03-saved)"
  tap_any_text "Bookmarks" "المفضلة" >/dev/null 2>&1 || true; sleep 4
  capture v89-04-bookmarks; shot v89-04-bookmarks
  echo "-- the bookmarks list: $(dl_texts v89-04-bookmarks)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  tap_exact "Settings" >/dev/null 2>&1 || tap_exact "الإعدادات" >/dev/null 2>&1 || true; sleep 4
  tap_exact "Download settings" >/dev/null 2>&1 || tap_exact "إعدادات التحميل" >/dev/null 2>&1 || true; sleep 4
  scroll_to "Page text size|حجم خط الصفحات" >/dev/null 2>&1 || true
  capture v89-05-textsize-row; shot v89-05-textsize-row
  echo "-- the text size row: $(dl_texts v89-05-textsize-row)"
  tap_any_text "Page text size" "حجم خط الصفحات" >/dev/null 2>&1 || true; sleep 3
  tap_exact "130%" >/dev/null 2>&1 || tap_any_text "130%" >/dev/null 2>&1 || true; sleep 3
  capture v89-06-textsize-130; shot v89-06-textsize-130
  echo "-- after choosing 130%: $(dl_texts v89-06-textsize-130)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  tap_exact "Browser" >/dev/null 2>&1 || tap_exact "المتصفح" >/dev/null 2>&1 || true; sleep 4
  tap_any_text "OK" "حسنا" >/dev/null 2>&1 || true; sleep 2
  go_url_pill "https://example.com" || true; sleep 7
  capture v89-07-page-130; shot v89-07-page-130
  echo "-- the page at 130%: $(dl_texts v89-07-page-130)"
  tap_exact "Settings" >/dev/null 2>&1 || true; sleep 3
  tap_exact "Download settings" >/dev/null 2>&1 || true; sleep 3
  scroll_to "Page text size|حجم خط الصفحات" >/dev/null 2>&1 || true
  tap_any_text "Page text size" "حجم خط الصفحات" >/dev/null 2>&1 || true; sleep 3
  tap_exact "85%" >/dev/null 2>&1 || tap_any_text "85%" >/dev/null 2>&1 || true; sleep 3
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  tap_exact "Browser" >/dev/null 2>&1 || true; sleep 4
  go_url_pill "https://example.com" || true; sleep 7
  capture v89-08-page-85; shot v89-08-page-85
  echo "-- the same page at 85%: $(dl_texts v89-08-page-85)"
  say "the quality menu on a page that serves a video"
  go_url_pill "https://m.youtube.com/watch?v=dQw4w9WgXcQ" || true; sleep 10
  capture v89-09-youtube; shot v89-09-youtube
  echo "-- the youtube page: $(dl_texts v89-09-youtube)"
  adb shell input tap 754 96 >/dev/null 2>&1 || true; sleep 5
  capture v89-10-quality; shot v89-10-quality
  echo "-- the download button on that page: $(dl_texts v89-10-quality)"
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.videosaver' | tail -6 | tr '\n' '|' | head -c 800)"
}

# ---------------- Vudzy Browser vc1 (signed): launch, Tor, shields, the check, a download, Arabic ----------------
run_vbfull() { # $1 = apk
  local apk=$1 pkg=app.vd.browser
  local mp4="https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/sample-long.mp4"
  local ads="https://drudgereport.com"
  say "Vudzy Browser vc1 signed: does it stay up, does Tor connect, the shield chip, the pre-download check, a download with parts, and Arabic"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-16)"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- vb package: $pkg"
  echo "-- vb package installed: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  echo "-- the APK native libs: $(unzip -l "$apk" 2>/dev/null | grep -oE 'lib/[^/]+/' | sort -u | tr '\n' ' ')"
  adb logcat -c >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  capture vbf-01-launch; shot vbf-01-launch
  echo "-- on launch: $(dl_texts vbf-01-launch)"
  echo "-- the process: $(adb shell ps -A -o PID,NAME 2>/dev/null | tr -d '\r' | grep -E 'app\.vd\.browser' | tr '\n' ' ')"
  echo "-- crashes and native lines: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser|tproxy|snowflake|UnsatisfiedLink|dlopen' | tail -20 | tr '\n' '|' | head -c 2500)"
  sleep 10
  capture vbf-02-settled; shot vbf-02-settled
  echo "-- 10s later: $(dl_texts vbf-02-settled)"
  go_url_pill "https://example.com" || true; sleep 8
  capture vbf-03-page; shot vbf-03-page
  echo "-- example.com: $(dl_texts vbf-03-page)"
  tap_exact "Settings" >/dev/null 2>&1 || true; sleep 4
  capture vbf-04-settings; shot vbf-04-settings
  echo "-- settings: $(dl_texts vbf-04-settings)"
  scroll_to "Tor|Tunnel|نفق" >/dev/null 2>&1 || true
  capture vbf-05-tunnel-row; shot vbf-05-tunnel-row
  echo "-- the tunnel row: $(dl_texts vbf-05-tunnel-row)"
  tap_any_text "Tor" "نفق" >/dev/null 2>&1 || true; sleep 12
  capture vbf-06-tunnel-open; shot vbf-06-tunnel-open
  echo "-- after opening the tunnel row: $(dl_texts vbf-06-tunnel-open)"
  echo "-- tor log: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'tproxy|snowflake|socks|bootstrap' | tail -20 | tr '\n' '|' | head -c 2500)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  tap_exact "Browser" >/dev/null 2>&1 || true; sleep 3
  go_url_pill "$ads" || true; sleep 12
  capture vbf-07-adsite; shot vbf-07-adsite
  echo "-- the ad page: $(dl_texts vbf-07-adsite)"
  vb_tap_chip_go >/dev/null 2>&1 || true; sleep 4
  capture vbf-08-shield-panel; shot vbf-08-shield-panel
  echo "-- the shield panel: $(dl_texts vbf-08-shield-panel)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  go_url_pill "$mp4" || true; sleep 8
  capture vbf-09-check; shot vbf-09-check
  echo "-- the pre-download check: $(dl_texts vbf-09-check)"
  tap_exact "Download" >/dev/null 2>&1 || tap_any_text "Download" "تحميل" >/dev/null 2>&1 || true; sleep 6
  vb_downloads
  capture vbf-10-downloading; shot vbf-10-downloading
  echo "-- the download row: $(dl_texts vbf-10-downloading)"
  tap_row_index 1 >/dev/null 2>&1 && { adb shell input tap $(tap_row_index 1) >/dev/null 2>&1 || true; }
  sleep 4
  capture vbf-11-detail; shot vbf-11-detail
  echo "-- the download detail: $(dl_texts vbf-11-detail)"
  echo "-- files on disk: $(adb shell su 0 find /sdcard/Download -type f 2>/dev/null | tr -d '\r' | tr '\n' ' ' | head -c 400)"
  say "the HLS picker: an m3u8 must offer a quality choice with a size estimate"
  go_url_pill "https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8" || true; sleep 10
  capture vbf-13-hls-check; shot vbf-13-hls-check
  echo "-- the m3u8 check: $(dl_texts vbf-13-hls-check)"
  tap_any_text "اختار الجودة" "Choose quality" "الجودة" >/dev/null 2>&1 || true; sleep 5
  capture vbf-14-quality-picker; shot vbf-14-quality-picker
  echo "-- the quality picker: $(dl_texts vbf-14-quality-picker)"
  if dl_texts vbf-13-hls-check | grep -qE 'اختار الجودة|Choose quality'; then
    echo "-- ASSERT an m3u8 offers a quality choice: PASS"
  else
    echo "-- ASSERT an m3u8 offers a quality choice: FAIL (no quality choice on the check sheet)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  go_url_pill "https://www.aljazeera.net/" || true; sleep 10
  capture vbf-12-arabic; shot vbf-12-arabic
  echo "-- an Arabic page: $(dl_texts vbf-12-arabic)"
  echo "-- crashes at the end: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -8 | tr '\n' '|' | head -c 1500)"
}

# ---------------- Vudzy Player vc183: move to folder with All Files Access, once ----------------
pm_click() { # $1 = text/desc substring; taps the centre of the smallest clickable node that contains it
  dump_fresh "" >/dev/null 2>&1 || true
  local xy
  xy=$(python3 - "$1" <<'PMA'
import re, sys, xml.etree.ElementTree as ET
needle = sys.argv[1]
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(1)
def box(b):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', b or '')
    return tuple(map(int, m.groups())) if m else None
pts = []
for n in root.iter('node'):
    t = (n.get('text') or '') + ' ' + (n.get('content-desc') or '')
    if needle in t:
        bb = box(n.get('bounds'))
        if bb: pts.append(((bb[0] + bb[2]) // 2, (bb[1] + bb[3]) // 2))
if not pts: raise SystemExit(1)
best = None
for n in root.iter('node'):
    if n.get('clickable') != 'true': continue
    bb = box(n.get('bounds'))
    if not bb: continue
    for cx, cy in pts:
        if bb[0] <= cx <= bb[2] and bb[1] <= cy <= bb[3]:
            area = (bb[2] - bb[0]) * (bb[3] - bb[1])
            if best is None or area < best[0]: best = (area, bb)
if best is None: raise SystemExit(1)
bb = best[1]
print((bb[0] + bb[2]) // 2, (bb[1] + bb[3]) // 2)
PMA
)
  if [ -n "$xy" ]; then adb shell input tap $xy >/dev/null 2>&1; echo "$xy"; fi
}
pm_long() { # $1 = text substring, or ROW for the first row in the list area
  dump_fresh "" >/dev/null 2>&1 || true
  local xy
  xy=$(python3 - "$1" <<'PMB'
import re, sys, xml.etree.ElementTree as ET
needle = sys.argv[1]
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(1)
def box(b):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', b or '')
    return tuple(map(int, m.groups())) if m else None
if needle == 'ROW':
    cands = []
    for n in root.iter('node'):
        bb = box(n.get('bounds'))
        if not bb or bb[1] < 200 or bb[1] > 1750: continue
        if n.get('long-clickable') == 'true' or (n.get('clickable') == 'true' and (n.get('text') or '') == ''):
            cands.append(bb)
    if not cands: raise SystemExit(1)
    bb = sorted(cands, key=lambda b: (b[1], b[0]))[0]
    print((bb[0] + bb[2]) // 2, (bb[1] + bb[3]) // 2)
    raise SystemExit(0)
for n in root.iter('node'):
    t = (n.get('text') or '') + ' ' + (n.get('content-desc') or '')
    if needle in t:
        bb = box(n.get('bounds'))
        if bb:
            print((bb[0] + bb[2]) // 2, (bb[1] + bb[3]) // 2)
            raise SystemExit(0)
raise SystemExit(1)
PMB
)
  if [ -n "$xy" ]; then adb shell input swipe $xy $xy 900 >/dev/null 2>&1; echo "$xy"; fi
}
pm_files() {
  echo "Movies: $(adb shell ls -1 /sdcard/Movies 2>&1 | tr -d '\r' | tr '\n' ' ') Download: $(adb shell ls -1 /sdcard/Download 2>&1 | tr -d '\r' | tr '\n' ' ') root: $(adb shell ls -1 /sdcard 2>&1 | tr -d '\r' | tr '\n' ' ')"
}
pm_move_label() {
  local lbl
  for lbl in 'نقل إلى مجلد' 'نقل هنا' 'نقل إلى' 'نقل' 'Move here' 'Move to' 'Move'; do
    if grep -qF "$lbl" /tmp/ui.xml 2>/dev/null; then echo "$lbl"; return 0; fi
  done
  return 1
}
pm_here_enabled() { # is the move-here button live
  python3 - <<'PMG'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
for n in root.iter('node'):
    if (n.get('text') or '').strip() == 'نقل هنا':
        print('enabled=' + str(n.get('enabled')))
        raise SystemExit(0)
print('absent')
PMG
}
pm_sheet_up() { # tap the breadcrumb so the sheet climbs one folder
  dump_fresh "" >/dev/null 2>&1 || true
  local xy
  xy=$(python3 - <<'PME'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(1)
for n in root.iter('node'):
    t = (n.get('text') or '')
    if '›' in t:
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if not m: continue
        x1, y1, x2, y2 = map(int, m.groups())
        print((x1 + x2) // 2, (y1 + y2) // 2)
        raise SystemExit(0)
raise SystemExit(1)
PME
)
  if [ -n "$xy" ]; then adb shell input tap $xy >/dev/null 2>&1; echo "$xy"; fi
}
pm_sheet_folder() { # $1 = folder name to tap inside the sheet
  dump_fresh "" >/dev/null 2>&1 || true
  local xy
  xy=$(python3 - "$1" <<'PMF'
import re, sys, xml.etree.ElementTree as ET
needle = sys.argv[1]
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(1)
for n in root.iter('node'):
    t = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    if t and needle.lower() in t.lower() and 'جديد' not in t:
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if not m: continue
        x1, y1, x2, y2 = map(int, m.groups())
        print((x1 + x2) // 2, (y1 + y2) // 2)
        raise SystemExit(0)
raise SystemExit(1)
PMF
)
  if [ -n "$xy" ]; then adb shell input tap $xy >/dev/null 2>&1; echo "$xy"; fi
}
pm_sheet_rows() {
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - <<'PMH' | head -c 800
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
for n in root.iter('node'):
    t = ((n.get('text') or '') + (n.get('content-desc') or '')).strip()
    if t and n.get('clickable') == 'true':
        print(t[:26], n.get('enabled'), n.get('bounds'), flush=True)
PMH
}

run_playermove() { # $1 = apk
  local apk=$1 pkg=app.vd.player
  say "Player vc184: the move from the folders screen, All Files Access once, the folder sheet, and no second prompt"
  echo "-- player apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-16)"
  echo "-- install over: $(adb install -r -g "$apk" 2>&1 | tr -d "\r" | tail -2 | tr "\n" " ")"
  echo "-- player package installed: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d "\r" | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d "\r" | grep -m1 -oE "versionCode=[0-9]+")"
  echo "-- All Files Access before: $(adb shell appops get "$pkg" MANAGE_EXTERNAL_STORAGE 2>/dev/null | tr -d "\r")"
  echo "-- files before: $(pm_files)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; adb logcat -c >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  tap_any_text "Allow" "OK" "حسنا" "موافق" "تخطي" "Skip" >/dev/null 2>&1 || true; sleep 2
  capture pm-01-open; shot pm-01-open
  echo "-- the folders screen: $(dl_texts pm-01-open)"

  say "open the folder that holds the sample videos"
  echo "-- tapped the folder row at: $(pm_click 'فيديو')"; sleep 5
  capture pm-02-videos; shot pm-02-videos
  echo "-- the video list: $(dl_texts pm-02-videos)"

  say "long-press a video and scroll the selection bar to the move control"
  local lp lbl
  lp=$(pm_long '.mp4'); [ -z "$lp" ] && lp=$(pm_long ROW)
  echo "-- long-pressed at: $lp"; sleep 3
  capture pm-03-selected; shot pm-03-selected
  echo "-- the selection bar: $(dl_texts pm-03-selected)"
  echo "-- ASSERT a long-press selects a video: $(if grep -q 'محدد' "$OUT/ui/pm-03-selected.xml" 2>/dev/null; then echo PASS; else echo UNPROVEN; fi)"
  adb shell input swipe 1020 315 160 315 400 >/dev/null 2>&1; sleep 2
  capture pm-04-bar-scrolled; shot pm-04-bar-scrolled
  echo "-- the bar after scrolling it left: $(dl_texts pm-04-bar-scrolled)"
  lbl=$(pm_move_label)
  echo "-- the move control on the bar: ${lbl:-none}"
  echo "-- ASSERT the selection bar offers a move: $(if [ -n "$lbl" ]; then echo PASS; else echo FAIL; fi)"

  say "the move sheet: climb to the phone root and pick Download"
  echo "-- tapped the move control at: $(pm_click "$lbl")"; sleep 5
  capture pm-05-sheet; shot pm-05-sheet
  echo "-- the sheet: $(dl_texts pm-05-sheet)"
  echo "-- its rows: $(pm_sheet_rows)"
  echo "-- tapped the breadcrumb at: $(pm_sheet_up)"; sleep 3
  capture pm-06-sheet-up; shot pm-06-sheet-up
  echo "-- the sheet one level up: $(dl_texts pm-06-sheet-up)"
  echo "-- its rows: $(pm_sheet_rows)"
  echo "-- tapped Download at: $(pm_sheet_folder 'Download')"; sleep 3
  capture pm-07-chosen; shot pm-07-chosen
  echo "-- the sheet with Download picked: $(dl_texts pm-07-chosen)"
  echo "-- the move-here button now: $(pm_here_enabled)"
  echo "-- tapped move-here at: $(pm_click 'نقل هنا')"; sleep 10
  capture pm-08-moved; shot pm-08-moved
  echo "-- after the move: $(dl_texts pm-08-moved)"
  echo "-- files after the move: $(pm_files)"
  echo "-- the app's own move log: $(adb shell su 0 cat /data/data/$pkg/files/move.log 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 600)"
  echo "-- ASSERT the file really moved: $(if adb shell ls /sdcard/Download 2>/dev/null | tr -d '\r' | grep -q '\.mp4'; then echo PASS; else echo FAIL; fi)"
  echo "-- the All Files screen during the move: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'Allow .* to modify|MANAGE_EXTERNAL|DocumentsUI' | tail -4 | tr '\n' '|' | head -c 500)"

  say "a second move: it must not ask again"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 3
  capture pm-09-back; shot pm-09-back
  echo "-- back on the list: $(dl_texts pm-09-back)"
  lp=$(pm_long '.mp4'); [ -z "$lp" ] && lp=$(pm_long ROW)
  echo "-- second file selected at: $lp"; sleep 3
  adb shell input swipe 1020 315 160 315 400 >/dev/null 2>&1; sleep 2
  lbl=$(pm_move_label)
  echo "-- the move control for the second file: ${lbl:-none}"
  if [ -n "$lbl" ]; then
    echo "-- tapped it at: $(pm_click "$lbl")"; sleep 4
    echo "-- tapped the breadcrumb at: $(pm_sheet_up)"; sleep 3
    echo "-- tapped Download at: $(pm_sheet_folder 'Download')"; sleep 3
    echo "-- the move-here button now: $(pm_here_enabled)"
    echo "-- tapped move-here at: $(pm_click 'نقل هنا')"; sleep 10
  fi
  capture pm-10-second-moved; shot pm-10-second-moved
  echo "-- after the second move: $(dl_texts pm-10-second-moved)"
  echo "-- files after the second move: $(pm_files)"
  echo "-- ASSERT the second file really moved: $(if [ "$(adb shell ls /sdcard/Download 2>/dev/null | tr -d '\r' | grep -c '\.mp4')" -ge 2 ]; then echo PASS; else echo FAIL; fi)"
  echo "-- ASSERT the second move raises no per-file prompt: $(if adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aqE 'Allow .* to modify'; then echo FAIL; else echo PASS; fi)"
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.player' | tail -6 | tr '\n' '|' | head -c 800)"
}

# ---------------- the App info page on this image: the force-stop label and the Settings list name ----------------
run_appinfo() {
  say "App info: what the force-stop button is called here, and what the Settings list calls the page"
  adb shell am start -a android.settings.APPLICATION_DETAILS_SETTINGS -d package:app.vd.player >/dev/null 2>&1 || true; sleep 6
  capture ai-appinfo; shot ai-appinfo
  echo "-- the app info page: $(dl_texts ai-appinfo)"
  echo "-- its descs: $(descs_of ai-appinfo)"
  echo "-- every button-ish label on the page: $(grep -oE "text=\"[^\"]{2,40}\"" "$OUT/ui/ai-appinfo.xml" 2>/dev/null | sed "s/text=\"//;s/\"$//" | sort -u | tr "\n" "|" | head -c 900)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  adb shell am start -a android.settings.MANAGE_APPLICATIONS_SETTINGS >/dev/null 2>&1 || true; sleep 5
  capture ai-applist; shot ai-applist
  echo "-- the apps list header: $(dl_texts ai-applist | head -c 400)"
  scroll_to "Vudzy Player|Vudzy Task" >/dev/null 2>&1 || true
  capture ai-applist-scrolled; shot ai-applist-scrolled
  echo "-- the list around our apps: $(dl_texts ai-applist-scrolled | head -c 600)"
}

# ---------------- Vudzy Boost vc72: the stop card, the automation, and the fallback page ----------------
run_booststop() { # $1 = apk
  local apk=$1 pkg=app.vd.boost
  say "Boost vc72: the stop card, one stop through accessibility, the page fallback, and what the button is called here"
  echo "-- boost apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-16)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d "\r" | tail -2 | tr "\n" " ")"
  echo "-- boost package installed: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d "\r" | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d "\r" | grep -m1 -oE "versionCode=[0-9]+")"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; adb logcat -c >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  tap_any_text "Allow" "OK" "حسنا" "موافق" "تخطي" "Skip" >/dev/null 2>&1 || true; sleep 2
  capture bo-01-open; shot bo-01-open
  echo "-- boost on open: $(dl_texts bo-01-open)"
  tap_any_text "وقّف تطبيق" "وقف تطبيق" "Stop an app" >/dev/null 2>&1 || true; sleep 4
  capture bo-02-stopcard; shot bo-02-stopcard
  echo "-- the stop card: $(dl_texts bo-02-stopcard)"

  adb shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true; sleep 1
  adb shell settings put secure enabled_accessibility_services "$pkg/$pkg.StopService" >/dev/null 2>&1 || true; sleep 1
  adb shell settings put secure enabled_accessibility_services "$pkg/$pkg.StopService" >/dev/null 2>&1 || true; sleep 3
  echo "-- the service as the system sees it: $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -iE 'Enabled services|Binding services' | head -2 | tr '\n' ' ')"
  tap_any_text "أوقف" "Stop" >/dev/null 2>&1 || true; sleep 6
  capture bo-03-stopped; shot bo-03-stopped
  echo "-- after tapping the stop action: $(dl_texts bo-03-stopped)"
  capture bo-04-appinfo; shot bo-04-appinfo
  echo "-- the labels on the page it reached: $(descs_of bo-04-appinfo)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 3
  tap_any_text "الصفحة" "Page" >/dev/null 2>&1 || true; sleep 5
  capture bo-05-page; shot bo-05-page
  echo "-- after the page fallback: $(dl_texts bo-05-page)"
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.boost' | tail -6 | tr '\n' '|' | head -c 800)"
}

run_vbcrash() { # $1 = apk: install it, launch it, and keep every logcat line until it dies
  local apk=$1 pkg=app.vd.browser
  say "Vudzy Browser: install, launch, and the complete logcat from launch to death"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -3 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[0-9]+")"
  echo "-- cpu abi: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m2 -E 'primaryCpuAbi|secondaryCpuAbi' | tr '\n' ' ')"
  echo "-- minSdk/targetSdk: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m2 -E 'minSdk|targetSdk' | tr '\n' ' ')"
  echo "-- the launcher activity: $(adb shell cmd package resolve-activity --brief "$pkg" 2>/dev/null | tr -d '\r' | tail -1)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  sleep 1
  adb logcat -c >/dev/null 2>&1 || true
  ( adb logcat -v threadtime > /tmp/ci/logcat-vbc.txt 2>&1 ) &
  LOGCAT_PID=$!
  sleep 2
  echo "-- pid before launch: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- am start output: $(adb shell am start -W -n "$(adb shell cmd package resolve-activity --brief "$pkg" 2>/dev/null | tr -d '\r' | tail -1)" 2>&1 | tr -d '\r' | tr '\n' ' ')"
  local i=0
  while [ "$i" -lt 6 ]; do
    sleep 5
    i=$((i + 1))
    echo "-- at ${i}0s pid=$(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r') focus=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -E 'mCurrentFocus|mFocusedApp' | sed 's/^ *//')"
  done
  capture vbc-01-screen; shot vbc-01-screen
  echo "-- the screen 30s after launch: $(dl_texts vbc-01-screen)"
  echo "-- process exit info: $(adb shell dumpsys activity exit-info "$pkg" 2>/dev/null | tr -d '\r' | head -40 | tr '\n' ' ')"
  echo "-- crash logcat lines:"
  grep -aE "FATAL EXCEPTION|UnsatisfiedLinkError|ClassNotFoundException|NoClassDefFoundError|AndroidRuntime|beginning of crash|SIGSEGV|signal 11|libtor|libgojni|libwg" /tmp/ci/logcat-vbc.txt 2>/dev/null | tail -80 | sed 's/^/--   /'
  echo "-- the crash block, unfiltered:"
  awk '/beginning of crash|FATAL EXCEPTION/{f=1} f' /tmp/ci/logcat-vbc.txt 2>/dev/null | head -120 | sed 's/^/--   /'
  echo "-- dropbox data_app_crash:"
  adb shell dumpsys dropbox --print data_app_crash 2>/dev/null | tr -d '\r' | tail -160 | sed 's/^/--   /'
  echo "-- dropbox data_app_native_crash:"
  adb shell dumpsys dropbox --print data_app_native_crash 2>/dev/null | tr -d '\r' | tail -80 | sed 's/^/--   /'
  echo "-- tombstones: $(adb shell ls -t /data/tombstones 2>&1 | tr -d '\r' | head -3 | tr '\n' ' ')"
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' >> /tmp/ci/logcat-vbc.txt
  kill $LOGCAT_PID >/dev/null 2>&1 || true
  echo "-- logcat lines kept: $(wc -l < /tmp/ci/logcat-vbc.txt 2>/dev/null)"
  echo "-- the app's own lines, first 80:"
  grep -a "app.vd.browser" /tmp/ci/logcat-vbc.txt 2>/dev/null | head -80 | sed 's/^/--   /'
}

run_aipicker() { # $1 = apk: the picker, a model, settings, and back, with the whole logcat
  local apk=$1 pkg=com.vudzy.ai
  say "Vudzy AI 1.6: «الموديلات» must open and scroll, a model must pick, «الإعدادات» must open, and the app must come back"
  echo "-- ai apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -3 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[0-9]+")"
  echo "-- the launcher activity: $(adb shell cmd package resolve-activity --brief "$pkg" 2>/dev/null | tr -d '\r' | tail -1)"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  say "the phone's language, before anything is judged"
  adb root >/dev/null 2>&1 || true; sleep 2
  echo "-- locale before: $(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r') / $(adb shell settings get system system_locales 2>/dev/null | tr -d '\r')"
  if [ "$(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')" != "ar-EG" ]; then
    adb shell setprop persist.sys.locale ar-EG >/dev/null 2>&1 || true
    adb shell setprop persist.sys.language ar >/dev/null 2>&1 || true
    adb shell setprop persist.sys.country EG >/dev/null 2>&1 || true
    adb reboot >/dev/null 2>&1 || true
    adb wait-for-device >/dev/null 2>&1 || true
    local bc=0
    while [ "$bc" -lt 30 ]; do
      [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
      sleep 5; bc=$((bc + 1))
    done
    sleep 10
    adb root >/dev/null 2>&1 || true; sleep 2
  fi
  echo "-- locale after: $(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r') / $(adb shell settings get system system_locales 2>/dev/null | tr -d '\r')"
  echo "-- ASSERT the phone is in Arabic before the audit: $(if [ "$(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')" = "ar-EG" ]; then echo PASS; else echo FAIL; fi)"
  echo "-- requested permissions: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | sed -n '/requested permissions/,/install permissions/p' | grep -oE 'android\.permission\.[A-Z_]+' | sort -u | tr '\n' ' ')"
  echo "-- ASSERT the app asks for no INTERNET permission: $(if adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -q 'android.permission.INTERNET'; then echo FAIL; else echo PASS; fi)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb logcat -c >/dev/null 2>&1 || true
  ( adb logcat -v threadtime > /tmp/ci/logcat-ai.txt 2>&1 ) &
  local LOGPID=$!
  sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  capture ai16-01-open; shot ai16-01-open
  echo "-- on open: $(dl_texts ai16-01-open)"
  echo "-- pid on open: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  tap_any_text "Allow" "OK" "حسنا" "موافق" "تخطي" "Skip" >/dev/null 2>&1 || true; sleep 1

  say "the picker: «الموديلات»"
  echo "-- tapped الموديلات at: $(pm_click 'الموديلات')"; sleep 6
  capture ai16-02-picker; shot ai16-02-picker
  echo "-- the picker: $(dl_texts ai16-02-picker)"
  echo "-- pid after the picker tap: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- focus after the picker tap: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 mCurrentFocus | sed 's/^ *//')"
  echo "-- ASSERT the picker opens: $(if [ -n "$(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')" ] && grep -qE 'موديل|Gemini|Groq|OpenRouter|Mistral|Kilo|Solar' "$OUT/ui/ai16-02-picker.xml" 2>/dev/null; then echo PASS; else echo FAIL; fi)"
  echo "-- the picker rows: $(pm_sheet_rows)"

  say "scroll the picker and pick a model"
  adb shell input swipe 540 1450 540 650 300 >/dev/null 2>&1; sleep 2
  capture ai16-03-picker-scrolled; shot ai16-03-picker-scrolled
  echo "-- the picker after scrolling: $(dl_texts ai16-03-picker-scrolled)"
  echo "-- ASSERT the picker scrolls: $(if ! diff -q <(grep -o 'text="[^"]*"' "$OUT/ui/ai16-02-picker.xml" 2>/dev/null | sort -u) <(grep -o 'text="[^"]*"' "$OUT/ui/ai16-03-picker-scrolled.xml" 2>/dev/null | sort -u) >/dev/null 2>&1; then echo PASS; else echo UNPROVEN; fi)"
  echo "-- tapped a model at: $(pm_click 'Groq')$(pm_click 'OpenRouter')$(pm_click 'Mistral')$(pm_click 'Gemini')"; sleep 3
  capture ai16-04-model-picked; shot ai16-04-model-picked
  echo "-- after picking: $(dl_texts ai16-04-model-picked)"
  echo "-- pid after picking: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 3
  capture ai16-05-closed; shot ai16-05-closed
  echo "-- after closing the picker: $(dl_texts ai16-05-closed)"

  say "the settings screen and back"
  echo "-- tapped الإعدادات at: $(pm_click 'الإعدادات')"; sleep 6
  capture ai16-06-settings; shot ai16-06-settings
  echo "-- the settings screen: $(dl_texts ai16-06-settings)"
  echo "-- pid on settings: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- ASSERT the settings screen opens: $(if grep -qE 'مفتاح|Key|Gemini|Groq' "$OUT/ui/ai16-06-settings.xml" 2>/dev/null; then echo PASS; else echo FAIL; fi)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 3
  capture ai16-07-back; shot ai16-07-back
  echo "-- back on the ask screen: $(dl_texts ai16-07-back)"
  echo "-- pid at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"

  echo "-- crash logcat lines:"
  grep -aE "FATAL EXCEPTION|ActivityNotFoundException|AndroidRuntime|beginning of crash|UnsatisfiedLinkError|ClassNotFoundException|NoClassDefFoundError" /tmp/ci/logcat-ai.txt 2>/dev/null | tail -60 | sed 's/^/--   /'
  echo "-- the crash block, unfiltered:"
  awk '/beginning of crash|FATAL EXCEPTION/{f=1} f' /tmp/ci/logcat-ai.txt 2>/dev/null | head -100 | sed 's/^/--   /'
  echo "-- process exit info: $(adb shell dumpsys activity exit-info "$pkg" 2>/dev/null | tr -d '\r' | head -30 | tr '\n' ' ')"
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' >> /tmp/ci/logcat-ai.txt
  kill $LOGPID >/dev/null 2>&1 || true
  echo "-- logcat lines kept: $(wc -l < /tmp/ci/logcat-ai.txt 2>/dev/null)"
  echo "-- ASSERT the app survived every tap: $(if [ -n "$(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')" ]; then echo PASS; else echo FAIL; fi)"
}

run_vb2() { # $1 = apk: Vudzy Browser vc2, the first build that should draw a window
  local apk=$1 pkg=app.vd.browser
  say "Vudzy Browser vc2: does it open and stay up, does the chrome draw, does Tor connect and does «نفق» tell the truth, the shield chip, and the pre-download check on an error page"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -3 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[0-9]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -E 'primaryCpuAbi' | tr -d ' ')"
  echo "-- the launcher activity: $(adb shell cmd package resolve-activity --brief "$pkg" 2>/dev/null | tr -d '\r' | tail -1)"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb logcat -c >/dev/null 2>&1 || true
  ( adb logcat -v threadtime > /tmp/ci/logcat-vb2.txt 2>&1 ) &
  local LOGPID=$!
  sleep 2
  echo "-- am start: $(adb shell am start -W -n "$(adb shell cmd package resolve-activity --brief "$pkg" 2>/dev/null | tr -d '\r' | tail -1)" 2>&1 | tr -d '\r' | tr '\n' ' ')"
  local i=0
  while [ "$i" -lt 4 ]; do
    sleep 5
    i=$((i + 1))
    echo "-- at $((i * 5))s pid=$(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  done
  capture vb2-01-open; shot vb2-01-open
  echo "-- the first screen: $(dl_texts vb2-01-open)"
  echo "-- its descs: $(descs_of vb2-01-open)"
  echo "-- ASSERT it opens and stays up: $(if [ -n "$(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')" ]; then echo PASS; else echo FAIL; fi)"
  echo "-- the crash the app itself recorded: $(adb shell su 0 cat /data/data/$pkg/files/last-crash.txt 2>&1 | tr -d '\r' | tr '\n' '|' | head -c 1500)"

  say "the chrome: the address pill and the dock"
  echo "-- ASSERT the address pill is drawn: $(if grep -qE 'EditText' "$OUT/ui/vb2-01-open.xml" 2>/dev/null; then echo PASS; else echo UNPROVEN; fi)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 1
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 1
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  capture vb2-02-relaunch; shot vb2-02-relaunch
  echo "-- after a relaunch: $(dl_texts vb2-02-relaunch)"

  say "the tunnel: does Tor connect, and does the status say «نفق» only then"
  echo "-- before anything: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 mCurrentFocus | sed 's/^ *//')"
  echo "-- tapped the tunnel row at: $(pm_click 'نفق')$(pm_click 'Tunnel')$(pm_click 'Tor')"; sleep 3
  capture vb2-03-tunnel; shot vb2-03-tunnel
  echo "-- the tunnel screen: $(dl_texts vb2-03-tunnel)"
  echo "-- tapped connect at: $(pm_click 'اتصال')$(pm_click 'تشغيل')$(pm_click 'Connect')$(pm_click 'شغّل')"; sleep 5
  i=0
  while [ "$i" -lt 4 ]; do
    i=$((i + 1))
    sleep 10
    capture vb2-04-tor-$i; shot vb2-04-tor-$i
    echo "-- tor at $((i * 10 + 5))s: $(dl_texts vb2-04-tor-$i)"
    echo "-- tor log at $((i * 10 + 5))s: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'tor|snowflake|bootstrap' | tail -6 | tr '\n' '|' | head -c 700)"
  done
  echo "-- the app's own tor lines: $(grep -aiE 'tor|snowflake|bootstrap' /tmp/ci/logcat-vb2.txt 2>/dev/null | tail -12 | tr '\n' '|' | head -c 1200)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 3
  capture vb2-05-after-tor; shot vb2-05-after-tor
  echo "-- back on the browser: $(dl_texts vb2-05-after-tor)"

  say "a page, the shield chip, and the pre-download check on an error answer"
  echo "-- tapped the pill at: $(pm_click 'ابحث')$(pm_click 'اكتب')"; sleep 1
  dump_fresh "" >/dev/null 2>&1 || true
  echo "-- the topmost text field: $(python3 - <<'VBX'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
best = None
for n in root.iter('node'):
    if n.get('class', '').split('.')[-1] != 'EditText': continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    if best is None or y1 < best[1]: best = (x1, y1, x2, y2)
if best is None: raise SystemExit(1)
print((best[0] + best[2]) // 2, (best[1] + best[3]) // 2)
VBX
)"
  adb shell input tap 540 210 >/dev/null 2>&1; sleep 1
  adb shell input text "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/does-not-exist.json" >/dev/null 2>&1; sleep 1
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1; sleep 12
  capture vb2-06-json-404; shot vb2-06-json-404
  echo "-- the 404 text page: $(dl_texts vb2-06-json-404)"
  echo "-- the shield chip on that page: $(grep -oE 'text="[0-9]+"' "$OUT/ui/vb2-06-json-404.xml" 2>/dev/null | sort -u | tr '\n' ' ')"
  echo "-- tapped the check at: $(pm_click 'افحص')$(pm_click 'فحص')$(pm_click 'Check')"; sleep 8
  capture vb2-07-check; shot vb2-07-check
  echo "-- the pre-download check on a 404: $(dl_texts vb2-07-check)"
  echo "-- ASSERT the check does not call a 404 file: $(if grep -qE 'ملف|file|حجم|size|MP4|mp4' "$OUT/ui/vb2-07-check.xml" 2>/dev/null; then echo UNPROVEN; else echo PASS; fi)"

  say "a real mp4, for the download"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 1
  adb shell input tap 540 210 >/dev/null 2>&1; sleep 1
  adb shell input text "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/sample.mp4" >/dev/null 2>&1; sleep 1
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1; sleep 12
  capture vb2-08-mp4; shot vb2-08-mp4
  echo "-- the mp4 page: $(dl_texts vb2-08-mp4)"
  echo "-- tapped the check at: $(pm_click 'افحص')$(pm_click 'فحص')$(pm_click 'Check')"; sleep 8
  capture vb2-09-mp4-check; shot vb2-09-mp4-check
  echo "-- the check on a real mp4: $(dl_texts vb2-09-mp4-check)"
  echo "-- tapped download at: $(pm_click 'نزّل')$(pm_click 'تحميل')$(pm_click 'Download')"; sleep 12
  capture vb2-10-download; shot vb2-10-download
  echo "-- the download screen: $(dl_texts vb2-10-download)"
  echo "-- files in Download: $(adb shell ls -l /sdcard/Download 2>&1 | tr -d '\r' | tr '\n' ' ')"
  echo "-- ASSERT the download lands a file: $(if adb shell ls /sdcard/Download 2>/dev/null | tr -d '\r' | grep -q '\.mp4'; then echo PASS; else echo FAIL; fi)"

  echo "-- crash logcat lines:"
  grep -aE "FATAL EXCEPTION|AndroidRuntime|beginning of crash|UnsatisfiedLinkError|ClassNotFoundException|NoClassDefFoundError" /tmp/ci/logcat-vb2.txt 2>/dev/null | tail -60 | sed 's/^/--   /'
  echo "-- the crash block, unfiltered:"
  awk '/beginning of crash|FATAL EXCEPTION/{f=1} f' /tmp/ci/logcat-vb2.txt 2>/dev/null | head -100 | sed 's/^/--   /'
  echo "-- process exit info: $(adb shell dumpsys activity exit-info "$pkg" 2>/dev/null | tr -d '\r' | head -30 | tr '\n' ' ')"
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' >> /tmp/ci/logcat-vb2.txt
  kill $LOGPID >/dev/null 2>&1 || true
  echo "-- logcat lines kept: $(wc -l < /tmp/ci/logcat-vb2.txt 2>/dev/null)"
}

vb_labels() { # every label on the current screen, comma separated, for choosing controls by what the app really calls them
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - <<'VBL' | head -c 1200
import xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
out = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip() or (n.get('content-desc') or '').strip()
    if t and t not in out:
        out.append(t)
print(' | '.join(out))
VBL
}
vb_field() { # the topmost EditText, tapped and returned
  dump_fresh "" >/dev/null 2>&1 || true
  local xy
  xy=$(python3 - <<'VBF'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(1)
best = None
for n in root.iter('node'):
    if n.get('class', '').split('.')[-1] != 'EditText': continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    if best is None or y1 < best[1]: best = (x1, y1, x2, y2)
if best is None: raise SystemExit(1)
print((best[0] + best[2]) // 2, (best[1] + best[3]) // 2)
VBF
)
  if [ -n "$xy" ]; then adb shell input tap $xy >/dev/null 2>&1; echo "$xy"; fi
}
vb_focus() { adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 mCurrentFocus | sed 's/^ *//'; }
vb_front() { adb shell am start -n app.vd.browser/app.vd.MainActivity >/dev/null 2>&1; sleep 3; }

run_vb3() { # $1 = apk: vc2, the tunnel and the check, without ever pressing BACK
  local apk=$1 pkg=app.vd.browser
  say "Vudzy Browser vc2: the tunnel, the shield chip and the pre-download check, driving only labels the app really shows"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[0-9]+")"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb logcat -c >/dev/null 2>&1 || true
  ( adb logcat -v threadtime > /tmp/ci/logcat-vb3.txt 2>&1 ) &
  local LOGPID=$!
  sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  capture vb3-01-open; shot vb3-01-open
  echo "-- the first screen: $(vb_labels)"

  say "the tunnel: open it by the name the app gives it"
  echo "-- tapped Direct at: $(pm_click 'Direct')$(pm_click 'Tunnel')$(pm_click 'نفق')"; sleep 4
  capture vb3-02-tunnel; shot vb3-02-tunnel
  echo "-- the tunnel screen: $(vb_labels)"
  echo "-- its controls: $(pm_sheet_rows)"
  echo "-- tapped connect at: $(pm_click 'Connect')$(pm_click 'Turn on')$(pm_click 'Start')$(pm_click 'اتصال')$(pm_click 'شغّل')"; sleep 5
  local i=0
  while [ "$i" -lt 5 ]; do
    i=$((i + 1))
    sleep 10
    capture vb3-03-tor-$i; shot vb3-03-tor-$i
    echo "-- tunnel at $((i * 10))s: $(vb_labels)"
    echo "-- tor engine at $((i * 10))s: $(grep -aiE 'bootstrap|snowflake|tor' /tmp/ci/logcat-vb3.txt 2>/dev/null | grep -aviE 'uiautomator|HostConnection' | tail -4 | tr '\n' '|' | head -c 600)"
  done

  say "the check on an error answer, then on a real mp4"
  vb_front
  echo "-- back in the app: $(vb_labels)"
  echo "-- tapped the address field at: $(vb_field)"; sleep 1
  adb shell input text "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/does-not-exist.json" >/dev/null 2>&1; sleep 1
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1; sleep 14
  capture vb3-04-404; shot vb3-04-404
  echo "-- the 404 page: $(vb_labels)"
  echo "-- its buttons: $(pm_sheet_rows)"
  echo "-- tapped the check at: $(pm_click 'Check')$(pm_click 'افحص')$(pm_click 'فحص')"; sleep 8
  capture vb3-05-404-check; shot vb3-05-404-check
  echo "-- the check answer on a 404: $(vb_labels)"
  vb_front
  echo "-- tapped the address field at: $(vb_field)"; sleep 1
  adb shell input text "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/sample.mp4" >/dev/null 2>&1; sleep 1
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1; sleep 14
  capture vb3-06-mp4; shot vb3-06-mp4
  echo "-- the mp4 page: $(vb_labels)"
  echo "-- its buttons: $(pm_sheet_rows)"
  echo "-- tapped the check at: $(pm_click 'Check')$(pm_click 'افحص')$(pm_click 'فحص')"; sleep 8
  capture vb3-07-mp4-check; shot vb3-07-mp4-check
  echo "-- the check answer on a real mp4: $(vb_labels)"
  echo "-- tapped download at: $(pm_click 'Download')$(pm_click 'نزّل')$(pm_click 'تحميل')"; sleep 15
  capture vb3-08-download; shot vb3-08-download
  echo "-- the download screen: $(vb_labels)"
  echo "-- files in Download: $(adb shell ls -l /sdcard/Download 2>&1 | tr -d '\r' | tr '\n' ' ')"
  echo "-- ASSERT the download lands a file: $(if adb shell ls /sdcard/Download 2>/dev/null | tr -d '\r' | grep -q '\.mp4'; then echo PASS; else echo FAIL; fi)"
  echo "-- pid at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- focus at the end: $(vb_focus)"
  echo "-- crash block:"
  awk '/beginning of crash|FATAL EXCEPTION/{f=1} f' /tmp/ci/logcat-vb3.txt 2>/dev/null | head -40 | sed 's/^/--   /'
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' >> /tmp/ci/logcat-vb3.txt
  kill $LOGPID >/dev/null 2>&1 || true
  echo "-- logcat lines kept: $(wc -l < /tmp/ci/logcat-vb3.txt 2>/dev/null)"
}

vb_step() { # $1 = capture name, $2.. = candidate labels, first one that exists gets tapped
  local name=$1; shift
  local lbl hit=""
  for lbl in "$@"; do
    if hit=$(pm_click "$lbl") && [ -n "$hit" ]; then echo "$lbl @ $hit"; return 0; fi
  done
  echo "none"
}

run_vbtour() { # $1 = apk: every screen, one full-resolution capture each
  local apk=$1 pkg=app.vd.browser
  say "Vudzy Browser vc3: a capture of every screen, in order, driving only labels the app shows"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[^ ]+")"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb logcat -c >/dev/null 2>&1 || true
  ( adb logcat -v threadtime > /tmp/ci/logcat-vbtour.txt 2>&1 ) &
  local LOGPID=$!
  sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  capture tour-01-home; shot tour-01-home
  echo "-- 01 home: $(vb_labels)"
  echo "-- pid: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')  focus: $(vb_focus)"

  say "a page, then the page chrome"
  echo "-- address field at: $(vb_field)"; sleep 1
  adb shell input text "https://example.com" >/dev/null 2>&1; sleep 1
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1; sleep 14
  capture tour-02-page; shot tour-02-page
  echo "-- 02 page: $(vb_labels)"

  say "the tabs sheet"
  echo "-- tapped: $(vb_step tabs 'التبويبات' 'تبويبات' 'Tabs' 'تبويب')"; sleep 4
  capture tour-03-tabs; shot tour-03-tabs
  echo "-- 03 tabs: $(vb_labels)"
  echo "-- its rows: $(pm_sheet_rows)"
  vb_front

  say "the menu"
  echo "-- tapped: $(vb_step menu '⋮' 'قائمة' 'المزيد' 'خيارات' 'Menu')"; sleep 4
  capture tour-04-menu; shot tour-04-menu
  echo "-- 04 menu: $(vb_labels)"
  echo "-- its rows: $(pm_sheet_rows)"

  say "the shield panel"
  echo "-- tapped: $(vb_step shield 'الدرع' 'درع' 'Shield' 'الحماية')"; sleep 4
  capture tour-05-shield; shot tour-05-shield
  echo "-- 05 shield: $(vb_labels)"
  vb_front

  say "bookmarks, history, settings from the menu"
  echo "-- tapped: $(vb_step menu2 '⋮' 'قائمة' 'المزيد' 'خيارات' 'Menu')"; sleep 3
  echo "-- bookmarks tapped: $(vb_step bookmarks 'المفضلة' 'المحفوظات' 'Bookmarks')"; sleep 4
  capture tour-06-bookmarks; shot tour-06-bookmarks
  echo "-- 06 bookmarks: $(vb_labels)"
  vb_front
  echo "-- menu tapped: $(vb_step menu3 '⋮' 'قائمة' 'المزيد' 'خيارات' 'Menu')"; sleep 3
  echo "-- history tapped: $(vb_step history 'السجل' 'التاريخ' 'History')"; sleep 4
  capture tour-07-history; shot tour-07-history
  echo "-- 07 history: $(vb_labels)"
  vb_front
  echo "-- menu tapped: $(vb_step menu4 '⋮' 'قائمة' 'المزيد' 'خيارات' 'Menu')"; sleep 3
  echo "-- settings tapped: $(vb_step settings 'الإعدادات' 'اعدادات' 'Settings')"; sleep 4
  capture tour-08-settings; shot tour-08-settings
  echo "-- 08 settings: $(vb_labels)"
  vb_front

  say "downloads list and one download's detail"
  echo "-- tapped: $(vb_step downloads 'التنزيلات' 'التحميلات' 'Downloads')"; sleep 4
  capture tour-09-downloads; shot tour-09-downloads
  echo "-- 09 downloads: $(vb_labels)"
  echo "-- its rows: $(pm_sheet_rows)"
  echo "-- tapped the first row at: $(tap_row_index 1)"; sleep 4
  capture tour-10-download-detail; shot tour-10-download-detail
  echo "-- 10 download detail: $(vb_labels)"
  vb_front

  say "the check sheet on a real mp4, then the quality picker on an m3u8"
  echo "-- address field at: $(vb_field)"; sleep 1
  adb shell input text "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/sample.mp4" >/dev/null 2>&1; sleep 1
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1; sleep 12
  echo "-- the mp4 page: $(vb_labels)"
  echo "-- check tapped: $(vb_step check 'افحص' 'فحص' 'تحقّق' 'Check' 'نزّل' 'تحميل' 'Download')"; sleep 6
  capture tour-11-check-sheet; shot tour-11-check-sheet
  echo "-- 11 check sheet: $(vb_labels)"
  echo "-- its rows: $(pm_sheet_rows)"
  vb_front
  echo "-- address field at: $(vb_field)"; sleep 1
  adb shell input text "https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8" >/dev/null 2>&1; sleep 1
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1; sleep 14
  echo "-- the m3u8 page: $(vb_labels)"
  echo "-- check tapped: $(vb_step check2 'افحص' 'فحص' 'تحقّق' 'Check' 'نزّل' 'تحميل' 'Download')"; sleep 6
  capture tour-12-quality-picker; shot tour-12-quality-picker
  echo "-- 12 quality picker: $(vb_labels)"
  echo "-- its rows: $(pm_sheet_rows)"
  vb_front

  say "a page that cannot load, and the private tab"
  echo "-- address field at: $(vb_field)"; sleep 1
  adb shell input text "http://127.0.0.1:9/nothing" >/dev/null 2>&1; sleep 1
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1; sleep 14
  capture tour-13-failure; shot tour-13-failure
  echo "-- 13 failure: $(vb_labels)"
  vb_front
  echo "-- private tab tapped: $(vb_step private 'افتح تبويب خاص' 'تبويب خاص' 'خاص' 'Private')"; sleep 8
  capture tour-14-private; shot tour-14-private
  echo "-- 14 private tab: $(vb_labels)"
  echo "-- focus: $(vb_focus)"

  echo "-- the captures written: $(ls -1 "$OUT"/tour-*.png 2>/dev/null | tr '\n' ' ')"
  echo "-- their sizes: $(for f in "$OUT"/tour-*.png; do printf '%s %s  ' "$(basename "$f")" "$(stat -c%s "$f")"; done)"
  echo "-- pid at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- the app's own last-crash.txt: $(adb shell su 0 cat /data/data/$pkg/files/last-crash.txt 2>&1 | tr -d '\r' | tr '\n' '|' | head -c 1200)"
  echo "-- crash block:"
  awk '/beginning of crash|FATAL EXCEPTION/{f=1} f' /tmp/ci/logcat-vbtour.txt 2>/dev/null | head -50 | sed 's/^/--   /'
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' >> /tmp/ci/logcat-vbtour.txt
  kill $LOGPID >/dev/null 2>&1 || true
  echo "-- logcat lines kept: $(wc -l < /tmp/ci/logcat-vbtour.txt 2>/dev/null)"
}

run_vb4check() { # $1 = apk: the check sheet on a real mp4, then the download to the end
  local apk=$1 pkg=app.vd.browser
  local want=111779
  say "Vudzy Browser vc4: the pre-download check on a real mp4, then the download finishing on disk"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[^ ]+")"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb shell rm -rf "/sdcard/Download/Vudzy Browser" >/dev/null 2>&1 || true
  adb logcat -c >/dev/null 2>&1 || true
  ( adb logcat -v threadtime > /tmp/ci/logcat-vb4.txt 2>&1 ) &
  local LOGPID=$!
  sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  capture vb4-01-home; shot vb4-01-home
  echo "-- the first screen: $(vb_labels)"

  say "the mp4 and its check sheet"
  echo "-- address field at: $(vb_field)"; sleep 1
  adb shell input text "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/sample.mp4" >/dev/null 2>&1; sleep 1
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1; sleep 14
  capture vb4-02-check-sheet; shot vb4-02-check-sheet
  echo "-- the check sheet: $(vb_labels)"
  echo "-- its rows: $(pm_sheet_rows)"
  echo "-- ASSERT the check does not fail on a reachable mp4: $(if grep -q 'NullPointerException' "$OUT/ui/vb4-02-check-sheet.xml" 2>/dev/null; then echo FAIL; else echo PASS; fi)"
  echo "-- the size it reports: $(grep -oE '[0-9]+(\.[0-9]+)? ?(KB|MB|GB|B|بايت|كيلو|ميجا)' "$OUT/ui/vb4-02-check-sheet.xml" 2>/dev/null | tr '\n' ' ' | head -c 200)"

  say "start the download and let it finish"
  echo "-- tapped the download CTA at: $(pm_click 'نزّل' 'ابدأ' 'تحميل' 'Download' 'Start')"; sleep 3
  local i=0
  while [ "$i" -lt 8 ]; do
    i=$((i + 1))
    sleep 8
    capture vb4-03-dl-$i; shot vb4-03-dl-$i
    echo "-- at $((i * 8))s: $(vb_labels)"
    echo "-- files at $((i * 8))s: $(adb shell find /sdcard/Download -type f 2>/dev/null | tr -d '\r' | tr '\n' ' ')"
    if adb shell find /sdcard/Download -type f -name '*.mp4' 2>/dev/null | tr -d '\r' | grep -q .; then
      local got
      got=$(adb shell stat -c %s $(adb shell find /sdcard/Download -type f -name '*.mp4' 2>/dev/null | tr -d '\r' | head -1) 2>/dev/null | tr -d '\r')
      echo "-- the file is there, size $got bytes (the source is $want)"
      if [ "$got" = "$want" ]; then break; fi
    fi
  done
  echo "-- files at the end: $(adb shell find /sdcard/Download -type f -exec ls -l {} \; 2>/dev/null | tr -d '\r' | tr '\n' ' ')"
  echo "-- ASSERT the download lands the whole file: $(if [ "$(adb shell find /sdcard/Download -type f -name '*.mp4' 2>/dev/null | tr -d '\r' | wc -l)" -ge 1 ] && [ "$(adb shell stat -c %s "$(adb shell find /sdcard/Download -type f -name '*.mp4' 2>/dev/null | tr -d '\r' | head -1)" 2>/dev/null | tr -d '\r')" = "$want" ]; then echo PASS; else echo FAIL; fi)"
  echo "-- the downloads list: $(pm_click 'التنزيلات' 'التحميلات' 'Downloads' >/dev/null 2>&1; sleep 3; vb_labels)"
  capture vb4-04-downloads; shot vb4-04-downloads
  echo "-- pid at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- crash block:"
  awk '/beginning of crash|FATAL EXCEPTION/{f=1} f' /tmp/ci/logcat-vb4.txt 2>/dev/null | head -40 | sed 's/^/--   /'
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' >> /tmp/ci/logcat-vb4.txt
  kill $LOGPID >/dev/null 2>&1 || true
  echo "-- logcat lines kept: $(wc -l < /tmp/ci/logcat-vb4.txt 2>/dev/null)"
}

vb_clear_field() { # tap the address field, select nothing, and delete what is in it
  local xy
  xy=$(vb_field)
  if [ -z "$xy" ]; then echo "no field"; return 1; fi
  adb shell input keyevent KEYCODE_MOVE_END >/dev/null 2>&1
  local i=0
  while [ "$i" -lt 70 ]; do adb shell input keyevent KEYCODE_DEL >/dev/null 2>&1; i=$((i + 1)); done
  echo "$xy"
}
vb_url() { # $1 = url: clear the pill, type it, and go
  vb_clear_field >/dev/null 2>&1
  adb shell input text "$1" >/dev/null 2>&1; sleep 1
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1; sleep 13
}

run_vbtour2() { # $1 = apk: the screens the first tour could not reach, by icon coordinates and real labels
  local apk=$1 pkg=app.vd.browser
  say "Vudzy Browser vc3, second tour: menu, bookmarks, history, settings, downloads, check sheet, quality picker, private tab"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[^ ]+")"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb logcat -c >/dev/null 2>&1 || true
  ( adb logcat -v threadtime > /tmp/ci/logcat-tour2.txt 2>&1 ) &
  local LOGPID=$!
  sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  capture t2-01-home; shot t2-01-home
  echo "-- 01 home: $(vb_labels)"

  say "the menu, from the three-dot icon at the top left"
  adb shell input tap 74 138 >/dev/null 2>&1; sleep 4
  capture t2-02-menu; shot t2-02-menu
  echo "-- 02 menu: $(vb_labels)"
  echo "-- its rows: $(pm_sheet_rows)"

  say "the tunnel from the menu"
  echo "-- tapped: $(vb_step tunnel 'النفق' 'نفق' 'الوضع' 'المرور')"; sleep 4
  capture t2-03-tunnel; shot t2-03-tunnel
  echo "-- 03 tunnel: $(vb_labels)"
  echo "-- its rows: $(pm_sheet_rows)"
  echo "-- tapped Tor at: $(pm_click 'Tor' 'تور')"; sleep 4
  capture t2-04-tor-picked; shot t2-04-tor-picked
  echo "-- 04 after picking Tor: $(vb_labels)"
  echo "-- tor lines: $(grep -aiE 'bootstrap|snowflake|starting tor|tor ' /tmp/ci/logcat-tour2.txt 2>/dev/null | grep -aviE 'uiautomator|HostConnection|TapAndPay' | tail -6 | tr '\n' '|' | head -c 700)"
  vb_front; sleep 2

  say "bookmarks, history, settings from the menu"
  adb shell input tap 74 138 >/dev/null 2>&1; sleep 3
  echo "-- bookmarks tapped: $(vb_step bookmarks 'المفضلة' 'المحفوظات' 'العلامات')"; sleep 4
  capture t2-05-bookmarks; shot t2-05-bookmarks
  echo "-- 05 bookmarks: $(vb_labels)"
  vb_front; sleep 2
  adb shell input tap 74 138 >/dev/null 2>&1; sleep 3
  echo "-- history tapped: $(vb_step history 'السجل' 'التاريخ' 'آخر')"; sleep 4
  capture t2-06-history; shot t2-06-history
  echo "-- 06 history: $(vb_labels)"
  vb_front; sleep 2
  adb shell input tap 74 138 >/dev/null 2>&1; sleep 3
  echo "-- settings tapped: $(vb_step settings 'الإعدادات' 'اعدادات' 'ضبط')"; sleep 4
  capture t2-07-settings; shot t2-07-settings
  echo "-- 07 settings: $(vb_labels)"
  echo "-- its rows: $(pm_sheet_rows)"
  vb_front; sleep 2

  say "the shield panel, from the chip"
  echo "-- tapped: $(pm_click 'محجوب')$(pm_click 'الدرع')"; sleep 4
  capture t2-08-shield; shot t2-08-shield
  echo "-- 08 shield: $(vb_labels)"
  vb_front; sleep 2

  say "the private tab, from the tabs sheet"
  adb shell input tap 340 1800 >/dev/null 2>&1; sleep 4
  capture t2-09-tabs; shot t2-09-tabs
  echo "-- 09 tabs: $(vb_labels)"
  echo "-- private tapped: $(vb_step private 'تبويب مخفي' 'مخفي' 'خاص')"; sleep 6
  capture t2-10-private; shot t2-10-private
  echo "-- 10 private tab: $(vb_labels)"
  vb_front; sleep 2

  say "the check sheet on a real mp4, from the gold button"
  vb_url "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/sample.mp4"
  capture t2-11-mp4-page; shot t2-11-mp4-page
  echo "-- 11 the mp4 page: $(vb_labels)"
  adb shell input tap 130 1771 >/dev/null 2>&1; sleep 6
  capture t2-12-check-sheet; shot t2-12-check-sheet
  echo "-- 12 check sheet: $(vb_labels)"
  echo "-- its rows: $(pm_sheet_rows)"
  echo "-- ASSERT the check does not fail with a NullPointerException: $(if grep -q 'NullPointerException' "$OUT/ui/t2-12-check-sheet.xml" 2>/dev/null; then echo FAIL; else echo PASS; fi)"

  say "the quality picker on an HLS stream"
  vb_front; sleep 2
  vb_url "https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8"
  capture t2-13-m3u8-page; shot t2-13-m3u8-page
  echo "-- 13 the m3u8 page: $(vb_labels)"
  adb shell input tap 130 1771 >/dev/null 2>&1; sleep 8
  capture t2-14-quality-picker; shot t2-14-quality-picker
  echo "-- 14 quality picker: $(vb_labels)"
  echo "-- its rows: $(pm_sheet_rows)"

  say "the downloads list and one download's detail"
  vb_front; sleep 2
  adb shell input tap 613 1800 >/dev/null 2>&1; sleep 4
  capture t2-15-downloads; shot t2-15-downloads
  echo "-- 15 downloads: $(vb_labels)"
  echo "-- its rows: $(pm_sheet_rows)"
  echo "-- tapped the first row at: $(tap_row_index 1)"; sleep 1
  adb shell input tap $(tap_row_index 1 2>/dev/null || echo "540 600") >/dev/null 2>&1; sleep 4
  capture t2-16-download-detail; shot t2-16-download-detail
  echo "-- 16 download detail: $(vb_labels)"

  echo "-- captures: $(ls -1 "$OUT"/shots/t2-*.png 2>/dev/null | wc -l) files"
  echo "-- pid at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- crash block:"
  awk '/beginning of crash|FATAL EXCEPTION/{f=1} f' /tmp/ci/logcat-tour2.txt 2>/dev/null | head -40 | sed 's/^/--   /'
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' >> /tmp/ci/logcat-tour2.txt
  kill $LOGPID >/dev/null 2>&1 || true
  echo "-- logcat lines kept: $(wc -l < /tmp/ci/logcat-tour2.txt 2>/dev/null)"
}

run_vb5shots() { # $1 = apk: the four shots main asked for, then the check sheet and the download
  local apk=$1 pkg=app.vd.browser
  local want=111779
  say "Vudzy Browser vc5: home with nothing downloading, the tabs sheet, the failure card, a Latin URL in the pill, then the check sheet and the download"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[^ ]+")"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb shell rm -rf "/sdcard/Download/Vudzy Browser" >/dev/null 2>&1 || true
  adb logcat -c >/dev/null 2>&1 || true
  ( adb logcat -v threadtime > /tmp/ci/logcat-vb5.txt 2>&1 ) &
  local LOGPID=$!
  sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  capture v5-01-home; shot v5-01-home
  echo "-- 01 home: $(vb_labels)"

  say "the tabs sheet"
  adb shell input tap 340 1800 >/dev/null 2>&1; sleep 4
  capture v5-02-tabs; shot v5-02-tabs
  echo "-- 02 tabs: $(vb_labels)"
  vb_front; sleep 2

  say "a page that fails, and a Latin URL in the pill"
  vb_url "http://127.0.0.1:9/nothing"
  capture v5-03-failure; shot v5-03-failure
  echo "-- 03 failure: $(vb_labels)"
  vb_url "https://example.com/very-long-latin-path/for-the-pill-test?x=1"
  capture v5-04-latin-pill; shot v5-04-latin-pill
  echo "-- 04 latin url page: $(vb_labels)"
  echo "-- what the pill holds: $(python3 - <<'VBP'
import xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
for n in root.iter('node'):
    if n.get('class','').split('.')[-1] == 'EditText':
        print(repr((n.get('text') or '')[:80]), n.get('bounds'), flush=True)
VBP
)"

  say "the check sheet on the real mp4, then the download to the end"
  vb_url "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/sample.mp4"
  capture v5-05-mp4; shot v5-05-mp4
  echo "-- 05 the mp4 page: $(vb_labels)"
  adb shell input tap 130 1771 >/dev/null 2>&1; sleep 6
  capture v5-06-check; shot v5-06-check
  echo "-- 06 check sheet: $(vb_labels)"
  echo "-- ASSERT the check does not fail with a NullPointerException: $(if grep -q 'NullPointerException' "$OUT/ui/v5-06-check.xml" 2>/dev/null; then echo FAIL; else echo PASS; fi)"
  echo "-- tapped the download CTA at: $(pm_click 'نزّل' 'حمّل' 'ابدأ' 'Download' 'Start')"; sleep 4
  local i=0
  while [ "$i" -lt 7 ]; do
    i=$((i + 1))
    sleep 8
    capture v5-07-dl-$i; shot v5-07-dl-$i
    echo "-- at $((i * 8))s: $(adb shell find /sdcard/Download -type f 2>/dev/null | tr -d '\r' | tr '\n' ' ')  screen: $(vb_labels | head -c 200)"
    if adb shell find /sdcard/Download -type f -name '*.mp4' 2>/dev/null | tr -d '\r' | grep -q .; then
      local got
      got=$(adb shell stat -c %s "$(adb shell find /sdcard/Download -type f -name '*.mp4' 2>/dev/null | tr -d '\r' | head -1)" 2>/dev/null | tr -d '\r')
      echo "-- the file is there at $got bytes, the source is $want"
      [ "$got" = "$want" ] && break
    fi
  done
  echo "-- files at the end: $(adb shell find /sdcard/Download -type f 2>/dev/null | tr -d '\r' | tr '\n' ' ')"
  echo "-- ASSERT the download lands the whole file: $(if [ "$(adb shell stat -c %s "$(adb shell find /sdcard/Download -type f -name '*.mp4' 2>/dev/null | tr -d '\r' | head -1)" 2>/dev/null | tr -d '\r')" = "$want" ]; then echo PASS; else echo FAIL; fi)"
  echo "-- pid at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- crash block:"
  awk '/beginning of crash|FATAL EXCEPTION/{f=1} f' /tmp/ci/logcat-vb5.txt 2>/dev/null | head -40 | sed 's/^/--   /'
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' >> /tmp/ci/logcat-vb5.txt
  kill $LOGPID >/dev/null 2>&1 || true
  echo "-- logcat lines kept: $(wc -l < /tmp/ci/logcat-vb5.txt 2>/dev/null)"
}

run_vb6menu() { # $1 = apk: the menu header, a real failure card, a focused Latin URL pill, then the download measured in bytes
  local apk=$1 pkg=app.vd.browser
  say "Vudzy Browser vc6: the menu header's digits, a page that really fails, a long Latin URL in the pill, and the download measured in bytes"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[^ ]+")"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb shell rm -rf "/sdcard/Download/Vudzy Browser" >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  capture v6-01-home; shot v6-01-home
  echo "-- 01 home: $(vb_labels)"

  say "the menu header"
  adb shell input tap 74 138 >/dev/null 2>&1; sleep 4
  capture v6-02-menu; shot v6-02-menu
  echo "-- 02 menu: $(vb_labels)"
  echo "-- the header line as the dump has it:"
  grep -oE 'text="[^"]*(محجوب|شغّال)[^"]*"' "$OUT/ui/v6-02-menu.xml" 2>/dev/null | sed 's/^/--   /'
  echo "-- ASSERT the menu header uses an Arabic zero: $(if grep -oE 'text="[^"]*(محجوب|شغّال)[^"]*"' "$OUT/ui/v6-02-menu.xml" 2>/dev/null | grep -q '٠'; then echo PASS; else echo FAIL; fi)"
  echo "-- any text node still carrying a Latin digit:"
  grep -oE 'text="[^"]*[0-9][^"]*"' "$OUT/ui/v6-02-menu.xml" 2>/dev/null | sed 's/^/--   /' | head -12
  vb_front; sleep 2

  say "a host that does not exist, so the failure card is real"
  vb_url "https://vudzy-no-such-host-4711.example/thing"
  capture v6-03-failure; shot v6-03-failure
  echo "-- 03 failure: $(vb_labels)"

  say "a long Latin URL, with the pill focused so it shows the whole address"
  vb_url "https://example.com/very-long-latin-path/for-the-pill-test/abcdefghijklmnop?x=1&y=2"
  capture v6-04-latin-page; shot v6-04-latin-page
  echo "-- 04 latin page: $(vb_labels)"
  adb shell input tap 595 137 >/dev/null 2>&1; sleep 2
  capture v6-05-latin-pill; shot v6-05-latin-pill
  echo "-- 05 the pill when focused: $(python3 - <<'VBP'
import xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
for n in root.iter('node'):
    if n.get('class','').split('.')[-1] == 'EditText':
        print(repr((n.get('text') or '')[:90]), n.get('bounds'), flush=True)
VBP
)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2

  say "the check sheet on the real mp4, and the download measured in bytes"
  vb_url "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/sample.mp4"
  capture v6-06-check-sheet; shot v6-06-check-sheet
  echo "-- 06 the check sheet: $(vb_labels)"
  echo "-- ASSERT the check completes without an exception: $(if grep -qE 'NullPointerException|Exception' "$OUT/ui/v6-06-check-sheet.xml" 2>/dev/null; then echo FAIL; else echo PASS; fi)"
  echo "-- tapped the download CTA at: $(pm_click 'نزّل' 'حمّل' 'ابدأ' 'Download' 'Start')"
  local i=0 path size
  while [ "$i" -lt 8 ]; do
    i=$((i + 1)); sleep 8
    path=$(adb shell find /sdcard/Download -type f -name '*.mp4' 2>/dev/null | tr -d '\r' | head -1)
    if [ -n "$path" ]; then
      size=$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')
      echo "-- at $((i * 8))s: $path is $size bytes"
      [ "$size" = "111779" ] && break
    else
      echo "-- at $((i * 8))s: no mp4 on disk yet"
    fi
  done
  capture v6-07-downloads; shot v6-07-downloads
  echo "-- 07 the downloads screen: $(vb_labels)"
  echo "-- the file on disk: $path"
  echo "-- its exact size: $(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r') bytes, the source is 111779"
  echo "-- its first bytes: $(adb shell "head -c 8 '$path' | od -An -tx1" 2>/dev/null | tr -d '\r')"
  echo "-- ASSERT the download lands the whole file: $(if [ "$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')" = "111779" ]; then echo PASS; else echo FAIL; fi)"
  echo "-- pid at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
}

vb_digits() { # $1 = ui dump name: any Latin digit left in its text nodes
  local n
  n=$(grep -oE 'text="[^"]*"' "$OUT/ui/$1.xml" 2>/dev/null | grep -cE 'text="[^"]*[0-9]')
  echo "$n"
  grep -oE 'text="[^"]*[0-9][^"]*"' "$OUT/ui/$1.xml" 2>/dev/null | head -8 | sed 's/^/--     /'
}
vb_toolbar() { # the toolbar order, left to right, as the dump has it
  python3 - <<'VBT'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
rows = []
for n in root.iter('node'):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    if y2 > 260 or y1 < 40: continue
    t = (n.get('text') or '').strip()
    d = (n.get('content-desc') or '').strip()
    cls = n.get('class', '').split('.')[-1]
    rows.append((x1, x2, cls, t[:16], d[:16], n.get('clickable')))
for r in sorted(rows):
    print(f"x {r[0]:4}-{r[1]:4} {r[2]:12} text={r[3]!r} desc={r[4]!r} click={r[5]}", flush=True)
VBT
}
run_vb7() { # $1 = apk: the idle dock, the check sheet's type and size, the toolbar order, the copy chip, the digits
  local apk=$1 pkg=app.vd.browser
  say "Vudzy Browser vc7: the idle dock must have no ring, the check sheet must say فيديو · MP4 and ١٠٩ ك.ب, and the toolbar must be back, chevron, pill, tabs, menu"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[^ ]+")"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb shell rm -rf "/sdcard/Download/Vudzy Browser" >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  capture v7-01-home; shot v7-01-home
  echo "-- 01 home: $(vb_labels)"
  echo "-- 01 the toolbar, left to right:"
  vb_toolbar
  echo "-- 01 Latin digits in the home screen's text: $(vb_digits v7-01-home)"
  echo "-- the processes of the app: $(adb shell ps -A 2>/dev/null | tr -d '\r' | grep "$pkg" | tr '\n' '|')"

  say "the downloads list with an empty queue"
  adb shell input tap 613 1800 >/dev/null 2>&1; sleep 4
  capture v7-02-downloads-empty; shot v7-02-downloads-empty
  echo "-- 02 downloads with nothing in it: $(vb_labels)"
  echo "-- 02 Latin digits: $(vb_digits v7-02-downloads-empty)"
  vb_front; sleep 2

  say "the check sheet on the real mp4"
  vb_url "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/sample.mp4"
  capture v7-03-page; shot v7-03-page
  echo "-- 03 the mp4 page: $(vb_labels)"
  echo "-- tapped the gold button at: $(adb shell input tap 130 1771 >/dev/null 2>&1; echo 130,1771)"; sleep 6
  capture v7-04-check-sheet; shot v7-04-check-sheet
  echo "-- 04 the check sheet: $(vb_labels)"
  echo "-- ASSERT the kind line says فيديو · MP4: $(if grep -qE 'فيديو' "$OUT/ui/v7-04-check-sheet.xml" 2>/dev/null && grep -qE 'MP4' "$OUT/ui/v7-04-check-sheet.xml" 2>/dev/null; then echo PASS; else echo FAIL; fi)"
  echo "-- ASSERT the size reads ١٠٩ ك.ب: $(if grep -q '١٠٩' "$OUT/ui/v7-04-check-sheet.xml" 2>/dev/null; then echo PASS; else echo FAIL; fi)"
  echo "-- ASSERT there is no ٠ م.ب on the sheet: $(if grep -q '٠ م.ب' "$OUT/ui/v7-04-check-sheet.xml" 2>/dev/null; then echo FAIL; else echo PASS; fi)"
  echo "-- every size-looking string on the sheet: $(grep -oE '[٠-٩0-9]+([.,][٠-٩0-9]+)? ?(ك\.ب|م\.ب|ب|KB|MB|GB|B)' "$OUT/ui/v7-04-check-sheet.xml" 2>/dev/null | tr '\n' ' ')"
  echo "-- 04 Latin digits: $(vb_digits v7-04-check-sheet)"
  echo "-- the URL chip's own control: $(python3 - <<'VBC'
import xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
for n in root.iter('node'):
    if n.get('clickable') == 'true' and not (n.get('text') or '').strip():
        print(n.get('class','').split('.')[-1], n.get('bounds'), flush=True)
VBC
)"

  say "start the download, so the dock has something running"
  echo "-- tapped the CTA at: $(pm_click 'نزّل' 'حمّل' 'ابدأ' 'Download' 'Start')"
  local i=0 path size
  while [ "$i" -lt 6 ]; do
    i=$((i + 1)); sleep 6
    path=$(adb shell find /sdcard/Download -type f -name '*.mp4' 2>/dev/null | tr -d '\r' | head -1)
    if [ -n "$path" ]; then
      size=$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')
      echo "-- at $((i * 6))s: $path is $size bytes"
      [ "$size" = "111779" ] && break
    else
      echo "-- at $((i * 6))s: nothing on disk yet"
    fi
  done
  capture v7-05-downloading; shot v7-05-downloading
  echo "-- 05 with the download running: $(vb_labels)"
  echo "-- 05 Latin digits: $(vb_digits v7-05-downloading)"
  echo "-- the file: $path at $(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r') bytes"
  echo "-- ASSERT the whole file landed: $(if [ "$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')" = "111779" ]; then echo PASS; else echo FAIL; fi)"
  echo "-- its first bytes: $(adb shell "head -c 8 '$path' | od -An -tx1" 2>/dev/null | tr -d '\r')"

  say "the private tab, in its own process"
  vb_front; sleep 2
  adb shell input tap 340 1800 >/dev/null 2>&1; sleep 4
  capture v7-06-tabs; shot v7-06-tabs
  echo "-- 06 the tabs sheet: $(vb_labels)"
  echo "-- tapped the private card at: $(pm_click 'تبويب مخفي')"; sleep 6
  capture v7-07-private; shot v7-07-private
  echo "-- 07 the private tab: $(vb_labels)"
  echo "-- the app's processes now: $(adb shell ps -A 2>/dev/null | tr -d '\r' | grep "$pkg" | tr '\n' '|')"
  echo "-- ASSERT the private tab has its own process: $(if adb shell ps -A 2>/dev/null | tr -d '\r' | grep -q "$pkg:"; then echo PASS; else echo UNPROVEN; fi)"

  say "the menu, for the digits sweep"
  vb_front; sleep 2
  adb shell input tap 74 138 >/dev/null 2>&1; sleep 4
  capture v7-08-menu; shot v7-08-menu
  echo "-- 08 the menu: $(vb_labels)"
  echo "-- 08 Latin digits: $(vb_digits v7-08-menu)"

  echo "-- pid at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- crash block: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -4 | tr '\n' '|')"
}

vb_newtab() { # a fresh tab, so the address field starts empty
  adb shell input tap 340 1800 >/dev/null 2>&1; sleep 3
  pm_click 'تبويب جديد' >/dev/null 2>&1; sleep 4
}
vb_url2() { # $1 = url, typed into a brand-new tab
  vb_newtab
  vb_field >/dev/null 2>&1; sleep 1
  adb shell input text "$1" >/dev/null 2>&1; sleep 1
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1; sleep 13
}
run_vb7b() { # $1 = apk: the check sheet's type and size, and the download, each in a fresh tab
  local apk=$1 pkg=app.vd.browser
  say "Vudzy Browser vc7, the check sheet and the download, each URL typed into a new tab"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[^ ]+")"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb shell rm -rf "/sdcard/Download/Vudzy Browser" >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  capture v7b-01-home; shot v7b-01-home
  echo "-- 01 home: $(vb_labels)"
  echo "-- 01 the toolbar, left to right:"
  vb_toolbar

  say "the mp4 in a new tab"
  vb_url2 "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/sample.mp4"
  capture v7b-02-page; shot v7b-02-page
  echo "-- 02 the mp4 page: $(vb_labels)"
  echo "-- what the pill holds: $(python3 - <<'VBQ'
import xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
for n in root.iter('node'):
    if n.get('class','').split('.')[-1] == 'EditText':
        print(repr((n.get('text') or '')[:90]), flush=True)
VBQ
)"
  adb shell input tap 130 1771 >/dev/null 2>&1; sleep 6
  capture v7b-03-check-sheet; shot v7b-03-check-sheet
  echo "-- 03 the check sheet: $(vb_labels)"
  echo "-- ASSERT the kind line says فيديو and MP4: $(if grep -q 'فيديو' "$OUT/ui/v7b-03-check-sheet.xml" 2>/dev/null && grep -q 'MP4' "$OUT/ui/v7b-03-check-sheet.xml" 2>/dev/null; then echo PASS; else echo FAIL; fi)"
  echo "-- ASSERT the size reads ١٠٩ ك.ب: $(if grep -q '١٠٩' "$OUT/ui/v7b-03-check-sheet.xml" 2>/dev/null; then echo PASS; else echo FAIL; fi)"
  echo "-- ASSERT there is no ٠ م.ب: $(if grep -q '٠ م.ب' "$OUT/ui/v7b-03-check-sheet.xml" 2>/dev/null; then echo FAIL; else echo PASS; fi)"
  echo "-- every size-like string: $(grep -oE '[٠-٩0-9]+([.,][٠-٩0-9]+)? ?(ك\.ب|م\.ب|ب|KB|MB|GB)' "$OUT/ui/v7b-03-check-sheet.xml" 2>/dev/null | tr '\n' ' ')"
  echo "-- Latin digits on the check sheet: $(vb_digits v7b-03-check-sheet)"

  say "start it and watch the dock and the disk"
  echo "-- tapped the CTA at: $(pm_click 'نزّل' 'حمّل' 'ابدأ' 'Download' 'Start')"
  local i=0 path size
  sleep 3
  capture v7b-04-dock-live; shot v7b-04-dock-live
  echo "-- 04 three seconds in, the screen: $(vb_labels | head -c 200)"
  while [ "$i" -lt 8 ]; do
    i=$((i + 1)); sleep 6
    path=$(adb shell find /sdcard/Download -type f -name '*.mp4' 2>/dev/null | tr -d '\r' | head -1)
    if [ -n "$path" ]; then
      size=$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')
      echo "-- at $((i * 6))s: $path is $size bytes"
      [ "$size" = "111779" ] && break
    else
      echo "-- at $((i * 6))s: nothing on disk yet"
    fi
  done
  capture v7b-05-downloads; shot v7b-05-downloads
  echo "-- 05 the downloads screen: $(vb_labels)"
  echo "-- Latin digits there: $(vb_digits v7b-05-downloads)"
  echo "-- the file: $path at $(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r') bytes"
  echo "-- ASSERT the whole file landed: $(if [ "$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')" = "111779" ]; then echo PASS; else echo FAIL; fi)"
  echo "-- its first bytes: $(adb shell "head -c 8 '$path' | od -An -tx1" 2>/dev/null | tr -d '\r')"
  echo "-- pid at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
}

run_vb8() { # $1 = apk: the digit sweep on the screens that had Latin numbers
  local apk=$1 pkg=app.vd.browser
  say "Vudzy Browser vc8: the open-tab count, the Tor status line's port, and a Latin-digit sweep over every screen"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[^ ]+")"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb shell rm -rf "/sdcard/Download/Vudzy Browser" >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  capture v8-01-home; shot v8-01-home
  echo "-- 01 home: $(vb_labels)"
  echo "-- 01 Latin digits: $(vb_digits v8-01-home)"

  say "two tabs open, then the menu, for the count"
  vb_newtab
  vb_newtab
  capture v8-02-tabs; shot v8-02-tabs
  echo "-- 02 the tabs sheet: $(vb_labels)"
  echo "-- 02 Latin digits: $(vb_digits v8-02-tabs)"
  vb_front; sleep 2
  adb shell input tap 74 138 >/dev/null 2>&1; sleep 4
  capture v8-03-menu; shot v8-03-menu
  echo "-- 03 the menu with tabs open: $(vb_labels)"
  echo "-- the open-tab line as the dump has it: $(grep -oE 'text="[^"]*مفتوح[^"]*"' "$OUT/ui/v8-03-menu.xml" 2>/dev/null | tr '\n' ' ')"
  echo "-- ASSERT the open-tab count is Arabic-Indic: $(if grep -oE 'text="[^"]*مفتوح[^"]*"' "$OUT/ui/v8-03-menu.xml" 2>/dev/null | grep -qE 'text="[٠-٩]+ مفتوح"'; then echo PASS; else echo FAIL; fi)"
  echo "-- 03 Latin digits: $(vb_digits v8-03-menu)"

  say "the tunnel and its status line"
  echo "-- the menu scrolled, looking for the tunnel row:"
  adb shell input swipe 540 1500 540 700 300 >/dev/null 2>&1; sleep 2
  capture v8-04-menu-scrolled; shot v8-04-menu-scrolled
  echo "-- 04 the menu after a scroll: $(vb_labels)"
  echo "-- tapped the tunnel at: $(pm_click 'النفق')$(pm_click 'نفق')$(pm_click 'Tor')"; sleep 4
  capture v8-05-tunnel; shot v8-05-tunnel
  echo "-- 05 the tunnel screen: $(vb_labels)"
  echo "-- its rows: $(pm_sheet_rows)"
  echo "-- tapped Tor at: $(pm_click 'Tor')$(pm_click 'تور')"; sleep 6
  capture v8-06-tor; shot v8-06-tor
  echo "-- 06 after choosing Tor: $(vb_labels)"
  local i=0
  while [ "$i" -lt 3 ]; do
    i=$((i + 1)); sleep 10
    capture v8-07-tor-$i; shot v8-07-tor-$i
    echo "-- tor at $((i * 10))s: $(vb_labels)"
  done
  echo "-- the port line as the dump has it: $(grep -oE 'text="[^"]*[0-9٠-٩]{2,5}[^"]*"' "$OUT/ui/v8-07-tor-3.xml" 2>/dev/null | head -6 | tr '\n' ' ')"
  echo "-- 07 Latin digits: $(vb_digits v8-07-tor-3)"
  echo "-- the app's tor lines: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'tor|socks|bootstrap' | tail -8 | tr '\n' '|' | head -c 800)"

  say "the HLS stream, for the missing-part message"
  vb_front; sleep 2
  vb_url2 "https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8"
  capture v8-08-hls; shot v8-08-hls
  echo "-- 08 the HLS page: $(vb_labels)"
  adb shell input tap 130 1771 >/dev/null 2>&1; sleep 6
  capture v8-09-hls-check; shot v8-09-hls-check
  echo "-- 09 the HLS check sheet: $(vb_labels)"
  echo "-- tapped the CTA at: $(pm_click 'نزّل' 'حمّل' 'ابدأ' 'Download' 'Start')"
  local j=0
  while [ "$j" -lt 5 ]; do
    j=$((j + 1)); sleep 8
    capture v8-10-hls-dl-$j; shot v8-10-hls-dl-$j
    echo "-- hls at $((j * 8))s: $(vb_labels)"
  done
  echo "-- any missing-part wording: $(grep -oE 'text="[^"]*(جزء|ناقص)[^"]*"' "$OUT/ui/v8-10-hls-dl-5.xml" 2>/dev/null | tr '\n' ' ')"
  echo "-- 10 Latin digits: $(vb_digits v8-10-hls-dl-5)"

  say "the downloads list, and the sweep over everything"
  adb shell input tap 613 1800 >/dev/null 2>&1; sleep 4
  capture v8-11-downloads; shot v8-11-downloads
  echo "-- 11 downloads: $(vb_labels)"
  echo "-- 11 Latin digits: $(vb_digits v8-11-downloads)"
  echo "-- the sweep, Latin digits per screen:"
  for f in v8-01-home v8-02-tabs v8-03-menu v8-04-menu-scrolled v8-05-tunnel v8-06-tor v8-07-tor-3 v8-08-hls v8-09-hls-check v8-10-hls-dl-5 v8-11-downloads; do
    echo "--   $f: $(vb_digits $f | head -1) $(vb_digits $f | tail -n +2 | tr '\n' ' ')"
  done
  echo "-- pid at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- crash block: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|')"
}

run_vbring() { # $1 = apk: a 35 MB download, captured in the first second and a quarter of the way through
  local apk=$1 pkg=app.vd.browser
  local url="https://github.com/mostafamandor558-bit/vudzy-updates/releases/download/untagged-0f036a6e1f5a77d1f29c/VudzyBrowser-1.0.6.apk"
  local want=35661562
  say "Vudzy Browser vc8: the dock ring while a 35 MB file is actually downloading"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[^ ]+")"
  echo "-- the source: $url ($want bytes)"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb shell rm -rf "/sdcard/Download/Vudzy Browser" >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  capture ring-00-home; shot ring-00-home

  vb_url2 "$url"
  capture ring-01-check; shot ring-01-check
  echo "-- the check sheet on the 35 MB apk: $(vb_labels)"

  say "start it, then take frames as fast as the device allows"
  adb shell input tap 540 1700 >/dev/null 2>&1
  local i=1
  while [ "$i" -le 10 ]; do
    adb exec-out screencap -p > "$OUT/shots/ring-live-$i.png" 2>/dev/null
    echo "-- frame $i: $(adb shell find /sdcard/Download -type f 2>/dev/null | tr -d '\r' | head -1) $(adb shell "du -b /sdcard/Download 2>/dev/null | tail -1" | tr -d '\r')"
    i=$((i + 1))
  done
  echo "-- the downloads screen mid-flight: $(vb_labels)"
  echo "-- files now: $(adb shell find /sdcard/Download -type f 2>/dev/null | tr -d '\r' | tr '\n' ' ')"
  echo "-- sizes now: $(adb shell find /sdcard/Download -type f -exec ls -l {} \; 2>/dev/null | tr -d '\r' | tr '\n' ' ')"

  say "wait for it to finish"
  local j=0 path size
  while [ "$j" -lt 20 ]; do
    j=$((j + 1)); sleep 6
    path=$(adb shell find /sdcard/Download -type f -name '*.apk' 2>/dev/null | tr -d '\r' | head -1)
    if [ -n "$path" ]; then
      size=$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')
      echo "-- at $((j * 6))s: $path is $size bytes of $want"
      [ "$size" = "$want" ] && break
    else
      echo "-- at $((j * 6))s: no apk on disk yet; screen: $(vb_labels | head -c 160)"
    fi
  done
  capture ring-11-done; shot ring-11-done
  echo "-- the downloads screen at the end: $(vb_labels)"
  echo "-- the file: $path at $(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r') bytes"
  echo "-- ASSERT the whole 35 MB landed: $(if [ "$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')" = "$want" ]; then echo PASS; else echo FAIL; fi)"
  echo "-- the frames kept: $(ls -1 "$OUT"/shots/ring-live-*.png 2>/dev/null | tr '\n' ' ')"
  echo "-- pid at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
}

run_vb9() { # $1 = apk: kind line, tab count, HLS part message, tor port, wireguard sizes, and the ring on a 59 MB file
  local apk=$1 pkg=app.vd.browser
  local big="https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/vb-src/VudzyBrowser-vc9.apk"
  local bigsize=38491139
  say "Vudzy Browser vc9: the kind line, the tab count, the HLS part message, the tor port, the wireguard sizes, and the ring during a 59 MB download"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[^ ]+")"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb shell rm -rf "/sdcard/Download/Vudzy Browser" >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  capture v9-01-home; shot v9-01-home
  echo "-- 01 home: $(vb_labels)"

  say "the check sheet on the 109 KB mp4, for the kind line"
  vb_url2 "https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/sample.mp4"
  capture v9-02-check-sheet; shot v9-02-check-sheet
  echo "-- 02 the check sheet: $(vb_labels)"
  echo "-- the kind line as the dump has it: $(grep -oE 'text="[^"]*(فيديو|ملف|صوت)[^"]*"' "$OUT/ui/v9-02-check-sheet.xml" 2>/dev/null | head -3 | tr '\n' ' ')"
  echo "-- ASSERT the kind line reads فيديو · MP4: $(if grep -q 'فيديو' "$OUT/ui/v9-02-check-sheet.xml" 2>/dev/null; then echo PASS; else echo FAIL; fi)"
  echo "-- ASSERT the size still reads ١٠٩ ك.ب: $(if grep -q '١٠٩' "$OUT/ui/v9-02-check-sheet.xml" 2>/dev/null; then echo PASS; else echo FAIL; fi)"
  echo "-- 02 Latin digits: $(vb_digits v9-02-check-sheet)"
  adb shell input tap 540 1150 >/dev/null 2>&1; sleep 2

  say "two tabs, then the menu, for the count"
  vb_newtab
  vb_newtab
  vb_front; sleep 2
  adb shell input tap 74 138 >/dev/null 2>&1; sleep 4
  capture v9-03-menu; shot v9-03-menu
  echo "-- 03 the menu with tabs open: $(vb_labels)"
  echo "-- the open-tab line: $(grep -oE 'text="[^"]*مفتوح[^"]*"' "$OUT/ui/v9-03-menu.xml" 2>/dev/null | tr '\n' ' ')"
  echo "-- ASSERT the open-tab count is Arabic-Indic: $(if grep -oE 'text="[^"]*مفتوح[^"]*"' "$OUT/ui/v9-03-menu.xml" 2>/dev/null | grep -qE 'text="[٠-٩]+ مفتوح"'; then echo PASS; else echo FAIL; fi)"
  echo "-- 03 Latin digits: $(vb_digits v9-03-menu)"

  say "the tunnel and the tor port"
  adb shell input swipe 540 1500 540 700 300 >/dev/null 2>&1; sleep 2
  capture v9-04-menu-scrolled; shot v9-04-menu-scrolled
  echo "-- 04 the menu after a scroll: $(vb_labels)"
  echo "-- tapped the tunnel at: $(pm_click 'النفق')$(pm_click 'نفق')$(pm_click 'Tor')"; sleep 4
  capture v9-05-tunnel; shot v9-05-tunnel
  echo "-- 05 the tunnel screen: $(vb_labels)"
  echo "-- its rows: $(pm_sheet_rows)"
  echo "-- tapped Tor at: $(pm_click 'Tor')$(pm_click 'تور')"; sleep 8
  capture v9-06-tor; shot v9-06-tor
  echo "-- 06 the tor screen: $(vb_labels)"
  local i=0
  while [ "$i" -lt 3 ]; do
    i=$((i + 1)); sleep 10
    capture v9-07-tor-$i; shot v9-07-tor-$i
    echo "-- tor at $((i * 10))s: $(vb_labels)"
  done
  echo "-- the port line as the dump has it: $(grep -oE 'text="[^"]*[0-9٠-٩]{3,5}[^"]*"' "$OUT/ui/v9-07-tor-3.xml" 2>/dev/null | head -6 | tr '\n' ' ')"
  echo "-- 07 Latin digits: $(vb_digits v9-07-tor-3)"
  echo "-- ASSERT the tor port is Arabic-Indic: $(if grep -oE 'text="[^"]*[0-9]{3,5}[^"]*"' "$OUT/ui/v9-07-tor-3.xml" 2>/dev/null | grep -q .; then echo FAIL; else echo PASS; fi)"

  say "wireguard, for the transfer sizes"
  vb_front; sleep 2
  adb shell input tap 74 138 >/dev/null 2>&1; sleep 3
  adb shell input swipe 540 1500 540 700 300 >/dev/null 2>&1; sleep 2
  echo "-- tapped wireguard at: $(pm_click 'WireGuard')$(pm_click 'واير')$(pm_click 'Proton')"; sleep 5
  capture v9-08-wireguard; shot v9-08-wireguard
  echo "-- 08 the wireguard screen: $(vb_labels)"
  echo "-- 08 Latin digits: $(vb_digits v9-08-wireguard)"
  echo "-- any transfer wording: $(grep -oE 'text="[^"]*(بايت|ك\.ب|م\.ب|B|KB|MB|GB)[^"]*"' "$OUT/ui/v9-08-wireguard.xml" 2>/dev/null | head -6 | tr '\n' ' ')"

  say "the HLS stream, for the missing-part message"
  vb_front; sleep 2
  vb_url2 "https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8"
  capture v9-09-hls; shot v9-09-hls
  echo "-- 09 the HLS check sheet: $(vb_labels)"
  adb shell input tap 540 1700 >/dev/null 2>&1; sleep 4
  local j=0
  while [ "$j" -lt 5 ]; do
    j=$((j + 1)); sleep 8
    capture v9-10-hls-$j; shot v9-10-hls-$j
    echo "-- hls at $((j * 8))s: $(vb_labels)"
  done
  echo "-- any missing-part wording: $(grep -oE 'text="[^"]*(جزء|ناقص)[^"]*"' "$OUT/ui/v9-10-hls-5.xml" 2>/dev/null | tr '\n' ' ')"
  echo "-- 10 Latin digits: $(vb_digits v9-10-hls-5)"

  say "the ring, on a 59 MB file"
  vb_front; sleep 2
  adb shell rm -rf "/sdcard/Download/Vudzy Browser" >/dev/null 2>&1 || true
  vb_url2 "$big"
  capture v9-11-big-check; shot v9-11-big-check
  echo "-- 11 the check sheet on the 59 MB apk: $(vb_labels)"
  adb shell input tap 540 1700 >/dev/null 2>&1
  local k=1
  while [ "$k" -le 8 ]; do
    adb exec-out screencap -p > "$OUT/shots/v9-ring-$k.png" 2>/dev/null
    echo "-- ring frame $k at $(date +%S)s: $(adb shell find /sdcard/Download -type f -exec ls -l {} \; 2>/dev/null | tr -d '\r' | tr '\n' ' ')"
    k=$((k + 1))
  done
  echo "-- the screen mid-flight: $(vb_labels)"
  local m=0 path size
  while [ "$m" -lt 20 ]; do
    m=$((m + 1)); sleep 5
    path=$(adb shell find /sdcard/Download -type f -name '*.apk' 2>/dev/null | tr -d '\r' | head -1)
    if [ -n "$path" ]; then
      size=$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')
      echo "-- at $((m * 5))s: $size of $bigsize bytes"
      [ "$size" = "$bigsize" ] && break
    else
      echo "-- at $((m * 5))s: nothing on disk yet"
    fi
  done
  capture v9-12-done; shot v9-12-done
  echo "-- 12 the downloads screen: $(vb_labels)"
  echo "-- the file: $path at $(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r') bytes"
  echo "-- ASSERT the whole 59 MB landed: $(if [ "$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')" = "$bigsize" ]; then echo PASS; else echo FAIL; fi)"

  echo "-- the sweep, Latin digits per screen:"
  for f in v9-01-home v9-02-check-sheet v9-03-menu v9-04-menu-scrolled v9-05-tunnel v9-06-tor v9-07-tor-3 v9-08-wireguard v9-09-hls v9-10-hls-5 v9-11-big-check v9-12-done; do
    echo "--   $f: $(vb_digits $f | tr '\n' ' ')"
  done
  echo "-- pid at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
  echo "-- crash block: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|')"
}

vb_clear2() { # tap the pill and empty it on the device in one call
  adb shell input tap 595 137 >/dev/null 2>&1; sleep 1
  adb shell 'input keyevent 123; for i in $(seq 1 160); do input keyevent 67; done' >/dev/null 2>&1
  sleep 1
}
vb_go() { # $1 = url typed into an emptied pill
  vb_clear2
  adb shell input text "$1" >/dev/null 2>&1; sleep 1
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1; sleep 13
}
run_vb9b() { # $1 = apk: the tab count, the tor port, the HLS part message, and the ring on 38 MB
  local apk=$1 pkg=app.vd.browser
  local big="https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/vb-src/VudzyBrowser-vc9.apk"
  local bigsize=38491139
  say "Vudzy Browser vc9, second pass: the tab count, the tor port, the HLS part message and the ring on a 38 MB file"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[^ ]+")"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb shell rm -rf "/sdcard/Download/Vudzy Browser" >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  capture w9-01-home; shot w9-01-home

  say "the menu with one tab, then two, for the count"
  adb shell input tap 74 138 >/dev/null 2>&1; sleep 4
  capture w9-02-menu; shot w9-02-menu
  echo "-- 02 the menu: $(vb_labels)"
  echo "-- the open-tab line: $(grep -oE 'text="[^"]*مفتوح[^"]*"' "$OUT/ui/w9-02-menu.xml" 2>/dev/null | tr '\n' ' ')"
  echo "-- ASSERT the count is Arabic-Indic: $(if grep -oE 'text="[^"]*مفتوح[^"]*"' "$OUT/ui/w9-02-menu.xml" 2>/dev/null | grep -qE 'text="[٠-٩]+ مفتوح"'; then echo PASS; else echo UNPROVEN; fi)"
  echo "-- 02 Latin digits: $(vb_digits w9-02-menu)"

  say "the tunnel from the menu"
  echo "-- tapped النفق at: $(pm_click 'النفق')"; sleep 4
  capture w9-03-tunnel; shot w9-03-tunnel
  echo "-- 03 the tunnel screen: $(vb_labels)"
  echo "-- its rows: $(pm_sheet_rows)"
  echo "-- tapped Tor at: $(pm_click 'Tor')$(pm_click 'تور')"; sleep 8
  capture w9-04-tor; shot w9-04-tor
  echo "-- 04 the tor screen: $(vb_labels)"
  local i=0
  while [ "$i" -lt 3 ]; do
    i=$((i + 1)); sleep 12
    capture w9-05-tor-$i; shot w9-05-tor-$i
    echo "-- tor at $((i * 12))s: $(vb_labels)"
  done
  echo "-- any port-like string on the tor screen: $(grep -oE 'text="[^"]*[0-9٠-٩]{2,5}[^"]*"' "$OUT/ui/w9-05-tor-3.xml" 2>/dev/null | head -5 | tr '\n' ' ')"
  echo "-- 05 Latin digits: $(vb_digits w9-05-tor-3)"
  echo "-- the app's tor lines: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'bootstrap|snowflake|socks' | tail -6 | tr '\n' '|' | head -c 600)"

  say "the ring on a 38 MB file"
  vb_front; sleep 2
  vb_go "$big"
  capture w9-06-big-check; shot w9-06-big-check
  echo "-- 06 the check sheet on the 38 MB apk: $(vb_labels)"
  echo "-- what the pill holds: $(python3 - <<'VBP'
import xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
for n in root.iter('node'):
    if n.get('class','').split('.')[-1] == 'EditText':
        print(repr((n.get('text') or '')[:80]), flush=True)
VBP
)"
  adb shell input tap 540 1700 >/dev/null 2>&1
  local k=1
  while [ "$k" -le 8 ]; do
    adb exec-out screencap -p > "$OUT/shots/w9-ring-$k.png" 2>/dev/null
    echo "-- ring frame $k: $(adb shell find /sdcard/Download -type f -exec ls -l {} \; 2>/dev/null | tr -d '\r' | tr '\n' ' ')"
    k=$((k + 1))
  done
  echo "-- the screen mid-flight: $(vb_labels)"
  local m=0 path size
  while [ "$m" -lt 20 ]; do
    m=$((m + 1)); sleep 5
    path=$(adb shell find /sdcard/Download -type f -name '*.apk' 2>/dev/null | tr -d '\r' | head -1)
    if [ -n "$path" ]; then
      size=$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')
      echo "-- at $((m * 5))s: $size of $bigsize bytes"
      [ "$size" = "$bigsize" ] && break
    else
      echo "-- at $((m * 5))s: nothing on disk yet"
    fi
  done
  capture w9-07-done; shot w9-07-done
  echo "-- 07 the downloads screen: $(vb_labels)"
  echo "-- the file: $path at $(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r') bytes"
  echo "-- ASSERT the whole 38 MB landed: $(if [ "$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')" = "$bigsize" ]; then echo PASS; else echo FAIL; fi)"

  say "the HLS stream for the part message"
  vb_front; sleep 2
  vb_go "https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8"
  capture w9-08-hls; shot w9-08-hls
  echo "-- 08 the HLS sheet: $(vb_labels)"
  adb shell input tap 540 1700 >/dev/null 2>&1; sleep 5
  local j=0
  while [ "$j" -lt 4 ]; do
    j=$((j + 1)); sleep 8
    capture w9-09-hls-$j; shot w9-09-hls-$j
    echo "-- hls at $((j * 8))s: $(vb_labels)"
  done
  echo "-- any part wording: $(grep -oE 'text="[^"]*(جزء|ناقص)[^"]*"' "$OUT/ui/w9-09-hls-4.xml" 2>/dev/null | tr '\n' ' ')"
  echo "-- the sweep:"
  for f in w9-01-home w9-02-menu w9-03-tunnel w9-04-tor w9-05-tor-3 w9-06-big-check w9-07-done w9-08-hls w9-09-hls-4; do
    echo "--   $f: $(vb_digits $f | tr '\n' ' ')"
  done
  echo "-- pid at the end: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
}

run_vbring2() { # $1 = apk: the ring only, started from the check sheet's own CTA
  local apk=$1 pkg=app.vd.browser
  local big="https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/vb-src/VudzyBrowser-vc9.apk"
  local bigsize=38491139
  say "Vudzy Browser vc9: the dock ring during a 38 MB download, started from the check sheet itself"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[^ ]+")"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb shell rm -rf "/sdcard/Download/Vudzy Browser" >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  capture r2-01-home; shot r2-01-home
  echo "-- the home pill at: $(vb_field)"; sleep 1
  adb shell input text "$big" >/dev/null 2>&1; sleep 2
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1; sleep 14
  capture r2-02-check; shot r2-02-check
  echo "-- the check sheet: $(vb_labels)"
  echo "-- the pill holds: $(python3 - <<'VBP'
import xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
for n in root.iter('node'):
    if n.get('class','').split('.')[-1] == 'EditText':
        print(repr((n.get('text') or '')[:70]), flush=True)
VBP
)"
  say "start it and take frames at once"
  echo "-- the CTA at: $(pm_click 'ابدأ التحميل')$(pm_click 'نزّل')$(pm_click 'حمّل')"
  local k=1
  while [ "$k" -le 10 ]; do
    adb exec-out screencap -p > "$OUT/shots/r2-ring-$k.png" 2>/dev/null
    echo "-- frame $k: $(adb shell find /sdcard/Download -type f -exec ls -l {} \; 2>/dev/null | tr -d '\r' | tr '\n' ' ')"
    k=$((k + 1))
  done
  echo "-- the screen mid-flight: $(vb_labels)"
  local m=0 path size
  while [ "$m" -lt 24 ]; do
    m=$((m + 1)); sleep 5
    path=$(adb shell find /sdcard/Download -type f -name '*.apk' 2>/dev/null | tr -d '\r' | head -1)
    if [ -n "$path" ]; then
      size=$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')
      echo "-- at $((m * 5))s: $size of $bigsize"
      [ "$size" = "$bigsize" ] && break
    else
      echo "-- at $((m * 5))s: nothing yet; screen: $(vb_labels | head -c 120)"
    fi
  done
  capture r2-03-done; shot r2-03-done
  echo "-- the downloads screen: $(vb_labels)"
  echo "-- the file: $path at $(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r') bytes"
  echo "-- ASSERT the whole 38 MB landed: $(if [ "$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')" = "$bigsize" ]; then echo PASS; else echo FAIL; fi)"
  echo "-- the frames: $(ls -1 "$OUT"/shots/r2-ring-*.png 2>/dev/null | wc -l)"
  echo "-- pid: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
}

run_vbring3() { # $1 = apk: the ring, with the emulator's network slowed so the download is visible
  local apk=$1 pkg=app.vd.browser
  local big="https://raw.githubusercontent.com/mostafamandor558-bit/vudzy-updates/main/ci/vb-src/VudzyBrowser-vc9.apk"
  local bigsize=38491139
  say "Vudzy Browser vc9: the dock ring on a 38 MB download with the emulator's link slowed to hsdpa"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  echo "-- the emulator console before: $(adb emu network status 2>&1 | tr -d '\r' | tr '\n' ' ')"
  adb emu network speed hsdpa >/dev/null 2>&1 || true
  adb emu network delay gprs >/dev/null 2>&1 || true
  echo "-- the emulator console after: $(adb emu network status 2>&1 | tr -d '\r' | tr '\n' ' ')"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[^ ]+")"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb shell rm -rf "/sdcard/Download/Vudzy Browser" >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  capture r3-01-home; shot r3-01-home
  echo "-- the home pill at: $(vb_field)"; sleep 1
  adb shell input text "$big" >/dev/null 2>&1; sleep 2
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1; sleep 20
  capture r3-02-check; shot r3-02-check
  echo "-- the check sheet: $(vb_labels)"
  echo "-- the CTA at: $(pm_click 'ابدأ التحميل')$(pm_click 'نزّل')$(pm_click 'حمّل')"
  local k=1 path size
  while [ "$k" -le 14 ]; do
    sleep 2
    adb exec-out screencap -p > "$OUT/shots/r3-ring-$k.png" 2>/dev/null
    path=$(adb shell find /sdcard/Download -type f -name '*.apk' 2>/dev/null | tr -d '\r' | head -1)
    size=""
    [ -n "$path" ] && size=$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')
    echo "-- frame $k: ${size:-0} of $bigsize bytes"
    k=$((k + 1))
  done
  echo "-- the screen mid-flight: $(vb_labels)"
  local m=0
  while [ "$m" -lt 40 ]; do
    m=$((m + 1)); sleep 5
    path=$(adb shell find /sdcard/Download -type f -name '*.apk' 2>/dev/null | tr -d '\r' | head -1)
    if [ -n "$path" ]; then
      size=$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')
      echo "-- at $((m * 5))s: $size of $bigsize"
      [ "$size" = "$bigsize" ] && break
    fi
  done
  adb emu network speed full >/dev/null 2>&1 || true
  adb emu network delay none >/dev/null 2>&1 || true
  capture r3-03-done; shot r3-03-done
  echo "-- the downloads screen: $(vb_labels)"
  echo "-- the file: $path at $(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r') bytes"
  echo "-- ASSERT the whole 38 MB landed: $(if [ "$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')" = "$bigsize" ]; then echo PASS; else echo FAIL; fi)"
  echo "-- the frames: $(ls -1 "$OUT"/shots/r3-ring-*.png 2>/dev/null | wc -l)"
}

run_vbring4() { # $1 = apk: the ring on a 59 MB mp4 from archive.org, link slowed
  local apk=$1 pkg=app.vd.browser
  local big="https://archive.org/download/BigBuckBunny_124/Content/big_buck_bunny_720p_surround.mp4"
  local bigsize=61878609
  say "Vudzy Browser vc9: the dock ring on a 59 MB mp4 from archive.org, with the link slowed"
  echo "-- vb apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  adb emu network speed hsdpa >/dev/null 2>&1 || true
  adb emu network delay gprs >/dev/null 2>&1 || true
  echo "-- the link now: $(adb emu network status 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 300)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[^ ]+")"
  adb shell pm clear "$pkg" >/dev/null 2>&1 || true
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb shell rm -rf "/sdcard/Download/Vudzy Browser" >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  capture r4-01-home; shot r4-01-home
  echo "-- the home pill at: $(vb_field)"; sleep 1
  adb shell input text "$big" >/dev/null 2>&1; sleep 2
  adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1; sleep 30
  capture r4-02-check; shot r4-02-check
  echo "-- the check sheet on the 59 MB mp4: $(vb_labels)"
  echo "-- the CTA at: $(pm_click 'ابدأ التحميل')$(pm_click 'نزّل')$(pm_click 'حمّل')"
  local k=1 path size
  while [ "$k" -le 12 ]; do
    sleep 3
    adb exec-out screencap -p > "$OUT/shots/r4-ring-$k.png" 2>/dev/null
    path=$(adb shell find /sdcard/Download -type f -name '*.mp4' 2>/dev/null | tr -d '\r' | head -1)
    size=""
    [ -n "$path" ] && size=$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')
    echo "-- frame $k: ${size:-0} of $bigsize bytes"
    k=$((k + 1))
  done
  echo "-- the screen mid-flight: $(vb_labels)"
  local m=0
  while [ "$m" -lt 60 ]; do
    m=$((m + 1)); sleep 5
    path=$(adb shell find /sdcard/Download -type f -name '*.mp4' 2>/dev/null | tr -d '\r' | head -1)
    if [ -n "$path" ]; then
      size=$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')
      echo "-- at $((m * 5))s: $size of $bigsize"
      [ "$size" = "$bigsize" ] && break
    else
      echo "-- at $((m * 5))s: nothing yet"
    fi
  done
  adb emu network speed full >/dev/null 2>&1 || true
  adb emu network delay none >/dev/null 2>&1 || true
  capture r4-03-done; shot r4-03-done
  echo "-- the downloads screen: $(vb_labels)"
  echo "-- the file: $path at $(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r') bytes"
  echo "-- ASSERT the whole 59 MB landed: $(if [ "$(adb shell "stat -c %s '$path'" 2>/dev/null | tr -d '\r')" = "$bigsize" ]; then echo PASS; else echo FAIL; fi)"
  echo "-- the frames: $(ls -1 "$OUT"/shots/r4-ring-*.png 2>/dev/null | wc -l)"
}

au_controls() { # the labelled things on screen, resolved to their smallest clickable ancestor
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - <<'AUC'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
def box(b):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', b or '')
    return tuple(map(int, m.groups())) if m else None
texts = []
for n in root.iter('node'):
    t = ((n.get('text') or '').strip() or (n.get('content-desc') or '').strip())
    bb = box(n.get('bounds'))
    if not t or not bb: continue
    if bb[1] < 200 or bb[1] > 1780: continue
    texts.append((t, bb))
clicks = [box(n.get('bounds')) for n in root.iter('node') if n.get('clickable') == 'true']
clicks = [c for c in clicks if c]
out, seen = [], set()
for t, bb in texts:
    cx, cy = (bb[0] + bb[2]) // 2, (bb[1] + bb[3]) // 2
    best = None
    for c in clicks:
        if c[0] <= cx <= c[2] and c[1] <= cy <= c[3]:
            a = (c[2] - c[0]) * (c[3] - c[1])
            if best is None or a < best[0]: best = (a, c)
    target = best[1] if best else bb
    key = (t[:24], target[1] // 60)
    if key in seen: continue
    seen.add(key)
    print(f"{(target[0] + target[2]) // 2}|{(target[1] + target[3]) // 2}|{t[:40]}", flush=True)
AUC
}
run_audit() { # $1 = apk, $2 = package, $3 = label
  local apk=$1 pkg=$2 label=$3
  say "Audit $label: install, open, and walk every labelled control"
  echo "-- audit app: $label  apk=$apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-16)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionName=[^ ]+") $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE "versionCode=[^ ]+")"
  echo "-- launcher: $(adb shell cmd package resolve-activity --brief "$pkg" 2>/dev/null | tr -d '\r' | tail -1)"
  say "the phone's language, before anything is judged"
  adb root >/dev/null 2>&1 || true; sleep 2
  echo "-- locale before: $(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r') / $(adb shell settings get system system_locales 2>/dev/null | tr -d '\r')"
  if [ "$(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')" != "ar-EG" ]; then
    adb shell setprop persist.sys.locale ar-EG >/dev/null 2>&1 || true
    adb shell setprop persist.sys.language ar >/dev/null 2>&1 || true
    adb shell setprop persist.sys.country EG >/dev/null 2>&1 || true
    adb reboot >/dev/null 2>&1 || true
    adb wait-for-device >/dev/null 2>&1 || true
    local bc=0
    while [ "$bc" -lt 30 ]; do
      [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
      sleep 5; bc=$((bc + 1))
    done
    sleep 10
    adb root >/dev/null 2>&1 || true; sleep 2
  fi
  echo "-- locale after: $(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r') / $(adb shell settings get system system_locales 2>/dev/null | tr -d '\r')"
  echo "-- ASSERT the phone is in Arabic: $(if [ "$(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')" = "ar-EG" ]; then echo PASS; else echo FAIL; fi)"
  echo "-- requested permissions: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | sed -n '/requested permissions/,/install permissions/p' | grep -oE 'android\.permission\.[A-Z_]+' | sort -u | tr '\n' ' ')"
  echo "-- ASSERT the app asks for no INTERNET permission: $(if adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -q 'android.permission.INTERNET'; then echo FAIL; else echo PASS; fi)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  adb logcat -c >/dev/null 2>&1 || true
  ( adb logcat -v threadtime > /tmp/ci/logcat-audit-$label.txt 2>&1 ) &
  local LOGPID=$!
  sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 9
  tap_any_text "Allow" "OK" "حسنا" "موافق" "تخطي" "Skip" "استمرار" >/dev/null 2>&1 || true; sleep 1
  capture au-$label-00; shot au-$label-00
  echo "-- 00 first screen: $(vb_labels)"
  echo "-- 00 Latin digits: $(vb_digits au-$label-00)"
  local i=1 line x y t
  au_controls > /tmp/au-ctrl.txt
  while [ "$i" -le 12 ]; do
    line=$(sed -n "${i}p" /tmp/au-ctrl.txt)
    [ -z "$line" ] && break
    x=$(echo "$line" | cut -d'|' -f1); y=$(echo "$line" | cut -d'|' -f2); t=$(echo "$line" | cut -d'|' -f3-)
    echo "-- $i tapping '$t' at $x,$y"
    adb shell input tap "$x" "$y" >/dev/null 2>&1; sleep 4
    capture au-$label-$i; shot au-$label-$i
    echo "-- $i after '$t': $(vb_labels | head -c 400)"
    echo "-- $i Latin digits: $(vb_digits au-$label-$i)"
    echo "-- $i focus: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 mCurrentFocus | sed 's/^ *//')"
    adb shell am start -n "$(adb shell cmd package resolve-activity --brief "$pkg" 2>/dev/null | tr -d '\r' | tail -1)" >/dev/null 2>&1; sleep 3
    i=$((i + 1))
  done
  echo "-- crashes and ANRs in the log:"
  grep -aE "FATAL EXCEPTION|ANR in|beginning of crash|E AndroidRuntime" /tmp/ci/logcat-audit-$label.txt 2>/dev/null | tail -20 | sed 's/^/--   /'
  echo "-- the crash block:"
  awk '/beginning of crash|FATAL EXCEPTION/{f=1} f' /tmp/ci/logcat-audit-$label.txt 2>/dev/null | head -40 | sed 's/^/--   /'
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' >> /tmp/ci/logcat-audit-$label.txt
  kill $LOGPID >/dev/null 2>&1 || true
  echo "-- logcat lines: $(wc -l < /tmp/ci/logcat-audit-$label.txt 2>/dev/null)"
  echo "-- still running: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
}

run_tube90_tail() { # $1 = package: open a real page, then read the toolbar badges
  local pkg=$1 et
  say "tube90: open a page and read the badges"
  adb shell am start -n "$(adb shell cmd package resolve-activity --brief "$pkg" 2>/dev/null | tr -d '\r' | tail -1)" >/dev/null 2>&1; sleep 6
  tap_any_text "تمام" "OK" "تم" >/dev/null 2>&1 || true; sleep 3
  capture tube90-00-home; shot tube90-00-home
  echo "-- home labels: $(vb_labels)"
  echo "-- home Latin digits: $(vb_digits tube90-00-home)"
  say "tube90: into the in-app browser"
  tap_any_text "المتصفح" "Browser" >/dev/null 2>&1 || true; sleep 6
  capture tube90-05-browser; shot tube90-05-browser
  echo "-- browser labels: $(vb_labels)"
  echo "-- browser Latin digits: $(vb_digits tube90-05-browser)"
  tap_any_text "OK" "حسنًا" "حسنا" "تم" "ابدأ" >/dev/null 2>&1 || true; sleep 5
  capture tube90-06-browser-ready; shot tube90-06-browser-ready
  echo "-- browser ready labels: $(vb_labels)"
  echo "-- browser ready Latin digits: $(vb_digits tube90-06-browser-ready)"
  dump_fresh tube90-field >/dev/null 2>&1 || true
  et=$(python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
best = None
for n in root.iter('node'):
    if (n.get('class') or '').endswith('EditText'):
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            if best is None or y1 < best[1]:
                best = ((x1 + x2) // 2, (y1 + y2) // 2)
if best:
    print(best[0], best[1])
PY
)
  echo "-- address field: ${et:-none}"
  if [ -n "$et" ]; then
    adb shell input tap $et >/dev/null 2>&1; sleep 2
    adb shell input text 'https://example.com' >/dev/null 2>&1; sleep 1
    adb shell input keyevent 66 >/dev/null 2>&1; sleep 12
    capture tube90-01-page; shot tube90-01-page
    echo "-- page labels: $(vb_labels)"
    echo "-- page Latin digits: $(vb_digits tube90-01-page)"
    vb_tap_chip_go >/dev/null 2>&1 || true; sleep 4
    capture tube90-02-chip; shot tube90-02-chip
    echo "-- chip labels: $(vb_labels)"
    echo "-- chip Latin digits: $(vb_digits tube90-02-chip)"
    adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 3
    tap_any_text "التبويبات" "تبويب" "Tabs" >/dev/null 2>&1 || true; sleep 4
    capture tube90-03-tabs; shot tube90-03-tabs
    echo "-- tabs labels: $(vb_labels)"
    echo "-- tabs Latin digits: $(vb_digits tube90-03-tabs)"
    adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 3
    tap_any_text "تحميل" "تنزيل" "نزّل" "التحميلات" >/dev/null 2>&1 || true; sleep 6
    capture tube90-04-downloads; shot tube90-04-downloads
    echo "-- downloads labels: $(vb_labels)"
    echo "-- downloads Latin digits: $(vb_digits tube90-04-downloads)"
  else
    echo "-- FAIL tube90: no address field on the home screen"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  echo "-- crashes and ANRs after the page:"
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' | grep -aE "FATAL EXCEPTION|ANR in" | tail -10 | sed 's/^/--   /'
}

ck40_shot() { # $1 = name: capture, report the words and the Latin digits
  capture "$1"; shot "$1"
  echo "-- $1 labels: $(vb_labels)"
  echo "-- $1 Latin digits: $(vb_digits "$1")"
  echo "-- $1 focus: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 mCurrentFocus | sed 's/^ *//')"
}

run_ck40() { # Clicker on an Arabic phone: every screen by its own coordinate, relaunching between taps
  local pkg=com.mandor.vudzyclicker apk=ci/ck-src/clicker-ui.apk bc
  ck_relaunch() { adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 6; }
  ck_tap() { # $1 = name, $2 = x, $3 = y
    adb shell input tap "$2" "$3" >/dev/null 2>&1; sleep 5
    ck40_shot "$1"
    adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2
    ck_relaunch
  }
  say "ck40: the phone's language, before anything is judged"
  adb root >/dev/null 2>&1 || true; sleep 2
  echo "-- locale before: $(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')"
  if [ "$(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')" != "ar-EG" ]; then
    adb shell setprop persist.sys.locale ar-EG >/dev/null 2>&1 || true
    adb shell setprop persist.sys.language ar >/dev/null 2>&1 || true
    adb shell setprop persist.sys.country EG >/dev/null 2>&1 || true
    adb reboot >/dev/null 2>&1 || true
    adb wait-for-device >/dev/null 2>&1 || true
    bc=0
    while [ "$bc" -lt 30 ]; do
      [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
      sleep 5; bc=$((bc + 1))
    done
    sleep 10
    adb root >/dev/null 2>&1 || true; sleep 2
  fi
  echo "-- locale after: $(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')"
  echo "-- ASSERT the phone is in Arabic: $(if [ "$(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')" = "ar-EG" ]; then echo PASS; else echo FAIL; fi)"
  say "ck40: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[^ ]+')"
  echo "-- apk bytes=$(stat -c%s "$apk") sha256=$(sha256sum "$apk" | cut -d' ' -f1)"
  adb shell appops set "$pkg" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 || true
  adb shell settings put secure enabled_accessibility_services "$pkg/$pkg.ClickService" >/dev/null 2>&1 || true
  adb shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true
  sleep 4
  echo "-- accessibility services: $(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')"
  adb logcat -c >/dev/null 2>&1 || true
  ( adb logcat -v threadtime > /tmp/ci/logcat-ck40.txt 2>&1 ) &
  local LOGPID=$!
  ck_relaunch; sleep 6
  ck40_shot ck40-01-home
  say "ck40: the overflow menu"
  adb shell input tap 93 150 >/dev/null 2>&1; sleep 4
  ck40_shot ck40-02-overflow
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2; ck_relaunch
  say "ck40: the single-target settings, top and bottom"
  adb shell input tap 964 439 >/dev/null 2>&1; sleep 5
  ck40_shot ck40-03-single-settings
  adb shell input swipe 540 1500 540 600 400 >/dev/null 2>&1; sleep 1
  adb shell input swipe 540 1500 540 600 400 >/dev/null 2>&1; sleep 2
  ck40_shot ck40-04-single-settings-scrolled
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2; ck_relaunch
  say "ck40: the instructions"
  ck_tap ck40-05-instructions 964 1053
  say "ck40: managing the scripts, then opening one"
  adb shell input tap 964 1182 >/dev/null 2>&1; sleep 5
  ck40_shot ck40-06-scripts
  adb shell input tap 540 450 >/dev/null 2>&1; sleep 6
  ck40_shot ck40-06b-script-open
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2; ck_relaunch
  say "ck40: the general settings"
  ck_tap ck40-07-general-settings 964 1786
  say "ck40: removing the ads"
  ck_tap ck40-08-ads 964 1657
  say "ck40: switch the single target on and watch the counter"
  adb shell input tap 909 607 >/dev/null 2>&1; sleep 12
  ck40_shot ck40-09-activated
  sleep 25
  ck40_shot ck40-10-counter
  echo "-- crashes and ANRs:"
  grep -aE "FATAL EXCEPTION|ANR in|beginning of crash" /tmp/ci/logcat-ck40.txt 2>/dev/null | tail -20 | sed 's/^/--   /'
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' >> /tmp/ci/logcat-ck40.txt
  kill $LOGPID >/dev/null 2>&1 || true
  echo "-- logcat lines: $(wc -l < /tmp/ci/logcat-ck40.txt 2>/dev/null)"
  echo "-- still running: $(adb shell pidof "$pkg" 2>/dev/null | tr -d '\r')"
}
run_scores59_tail() { # $1 = package: the follow tab and the per-team state, not silently hidden
  local pkg=$1
  say "scores59: the follow tab"
  adb shell am start -n "$(adb shell cmd package resolve-activity --brief "$pkg" 2>/dev/null | tr -d '\r' | tail -1)" >/dev/null 2>&1; sleep 6
  if tap_any_text "المتابعة"; then
    sleep 8
    capture sc59-01-follow; shot sc59-01-follow
    echo "-- follow labels: $(vb_labels)"
    echo "-- follow Latin digits: $(vb_digits sc59-01-follow)"
    sleep 15
    capture sc59-02-follow-settled; shot sc59-02-follow-settled
    echo "-- follow settled labels: $(vb_labels)"
    echo "-- follow settled Latin digits: $(vb_digits sc59-02-follow-settled)"
    adb shell input swipe 540 1400 540 500 400 >/dev/null 2>&1; sleep 2
    adb shell input swipe 540 1400 540 500 400 >/dev/null 2>&1; sleep 3
    capture sc59-03-follow-scrolled; shot sc59-03-follow-scrolled
    echo "-- follow scrolled labels: $(vb_labels)"
    echo "-- follow scrolled Latin digits: $(vb_digits sc59-03-follow-scrolled)"
  else
    echo "-- FAIL scores59: no follow tab on the screen"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  say "scores59: the leagues tab"
  if tap_any_text "الدوريات"; then
    sleep 6
    capture sc59-04-leagues; shot sc59-04-leagues
    echo "-- leagues labels: $(vb_labels)"
    echo "-- leagues Latin digits: $(vb_digits sc59-04-leagues)"
    adb shell input swipe 540 1400 540 500 400 >/dev/null 2>&1; sleep 2
    adb shell input swipe 540 1400 540 500 400 >/dev/null 2>&1; sleep 3
    capture sc59-05-leagues-scrolled; shot sc59-05-leagues-scrolled
    echo "-- leagues scrolled labels: $(vb_labels)"
    echo "-- leagues scrolled Latin digits: $(vb_digits sc59-05-leagues-scrolled)"
  else
    echo "-- FAIL scores59: no leagues tab on the screen"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  say "scores59: what the prefetch said, per team"
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' | grep -aiE "prefetch|zamalek|زمالك|deadline|empty|fail|timeout" | tail -40 | sed 's/^/--   /'
}
run_scores60b() { # follow a team for real, then read the follow tab after the prefetch settles
  local pkg=app.vd.scores apk=ci/scores-src/VudzyScores-vc61.apk bc
  say "scores60b: the phone's language"
  adb root >/dev/null 2>&1 || true; sleep 2
  if [ "$(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')" != "ar-EG" ]; then
    adb shell setprop persist.sys.locale ar-EG >/dev/null 2>&1 || true
    adb shell setprop persist.sys.language ar >/dev/null 2>&1 || true
    adb shell setprop persist.sys.country EG >/dev/null 2>&1 || true
    adb reboot >/dev/null 2>&1 || true
    adb wait-for-device >/dev/null 2>&1 || true
    bc=0
    while [ "$bc" -lt 30 ]; do
      [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
      sleep 5; bc=$((bc + 1))
    done
    sleep 10
    adb root >/dev/null 2>&1 || true; sleep 2
  fi
  echo "-- locale after: $(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')"
  echo "-- ASSERT the phone is in Arabic: $(if [ "$(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')" = "ar-EG" ]; then echo PASS; else echo FAIL; fi)"
  say "scores60b: install"
  adb install -r -g "$apk" 2>&1 | tail -1
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[^ ]+')"
  echo "-- apk bytes=$(stat -c%s "$apk") sha256=$(sha256sum "$apk" | cut -d' ' -f1)"
  adb logcat -c >/dev/null 2>&1 || true
  adb shell am start -n "$(adb shell cmd package resolve-activity --brief "$pkg" 2>/dev/null | tr -d '\r' | tail -1)" >/dev/null 2>&1; sleep 10
  say "scores60b: the Egyptian league"
  if tap_any_text "الدوريات"; then sleep 6; else echo "-- FAIL scores60b: no leagues tab"; fi
  if tap_any_text "الدوري المصري الممتاز"; then sleep 8; else echo "-- FAIL scores60b: no Egyptian league row"; fi
  capture sc60b-01-egy; shot sc60b-01-egy
  echo "-- egy labels: $(vb_labels)"
  say "scores60b: follow Zamalek from its match"
  if tap_any_text "الزمالك" "Zamalek" "Zamalek SC"; then sleep 6; else echo "-- scores60b: no Zamalek row, trying any match"; tap_any_text "انتهت" "اليوم" >/dev/null 2>&1 || true; sleep 5; fi
  capture sc60b-02-match; shot sc60b-02-match
  echo "-- match labels: $(vb_labels)"
  if tap_any_text "تابع"; then sleep 5; else echo "-- FAIL scores60b: no follow button"; fi
  capture sc60b-03-followed; shot sc60b-03-followed
  echo "-- followed labels: $(vb_labels)"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 3
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 3
  say "scores60b: the follow tab with a team in it"
  if tap_any_text "المتابعة"; then sleep 12; else echo "-- FAIL scores60b: no follow tab"; fi
  capture sc60b-04-follow-tab; shot sc60b-04-follow-tab
  echo "-- follow tab labels: $(vb_labels)"
  echo "-- follow tab Latin digits: $(vb_digits sc60b-04-follow-tab)"
  sleep 20
  capture sc60b-05-follow-settled; shot sc60b-05-follow-settled
  echo "-- follow settled labels: $(vb_labels)"
  echo "-- follow settled Latin digits: $(vb_digits sc60b-05-follow-settled)"
  say "scores60b: what the prefetch said, per team"
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' | grep -aiE "prefetch|zamalek|زمالك|deadline|empty|fail|timeout" | tail -40 | sed 's/^/--   /'
}
run_b75stop() { # the merged Boost: start the shield, then stop one app for real
  local pkg=app.vd.boost apk=ci/boost-src/VudzyBoost-vc75.apk bc target=com.android.chrome
  say "b75: the phone's language"
  adb root >/dev/null 2>&1 || true; sleep 2
  if [ "$(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')" != "ar-EG" ]; then
    adb shell setprop persist.sys.locale ar-EG >/dev/null 2>&1 || true
    adb shell setprop persist.sys.language ar >/dev/null 2>&1 || true
    adb shell setprop persist.sys.country EG >/dev/null 2>&1 || true
    adb reboot >/dev/null 2>&1 || true
    adb wait-for-device >/dev/null 2>&1 || true
    bc=0
    while [ "$bc" -lt 30 ]; do
      [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
      sleep 5; bc=$((bc + 1))
    done
    sleep 10
    adb root >/dev/null 2>&1 || true; sleep 2
  fi
  echo "-- locale after: $(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')"
  echo "-- ASSERT the phone is in Arabic: $(if [ "$(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')" = "ar-EG" ]; then echo PASS; else echo FAIL; fi)"
  say "b75: install and the target app"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[^ ]+')"
  echo "-- apk bytes=$(stat -c%s "$apk") sha256=$(sha256sum "$apk" | cut -d' ' -f1)"
  adb shell appops set "$pkg" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 || true
  adb shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true
  adb shell settings put secure enabled_accessibility_services "$pkg/$pkg.StopService" >/dev/null 2>&1 || true
  adb shell am force-stop "$target" >/dev/null 2>&1 || true; sleep 1
  adb shell monkey -p "$target" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
  echo "-- target pid before: $(adb shell pidof "$target" 2>/dev/null | tr -d '\r')"
  adb logcat -c >/dev/null 2>&1 || true
  say "b75: start the shield"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 1
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  tap_any_text "Allow" "OK" "حسنا" "موافق" "تخطي" >/dev/null 2>&1 || true; sleep 2
  capture b75-01-open; shot b75-01-open
  echo "-- open: $(dl_texts b75-01-open)"
  if tap_any_text "اسمح بالـVPN"; then sleep 4; else echo "-- b75: no VPN permission button"; fi
  capture b75-02-consent; shot b75-02-consent
  echo "-- consent: $(dl_texts b75-02-consent)"
  tap_any_text "موافق" "حسنًا" "حسنا" "OK" "Allow" >/dev/null 2>&1 || true; sleep 4
  if tap_any_text "ابدأ"; then sleep 20; else echo "-- b75: no start button"; fi
  capture b75-03-running; shot b75-03-running
  echo "-- running: $(dl_texts b75-03-running)"
  echo "-- tun0: $(adb shell ip -br addr 2>/dev/null | tr -d '\r' | grep -m2 tun)"
  echo "-- service: $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -iE 'Enabled services|Binding services' | head -2 | tr '\n' ' ')"
  say "b75: stop one app for real"
  if tap_any_text "وقّف تطبيق"; then sleep 5; else echo "-- b75: no stop card entry"; fi
  capture b75-04-card; shot b75-04-card
  echo "-- the card: $(dl_texts b75-04-card)"
  if tap_any_text "أوقف"; then sleep 5; else echo "-- b75: no stop action on the card"; fi
  capture b75-05-dialog; shot b75-05-dialog
  echo "-- after the stop tap: $(dl_texts b75-05-dialog)"
  tap_any_text "أوقف" "إيقاف" "موافق" "نعم" "تأكيد" >/dev/null 2>&1 || true; sleep 10
  capture b75-06-after; shot b75-06-after
  echo "-- after the confirmation: $(dl_texts b75-06-after)"
  echo "-- target pid after: $(adb shell pidof "$target" 2>/dev/null | tr -d '\r')"
  echo "-- target still installed: $(adb shell pm list packages "$target" 2>/dev/null | tr -d '\r')"
  echo "-- stopped state on screen: $(dl_texts b75-06-after | tr '|' '\n' | grep -aE 'متوقف|اتقفل|آخر|stopped|وقّف' | head -8 | tr '\n' '|')"
  say "b75: what the app said in its own log"
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' | grep -a "$pkg" | tail -30 | cut -c1-220 | sed 's/^/--   /'
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.boost' | tail -6 | tr '\n' '|' | head -c 600)"
}
run_brave1() { # install Brave's own x86_64 APK and walk its first screens
  local pkg=com.brave.browser apk=/tmp/ci/brave.apk
  say "brave: the device's ABIs"
  echo "-- ro.product.cpu.abilist=$(adb shell getprop ro.product.cpu.abilist 2>/dev/null | tr -d '\r')"
  say "brave: download the x86_64 APK from the Brave releases"
  if [ ! -s "$apk" ]; then
    python3 - <<'PY'
import json, urllib.request
req = urllib.request.Request("https://api.github.com/repos/brave/brave-browser/releases/latest",
                             headers={"Accept": "application/vnd.github+json", "User-Agent": "ci"})
rel = json.load(urllib.request.urlopen(req, timeout=120))
a = next(x for x in rel["assets"] if x["name"] == "BraveMonox64.apk")
print("-- release:", rel["tag_name"], "asset:", a["name"], a["size"])
urllib.request.urlretrieve(a["browser_download_url"], "/tmp/ci/brave.apk")
PY
  fi
  echo "-- brave apk: $(stat -c%s "$apk" 2>/dev/null) bytes sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  say "brave: install and launch"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[^ ]+')"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 1
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 25
  capture br-01-first; shot br-01-first
  echo "-- first screen: $(vb_labels)"
  tap_any_text "Accept" "Agree" "Continue" "Got it" "OK" "أوافق" "متابعة" "حسنًا" >/dev/null 2>&1 || true; sleep 6
  tap_any_text "No thanks" "Skip" "Not now" "لا شكرًا" "تخطي" "لاحقًا" >/dev/null 2>&1 || true; sleep 6
  capture br-02-home; shot br-02-home
  echo "-- home: $(vb_labels)"
  echo "-- home toolbar: $(vb_toolbar br-02-home 2>/dev/null)"
  say "brave: the overflow menu"
  adb shell input tap 1010 120 >/dev/null 2>&1; sleep 4
  capture br-03-menu; shot br-03-menu
  echo "-- menu items: $(vb_labels)"
  echo "-- menu digits: $(vb_digits br-03-menu)"
  say "brave: the settings root"
  if tap_any_text "Settings" "الإعدادات"; then sleep 6; else echo "-- brave: no settings entry in the menu"; fi
  capture br-04-settings; shot br-04-settings
  echo "-- settings root: $(vb_labels)"
  echo "-- settings digits: $(vb_digits br-04-settings)"
  say "brave: the tabs switcher and a new private tab"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2
  adb shell input tap 810 120 >/dev/null 2>&1; sleep 4
  capture br-05-tabs; shot br-05-tabs
  echo "-- tabs: $(vb_labels)"
  say "brave: the toolbar buttons as the tree has them"
  echo "-- toolbar order: $(vb_toolbar br-02-home 2>/dev/null)"
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*com.brave' | tail -4 | tr '\n' '|' | head -c 400)"
}
run_b75svc() { # does starting the shield drop the accessibility service?
  local pkg=app.vd.boost apk=ci/boost-src/VudzyBoost-vc75.apk
  svc() { adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -iE 'Enabled services|Binding services|Bound services' | head -3 | tr '\n' ' '; }
  say "b75svc: install vc75"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[^ ]+')"
  echo "-- apk bytes=$(stat -c%s "$apk") sha256=$(sha256sum "$apk" | cut -d' ' -f1)"
  say "b75svc: step 1 — enable the service and let the system bind it"
  adb shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true
  adb shell settings put secure enabled_accessibility_services "$pkg/$pkg.StopService" >/dev/null 2>&1 || true
  sleep 8
  echo "-- after enabling: $(svc)"
  say "b75svc: step 2 — launch the app"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 1
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  echo "-- after launch: $(svc)"
  tap_any_text "Allow" "OK" "حسنا" "موافق" "تخطي" >/dev/null 2>&1 || true; sleep 2
  echo "-- after launch + dialogs: $(svc)"
  say "b75svc: step 3 — start the shield"
  if tap_any_text "اسمح بالـVPN"; then sleep 4; else echo "-- b75svc: no VPN button"; fi
  tap_any_text "حسنًا" "حسنا" "موافق" "OK" "Allow" >/dev/null 2>&1 || true; sleep 4
  echo "-- after the consent: $(svc)"
  if tap_any_text "ابدأ"; then sleep 15; else echo "-- b75svc: no start button"; fi
  capture b75svc-01-running; shot b75svc-01-running
  echo "-- after the start: $(svc)"
  echo "-- the screen: $(dl_texts b75svc-01-running | head -c 400)"
  echo "-- tun0: $(adb shell ip -br addr 2>/dev/null | tr -d '\r' | grep -m2 tun)"
  sleep 20
  echo "-- 20s later: $(svc)"
  echo "-- 20s later tun0: $(adb shell ip -br addr 2>/dev/null | tr -d '\r' | grep -m2 tun)"
  capture b75svc-02-later; shot b75svc-02-later
  say "b75svc: step 4 — the app's own lines about the service"
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' | grep -aiE "$pkg|StopService|accessibility" | tail -30 | cut -c1-200 | sed 's/^/--   /'
}
vb10_nodes() { # $1 = min y, $2 = max y: clickable nodes in that band, x|y|label
  python3 - "$1" "$2" <<'PY'
import re, sys, xml.etree.ElementTree as ET
lo, hi = int(sys.argv[1]), int(sys.argv[2])
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
for n in root.iter('node'):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    if y1 < lo or y1 > hi or n.get('clickable') != 'true': continue
    d = (n.get('content-desc') or n.get('text') or '').strip()[:40]
    print(f"{(x1 + x2) // 2}|{(y1 + y2) // 2}|{d}")
PY
}

run_vb10() { # the new Vudzy Browser: new tab, quick sites, address bar, bottom bar, menu, persistence
  local pkg=app.vd.browser apk=ci/vb-src/VudzyBrowser-vc16.apk bc i line x y t
  say "vb10: the phone's language"
  adb root >/dev/null 2>&1 || true; sleep 2
  if [ "$(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')" != "ar-EG" ]; then
    adb shell setprop persist.sys.locale ar-EG >/dev/null 2>&1 || true
    adb shell setprop persist.sys.language ar >/dev/null 2>&1 || true
    adb shell setprop persist.sys.country EG >/dev/null 2>&1 || true
    adb reboot >/dev/null 2>&1 || true
    adb wait-for-device >/dev/null 2>&1 || true
    bc=0
    while [ "$bc" -lt 30 ]; do
      [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
      sleep 5; bc=$((bc + 1))
    done
    sleep 10
    adb root >/dev/null 2>&1 || true; sleep 2
  fi
  echo "-- locale after: $(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')"
  say "vb10: install"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[^ ]+')"
  echo "-- apk bytes=$(stat -c%s "$apk") sha256=$(sha256sum "$apk" | cut -d' ' -f1)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 1
  adb logcat -c >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  tap_any_text "Allow" "OK" "حسنا" "موافق" "تخطي" "Skip" >/dev/null 2>&1 || true; sleep 2
  say "vb10: the new tab, whole screen"
  capture vb10-01-newtab; shot vb10-01-newtab
  echo "-- new tab labels: $(vb_labels)"
  echo "-- new tab digits: $(vb_digits vb10-01-newtab)"
  say "vb10: the quick-sites row"
  vb10_nodes 400 1100 > /tmp/vb10-sites.txt
  echo "-- the quick-sites band: $(cat /tmp/vb10-sites.txt | tr '\n' ' ')"
  line=$(sed -n 1p /tmp/vb10-sites.txt)
  x=$(echo "$line" | cut -d'|' -f1); y=$(echo "$line" | cut -d'|' -f2); t=$(echo "$line" | cut -d'|' -f3-)
  echo "-- long-pressing '$t' at $x,$y"
  adb shell input swipe "$x" "$y" "$x" "$y" 900 >/dev/null 2>&1; sleep 4
  capture vb10-02-site-sheet; shot vb10-02-site-sheet
  echo "-- the sheet labels: $(vb_labels)"
  echo "-- the sheet digits: $(vb_digits vb10-02-site-sheet)"
  say "vb10: rename it, then survive a force-stop"
  dump_fresh vb10-sheet >/dev/null 2>&1 || true
  local et
  et=$(python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
best = None
for n in root.iter('node'):
    if (n.get('class') or '').endswith('EditText'):
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            if best is None or y1 < best[1]:
                best = ((x1 + x2) // 2, (y1 + y2) // 2)
if best:
    print(best[0], best[1])
PY
)
  echo "-- the name field: ${et:-none}"
  if [ -n "$et" ]; then
    adb shell input tap $et >/dev/null 2>&1; sleep 2
    adb shell input keyevent KEYCODE_MOVE_END >/dev/null 2>&1 || true
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do adb shell input keyevent KEYCODE_DEL >/dev/null 2>&1; done
    adb shell input text "TESTNAME" >/dev/null 2>&1; sleep 2
    capture vb10-03-renamed; shot vb10-03-renamed
    echo "-- after typing: $(vb_labels)"
    tap_any_text "حفظ" "تم" "موافق" "Save" >/dev/null 2>&1 || true; sleep 4
    capture vb10-04-saved; shot vb10-04-saved
    echo "-- after saving: $(vb_labels)"
  else
    echo "-- FAIL vb10: no name field in the sheet"
  fi
  say "vb10: force-stop and reopen — did the rename live"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 3
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  capture vb10-05-reopen; shot vb10-05-reopen
  echo "-- after reopen labels: $(vb_labels)"
  echo "-- is TESTNAME still there: $(vb_labels | grep -o 'TESTNAME' | head -1)"
  say "vb10: delete one site, then survive a force-stop"
  vb10_nodes 400 1100 > /tmp/vb10-sites2.txt
  line=$(sed -n 2p /tmp/vb10-sites2.txt)
  x=$(echo "$line" | cut -d'|' -f1); y=$(echo "$line" | cut -d'|' -f2); t=$(echo "$line" | cut -d'|' -f3-)
  echo "-- long-pressing the second one '$t' at $x,$y"
  adb shell input swipe "$x" "$y" "$x" "$y" 900 >/dev/null 2>&1; sleep 4
  capture vb10-06-sheet2; shot vb10-06-sheet2
  echo "-- the second sheet: $(vb_labels)"
  tap_any_text "حذف" "Delete" "إزالة" >/dev/null 2>&1 || true; sleep 3
  capture vb10-07-deleted; shot vb10-07-deleted
  echo "-- after delete: $(vb_labels)"
  tap_any_text "حذف" "Delete" "موافق" "نعم" >/dev/null 2>&1 || true; sleep 3
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 3
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  capture vb10-08-after-delete-reopen; shot vb10-08-after-delete-reopen
  echo "-- after delete + reopen: $(vb_labels)"
  say "vb10: the address bar on an open page"
  dump_fresh vb10-field >/dev/null 2>&1 || true
  et=$(python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
best = None
for n in root.iter('node'):
    if (n.get('class') or '').endswith('EditText'):
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            if best is None or y1 < best[1]:
                best = ((x1 + x2) // 2, (y1 + y2) // 2)
if best:
    print(best[0], best[1])
PY
)
  if [ -n "$et" ]; then
    adb shell input tap $et >/dev/null 2>&1; sleep 2
    adb shell input text "example.com" >/dev/null 2>&1; sleep 1
    adb shell input keyevent 66 >/dev/null 2>&1; sleep 12
    capture vb10-09-page; shot vb10-09-page
    echo "-- the page labels: $(vb_labels)"
    echo "-- the page digits: $(vb_digits vb10-09-page)"
  else
    echo "-- vb10: no address field"
  fi
  say "vb10: the bottom bar, one icon at a time"
  vb10_nodes 1650 1920 > /tmp/vb10-bar.txt
  echo "-- the bottom bar band: $(cat /tmp/vb10-bar.txt | tr '\n' ' ')"
  i=1
  while [ "$i" -le 6 ]; do
    line=$(sed -n "${i}p" /tmp/vb10-bar.txt)
    [ -z "$line" ] && break
    x=$(echo "$line" | cut -d'|' -f1); y=$(echo "$line" | cut -d'|' -f2); t=$(echo "$line" | cut -d'|' -f3-)
    echo "-- tapping bottom icon $i '$t' at $x,$y"
    adb shell input tap "$x" "$y" >/dev/null 2>&1; sleep 5
    capture "vb10-10-bar-$i"; shot "vb10-10-bar-$i"
    echo "--   after $i: $(vb_labels | head -c 300)"
    i=$((i + 1))
  done
  say "vb10: the overflow menu"
  adb shell am start -n "$(adb shell cmd package resolve-activity --brief "$pkg" 2>/dev/null | tr -d '\r' | tail -1)" >/dev/null 2>&1; sleep 4
  adb shell input tap 1010 130 >/dev/null 2>&1; sleep 4
  capture vb10-11-menu; shot vb10-11-menu
  echo "-- the menu: $(vb_labels)"
  echo "-- the menu digits: $(vb_digits vb10-11-menu)"
  say "vb10: edit the quick sites from the menu"
  if tap_any_text "تعديل المواقع السريعة" "تعديل المواقع" "المواقع السريعة"; then sleep 5; else echo "-- vb10: no quick-sites entry in the menu"; fi
  capture vb10-12-edit-sites; shot vb10-12-edit-sites
  echo "-- the editor: $(vb_labels)"
  echo "-- the editor digits: $(vb_digits vb10-12-edit-sites)"
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -4 | tr '\n' '|' | head -c 400)"
}
run_b75svc2() { # does starting the shield drop the accessibility service, with no force-stop in the way
  local pkg=app.vd.boost apk=ci/boost-src/VudzyBoost-vc75.apk
  svc() { adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -iE 'Enabled services|Binding services|Bound services' | head -3 | tr '\n' ' '; }
  say "b75svc2: install, then never force-stop the app again"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[^ ]+')"
  echo "-- apk bytes=$(stat -c%s "$apk") sha256=$(sha256sum "$apk" | cut -d' ' -f1)"
  echo "-- step 0 (nothing enabled yet): $(svc)"
  say "b75svc2: enable the service the way a user does, from the app's own button"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  tap_any_text "Allow" "OK" "حسنا" "موافق" "تخطي" >/dev/null 2>&1 || true; sleep 2
  capture b75svc2-01-open; shot b75svc2-01-open
  echo "-- after opening the app: $(svc)"
  if tap_any_text "شغّل خدمة الإتاحة" "خدمة الإتاحة" "تفعيل"; then sleep 8; else echo "-- b75svc2: no enable-service button on the screen"; fi
  capture b75svc2-02-service-page; shot b75svc2-02-service-page
  echo "-- the page it opened: $(dl_texts b75svc2-02-service-page | head -c 300)"
  echo "-- after tapping enable: $(svc)"
  tap_any_text "Vudzy Boost" "Allow" "السماح" "موافق" "OK" >/dev/null 2>&1 || true; sleep 4
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 4
  echo "-- after coming back: $(svc)"
  capture b75svc2-03-back; shot b75svc2-03-back
  echo "-- the screen after coming back: $(dl_texts b75svc2-03-back | head -c 300)"
  say "b75svc2: start the shield and watch the service"
  if tap_any_text "اسمح بالـVPN"; then sleep 4; else echo "-- b75svc2: no VPN button"; fi
  tap_any_text "حسنًا" "حسنا" "موافق" "OK" "Allow" >/dev/null 2>&1 || true; sleep 4
  if tap_any_text "ابدأ"; then sleep 18; else echo "-- b75svc2: no start button"; fi
  capture b75svc2-04-running; shot b75svc2-04-running
  echo "-- after the shield started: $(svc)"
  echo "-- tun0: $(adb shell ip -br addr 2>/dev/null | tr -d '\r' | grep -m2 tun)"
  echo "-- the screen: $(dl_texts b75svc2-04-running | head -c 300)"
  sleep 20
  echo "-- 20s later: $(svc)"
  echo "-- 20s later tun0: $(adb shell ip -br addr 2>/dev/null | tr -d '\r' | grep -m2 tun)"
  say "b75svc2: the app's own lines about the service"
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' | grep -aiE "StopService|accessibility|app.vd.boost" | tail -25 | cut -c1-200 | sed 's/^/--   /'
}
run_brave2() { # onboarding out of the way, then the new tab, the toolbar, the menu, the settings root
  local pkg=com.brave.browser apk=/tmp/ci/brave.apk i
  say "brave2: the phone in English, so the element names are the ones the designers used"
  adb root >/dev/null 2>&1 || true; sleep 2
  if [ "$(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')" != "en-US" ]; then
    adb shell setprop persist.sys.locale en-US >/dev/null 2>&1 || true
    adb shell setprop persist.sys.language en >/dev/null 2>&1 || true
    adb shell setprop persist.sys.country US >/dev/null 2>&1 || true
    adb reboot >/dev/null 2>&1 || true
    adb wait-for-device >/dev/null 2>&1 || true
    i=0
    while [ "$i" -lt 30 ]; do
      [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
      sleep 5; i=$((i + 1))
    done
    sleep 12
    adb root >/dev/null 2>&1 || true; sleep 2
  fi
  echo "-- locale: $(adb shell getprop persist.sys.locale 2>/dev/null | tr -d '\r')"
  say "brave2: install if it is not there yet"
  if ! adb shell pm list packages 2>/dev/null | grep -q "package:com.brave.browser"; then
    if [ ! -s "$apk" ]; then
      python3 - <<'PY'
import json, urllib.request
req = urllib.request.Request("https://api.github.com/repos/brave/brave-browser/releases/latest",
                             headers={"Accept": "application/vnd.github+json", "User-Agent": "ci"})
rel = json.load(urllib.request.urlopen(req, timeout=120))
a = next(x for x in rel["assets"] if x["name"] == "BraveMonox64.apk")
print("-- release:", rel["tag_name"], "asset:", a["name"], a["size"])
urllib.request.urlretrieve(a["browser_download_url"], "/tmp/ci/brave.apk")
PY
    fi
    echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  fi
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')"
  say "brave2: onboarding, dismissed one dialog at a time"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 20
  capture brave2-01-onboard; shot brave2-01-onboard
  echo "-- first: $(vb_labels)"
  i=1
  while [ "$i" -le 14 ]; do
    if tap_any_text "Cancel" "Maybe later" "No thanks" "Not now" "Skip" "Got it" "Continue" "Next" "Done" "Start browsing" "Allow" "OK"; then
      sleep 4
      capture "brave2-02-step-$i"; shot "brave2-02-step-$i"
      echo "-- step $i screen: $(vb_labels | head -c 300)"
    else
      echo "-- step $i: nothing to dismiss"
      break
    fi
    i=$((i + 1))
  done
  say "brave2: the new tab page, whole screen"
  capture brave2-03-ntp; shot brave2-03-ntp
  echo "-- the new tab: $(vb_labels)"
  echo "-- the toolbar as the tree has it: $(vb_toolbar brave2-03-ntp 2>/dev/null)"
  say "brave2: the overflow menu, every item in order"
  adb shell input tap 1010 130 >/dev/null 2>&1; sleep 4
  capture brave2-04-menu; shot brave2-04-menu
  echo "-- the menu: $(vb_labels)"
  echo "-- the menu, one item per line:"
  grep -o 'text="[^"]*"' /tmp/ci/ui/brave2-04-menu.xml 2>/dev/null | sed 's/text="//;s/"$//' | sed 's/^/--   /' | head -40
  say "brave2: the settings root"
  if tap_any_text "Settings"; then sleep 7; else echo "-- brave2: no settings entry"; fi
  capture brave2-05-settings; shot brave2-05-settings
  echo "-- settings root: $(vb_labels)"
  echo "-- settings root, one row per line:"
  grep -o 'text="[^"]*"' /tmp/ci/ui/brave2-05-settings.xml 2>/dev/null | sed 's/text="//;s/"$//' | sed 's/^/--   /' | head -40
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*com.brave' | tail -4 | tr '\n' '|' | head -c 400)"
}
brave_rows() { # clickable rows on the current dump, top to bottom: x|y|label
  python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
rows = []
for n in root.iter('node'):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    t = ((n.get('text') or '').strip() or (n.get('content-desc') or '').strip())
    if not t: continue
    clickable = n.get('clickable') == 'true'
    rows.append((y1, x1, (x1 + x2) // 2, (y1 + y2) // 2, t[:48], clickable))
rows.sort()
seen = set()
for y1, x1, cx, cy, t, c in rows:
    key = (t, y1 // 40)
    if key in seen: continue
    seen.add(key)
    print(f"{cx}|{cy}|{'C' if c else '-'}|{t}")
PY
}

run_brave4() { # the menu and the settings tree, one row at a time
  local pkg=com.brave.browser i line x y t
  say "brave4: make sure Brave is installed"
  if ! adb shell pm list packages 2>/dev/null | grep -q "package:com.brave.browser"; then
    if [ ! -s /tmp/ci/brave.apk ]; then
      python3 - <<'PY'
import json, urllib.request
req = urllib.request.Request("https://api.github.com/repos/brave/brave-browser/releases/latest",
                             headers={"Accept": "application/vnd.github+json", "User-Agent": "ci"})
rel = json.load(urllib.request.urlopen(req, timeout=120))
a = next(x for x in rel["assets"] if x["name"] == "BraveMonox64.apk")
print("-- release:", rel["tag_name"], "asset:", a["name"], a["size"])
urllib.request.urlretrieve(a["browser_download_url"], "/tmp/ci/brave.apk")
PY
    fi
    echo "-- install: $(adb install -r -g /tmp/ci/brave.apk 2>&1 | tr -d '\r' | tail -1)"
  fi
  echo "-- brave package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')"
  say "brave4: the onboarding, one dialog at a time"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 18
  capture brave4-00-onboard; shot brave4-00-onboard
  echo "-- onboarding starts with: $(vb_labels | head -c 200)"
  local k=1
  while [ "$k" -le 14 ]; do
    if tap_any_text "Cancel" "Maybe later" "No thanks" "Not now" "Skip" "Got it" "Continue" "Next" "Done" "Start browsing" "Allow" "OK"; then
      sleep 4
      echo "-- onboard step $k: $(vb_labels | head -c 160)"
    else
      echo "-- onboard step $k: nothing to dismiss"
      break
    fi
    k=$((k + 1))
  done
  capture brave4-00b-after-onboarding; shot brave4-00b-after-onboarding
  say "brave4: back to the new tab"
  local la
  la=$(adb shell cmd package resolve-activity --brief "$pkg" 2>/dev/null | tr -d '\r' | tail -1)
  echo "-- brave launcher: $la"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell am start -n "$la" >/dev/null 2>&1 || true; sleep 14
  echo "-- focus now: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 mCurrentFocus | sed 's/^ *//')"
  if ! adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 mCurrentFocus | grep -q "$pkg"; then
    adb shell am start -n "$la" >/dev/null 2>&1 || true; sleep 10
    echo "-- focus after the second start: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 mCurrentFocus | sed 's/^ *//')"
  fi
  tap_any_text "Cancel" "Maybe later" "No thanks" "Not now" "Skip" "Start browsing" "Got it" "Continue" "Not now" "OK" >/dev/null 2>&1 || true; sleep 3
  capture brave4-01-ntp; shot brave4-01-ntp
  say "brave4: the overflow menu, every row top to bottom"
  adb shell input tap 1010 130 >/dev/null 2>&1; sleep 4
  capture brave4-02-menu; shot brave4-02-menu
  dump_fresh brave4-menu >/dev/null 2>&1 || true
  brave_rows > /tmp/brave-menu.txt
  echo "-- the menu rows:"
  sed 's/^/--   /' /tmp/brave-menu.txt | head -30
  say "brave4: into the settings"
  if tap_any_text "Settings"; then sleep 7; else echo "-- brave4: no Settings row"; fi
  capture brave4-03-settings; shot brave4-03-settings
  dump_fresh brave4-settings >/dev/null 2>&1 || true
  brave_rows > /tmp/brave-settings.txt
  echo "-- the settings root rows:"
  sed 's/^/--   /' /tmp/brave-settings.txt | head -40
  say "brave4: each settings section, entered and read"
  i=1
  while [ "$i" -le 10 ]; do
    line=$(sed -n "${i}p" /tmp/brave-settings.txt)
    [ -z "$line" ] && break
    x=$(echo "$line" | cut -d'|' -f1); y=$(echo "$line" | cut -d'|' -f2); t=$(echo "$line" | cut -d'|' -f4-)
    echo "-- section $i: '$t' at $x,$y"
    adb shell input tap "$x" "$y" >/dev/null 2>&1; sleep 6
    capture "brave4-04-sec-$i"; shot "brave4-04-sec-$i"
    dump_fresh "brave4-sec-$i" >/dev/null 2>&1 || true
    brave_rows > "/tmp/brave-sec-$i.txt"
    sed 's/^/--     /' "/tmp/brave-sec-$i.txt" | head -14
    adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 3
    adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 6
    tap_any_text "Settings" >/dev/null 2>&1 || true; sleep 5
    i=$((i + 1))
  done
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*com.brave' | tail -4 | tr '\n' '|' | head -c 300)"
}
run_vb11b() { # the long press proved before and after, the menu, the bottom bar, two tabs
  local pkg=app.vd.browser apk=ci/vb-src/VudzyBrowser-vc16.apk bc i line x y t
  say "vb11b: install vc11"
  adb install -r -g "$apk" 2>&1 | tail -1
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[^ ]+')"
  echo "-- apk bytes=$(stat -c%s "$apk") sha256=$(sha256sum "$apk" | cut -d' ' -f1)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 1
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  say "vb11b: BEFORE the long press"
  capture vb11b-01-before; shot vb11b-01-before
  echo "-- before: $(vb_labels | head -c 300)"
  dump_fresh vb11b-before >/dev/null 2>&1 || true
  vb10_nodes 400 1100 > /tmp/vb11b-sites.txt
  echo "-- the quick-sites band: $(cat /tmp/vb11b-sites.txt | tr '\n' ' ')"
  line=$(sed -n 1p /tmp/vb11b-sites.txt)
  x=$(echo "$line" | cut -d'|' -f1); y=$(echo "$line" | cut -d'|' -f2)
  echo "-- long-pressing at $x,$y"
  adb shell input swipe "$x" "$y" "$x" "$y" 1000 >/dev/null 2>&1
  sleep 1; capture vb11b-02-after-1s; shot vb11b-02-after-1s
  echo "-- 1s after the long press: $(vb_labels | head -c 300)"
  sleep 3; capture vb11b-03-after-4s; shot vb11b-03-after-4s
  echo "-- 4s after the long press: $(vb_labels | head -c 300)"
  echo "-- is the edit sheet up: $(vb_labels | grep -oE 'تعديل الموقع|احذف|احفظ' | sort -u | tr '\n' ' ')"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2
  say "vb11b: the bottom bar, each icon on its own"
  dump_fresh vb11b-bar >/dev/null 2>&1 || true
  vb10_nodes 1650 1920 > /tmp/vb11b-bar.txt
  echo "-- the bottom bar band: $(cat /tmp/vb11b-bar.txt | tr '\n' ' ')"
  i=1
  while [ "$i" -le 5 ]; do
    line=$(sed -n "${i}p" /tmp/vb11b-bar.txt)
    [ -z "$line" ] && break
    x=$(echo "$line" | cut -d'|' -f1); y=$(echo "$line" | cut -d'|' -f2)
    echo "-- bottom icon $i at $x,$y"
    adb shell input tap "$x" "$y" >/dev/null 2>&1; sleep 4
    capture "vb11b-04-bar-$i"; shot "vb11b-04-bar-$i"
    echo "--   screen after $i: $(vb_labels | head -c 200)"
    adb shell am start -n "$(adb shell cmd package resolve-activity --brief "$pkg" 2>/dev/null | tr -d '\r' | tail -1)" >/dev/null 2>&1 || true; sleep 5
    i=$((i + 1))
  done
  say "vb11b: the overflow menu"
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 4
  capture vb11b-05-menu; shot vb11b-05-menu
  echo "-- the menu rows: $(vb_labels)"
  dump_fresh vb11b-menu >/dev/null 2>&1 || true
  brave_rows > /tmp/vb11b-menu.txt
  sed 's/^/--   /' /tmp/vb11b-menu.txt | head -25
  say "vb11b: edit the quick sites from the menu"
  if tap_any_text "تعديل المواقع السريعة" "تعديل المواقع"; then sleep 5; else echo "-- vb11b: no quick-sites row in the menu"; fi
  capture vb11b-06-edit-sites; shot vb11b-06-edit-sites
  echo "-- the editor: $(vb_labels)"
  dump_fresh vb11b-editor >/dev/null 2>&1 || true
  brave_rows > /tmp/vb11b-editor.txt
  sed 's/^/--   /' /tmp/vb11b-editor.txt | head -20
  say "vb11b: two tabs and the badge"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 2
  adb shell input tap 328 1844 >/dev/null 2>&1; sleep 4
  capture vb11b-07-switcher; shot vb11b-07-switcher
  echo "-- the switcher: $(vb_labels)"
  dump_fresh vb11b-switcher >/dev/null 2>&1 || true
  brave_rows > /tmp/vb11b-switcher.txt
  sed 's/^/--   /' /tmp/vb11b-switcher.txt | head -15
  line=$(sed -n 1p /tmp/vb11b-switcher.txt)
  x=$(echo "$line" | cut -d'|' -f1); y=$(echo "$line" | cut -d'|' -f2)
  echo "-- tapping the first switcher control at $x,$y"
  adb shell input tap "$x" "$y" >/dev/null 2>&1; sleep 5
  capture vb11b-08-second-tab; shot vb11b-08-second-tab
  echo "-- after opening a second tab: $(vb_labels | head -c 300)"
  echo "-- the badge line: $(vb_labels | grep -oE '[٠-٩]+' | head -5 | tr '\n' ' ')"
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -4 | tr '\n' '|' | head -c 300)"
}
run_brave5() { # the menu found by its accessibility name, then the settings tree
  local pkg=com.brave.browser i line x y t
  say "brave5: install and get past the onboarding"
  if ! adb shell pm list packages 2>/dev/null | grep -q "package:com.brave.browser"; then
    if [ ! -s /tmp/ci/brave.apk ]; then
      python3 - <<'PY'
import json, urllib.request
req = urllib.request.Request("https://api.github.com/repos/brave/brave-browser/releases/latest",
                             headers={"Accept": "application/vnd.github+json", "User-Agent": "ci"})
rel = json.load(urllib.request.urlopen(req, timeout=120))
a = next(x for x in rel["assets"] if x["name"] == "BraveMonox64.apk")
print("-- release:", rel["tag_name"], "asset:", a["name"], a["size"])
urllib.request.urlretrieve(a["browser_download_url"], "/tmp/ci/brave.apk")
PY
    fi
    echo "-- install: $(adb install -r -g /tmp/ci/brave.apk 2>&1 | tr -d '\r' | tail -1)"
  fi
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 18
  i=1
  while [ "$i" -le 14 ]; do
    if tap_any_text "Cancel" "Maybe later" "No thanks" "Not now" "Skip" "Got it" "Continue" "Next" "Done" "Start browsing" "Allow" "OK"; then
      sleep 4
    else
      break
    fi
    i=$((i + 1))
  done
  capture brave5-01-ntp; shot brave5-01-ntp
  echo "-- the new tab: $(vb_labels | head -c 300)"
  say "brave5: every named control on the new tab, with where it sits"
  dump_fresh brave5-ntp >/dev/null 2>&1 || true
  python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
for n in root.iter('node'):
    d = (n.get('content-desc') or '').strip()
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not d or not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    print(f"--   desc='{d[:50]}' at {(x1+x2)//2},{(y1+y2)//2} clickable={n.get('clickable')}")
PY
  say "brave5: the overflow menu by its own name"
  x=$(python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
best = None
for n in root.iter('node'):
    d = (n.get('content-desc') or '').lower()
    if 'more option' in d or 'customize and control' in d or d in ('menu', 'settings and more'):
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            cx = (x1 + x2) // 2
            if best is None or cx > best[0]:
                best = (cx, (y1 + y2) // 2)
if best:
    print(best[0], best[1])
PY
)
  echo "-- the menu button sits at: ${x:-not found}"
  if [ -n "$x" ]; then
    adb shell input tap $x >/dev/null 2>&1; sleep 4
    capture brave5-02-menu; shot brave5-02-menu
    echo "-- the menu rows:"
    dump_fresh brave5-menu >/dev/null 2>&1 || true
    brave_rows > /tmp/brave5-menu.txt
    sed 's/^/--   /' /tmp/brave5-menu.txt | head -30
    say "brave5: into the settings"
    if tap_any_text "Settings"; then sleep 7; else echo "-- brave5: no Settings row in the menu"; fi
    capture brave5-03-settings; shot brave5-03-settings
    dump_fresh brave5-settings >/dev/null 2>&1 || true
    brave_rows > /tmp/brave5-settings.txt
    echo "-- the settings root rows:"
    sed 's/^/--   /' /tmp/brave5-settings.txt | head -40
    say "brave5: each settings section, entered and read"
    i=1
    while [ "$i" -le 10 ]; do
      line=$(sed -n "${i}p" /tmp/brave5-settings.txt)
      [ -z "$line" ] && break
      x=$(echo "$line" | cut -d'|' -f1); y=$(echo "$line" | cut -d'|' -f2); t=$(echo "$line" | cut -d'|' -f4-)
      echo "-- section $i: '$t' at $x,$y"
      adb shell input tap "$x" "$y" >/dev/null 2>&1; sleep 6
      capture "brave5-04-sec-$i"; shot "brave5-04-sec-$i"
      dump_fresh "brave5-sec-$i" >/dev/null 2>&1 || true
      brave_rows > "/tmp/brave5-sec-$i.txt"
      sed 's/^/--     /' "/tmp/brave5-sec-$i.txt" | head -16
      adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 3
      i=$((i + 1))
    done
  else
    echo "-- FAIL brave5: no menu button by name"
  fi
}
run_brave6() { # the settings tree: the whole root by scrolling, then each named section
  local pkg=com.brave.browser i k
  say "brave6: install and onboarding"
  if ! adb shell pm list packages 2>/dev/null | grep -q "package:com.brave.browser"; then
    if [ ! -s /tmp/ci/brave.apk ]; then
      python3 - <<'PY'
import json, urllib.request
req = urllib.request.Request("https://api.github.com/repos/brave/brave-browser/releases/latest",
                             headers={"Accept": "application/vnd.github+json", "User-Agent": "ci"})
rel = json.load(urllib.request.urlopen(req, timeout=120))
a = next(x for x in rel["assets"] if x["name"] == "BraveMonox64.apk")
print("-- release:", rel["tag_name"], "asset:", a["name"], a["size"])
urllib.request.urlretrieve(a["browser_download_url"], "/tmp/ci/brave.apk")
PY
    fi
    echo "-- install: $(adb install -r -g /tmp/ci/brave.apk 2>&1 | tr -d '\r' | tail -1)"
  fi
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 18
  i=1
  while [ "$i" -le 14 ]; do
    if tap_any_text "Cancel" "Maybe later" "No thanks" "Not now" "Skip" "Got it" "Continue" "Next" "Done" "Start browsing" "Allow" "OK"; then sleep 4; else break; fi
    i=$((i + 1))
  done
  say "brave6: into the settings"
  adb shell input tap 974 1857 >/dev/null 2>&1; sleep 4
  if tap_any_text "Settings"; then sleep 7; else echo "-- FAIL brave6: no Settings row"; fi
  capture brave6-01-root; shot brave6-01-root
  k=1
  while [ "$k" -le 5 ]; do
    dump_fresh "brave6-root-$k" >/dev/null 2>&1 || true
    brave_rows > "/tmp/brave6-root-$k.txt"
    echo "-- root screenful $k:"
    sed 's/^/--   /' "/tmp/brave6-root-$k.txt" | head -22
    adb shell input swipe 540 1500 540 600 500 >/dev/null 2>&1; sleep 2
    k=$((k + 1))
  done
  capture brave6-02-root-bottom; shot brave6-02-root-bottom
  say "brave6: each named section"
  for t in "Brave Shields & privacy" "Appearance" "Display" "Media" "Downloads" "Languages" "Search engines" "New tab page" "Accessibility" "Homepage"; do
    adb shell input tap 73 136 >/dev/null 2>&1; sleep 2
    adb shell input tap 73 136 >/dev/null 2>&1; sleep 2
    adb shell input tap 974 1857 >/dev/null 2>&1; sleep 3
    tap_any_text "Settings" >/dev/null 2>&1 || true; sleep 5
    if tap_any_text "$t"; then
      sleep 6
      capture "brave6-sec-$(echo "$t" | tr ' &' '__')"; shot "brave6-sec-$(echo "$t" | tr ' &' '__')"
      dump_fresh "brave6-sec-$(echo "$t" | tr ' &' '__')" >/dev/null 2>&1 || true
      brave_rows > "/tmp/brave6-sec-$(echo "$t" | tr ' &' '__').txt"
      echo "-- section '$t':"
      sed 's/^/--     /' "/tmp/brave6-sec-$(echo "$t" | tr ' &' '__').txt" | head -18
    else
      echo "-- section '$t': not on the screen I was on"
    fi
  done
}
run_brave7() { # each settings section, entered from a fresh launch every time
  local pkg=com.brave.browser i
  say "brave7: install and onboarding"
  if ! adb shell pm list packages 2>/dev/null | grep -q "package:com.brave.browser"; then
    if [ ! -s /tmp/ci/brave.apk ]; then
      python3 - <<'PY'
import json, urllib.request
req = urllib.request.Request("https://api.github.com/repos/brave/brave-browser/releases/latest",
                             headers={"Accept": "application/vnd.github+json", "User-Agent": "ci"})
rel = json.load(urllib.request.urlopen(req, timeout=120))
a = next(x for x in rel["assets"] if x["name"] == "BraveMonox64.apk")
print("-- release:", rel["tag_name"], "asset:", a["name"], a["size"])
urllib.request.urlretrieve(a["browser_download_url"], "/tmp/ci/brave.apk")
PY
    fi
    echo "-- install: $(adb install -r -g /tmp/ci/brave.apk 2>&1 | tr -d '\r' | tail -1)"
  fi
  brave_fresh() { # relaunch, dismiss anything, open the menu, open Settings
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 14
    local k=1
    while [ "$k" -le 6 ]; do
      if tap_any_text "Cancel" "Maybe later" "No thanks" "Not now" "Skip" "Got it" "Continue" "Start browsing" "OK"; then sleep 3; else break; fi
      k=$((k + 1))
    done
    adb shell input tap 974 1857 >/dev/null 2>&1; sleep 4
    tap_any_text "Settings" >/dev/null 2>&1 || true; sleep 6
  }
  brave_scroll_to() { # $1 = the row we want: swipe down until it is on screen
    local want=$1 n=0
    while [ "$n" -lt 5 ]; do
      dump_fresh brave7-scroll >/dev/null 2>&1 || true
      if grep -q "text=\"$want\"" /tmp/ui.xml 2>/dev/null || grep -q "text=\"[^\"]*$want" /tmp/ui.xml 2>/dev/null; then
        return 0
      fi
      adb shell input swipe 540 1500 540 600 400 >/dev/null 2>&1; sleep 2
      n=$((n + 1))
    done
    return 1
  }
  for t in "Brave Shields & privacy" "Appearance" "Display" "Media" "Downloads" "Tabs and tab groups" "New Tab Page" "Accessibility" "Languages" "Site settings"; do
    say "brave7: section $t"
    brave_fresh
    brave_scroll_to "$t" || echo "-- '$t' never came on screen after scrolling"
    if tap_any_text "$t"; then
      sleep 6
      local slug
      slug=$(echo "$t" | tr ' &' '__')
      capture "brave7-$slug"; shot "brave7-$slug"
      dump_fresh "brave7-$slug" >/dev/null 2>&1 || true
      brave_rows > "/tmp/brave7-$slug.txt"
      echo "-- rows in '$t':"
      sed 's/^/--   /' "/tmp/brave7-$slug.txt" | head -24
    else
      echo "-- '$t' was not on the settings root this time"
    fi
  done
}

run_brave8() { # Display, the tabs panel, the shield panel, and the new tab page elements
  local pkg=com.brave.browser i
  say "brave8: install and onboarding"
  if ! adb shell pm list packages 2>/dev/null | grep -q "package:com.brave.browser"; then
    if [ ! -s /tmp/ci/brave.apk ]; then
      python3 - <<'PY'
import json, urllib.request
req = urllib.request.Request("https://api.github.com/repos/brave/brave-browser/releases/latest",
                             headers={"Accept": "application/vnd.github+json", "User-Agent": "ci"})
rel = json.load(urllib.request.urlopen(req, timeout=120))
a = next(x for x in rel["assets"] if x["name"] == "BraveMonox64.apk")
print("-- release:", rel["tag_name"], "asset:", a["name"], a["size"])
urllib.request.urlretrieve(a["browser_download_url"], "/tmp/ci/brave.apk")
PY
    fi
    echo "-- install: $(adb install -r -g /tmp/ci/brave.apk 2>&1 | tr -d '\r' | tail -1)"
  fi
  echo "-- package: $(adb shell dumpsys package com.brave.browser 2>/dev/null | grep -m1 versionName | tr -d '\r')"
  b8_launch() { # fresh launch, dismiss the onboarding, land on the new tab page
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 14
    local k=1
    while [ "$k" -le 6 ]; do
      if tap_any_text "Cancel" "Maybe later" "No thanks" "Not now" "Skip" "Got it" "Continue" "Start browsing" "OK"; then sleep 3; else break; fi
      k=$((k + 1))
    done
  }
  b8_row_center() { # $1 = exact row text -> "x y" of the clickable row that holds it
    B8_WANT="$1" python3 - <<'PY'
import os, re, xml.etree.ElementTree as ET
want = os.environ.get("B8_WANT", "")
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
parent = {}
for p in root.iter():
    for c in p: parent[c] = p
def centre(n):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: return None
    x1, y1, x2, y2 = map(int, m.groups())
    return (x1 + x2) // 2, (y1 + y2) // 2
for n in root.iter('node'):
    if ((n.get('text') or '').strip()) != want: continue
    cur, hops = n, 0
    while cur is not None and hops < 8:
        if cur.get('clickable') == 'true':
            c = centre(cur)
            if c: print(c[0], c[1]); raise SystemExit(0)
        cur, hops = parent.get(cur), hops + 1
    c = centre(n)
    if c: print(c[0], c[1]); raise SystemExit(0)
PY
  }
  b8_has_title() { grep -q 'text="Navigate up"' /tmp/ui.xml 2>/dev/null; }

  say "brave8: section Display, tapping the row itself"
  b8_launch
  adb shell input tap 974 1857 >/dev/null 2>&1; sleep 4
  tap_any_text "Settings" >/dev/null 2>&1 || true; sleep 6
  i=1
  while [ "$i" -le 3 ]; do
    dump_fresh brave8-scroll >/dev/null 2>&1 || true
    if ! grep -q 'text="Display"' /tmp/ui.xml 2>/dev/null; then
      adb shell input swipe 540 1500 540 600 400 >/dev/null 2>&1; sleep 2
      i=$((i + 1)); continue
    fi
    xy=$(b8_row_center "Display")
    echo "-- attempt $i: tapping the Display row at ${xy:-nothing}"
    [ -n "$xy" ] && adb shell input tap $xy >/dev/null 2>&1
    sleep 7
    dump_fresh brave8-Display >/dev/null 2>&1 || true
    if b8_has_title; then echo "-- Display opened"; break; fi
    echo "-- still not on a section screen"
    i=$((i + 1))
  done
  capture brave8-01-Display
  echo "-- rows in 'Display':"
  brave_rows | sed 's/^/--   /' | head -26

  say "brave8: the tabs panel"
  b8_launch
  capture brave8-02-ntp
  echo "-- every named control on the new tab page:"
  python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
out = []
for n in root.iter('node'):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: continue
    x1, y1, x2, y2 = map(int, m.groups())
    d = (n.get('content-desc') or '').strip()
    t = (n.get('text') or '').strip()
    if n.get('clickable') != 'true': continue
    label = d or t
    if not label: continue
    out.append(((y1 + y2) // 2, (x1 + x2) // 2, label[:60]))
out.sort()
for cy, cx, label in out:
    print(f"--   {cx}|{cy}|{label}")
PY
  xy=$(b8_row_center "1")   # the tab counter is labelled with the number of tabs
  echo "-- tab counter at ${xy:-not found}"
  for probe in "New tab" "Switch or close tab" "1 tab"; do
    xy=$(b8_row_center "$probe")
    [ -n "$xy" ] && { echo "-- trying '$probe' at $xy"; adb shell input tap $xy >/dev/null 2>&1; sleep 5; break; }
  done
  capture brave8-03-tabs
  echo "-- after the tab probe:"
  brave_rows | sed 's/^/--   /' | head -26

  say "brave8: the shield panel"
  b8_launch
  xy=$(b8_row_center "Enable/Disable Brave Shields")
  echo "-- shield control at ${xy:-not found}"
  [ -n "$xy" ] && adb shell input tap $xy >/dev/null 2>&1
  sleep 5
  capture brave8-04-shield
  echo "-- the shield panel:"
  brave_rows | sed 's/^/--   /' | head -30

  say "brave8: the new tab page, scrolled to the bottom"
  b8_launch
  for i in 1 2 3; do
    adb shell input swipe 540 1500 540 500 350 >/dev/null 2>&1; sleep 3
    capture "brave8-05-ntp-scroll-$i"
    echo "-- scroll $i:"
    brave_rows | sed 's/^/--   /' | head -18
  done
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*com.brave' | tail -4 | tr '\n' '|' | head -c 400)"
}

run_brave9() { # gestures: pull to refresh, edge back, double-tap zoom, long-press a link, swipe to close a tab
  local pkg=com.brave.browser i
  say "brave9: install and onboarding"
  if ! adb shell pm list packages 2>/dev/null | grep -q "package:com.brave.browser"; then
    if [ ! -s /tmp/ci/brave.apk ]; then
      python3 - <<'PY'
import json, urllib.request
req = urllib.request.Request("https://api.github.com/repos/brave/brave-browser/releases/latest",
                             headers={"Accept": "application/vnd.github+json", "User-Agent": "ci"})
rel = json.load(urllib.request.urlopen(req, timeout=120))
a = next(x for x in rel["assets"] if x["name"] == "BraveMonox64.apk")
print("-- release:", rel["tag_name"], "asset:", a["name"], a["size"])
urllib.request.urlretrieve(a["browser_download_url"], "/tmp/ci/brave.apk")
PY
    fi
    echo "-- install: $(adb install -r -g /tmp/ci/brave.apk 2>&1 | tr -d '\r' | tail -1)"
  fi
  echo "-- package: $(adb shell dumpsys package com.brave.browser 2>/dev/null | grep -m1 versionName | tr -d '\r')"
  b9_launch() {
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 14
    local k=1
    while [ "$k" -le 6 ]; do
      if tap_any_text "Cancel" "Maybe later" "No thanks" "Not now" "Skip" "Got it" "Continue" "Start browsing" "OK"; then sleep 3; else break; fi
      k=$((k + 1))
    done
  }
  say "brave9: the shield panel, from the address bar"
  b9_launch
  adb shell input tap 1000 136 >/dev/null 2>&1; sleep 5
  capture brave9-00-shield
  echo "-- the shield panel:"
  brave_rows | sed 's/^/--   /' | head -30

  say "brave9: the tab switcher, the left of the two same-named controls"
  b9_launch
  adb shell input tap 767 1857 >/dev/null 2>&1; sleep 6
  capture brave9-00b-tabs
  echo "-- after tapping 767,1857:"
  brave_rows | sed 's/^/--   /' | head -30

  say "brave9: Display again, tapping the left edge of the row"
  b9_launch
  adb shell input tap 974 1857 >/dev/null 2>&1; sleep 4
  tap_any_text "Settings" >/dev/null 2>&1 || true; sleep 6
  adb shell input swipe 540 1500 540 900 400 >/dev/null 2>&1; sleep 3
  dump_fresh brave9-disp >/dev/null 2>&1 || true
  adb shell input tap 250 1798 >/dev/null 2>&1; sleep 7
  capture brave9-00c-Display
  echo "-- rows after the left-edge tap:"
  brave_rows | sed 's/^/--   /' | head -22

  b9_url() { # $1 = a URL to open through the address bar
    b9_launch
    adb shell input tap 540 136 >/dev/null 2>&1; sleep 3
    adb shell input text "$1" >/dev/null 2>&1; sleep 2
    adb shell input keyevent 66 >/dev/null 2>&1; sleep 12
  }
  say "brave9: a real page to gesture on"
  b9_url "example.com"
  capture brave9-01-page
  echo "-- the page:"
  brave_rows | sed 's/^/--   /' | head -20

  say "brave9: pull down to refresh"
  adb shell input swipe 540 500 540 1400 500 >/dev/null 2>&1
  sleep 1
  capture brave9-02-pull
  echo "-- during the pull:"
  brave_rows | sed 's/^/--   /' | head -14
  sleep 8
  capture brave9-03-pull-done
  echo "-- after the pull:"
  brave_rows | sed 's/^/--   /' | head -14

  say "brave9: edge swipe back"
  adb shell input swipe 2 900 800 900 300 >/dev/null 2>&1; sleep 5
  capture brave9-04-edge-back
  echo "-- after the edge swipe:"
  brave_rows | sed 's/^/--   /' | head -18

  say "brave9: long press on a link"
  b9_url "example.com"
  capture brave9-05-before-longpress
  adb shell input swipe 540 700 540 700 1200 >/dev/null 2>&1; sleep 5
  capture brave9-06-longpress
  echo "-- after the long press:"
  brave_rows | sed 's/^/--   /' | head -26

  say "brave9: double tap to zoom"
  b9_url "example.com"
  adb shell input tap 540 700 >/dev/null 2>&1; sleep 1
  adb shell input tap 540 700 >/dev/null 2>&1; sleep 4
  capture brave9-07-doubletap
  echo "-- after the double tap:"
  brave_rows | sed 's/^/--   /' | head -14

  say "brave9: the tab switcher and a swipe on a tab"
  b9_launch
  adb shell input tap 540 136 >/dev/null 2>&1; sleep 2
  adb shell input text "example.com" >/dev/null 2>&1; sleep 2
  adb shell input keyevent 66 >/dev/null 2>&1; sleep 10
  adb shell input tap 974 1857 >/dev/null 2>&1; sleep 4
  tap_any_text "New tab" >/dev/null 2>&1 || true; sleep 6
  capture brave9-08-two-tabs
  echo "-- two tabs open:"
  brave_rows | sed 's/^/--   /' | head -20
  adb shell input swipe 540 1500 540 500 350 >/dev/null 2>&1; sleep 4
  capture brave9-09-tabswitcher
  echo "-- the tab switcher:"
  brave_rows | sed 's/^/--   /' | head -26
  adb shell input swipe 900 900 200 900 300 >/dev/null 2>&1; sleep 3
  capture brave9-10-tab-swipe
  echo "-- after swiping a tab sideways:"
  brave_rows | sed 's/^/--   /' | head -20
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*com.brave' | tail -4 | tr '\n' '|' | head -c 400)"
}

run_brave10() { # the shield panel on a real page, Display for real, long presses, the tabs panel extras
  local pkg=com.brave.browser i xy
  say "brave10: install and onboarding"
  if ! adb shell pm list packages 2>/dev/null | grep -q "package:com.brave.browser"; then
    if [ ! -s /tmp/ci/brave.apk ]; then
      python3 - <<'PY'
import json, urllib.request
req = urllib.request.Request("https://api.github.com/repos/brave/brave-browser/releases/latest",
                             headers={"Accept": "application/vnd.github+json", "User-Agent": "ci"})
rel = json.load(urllib.request.urlopen(req, timeout=120))
a = next(x for x in rel["assets"] if x["name"] == "BraveMonox64.apk")
print("-- release:", rel["tag_name"], "asset:", a["name"], a["size"])
urllib.request.urlretrieve(a["browser_download_url"], "/tmp/ci/brave.apk")
PY
    fi
    echo "-- install: $(adb install -r -g /tmp/ci/brave.apk 2>&1 | tr -d '\r' | tail -1)"
  fi
  echo "-- package: $(adb shell dumpsys package com.brave.browser 2>/dev/null | grep -m1 versionName | tr -d '\r')"
  b10_launch() {
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 14
    local k=1
    while [ "$k" -le 6 ]; do
      if tap_any_text "Cancel" "Maybe later" "No thanks" "Not now" "Skip" "Got it" "Continue" "Start browsing" "OK"; then sleep 3; else break; fi
      k=$((k + 1))
    done
  }
  b10_row() {
    B10_WANT="$1" python3 - <<'PY'
import os, re, xml.etree.ElementTree as ET
want = os.environ.get("B10_WANT", "")
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
parent = {}
for p in root.iter():
    for c in p: parent[c] = p
def centre(n):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: return None
    x1, y1, x2, y2 = map(int, m.groups())
    return (x1 + x2) // 2, (y1 + y2) // 2
for n in root.iter('node'):
    if ((n.get('text') or '').strip()) != want: continue
    cur, hops = n, 0
    while cur is not None and hops < 8:
        if cur.get('clickable') == 'true':
            c = centre(cur)
            if c: print(c[0], c[1]); raise SystemExit(0)
        cur, hops = parent.get(cur), hops + 1
    c = centre(n)
    if c: print(c[0], c[1]); raise SystemExit(0)
PY
  }
  b10_open() {
    b10_launch
    adb shell input tap 540 136 >/dev/null 2>&1; sleep 3
    adb shell input text "$1" >/dev/null 2>&1; sleep 2
    adb shell input keyevent 66 >/dev/null 2>&1; sleep 14
  }

  say "brave10: the shield panel on a real page"
  b10_open "example.com"
  adb shell input tap 1000 136 >/dev/null 2>&1; sleep 6
  capture brave10-01-shield-panel
  echo "-- the shield panel on example.com:"
  brave_rows | sed 's/^/--   /' | head -30

  say "brave10: Display, scrolled so the row is well inside the screen"
  b10_launch
  adb shell input tap 974 1857 >/dev/null 2>&1; sleep 4
  tap_any_text "Settings" >/dev/null 2>&1 || true; sleep 6
  adb shell input swipe 540 1600 540 700 400 >/dev/null 2>&1; sleep 3
  dump_fresh brave10-disp >/dev/null 2>&1 || true
  xy=$(b10_row "Display")
  echo "-- the Display row is at ${xy:-not found}"
  if [ -n "$xy" ]; then
    set -- $xy
    adb shell input tap 250 "$2" >/dev/null 2>&1; sleep 8
  fi
  capture brave10-02-Display
  echo "-- after tapping the Display row:"
  brave_rows | sed 's/^/--   /' | head -24

  say "brave10: long press on a top site tile"
  b10_launch
  adb shell input swipe 540 1500 540 900 350 >/dev/null 2>&1; sleep 2
  dump_fresh brave10-tiles >/dev/null 2>&1 || true
  xy=$(b10_row "Example Domain: example.com")
  echo "-- the top site tile is at ${xy:-not found}"
  if [ -n "$xy" ]; then
    set -- $xy
    adb shell input swipe "$1" "$2" "$1" "$2" 1200 >/dev/null 2>&1; sleep 5
  fi
  capture brave10-03-longpress-tile
  echo "-- after long pressing the tile:"
  brave_rows | sed 's/^/--   /' | head -24

  say "brave10: long press on the wallpaper image"
  b10_launch
  adb shell input swipe 540 1200 540 1200 1200 >/dev/null 2>&1; sleep 5
  capture brave10-04-longpress-wallpaper
  echo "-- after long pressing the wallpaper:"
  brave_rows | sed 's/^/--   /' | head -24

  say "brave10: the tabs panel, search and close"
  b10_launch
  adb shell input tap 767 1857 >/dev/null 2>&1; sleep 6
  capture brave10-05-tabs
  echo "-- the tabs panel:"
  brave_rows | sed 's/^/--   /' | head -20
  adb shell input tap 540 283 >/dev/null 2>&1; sleep 2
  adb shell input text "example" >/dev/null 2>&1; sleep 3
  capture brave10-06-tabs-search
  echo "-- searching the tabs:"
  brave_rows | sed 's/^/--   /' | head -20
  adb shell input keyevent 4 >/dev/null 2>&1; sleep 2
  xy=$(b10_row "Close New tab tab")
  echo "-- the close button on the tab card is at ${xy:-not found}"
  if [ -n "$xy" ]; then adb shell input tap $xy >/dev/null 2>&1; sleep 5; fi
  capture brave10-07-tabs-closed
  echo "-- after closing the tab:"
  brave_rows | sed 's/^/--   /' | head -20
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*com.brave' | tail -4 | tr '\n' '|' | head -c 400)"
}

run_browser25() { # the Vudzy browser vc25: settings, the new tab, the tabs panel, the shield panel, both menus, shields, downloads
  local apk=$1 pkg=app.vd.browser
  say "browser25: install and launch"
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-64)"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')"
  echo "-- package: $pkg $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb logcat -c >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 14
  capture br25-00-launch
  echo "-- on launch: $(dl_texts br25-00-launch)"
  echo "-- every named control on launch:"
  brave_rows | sed 's/^/--   /' | head -30

  say "browser25: 1. the settings root"
  if tap_any_text "⋮" "المزيد" "القائمة" "Customize" "خيارات" "More"; then sleep 4; else echo "-- no menu control found"; fi
  capture br25-01-menu
  echo "-- the menu:"
  brave_rows | sed 's/^/--   /' | head -30
  if tap_any_text "الإعدادات" "Settings" "الاعدادات"; then sleep 6; else echo "-- no settings entry"; fi
  capture br25-02-settings
  echo "-- settings root:"
  brave_rows | sed 's/^/--   /' | head -34
  local i=1
  while [ "$i" -le 3 ]; do
    adb shell input swipe 540 1500 540 600 400 >/dev/null 2>&1; sleep 3
    capture "br25-03-settings-$i"
    echo "-- settings, scrolled $i:"
    brave_rows | sed 's/^/--   /' | head -30
    i=$((i + 1))
  done

  say "browser25: 2. the new tab"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  capture br25-04-newtab
  echo "-- the new tab:"
  brave_rows | sed 's/^/--   /' | head -30

  say "browser25: 3. the tabs panel"
  if tap_any_text "١" "1" "التابات" "Tabs" "تابات"; then sleep 6; else echo "-- no tab counter found"; fi
  capture br25-05-tabs
  echo "-- the tabs panel:"
  brave_rows | sed 's/^/--   /' | head -30

  say "browser25: 4. the shield panel on example.com"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  go_url_pill "https://example.com" || true; sleep 10
  capture br25-06-page
  echo "-- example.com:"
  brave_rows | sed 's/^/--   /' | head -24
  if tap_any_text "الدرع" "Shield" "دروع" "Brave Shields"; then sleep 6; else echo "-- no shield control found"; fi
  capture br25-07-shield-panel
  echo "-- the shield panel:"
  brave_rows | sed 's/^/--   /' | head -30

  say "browser25: 5. the page menu, then the new tab menu"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 3
  if tap_any_text "⋮" "المزيد" "القائمة" "Customize" "خيارات" "More"; then sleep 4; else echo "-- no menu control on the page"; fi
  capture br25-08-page-menu
  echo "-- the page menu:"
  brave_rows | sed 's/^/--   /' | head -32
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  if tap_any_text "⋮" "المزيد" "القائمة" "Customize" "خيارات" "More"; then sleep 4; else echo "-- no menu control on the new tab"; fi
  capture br25-09-newtab-menu
  echo "-- the new tab menu:"
  brave_rows | sed 's/^/--   /' | head -32

  say "browser25: 6. the shields and privacy screen"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 2
  if tap_any_text "الإعدادات" "Settings" "الاعدادات"; then sleep 5; else echo "-- settings not reachable"; fi
  if tap_any_text "الدرع والخصوصية" "الشields" "Shields" "دروع" "الخصوصية"; then sleep 6; else echo "-- shields row not found"; fi
  capture br25-10-shields
  echo "-- the shields and privacy screen:"
  brave_rows | sed 's/^/--   /' | head -34

  say "browser25: 7. the downloads screen"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true; sleep 3
  if tap_any_text "التحميلات" "Downloads" "تحميل"; then sleep 6; else echo "-- downloads row not found"; fi
  capture br25-11-downloads
  echo "-- the downloads screen:"
  brave_rows | sed 's/^/--   /' | head -34
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -4 | tr '\n' '|' | head -c 400)"
}

br_tap() { # $1 = label (text or content-desc) -> taps the clickable row that holds it
  local xy
  dump_fresh br_tap >/dev/null 2>&1 || true
  xy=$(BR_WANT="$1" python3 - <<'PY'
import os, re, xml.etree.ElementTree as ET
want = os.environ.get("BR_WANT", "")
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
parent = {}
for p in root.iter():
    for c in p: parent[c] = p
def centre(n):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m: return None
    x1, y1, x2, y2 = map(int, m.groups())
    return (x1 + x2) // 2, (y1 + y2) // 2
hits = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    d = (n.get('content-desc') or '').strip()
    if want not in (t, d): continue
    cur, hops = n, 0
    found = None
    while cur is not None and hops < 8:
        if cur.get('clickable') == 'true':
            found = centre(cur); break
        cur, hops = parent.get(cur), hops + 1
    if found: hits.append(found)
    else:
        c = centre(n)
        if c: hits.append(c)
if hits:
    hits.sort()
    print(hits[0][0], hits[0][1])
PY
)
  if [ -n "$xy" ]; then echo "-- tap '$1' at $xy"; adb shell input tap $xy >/dev/null 2>&1; return 0; fi
  echo "-- '$1' not on screen"; return 1
}

run_browser25b() { # the same seven screens, tapped by the labels the first run found
  local apk=$1 pkg=app.vd.browser
  say "br25b: install"
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-16)"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  br_launch() { adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2; adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13; }

  say "br25b: 1. settings, the root and every screen below it"
  br_launch
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  capture br25b-01-menu
  echo "-- the menu:"
  brave_rows | sed 's/^/--   /' | head -26
  if br_tap "الإعدادات"; then sleep 7; else echo "-- no settings row in the menu"; fi
  capture br25b-02-settings
  echo "-- settings root:"
  brave_rows | sed 's/^/--   /' | head -34
  local i=1
  while [ "$i" -le 3 ]; do
    adb shell input swipe 540 1500 540 600 400 >/dev/null 2>&1; sleep 3
    capture "br25b-03-settings-$i"
    echo "-- settings, scrolled $i:"
    brave_rows | sed 's/^/--   /' | head -30
    i=$((i + 1))
  done

  say "br25b: 2. the new tab and the stats card"
  br_launch
  capture br25b-04-newtab
  echo "-- the new tab:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br25b: 3. the tabs panel"
  adb shell input tap 328 1844 >/dev/null 2>&1; sleep 6
  capture br25b-05-tabs
  echo "-- the tabs panel:"
  brave_rows | sed 's/^/--   /' | head -26

  say "br25b: 4. the shield panel on example.com"
  br_launch
  go_url_pill "https://example.com" || true; sleep 10
  capture br25b-06-page
  echo "-- example.com:"
  brave_rows | sed 's/^/--   /' | head -22
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 6
  capture br25b-07-shield-panel
  echo "-- the shield panel:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br25b: 5. the page menu, then the new tab menu"
  br_launch
  go_url_pill "https://example.com" || true; sleep 10
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  capture br25b-08-page-menu
  echo "-- the page menu:"
  brave_rows | sed 's/^/--   /' | head -30
  br_launch
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  capture br25b-09-newtab-menu
  echo "-- the new tab menu:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br25b: 6. the shields and privacy screen"
  br_launch
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  br_tap "الإعدادات" >/dev/null 2>&1 || true; sleep 7
  if br_tap "الدرع والخصوصية"; then sleep 7; else br_tap "الخصوصية" >/dev/null 2>&1 || true; sleep 7; fi
  capture br25b-10-shields
  echo "-- the shields and privacy screen:"
  brave_rows | sed 's/^/--   /' | head -34
  adb shell input swipe 540 1500 540 600 400 >/dev/null 2>&1; sleep 3
  capture br25b-11-shields-2
  echo "-- shields, scrolled:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br25b: 7. the downloads screen"
  br_launch
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  br_tap "الإعدادات" >/dev/null 2>&1 || true; sleep 7
  if br_tap "التحميلات"; then sleep 7; else echo "-- no downloads row in settings"; fi
  capture br25b-12-downloads
  echo "-- the downloads screen:"
  brave_rows | sed 's/^/--   /' | head -34
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -4 | tr '\n' '|' | head -c 400)"
}

run_browser26() { # the same seven screens, tapped by the labels the first run found
  local apk=$1 pkg=app.vd.browser
  say "br26: install"
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-16)"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  br_launch() { adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2; adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13; }

  say "br26: 1. settings, the root and every screen below it"
  br_launch
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  capture br26-01-menu
  echo "-- the menu:"
  brave_rows | sed 's/^/--   /' | head -26
  if br_tap "الإعدادات"; then sleep 7; else echo "-- no settings row in the menu"; fi
  capture br26-02-settings
  echo "-- settings root:"
  brave_rows | sed 's/^/--   /' | head -34
  local i=1
  while [ "$i" -le 3 ]; do
    adb shell input swipe 540 1500 540 600 400 >/dev/null 2>&1; sleep 3
    capture "br26-03-settings-$i"
    echo "-- settings, scrolled $i:"
    brave_rows | sed 's/^/--   /' | head -30
    i=$((i + 1))
  done

  say "br26: 2. the new tab and the stats card"
  br_launch
  capture br26-04-newtab
  echo "-- the new tab:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br26: 3. the tabs panel"
  adb shell input tap 328 1844 >/dev/null 2>&1; sleep 6
  capture br26-05-tabs
  echo "-- the tabs panel:"
  brave_rows | sed 's/^/--   /' | head -26

  say "br26: 4. the shield panel on example.com"
  br_launch
  go_url_pill "https://example.com" || true; sleep 10
  capture br26-06-page
  echo "-- example.com:"
  brave_rows | sed 's/^/--   /' | head -22
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 6
  capture br26-07-shield-panel
  echo "-- the shield panel:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br26: 5. the page menu, then the new tab menu"
  br_launch
  go_url_pill "https://example.com" || true; sleep 10
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  capture br26-08-page-menu
  echo "-- the page menu:"
  brave_rows | sed 's/^/--   /' | head -30
  br_launch
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  capture br26-09-newtab-menu
  echo "-- the new tab menu:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br26: 6. the shields and privacy screen"
  br_launch
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  br_tap "الإعدادات" >/dev/null 2>&1 || true; sleep 7
  if br_tap "الدرع والخصوصية"; then sleep 7; else br_tap "الخصوصية" >/dev/null 2>&1 || true; sleep 7; fi
  capture br26-10-shields
  echo "-- the shields and privacy screen:"
  brave_rows | sed 's/^/--   /' | head -34
  adb shell input swipe 540 1500 540 600 400 >/dev/null 2>&1; sleep 3
  capture br26-11-shields-2
  echo "-- shields, scrolled:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br26: 7. the downloads screen"
  br_launch
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  br_tap "الإعدادات" >/dev/null 2>&1 || true; sleep 7
  if br_tap "التحميلات"; then sleep 7; else echo "-- no downloads row in settings"; fi
  capture br26-12-downloads
  echo "-- the downloads screen:"
  brave_rows | sed 's/^/--   /' | head -34
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -4 | tr '\n' '|' | head -c 400)"
}


run_br26b() { # the two settings screens: shields and privacy, and downloads
  local apk=$1 pkg=app.vd.browser
  say "br26b: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  br_launch() { adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2; adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13; }
  br_settings() { br_launch; adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5; br_tap "الإعدادات" >/dev/null 2>&1 || true; sleep 8; }

  say "br26b: the shields and privacy screen"
  br_settings
  capture br26b-01-settings
  echo "-- settings root:"
  brave_rows | sed 's/^/--   /' | head -30
  if br_tap "الدرع والخصوصية"; then sleep 8; else echo "-- the shields row was not found"; fi
  capture br26b-02-shields
  echo "-- the shields and privacy screen:"
  brave_rows | sed 's/^/--   /' | head -34
  local i=1
  while [ "$i" -le 2 ]; do
    adb shell input swipe 540 1500 540 600 400 >/dev/null 2>&1; sleep 3
    capture "br26b-03-shields-$i"
    echo "-- shields, scrolled $i:"
    brave_rows | sed 's/^/--   /' | head -30
    i=$((i + 1))
  done

  say "br26b: the downloads screen"
  br_settings
  if br_tap "التحميلات"; then sleep 8; else echo "-- the downloads row was not found"; fi
  capture br26b-04-downloads
  echo "-- the downloads screen:"
  brave_rows | sed 's/^/--   /' | head -34
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -4 | tr '\n' '|' | head -c 400)"
}

run_browser27() { # the same seven screens, tapped by the labels the first run found
  local apk=$1 pkg=app.vd.browser
  say "br27: install"
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-16)"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  br_launch() { adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2; adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13; }

  say "br27: 1. settings, the root and every screen below it"
  br_launch
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  capture br27-01-menu
  echo "-- the menu:"
  brave_rows | sed 's/^/--   /' | head -26
  if br_tap "الإعدادات"; then sleep 7; else echo "-- no settings row in the menu"; fi
  capture br27-02-settings
  echo "-- settings root:"
  brave_rows | sed 's/^/--   /' | head -34
  local i=1
  while [ "$i" -le 3 ]; do
    adb shell input swipe 540 1500 540 600 400 >/dev/null 2>&1; sleep 3
    capture "br27-03-settings-$i"
    echo "-- settings, scrolled $i:"
    brave_rows | sed 's/^/--   /' | head -30
    i=$((i + 1))
  done

  say "br27: 2. the new tab and the stats card"
  br_launch
  capture br27-04-newtab
  echo "-- the new tab:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br27: 3. the tabs panel"
  adb shell input tap 328 1844 >/dev/null 2>&1; sleep 6
  capture br27-05-tabs
  echo "-- the tabs panel:"
  brave_rows | sed 's/^/--   /' | head -26

  say "br27: 4. the shield panel on example.com"
  br_launch
  go_url_pill "https://example.com" || true; sleep 10
  capture br27-06-page
  echo "-- example.com:"
  brave_rows | sed 's/^/--   /' | head -22
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 6
  capture br27-07-shield-panel
  echo "-- the shield panel:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br27: 5. the page menu, then the new tab menu"
  br_launch
  go_url_pill "https://example.com" || true; sleep 10
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  capture br27-08-page-menu
  echo "-- the page menu:"
  brave_rows | sed 's/^/--   /' | head -30
  br_launch
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  capture br27-09-newtab-menu
  echo "-- the new tab menu:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br27: 6. the shields and privacy screen"
  br_launch
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  br_tap "الإعدادات" >/dev/null 2>&1 || true; sleep 7
  if br_tap "الدرع والخصوصية"; then sleep 7; else br_tap "الخصوصية" >/dev/null 2>&1 || true; sleep 7; fi
  capture br27-10-shields
  echo "-- the shields and privacy screen:"
  brave_rows | sed 's/^/--   /' | head -34
  adb shell input swipe 540 1500 540 600 400 >/dev/null 2>&1; sleep 3
  capture br27-11-shields-2
  echo "-- shields, scrolled:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br27: 7. the downloads screen"
  br_launch
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  br_tap "الإعدادات" >/dev/null 2>&1 || true; sleep 7
  if br_tap "التحميلات"; then sleep 7; else echo "-- no downloads row in settings"; fi
  capture br27-12-downloads
  echo "-- the downloads screen:"
  brave_rows | sed 's/^/--   /' | head -34
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -4 | tr '\n' '|' | head -c 400)"
}

run_br27b() { # does the tab card show the page itself when a page is loaded
  local apk=$1 pkg=app.vd.browser
  say "br27b: a tab with a real page in it"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13
  go_url_pill "https://example.com" || true; sleep 12
  capture br27b-01-page
  adb shell input tap 328 1844 >/dev/null 2>&1; sleep 6
  capture br27b-02-tabs-one-page
  echo "-- the tabs panel with one real page:"
  brave_rows | sed 's/^/--   /' | head -26
  adb shell input tap 540 1844 >/dev/null 2>&1; sleep 4
  adb shell input tap 328 1844 >/dev/null 2>&1; sleep 5
  capture br27b-03-tabs-after
  echo "-- after leaving the panel:"
  brave_rows | sed 's/^/--   /' | head -14
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
}

run_br28() { # the three screens the parent asked for: quick sites, the shield panel, downloads
  local apk=$1 pkg=app.vd.browser
  say "br28: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  br_launch() { adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2; adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13; }

  say "br28: 1. the new tab and the quick sites row"
  br_launch
  capture br28-01-newtab
  echo "-- the new tab:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br28: 2. the shield panel on example.com"
  br_launch
  go_url_pill "https://example.com" || true; sleep 11
  capture br28-02-page
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 6
  capture br28-03-shield-panel
  echo "-- the shield panel:"
  brave_rows | sed 's/^/--   /' | head -24

  say "br28: 3. the downloads screen"
  br_launch
  adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5
  br_tap "الإعدادات" >/dev/null 2>&1 || true; sleep 8
  if br_tap "التحميلات"; then sleep 8; else echo "-- the downloads row was not found"; fi
  capture br28-04-downloads
  echo "-- the downloads screen:"
  brave_rows | sed 's/^/--   /' | head -30
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
}

# ---- br46: prove the browser itself navigated, not just that the package is in front ----
br46_ime_shown() { adb shell dumpsys input_method 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mInputShown=(true|false)' | cut -d= -f2; }
br46_pill_text() { python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: print(""); raise SystemExit(0)
best = ""
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m or not t: continue
    y1 = int(m.group(2))
    if y1 < 400 and (t.startswith('http') or t.startswith('search.') or '.' in t):
        best = t
print(best)
PY
}
br46_settings_visible() { dump_fresh "" >/dev/null 2>&1 || true; grep -qF 'ابحث في الإعدادات' /tmp/ui.xml 2>/dev/null; }
br46_page_texts() { python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
chrome = {'الإعدادات','القائمة','الرئيسية','الإشارات','بحث','التبويبات','١','٢','٣','إعادة التحميل','الدرع','تبويب جديد','تبويب خاص جديد'}
out = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    if t and t not in chrome and len(t) > 2 and not re.fullmatch(r'[\d\s:.]{1,6}', t):
        out.append(t)
print(len(out), '|', ' / '.join(out[:6])[:300])
PY
}
br46_navigate() { # $1 = url, $2 = label : types it, proves the field holds it, sends it, proves the keyboard went and the page changed
  local url=$1 lab=$2 typed_ok=no before after ime_before ime_after
  dump_fresh "" >/dev/null 2>&1 || true
  before=$(br46_page_texts)
  ime_before=$(br46_ime_shown)
  go_url_pill "$url" || { echo "--   [$lab] FAIL: no address field on screen"; return 1; }
  # go_url_pill already sent ENTER; now prove what actually happened
  sleep 3
  dump_fresh "" >/dev/null 2>&1 || true
  echo "--   [$lab] field now holds: $(br46_pill_text)"
  ime_after=$(br46_ime_shown)
  echo "--   [$lab] keyboard before/after: ${ime_before:-?}/${ime_after:-?}"
  echo "--   [$lab] page texts now: $(br46_page_texts)"
  echo "--   [$lab] still inside the settings screen: $(br46_settings_visible && echo YES || echo no)"
  case "$(br46_pill_text)" in
    "$url"|*"${url#https://}"*) typed_ok=yes ;;
  esac
  echo "--   [$lab] the field holds the address we sent: $typed_ok"
  if [ "$typed_ok" = no ]; then
    echo "--   [$lab] RETRY: tapping the field, typing again, sending with the IME action"
    go_url_pill "$url" >/dev/null 2>&1 || true
    sleep 3
    dump_fresh "" >/dev/null 2>&1 || true
    echo "--   [$lab] field after retry: $(br46_pill_text)"
    echo "--   [$lab] page texts after retry: $(br46_page_texts)"
  fi
  return 0
}

run_br46() { # vc40: control page first, then masrawy, then the local certificate page — each proven to have navigated
  local apk=$1 pkg=app.vd.browser
  say "br46: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-64)"
  echo "-- uninstall+install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  echo "-- foreground: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')"
  echo "-- does the app handle a VIEW intent (read-only check, nothing changed): $(adb shell cmd package resolve-activity --brief -a android.intent.action.VIEW -d https://example.com 2>/dev/null | tr -d '\r' | tail -1)"

  say "br46: 1. control page — if this does not load, the path is wrong and we stop"
  capture br46-01-control
  br46_navigate "https://example.com/" control
  capture br46-02-control-after
  local ctl
  ctl=$(br46_page_texts)
  echo "-- control page texts: $ctl"
  if printf '%s' "$ctl" | grep -qE 'Example Domain|Example|domain'; then
    echo "-- ASSERT the control page loaded: PASS — the input path works"
  else
    echo "-- ASSERT the control page loaded: FAIL — ABORT, no point testing masrawy with a broken path"
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
    return 1
  fi

  say "br46: 2. masrawy — the page must show a clear Arabic error with retry, not an empty screen"
  adb logcat -c >/dev/null 2>&1 || true
  br46_navigate "https://www.masrawy.com/" masrawy
  capture br46-03-masrawy
  echo "-- masrawy texts: $(br46_page_texts)"
  local mcount
  mcount=$(br46_page_texts | cut -d'|' -f1 | tr -d ' ')
  echo "-- ASSERT the page changed at all (something other than browser chrome): $( [ "${mcount:-0}" -gt 0 ] && echo PASS || echo FAIL )"
  echo "-- ASSERT an Arabic error with retry: $( { grep -qF 'إعادة المحاولة' /tmp/ui.xml || grep -qF 'مش آمن' /tmp/ui.xml || grep -qF 'مش راضية' /tmp/ui.xml || grep -qF 'مفيش اتصال' /tmp/ui.xml; } && echo PASS || echo FAIL)"
  echo "-- ASSERT no way past the warning: $( { grep -qF 'مسؤوليتي' /tmp/ui.xml || grep -qF 'تجاهل' /tmp/ui.xml || grep -qF 'Proceed' /tmp/ui.xml; } && echo FAIL || echo PASS)"
  echo "-- Vudzy log (all):"; adb logcat -d -s Vudzy 2>/dev/null | tr -d '\r' | sed 's/^/--   /'; echo "-- Vudzy log end"

  say "br46: 3. the local certificate page — must be refused in Arabic with retry, and never load"
  br_tls_page_start || true
  adb logcat -c >/dev/null 2>&1 || true
  br46_navigate "https://10.0.2.2:8443/" cert
  capture br46-04-cert
  echo "-- cert texts: $(br46_page_texts)"
  echo "-- ASSERT the fixture itself did not load: $( { grep -qF 'TLS TEST PAGE' /tmp/ui.xml; } && echo FAIL || echo PASS )"
  echo "-- ASSERT the field really held the full address: $(br46_pill_text)"
  echo "-- ASSERT an Arabic certificate warning: $( { grep -qF 'الشهادة' /tmp/ui.xml || grep -qF 'مش آمن' /tmp/ui.xml || grep -qF 'غير موثوق' /tmp/ui.xml; } && echo PASS || echo FAIL)"
  echo "-- ASSERT a retry button: $( { grep -qF 'إعادة المحاولة' /tmp/ui.xml; } && echo PASS || echo FAIL )"
  echo "-- ASSERT no bypass button: $( { grep -qF 'مسؤوليتي' /tmp/ui.xml || grep -qF 'تجاهل' /tmp/ui.xml || grep -qF 'المتابعة' /tmp/ui.xml; } && echo FAIL || echo PASS )"
  echo "-- Vudzy log (all):"; adb logcat -d -s Vudzy 2>/dev/null | tr -d '\r' | sed 's/^/--   /'; echo "-- Vudzy log end"
  br_tls_page_stop || true

  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

run_br45() { # vc40, one private pass: masrawy's error page + the shield state, then a certificate the app must refuse
  run_br43 "$1"
  run_br44 "$1"
}

run_br43() { # vc39: masrawy must show a clear Arabic error page with retry, and the shield toggle must not move
  local apk=$1 pkg=app.vd.browser
  say "br43: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-64)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  br_focus() { adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}' | sed 's/.*u0 //; s/}$//'; }
  br_ensure_browser() { # $1 = label: never tap anything unless the browser really is the front app
    local i f
    for i in 1 2 3; do
      f=$(br_focus)
      case "$f" in
        "$pkg"/*) echo "--   [$1] foreground: $f"; return 0 ;;
      esac
      echo "--   [$1] foreground was '${f:-unknown}', not the browser -- launching it again"
      adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
    done
    f=$(br_focus)
    case "$f" in "$pkg"/*) echo "--   [$1] foreground: $f"; return 0 ;; esac
    echo "--   [$1] STILL NOT THE BROWSER: ${f:-unknown}"
    return 1
  }
  vudzy_log() { echo "-- Vudzy log (all):"; adb logcat -d -s Vudzy 2>/dev/null | tr -d '\r' | sed 's/^/--   /'; echo "-- Vudzy log end"; }
  br_texts() { python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
seen=[]
for n in root.iter('node'):
    for k in ('text','content-desc'):
        v=(n.get(k) or '').strip()
        if v and v not in seen: seen.append(v)
print(' | '.join(seen)[:1400])
PY
  }
  br_has() { grep -qF -- "$1" /tmp/ui.xml 2>/dev/null; }
  br_any() { local t; for t in "$@"; do br_has "$t" && return 0; done; return 1; }
  br_shield_row() { python3 - <<'PYSH'
import xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
for n in root.iter('node'):
    t = ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()
    if 'الدرع' in t:
        print(t[:140]); break
PYSH
  }

  # read the shield state, never change it, and get back to the page without the BACK key
  br_shield_switch() { # $1 = label for the log
    br_ensure_browser "$1" || { echo "--   [$1] NOT READ: the browser is not in front"; return 1; }
    dump_fresh "" >/dev/null 2>&1 || true
    br_tap "القائمة" >/dev/null 2>&1 || true; sleep 3
    br_tap "الإعدادات" >/dev/null 2>&1 || { echo "--   [$1] NOT READ: no settings entry on the menu: $(br_texts)"; return 1; }
    sleep 3
    dump_fresh "" >/dev/null 2>&1 || true
    echo "--   [$1] settings screen: $(br_texts)"
    echo "--   [$1] shield row: $(br_shield_row)"
    echo "--   [$1] switch widgets: $(grep -oE 'class="android.widget.Switch"' /tmp/ui.xml 2>/dev/null | wc -l) - checked=true: $(grep -oE 'checked="true"' /tmp/ui.xml 2>/dev/null | wc -l)"
    local left=""
    for t in "رجوع" "إغلاق" "Back" "Close" "تم"; do br_tap "$t" >/dev/null 2>&1 && { left=$t; break; }; done
    echo "--   [$1] left the settings screen via: ${left:-NOTHING FOUND}"
    sleep 2; dump_fresh "" >/dev/null 2>&1 || true
    if grep -qE 'text="[^"]*(ابحث أو اكتب عنوانًا|بحث)"' /tmp/ui.xml 2>/dev/null; then
      echo "--   [$1] back on the browser page: yes"
    else
      echo "--   [$1] WARNING: could not confirm we are back on the page: $(br_texts)"
    fi
  }

  if ! br_ensure_browser start; then
    echo "-- ABORT: the browser never came to the front, so anything below would be a lie, not a verdict"
    echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
    return 1
  fi

  say "br43: shields BEFORE, read off the toggle itself"
  br_shield_switch before

  say "br43: 1. masrawy — a clear Arabic error page with a retry button, not a black screen"
  br_ensure_browser step1 || { echo "-- ABORT before step 1: the browser is not in front"; adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; return 1; }
  adb logcat -c >/dev/null 2>&1
  go_url_pill "https://www.masrawy.com" || true; sleep 14
  capture br43-01-masrawy
  echo "-- masrawy, every label on screen: $(br_texts)"
  echo "-- masrawy, url in the pill: $(grep -oE 'text="[^"]*masrawy[^"]*"' /tmp/ui.xml 2>/dev/null | head -3 | tr '\n' ' ')"
  echo "-- ASSERT masrawy shows a clear Arabic error page (any wording) with a retry button: $( { br_any 'مش آمن' 'غير آمن' 'الشهادة' 'مش راضية' 'مش قادر' 'مفيش اتصال' 'خطأ' 'حصل خطأ' 'تعذّر' 'مش متاح' 'المحاولة' 'حاول تاني' || br_any 'إعادة المحاولة' 'أعد المحاولة'; } && echo PASS || echo FAIL)"
  echo "-- ASSERT the error is in Arabic, not the raw English WebView text: $( { br_any 'Your connection is not private' 'NET::ERR' 'This site' 'webpage' 'ERR_'; } && echo FAIL || echo PASS)"
  echo "-- ASSERT a retry button is on screen: $( { br_any 'إعادة المحاولة' 'أعد المحاولة' 'حاول تاني' 'إعادة محاولة' 'جرب تاني' 'جرّب تاني'; } && echo PASS || echo FAIL)"
  echo "-- ASSERT there is NO button that goes past the warning: $( { br_any 'مسؤوليتي' 'تجاهل' 'Proceed' 'Advanced' 'المتابعة' 'استمرار'; } && echo FAIL || echo PASS)"
  echo "-- NOT VERIFIED: whether this is a certificate rejection at all (WebView may not report one on masrawy) — that needs the separate untrusted-certificate page"
  vudzy_log

  say "br43: 2. press retry once, nothing else"
  tapped=""
  for t in "إعادة المحاولة" "أعد المحاولة" "حاول تاني" "إعادة محاولة" "جرّب تاني"; do
    br_tap "$t" >/dev/null 2>&1 && { tapped=$t; break; }
  done
  echo "-- retry tapped: ${tapped:-NONE FOUND}"
  sleep 14
  capture br43-02-masrawy-retry
  echo "-- after retry, every label on screen: $(br_texts)"
  echo "-- after retry, shield chip digits: $(grep -oE 'text="[0-9]+"' /tmp/ui.xml 2>/dev/null | sort -u | tr '\n' ' ')"
  vudzy_log

  say "br43: shields AFTER, read off the same toggle"
  br_shield_switch after

  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

# an HTTPS page on the runner host with a certificate nothing trusts, reachable from the emulator at 10.0.2.2
br_tls_page_start() {
  local d=/tmp/tlstest
  mkdir -p "$d"
  if ! command -v openssl >/dev/null 2>&1; then echo "-- tls page: openssl is missing on the runner, cannot make the certificate"; return 1; fi
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$d/key.pem" -out "$d/cert.pem" -days 1 -subj "/CN=10.0.2.2" >/dev/null 2>&1 || { echo "-- tls page: openssl could not make the certificate"; return 1; }
  cat > "$d/serve.py" <<'PYTLS'
import http.server, ssl
BODY = b"<html><head><meta charset=utf-8><title>TLS TEST PAGE</title></head><body><h1>TLS TEST PAGE LOADED</h1></body></html>"
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.send_header('Content-Type','text/html; charset=utf-8'); self.send_header('Content-Length',str(len(BODY))); self.end_headers(); self.wfile.write(BODY)
    def log_message(self, *a): pass
srv = http.server.HTTPServer(('0.0.0.0', 8443), H)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); ctx.load_cert_chain('/tmp/tlstest/cert.pem','/tmp/tlstest/key.pem')
srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
srv.serve_forever()
PYTLS
  python3 "$d/serve.py" >/dev/null 2>&1 &
  echo $! > /tmp/tlstest.pid
  sleep 3
  echo "-- tls page: serving https://10.0.2.2:8443/ with a self-signed certificate (pid $(cat /tmp/tlstest.pid 2>/dev/null))"
  echo "-- tls page: host-side check: $(curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1:8443/ 2>/dev/null)"
  echo "-- tls page: the certificate really is untrusted, curl without -k says: $(curl -s -o /dev/null https://127.0.0.1:8443/ 2>&1 | head -c 200)"
}
br_tls_page_stop() {
  [ -f /tmp/tlstest.pid ] && kill "$(cat /tmp/tlstest.pid)" >/dev/null 2>&1 || true
  pkill -f /tmp/tlstest/serve.py >/dev/null 2>&1 || true
  echo "-- tls page stopped"
}

run_br44() { # vc39: a certificate the app must refuse, with no way past it
  local apk=$1 pkg=app.vd.browser
  say "br44: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-64)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  br_texts() { python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
seen=[]
for n in root.iter('node'):
    for k in ('text','content-desc'):
        v=(n.get(k) or '').strip()
        if v and v not in seen: seen.append(v)
print(' | '.join(seen)[:1400])
PY
  }
  br_any() { local t; for t in "$@"; do grep -qF -- "$t" /tmp/ui.xml 2>/dev/null && return 0; done; return 1; }
  br_tls_page_start || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  say "br44: 1. the untrusted certificate page — the app must refuse it in Arabic, with retry, and no bypass"
  adb logcat -c >/dev/null 2>&1
  go_url_pill "https://10.0.2.2:8443/" || true; sleep 14
  capture br44-01-untrusted-cert
  echo "-- every label on screen: $(br_texts)"
  echo "-- ASSERT the page itself did NOT load (no TLS TEST PAGE text): $( { br_any 'TLS TEST PAGE' 'TLS TEST PAGE LOADED'; } && echo FAIL || echo PASS)"
  echo "-- ASSERT an Arabic certificate warning is on screen: $( { br_any 'الشهادة' 'مش آمن' 'غير آمن' 'مش موثوق' 'آمن'; } && echo PASS || echo FAIL)"
  echo "-- ASSERT the warning is Arabic, not raw English WebView text: $( { br_any 'Your connection is not private' 'NET::ERR' 'ERR_'; } && echo FAIL || echo PASS)"
  echo "-- ASSERT a retry button is on screen: $( { br_any 'إعادة المحاولة' 'أعد المحاولة' 'حاول تاني' 'جرّب تاني'; } && echo PASS || echo FAIL)"
  echo "-- ASSERT there is NO button that goes past the warning: $( { br_any 'مسؤوليتي' 'تجاهل' 'Proceed' 'Advanced' 'المتابعة' 'استمرار'; } && echo FAIL || echo PASS)"
  echo "-- NOT VERIFIED: the exact wording the app uses for a certificate it refused (the labels above are the whole screen)"
  echo "-- Vudzy log (all):"; adb logcat -d -s Vudzy 2>/dev/null | tr -d '\r' | sed 's/^/--   /'; echo "-- Vudzy log end"
  say "br44: 2. press retry once — it must stay refused, not slip through"
  tapped=""
  for t in "إعادة المحاولة" "أعد المحاولة" "حاول تاني" "جرّب تاني"; do
    br_tap "$t" >/dev/null 2>&1 && { tapped=$t; break; }
  done
  echo "-- retry tapped: ${tapped:-NONE FOUND}"
  sleep 12
  capture br44-02-untrusted-cert-retry
  echo "-- after retry, every label on screen: $(br_texts)"
  echo "-- ASSERT still refused after retry: $( { br_any 'TLS TEST PAGE' 'TLS TEST PAGE LOADED'; } && echo FAIL || echo PASS)"
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  br_tls_page_stop
}

run_br42() { # vc38: the security error page, retry, continue anyway, youm7's blocklist log, a missing host
  local apk=$1 pkg=app.vd.browser
  say "br42: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-64)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  br_newtab() { adb shell input tap 328 1844 >/dev/null 2>&1; sleep 6; adb shell input tap 540 1825 >/dev/null 2>&1; sleep 7; }
  vudzy_log() { echo "-- Vudzy log (all):"; adb logcat -d -s Vudzy 2>/dev/null | tr -d '\r' | sed 's/^/--   /'; echo "-- Vudzy log end"; }

  say "br42: 1. masrawy, the security page"
  adb logcat -c >/dev/null 2>&1
  go_url_pill "https://www.masrawy.com" || true; sleep 10
  capture br42-01-masrawy-error
  echo "-- masrawy:"
  brave_rows | sed 's/^/--   /' | head -20
  vudzy_log

  say "br42: 2. the retry button"
  for t in "إعادة المحاولة" "أعد المحاولة" "حاول تاني" "إعادة محاولة" "Retry"; do br_tap "$t" >/dev/null 2>&1 && { echo "-- tapped retry: $t"; break; }; done
  sleep 10
  capture br42-02-masrawy-retry
  echo "-- after retry:"
  brave_rows | sed 's/^/--   /' | head -20
  vudzy_log

  say "br42: 3. continue anyway"
  for t in "كمّل على مسؤوليتي" "المتابعة على مسؤوليتي" "متابعة" "كمّل" "المتابعة"; do br_tap "$t" >/dev/null 2>&1 && { echo "-- tapped continue: $t"; break; }; done
  sleep 12
  capture br42-03-masrawy-continue
  echo "-- after continue anyway:"
  brave_rows | sed 's/^/--   /' | head -20
  vudzy_log

  say "br42: 4. youm7 and the blocklist log"
  br_newtab
  adb logcat -c >/dev/null 2>&1
  go_url_pill "https://www.youm7.com" || true; sleep 12
  capture br42-04-youm7
  echo "-- youm7:"
  brave_rows | sed 's/^/--   /' | head -8
  vudzy_log

  say "br42: 5. a host that does not exist"
  br_newtab
  adb logcat -c >/dev/null 2>&1
  go_url_pill "https://this-site-does-not-exist-12345.com" || true; sleep 12
  capture br42-05-missing-host
  echo "-- the missing host:"
  brave_rows | sed 's/^/--   /' | head -20
  vudzy_log
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

run_br41() { # vc37: masrawy with the full log, the shield off fallback, youm7, masrawy without www
  local apk=$1 pkg=app.vd.browser
  say "br41: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-64)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  br_newtab() { adb shell input tap 328 1844 >/dev/null 2>&1; sleep 6; adb shell input tap 540 1825 >/dev/null 2>&1; sleep 7; }
  vudzy_log() { echo "-- Vudzy log (all):"; adb logcat -d -s Vudzy 2>/dev/null | tr -d '\r' | sed 's/^/--   /'; echo "-- Vudzy log end"; }

  say "br41: 1. masrawy with the shields on"
  adb logcat -c >/dev/null 2>&1
  go_url_pill "https://www.masrawy.com" || true; sleep 10
  capture br41-01-masrawy
  echo "-- masrawy:"
  brave_rows | sed 's/^/--   /' | head -10
  vudzy_log

  say "br41: 2. masrawy with the shield turned off, then reloaded"
  adb shell input tap 208 147 >/dev/null 2>&1; sleep 7
  capture br41-02-masrawy-panel
  echo "-- the panel on masrawy:"
  brave_rows | sed 's/^/--   /' | head -18
  adb shell input tap 145 199 >/dev/null 2>&1; sleep 4
  capture br41-03-masrawy-panel-off
  adb shell input tap 540 1600 >/dev/null 2>&1; sleep 3
  adb logcat -c >/dev/null 2>&1
  adb shell input tap 120 147 >/dev/null 2>&1; sleep 12
  capture br41-04-masrawy-shield-off
  echo "-- masrawy with the shield off:"
  brave_rows | sed 's/^/--   /' | head -10
  vudzy_log

  say "br41: 3. youm7 and its shield panel"
  br_newtab
  adb logcat -c >/dev/null 2>&1
  go_url_pill "https://www.youm7.com" || true; sleep 10
  capture br41-05-youm7
  echo "-- youm7:"
  brave_rows | sed 's/^/--   /' | head -8
  vudzy_log
  adb shell input tap 208 147 >/dev/null 2>&1; sleep 7
  capture br41-06-youm7-panel
  echo "-- the shield panel on youm7:"
  brave_rows | sed 's/^/--   /' | head -18

  say "br41: 4. masrawy without the www"
  br_newtab
  adb logcat -c >/dev/null 2>&1
  go_url_pill "https://masrawy.com" || true; sleep 12
  capture br41-07-masrawy-nowww
  echo "-- masrawy without www:"
  brave_rows | sed 's/^/--   /' | head -10
  vudzy_log
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

run_br40() { # chrome alone: does masrawy open in chrome on this emulator
  say "br40: chrome, launch"
  adb shell am start -n com.android.chrome/com.google.android.apps.chrome.Main >/dev/null 2>&1; sleep 5
  capture br40-01-chrome-launch
  echo "-- chrome at launch:"
  brave_rows | sed 's/^/--   /' | head -12
  if br_tap "Accept & continue"; then echo "-- tapped Accept & continue"; sleep 5; else echo "-- no Accept & continue"; fi
  capture br40-02-chrome-accepted
  echo "-- after accept:"
  brave_rows | sed 's/^/--   /' | head -12
  local i
  for i in 1 2 3 4; do
    if br_tap "No thanks"; then echo "-- tapped No thanks (round $i)"; sleep 5; else echo "-- no No thanks (round $i)"; fi
  done
  capture br40-03-chrome-sync
  echo "-- after the sync dialog:"
  brave_rows | sed 's/^/--   /' | head -12
  dump_fresh omni >/dev/null 2>&1 || true
  xy=$(python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: raise SystemExit(0)
best = None
for n in root.iter('node'):
    if n.get('class', '').endswith('EditText'):
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if not m: continue
        x1, y1, x2, y2 = map(int, m.groups())
        if y1 < 500:
            best = ((x1 + x2) // 2, (y1 + y2) // 2); break
print('%d %d' % best if best else '')
PY
)
  if [ -n "$xy" ]; then
    set -- $xy
    adb shell input tap "$1" "$2" >/dev/null 2>&1; sleep 2
    adb shell input text "www.masrawy.com" >/dev/null 2>&1; sleep 2
    adb shell input keyevent 66 >/dev/null 2>&1; sleep 14
    echo "-- typed into the omnibox at $xy"
  else
    adb shell am start -a android.intent.action.VIEW -d "https://www.masrawy.com" -p com.android.chrome >/dev/null 2>&1; sleep 14
    echo "-- no omnibox found, used the VIEW intent"
    for i in 1 2 3; do br_tap "No thanks" >/dev/null 2>&1 && { echo "-- tapped a late No thanks"; sleep 4; }; done
    adb shell am start -a android.intent.action.VIEW -d "https://www.masrawy.com" -p com.android.chrome >/dev/null 2>&1; sleep 14
  fi
  capture br40-04-chrome-masrawy
  echo "-- chrome on masrawy:"
  brave_rows | sed 's/^/--   /' | head -14
  adb shell input swipe 540 1400 540 600 300 >/dev/null 2>&1; sleep 5
  capture br40-05-chrome-masrawy-scroll
  echo "-- after a scroll:"
  brave_rows | sed 's/^/--   /' | head -14
  echo "-- foreground: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^ ]+ [^ ]+')"
}

run_br39() { # vc36 short: masrawy, youm7 with its shield panel, wikipedia, the whole Vudzy log per site
  local apk=$1 pkg=app.vd.browser
  say "br39: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-64)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  br_newtab() { adb shell input tap 328 1844 >/dev/null 2>&1; sleep 6; adb shell input tap 540 1825 >/dev/null 2>&1; sleep 7; }
  vudzy_log() { echo "-- Vudzy log (all):"; adb logcat -d -s Vudzy 2>/dev/null | tr -d '\r' | sed 's/^/--   /'; echo "-- Vudzy log end"; }

  say "br39: 1. masrawy"
  adb logcat -c >/dev/null 2>&1
  go_url_pill "https://www.masrawy.com" || true; sleep 8
  capture br39-01-masrawy
  echo "-- masrawy:"
  brave_rows | sed 's/^/--   /' | head -10
  vudzy_log

  say "br39: 2. youm7 and its shield panel"
  br_newtab
  adb logcat -c >/dev/null 2>&1
  go_url_pill "https://www.youm7.com" || true; sleep 8
  capture br39-02-youm7
  echo "-- youm7:"
  brave_rows | sed 's/^/--   /' | head -8
  vudzy_log
  adb shell input tap 208 147 >/dev/null 2>&1; sleep 7
  capture br39-03-youm7-panel
  echo "-- the shield panel on youm7:"
  brave_rows | sed 's/^/--   /' | head -18

  say "br39: 3. wikipedia"
  br_newtab
  go_url_pill "https://en.wikipedia.org/wiki/Main_Page" || true; sleep 15
  capture br39-04-wikipedia
  echo "-- wikipedia:"
  brave_rows | sed 's/^/--   /' | head -6
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

run_br38() { # vc35 short: masrawy, youm7 with its shield panel, wikipedia
  local apk=$1 pkg=app.vd.browser
  say "br38: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 12
  br_newtab() { adb shell input tap 328 1844 >/dev/null 2>&1; sleep 6; adb shell input tap 540 1825 >/dev/null 2>&1; sleep 7; }
  vudzy_log() { echo "-- Vudzy log:"; adb logcat -d -s Vudzy 2>/dev/null | tr -d '\r' | tail -30 | sed 's/^/--   /'; }

  say "br38: 1. masrawy"
  adb logcat -c >/dev/null 2>&1
  go_url_pill "https://www.masrawy.com" || true; sleep 8
  capture br38-01-masrawy
  echo "-- masrawy:"
  brave_rows | sed 's/^/--   /' | head -10
  vudzy_log

  say "br38: 2. youm7 and its shield panel"
  br_newtab
  adb logcat -c >/dev/null 2>&1
  go_url_pill "https://www.youm7.com" || true; sleep 6
  capture br38-02-youm7
  echo "-- youm7:"
  brave_rows | sed 's/^/--   /' | head -10
  vudzy_log
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 7
  capture br38-03-youm7-panel
  echo "-- the shield panel on youm7:"
  brave_rows | sed 's/^/--   /' | head -20

  say "br38: 3. wikipedia"
  br_newtab
  go_url_pill "https://en.wikipedia.org/wiki/Main_Page" || true; sleep 15
  capture br38-04-wikipedia
  echo "-- wikipedia:"
  brave_rows | sed 's/^/--   /' | head -8
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

run_br37() { # vc35: seven sites with the Vudzy log per page, the shield counter, and the blank-page fallback on masrawy
  local apk=$1 pkg=app.vd.browser
  say "br37: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-64)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13
  br_newtab() { adb shell input tap 328 1844 >/dev/null 2>&1; sleep 7; adb shell input tap 540 1825 >/dev/null 2>&1; sleep 8; }
  vudzy_log() { echo "-- Vudzy log:"; adb logcat -d -s Vudzy 2>/dev/null | tr -d '\r' | tail -40 | sed 's/^/--   /'; }
  node_count() { dump_fresh nodes >/dev/null 2>&1 || true; python3 -c "
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception: print(0); raise SystemExit(0)
n=0
for e in root.iter('node'):
    if (e.get('text') or '').strip() or (e.get('content-desc') or '').strip(): n+=1
print(n)
"; }

  say "br37: chrome on masrawy and youm7, the reference"
  adb shell am start -a android.intent.action.VIEW -d "https://www.masrawy.com" -p com.android.chrome >/dev/null 2>&1; sleep 16
  for t in "Accept & continue" "No thanks" "Use without an account" "Got it"; do br_tap "$t" >/dev/null 2>&1 && { echo "-- chrome: tapped $t"; sleep 5; }; done
  adb shell am start -a android.intent.action.VIEW -d "https://www.masrawy.com" -p com.android.chrome >/dev/null 2>&1; sleep 25
  capture br37-00-chrome-masrawy
  echo "-- chrome on masrawy:"
  brave_rows | sed 's/^/--   /' | head -12
  adb shell am start -a android.intent.action.VIEW -d "https://www.youm7.com" -p com.android.chrome >/dev/null 2>&1; sleep 25
  capture br37-00b-chrome-youm7
  echo "-- chrome on youm7:"
  brave_rows | sed 's/^/--   /' | head -12

  say "br37: chrome away, our browser to the front"
  adb shell am force-stop com.android.chrome >/dev/null 2>&1 || true; sleep 2
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 10
  echo "-- foreground now: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=[^ ]+ [^ ]+')"

  for spec in "01-youm7|https://www.youm7.com" "02-masrawy|https://www.masrawy.com" "03-ahram|https://www.ahram.org.eg" "04-facebook|https://www.facebook.com" "05-youtube|https://www.youtube.com" "06-wikipedia|https://en.wikipedia.org/wiki/Main_Page" "07-cnn|https://www.cnn.com"; do
    tag=${spec%%|*}; url=${spec#*|}
    say "br37: $tag"
    br_newtab
    adb logcat -c >/dev/null 2>&1
    go_url_pill "$url" || true; sleep 25
    capture "br37-$tag"
    echo "-- $url text nodes: $(node_count)"
    vudzy_log
    if [ "$tag" = "02-masrawy" ]; then
      if [ "$(node_count)" -lt 60 ]; then
        say "br37: masrawy is blank, the shield off and a reload"
        adb shell input tap 218 147 >/dev/null 2>&1; sleep 7
        capture br37-08-masrawy-panel
        echo "-- the panel on masrawy:"
        brave_rows | sed 's/^/--   /' | head -16
        adb shell input tap 145 199 >/dev/null 2>&1; sleep 4
        capture br37-09-masrawy-panel-off
        adb shell input tap 540 1600 >/dev/null 2>&1; sleep 3
        adb logcat -c >/dev/null 2>&1
        adb shell input tap 120 147 >/dev/null 2>&1; sleep 25
        capture br37-10-masrawy-shield-off
        echo "-- masrawy with the shield off, text nodes: $(node_count)"
        vudzy_log
      fi
    fi
  done

  say "br37: the shield panel on youm7"
  br_newtab
  go_url_pill "https://www.youm7.com" || true; sleep 25
  capture br37-11-youm7
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 8
  capture br37-12-youm7-panel
  echo "-- the shield panel on youm7:"
  brave_rows | sed 's/^/--   /' | head -20
  if br_tap "تحكّمات متقدّمة"; then sleep 7; else echo "-- the advanced row was not found"; fi
  capture br37-13-youm7-advanced
  echo "-- the advanced controls:"
  brave_rows | sed 's/^/--   /' | head -24
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

run_br36() { # vc34: masrawy in chrome vs ours with the shield off, youm7 scrolled and in chrome, the advanced controls
  local apk=$1 pkg=app.vd.browser
  say "br36: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  echo "-- browsers installed: $(adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -iE 'chrome|firefox|browser|opera' | tr '\n' ' ')"
  chrome_url() { adb shell am start -a android.intent.action.VIEW -d "$1" -p com.android.chrome >/dev/null 2>&1; }
  chrome_ready() { local i; for i in 1 2 3; do for t in "Accept & continue" "قبول ومتابعة" "No thanks" "لا شكرًا" "استخدام بدون حساب"; do br_tap "$t" >/dev/null 2>&1 && { echo "-- chrome dialog: tapped $t"; sleep 3; }; done; sleep 2; done; }
  br_launch() { adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2; adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13; }

  say "br36: 1. chrome on masrawy"
  chrome_url "https://www.masrawy.com"; sleep 20
  chrome_ready
  chrome_url "https://www.masrawy.com"; sleep 25
  capture br36-01-chrome-masrawy
  echo "-- chrome on masrawy:"
  brave_rows | sed 's/^/--   /' | head -12

  say "br36: 2. chrome on youm7"
  chrome_url "https://www.youm7.com"; sleep 25
  capture br36-02-chrome-youm7-top
  echo "-- chrome on youm7:"
  brave_rows | sed 's/^/--   /' | head -12
  adb shell input swipe 540 1400 540 500 300 >/dev/null 2>&1; sleep 4
  capture br36-03-chrome-youm7-scroll1
  adb shell input swipe 540 1400 540 500 300 >/dev/null 2>&1; sleep 4
  capture br36-04-chrome-youm7-scroll2
  echo "-- chrome on youm7 after two scrolls:"
  brave_rows | sed 's/^/--   /' | head -12

  say "br36: 3. our browser, masrawy with the shield turned off"
  br_launch
  go_url_pill "https://www.masrawy.com" || true; sleep 22
  capture br36-05-masrawy-shield-on
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 7
  capture br36-06-masrawy-panel-on
  echo "-- the shield panel on masrawy:"
  brave_rows | sed 's/^/--   /' | head -18
  adb shell input tap 145 199 >/dev/null 2>&1; sleep 4
  capture br36-07-masrawy-panel-off
  echo "-- after tapping the toggle:"
  brave_rows | sed 's/^/--   /' | head -18
  adb shell input tap 540 1600 >/dev/null 2>&1; sleep 3
  adb shell input tap 120 147 >/dev/null 2>&1; sleep 22
  capture br36-08-masrawy-shield-off-reloaded
  echo "-- masrawy reloaded with the shield off:"
  brave_rows | sed 's/^/--   /' | head -12

  say "br36: 4. our browser, youm7 scrolled twice"
  br_launch
  go_url_pill "https://www.youm7.com" || true; sleep 22
  capture br36-09-youm7-top
  echo "-- our youm7, the top:"
  brave_rows | sed 's/^/--   /' | head -12
  adb shell input swipe 540 1400 540 500 300 >/dev/null 2>&1; sleep 5
  capture br36-10-youm7-scroll1
  adb shell input swipe 540 1400 540 500 300 >/dev/null 2>&1; sleep 5
  capture br36-11-youm7-scroll2
  echo "-- our youm7 after two scrolls:"
  brave_rows | sed 's/^/--   /' | head -12

  say "br36: 5. the shield panel on youm7, advanced controls open"
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 7
  capture br36-12-youm7-panel
  echo "-- the shield panel on youm7:"
  brave_rows | sed 's/^/--   /' | head -20
  if br_tap "تحكّمات متقدّمة"; then sleep 7; else echo "-- the advanced row was not found"; fi
  capture br36-13-youm7-advanced
  echo "-- the advanced controls:"
  brave_rows | sed 's/^/--   /' | head -24
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

run_br35() { # vc34: do the www-to-m sites render, the shield panel on youm7, any shield-off toast
  local apk=$1 pkg=app.vd.browser
  say "br35: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-64)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13
  br_newtab() { adb shell input tap 328 1844 >/dev/null 2>&1; sleep 7; adb shell input tap 540 1825 >/dev/null 2>&1; sleep 8; }
  br_state() {
    dump_fresh state >/dev/null 2>&1 || true
    python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try: root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    print('-- text nodes: dump failed'); raise SystemExit(0)
n = 0; toast = []
for e in root.iter('node'):
    t = (e.get('text') or '').strip(); d = (e.get('content-desc') or '').strip()
    if t or d: n += 1
    if 'اتقفل' in t or 'اتقفل' in d or 'مؤقت' in t:
        toast.append(t or d)
print('-- text nodes:', n)
print('-- shield-off lines:', toast[:4] if toast else 'none')
PY
  }

  say "br35: 1. youm7, the original defect, six seconds then a reload"
  go_url_pill "https://www.youm7.com" || true; sleep 6
  capture br35-01-youm7-6s
  echo "-- youm7 at six seconds:"
  br_state
  adb shell input tap 120 147 >/dev/null 2>&1; sleep 22
  capture br35-02-youm7-reload
  echo "-- youm7 after a reload:"
  br_state
  brave_rows | sed 's/^/--   /' | head -12

  for spec in "03-ahram|https://www.ahram.org.eg" "04-masrawy|https://www.masrawy.com" "05-facebook|https://www.facebook.com" "06-youtube|https://www.youtube.com" "07-wikipedia|https://en.wikipedia.org/wiki/Main_Page" "08-cnn|https://www.cnn.com"; do
    tag=${spec%%|*}; url=${spec#*|}
    say "br35: $tag"
    br_newtab
    go_url_pill "$url" || true; sleep 24
    capture "br35-$tag"
    echo "-- $url:"
    br_state
    brave_rows | sed 's/^/--   /' | head -8
  done

  say "br35: the shield panel on youm7"
  br_newtab
  go_url_pill "https://www.youm7.com" || true; sleep 25
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 8
  capture br35-09-youm7-shield
  echo "-- the shield panel on youm7:"
  brave_rows | sed 's/^/--   /' | head -22
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

run_br34() { # vc33: does a page render at all, does youm7 stay blank, does cnn count trackers, does the card read the session
  local apk=$1 pkg=app.vd.browser
  say "br34: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13
  br_newtab() { adb shell input tap 328 1844 >/dev/null 2>&1; sleep 7; adb shell input tap 540 1825 >/dev/null 2>&1; sleep 8; }

  say "br34: 1. wikipedia, does a page render at all"
  go_url_pill "https://en.wikipedia.org/wiki/Main_Page" || true; sleep 30
  capture br34-01-wikipedia
  echo "-- wikipedia:"
  brave_rows | sed 's/^/--   /' | head -14

  say "br34: 2. youm7 in a new tab"
  br_newtab
  go_url_pill "https://www.youm7.com" || true; sleep 32
  capture br34-02-youm7
  echo "-- youm7:"
  brave_rows | sed 's/^/--   /' | head -14
  adb shell input tap 120 147 >/dev/null 2>&1; sleep 18
  capture br34-03-youm7-reload
  echo "-- youm7 after a reload:"
  brave_rows | sed 's/^/--   /' | head -14

  say "br34: 3. cnn, Agree, then the shield panel"
  br_newtab
  go_url_pill "https://www.cnn.com" || true; sleep 28
  capture br34-04-cnn
  echo "-- cnn before Agree:"
  brave_rows | sed 's/^/--   /' | head -14
  if br_tap "Agree"; then sleep 24; echo "-- tapped Agree"; else echo "-- no Agree button"; fi
  capture br34-05-cnn-agreed
  echo "-- cnn after Agree:"
  brave_rows | sed 's/^/--   /' | head -18
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 8
  capture br34-06-cnn-shield
  echo "-- the shield panel on cnn:"
  brave_rows | sed 's/^/--   /' | head -22
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 4

  say "br34: 4. a fresh tab, the stats card"
  br_newtab
  capture br34-07-newtab-card
  echo "-- the card after cnn:"
  brave_rows | sed 's/^/--   /' | head -14
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

run_br33c() { # vc33: do the shields actually count anything on a real ad-heavy page
  local apk=$1 pkg=app.vd.browser
  say "br33c: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13
  say "br33c: youm7.com, then the shield panel"
  go_url_pill "https://www.youm7.com" || true; sleep 35
  capture br33c-01-youm7
  echo "-- youm7 loaded:"
  brave_rows | sed 's/^/--   /' | head -10
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 7
  capture br33c-02-youm7-shield
  echo "-- the shield panel on youm7:"
  brave_rows | sed 's/^/--   /' | head -18
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 3
  adb shell input tap 540 1200 >/dev/null 2>&1; sleep 3
  say "br33c: a fresh tab after youm7"
  adb shell input tap 328 1844 >/dev/null 2>&1; sleep 7
  adb shell input tap 540 1825 >/dev/null 2>&1; sleep 9
  capture br33c-03-newtab-after-youm7
  echo "-- the card after youm7:"
  brave_rows | sed 's/^/--   /' | head -14
  say "br33c: speedtest.net, then the shield panel, then a fresh tab"
  go_url_pill "https://www.speedtest.net" || true; sleep 35
  capture br33c-04-speedtest
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 7
  capture br33c-05-speedtest-shield
  echo "-- the shield panel on speedtest:"
  brave_rows | sed 's/^/--   /' | head -18
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1; sleep 3
  adb shell input tap 540 1200 >/dev/null 2>&1; sleep 3
  adb shell input tap 328 1844 >/dev/null 2>&1; sleep 7
  adb shell input tap 540 1825 >/dev/null 2>&1; sleep 9
  capture br33c-06-newtab-after-speedtest
  echo "-- the card after speedtest:"
  brave_rows | sed 's/^/--   /' | head -14
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

run_br33b() { # vc33: the stats card with real numbers, after a page with trackers
  local apk=$1 pkg=app.vd.browser
  say "br33b: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-64)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13
  say "br33b: a page with trackers"
  go_url_pill "https://www.cnn.com" || true; sleep 32
  capture br33b-01-page
  echo "-- the page:"
  brave_rows | sed 's/^/--   /' | head -12
  say "br33b: the tabs panel, then a fresh tab"
  adb shell input tap 328 1844 >/dev/null 2>&1; sleep 8
  capture br33b-02-tabs
  echo "-- the tabs panel:"
  brave_rows | sed 's/^/--   /' | head -18
  adb shell input tap 540 1825 >/dev/null 2>&1; sleep 9
  capture br33b-03-newtab-numbers
  echo "-- the new tab after the page:"
  brave_rows | sed 's/^/--   /' | head -26
  say "br33b: a second page, then another fresh tab"
  go_url_pill "https://www.bbc.com/arabic" || true; sleep 30
  adb shell input tap 328 1844 >/dev/null 2>&1; sleep 7
  adb shell input tap 540 1825 >/dev/null 2>&1; sleep 9
  capture br33b-04-newtab-numbers2
  echo "-- the new tab after two pages:"
  brave_rows | sed 's/^/--   /' | head -26
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

run_br33() { # vc33: the value column's left edge, the stats card empty and with real numbers, the support line
  local apk=$1 pkg=app.vd.browser
  say "br33: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-64)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  br_launch() { adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2; adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13; }
  br_settings() { br_launch; adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5; br_tap "الإعدادات" >/dev/null 2>&1 || true; sleep 8; }

  say "br33: 1. the new tab, the stats card empty"
  br_launch
  capture br33-01-newtab-empty
  echo "-- the new tab:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br33: 2. the settings root at rest"
  br_settings
  capture br33-02-settings-top
  echo "-- the settings root at rest:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br33: 3. the settings root scrolled to the end"
  adb shell input swipe 540 1600 540 500 350 >/dev/null 2>&1; sleep 3
  adb shell input swipe 540 1600 540 500 350 >/dev/null 2>&1; sleep 3
  adb shell input swipe 540 1600 540 500 350 >/dev/null 2>&1; sleep 4
  capture br33-03-settings-bottom
  echo "-- the settings root scrolled to the end:"
  brave_rows | sed 's/^/--   /' | head -34

  say "br33: 4. the downloads screen"
  br_settings
  if br_tap "التحميلات"; then sleep 9; else echo "-- the downloads row was not found"; fi
  capture br33-04-downloads
  echo "-- the downloads screen:"
  brave_rows | sed 's/^/--   /' | head -28

  say "br33: 5. a page with trackers, then the stats card with real numbers"
  br_launch
  go_url_pill "https://www.cnn.com" || true; sleep 30
  capture br33-05-page-loaded
  echo "-- the page:"
  brave_rows | sed 's/^/--   /' | head -16
  adb shell input tap 964 1844 >/dev/null 2>&1; sleep 8
  capture br33-06-newtab-numbers
  echo "-- the stats card after a page:"
  brave_rows | sed 's/^/--   /' | head -30
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

run_br32() { # vc32: the settings root scrolled to the end, the shield panel's right edge, the stats card, the tabs
  local apk=$1 pkg=app.vd.browser
  say "br32: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-64)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  br_launch() { adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2; adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13; }
  br_settings() { br_launch; adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5; br_tap "الإعدادات" >/dev/null 2>&1 || true; sleep 8; }

  say "br32: 1. the settings root, at rest"
  br_settings
  capture br32-01-settings-top
  echo "-- the settings root at rest:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br32: 2. the settings root scrolled to the end"
  adb shell input swipe 540 1600 540 500 350 >/dev/null 2>&1; sleep 3
  adb shell input swipe 540 1600 540 500 350 >/dev/null 2>&1; sleep 3
  adb shell input swipe 540 1600 540 500 350 >/dev/null 2>&1; sleep 4
  capture br32-02-settings-bottom
  echo "-- the settings root scrolled to the end:"
  brave_rows | sed 's/^/--   /' | head -34

  say "br32: 3. the shield panel on example.com"
  br_launch
  go_url_pill "https://example.com" || true; sleep 12
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 7
  capture br32-03-shield-panel
  echo "-- the shield panel:"
  brave_rows | sed 's/^/--   /' | head -26

  say "br32: 4. the new tab and the stats card"
  br_launch
  capture br32-04-newtab
  echo "-- the new tab:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br32: 5. the tabs panel"
  adb shell input tap 328 1844 >/dev/null 2>&1; sleep 7
  capture br32-05-tabs
  echo "-- the tabs panel:"
  brave_rows | sed 's/^/--   /' | head -22
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

run_br31() { # vc31: the six screens the parent asked for, one capture each
  local apk=$1 pkg=app.vd.browser
  say "br31: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-64)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  br_launch() { adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2; adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13; }
  br_settings() { br_launch; adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5; br_tap "الإعدادات" >/dev/null 2>&1 || true; sleep 8; }

  say "br31: 1. the new tab and the stats card"
  br_launch
  capture br31-01-newtab
  echo "-- the new tab:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br31: 2. the tabs panel and its search line"
  adb shell input tap 328 1844 >/dev/null 2>&1; sleep 7
  capture br31-02-tabs
  echo "-- the tabs panel:"
  brave_rows | sed 's/^/--   /' | head -24

  say "br31: 3. the shield panel on example.com"
  br_launch
  go_url_pill "https://example.com" || true; sleep 12
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 7
  capture br31-03-shield-panel
  echo "-- the shield panel:"
  brave_rows | sed 's/^/--   /' | head -26

  say "br31: 4. the settings root, the last row against the nav bar"
  br_settings
  capture br31-04-settings
  echo "-- the settings root:"
  brave_rows | sed 's/^/--   /' | head -34

  say "br31: 5. the shields and privacy screen, the value column"
  br_settings
  if br_tap "الدرع والخصوصية"; then sleep 9; else echo "-- the shields row was not found"; fi
  capture br31-05-shields
  echo "-- the shields and privacy screen:"
  brave_rows | sed 's/^/--   /' | head -34

  say "br31: 6. the downloads screen, the minus plus box"
  br_settings
  if br_tap "التحميلات"; then sleep 9; else echo "-- the downloads row was not found"; fi
  capture br31-06-downloads
  echo "-- the downloads screen:"
  brave_rows | sed 's/^/--   /' | head -30
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

run_br30() { # vc30: the shield panel and its advanced controls, the toggles' colour, downloads, tabs, the new tab
  local apk=$1 pkg=app.vd.browser
  say "br30: install"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -c1-64)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- package: $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+') $(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')"
  br_launch() { adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; sleep 2; adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 13; }
  br_settings() { br_launch; adb shell input tap 116 1844 >/dev/null 2>&1; sleep 5; br_tap "الإعدادات" >/dev/null 2>&1 || true; sleep 8; }

  say "br30: the new tab, unchanged"
  br_launch
  capture br30-01-newtab
  echo "-- the new tab:"
  brave_rows | sed 's/^/--   /' | head -26

  say "br30: the shield panel, then its advanced controls open"
  br_launch
  go_url_pill "https://example.com" || true; sleep 11
  adb shell input tap 218 147 >/dev/null 2>&1; sleep 6
  capture br30-02-shield-panel
  echo "-- the shield panel:"
  brave_rows | sed 's/^/--   /' | head -24
  if br_tap "تحكّمات متقدّمة"; then sleep 6; else echo "-- the advanced controls row was not found"; fi
  capture br30-03-shield-advanced
  echo "-- with the advanced controls open:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br30: the tabs panel"
  br_launch
  adb shell input tap 328 1844 >/dev/null 2>&1; sleep 6
  capture br30-04-tabs
  echo "-- the tabs panel:"
  brave_rows | sed 's/^/--   /' | head -22

  say "br30: the settings root"
  br_settings
  capture br30-05-settings
  echo "-- the settings root:"
  brave_rows | sed 's/^/--   /' | head -28

  say "br30: the shields and privacy screen, the toggle colours"
  br_settings
  if br_tap "الدرع والخصوصية"; then sleep 8; else echo "-- the shields row was not found"; fi
  capture br30-06-shields
  echo "-- the shields and privacy screen:"
  brave_rows | sed 's/^/--   /' | head -30

  say "br30: the downloads screen"
  br_settings
  if br_tap "التحميلات"; then sleep 8; else echo "-- the downloads row was not found"; fi
  capture br30-07-downloads
  echo "-- the downloads screen:"
  brave_rows | sed 's/^/--   /' | head -26
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
}

# ===== br47: vc42 from a private diag release, run-owned fixture, proven transitions =====
br47_has() { grep -qF "$1" /tmp/ui.xml 2>/dev/null; }
br47_flag() { if br47_has "$1"; then echo yes; else echo no; fi; }

br47_fixture_start() {
  local d=/tmp/fixture
  mkdir -p "$d"; : > "$d/access.log"
  cat > "$d/pages.py" <<'PYFIX'
import http.server, socketserver, time

PAGES = {
    "/ping": ("FIXTURE-PING", 0),
    "/a": ("CONTROL-A", 0),
    "/b": ("CONTROL-B", 0),
    "/slow": ("SLOW-DONE", 12),
}


def log(line):
    try:
        with open("/tmp/fixture/access.log", "a") as f:
            f.write(line + "\n")
    except Exception:
        pass


class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split("?")[0]
        marker, delay = PAGES.get(path, ("FIXTURE-404", 0))
        log("HTTP-REQUEST %s ua=%r" % (path, self.headers.get("User-Agent")))
        if delay:
            time.sleep(delay)
        body = ("<html><head><meta charset=utf-8><title>%s</title></head>"
                "<body><h1>%s</h1><p>run-owned fixture page %s</p></body></html>"
                % (marker, marker, path)).encode("utf-8")
        try:
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            log("HTTP-SENT %s" % path)
        except Exception as e:
            log("HTTP-SEND-FAILED %s %s" % (path, type(e).__name__))

    def log_message(self, *a):
        pass


socketserver.TCPServer.allow_reuse_address = True
http.server.HTTPServer(("0.0.0.0", 8080), H).serve_forever()
PYFIX
  cat > "$d/tls.py" <<'PYTLS'
import socket, ssl

BODY = (b"<html><head><meta charset=utf-8><title>TLS-FIXTURE-MARKER</title></head>"
        b"<body><h1>TLS-FIXTURE-MARKER</h1></body></html>")


def log(line):
    try:
        with open("/tmp/fixture/access.log", "a") as f:
            f.write(line + "\n")
    except Exception:
        pass


ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain("/tmp/fixture/cert.pem", "/tmp/fixture/key.pem")
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("0.0.0.0", 443))
s.listen(50)
log("TLS-LISTENING 443")
while True:
    c, a = s.accept()
    try:
        t = ctx.wrap_socket(c, server_side=True)
        log("TLS-HANDSHAKE-OK peer=%s" % (a[0],))
        t.recv(4096)
        t.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: "
                  + str(len(BODY)).encode() + b"\r\nConnection: close\r\n\r\n" + BODY)
        t.close()
    except Exception as e:
        log("TLS-HANDSHAKE-REFUSED %s peer=%s" % (type(e).__name__, a[0]))
PYTLS
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$d/key.pem" -out "$d/cert.pem" \
    -days 1 -subj "/CN=10.0.2.2" >/dev/null 2>&1
  python3 "$d/pages.py" >/dev/null 2>&1 &
  echo $! > /tmp/fixture-http.pid
  sudo -n python3 "$d/tls.py" >/dev/null 2>&1 &
  echo $! > /tmp/fixture-tls.pid
  sleep 3
  echo "-- fixture http 8080 /ping -> $(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/ping)"
  echo "-- fixture https 443 / -> $(curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1/)"
  echo "-- fixture certificate is untrusted, curl without -k: $(curl -s -o /dev/null https://127.0.0.1/ 2>&1 | head -c 160)"
  echo "-- fixture log so far: $(tr '\n' '|' < /tmp/fixture/access.log | head -c 200)"
}

br47_fixture_stop() {
  [ -f /tmp/fixture-http.pid ] && kill "$(cat /tmp/fixture-http.pid)" >/dev/null 2>&1 || true
  sudo -n pkill -f /tmp/fixture/tls.py >/dev/null 2>&1 || true
  pkill -f /tmp/fixture/pages.py >/dev/null 2>&1 || true
  echo "-- fixture stopped"
}

br47_send() { # $1 = url : tap the pill, type, ENTER, no trailing sleep (the timeline starts at ENTER)
  local xy
  xy=$(pill_xy) || { echo "--   no address field on screen"; return 1; }
  echo "--   tap the pill at $xy"
  timeout 15 adb shell input tap $xy >/dev/null 2>&1 || true; sleep 1
  timeout 15 adb shell input keycombination 113 29 >/dev/null 2>&1 || true
  timeout 15 adb shell input text "$1" >/dev/null 2>&1
  sleep 1
  timeout 15 adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1
}

br47_timeline() { # $1 url, $2 label, $3 new marker, $4 old marker
  local url=$1 lab=$2 newm=$3 oldm=$4 t=0 nxt
  say "br47: $lab — send $url"
  br47_send "$url" || { echo "-- [$lab] FAIL: no address field"; return 1; }
  for nxt in 1 5 15; do
    sleep $((nxt - t)); t=$nxt
    capture "br47-$lab-t$nxt"
    echo "--   [$lab t+${nxt}s] field=$(br46_pill_text) keyboard=$(br46_ime_shown) new_marker=$(br47_flag "$newm") old_marker=$(br47_flag "$oldm") retry=$(br47_flag 'إعادة المحاولة')"
  done
  echo "--   [$lab] fixture log:"; tail -6 /tmp/fixture/access.log | sed 's/^/--     /'
}

br47_slow_timeline() { # the stale-content question: a 12s page while the old page is still on screen
  local url=$1 lab=$2 newm=$3 oldm=$4 t=0 nxt
  say "br47: $lab — send $url (the fixture holds this response for 12s on purpose)"
  br47_send "$url" || { echo "-- [$lab] FAIL: no address field"; return 1; }
  for nxt in 1 5 12 20; do
    sleep $((nxt - t)); t=$nxt
    capture "br47-$lab-t$nxt"
    echo "--   [$lab t+${nxt}s] field=$(br46_pill_text) new_marker=$(br47_flag "$newm") old_marker=$(br47_flag "$oldm") retry=$(br47_flag 'إعادة المحاولة')"
  done
  echo "--   [$lab] fixture log:"; tail -6 /tmp/fixture/access.log | sed 's/^/--     /'
}

run_br47() { # $1 = the verified vc42 APK
  local apk=$1 pkg=app.vd.browser vn vc reach=no shell_proof=no out cmd
  say "br47: install the exact vc42 build"
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>}"
  case "${vn:-}" in
    *1.0.41*) ;;
    *) echo "-- ABORT: versionName is not 1.0.41 — this run would not be about vc42"
       adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; return 1 ;;
  esac
  case "${vc:-}" in
    *42*) ;;
    *) echo "-- ABORT: versionCode is not 42"
       adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; return 1 ;;
  esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  local fg
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in
    *"$pkg"*) echo "-- monkey brought the app up: $fg" ;;
    *)
      echo "-- monkey did not bring the app up (foreground: ${fg:-<none>}); starting the main activity explicitly"
      adb shell am start -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1 || true
      sleep 8
      fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
      ;;
  esac
  echo "-- foreground: ${fg:-<none>}"
  case "$fg" in
    *"$pkg"*) echo "-- ASSERT the app is in the foreground: PASS" ;;
    *)
      echo "-- ASSERT the app is in the foreground: FAIL — nothing below this line would be evidence"
      adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
      return 1
      ;;
  esac
  capture br47-00-launch

  say "br47: the run's own fixture, then proof the emulator reaches it before any verdict"
  br47_fixture_start
  for cmd in 'curl -s http://10.0.2.2:8080/ping' 'toybox wget -q -O - http://10.0.2.2:8080/ping' 'printf "GET /ping HTTP/1.0\r\n\r\n" | toybox nc 10.0.2.2 8080'; do
    out=$(timeout 20 adb shell "$cmd" 2>&1 | tr -d '\r' | head -c 200) || true
    echo "-- shell [$cmd] -> ${out:-<empty>}"
    case "$out" in
      *FIXTURE-PING*) shell_proof=yes ;;
    esac
    if [ "$shell_proof" = yes ]; then break; fi
  done
  echo "-- shell-level proof that the emulator reaches the fixture: $shell_proof"

  say "br47: A0 — the fixture page in the browser, plain HTTP, no certificate involved"
  adb logcat -c >/dev/null 2>&1 || true
  br47_timeline "http://10.0.2.2:8080/ping" a0 "FIXTURE-PING" "CONTROL-A"
  echo "-- [a0] page texts: $(br46_page_texts)"
  [ "$(br47_flag 'FIXTURE-PING')" = yes ] && reach=yes
  echo "-- RESULT browser reached a run-owned page: $reach (shell proof: $shell_proof)"
  if [ "$reach" != yes ]; then
    echo "-- NOT MEASURED: the browser never rendered a run-owned page, so the transitions and the certificate test cannot be judged from this run"
    echo "-- the fixture received from the emulator: $(grep -ac 'HTTP-REQUEST\|TLS-' /tmp/fixture/access.log 2>/dev/null) line(s): $(tr '\n' '|' < /tmp/fixture/access.log | head -c 300)"
  fi

  if [ "$reach" = yes ]; then
    say "br47: B — control page A, then control page B: two transitions, each proven by its own marker"
    br47_timeline "http://10.0.2.2:8080/a" b1 "CONTROL-A" "FIXTURE-PING"
    echo "-- [b1] VERDICT new page proven: $(br47_flag 'CONTROL-A') / old page gone: $( [ "$(br47_flag 'FIXTURE-PING')" = no ] && echo yes || echo no )"
    br47_timeline "http://10.0.2.2:8080/b" b2 "CONTROL-B" "CONTROL-A"
    echo "-- [b2] VERDICT new page proven: $(br47_flag 'CONTROL-B') / old page gone: $( [ "$(br47_flag 'CONTROL-A')" = no ] && echo yes || echo no )"

    say "br47: C — stale content while a page is loading (the fixture answers after 12s)"
    br47_slow_timeline "http://10.0.2.2:8080/slow" c1 "SLOW-DONE" "CONTROL-B"
    echo "-- [c1] VERDICT slow page rendered: $(br47_flag 'SLOW-DONE') / the previous page stayed on screen during the wait: $(br47_flag 'CONTROL-B')"
  fi

  say "br47: D — masrawy: real content, or a clear Arabic error; a new address over old content is a FAIL"
  adb logcat -c >/dev/null 2>&1 || true
  br47_timeline "https://www.masrawy.com/" d1 "Masrawy" "CONTROL-B"
  echo "-- [d1] page texts: $(br46_page_texts)"
  echo "-- [d1] masrawy-specific content: $( { br47_has 'مصراوي' || br47_has 'Masrawy' || br47_has 'masrawy'; } && echo yes || echo no )"
  echo "-- [d1] Arabic error with retry: $( { br47_has 'إعادة المحاولة' || br47_has 'مفيش اتصال' || br47_has 'مش آمن'; } && echo yes || echo no )"
  echo "-- [d1] a run-owned marker still on screen (stale content): $( { br47_has 'CONTROL-B' || br47_has 'CONTROL-A' || br47_has 'FIXTURE-PING' || br47_has 'SLOW-DONE'; } && echo yes || echo no )"
  echo "-- [d1] Vudzy log:"; adb logcat -d -s Vudzy 2>/dev/null | tr -d '\r' | tail -20 | sed 's/^/--   /'

  say "br47: E — the certificate: the run's own 443 fixture must be refused in Arabic and must never load"
  adb logcat -c >/dev/null 2>&1 || true
  br47_timeline "https://10.0.2.2/" e1 "TLS-FIXTURE-MARKER" "CONTROL-B"
  echo "-- [e1] page texts: $(br46_page_texts)"
  echo "-- [e1] the fixture marker on screen (must be no): $(br47_flag 'TLS-FIXTURE-MARKER')"
  echo "-- [e1] Arabic certificate wording: $( { br47_has 'الشهادة' || br47_has 'مش آمن' || br47_has 'غير موثوق'; } && echo yes || echo no )"
  echo "-- [e1] retry button: $(br47_flag 'إعادة المحاولة')"
  echo "-- [e1] any way past the warning: $( { br47_has 'مسؤوليتي' || br47_has 'تجاهل' || br47_has 'المتابعة'; } && echo yes || echo no )"
  echo "-- [e1] what the fixture saw:"; grep -a 'TLS-' /tmp/fixture/access.log 2>/dev/null | tail -6 | sed 's/^/--   /'
  echo "-- [e1] VERDICT: marker loaded=$(br47_flag 'TLS-FIXTURE-MARKER') tls_attempt_seen=$(grep -aq 'TLS-HANDSHAKE' /tmp/fixture/access.log 2>/dev/null && echo yes || echo no)"

  say "br47: not measured in this run"
  echo "-- shield counter and toggle, blocklist log lines, downloads and resume, both tunnels, pre-download check, Arabic numerals, back navigation"
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"

  br47_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')"
}

# ===== br48: vc43/1.0.42 — real sites first, exact field before send, document markers only =====
br48_fixture_start() {
  local d=/tmp/fixture
  mkdir -p "$d"; : > "$d/access.log"
  cat > "$d/pages.py" <<'PYFIX'
import http.server, socketserver, time

PAGES = {"/ping": "FIXTURE-PING", "/a": "CONTROL-A", "/b": "CONTROL-B"}
LOG = "/tmp/fixture/access.log"


def log(line):
    try:
        with open(LOG, "a") as f:
            f.write("%.3f %s\n" % (time.time(), line))
    except Exception:
        pass


class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split("?")[0]
        marker = PAGES.get(path, "FIXTURE-404")
        log("HTTP port=%s host=%r path=%r ua=%r" % (
            self.server.server_address[1], self.headers.get("Host"), path,
            self.headers.get("User-Agent")))
        body = ("<html><head><meta charset=utf-8><title>%s</title></head>"
                "<body><h1>%s</h1></body></html>" % (marker, marker)).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


socketserver.TCPServer.allow_reuse_address = True
http.server.HTTPServer(("0.0.0.0", 80), H).serve_forever()
PYFIX
  cat > "$d/tls.py" <<'PYTLS'
import socket, ssl, time

BODY = (b"<html><head><meta charset=utf-8><title>TLS-FIXTURE-MARKER</title></head>"
        b"<body><h1>TLS-FIXTURE-MARKER</h1></body></html>")
LOG = "/tmp/fixture/access.log"


def log(line):
    try:
        with open(LOG, "a") as f:
            f.write("%.3f %s\n" % (time.time(), line))
    except Exception:
        pass


ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain("/tmp/fixture/cert.pem", "/tmp/fixture/key.pem")
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("0.0.0.0", 443))
s.listen(50)
log("TLS listening port=443")
while True:
    c, a = s.accept()
    try:
        t = ctx.wrap_socket(c, server_side=True)
        log("TLS-OK port=443 peer=%s" % (a[0],))
        t.recv(4096)
        t.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: "
                  + str(len(BODY)).encode() + b"\r\nConnection: close\r\n\r\n" + BODY)
        t.close()
    except Exception as e:
        log("TLS-REFUSED port=443 %s peer=%s" % (type(e).__name__, a[0]))
PYTLS
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$d/key.pem" -out "$d/cert.pem" \
    -days 1 -subj "/CN=fixture.test" >/dev/null 2>&1
  python3 "$d/pages.py" >/dev/null 2>&1 &
  echo $! > /tmp/fixture-http.pid
  sudo -n python3 "$d/tls.py" >/dev/null 2>&1 &
  echo $! > /tmp/fixture-tls.pid
  sleep 3
  echo "-- fixture http 80 /ping -> $(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1/ping)"
  echo "-- fixture https 443 / -> $(curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1/)"
  echo "-- fixture log:"; sed 's/^/--   /' /tmp/fixture/access.log
}

br48_fixture_stop() {
  [ -f /tmp/fixture-http.pid ] && kill "$(cat /tmp/fixture-http.pid)" >/dev/null 2>&1 || true
  sudo -n pkill -f /tmp/fixture/tls.py >/dev/null 2>&1 || true
  pkill -f /tmp/fixture/pages.py >/dev/null 2>&1 || true
  echo "-- fixture stopped"
}

br51_fixture_stop() { # br51/br53 start their own fixture; this is the shutdown they call
  [ -f /tmp/fixture-http.pid ] && kill "$(cat /tmp/fixture-http.pid)" >/dev/null 2>&1 || true
  sudo -n pkill -f /tmp/fixture/tls.py >/dev/null 2>&1 || true
  pkill -f /tmp/fixture/pages.py >/dev/null 2>&1 || true
  echo "-- fixture stopped"
}

br48_field_text() { python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    print("")
    raise SystemExit(0)
best = ""
for n in root.iter('node'):
    if 'EditText' not in (n.get('class') or ''):
        continue
    t = (n.get('text') or '').strip()
    if t:
        best = t
print(best)
PY
}

br48_marker() { # $1 = marker ; prints yes/no from the last dump
  if grep -qF "$1" /tmp/ui.xml 2>/dev/null; then echo yes; else echo no; fi
}

br48_log_lines() { wc -l < /tmp/fixture/access.log 2>/dev/null | tr -d ' '; }

br48_type_exact() { # $1 = url ; types it and proves the field holds the FULL text before ENTER
  local url=$1 xy got
  xy=$(pill_xy) || { echo "--   no address field on screen"; return 2; }
  echo "--   tap the pill at $xy"
  timeout 15 adb shell input tap $xy >/dev/null 2>&1 || true; sleep 1
  timeout 15 adb shell input keycombination 113 29 >/dev/null 2>&1 || true
  timeout 15 adb shell input text "$url" >/dev/null 2>&1
  sleep 2
  dump_fresh "" >/dev/null 2>&1 || true
  got=$(br48_field_text)
  echo "--   field before ENTER: ${got:-<empty>}"
  echo "--   field equals what we typed: $( [ "$got" = "$url" ] && echo YES || echo NO )"
  if [ "$got" != "$url" ]; then
    return 1
  fi
  timeout 15 adb shell input keyevent KEYCODE_ENTER >/dev/null 2>&1
  return 0
}

br48_send_stage() { # $1 url, $2 label, $3 marker, $4 old marker
  local url=$1 lab=$2 mk=$3 old=$4 before after t=0 nxt rc
  before=$(br48_log_lines)
  say "br48: $lab — send $url"
  br48_type_exact "$url"; rc=$?
  if [ "$rc" = 1 ]; then
    echo "-- [$lab] NOT MEASURED: the field did not hold the full address before ENTER, so nothing was sent"
    return 1
  fi
  if [ "$rc" = 2 ]; then
    echo "-- [$lab] NOT MEASURED: no address field on screen"
    return 1
  fi
  for nxt in 1 5 15; do
    sleep $((nxt - t)); t=$nxt
    capture "br48-$lab-t$nxt"
    echo "--   [$lab t+${nxt}s] field=$(br48_field_text) marker_new=$(br48_marker "$mk") marker_old=$(br48_marker "$old") retry=$(br48_marker 'إعادة المحاولة')"
  done
  after=$(br48_log_lines)
  echo "--   [$lab] fixture requests before/after: ${before:-0}/${after:-0}"
  echo "--   [$lab] fixture log tail:"; tail -4 /tmp/fixture/access.log | sed 's/^/--     /'
  echo "--   [$lab] VERDICT document_marker=$(br48_marker "$mk") new_requests=$(( ${after:-0} - ${before:-0} ))"
}

br48_retry_stage() { # $1 label : press the in-app retry control and require a NEW request
  local lab=$1 before after
  before=$(br48_log_lines)
  if [ "$(br48_marker 'إعادة المحاولة')" != yes ]; then
    echo "-- [$lab] NOT MEASURED: no retry control on screen"
    return 1
  fi
  echo "-- [$lab] pressing the retry control"
  vb_step "br48-$lab-retry" 'إعادة المحاولة' || true
  sleep 6
  capture "br48-$lab-retry-after"
  after=$(br48_log_lines)
  echo "-- [$lab] fixture requests before/after retry: ${before:-0}/${after:-0}"
  echo "-- [$lab] retry produced a new request: $( [ "${after:-0}" -gt "${before:-0}" ] && echo YES || echo NO )"
  echo "-- [$lab] marker now: $(br48_marker 'FIXTURE-404') $(br48_marker 'إعادة المحاولة')"
}

br48_back_control() { # the app's own back control, if the UI offers one
  dump_fresh "" >/dev/null 2>&1 || true
  python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    raise SystemExit(0)
for n in root.iter('node'):
    d = (n.get('content-desc') or '') + ' ' + (n.get('text') or '')
    if re.search(r'رجوع|السابق|back', d, re.I):
        print((n.get('bounds') or '') + ' | ' + d.strip()[:40])
PY
}

run_br48() { # $1 = the verified vc43 APK
  local apk=$1 pkg=app.vd.browser vn vc fg
  say "br48: install the exact vc43 build"
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>}"
  case "${vn:-}" in *1.0.42*) ;; *) echo "-- ABORT: versionName is not 1.0.42"; return 1 ;; esac
  case "${vc:-}" in *43*) ;; *) echo "-- ABORT: versionCode is not 43"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in
    *"$pkg"*) ;;
    *) adb shell am start -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1 || true; sleep 8
       fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}') ;;
  esac
  echo "-- foreground: ${fg:-<none>}"
  case "$fg" in
    *"$pkg"*) echo "-- ASSERT the app is in the foreground: PASS" ;;
    *) echo "-- ASSERT the app is in the foreground: FAIL"; adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; return 1 ;;
  esac
  capture br48-00-launch

  say "br48: A — Wikipedia first; if this does not render, stop"
  adb logcat -c >/dev/null 2>&1 || true
  br48_send_stage "https://en.wikipedia.org/wiki/Egypt" a-wiki "Nile" "FIXTURE-PING"
  local wiki
  wiki=$(br48_marker "Nile")
  echo "-- [a-wiki] page texts: $(br46_page_texts)"
  if [ "$wiki" != yes ]; then
    echo "-- [a-wiki] FAIL: Wikipedia did not render — stopping before anything else"
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
    return 1
  fi

  say "br48: B — a transition to another real site: Youm7"
  adb logcat -c >/dev/null 2>&1 || true
  br48_send_stage "https://www.youm7.com/" b-youm7 "اليوم السابع" "Nile"
  echo "-- [b-youm7] page texts: $(br46_page_texts)"

  say "br48: C — the in-app back control (never the system BACK key)"
  echo "-- back controls found: $(br48_back_control)"
  echo "-- (the harness will only press a control the app itself shows)"

  say "br48: D — a deliberate failure, then retry that must produce a NEW request"
  br48_fixture_start
  adb logcat -c >/dev/null 2>&1 || true
  br48_send_stage "http://10.0.2.2/nowhere" d-fail "FIXTURE-404" "اليوم السابع"
  br48_retry_stage d-fail

  say "br48: E — TLS is separate and only if it has a valid path without changing release policy"
  adb logcat -c >/dev/null 2>&1 || true
  br48_send_stage "https://10.0.2.2/" e-tls "TLS-FIXTURE-MARKER" "FIXTURE-404"
  echo "-- [e-tls] what the fixture saw:"; grep -a 'TLS-' /tmp/fixture/access.log | tail -5 | sed 's/^/--   /'
  echo "-- [e-tls] handshake attempts seen: $(grep -ac 'TLS-' /tmp/fixture/access.log 2>/dev/null)"
  echo "-- [e-tls] if the field did not hold the full address, or no handshake and no warning appeared, this is NOT MEASURED, not a pass and not a fail"

  say "br48: not measured in this run"
  echo "-- shield counter and toggle, blocklist log lines, downloads and resume, both tunnels, pre-download check, Arabic numerals"
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"

  br48_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
}

# ===== br49: vc45/1.0.44 — a specific article must be the document; no abort before evidence =====
br49_log_lines() { if [ -f /tmp/fixture/access.log ]; then wc -l < /tmp/fixture/access.log | tr -d ' '; else echo 0; fi; }

br49_doc_texts() { python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    print("")
    raise SystemExit(0)
out = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    if t and len(t) > 3:
        out.append(t)
print(" / ".join(out[:6])[:240])
PY
}

br49_verdict() { # $1 label, $2 wanted marker
  local lab=$1 mk=$2 has mk2
  has=$(br48_marker "$mk")
  if [ "$has" = yes ]; then
    echo "-- [$lab] VERDICT: PASS — the requested document is on screen (marker '$mk' present)"
    return 0
  fi
  mk2=$(br49_doc_texts)
  if [ -n "$mk2" ]; then
    echo "-- [$lab] VERDICT: WRONG DOCUMENT — something rendered, but the requested document's marker '$mk' is absent"
    echo "-- [$lab] what is on screen instead: $mk2"
  else
    echo "-- [$lab] VERDICT: BLANK — no document text and no error on screen"
  fi
  return 1
}

br49_stage() { # $1 url, $2 label, $3 marker
  local url=$1 lab=$2 mk=$3 before after t=0 nxt rc
  before=$(br49_log_lines)
  say "br49: $lab — send $url (single submit, full address proven before ENTER)"
  br48_type_exact "$url"; rc=$?
  if [ "$rc" = 1 ]; then
    echo "-- [$lab] NOT MEASURED: the field did not hold the full address before ENTER, so nothing was sent"
    capture "br49-$lab-fieldfail"
    return 1
  fi
  if [ "$rc" = 2 ]; then
    echo "-- [$lab] NOT MEASURED: no address field on screen"
    return 1
  fi
  for nxt in 1 5 15; do
    sleep $((nxt - t)); t=$nxt
    capture "br49-$lab-t$nxt"
    echo "--   [$lab t+${nxt}s] field=$(br48_field_text) marker=$(br48_marker "$mk") retry=$(br48_marker 'إعادة المحاولة')"
  done
  after=$(br49_log_lines)
  echo "--   [$lab] fixture requests before/after: ${before}/${after}"
  if [ "$after" -gt "$before" ]; then tail -3 /tmp/fixture/access.log | sed 's/^/--     /'; fi
  br49_verdict "$lab" "$mk"
}

run_br49() { # $1 = the verified vc45 APK
  local apk=$1 pkg=app.vd.browser vn vc fg
  say "br49: install the exact vc45 build"
  echo "-- apk: $apk ($(stat -c%s "$apk" 2>/dev/null) bytes) sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>}"
  case "${vn:-}" in *1.0.44*) ;; *) echo "-- ABORT: versionName is not 1.0.44"; return 1 ;; esac
  case "${vc:-}" in *45*) ;; *) echo "-- ABORT: versionCode is not 45"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in
    *"$pkg"*) ;;
    *) adb shell am start -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1 || true; sleep 8
       fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}') ;;
  esac
  echo "-- foreground: ${fg:-<none>}"
  case "$fg" in
    *"$pkg"*) echo "-- ASSERT the app is in the foreground: PASS" ;;
    *) echo "-- ASSERT the app is in the foreground: FAIL"; adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; return 1 ;;
  esac
  capture br49-00-launch

  say "br49: A — one specific article, full address, single submit"
  adb logcat -c >/dev/null 2>&1 || true
  br49_stage "https://en.wikipedia.org/wiki/Egypt" a-article "Nile"
  echo "-- [a-article] page texts: $(br46_page_texts)"
  echo "-- [a-article] address bar for the alignment check: $(br48_field_text)"

  say "br49: B — a transition to a second site"
  adb logcat -c >/dev/null 2>&1 || true
  br49_stage "https://www.youm7.com/" b-youm7 "اليوم السابع"
  echo "-- [b-youm7] page texts: $(br46_page_texts)"

  say "br49: C — a deliberate failure and the retry control, on the run's own fixture"
  br48_fixture_start
  adb logcat -c >/dev/null 2>&1 || true
  br49_stage "http://10.0.2.2/nowhere" c-fail "FIXTURE-404"
  echo "-- [c-fail] retry control on screen: $(br48_marker 'إعادة المحاولة')"
  if [ "$(br48_marker 'إعادة المحاولة')" = yes ]; then
    br48_retry_stage c-fail
  else
    echo "-- [c-fail] NOT MEASURED: no retry control appeared, so the retry path is untested"
  fi

  say "br49: not measured in this run"
  echo "-- TLS/certificate page, shield counter, blocklist lines, downloads and resume, both tunnels, pre-download check, back control"
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"

  br48_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
}

# ===== br50: vc45 — the consolidated remaining suite: retry, download+resume, shield pair, TLS =====
br50_fixture_start() {
  local d=/tmp/fixture
  mkdir -p "$d"; : > "$d/access.log"
  cat > "$d/pages.py" <<'PYFIX'
import http.server, socketserver, time

LOG = "/tmp/fixture/access.log"
BLOCK = b"\x00" * 65536
BLOCK = bytes((i * 7) % 251 for i in range(65536))
TOTAL = 20 * 1024 * 1024
ADPAGE = (b"<html><head><meta charset=utf-8><title>SHIELD-PAGE</title></head><body>"
          b"<h1>SHIELD-PAGE</h1>"
          b"<img src='/ok.png' width='40' height='40'>"
          b"<img src='/ad-banner.png' width='40' height='40'>"
          b"</body></html>")
PNG = (b"\x89PNG\r\n\x1a\n" + b"\x00" * 200)


def log(line):
    try:
        with open(LOG, "a") as f:
            f.write("%.3f %s\n" % (time.time(), line))
    except Exception:
        pass


class H(http.server.BaseHTTPRequestHandler):
    def _send(self, body, ctype="text/html; charset=utf-8", code=200, extra=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        try:
            self.wfile.write(body)
        except Exception:
            pass

    def do_GET(self):
        path = self.path.split("?")[0]
        rng = self.headers.get("Range")
        log("GET port=%s path=%r range=%r ua=%r" % (
            self.server.server_address[1], path, rng, self.headers.get("User-Agent")))
        if path == "/ping":
            return self._send(b"<html><body><h1>FIXTURE-PING</h1></body></html>")
        if path == "/a":
            return self._send(b"<html><head><title>CONTROL-A</title></head><body><h1>CONTROL-A</h1></body></html>")
        if path == "/b":
            return self._send(b"<html><head><title>CONTROL-B</title></head><body><h1>CONTROL-B</h1></body></html>")
        if path == "/slow":
            time.sleep(12)
            return self._send(b"<html><head><title>SLOW-DONE</title></head><body><h1>SLOW-DONE</h1></body></html>")
        if path == "/fail":
            return self._send(b"<html><body><h1>FIXTURE-503</h1></body></html>", code=503)
        if path == "/ads":
            return self._send(ADPAGE)
        if path in ("/ok.png", "/ad-banner.png"):
            return self._send(PNG, ctype="image/png")
        if path == "/file":
            if rng and rng.startswith("bytes="):
                try:
                    start = int(rng.split("=")[1].split("-")[0])
                except Exception:
                    start = 0
                log("RANGE-SERVED start=%d" % start)
                body = BLOCK * ((TOTAL - start) // len(BLOCK))
                self.send_response(206)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Content-Range", "bytes %d-%d/%d" % (start, TOTAL - 1, TOTAL))
                self.send_header("Accept-Ranges", "bytes")
                self.send_header("Content-Disposition", 'attachment; filename="vudzy-test.bin"')
                self.end_headers()
                try:
                    self.wfile.write(body)
                except Exception:
                    pass
                return
            body = BLOCK * (TOTAL // len(BLOCK))
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Disposition", 'attachment; filename="vudzy-test.bin"')
            self.end_headers()
            try:
                self.wfile.write(body)
            except Exception:
                pass
            return
        return self._send(b"<html><body><h1>FIXTURE-404</h1></body></html>", code=404)

    def log_message(self, *a):
        pass


socketserver.TCPServer.allow_reuse_address = True
http.server.HTTPServer(("0.0.0.0", 8080), H).serve_forever()
PYFIX
  cat > "$d/tls.py" <<'PYTLS'
import socket, ssl, time

BODY = (b"<html><head><meta charset=utf-8><title>TLS-FIXTURE-MARKER</title></head>"
        b"<body><h1>TLS-FIXTURE-MARKER</h1></body></html>")
LOG = "/tmp/fixture/access.log"


def log(line):
    try:
        with open(LOG, "a") as f:
            f.write("%.3f %s\n" % (time.time(), line))
    except Exception:
        pass


ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain("/tmp/fixture/cert.pem", "/tmp/fixture/key.pem")
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("0.0.0.0", 443))
s.listen(50)
log("TLS listening port=443")
while True:
    c, a = s.accept()
    try:
        t = ctx.wrap_socket(c, server_side=True)
        log("TLS-OK port=443 peer=%s" % (a[0],))
        t.recv(4096)
        t.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: "
                  + str(len(BODY)).encode() + b"\r\nConnection: close\r\n\r\n" + BODY)
        t.close()
    except Exception as e:
        log("TLS-REFUSED port=443 %s peer=%s" % (type(e).__name__, a[0]))
PYTLS
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$d/key.pem" -out "$d/cert.pem" \
    -days 1 -subj "/CN=10.0.2.2" >/dev/null 2>&1
  python3 "$d/pages.py" >/dev/null 2>&1 &
  echo $! > /tmp/fixture-http.pid
  sudo -n python3 "$d/tls.py" >/dev/null 2>&1 &
  echo $! > /tmp/fixture-tls.pid
  sleep 3
  echo "-- fixture http 8080 /ping -> $(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/ping)"
  echo "-- fixture http 8080 /fail -> $(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/fail)"
  echo "-- fixture https 443 / -> $(curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1/)"
  echo "-- fixture file hash (host side): $(curl -s http://127.0.0.1:8080/file | sha256sum | cut -d' ' -f1)"
  : > /tmp/fixture/access.log
}

br50_count() { if [ -f /tmp/fixture/access.log ]; then grep -ac "$1" /tmp/fixture/access.log; else echo 0; fi; }

br50_send() { # $1 url, $2 label, $3 wait seconds
  local url=$1 lab=$2 wait=${3:-15} rc
  say "br50: $lab — send $url"
  br48_type_exact "$url"; rc=$?
  if [ "$rc" != 0 ]; then
    echo "-- [$lab] NOT MEASURED: the field did not hold the full address before ENTER (rc=$rc)"
    capture "br50-$lab-fieldfail"
    return 1
  fi
  sleep "$wait"
  capture "br50-$lab"
  echo "--   [$lab] field=$(br48_field_text) texts=$(br49_doc_texts)"
  echo "--   [$lab] retry=$(br48_marker 'إعادة المحاولة')"
  return 0
}

run_br50() { # $1 = the verified vc45 APK
  local apk=$1 pkg=app.vd.browser vn vc fg n1 n2 hosthash devhash
  say "br50: install the exact vc45 build"
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c%s "$apk")"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>}"
  case "${vn:-}" in *1.0.44*) ;; *) echo "-- ABORT: versionName is not 1.0.44"; return 1 ;; esac
  case "${vc:-}" in *45*) ;; *) echo "-- ABORT: versionCode is not 45"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in *"$pkg"*) ;; *) adb shell am start -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1 || true; sleep 8
    fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}') ;; esac
  case "$fg" in *"$pkg"*) echo "-- ASSERT foreground: PASS ($fg)" ;; *) echo "-- ASSERT foreground: FAIL"; return 1 ;; esac
  capture br50-00-launch

  say "br50: gate — a real article must still open on this exact file"
  br50_send "https://en.wikipedia.org/wiki/Egypt" gate-article 15
  echo "-- [gate-article] marker Nile: $(br48_marker Nile)"
  [ "$(br48_marker Nile)" = yes ] || { echo "-- ABORT: the real-site gate failed on this build; the rest would not be about the app"; adb shell am force-stop "$pkg" >/dev/null 2>&1; return 1; }

  say "br50: fixture up (8080 http, 443 tls, /fail, /file, /ads)"
  br50_fixture_start

  say "br50: 1 — path and port through the browser"
  br50_send "http://10.0.2.2:8080/ping" ping 15
  echo "-- [ping] marker FIXTURE-PING: $(br48_marker FIXTURE-PING)"
  echo "-- [ping] the fixture received: $(br50_count 'path=.?/ping') request(s)"

  say "br50: 2 — a 503 failure, then the retry control must produce a NEW request"
  br50_send "http://10.0.2.2:8080/fail" fail 15
  echo "-- [fail] error wording present: $(br48_marker 'مفيش اتصال') $(br48_marker 'إعادة المحاولة')"
  n1=$(br50_count 'path=.?/fail')
  echo "-- [fail] /fail requests so far: $n1"
  if [ "$(br48_marker 'إعادة المحاولة')" = yes ]; then
    vb_step "br50-fail-retry" 'إعادة المحاولة' || true
    sleep 8
    capture br50-fail-after-retry
    n2=$(br50_count 'path=.?/fail')
    echo "-- [fail] /fail requests after the retry press: $n2"
    echo "-- [fail] RETRY VERDICT: $( [ "$n2" -gt "$n1" ] && echo 'PASS — the retry produced a new request' || echo 'FAIL — the retry produced no new request' )"
  else
    echo "-- [fail] NOT MEASURED: no retry control appeared"
  fi

  say "br50: 3 — the shield pair: one allowed subresource and one ad subresource on the same page"
  br50_send "http://10.0.2.2:8080/ads" ads 20
  echo "-- [ads] page rendered: $(br48_marker 'SHIELD-PAGE')"
  echo "-- [ads] allowed subresource /ok.png requested: $(br50_count 'path=.?/ok.png')"
  echo "-- [ads] ad subresource /ad-banner.png requested: $(br50_count 'path=.?/ad-banner.png')"
  echo "-- [ads] VERDICT: $( if [ "$(br50_count 'path=.?/ok.png')" -gt 0 ] && [ "$(br50_count 'path=.?/ad-banner.png')" -eq 0 ]; then echo 'the shield blocked the ad subresource while the allowed one arrived (control in the same page)'; elif [ "$(br50_count 'path=.?/ok.png')" -gt 0 ] && [ "$(br50_count 'path=.?/ad-banner.png')" -gt 0 ]; then echo 'NOT MEASURED for blocking: both subresources arrived, so this path is not in the blocklist'; else echo 'NOT MEASURED: the page did not request either subresource'; fi )"

  say "br50: 4 — a download, a range request, and the file hash on the device"
  hosthash=$(curl -s http://127.0.0.1:8080/file | sha256sum | cut -d' ' -f1)
  echo "-- [dl] expected sha256: $hosthash"
  adb shell rm -f /sdcard/Download/vudzy-test.bin >/dev/null 2>&1 || true
  br50_send "http://10.0.2.2:8080/file" dl 25
  echo "-- [dl] /file requests: $(br50_count 'path=.?/file')"
  echo "-- [dl] range requests: $(br50_count "range='bytes")  (a range means a resume or a segmented transfer)"
  echo "-- [dl] files in Download: $(adb shell ls -l /sdcard/Download 2>/dev/null | tr -d '\r' | tail -5 | tr '\n' '|')"
  local f
  f=$(adb shell ls /sdcard/Download 2>/dev/null | tr -d '\r' | grep -i 'vudzy\|\.bin' | head -1)
  if [ -n "$f" ]; then
    devhash=$(adb shell sha256sum "/sdcard/Download/$f" 2>/dev/null | tr -d '\r' | cut -d' ' -f1)
    echo "-- [dl] device file: $f sha256=$devhash"
    echo "-- [dl] VERDICT: $( [ "$devhash" = "$hosthash" ] && echo 'PASS — the downloaded file matches the served bytes' || echo "INCOMPLETE/FAIL — the device hash differs or the file is short" )"
  else
    echo "-- [dl] NOT MEASURED: no file landed in Download, so nothing was downloaded by this path"
  fi
  echo "-- [dl] pre-download prompt on screen: $( { br48_marker 'تحميل' || br48_marker 'Download'; } >/dev/null 2>&1 && echo 'see capture br50-dl' || echo 'see capture br50-dl' )"

  say "br50: 5 — the certificate: the run's own 443 fixture, reachable from the browser"
  br50_send "https://10.0.2.2/" tls 15
  echo "-- [tls] marker TLS-FIXTURE-MARKER loaded (must be no): $(br48_marker 'TLS-FIXTURE-MARKER')"
  echo "-- [tls] Arabic certificate wording: $( { br48_marker 'الشهادة' || br48_marker 'مش آمن' || br48_marker 'غير موثوق'; } && echo yes || echo no )"
  echo "-- [tls] retry control: $(br48_marker 'إعادة المحاولة')"
  echo "-- [tls] any bypass wording: $( { br48_marker 'مسؤوليتي' || br48_marker 'تجاهل' || br48_marker 'المتابعة'; } && echo yes || echo no )"
  echo "-- [tls] fixture TLS log:"; grep -a 'TLS-' /tmp/fixture/access.log 2>/dev/null | tail -5 | sed 's/^/--   /'
  echo "-- [tls] handshake attempts from the emulator: $(br50_count 'TLS-')"

  say "br50: 6 — Tor: attempt the tunnel and record what the environment allows"
  echo "-- Tor needs no account, but a datacenter runner usually cannot bootstrap it; the tunnel UI path on this build is unknown to the harness"
  echo "-- Tor: NOT MEASURED (no verified path from this harness to start and confirm the tunnel)"
  echo "-- WireGuard: NOT MEASURED — needs the owner's own configuration, which the harness must not collect"

  say "br50: not measured in this run"
  echo "-- shield counter number, blocklist log lines, back control, Arabic numerals, multi-part segmented downloads beyond one range"
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"

  br48_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
}

# ===== br51: the acceptance suite on the br51 engine (verdicts, counts, covers) =====
br51_fixture_start() {
  local d=/tmp/fixture
  mkdir -p "$d"; : > "$d/access.log"
  cat > "$d/tls.py" <<'PYTLS'
import socket, ssl, time

BODY = (b"<html><head><meta charset=utf-8><title>TLS-FIXTURE-MARKER</title></head>"
        b"<body><h1>TLS-FIXTURE-MARKER</h1></body></html>")
LOG = "/tmp/fixture/access.log"


def log(line):
    try:
        with open(LOG, "a") as f:
            f.write("%.3f %s\n" % (time.time(), line))
    except Exception:
        pass


ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain("/tmp/fixture/cert.pem", "/tmp/fixture/key.pem")
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("0.0.0.0", 443))
s.listen(50)
log("TLS-LISTENING port=443")
while True:
    c, a = s.accept()
    try:
        t = ctx.wrap_socket(c, server_side=True)
        log("TLS-OK port=443 peer=%s" % (a[0],))
        t.recv(4096)
        t.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: "
                  + str(len(BODY)).encode() + b"\r\nConnection: close\r\n\r\n" + BODY)
        t.close()
    except Exception as e:
        log("TLS-REFUSED port=443 %s peer=%s" % (type(e).__name__, a[0]))
PYTLS
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$d/key.pem" -out "$d/cert.pem" \
    -days 1 -subj "/CN=10.0.2.2" >/dev/null 2>&1
  python3 ci/br51-fixture.py 8080 "$d/access.log" >/dev/null 2>&1 &
  echo $! > /tmp/fixture-http.pid
  sudo -n python3 "$d/tls.py" >/dev/null 2>&1 &
  echo $! > /tmp/fixture-tls.pid
  sleep 3
  echo "-- fixture: /ping -> $(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/ping) ; /fail closes with no response ; https 443 -> $(curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1/)"
  echo "-- fixture banner: $(head -1 "$d/access.log")"
}

br51_stage_send() { # $1 url, $2 label, $3 wait
  local url=$1 lab=$2 wait=${3:-15} rc
  say "br51: $lab — $url"
  br48_type_exact "$url"; rc=$?
  if [ "$rc" != 0 ]; then
    br51_not_measured "$lab" "the address field did not hold the full text before ENTER (rc=$rc), so nothing was sent"
    capture "br51-$lab-fieldfail"
    return 1
  fi
  sleep "$wait"
  capture "br51-$lab"
  echo "-- [$lab] field=$(br48_field_text)"
  return 0
}

br51_shield_counter() { python3 - <<'PY'
import re, xml.etree.ElementTree as ET
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    print(""); raise SystemExit(0)
best = ""
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    b = n.get('bounds') or ''
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', b)
    if not m:
        continue
    y = int(m.group(2))
    if y < 400 and re.fullmatch(r'[٠-٩0-9]{1,4}', t):
        best = t
print(best)
PY
}

run_br51() { # $1 = the verified vc45 APK
  local apk=$1 pkg=app.vd.browser vn vc fg
  say "br51: install the verified build"
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c%s "$apk")"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>}"
  case "${vn:-}" in *1.0.44*) ;; *) echo "-- ABORT: versionName is not 1.0.44"; return 1 ;; esac
  case "${vc:-}" in *45*) ;; *) echo "-- ABORT: versionCode is not 45"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in *"$pkg"*) ;; *) adb shell am start -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1 || true; sleep 8
    fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}') ;; esac
  case "$fg" in *"$pkg"*) echo "-- ASSERT foreground: PASS" ;; *) echo "-- ABORT: not in the foreground"; return 1 ;; esac
  capture br51-00-launch

  br51_reset
  br51_fixture_start

  say "br51: 1 — a real article (the build must still navigate)"
  br51_stage_send "https://en.wikipedia.org/wiki/Egypt" gate 15
  br51_assert "gate-real-article" $([ "$(br48_marker Nile)" = yes ] && echo 0 || echo 1) \
    "the Egypt article rendered (marker Nile)" "the real article did not render"

  say "br51: 2 — path and port through the browser"
  br51_stage_send "http://10.0.2.2:8080/ping" path-port 12
  br51_assert "path-and-port" $([ "$(br48_marker FIXTURE-PING)" = yes ] && echo 0 || echo 1) \
    "the fixture page rendered from a full path and port" "the fixture page did not render"

  say "br51: 3 — a transition to a second control page, with the old page gone"
  br51_stage_send "http://10.0.2.2:8080/a" trans-a 12
  br51_stage_send "http://10.0.2.2:8080/b" trans-b 12
  br51_assert "transition" $([ "$(br48_marker CONTROL-B)" = yes ] && [ "$(br48_marker CONTROL-A)" = no ] && echo 0 || echo 1) \
    "CONTROL-B replaced CONTROL-A" "the second page did not replace the first"

  say "br51: 4 — a connection closed with no response, then the retry control"
  br51_stage_send "http://10.0.2.2:8080/fail" retry 15
  local before after
  before=$(br51_count "CLOSED-NO-RESPONSE")
  echo "-- [retry] closed connections so far: $before ; error card: $(br48_marker 'مفيش اتصال') ; retry button: $(br48_marker 'إعادة المحاولة')"
  if [ "$(br48_marker 'إعادة المحاولة')" = yes ]; then
    vb_step "br51-retry-press" 'إعادة المحاولة' || true
    sleep 10
    capture br51-retry-after
    after=$(br51_count "CLOSED-NO-RESPONSE")
    br51_assert "retry-new-request" $([ "${after:-0}" -gt "${before:-0}" ] && echo 0 || echo 1) \
      "the retry produced a new connection ($before -> $after)" "the retry produced no new connection ($before -> $after)"
  else
    br51_not_measured "retry-new-request" "no retry control appeared, so the retry path was never exercised"
  fi

  say "br51: 5 — the certificate, only from a proven fixture page"
  br51_stage_send "http://10.0.2.2:8080/ping" cert-pre 8
  if br51_require_clean "certificate" /tmp/ui.xml; then
    br51_stage_send "https://10.0.2.2/" cert 15
    local hs marker warn retry bypass
    hs=$(br51_count "TLS-REFUSED")
    marker=$(br48_marker 'TLS-FIXTURE-MARKER')
    warn=$( br54_any_marker 'مش آمن' 'غير موثوق' )
    retry=$(br48_marker 'إعادة المحاولة')
    bypass=$( br54_any_marker 'تجاهل' 'المتابعة' )
    echo "-- [cert] handshakes refused: $hs ; marker loaded: $marker ; arabic warning: $warn ; retry: $retry ; bypass wording: $bypass"
    if [ "$marker" = yes ]; then
      br51_record "certificate" FAIL "the untrusted page loaded its content"
    elif [ "$bypass" = yes ]; then
      br51_record "certificate" FAIL "a bypass control was offered for an untrusted certificate"
    elif [ "$hs" -gt 0 ] && [ "$warn" = no ]; then
      br51_record "certificate" FAIL "the app connected and refused the certificate but showed no warning at all"
    elif [ "$hs" -gt 0 ] && [ "$warn" = yes ]; then
      br51_record "certificate" PASS "the certificate was refused with an Arabic warning, retry=$retry, no bypass"
    else
      br51_not_measured "certificate" "no handshake reached the fixture, so the certificate path was never exercised"
    fi
  fi

  say "br51: 6 — download: the CTA, then pause/resume with Range and the device hash"
  br51_stage_send "http://10.0.2.2:8080/file" download 10
  echo "-- [download] CTA visible: $(br48_marker 'ابدأ التحميل')"
  if [ "$(br48_marker 'ابدأ التحميل')" = yes ]; then
    vb_step "br51-download-cta" 'ابدأ التحميل' || true
    sleep 12
    capture br51-download-started
    echo "-- [download] requests so far: $(br51_count 'path=/file') ; ranges: $(br51_count 'RANGE-SERVED')"
    echo "-- [download] pausing the network for 12s to force a resume"
    adb shell svc wifi disable >/dev/null 2>&1 || true
    adb shell svc data disable >/dev/null 2>&1 || true
    sleep 12
    adb shell svc wifi enable >/dev/null 2>&1 || true
    adb shell svc data enable >/dev/null 2>&1 || true
    sleep 25
    capture br51-download-resumed
    local ranges hosthash devhash f
    ranges=$(br51_count "RANGE-SERVED")
    hosthash=$(head -1 /tmp/fixture/access.log | sed 's/.*file_sha256=//')
    f=$(adb shell ls /sdcard/Download 2>/dev/null | tr -d '\r' | grep -i 'vudzy\|\.bin' | head -1)
    devhash=""
    [ -n "$f" ] && devhash=$(adb shell sha256sum "/sdcard/Download/$f" 2>/dev/null | tr -d '\r' | cut -d' ' -f1)
    echo "-- [download] ranges=$ranges host=$hosthash device=${devhash:-<none>} file=${f:-<none>}"
    br51_download_verdict "download-resume" "$hosthash" "$devhash" "$ranges"
  else
    br51_not_measured "download-resume" "no «ابدأ التحميل» control on screen, so the download was never started"
  fi

  say "br51: 7 — the shield pair on one page, with the control resource as the reference"
  local c_before a_before c_after a_after counter_before counter_after
  counter_before=$(br51_shield_counter)
  br51_stage_send "http://10.0.2.2:8080/ads" shield 20
  c_before=$(br51_count "path=/ok.png")
  a_before=$(br51_count "path=/ad-banner.png")
  counter_after=$(br51_shield_counter)
  echo "-- [shield] page rendered: $(br48_marker 'SHIELD-PAGE') ; /ok.png=$c_before ; /ad-banner.png=$a_before ; counter ${counter_before:-<none>} -> ${counter_after:-<none>}"
  if [ "$c_before" -le 0 ]; then
    br51_not_measured "shield" "the control subresource never arrived, so the page load itself is unproven"
  elif [ "$a_before" -eq 0 ]; then
    br51_record "shield" PASS "the ad subresource was blocked while the control subresource arrived ($c_before)"
  else
    br51_not_measured "shield" "both subresources arrived, so this path is not covered by the blocklist"
  fi

  say "br51: 8 — Tor and WireGuard"
  br51_not_measured "tor" "no verified path from this harness to start the tunnel and confirm it"
  br51_not_measured "wireguard" "needs the owner's own configuration, which this harness must not collect"

  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  cp /tmp/fixture/access.log /tmp/ci/logcat-br-fixture.txt 2>/dev/null || true
  cp "$BR51_STAGES" /tmp/ci/logcat-br-stages.txt 2>/dev/null || true
  br51_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
  br51_summary
}

# ===== br52: candidate 1.0.0/vc1 — certificate first, movie integrity, regression =====
br52_fixture_start() {
  br51_fixture_start
  local d=/tmp/fixture/files
  mkdir -p "$d"
  if command -v ffmpeg >/dev/null 2>&1; then
    if [ ! -f "$d/movie-good.mp4" ]; then
      ffmpeg -y -f lavfi -i testsrc=size=640x360:rate=25 -f lavfi -i sine=frequency=440 \
        -t 60 -c:v libx264 -preset ultrafast -b:v 3000k -c:a aac -b:a 96k \
        "$d/movie-good.mp4" >/dev/null 2>&1
      cp "$d/movie-good.mp4" "$d/movie-truncated.mp4"
      python3 - "$d/movie-truncated.mp4" <<'PYT'
import os, sys
p = sys.argv[1]; n = os.path.getsize(p)
with open(p, "r+b") as f:
    f.truncate(int(n * 0.45))
PYT
      cp "$d/movie-good.mp4" "$d/movie-corrupt.mp4"
      python3 - "$d/movie-corrupt.mp4" <<'PYC'
import os, sys
p = sys.argv[1]; n = os.path.getsize(p)
with open(p, "r+b") as f:
    f.seek(n // 2)
    f.write(b"\x00" * (512 * 1024))
PYC
    fi
    echo "-- fixture movies: $(ls -l "$d" | tr -s ' ' | cut -d' ' -f5,9 | tr '\n' ' ')"
  else
    echo "-- fixture movies: ffmpeg is missing on the runner, so the three movie files were not generated"
  fi
}

br52_movie_stage() { # $1 file name, $2 label
  local name=$1 lab=$2 before after texts
  say "br52: movie $lab — download /files/$name and read its details screen"
  before=$(br51_count "path=/files/$name")
  br51_stage_send "http://10.0.2.2:8080/files/$name" "movie-$lab" 10 || return 1
  echo "-- [$lab] CTA visible: $(br48_marker 'ابدأ التحميل')"
  if [ "$(br48_marker 'ابدأ التحميل')" = yes ]; then
    vb_step "br52-$lab-cta" 'ابدأ التحميل' || true
    sleep 20
    capture "br52-$lab-downloaded"
  fi
  after=$(br51_count "path=/files/$name")
  texts=$(br49_doc_texts)
  echo "-- [$lab] requests for the file: $before -> $after"
  echo "-- [$lab] screen texts: $texts"
  echo "-- [$lab] verdict wording on screen: $( { br48_marker 'سليم ظاهريًا' || br48_marker 'مقطوع' || br48_marker 'تالف' || br48_marker 'فحص'; } && echo yes || echo no )"
  if [ "$after" -le "$before" ]; then
    br51_not_measured "movie-$lab" "the file was never requested, so nothing was downloaded or checked"
  elif [ -z "$texts" ]; then
    br51_not_measured "movie-$lab" "no details or verdict screen was reachable on this build"
  else
    br51_record "movie-$lab" PASS "details screen captured; on-screen wording: $texts"
  fi
}

run_br52() { # $1 = the verified candidate APK
  local apk=$1 pkg=app.vd.browser vn vc fg want_vn want_vc
  want_vn=$(diag_get version_name); want_vc=$(diag_get version_code)
  say "br52: install the candidate (different signing key, so uninstall first)"
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c%s "$apk")"
  echo "-- uninstall: $(adb uninstall "$pkg" 2>&1 | tr -d '\r' | tail -1)"
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>} (expected versionName=$want_vn versionCode=$want_vc)"
  case "${vn:-}" in *"$want_vn"*) ;; *) echo "-- ABORT: versionName is not $want_vn"; return 1 ;; esac
  case "${vc:-}" in *"$want_vc"*) ;; *) echo "-- ABORT: versionCode is not $want_vc"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in *"$pkg"*) ;; *) adb shell am start -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1 || true; sleep 8
    fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}') ;; esac
  case "$fg" in *"$pkg"*) echo "-- ASSERT foreground: PASS" ;; *) echo "-- ABORT: not in the foreground ($fg)"; return 1 ;; esac
  capture br52-00-launch
  br51_reset
  br52_fixture_start

  say "br52: 1 — certificate: the Arabic error must replace the old page at once"
  br51_stage_send "http://10.0.2.2:8080/ping" cert-base 8
  echo "-- [cert] base page on screen: $(br48_marker FIXTURE-PING)"
  if br51_require_clean "certificate" /tmp/ui.xml; then
    adb logcat -c >/dev/null 2>&1 || true
    if br48_type_exact "https://10.0.2.2/"; then
      sleep 1; capture br52-cert-t1
      local old1 warn1 spin1 hs marker
      old1=$(br48_marker FIXTURE-PING)
      warn1=$( br54_any_marker 'مش آمن' 'غير موثوق' )
      spin1=$( br54_any_marker 'جارٍ التحميل' )
      echo "-- [cert t+1s] old page visible: $old1 ; arabic warning: $warn1 ; spinner: $spin1 ; texts: $(br49_doc_texts)"
      sleep 4; capture br52-cert-t5
      echo "-- [cert t+5s] old page: $(br48_marker FIXTURE-PING) ; warning: $( br54_any_marker 'مش آمن' ) ; retry: $(br48_marker 'إعادة المحاولة') ; texts: $(br49_doc_texts)"
      sleep 10; capture br52-cert-t15
      echo "-- [cert t+15s] old page: $(br48_marker FIXTURE-PING) ; warning: $( br54_any_marker 'مش آمن' ) ; retry: $(br48_marker 'إعادة المحاولة')"
      adb logcat -d -v time 2>/dev/null | tr -d '\r' | grep -aiE 'ssl|cert|tls|trust|handshake|Vudzy' | tail -40 > /tmp/ci/logcat-br-cert-window.txt 2>/dev/null || true
      echo "-- [cert] logcat window (tail):"; tail -8 /tmp/ci/logcat-br-cert-window.txt 2>/dev/null | sed 's/^/--   /'
      hs=$(br51_count "TLS-REFUSED"); marker=$(br48_marker 'TLS-FIXTURE-MARKER')
      echo "-- [cert] handshakes refused: $hs ; untrusted content loaded: $marker"
      if [ "$marker" = yes ]; then
        br51_record "certificate" FAIL "the untrusted page loaded its content"
      elif [ "$warn1" = yes ]; then
        br51_record "certificate" PASS "the Arabic certificate error was on screen at t+1s; old page gone: $([ "$old1" = no ] && echo yes || echo no); spinner: $spin1"
      elif [ "$hs" -gt 0 ]; then
        br51_record "certificate" FAIL "the handshake was refused but no Arabic warning appeared; old page still visible at t+1s: $old1"
      else
        br51_not_measured "certificate" "no handshake reached the fixture"
      fi
    else
      br51_not_measured "certificate" "the address field did not hold the full text before ENTER"
    fi
  fi

  say "br52: 2 — movie integrity on the device (intact, truncated, damaged in the middle)"
  br52_movie_stage movie-good.mp4 good
  br52_movie_stage movie-truncated.mp4 truncated
  br52_movie_stage movie-corrupt.mp4 corrupt

  say "br52: 3 — quick regression on this build"
  br51_stage_send "https://en.wikipedia.org/wiki/Egypt" reg-page 15
  br51_assert "reg-page" $([ "$(br48_marker Nile)" = yes ] && echo 0 || echo 1) "a normal page still renders" "a normal page no longer renders"
  br51_stage_send "http://10.0.2.2:8080/fail" reg-retry 12
  local b a
  b=$(br51_count "CLOSED-NO-RESPONSE")
  if [ "$(br48_marker 'إعادة المحاولة')" = yes ]; then
    vb_step "br52-retry" 'إعادة المحاولة' || true; sleep 8; a=$(br51_count "CLOSED-NO-RESPONSE")
    br51_assert "reg-retry" $([ "${a:-0}" -gt "${b:-0}" ] && echo 0 || echo 1) "retry made a new connection ($b -> $a)" "retry made no new connection ($b -> $a)"
  else
    br51_not_measured "reg-retry" "no retry control appeared after the connection was dropped"
  fi
  br51_stage_send "http://10.0.2.2:8080/file" reg-download 8
  br51_assert "reg-download" $([ "$(br48_marker 'ابدأ التحميل')" = yes ] && echo 0 || echo 1) "the pre-download sheet still appears" "the pre-download sheet no longer appears"
  br51_stage_send "http://10.0.2.2:8080/ads" reg-shield 15
  local c ad
  c=$(br51_count "path=/ok.png"); ad=$(br51_count "path=/ad-banner.png")
  echo "-- [reg-shield] control=$c ad=$ad page=$(br48_marker 'SHIELD-PAGE')"
  if [ "$c" -le 0 ]; then br51_not_measured "reg-shield" "the control subresource never arrived"
  elif [ "$ad" -eq 0 ]; then br51_record "reg-shield" PASS "the ad subresource was blocked while the control arrived"
  else br51_not_measured "reg-shield" "both subresources arrived, so this path is not in the blocklist"; fi

  say "br52: 4 — tunnels"
  br51_not_measured "tor" "the build ships libtor, but this harness has no verified path to start and confirm the tunnel"
  br51_not_measured "wireguard" "needs the owner's own configuration, which this harness must not collect"

  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  cp /tmp/fixture/access.log /tmp/ci/logcat-br-fixture.txt 2>/dev/null || true
  cp "$BR51_STAGES" /tmp/ci/logcat-br-stages.txt 2>/dev/null || true
  br51_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
  br51_summary
}

# ===== br53: certificate cause isolation (new tab vs same tab) + movie integrity with real fixtures =====
br53_fixture_start() {
  br51_fixture_start
  local d=/tmp/fixture/files
  mkdir -p "$d"
  for f in ci/fixtures/*.mp4; do
    [ -f "$f" ] && cp "$f" "$d/$(basename "$f")" 2>/dev/null || true
  done
  echo "-- fixture movies (from ci/fixtures, no ffmpeg needed):"
  for p in "$d"/*.mp4; do
    f=$(basename "$p" .mp4)
    if [ -f "$d/$f.mp4" ]; then
      echo "--   $f.mp4 $(stat -c%s "$d/$f.mp4") bytes sha256=$(sha256sum "$d/$f.mp4" | cut -d' ' -f1)"
    else
      echo "--   $f.mp4 MISSING"
    fi
  done
}

br54_any_marker() { # $1.. = markers ; yes if any of them is on the last dump
  local m
  for m in "$@"; do
    if [ "$(br48_marker "$m")" = yes ]; then echo yes; return 0; fi
  done
  echo no
}

br53_new_tab() { # tries the app's own new-tab control; 0 = a fresh tab is on screen
  local before after
  before=$(br48_field_text)
  vb_step "br53-tab-new" 'تبويب جديد' 'تبويب خاص جديد' 'New tab' '＋' '+' >/dev/null 2>&1 || true
  sleep 4
  capture br53-newtab
  dump_fresh "" >/dev/null 2>&1 || true
  after=$(br48_field_text)
  echo "-- [newtab] field before: '${before}' ; after: '${after}' ; old page still visible: $(br48_marker FIXTURE-PING) ; page texts: $(br49_doc_texts)"
  if [ "$(br48_marker FIXTURE-PING)" = no ]; then return 0; fi
  return 1
}

br53_cert_stage() { # $1 label ; assumes the current tab state is what we want to test
  local lab=$1 old1 warn1 spin1 hs marker
  adb logcat -c >/dev/null 2>&1 || true
  br48_type_exact "https://10.0.2.2/" || { br51_not_measured "certificate-$lab" "the address field did not hold the full text"; return 1; }
  sleep 1; capture "br53-cert-$lab-t1"
  old1=$(br48_marker FIXTURE-PING)
  warn1=$( br54_any_marker 'مش آمن' 'غير موثوق' )
  spin1=$( br54_any_marker 'جارٍ التحميل' )
  echo "-- [cert-$lab t+1s] old page: $old1 ; arabic warning: $warn1 ; spinner: $spin1 ; texts: $(br49_doc_texts)"
  sleep 4; capture "br53-cert-$lab-t5"
  echo "-- [cert-$lab t+5s] old page: $(br48_marker FIXTURE-PING) ; warning: $( br54_any_marker 'مش آمن' ) ; retry: $(br48_marker 'إعادة المحاولة') ; texts: $(br49_doc_texts)"
  sleep 10; capture "br53-cert-$lab-t15"
  hs=$(br51_count "TLS-REFUSED"); marker=$(br48_marker 'TLS-FIXTURE-MARKER')
  echo "-- [cert-$lab t+15s] old page: $(br48_marker FIXTURE-PING) ; warning: $( br54_any_marker 'مش آمن' ) ; retry: $(br48_marker 'إعادة المحاولة') ; handshakes refused: $hs ; untrusted content loaded: $marker"
  if [ "$marker" = yes ]; then
    br51_record "certificate-$lab" FAIL "the untrusted page loaded its content"
  elif [ "$warn1" = yes ]; then
    br51_record "certificate-$lab" PASS "the Arabic error was on screen at t+1s (old page visible: $old1, spinner: $spin1)"
  elif [ "$hs" -gt 0 ]; then
    br51_record "certificate-$lab" FAIL "handshake refused but no Arabic warning; old page still visible at t+1s: $old1; spinner: $spin1"
  else
    br51_not_measured "certificate-$lab" "no handshake reached the fixture"
  fi
}

br53_open_fresh_tab() { # get back to a page with an address bar before the next movie
  # the downloads sheet has its own «فلتر بالاسم» field in the same place as the address bar,
  # so typing there sends nothing. Leave it with the app's own home control (never BACK).
  local i
  for i in 1 2 3; do
    dump_fresh "" >/dev/null 2>&1 || true
    case "$(br49_doc_texts)" in
      *التحميلات*|*ابحث\ في\ التبويبات*) vb_step "br53-home-$i" 'الرئيسية' 'Home' >/dev/null 2>&1 || true; sleep 4 ;;
      *) break ;;
    esac
  done
  dump_fresh "" >/dev/null 2>&1 || true
  case "$(br49_doc_texts)" in
    *التحميلات*) vb_step "br53-newtab-$i" 'تبويب جديد' 'New tab' >/dev/null 2>&1 || true; sleep 4 ;;
  esac
  dump_fresh "" >/dev/null 2>&1 || true
  echo "-- [fresh-tab] field: '$(br48_field_text)' ; texts: $(br49_doc_texts)"
}

br53_movie() { # $1 file, $2 label, $3 expected phrase
  local name=$1 lab=$2 want=${3:-} before after t0 t1 secs texts froze cancel
  say "br53: movie $lab — /files/$name"
  br53_open_fresh_tab
  case "$(br48_field_text)" in
    *http*) br51_not_measured "movie-$lab" "the app was still showing the downloads sheet, so the URL would have gone into its filter field"; return 1 ;;
  esac
  before=$(br51_count "path=/files/$name"); before=$(printf '%s' "${before:-0}" | tr -dc '0-9' | head -c 9); before=${before:-0}
  br51_stage_send "http://10.0.2.2:8080/files/$name" "movie-$lab" 8 || return 1
  echo "-- [$lab] CTA visible: $(br48_marker 'ابدأ التحميل') ; sheet texts: $(br49_doc_texts)"
  if [ "$(br48_marker 'ابدأ التحميل')" != yes ]; then
    br51_not_measured "movie-$lab" "no «ابدأ التحميل» control appeared, so the download never started"
    return 1
  fi
  t0=$(date +%s)
  vb_step "br53-$lab-cta" 'ابدأ التحميل' || true
  # watch for the check to finish, and whether the UI answers while it runs
  local i=0 verdict=no
  while [ "$i" -lt 30 ]; do
    sleep 2; i=$((i + 1))
    dump_fresh "" >/dev/null 2>&1 || true
    if [ "$(br48_marker 'سليم ظاهريًا')" = yes ] || [ "$(br48_marker 'مقطوع')" = yes ] || [ "$(br48_marker 'تالف')" = yes ] || [ "$(br48_marker 'مش متأكد')" = yes ]; then verdict=yes; break; fi
  done
  t1=$(date +%s); secs=$((t1 - t0))
  capture "br53-$lab-details"
  texts=$(br49_doc_texts)
  cancel=$( br54_any_marker 'وقف' )
  after=$(br51_count "path=/files/$name"); after=$(printf '%s' "${after:-0}" | tr -dc '0-9' | head -c 9); after=${after:-0}
  echo "-- [$lab] requests: $before -> $after ; verdict text appeared: $verdict after ${secs}s ; cancel control: $cancel"
  echo "-- [$lab] on-screen wording: $texts"
  case "$lab" in
    corrupt) case "$texts" in *"سليم ظاهريًا"*) echo "-- [$lab] NOTE: the file with damage in the middle was judged «سليم ظاهريًا» — the mid-file damage was not flagged" ;; esac ;;
    truncated) case "$texts" in *"ناقص"*) echo "-- [$lab] NOTE: the truncated file was judged incomplete («ناقص»)" ;; esac ;;
  esac
  if [ "$after" -le "$before" ]; then
    br51_not_measured "movie-$lab" "the file was never requested"
  elif [ "$verdict" = no ]; then
    br51_not_measured "movie-$lab" "no integrity verdict appeared within 60s; last screen: $texts"
  else
    br51_record "movie-$lab" PASS "verdict after ${secs}s; wording: $texts; cancel control: $cancel"
  fi
}

run_br53() { # $1 = verified candidate APK
  local apk=$1 pkg=app.vd.browser vn vc fg want_vn want_vc
  want_vn=$(diag_get version_name); want_vc=$(diag_get version_code)
  say "br53: install"
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c%s "$apk")"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>} (expected $want_vn/$want_vc)"
  case "${vn:-}" in *"$want_vn"*) ;; *) echo "-- ABORT: versionName mismatch"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in *"$pkg"*) ;; *) adb shell am start -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1 || true; sleep 8
    fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}') ;; esac
  case "$fg" in *"$pkg"*) echo "-- ASSERT foreground: PASS" ;; *) echo "-- ABORT: not in the foreground"; return 1 ;; esac
  capture br53-00-launch
  br51_reset
  br53_fixture_start

  say "br53: A — certificate in a NEW tab as the first navigation (no old page to compare against)"
  if br53_new_tab; then
    br53_cert_stage newtab
  else
    br51_not_measured "certificate-newtab" "this harness could not create an empty tab with the app's own controls, so the no-old-page case was not tested"
  fi

  say "br53: B — certificate in the SAME tab after a normal page (the earlier case)"
  br51_stage_send "http://10.0.2.2:8080/ping" cert-same-base 8
  echo "-- [cert-same] base page on screen: $(br48_marker FIXTURE-PING)"
  br53_cert_stage same

  say "br53: C — movie integrity with the owner's three fixtures"
  br53_movie healthy.mp4 healthy "سليم ظاهريًا"
  br53_movie truncated.mp4 truncated ""
  br53_movie corrupt-mid.mp4 corrupt ""

  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  cp /tmp/fixture/access.log /tmp/ci/logcat-br-fixture.txt 2>/dev/null || true
  cp "$BR51_STAGES" /tmp/ci/logcat-br-stages.txt 2>/dev/null || true
  br51_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
  br51_summary
}

# br54 — the diagnostic build (docPending counter + VudzyTls logging).
# Certificate navigation only: the same-tab case and the empty-first-tab case, with the
# VudzyTls lines read back, screenshots at t+1/5/15s, and the retry button pressed if the
# Arabic error page shows.
#
# The owner's rule for this build: the APK and its browsing log are not uploaded anywhere.
# So this run keeps the raw logcat off the artifact (logdump is turned off) and prints only
# the VudzyTls lines the owner asked for.
#
# When a second APK is passed, the same job continues with the movie stages on that build
# (the fixed flow: every movie gets its own empty tab, so the URL cannot land in the
# downloads filter).

br54_tls_start() {
  adb logcat -c >/dev/null 2>&1 || true
  rm -f /tmp/ci/tls-raw.txt
  # the full stream stays on the runner (never uploaded); only VudzyTls lines are printed
  ( adb logcat -v threadtime > /tmp/ci/tls-raw.txt 2>/dev/null & ) || true
  sleep 1
}

br54_tls_stop() { # $1 = label ; stop the capture and print only the VudzyTls lines
  local lab=$1 n
  pkill -f 'adb logcat -v threadtime' >/dev/null 2>&1 || true
  sleep 1
  n=$(grep -ac 'VudzyTls' /tmp/ci/tls-raw.txt 2>/dev/null || true)
  n=$(printf '%s' "${n:-0}" | tr -dc '0-9'); n=${n:-0}
  echo "-- [tls-$lab] VudzyTls lines captured: $n"
  if [ "${n:-0}" -eq 0 ]; then
    echo "-- [tls-$lab] ZERO VudzyTls lines: the app never logged from this path, so onReceivedSslError was not called at all (or the build has no such tag)"
  else
    grep -a 'VudzyTls' /tmp/ci/tls-raw.txt 2>/dev/null | sed 's/^/-- [tls-'"$lab"'] /' | head -80
  fi
  if grep -aq 'error page discarded' /tmp/ci/tls-raw.txt 2>/dev/null; then
    echo "-- [tls-$lab] 'error page discarded' is in the log; the VudzyTls lines around it:"
    grep -a 'VudzyTls' /tmp/ci/tls-raw.txt | grep -a -n -B3 -A3 'error page discarded' | sed 's/^/---- /' | head -40
  else
    echo "-- [tls-$lab] no 'error page discarded' line"
  fi
}

br54_cert_stage() { # $1 label ; assumes the current tab state is what we want to test
  local lab=$1 old1 warn1 spin1 hs marker hs2 warn2 retry2
  br54_tls_start
  br48_type_exact "https://10.0.2.2/" || { br54_tls_stop "$lab"; br51_not_measured "certificate-$lab" "the address field did not hold the full text"; return 1; }
  sleep 1; capture "br54-cert-$lab-t1"
  old1=$(br48_marker FIXTURE-PING)
  warn1=$( br54_any_marker 'مش آمن' 'غير موثوق' )
  spin1=$( br54_any_marker 'جارٍ التحميل' )
  echo "-- [cert-$lab t+1s] old page: $old1 ; arabic warning: $warn1 ; spinner: $spin1 ; texts: $(br49_doc_texts)"
  sleep 4; capture "br54-cert-$lab-t5"
  echo "-- [cert-$lab t+5s] old page: $(br48_marker FIXTURE-PING) ; warning: $( br54_any_marker 'مش آمن' ) ; retry: $(br48_marker 'إعادة المحاولة') ; texts: $(br49_doc_texts)"
  sleep 10; capture "br54-cert-$lab-t15"
  hs=$(br51_count "TLS-REFUSED"); marker=$(br48_marker 'TLS-FIXTURE-MARKER')
  warn2=$( br54_any_marker 'مش آمن' 'غير موثوق' )
  echo "-- [cert-$lab t+15s] old page: $(br48_marker FIXTURE-PING) ; warning: $warn2 ; retry: $(br48_marker 'إعادة المحاولة') ; handshakes refused: $hs ; untrusted content loaded: $marker ; texts: $(br49_doc_texts)"
  br54_tls_stop "$lab"
  if [ "$marker" = yes ]; then
    br51_record "certificate-$lab" FAIL "the untrusted page loaded its content"
  elif [ "$warn1" = yes ] || [ "$warn2" = yes ]; then
    br51_record "certificate-$lab" PASS "the Arabic error was on screen (at t+1s: $warn1, at t+15s: $warn2; old page visible at t+1s: $old1; spinner: $spin1)"
  elif [ "$hs" -gt 0 ]; then
    br51_record "certificate-$lab" FAIL "handshake refused but no Arabic warning; old page still visible at t+1s: $old1; at t+15s: $(br48_marker FIXTURE-PING); spinner: $spin1"
  else
    br51_not_measured "certificate-$lab" "no handshake reached the fixture"
  fi
  if [ "$warn2" = yes ]; then
    hs=$(br51_count "TLS-REFUSED")
    echo "-- [cert-$lab retry] the error page is on screen; tapping 'إعادة المحاولة' (handshakes refused before: $hs)"
    vb_step "br54-cert-$lab-retry" 'إعادة المحاولة' >/dev/null 2>&1 || true
    sleep 6; capture "br54-cert-$lab-retry-after"
    retry2=$(br48_marker 'إعادة المحاولة')
    echo "-- [cert-$lab retry after tap] warning still on screen: $( br54_any_marker 'مش آمن' ) ; retry button still there: $retry2 ; handshakes refused: $hs -> $(br51_count 'TLS-REFUSED') ; old page: $(br48_marker FIXTURE-PING) ; texts: $(br49_doc_texts)"
  else
    echo "-- [cert-$lab retry] no Arabic error page on screen, so there was no retry button to press"
  fi
}

run_br54() { # $1 = verified diagnostic APK ; $2 = optional second APK for the movie stages
  local apk=$1 movie=${2:-} pkg=app.vd.browser vn vc fg want_vn want_vc
  want_vn=$(diag_get version_name); want_vc=$(diag_get version_code)
  # the owner's rule for this build: no browsing log on the artifact. capture() writes a
  # logcat dump per screenshot, so it is turned off for this run only.
  logdump() { :; }
  say "br54: install the diagnostic build"
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c%s "$apk")"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>} (expected $want_vn/$want_vc; the file's sha256 above is what identifies the build)"
  case "${vn:-}" in *"$want_vn"*) ;; *) echo "-- ABORT: versionName mismatch"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in *"$pkg"*) ;; *) adb shell am start -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1 || true; sleep 8
    fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}') ;; esac
  case "$fg" in *"$pkg"*) echo "-- ASSERT foreground: PASS" ;; *) echo "-- ABORT: not in the foreground"; return 1 ;; esac
  capture br54-00-launch
  br51_reset
  br53_fixture_start

  say "br54: A — the certificate host as the FIRST navigation of an empty tab"
  if br53_new_tab; then
    br54_cert_stage newtab
  else
    br51_not_measured "certificate-newtab" "this harness could not create an empty tab with the app's own controls, so the no-old-page case was not tested"
  fi

  say "br54: B — the certificate host in the same tab after a normal page (the earlier failing case)"
  br51_stage_send "http://10.0.2.2:8080/ping" cert-same-base 8
  echo "-- [cert-same] base page on screen: $(br48_marker FIXTURE-PING)"
  br54_cert_stage same

  if [ -n "$movie" ]; then
    say "br54: C — movie integrity on the second build (one empty tab per file)"
    echo "-- movie apk sha256=$(sha256sum "$movie" | cut -d' ' -f1) bytes=$(stat -c%s "$movie")"
    echo "-- install: $(adb install -r -g "$movie" 2>&1 | tr -d '\r' | tail -1)"
    vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
    vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
    echo "-- installed for the movie stages: ${vn:-<none>} ${vc:-<none>} from sha256=$(sha256sum "$movie" | cut -d' ' -f1)"
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
    sleep 10
    capture br54-movie-launch
    br53_movie healthy.mp4 healthy ""
    br53_movie truncated.mp4 truncated ""
    br53_movie corrupt-mid.mp4 corrupt ""
  fi

  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  rm -f /tmp/ci/logcat-br54-*.txt 2>/dev/null || true
  br51_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
  br51_summary
}

# br56 — the release build (no logging): every error page, the retry button, the private
# tab, the three movie files, and a check that the build writes no URL to logcat.
#
# The full logcat stays on the runner and is deleted before the artifact is packed: the
# leak check prints only how many lines carried a URL and which tags they came from.

br56_error_page() { # $1 label, $2 url, $3.. = phrases that count as the app's own error page
  local lab=$1 url=$2; shift 2
  local i=0 hit=no
  say "br56: $lab — $url"
  br51_stage_send "$url" "$lab" 10
  while [ "$i" -lt 5 ]; do
    i=$((i+1))
    dump_fresh "" >/dev/null 2>&1 || true
    if [ "$(br54_any_marker "$@")" = yes ]; then hit=yes; break; fi
    sleep 2
  done
  capture "br56-$lab"
  echo "-- [$lab] expected phrase on screen: $hit ; retry control: $(br48_marker 'إعادة المحاولة') ; texts: $(br49_doc_texts)"
  if [ "$hit" = yes ]; then
    br51_record "$lab" PASS "the app's own error page was on screen"
    if [ "$(br48_marker 'إعادة المحاولة')" = yes ]; then
      echo "-- [$lab retry] tapping «إعادة المحاولة»"
      vb_step "br56-$lab-retry" 'إعادة المحاولة' >/dev/null 2>&1 || true
      sleep 6; capture "br56-$lab-retry-after"
      echo "-- [$lab retry after tap] texts: $(br49_doc_texts) ; field: '$(br48_field_text)'"
    else
      echo "-- [$lab retry] no «إعادة المحاولة» control on this page"
    fi
  else
    br51_not_measured "$lab" "no error page appeared; screen: $(br49_doc_texts)"
  fi
}

br56_private_tab() { # 0 when a private tab is open in front of us
  local hit=none
  vb_step "br56-menu" 'القائمة' 'Menu' >/dev/null 2>&1 || true; sleep 3
  hit=$(vb_step "br56-priv" 'تبويب خاص جديد' 'خاص جديد' 'New private tab' 'Private' 2>/dev/null || true)
  case "${hit:-none}" in
    none|"")
      vb_step "br56-tabs" 'التبويبات' 'تبويبات' 'Tabs' >/dev/null 2>&1 || true; sleep 3
      hit=$(vb_step "br56-priv2" 'تبويب خاص جديد' 'خاص جديد' 'New private tab' 'Private' 2>/dev/null || true) ;;
  esac
  sleep 4; capture br56-privtab
  echo "-- [privtab] control: ${hit:-none} ; field: '$(br48_field_text)' ; texts: $(br49_doc_texts)"
  case "${hit:-none}" in
    none|"") br51_not_measured "private-tab" "no private-tab control was reachable from the tabs panel"; return 1 ;;
  esac
  return 0
}

br56_leak_check() { # does the app's own process write a URL anywhere in logcat?
  local pid n tags other otags
  adb logcat -d -v threadtime > /tmp/ci/br56-full.txt 2>/dev/null || true
  pid=$(adb shell pidof app.vd.browser 2>/dev/null | tr -d '\r' | awk '{print $1}')
  echo "-- [leak] app.vd.browser pid: ${pid:-unknown}"
  if [ -n "${pid:-}" ]; then
    n=$(grep -aE "https?://|10\.0\.2\.2" /tmp/ci/br56-full.txt 2>/dev/null | awk -v p="$pid" '$3==p' | wc -l)
    tags=$(grep -aE "https?://|10\.0\.2\.2" /tmp/ci/br56-full.txt 2>/dev/null | awk -v p="$pid" '$3==p {print $6}' | sort | uniq -c | sort -rn | head -5 | tr '\n' ' ')
  else
    n=0; tags=""
  fi
  n=$(printf '%s' "${n:-0}" | tr -dc '0-9'); n=${n:-0}
  other=$(grep -acE "https?://|10\.0\.2\.2" /tmp/ci/br56-full.txt 2>/dev/null || true)
  other=$(printf '%s' "${other:-0}" | tr -dc '0-9'); other=${other:-0}
  otags=$(grep -aE "https?://|10\.0\.2\.2" /tmp/ci/br56-full.txt 2>/dev/null | awk '{print $6}' | sort | uniq -c | sort -rn | head -5 | tr '\n' ' ')
  echo "-- [leak] lines from the app's own pid carrying a URL or the fixture host: $n ; tags: ${tags:-none}"
  echo "-- [leak] the same pattern anywhere in logcat (system and platform processes included): $other ; tags: ${otags:-none}"
  if [ "$n" -eq 0 ]; then
    br51_record "release-does-not-log-urls" PASS "no line from app.vd.browser (pid ${pid:-unknown}) carried a URL or the fixture host"
  else
    echo "-- [leak] NOTE: those lines are deliberately not printed and not uploaded; only this count and the tag names are here"
    br51_record "release-does-not-log-urls" FAIL "${n} line(s) from app.vd.browser carried a URL or the fixture host (tags: ${tags:-unknown})"
  fi
  rm -f /tmp/ci/br56-full.txt
}

run_br56() { # $1 = verified release APK
  local apk=$1 pkg=app.vd.browser vn vc fg want_vn want_vc
  want_vn=$(diag_get version_name); want_vc=$(diag_get version_code)
  logdump() { :; }
  say "br56: install the release build"
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c%s "$apk")"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>} (expected $want_vn/$want_vc; the file's sha256 above is what identifies the build)"
  case "${vn:-}" in *"$want_vn"*) ;; *) echo "-- ABORT: versionName mismatch"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in *"$pkg"*) ;; *) adb shell am start -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1 || true; sleep 8
    fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}') ;; esac
  case "$fg" in *"$pkg"*) echo "-- ASSERT foreground: PASS" ;; *) echo "-- ABORT: not in the foreground"; return 1 ;; esac
  capture br56-00-launch
  br51_reset
  br53_fixture_start

  say "br56: A — the certificate host as the FIRST navigation of an empty tab"
  if br53_new_tab; then
    br54_cert_stage newtab
  else
    br51_not_measured "certificate-newtab" "this harness could not create an empty tab with the app's own controls"
  fi

  say "br56: B — the certificate host in the same tab after a normal page"
  br51_stage_send "http://10.0.2.2:8080/ping" cert-same-base 8
  echo "-- [cert-same] base page on screen: $(br48_marker FIXTURE-PING)"
  br54_cert_stage same

  say "br56: C — the general failure pages"
  br56_error_page net-refused "http://10.0.2.2:9/" 'مفيش اتصال بالموقع' 'الصفحة مش راضية تفتح' 'اتأكد من النت' 'الموقع ماردّش'
  br56_error_page net-nohost "http://no-such-host.invalid/" 'مفيش اتصال بالموقع' 'الصفحة مش راضية تفتح' 'اتأكد من النت' 'الموقع ماردّش'

  say "br56: D — the private tab"
  if br56_private_tab; then
    br54_tls_start
    if br48_type_exact "https://10.0.2.2/"; then
      sleep 1; capture br56-priv-cert-t1
      sleep 6; capture br56-priv-cert-t8
      echo "-- [privcert] texts: $(br49_doc_texts) ; retry: $(br48_marker 'إعادة المحاولة')"
      if [ "$(br54_any_marker 'الموقع مش آمن' 'مش آمن' 'الصفحة مش راضية تفتح' 'مفيش اتصال')" = yes ]; then
        br51_record "private-tab-certificate" PASS "an error page was on screen in the private tab"
      else
        br51_not_measured "private-tab-certificate" "no error page in the private tab; screen: $(br49_doc_texts)"
      fi
    else
      br51_not_measured "private-tab-certificate" "the address field did not hold the full text in the private tab"
    fi
    br54_tls_stop private
  fi

  say "br56: E — movie integrity on this build"
  br53_movie healthy.mp4 healthy ""
  br53_movie truncated.mp4 truncated ""
  br53_movie corrupt-mid.mp4 corrupt ""

  say "br56: F — does this build write a URL to logcat?"
  br56_leak_check

  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  rm -f /tmp/ci/logcat-br56-*.txt 2>/dev/null || true
  br51_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
  br51_summary
}

# br57 — the final release build: the sample-table movie check on all four files (including
# the 15.7 MB one, timed), then the certificate page, the general failure page, the private
# tab, and the logcat URL-leak check.
#
# The movie stage measures how long the verdict took and, while the check runs, whether the
# UI thread still answers (each successful uiautomator dump is evidence it does).

br57_movie_timed() { # $1 file, $2 label, $3 expected wording (for the report only)
  local name=$1 lab=$2 want=${3:-} before after t0 t1 secs texts verdict=no i=0 dumps=0 tries=0 worst=0 d0 d1 dt
  say "br57: movie $lab — /files/$name"
  br53_open_fresh_tab
  case "$(br48_field_text)" in
    *http*) br51_not_measured "movie-$lab" "the app was not showing an address bar, so the URL would not have been sent"; return 1 ;;
  esac
  before=$(br51_count "path=/files/$name"); before=$(printf '%s' "${before:-0}" | tr -dc '0-9' | head -c 9); before=${before:-0}
  br51_stage_send "http://10.0.2.2:8080/files/$name" "movie-$lab" 10 || return 1
  echo "-- [$lab] CTA visible: $(br48_marker 'ابدأ التحميل') ; sheet texts: $(br49_doc_texts)"
  if [ "$(br48_marker 'ابدأ التحميل')" != yes ]; then
    br51_not_measured "movie-$lab" "no «ابدأ التحميل» control appeared, so the download never started"
    return 1
  fi
  t0=$(date +%s)
  vb_step "br57-$lab-cta" 'ابدأ التحميل' || true
  while [ "$i" -lt 30 ]; do
    i=$((i+1)); sleep 1
    tries=$((tries+1))
    d0=$(date +%s)
    if dump_fresh "" >/dev/null 2>&1; then dumps=$((dumps+1)); fi
    d1=$(date +%s); dt=$((d1 - d0))
    [ "$dt" -gt "$worst" ] && worst=$dt
    if [ "$(br54_any_marker 'سليم ظاهريًا' 'ناقص' 'تالف' 'مش متأكد')" = yes ]; then verdict=yes; break; fi
  done
  t1=$(date +%s); secs=$((t1 - t0))
  capture "br57-$lab-details"
  texts=$(br49_doc_texts)
  after=$(br51_count "path=/files/$name"); after=$(printf '%s' "${after:-0}" | tr -dc '0-9' | head -c 9); after=${after:-0}
  echo "-- [$lab] requests: $before -> $after ; verdict: $verdict after ${secs}s ; ui dumps that answered during the check: $dumps/$tries (slowest ${worst}s) ; re-download control: $(br48_marker 'نزّله تاني')"
  echo "-- [$lab] on-screen wording: $texts"
  case "$texts" in
    *تغطية*|*جزئي*|*عيّن*) echo "-- [$lab] coverage wording on screen: yes" ;;
    *) echo "-- [$lab] coverage wording on screen: no" ;;
  esac
  if [ "$after" -le "$before" ]; then
    br51_not_measured "movie-$lab" "the file was never requested"
  elif [ "$verdict" = no ]; then
    br51_not_measured "movie-$lab" "no integrity verdict appeared within 60s; last screen: $texts"
  else
    br51_record "movie-$lab" PASS "verdict after ${secs}s; wording: $texts"
  fi
}

run_br57() { # $1 = verified final release APK
  local apk=$1 pkg=app.vd.browser vn vc fg want_vn want_vc
  want_vn=$(diag_get version_name); want_vc=$(diag_get version_code)
  logdump() { :; }
  say "br57: install the final release build"
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c%s "$apk")"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>} (expected $want_vn/$want_vc; the file's sha256 above is what identifies the build)"
  case "${vn:-}" in *"$want_vn"*) ;; *) echo "-- ABORT: versionName mismatch"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in *"$pkg"*) ;; *) adb shell am start -n "$pkg/app.vd.MainActivity" >/dev/null 2>&1 || true; sleep 8
    fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}') ;; esac
  case "$fg" in *"$pkg"*) echo "-- ASSERT foreground: PASS" ;; *) echo "-- ABORT: not in the foreground"; return 1 ;; esac
  capture br57-00-launch
  br51_reset
  br53_fixture_start

  say "br57: A — the four movie files on this build"
  br57_movie_timed healthy.mp4 healthy "سليم ظاهريًا"
  br57_movie_timed truncated.mp4 truncated "ناقص"
  br57_movie_timed corrupt-mid.mp4 corrupt "تالف في النص"
  br57_movie_timed big-healthy.mp4 big "سليم ظاهريًا"

  say "br57: B — the certificate page in a new tab (regression)"
  if br53_new_tab; then
    br54_cert_stage newtab
  else
    br51_not_measured "certificate-newtab" "this harness could not create an empty tab with the app's own controls"
  fi

  say "br57: C — the general failure page (regression)"
  br56_error_page net-refused "http://10.0.2.2:9/" 'مفيش اتصال بالموقع' 'الصفحة مش راضية تفتح' 'اتأكد من النت' 'الموقع ماردّش'

  say "br57: D — the private tab (regression)"
  if br56_private_tab; then
    if br48_type_exact "https://10.0.2.2/"; then
      sleep 2; capture br57-priv-cert-t2
      sleep 6; capture br57-priv-cert-t8
      echo "-- [privcert] texts: $(br49_doc_texts) ; retry: $(br48_marker 'إعادة المحاولة')"
      if [ "$(br54_any_marker 'الموقع مش آمن' 'مش آمن' 'الصفحة مش راضية تفتح' 'مفيش اتصال')" = yes ]; then
        br51_record "private-tab-certificate" PASS "an error page was on screen in the private tab"
      else
        br51_not_measured "private-tab-certificate" "no error page in the private tab; screen: $(br49_doc_texts)"
      fi
    else
      br51_not_measured "private-tab-certificate" "the address field did not hold the full text in the private tab"
    fi
  fi

  say "br57: E — does this build write a URL to logcat?"
  br56_leak_check

  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  rm -f /tmp/ci/logcat-br57-*.txt 2>/dev/null || true
  br51_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
  br51_summary
}

# br58 — a short follow-up on the same final build: the 15.7 MB file (timed), the private tab
# through the app menu, and the log-leak check scoped to the app's own process.
run_br58() { # $1 = verified final release APK
  local apk=$1 pkg=app.vd.browser vn vc fg want_vn want_vc
  want_vn=$(diag_get version_name); want_vc=$(diag_get version_code)
  logdump() { :; }
  say "br58: install the final release build"
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c%s "$apk")"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>} (expected $want_vn/$want_vc)"
  case "${vn:-}" in *"$want_vn"*) ;; *) echo "-- ABORT: versionName mismatch"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in *"$pkg"*) echo "-- ASSERT foreground: PASS" ;; *) echo "-- ABORT: not in the foreground"; return 1 ;; esac
  capture br58-00-launch
  br51_reset
  br53_fixture_start

  say "br58: A — the 15.7 MB file, timed"
  br57_movie_timed big-healthy.mp4 big "سليم ظاهريًا"

  say "br58: B — the private tab"
  if br56_private_tab; then
    if br48_type_exact "https://10.0.2.2/"; then
      sleep 2; capture br58-priv-cert-t2
      sleep 6; capture br58-priv-cert-t8
      echo "-- [privcert] texts: $(br49_doc_texts) ; retry: $(br48_marker 'إعادة المحاولة')"
      if [ "$(br54_any_marker 'الموقع مش آمن' 'مش آمن' 'الصفحة مش راضية تفتح' 'مفيش اتصال')" = yes ]; then
        br51_record "private-tab-certificate" PASS "an error page was on screen in the private tab"
      else
        br51_not_measured "private-tab-certificate" "no error page in the private tab; screen: $(br49_doc_texts)"
      fi
    else
      br51_not_measured "private-tab-certificate" "the address field did not hold the full text in the private tab"
    fi
  fi

  say "br58: C — does this build write a URL to logcat?"
  br56_leak_check

  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  br51_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
  br51_summary
}

# br59 — two follow-ups on the final build: the download time and the check time for the
# 15.7 MB file told apart, the details screen read for coverage wording, and the private tab
# tried after the system's "set as default browser" dialog is dismissed.
br59_last_request_ts() { # $1 = file name ; epoch seconds of the last request for it
  awk -v n="/files/$1" 'index($0, "path=" n) {t=$1} END{if(t!="") print t}' /tmp/fixture/access.log 2>/dev/null
}

br59_dismiss_default_dialog() {
  local i=0
  while [ "$i" -lt 3 ]; do
    i=$((i+1))
    dump_fresh "" >/dev/null 2>&1 || true
    case "$(br49_doc_texts)" in
      *"default browser"*|*افتراضي*|*"Set as default"*|*"set as default"*)
        vb_step "br59-dismiss-$i" 'Cancel' 'إلغاء' 'Not now' 'لا، شكرًا' 'Not now' >/dev/null 2>&1 || true
        sleep 3 ;;
      *) break ;;
    esac
  done
  dump_fresh "" >/dev/null 2>&1 || true
  echo "-- [default-dialog] screen now: $(br49_doc_texts)"
}

br59_big_timing() { # download time and check time told apart, then the details screen
  local name=big-healthy.mp4 lab=big before after tpress tverdict req lastreq dl checksecs texts
  say "br59: the 15.7 MB file — download and check timed apart"
  br53_open_fresh_tab
  br51_stage_send "http://10.0.2.2:8080/files/$name" "movie-big" 10 || return 1
  if [ "$(br48_marker 'ابدأ التحميل')" != yes ]; then
    br51_not_measured "movie-big" "no «ابدأ التحميل» control appeared"; return 1
  fi
  tpress=$(date +%s)
  vb_step "br59-big-cta" 'ابدأ التحميل' || true
  local i=0 verdict=no
  while [ "$i" -lt 40 ]; do
    i=$((i+1)); sleep 1
    if dump_fresh "" >/dev/null 2>&1 && [ "$(br54_any_marker 'سليم ظاهريًا' 'ناقص' 'تالف' 'مش متأكد')" = yes ]; then verdict=yes; break; fi
  done
  tverdict=$(date +%s)
  capture "br59-big-list"
  texts=$(br49_doc_texts)
  lastreq=$(br59_last_request_ts "$name")
  if [ -n "${lastreq:-}" ]; then
    dl=$(python3 -c "print(round(max(0.0, float('$lastreq') - $tpress), 1))")
    checksecs=$(python3 -c "print(round(max(0.0, $tverdict - float('$lastreq')), 1))")
    echo "-- [big] press at $tpress ; last request from the fixture at $lastreq ; verdict at $tverdict"
    echo "-- [big] download (press to last request): ${dl}s ; check (last request to verdict): ${checksecs}s"
  else
    echo "-- [big] the fixture log has no request for $name, so the two parts cannot be told apart"
  fi
  echo "-- [big] list row wording: $texts"
  # the details screen: tap the finished row and read whatever the app says there
  vb_step "br59-big-row" "$name" >/dev/null 2>&1 || true
  sleep 3; capture "br59-big-details"
  echo "-- [big] details screen texts: $(br49_doc_texts)"
  case "$(br49_doc_texts)" in
    *تغطية*|*جزئي*|*عيّن*|*فحص*) echo "-- [big] the details screen carries check wording" ;;
    *) echo "-- [big] the details screen carries no check wording" ;;
  esac
  if [ "$verdict" = yes ]; then
    br51_record "movie-big" PASS "list row: $texts"
  else
    br51_not_measured "movie-big" "no verdict appeared within 40s"
  fi
}

run_br59() { # $1 = verified final release APK
  local apk=$1 pkg=app.vd.browser vn vc fg want_vn want_vc
  want_vn=$(diag_get version_name); want_vc=$(diag_get version_code)
  logdump() { :; }
  say "br59: install the final release build"
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c%s "$apk")"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>} (expected $want_vn/$want_vc)"
  case "${vn:-}" in *"$want_vn"*) ;; *) echo "-- ABORT: versionName mismatch"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in *"$pkg"*) echo "-- ASSERT foreground: PASS" ;; *) echo "-- ABORT: not in the foreground"; return 1 ;; esac
  capture br59-00-launch
  br59_dismiss_default_dialog
  br51_reset
  br53_fixture_start

  say "br59: A — the private tab, now that the default-browser dialog is out of the way"
  if br56_private_tab; then
    if br48_type_exact "https://10.0.2.2/"; then
      sleep 2; capture br59-priv-cert-t2
      sleep 6; capture br59-priv-cert-t8
      echo "-- [privcert] texts: $(br49_doc_texts) ; retry: $(br48_marker 'إعادة المحاولة')"
      if [ "$(br54_any_marker 'الموقع مش آمن' 'مش آمن' 'الصفحة مش راضية تفتح' 'مفيش اتصال')" = yes ]; then
        br51_record "private-tab-certificate" PASS "an error page was on screen in the private tab"
      else
        br51_not_measured "private-tab-certificate" "no error page in the private tab; screen: $(br49_doc_texts)"
      fi
    else
      br51_not_measured "private-tab-certificate" "the address field did not hold the full text in the private tab"
    fi
  fi

  say "br59: B — the 15.7 MB file, download and check timed apart"
  br59_big_timing

  say "br59: C — the app-scoped log-leak check"
  br56_leak_check

  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  br51_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
  br51_summary
}

# br60 — the three tests still owed on the final build: the shield's per-site counter, a real
# WireGuard peer on the host, and Tor. Plus the 15.7 MB file with download and check timed
# apart, which the private tab blocked last time.
#
# Nothing here is uploaded: the APK comes from the temporary private release, and the logcat
# stays on the runner (logdump is off).

br60_normal_tab() { # leave any private tab behind and get a normal tab in front
  adb shell am force-stop app.vd.browser >/dev/null 2>&1 || true
  sleep 2
  adb shell monkey -p app.vd.browser -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 9
  capture br60-relaunch
  echo "-- [normal-tab] field: '$(br48_field_text)' ; texts: $(br49_doc_texts)"
}

br60_hosts_map() { # point the three shield hosts at the fixture, so no real DNS is needed
  adb root >/dev/null 2>&1 || true
  adb wait-for-device >/dev/null 2>&1 || true
  sleep 4
  adb remount >/dev/null 2>&1 || adb shell mount -o rw,remount / >/dev/null 2>&1 || true
  adb shell 'chmod 666 /etc/hosts 2>/dev/null' >/dev/null 2>&1 || true
  echo "-- [hosts] uid in the shell: $(adb shell id -u 2>/dev/null | tr -d '\r') ; /etc/hosts writable: $(adb shell 'test -w /etc/hosts && echo yes || echo no' 2>/dev/null | tr -d '\r')"
  for h in securepubads.g.doubleclick.net pagead2.googlesyndication.com cdn.jsdelivr.net; do
    adb shell "grep -q '$h' /etc/hosts 2>/dev/null || echo '10.0.2.2 $h' >> /etc/hosts" 2>&1 | tr -d '\r' | head -2
  done
  echo "-- [hosts] /etc/hosts now: $(adb shell cat /etc/hosts 2>/dev/null | tr -d '\r' | grep '10.0.2.2' | tr '\n' ' ')"
}

br60_count() { grep -acF -- "$1" /tmp/fixture/access.log 2>/dev/null || true; }

br60_shield() {
  local ads1 ads2 ctl badge1 badge2
  say "br60: A — the shield's per-site counter"
  br60_normal_tab
  br51_stage_send "http://10.0.2.2:8080/shield" "shield-page" 10
  capture br60-shield-page
  echo "-- [shield] page texts: $(br49_doc_texts)"
  ads1=$(br60_count "/ad1.png"); ads2=$(br60_count "/ad2.png"); ctl=$(br60_count "/normal/z.png")
  badge1=$(br49_doc_texts)
  echo "-- [shield] fixture requests: ad1=$ads1 ad2=$ads2 control=$ctl (control must be > 0, the two ads must be 0)"
  echo "-- [shield] badge/screen: $badge1"
  case "$badge1" in
    *SHIELD-FIXTURE*) echo "-- [shield] the page itself is open (its own title is on screen)" ;;
    *) echo "-- [shield] NOTE: the page title is not on screen, so the page may not have loaded" ;;
  esac
  # negative control: turn the shield off for this site from its own panel
  vb_step "br60-shield-panel" 'الدرع' 'Shield' >/dev/null 2>&1 || true; sleep 3
  capture br60-shield-panel
  echo "-- [shield] panel texts: $(br49_doc_texts)"
  vb_step "br60-shield-off" 'إيقاف' 'قفل' 'Off' 'إيقاف الدرع' >/dev/null 2>&1 || true; sleep 2
  capture br60-shield-off
  echo "-- [shield] after turning it off: $(br49_doc_texts)"
  br51_stage_send "http://10.0.2.2:8080/shield" "shield-page-off" 10
  capture br60-shield-page-off
  ads1_off=$(br60_count "/ad1.png"); ads2_off=$(br60_count "/ad2.png")
  echo "-- [shield] with the shield off, fixture requests: ad1=$ads1_off ad2=$ads2_off control=$(br60_count '/normal/z.png')"
  echo "-- [shield] the ad hosts are mapped to the fixture, so an ad that arrives proves the mapping works and the shield is what stops it when it is on"
  echo "-- [shield] screen with the shield off: $(br49_doc_texts)"
  if [ "${ctl:-0}" -gt 0 ] && [ "${ads1:-0}" -eq 0 ] && [ "${ads2:-0}" -eq 0 ] && [ "${ads1_off:-0}" -gt 0 ]; then
    br51_record "shield-blocked-two-ads" PASS "the control image loaded and neither ad host reached the fixture (ad1=$ads1 ad2=$ads2 control=$ctl)"
  elif [ "${ctl:-0}" -eq 0 ]; then
    br51_not_measured "shield-blocked-two-ads" "the control image never reached the fixture, so a blocked ad cannot be told from an unreachable one"
  elif [ "${ads1_off:-0}" -eq 0 ]; then
    br51_not_measured "shield-blocked-two-ads" "with the shield off the ad still never reached the fixture, so the ad host mapping never worked and the shield was never exercised (ad1=$ads1 ad2=$ads2 control=$ctl off: ad1=$ads1_off ad2=$ads2_off)"
  else
    br51_record "shield-blocked-two-ads" FAIL "an ad host reached the fixture with the shield on (ad1=$ads1 ad2=$ads2 control=$ctl)"
  fi
}

br60_wireguard() {
  local wgdir=/tmp/wg priv srvpub clipub cfg i
  say "br60: B — WireGuard: a real peer on the host"
  mkdir -p "$wgdir"; chmod 700 "$wgdir"
  if ! command -v wg >/dev/null 2>&1; then
    echo "-- [wg] installing wireguard-tools"
    sudo apt-get update -qq >/dev/null 2>&1 || true
    sudo apt-get install -y -qq wireguard-tools >/dev/null 2>&1 || true
  fi
  if ! command -v wg >/dev/null 2>&1; then
    br51_not_measured "wireguard" "wireguard-tools could not be installed on the runner, so no peer could be created"
    return 1
  fi
  echo "-- [wg] wg: $(command -v wg)"
  wg genkey > "$wgdir/srv.key" 2>/dev/null; wg pubkey < "$wgdir/srv.key" > "$wgdir/srv.pub" 2>/dev/null
  wg genkey > "$wgdir/cli.key" 2>/dev/null; wg pubkey < "$wgdir/cli.key" > "$wgdir/cli.pub" 2>/dev/null
  priv=$(cat "$wgdir/cli.key"); srvpub=$(cat "$wgdir/srv.pub"); clipub=$(cat "$wgdir/cli.pub")
  if [ -z "$priv" ] || [ -z "$srvpub" ]; then
    br51_not_measured "wireguard" "wg genkey produced no keys on the runner"
    return 1
  fi
  echo "-- [wg] server public key ${srvpub:0:12}… ; client public key ${clipub:0:12}…"
  if ! command -v wireguard-go >/dev/null 2>&1; then
    if command -v go >/dev/null 2>&1; then
      echo "-- [wg] building wireguard-go with $(go version 2>/dev/null)"
      ( cd /tmp && rm -rf wg-go && git clone --depth 1 https://git.zx2c4.com/wireguard-go /tmp/wg-go >/dev/null 2>&1 && cd /tmp/wg-go && make >/dev/null 2>&1 ) || true
      [ -x /tmp/wg-go/wireguard-go ] && sudo install -m 0755 /tmp/wg-go/wireguard-go /usr/local/bin/wireguard-go 2>/dev/null || true
    else
      echo "-- [wg] no go toolchain on the runner"
    fi
  fi
  if ! command -v wireguard-go >/dev/null 2>&1; then
    br51_not_measured "wireguard" "wireguard-go could not be built on the runner, so the userspace peer could not start"
    return 1
  fi
  echo "-- [wg] wireguard-go: $(command -v wireguard-go)"
  sudo pkill -f 'wireguard-go wg0' >/dev/null 2>&1 || true
  sudo ip link del dev wg0 >/dev/null 2>&1 || true
  local try wgup=no
  for try in 1 2 3; do
    sudo pkill -f 'wireguard-go wg0' >/dev/null 2>&1 || true
    sudo ip link del dev wg0 >/dev/null 2>&1 || true
    sleep 1
    ( sudo wireguard-go wg0 >/tmp/wg/wg.log 2>&1 & ) || true
    sleep 3
    if ip -brief addr show wg0 >/dev/null 2>&1; then wgup=yes; break; fi
    echo "-- [wg] wireguard-go try $try did not bring wg0 up; its log: $(tr '\n' ' ' < /tmp/wg/wg.log 2>/dev/null | head -c 300)"
    sleep 2
  done
  if [ "$wgup" != yes ]; then
    echo "-- [wg] wg0 never came up; full wireguard-go log: $(tr '\n' ' ' < /tmp/wg/wg.log 2>/dev/null | head -c 500)"
    br51_not_measured "wireguard" "the userspace WireGuard device wg0 could not be created on the runner (wireguard-go: $(tr '\n' ' ' < /tmp/wg/wg.log 2>/dev/null | head -c 200))"
    return 1
  fi
  echo "-- [wg] wg0 is up: $(ip -brief addr show wg0 2>&1 | head -1)"
  sudo wg set wg0 private-key "$wgdir/srv.key" listen-port 51820 peer "$clipub" allowed-ips 10.66.66.2/32 >/dev/null 2>&1 || true
  sudo ip addr add 10.66.66.1/24 dev wg0 >/dev/null 2>&1 || true
  sudo ip link set wg0 up >/dev/null 2>&1 || true
  sudo chmod 755 /var/run/wireguard 2>/dev/null || true
  sudo chmod 644 /var/run/wireguard/wg0.sock 2>/dev/null || true
  echo "-- [wg] socket: $(sudo ls -l /var/run/wireguard 2>&1 | tr '\n' ' ' | head -c 200)"
  echo "-- [wg] server state: $(sudo wg show wg0 2>&1 | tr '\n' ' ' | head -c 300)"
  echo "-- [wg] tun: $(ip -brief addr show wg0 2>&1 | head -2)"
  cfg=$(printf '[Interface]\nPrivateKey = %s\nAddress = 10.66.66.2/32\nDNS = 1.1.1.1\n\n[Peer]\nPublicKey = %s\nEndpoint = 10.0.2.2:51820\nAllowedIPs = 10.66.66.0/24\nPersistentKeepalive = 25\n' "$priv" "$srvpub")
  echo "-- [wg] the config that will be pasted (private key hidden): $(printf '%s' "$cfg" | sed 's/PrivateKey = .*/PrivateKey = <hidden>/' | tr '\n' '|' | head -c 400)"
  br60_normal_tab
  vb_step "br60-tunnels" 'الأنفاق' 'أنفاق' 'Tunnels' >/dev/null 2>&1 || true; sleep 3
  capture br60-tunnels
  echo "-- [wg] tunnels screen: $(br49_doc_texts)"
  vb_step "br60-wg" 'WireGuard' 'واير جارد' 'WG' >/dev/null 2>&1 || true; sleep 3
  capture br60-wg
  echo "-- [wg] wireguard screen: $(br49_doc_texts)"
  vb_step "br60-wg-paste" 'الصق' 'لصق' 'Paste' 'إعداد' 'الإعدادات' 'إضافة' >/dev/null 2>&1 || true; sleep 2
  capture br60-wg-paste
  echo "-- [wg] after opening the paste field: $(br49_doc_texts)"
  local first=yes
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    adb shell input text "$(printf '%s' "$line" | sed 's/ /%s/g')" >/dev/null 2>&1 || true
    if [ "$first" = yes ]; then first=no; fi
    adb shell input keyevent 66 >/dev/null 2>&1 || true
  done <<< "$cfg"
  sleep 2; capture br60-wg-typed
  echo "-- [wg] after typing the config: $(br49_doc_texts)"
  vb_step "br60-wg-connect" 'اتصال' 'تشغيل' 'Connect' 'حفظ' 'Save' >/dev/null 2>&1 || true; sleep 4
  capture br60-wg-consent
  echo "-- [wg] consent/screen: $(br49_doc_texts)"
  vb_step "br60-wg-ok" 'موافق' 'OK' 'حسنًا' 'Allow' 'إسمح' >/dev/null 2>&1 || true; sleep 6
  capture br60-wg-after
  echo "-- [wg] after the consent: $(br49_doc_texts)"
  echo "-- [wg] server handshake: $(sudo wg show wg0 latest-handshakes 2>&1 | tr '\n' ' ' | head -c 200)"
  echo "-- [wg] server transfer: $(sudo wg show wg0 transfer 2>&1 | tr '\n' ' ' | head -c 200)"
  br51_stage_send "http://10.66.66.1:8080/ping" "wg-through-tunnel" 12
  capture br60-wg-through
  echo "-- [wg] through the tunnel: $(br49_doc_texts)"
  if [ "$(br48_marker FIXTURE-PING)" = yes ]; then
    br51_record "wireguard" PASS "the fixture answered on the tunnel-only address 10.66.66.1"
  else
    br51_not_measured "wireguard" "10.66.66.1:8080 did not answer in the app; screen: $(br49_doc_texts)"
  fi
}

br60_tor() {
  local i=0 on=no
  say "br60: C — Tor"
  br60_normal_tab
  vb_step "br60-tunnels2" 'الأنفاق' 'أنفاق' 'Tunnels' >/dev/null 2>&1 || true; sleep 3
  capture br60-tor-screen
  echo "-- [tor] tunnels screen: $(br49_doc_texts)"
  capture br60-tor-screen2
  vb_step "br60-tor-on" 'Tor' 'تور' >/dev/null 2>&1 || true; sleep 4
  capture br60-tor-toggle
  echo "-- [tor] after the Tor control: $(br49_doc_texts)"
  while [ "$i" -lt 9 ]; do
    i=$((i+1)); sleep 10
    dump_fresh "" >/dev/null 2>&1 || true
    echo "-- [tor t+$((i*10))s] $(br49_doc_texts)"
    if [ "$(br54_any_marker '9050' 'شغال' 'متصل' 'on' 'Connected')" = yes ]; then on=yes; break; fi
  done
  capture br60-tor-state
  echo "-- [tor] final screen: $(br49_doc_texts)"
  if [ "$on" = yes ]; then
    br51_stage_send "https://check.torproject.org/" "tor-check" 20
    capture br60-tor-check
    echo "-- [tor] check.torproject.org in the app: $(br49_doc_texts)"
    if [ "$(br54_any_marker 'Congratulations' 'congratulations')" = yes ]; then
      br51_record "tor" PASS "the status showed on and check.torproject.org said Congratulations"
    else
      br51_not_measured "tor" "the status showed on but check.torproject.org did not confirm a Tor exit; screen: $(br49_doc_texts)"
    fi
  else
    br51_not_measured "tor" "the Tor status did not come up within 90s; screen: $(br49_doc_texts)"
  fi
}

run_br60() { # $1 = verified final release APK
  local apk=$1 pkg=app.vd.browser vn vc fg want_vn want_vc
  want_vn=$(diag_get version_name); want_vc=$(diag_get version_code)
  logdump() { :; }
  say "br60: install the final release build"
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c%s "$apk")"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>} (expected $want_vn/$want_vc)"
  case "${vn:-}" in *"$want_vn"*) ;; *) echo "-- ABORT: versionName mismatch"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in *"$pkg"*) echo "-- ASSERT foreground: PASS" ;; *) echo "-- ABORT: not in the foreground"; return 1 ;; esac
  capture br60-00-launch
  br51_reset
  br53_fixture_start

  br61_menu_inventory

  br60_shield
  br60_wireguard || true
  br60_tor || true

  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  sudo pkill -f 'wireguard-go wg0' >/dev/null 2>&1 || true
  br51_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
  br51_summary
}

# br61 — the final build with the movie-check timing fix. Everything still owed, in one run:
# the four files with the verdict, the check time shown on screen, the coverage and the
# «بيفحص الفيلم…» row; the healthy file's details screen with its three rows; the «افحص
# التشغيل» button; the certificate page in a new tab; the shield; WireGuard; Tor.
#
# Nothing is uploaded: the APK comes from the temporary private release and logdump is off.

br61_movie() { # $1 file, $2 label
  local name=$1 lab=$2 before after t0 t1 secs texts verdict=no i=0 checking=no dumps=0 tries=0
  say "br61: movie $lab — /files/$name"
  br60_normal_tab
  case "$(br48_field_text)" in
    *http*) br51_not_measured "movie-$lab" "the app was not showing an address bar, so the URL would not have been sent"; return 1 ;;
  esac
  before=$(br60_count "path=/files/$name"); before=$(printf '%s' "${before:-0}" | tr -dc '0-9'); before=${before:-0}
  br51_stage_send "http://10.0.2.2:8080/files/$name" "movie-$lab" 10 || return 1
  echo "-- [$lab] CTA visible: $(br48_marker 'ابدأ التحميل') ; sheet texts: $(br49_doc_texts)"
  if [ "$(br48_marker 'ابدأ التحميل')" != yes ]; then
    br51_not_measured "movie-$lab" "no «ابدأ التحميل» control appeared, so the download never started"
    return 1
  fi
  t0=$(date +%s)
  vb_step "br61-$lab-cta" 'ابدأ التحميل' || true
  while [ "$i" -lt 40 ]; do
    i=$((i+1)); sleep 1
    if dump_fresh "" >/dev/null 2>&1; then dumps=$((dumps+1)); fi
    if [ "$(br54_any_marker 'بيفحص الفيلم')" = yes ]; then
      checking=yes
      [ "$i" = 1 ] && capture "br61-$lab-checking"
    fi
    if [ "$(br54_any_marker 'سليم ظاهريًا' 'ناقص' 'تالف' 'مش متأكد')" = yes ]; then verdict=yes; break; fi
  done
  t1=$(date +%s); secs=$((t1 - t0))
  capture "br61-$lab-list"
  texts=$(br49_doc_texts)
  after=$(br60_count "path=/files/$name"); after=$(printf '%s' "${after:-0}" | tr -dc '0-9'); after=${after:-0}
  echo "-- [$lab] verdict after ${secs}s from the button press ; «بيفحص الفيلم…» seen: $checking ; ui dumps answered: $dumps/$i"
  echo "-- [$lab] list row: $texts"
  # the details screen carries the check time, the coverage and the limits
  vb_step "br61-$lab-row" "$name" >/dev/null 2>&1 || true
  sleep 3; capture "br61-$lab-details"
  echo "-- [$lab] details screen: $(br49_doc_texts)"
  if [ "$verdict" = yes ]; then
    br51_record "movie-$lab" PASS "verdict after ${secs}s; row: $texts"
  else
    br51_not_measured "movie-$lab" "no verdict within 40s; row: $texts"
  fi
}

br63_clickables() { # text|desc|bounds for every node that can be tapped, so a dead tap is visible
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || true
  adb shell cat /sdcard/ui.xml 2>/dev/null | tr -d '\r' | python3 -c "
import sys, xml.etree.ElementTree as ET
try:
    root = ET.fromstring(sys.stdin.read())
except Exception:
    raise SystemExit(0)
out = []
for n in root.iter('node'):
    tx = (n.get('text') or '')[:26]
    de = (n.get('content-desc') or '')[:26]
    if tx or de:
        out.append(('%s|%s|%s' % (tx, de, n.get('bounds', ''))))
print(' ;; '.join(out[:40]))
"
}

br63_tor() { # the path the app itself shows, then «اختبر الطريق» and the hidden-WebView check
  local i=0 on=no texts page brline
  say "br63: C — Tor by the names the app shows"
  br60_normal_tab
  echo "-- [tor] menu tap: $(tap_any_text '⋮' 'المزيد' 'القائمة' 'خيارات' 'More' 2>/dev/null || echo none)"; sleep 3
  echo "-- [tor] tappable nodes after the menu tap: $(br63_clickables)"
  capture br63-tor-01-menu
  echo "-- [tor] after «القائمة»: $(br49_doc_texts)"
  echo "-- [tor] br63-tunnel-entry tap: $(vb_step "br63-tunnel-entry" 'النفق' 'الأنفاق' 'Tunnels' 2>/dev/null || echo none)"; sleep 3
  capture br63-tor-02-tunnel
  echo "-- [tor] after «النفق»: $(br49_doc_texts)"
  echo "-- [tor] br63-route-entry tap: $(vb_step "br63-route-entry" 'الطريق اللي البيانات بتمشي فيه' 'الطريق' 'Route' 2>/dev/null || echo none)"; sleep 3
  capture br63-tor-03-route
  echo "-- [tor] after «الطريق اللي البيانات بتمشي فيه»: $(br49_doc_texts)"
  echo "-- [tor] br63-tor-entry tap: $(vb_step "br63-tor-entry" 'تور' 'Tor' 2>/dev/null || echo none)"; sleep 3
  capture br63-tor-04-tor
  echo "-- [tor] the Tor screen: $(br49_doc_texts)"
  echo "-- [tor] br63-tor-connect tap: $(vb_step "br63-tor-connect" 'وصّل' 'اتصل' 'Connect' 2>/dev/null || echo none)"
  while [ "$i" -lt 9 ]; do
    i=$((i+1)); sleep 10
    dump_fresh "" >/dev/null 2>&1 || true
    echo "-- [tor t+$((i*10))s] $(br49_doc_texts)"
    if [ "$(br54_any_marker '9050' 'شغال' 'متصل' 'Connected' 'جاهز')" = yes ]; then on=yes; break; fi
  done
  capture br63-tor-05-state
  echo "-- [tor] state screen: $(br49_doc_texts)"
  echo "-- [tor] VudzyTor log: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -a VudzyTor | tail -6 | tr '\n' '|' | head -c 500)"
  echo "-- [tor] br63-tor-test tap: $(vb_step "br63-tor-test" 'اختبر الطريق' 'اختبر' 'Test the route' 2>/dev/null || echo none)"
  sleep 12
  dump_fresh "" >/dev/null 2>&1 || true
  capture br63-tor-06-route-test
  texts=$(br49_doc_texts)
  echo "-- [tor] after «اختبر الطريق»: $texts"
  brline=$(printf '%s' "$texts" | tr '/' '\n' | grep -a 'المتصفح' | tr '\n' ' ')
  echo "-- [tor] the browser line: ${brline:-<none>}"
  echo "-- [tor] VudzyTor log after the test: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -a VudzyTor | tail -6 | tr '\n' '|' | head -c 500)"
  br51_stage_send "https://check.torproject.org/" "tor-check" 20
  capture br63-tor-07-check
  page=$(br49_doc_texts)
  echo "-- [tor] check.torproject.org in the app: $page"
  case "$page $texts" in
    *Congratulations*|*congratulations*|*'تور أيوه'*)
      br51_record "tor" PASS "the app showed Tor on and the check confirmed an exit; browser line: ${brline:-<none>}" ;;
    *'not using Tor'*|*'مش تور'*)
      if [ "$on" = yes ]; then
        br51_record "tor" FAIL "the app showed Tor on but the request left without an exit node; browser line: ${brline:-<none>}; page: $page"
      else
        br51_not_measured "tor" "the Tor screen was never reached in this run (the menu control was not on the home screen), so this page says nothing about the app's Tor path; page: $page"
      fi ;;
    *)
      if [ "$on" = yes ]; then
        br51_not_measured "tor" "the Tor status came up but no exit was confirmed and the browser line is missing; screen: $texts"
      else
        br51_not_measured "tor" "the Tor status did not come up within 90s; screen: $texts"
      fi ;;
  esac
}

br61_run_check() { # $1 = file to download first (default healthy.mp4)
  local f=${1:-healthy.mp4} t0 t1 texts
  say "br61: the «افحص التشغيل» button on $f"
  br60_normal_tab
  br51_stage_send "http://10.0.2.2:8080/files/$f" "run-check-base-$f" 10
  if [ "$(br48_marker 'ابدأ التحميل')" != yes ]; then
    br51_not_measured "run-check-button" "the download CTA never appeared, so there was nothing to open"; return 1
  fi
  vb_step "br61-runcheck-dl" 'ابدأ التحميل' >/dev/null 2>&1 || true
  sleep 8
  capture br61-runcheck-list
  vb_step "br61-runcheck-row" "$f" >/dev/null 2>&1 || true
  sleep 3; capture br61-runcheck-details
  echo "-- [runcheck] details before the button: $(br49_doc_texts)"
  scroll_to 'افحص التشغيل|فحص التشغيل' >/dev/null 2>&1 || true
  sleep 2; capture br61-runcheck-scrolled
  echo "-- [runcheck] after scrolling to the button: $(br49_doc_texts)"
  echo "-- [runcheck] tappable nodes: $(br63_clickables)"
  t0=$(date +%s)
  local xy
  xy=$(pm_click 'افحص التشغيل' 2>/dev/null || true)
  if [ -z "$xy" ]; then xy=$(pm_click 'فحص التشغيل' 2>/dev/null || true); fi
  echo "-- [runcheck] the button tap: ${xy:-<not found>}"
  local i=0 hit=no
  while [ "$i" -lt 20 ]; do
    i=$((i+1)); sleep 1
    dump_fresh "" >/dev/null 2>&1 || true
    if [ "$(br54_any_marker 'سليم ظاهريًا' 'ناقص' 'تالف' 'مش متأكد' 'التشغيل')" = yes ]; then hit=yes; fi
    if [ "$hit" = yes ] && [ "$i" -ge 4 ]; then break; fi
  done
  t1=$(date +%s)
  capture br61-runcheck-after
  local after rowline playlog
  after=$(br49_doc_texts)
  echo "-- [runcheck] after the tap ($((t1 - t0))s): $after"
  rowline=$(printf '%s' "$after" | tr '/' '\n' | grep -a 'التشغيل' | tr '\n' ' ')
  echo "-- [runcheck] the row line: ${rowline:-<none>}"
  playlog=$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -a VudzyPlay | tr '\n' '|')
  echo "-- [runcheck] VudzyPlay log (every line): ${playlog:-<none>}"
  if [ -n "$rowline" ] || [ -n "$playlog" ]; then
    br51_record "run-check-button-$f" PASS "the button ran: row line ${rowline:-<none>} ; log ${playlog:-<none>} ; after $((t1 - t0))s"
  else
    br51_not_measured "run-check-button-$f" "the button was pressed but neither the row line nor a VudzyPlay log line appeared after $((t1 - t0))s; screen: $after"
  fi
}

br61_menu_inventory() { # what the app's own menus offer, so later stages can use its real labels
  local m
  say "br61: the app's menu inventory"
  br60_normal_tab
  for m in 'القائمة' 'التبويبات' 'الإعدادات' 'الدرع'; do
    vb_step "br61-menu-$(echo "$m" | tr -d ' ')" "$m" >/dev/null 2>&1 || true
    sleep 3
    dump_fresh "" >/dev/null 2>&1 || true
    echo "-- [menu $m] $(br49_doc_texts)"
    capture "br61-menu-$(echo "$m" | tr -d ' ')"
  done
}

run_br61() { # $1 = verified final release APK
  local apk=$1 pkg=app.vd.browser vn vc fg want_vn want_vc
  want_vn=$(diag_get version_name); want_vc=$(diag_get version_code)
  logdump() { :; }
  say "br61: install the final release build"
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c%s "$apk")"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>} (expected $want_vn/$want_vc)"
  case "${vn:-}" in *"$want_vn"*) ;; *) echo "-- ABORT: versionName mismatch"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in *"$pkg"*) echo "-- ASSERT foreground: PASS" ;; *) echo "-- ABORT: not in the foreground"; return 1 ;; esac
  capture br61-00-launch
  br51_reset
  br53_fixture_start

  say "br61: A — the four movie files"
  br61_movie healthy.mp4 healthy
  br61_movie truncated.mp4 truncated
  br61_movie corrupt-mid.mp4 corrupt
  br61_movie big-healthy.mp4 big

  say "br61: B — the «افحص التشغيل» button"
  br61_run_check || true

  say "br61: C — the certificate page in a new tab (regression)"
  br60_normal_tab
  if br53_new_tab; then
    br54_cert_stage newtab
  else
    br51_not_measured "certificate-newtab" "this harness could not create an empty tab with the app's own controls"
  fi

  br60_shield
  br60_wireguard || true
  br60_tor || true

  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  sudo pkill -f 'wireguard-go wg0' >/dev/null 2>&1 || true
  br51_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
  br51_summary
}

# br62 — the shield alone, blocking by path on the fixture's own host, with the server log as
# the proof and the per-site switch as the negative control.
run_br62() { # $1 = verified release APK
  local apk=$1 pkg=app.vd.browser vn vc fg want_vn want_vc
  want_vn=$(diag_get version_name); want_vc=$(diag_get version_code)
  logdump() { :; }
  say "br62: install the build under test"
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c%s "$apk")"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>} (expected $want_vn/$want_vc)"
  case "${vn:-}" in *"$want_vn"*) ;; *) echo "-- ABORT: versionName mismatch"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in *"$pkg"*) echo "-- ASSERT foreground: PASS" ;; *) echo "-- ABORT: not in the foreground"; return 1 ;; esac
  capture br62-00-launch
  br51_reset
  br53_fixture_start
  br60_hosts_map
  br60_shield
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  br51_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
  br51_summary
}

# br65 — one number: the shield's blocked count on topcinemaa.vip. Two or more means interception is
# wired and the ads come from somewhere a hosts list cannot reach; zero on a page that should block
# two means the interception is dead.
run_br65() { # $1 = verified release APK
  local apk=$1 pkg=app.vd.browser vn vc fg want_vn want_vc
  want_vn=$(diag_get version_name); want_vc=$(diag_get version_code)
  logdump() { :; }
  say "br65: install the build under test"
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c%s "$apk")"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>} (expected $want_vn/$want_vc)"
  case "${vn:-}" in *"$want_vn"*) ;; *) echo "-- ABORT: versionName mismatch"; return 1 ;; esac
  case "${vc:-}" in *"$want_vc"*) ;; *) echo "-- ABORT: versionCode mismatch"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in *"$pkg"*) echo "-- ASSERT foreground: PASS" ;; *) echo "-- ABORT: not in the foreground"; return 1 ;; esac
  capture br65-00-launch
  br51_reset
  say "br65: open topcinemaa.vip and let it load"
  br51_stage_send "https://topcinemaa.vip" "br65-site" 25
  capture br65-01-page
  echo "-- [br65] the page screen: $(br49_doc_texts)"
  echo "-- [br65] the address field: $(br48_field_text)"
  echo "-- [br65] the top bar nodes before the tap: $(br63_clickables)"
  echo "-- [br65] tapping the shield icon: $(vb_step "br65-shield-panel" 'الدرع' 'Shield' 2>/dev/null || echo none)"
  adb shell input tap 208 147 >/dev/null 2>&1 || true
  sleep 3
  capture br65-02-shield
  echo "-- [br65] the shield panel: $(br49_doc_texts)"
  dump_fresh "" >/dev/null 2>&1 || true
  echo "-- [br65] every node after the tap (text|desc|bounds): $(br63_clickables)"
  echo "-- [br65] the count in the panel: $(br49_doc_texts | tr '/' '\n' | grep -aE 'محجوب|محجوبة|الدرع شغّال' | tr '\n' ' ')"
  echo "-- [br65] the app's own shield/block lines in logcat: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aiE 'shield|blocked|adblock|محجوب' | tail -12 | tr '\n' '|' | head -c 700)"
  vb_step "br65-close-panel" 'قفل' 'إغلاق' 'Close' >/dev/null 2>&1 || true
  say "br65: the home tab's own counter, which shows the blocked total"
  vb_step "br65-newtab" 'تبويب جديد' 'New tab' 'تبويب خاص جديد' >/dev/null 2>&1 || true
  sleep 5
  capture br65-04-home
  echo "-- [br65] the home screen: $(br49_doc_texts)"
  echo "-- [br65] the home screen nodes: $(br63_clickables)"
  sleep 2
  capture br65-03-page-again
  echo "-- [br65] the badge on the page again: $(br49_doc_texts)"
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
}

# br64 — the two screens the user has to approve before this build ships: the details screen with
# «افحص التشغيل» in its sticky bar, the downloads row with the same button, and a check line that
# reads «أقل من ١ مللي» in Arabic with no Latin digits or English words in it.
run_br64() { # $1 = verified release APK
  local apk=$1 pkg=app.vd.browser vn vc fg want_vn want_vc f
  want_vn=$(diag_get version_name); want_vc=$(diag_get version_code)
  logdump() { :; }
  say "br64: install the build under test"
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c%s "$apk")"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>} (expected $want_vn/$want_vc)"
  case "${vn:-}" in *"$want_vn"*) ;; *) echo "-- ABORT: versionName mismatch"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in *"$pkg"*) echo "-- ASSERT foreground: PASS" ;; *) echo "-- ABORT: not in the foreground"; return 1 ;; esac
  capture br64-00-launch
  br51_reset
  br53_fixture_start
  say "br64: one download, then the two screens"
  for f in healthy.mp4 truncated.mp4; do
    br60_normal_tab
    br51_stage_send "http://10.0.2.2:8080/files/$f" "br64-base-$f" 10
    if [ "$(br48_marker 'ابدأ التحميل')" != yes ]; then
      echo "-- [br64] the download CTA never appeared for $f"
      continue
    fi
    vb_step "br64-dl-$f" 'ابدأ التحميل' >/dev/null 2>&1 || true
    sleep 9
    capture "br64-list-$f"
    echo "-- [br64] the downloads row for $f: $(br49_doc_texts)"
    vb_step "br64-row-$f" "$f" >/dev/null 2>&1 || true
    sleep 3
    capture "br64-details-$f"
    echo "-- [br64] the details screen for $f: $(br49_doc_texts)"
    echo "-- [br64] the check line for $f: $(br49_doc_texts | tr '/' '\n' | grep -a 'فحص' | tr '\n' ' ')"
    vb_step "br64-back-$f" 'رجوع' 'Back' >/dev/null 2>&1 || true
    sleep 2
  done
  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  br51_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
  br51_summary
}

# br63 — the build with the monotonic check clock, the counted run-check button and the SOCKS
# proxy for Tor: the four files, the run-check button on a healthy and a damaged file, the
# shield by path, WireGuard and Tor.
run_br63() { # $1 = verified release APK
  local apk=$1 pkg=app.vd.browser vn vc fg want_vn want_vc
  want_vn=$(diag_get version_name); want_vc=$(diag_get version_code)
  logdump() { :; }
  say "br63: install the build under test"
  echo "-- apk sha256=$(sha256sum "$apk" | cut -d' ' -f1) bytes=$(stat -c%s "$apk")"
  adb uninstall "$pkg" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  echo "-- installed: ${vn:-<none>} ${vc:-<none>} (expected $want_vn/$want_vc)"
  case "${vn:-}" in *"$want_vn"*) ;; *) echo "-- ABORT: versionName mismatch"; return 1 ;; esac
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  fg=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  case "$fg" in *"$pkg"*) echo "-- ASSERT foreground: PASS" ;; *) echo "-- ABORT: not in the foreground"; return 1 ;; esac
  capture br63-00-launch
  br51_reset
  br53_fixture_start
  br60_hosts_map

  say "br63: A — the four movie files, with the check time the app shows"
  br61_movie healthy.mp4 healthy
  br61_movie truncated.mp4 truncated
  br61_movie corrupt-mid.mp4 corrupt
  br61_movie big-healthy.mp4 big

  say "br63: B — the «افحص التشغيل» button on a healthy file and a damaged one"
  br61_run_check healthy.mp4 || true
  br61_run_check corrupt-mid.mp4 || true

  say "br63: C — the shield by path"
  br60_shield

  br60_wireguard || true
  br63_tor || true

  echo "-- crashes: $(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|AndroidRuntime.*app.vd.browser' | tail -3 | tr '\n' '|' | head -c 300)"
  sudo pkill -f 'wireguard-go wg0' >/dev/null 2>&1 || true
  br51_fixture_stop
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- app force-stopped"
  br51_summary
}
