#!/bin/bash
# Side-by-side preparation and captures: our player against MX Player, same emulator, same screen,
# same content, same language.
#
# Two entries, because the two halves must never share a job:
#   run_ours_round  captures ours_* screens. Needs the private build, so it runs in the normal
#                   review job, which holds the repository token.
#   run_mx_only     installs MX Player from a third-party mirror and captures mx_* screens. A
#                   mirror APK must never sit on a runner that can reach the private repository,
#                   so this one runs only in the token-free workflow (.github/workflows/mx-only.yml).
#
# Names: ours_<screen>.png and mx_<screen>.png, the same <screen> for the same screen.
# Every picture is also printed into the log as base64, because the artifact expires.

MX_PKG=com.mxtech.videoplayer.ad
MX_APK_URL="https://d.apkpure.net/b/APK/com.mxtech.videoplayer.ad?version=latest"
MX_DIR=/tmp/mx
MX_W=0
MX_H=0

# ---- helpers this file needs; the review job provides them, the MX-only job does not ----
if ! declare -F capture >/dev/null 2>&1; then
  OUT=${OUT:-/tmp/ci}
  mkdir -p "$OUT/shots" "$OUT/ui"
  FAILED_STEPS=${FAILED_STEPS:-0}
  say() { echo; echo "===== $* ====="; }
  shot() { adb exec-out screencap -p > "$OUT/shots/$1.png" 2>/dev/null || true; }
  dump_fresh() {
    local i=0
    while [ "$i" -lt 3 ]; do
      adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1
      rm -f /tmp/ui.xml
      adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || true
      adb pull /sdcard/ui.xml /tmp/ui.xml >/dev/null 2>&1 || true
      if [ -s /tmp/ui.xml ] && grep -q hierarchy /tmp/ui.xml; then
        [ -n "${1:-}" ] && cp /tmp/ui.xml "$OUT/ui/$1.xml"
        return 0
      fi
      i=$((i + 1)); sleep 2
    done
    echo "-- DUMP FAILED (${1:-}) after $i attempt(s)"
    return 1
  }
  capture() { shot "$1"; dump_fresh "$1" || true; echo "-- captured $1"; }
fi

mx_nodes() { # $1 = xml path -> "x1 y1 x2 y2 clickable label"
  grep -o '<node[^>]*>' "$1" 2>/dev/null | awk '
 {
  tag = $0
  t = ""
  d = ""
  c = "false"
  if (match(tag, /text="[^"]*"/)) t = substr(tag, RSTART + 6, RLENGTH - 7)
  if (match(tag, /content-desc="[^"]*"/)) d = substr(tag, RSTART + 14, RLENGTH - 15)
  if (match(tag, /clickable="[^"]*"/)) c = substr(tag, RSTART + 11, RLENGTH - 12)
  if (!match(tag, /bounds="\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]"/)) next
  b = substr(tag, RSTART + 9, RLENGTH - 10)
  gsub(/[][,]/, " ", b)
  split(b, a, " ")
  lab = t
  if (lab == "") lab = d
  printf "%d %d %d %d %s %s\n", a[1], a[2], a[3], a[4], c, lab
 }'
}

mx_b64() { # $1 = shot label. The log has to stay small enough for a browser to render it as text:
  # past MX_B64_MAX pictures the run says so and leaves the rest to the artifact.
  local f="$OUT/shots/$1.png"
  MX_B64_N=${MX_B64_N:-0}
  if [ ! -s "$f" ]; then echo "-- no picture at $f"; return 1; fi
  if [ "$MX_B64_N" -ge "${MX_B64_MAX:-3}" ]; then
    echo "-- picture $1 is in the artifact, not in this log (the log is capped at ${MX_B64_MAX:-3} pictures so it can be read)"
    return 0
  fi
  MX_B64_N=$((MX_B64_N + 1))
  echo "-- B64 $1 $(stat -c%s "$f") bytes"
  base64 -w 200 "$f" | sed 's/^/B64 /'
}

mx_texts() { # $1 = dump label
  grep -o 'text="[^"]*"' "$OUT/ui/$1.xml" 2>/dev/null | sed 's/^text="//; s/"$//' | grep -v '^$' | sort -u | tr '\n' '|' | head -c 700
}

mx_shot() { # $1 = picture name: picture + dump + the texts + the picture in the log
  capture "$1"
  echo "-- MX[$1] texts: $(mx_texts "$1")"
  mx_b64 "$1"
}

mx_fg() { adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}'; }

mx_tap() { # $1 = dump label, $2 = regex of the label to tap
  local pick x y lab
  pick=$(mx_nodes "$OUT/ui/$1.xml" | awk -v pat="$2" '
 {
  lab = $6
  for (i = 7; i <= NF; i++) lab = lab " " $i
  if (lab == "") next
  if (lab ~ pat) {
   printf "%d %d %s\n", int(($1 + $3) / 2), int(($2 + $4) / 2), lab
   exit
  }
 }')
  [ -z "$pick" ] && return 1
  x=$(printf '%s' "$pick" | cut -d' ' -f1)
  y=$(printf '%s' "$pick" | cut -d' ' -f2)
  lab=$(printf '%s' "$pick" | cut -d' ' -f3-)
  echo "-- MX tap «$lab» at $x,$y (on-screen tap, never BACK)"
  adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
  sleep 3
  return 0
}

mx_tap_gear() { # $1 = dump label: the header gear carries no text and no contentDescription,
  # so take the right-most small clickable node in the header band instead of searching by name.
  local pick x y lab
  pick=$(mx_nodes "$OUT/ui/$1.xml" | awk -v w="$MX_W" -v h="$MX_H" '
 $5 == "true" && $2 < h * 0.18 && ($3 - $1) >= w * 0.04 && ($3 - $1) <= w * 0.14 && ($4 - $2) <= h * 0.06 {
  lab = $6
  for (i = 7; i <= NF; i++) lab = lab " " $i
  printf "%d %d %s\n", int(($1 + $3) / 2), int(($2 + $4) / 2), lab
 }' | sort -n -k1 | tail -1)
  [ -z "$pick" ] && return 1
  x=$(printf '%s' "$pick" | cut -d' ' -f1)
  y=$(printf '%s' "$pick" | cut -d' ' -f2)
  lab=$(printf '%s' "$pick" | cut -d' ' -f3-)
  echo "-- MX tap the header's right-most icon «${lab:-no label}» at $x,$y (the gear has no text)"
  adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
  sleep 3
  return 0
}

mx_gates() { # $1 = label prefix, $2 = how many: the first-run sheets in front of the app
  local i=0 tag
  while [ "$i" -lt "$2" ]; do
    tag="$1_gate$i"
    capture "$tag"
    if mx_tap "$tag" 'موافق|تمام|متابعة|حسنا|بعدين|تخطى|اسمح|السماح|السماح بالوصول|Allow|Continue|Next|Got it|Skip|OK|أوافق|قبول|ليس الآن|مش دلوقتي|لاحقاً|تحديث لاحقاً'; then
      i=$((i + 1))
    else
      break
    fi
  done
  echo "-- MX gates tapped: $i"
}

mx_locale() { # Arabic, the language the owner sees
  say "mx: system locale to Arabic"
  adb root >/dev/null 2>&1 || true
  sleep 3
  adb wait-for-device
  echo "-- locale before: $(adb shell getprop persist.sys.locale | tr -d '\r')"
  adb shell 'setprop persist.sys.locale ar-EG' >/dev/null 2>&1 || true
  adb shell 'setprop persist.sys.language ar' >/dev/null 2>&1 || true
  adb shell 'setprop persist.sys.country EG' >/dev/null 2>&1 || true
  adb reboot >/dev/null 2>&1 || true
  sleep 10
  adb wait-for-device
  local i=0
  while [ "$i" -lt 40 ]; do
    if [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ]; then break; fi
    sleep 3
    i=$((i + 1))
  done
  sleep 8
  local k=0
  while [ "$k" -lt 20 ]; do
    if adb shell service check input 2>/dev/null | grep -q 'found'; then break; fi
    sleep 3
    k=$((k + 1))
  done
  echo "-- input service after the reboot: $(adb shell service check input 2>/dev/null | tr -d '\r')"
  adb shell input keyevent 82 >/dev/null 2>&1 || true
  echo "-- locale after: $(adb shell getprop persist.sys.locale | tr -d '\r')"
  echo "-- screen after the reboot: $(adb shell wm size | tr -d '\r') / $(adb shell wm density | tr -d '\r')"
}

mx_resolution_gate() { # 1080x1920 at 420, or nothing here can be compared
  local size w h den i=0
  while [ "$i" -lt 4 ]; do
    size=$(adb shell wm size | tr -d '\r' | grep -oE '[0-9]+x[0-9]+' | tail -1)
    den=$(adb shell wm density | tr -d '\r' | grep -oE '[0-9]+' | tail -1)
    if [ "$size" = "1080x1920" ] && [ "$den" = "420" ]; then break; fi
    echo "-- the screen reads ${size:-?} at ${den:-?}dpi: setting 1080x1920 at 420 (attempt $((i + 1)))"
    adb shell wm size 1080x1920 >/dev/null 2>&1 || true
    adb shell wm density 420 >/dev/null 2>&1 || true
    sleep 5
    i=$((i + 1))
  done
  size=$(adb shell wm size | tr -d '\r' | grep -oE '[0-9]+x[0-9]+' | tail -1)
  w=${size%x*}; h=${size#*x}
  den=$(adb shell wm density | tr -d '\r' | grep -oE '[0-9]+' | tail -1)
  MX_W=$w; MX_H=$h
  echo "-- resolution gate: ${w}x${h} at ${den}dpi"
  if [ "$w" != "1080" ] || [ "$h" != "1920" ] || [ "$den" != "420" ]; then
    echo "-- RESOLUTION GATE FAILED: ${w}x${h} at ${den}dpi, not 1080x1920 at 420 — no picture from here can be compared"
    FAILED_STEPS=$((FAILED_STEPS + 1))
    return 1
  fi
  return 0
}

mx_media() { # the same folders and file names for both apps
  say "mx: the same media for both apps"
  mkdir -p "$MX_DIR"
  local urls name pick f size src ok=0
  urls="https://download.samplelib.com/mp4/sample-5s.mp4 https://download.samplelib.com/mp4/sample-10s.mp4 https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/360/Big_Buck_Bunny_360_10s_1MB.mp4"
  for pick in 1 2 3 1; do
    case "$pick" in
    1) name=beach ;;
    2) name=desert ;;
    3) name=birthday ;;
    esac
    [ "$pick" = "1" ] && [ -s "$MX_DIR/beach.mp4" ] && name=old_camera
    f="$MX_DIR/$name.mp4"
    if [ ! -s "$f" ]; then
      curl -sL --max-time 180 -A 'Mozilla/5.0' -o "$f" "$(printf '%s' "$urls" | cut -d' ' -f"$pick")" || true
    fi
    size=$(stat -c%s "$f" 2>/dev/null || echo 0)
    if [ "$size" -lt 100000 ]; then
      src=$(ls -S "$MX_DIR"/*.mp4 2>/dev/null | head -1)
      if [ -n "$src" ] && [ -s "$src" ]; then
        cp "$src" "$f"
        size=$(stat -c%s "$f" 2>/dev/null || echo 0)
        echo "-- $name.mp4 copied from $(basename "$src") because its own download failed"
      fi
    fi
    echo "-- clip $name.mp4 $size bytes sha256=$(sha256sum "$f" 2>/dev/null | cut -c1-24)"
    if [ "$size" -ge 100000 ]; then ok=$((ok + 1)); fi
  done
  if [ "$ok" -lt 4 ]; then
    echo "-- the fixture clips could not be prepared ($ok of 4): both libraries would be empty (NOT MEASURED)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
    return 1
  fi
  adb shell mkdir -p /sdcard/Movies/Trips /sdcard/Movies/Family >/dev/null 2>&1 || true
  adb push "$MX_DIR/beach.mp4" /sdcard/Movies/Trips/beach.mp4 >/dev/null 2>&1 || true
  adb push "$MX_DIR/desert.mp4" /sdcard/Movies/Trips/desert.mp4 >/dev/null 2>&1 || true
  adb push "$MX_DIR/birthday.mp4" /sdcard/Movies/Family/birthday.mp4 >/dev/null 2>&1 || true
  adb push "$MX_DIR/old_camera.mp4" /sdcard/Movies/Family/old_camera.mp4 >/dev/null 2>&1 || true
  echo "-- on the device:"; adb shell 'ls -l /sdcard/Movies/Trips /sdcard/Movies/Family' 2>/dev/null | tr -d '\r' | head -12
  local p
  for p in /sdcard/Movies/Trips/beach.mp4 /sdcard/Movies/Trips/desert.mp4 /sdcard/Movies/Family/birthday.mp4 /sdcard/Movies/Family/old_camera.mp4; do
    adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file://$p" >/dev/null 2>&1 || true
  done
  adb shell content call --uri content://media/external --method scan_volume --arg external_primary >/dev/null 2>&1 || true
  sleep 5
  local rows
  rows=$(adb shell content query --uri content://media/external/video/media --projection _display_name 2>/dev/null | tr -d '\r' | head -10)
  echo "-- MediaStore video rows:"; echo "$rows"
  case "$rows" in
  *beach*) echo "-- the clips are in MediaStore, so both apps can list them" ;;
  *) echo "-- the clips did not reach MediaStore: both libraries would look empty (NOT MEASURED)"
     FAILED_STEPS=$((FAILED_STEPS + 1))
     return 1 ;;
  esac
}

mx_grant() { # $1 = package
  local p
  for p in android.permission.READ_MEDIA_VIDEO android.permission.READ_MEDIA_AUDIO android.permission.READ_MEDIA_IMAGES \
           android.permission.READ_EXTERNAL_STORAGE android.permission.POST_NOTIFICATIONS; do
    adb shell pm grant "$1" "$p" >/dev/null 2>&1 || true
  done
  echo "-- [$1] permissions: $(adb shell dumpsys package "$1" 2>/dev/null | tr -d '\r' | grep -E 'READ_MEDIA_VIDEO|READ_EXTERNAL_STORAGE' | grep -m2 granted | tr -s ' ' | tr '\n' ' ')"
}

mx_open_app() { # $1 = package, $2 = label: launch it for real and say what the launcher did
  local comp out
  adb shell am force-stop "$1" >/dev/null 2>&1 || true
  comp=$(adb shell cmd package resolve-activity --brief "$1" 2>/dev/null | tr -d '\r' | tail -1)
  echo "-- [$2] launcher activity: ${comp:-<none resolved>}"
  if [ -n "$comp" ] && [ "${comp#*\/}" != "$comp" ]; then
    out=$(adb shell am start -W -n "$comp" 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 300)
    echo "-- [$2] am start -n $comp: $out"
  fi
  out=$(adb shell monkey -p "$1" -c android.intent.category.LAUNCHER 1 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 300)
  echo "-- [$2] monkey: $out"
  sleep 10
  echo "-- [$2] foreground: $(mx_fg)"
  echo "-- [$2] crash buffer: $(adb logcat -d -b crash 2>/dev/null | tr -d '\r' | grep -aiE "$1|FATAL" | tail -4 | tr '\n' '|' | head -c 400)"
  echo "-- [$2] process: $(adb shell ps -A 2>/dev/null | tr -d '\r' | grep -m2 "$1" | tr '\n' '|')"
  echo "-- [$2] main buffer: $(adb logcat -d 2>/dev/null | tr -d '\r' | grep -aiE "$1|AndroidRuntime|libc.*Fatal" | tail -6 | tr '\n' '|' | head -c 600)"
  echo "-- [$2] play services on this image: $(adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -c 'com.google.android.gms')"
  echo "-- [$2] declared play/gms use: $(adb shell dumpsys package "$1" 2>/dev/null | tr -d '\r' | grep -aiE 'gms|play' | head -3 | tr '\n' '|' | head -c 300)"
}

mx_walk() { # $1 = prefix (ours|mx), $2 = package: the screens that exist in both apps
  local pre=$1 pkg=$2 tag
  mx_open_app "$pkg" "$pre"
  mx_gates "$pre" 4
  mx_shot "${pre}_library"
  tag="${pre}_library"
  if mx_tap "$tag" 'المجلدات|^Folders$'; then mx_shot "${pre}_folders"; tag="${pre}_folders"; else echo "-- no folders tab on screen"; fi
  # back to the video list through the on-screen tab, never BACK
  capture "${pre}_library2"
  # the player screen: open the first row, then the controls, then their disappearance
  adb shell input tap $(( MX_W / 2 )) $(( MX_H * 3 / 10 )) >/dev/null 2>&1 || true
  sleep 6
  mx_shot "${pre}_player_controls"
  echo "-- [$pre] foreground after opening the first row: $(mx_fg)"
  sleep 7
  mx_shot "${pre}_player_nocontrols"
  adb shell input tap $(( MX_W / 2 )) $(( MX_H / 2 )) >/dev/null 2>&1 || true
  sleep 3
  mx_shot "${pre}_player_controls2"
  if mx_tap "${pre}_player_controls2" '⋮|المزيد|خيارات|^More$|Options'; then mx_shot "${pre}_player_menu"; else echo "-- no overflow menu on the player screen"; fi
  # settings: the entry point, then each row that is safe to open
  mx_open_app "$pkg" "$pre"
  sleep 3
  capture "${pre}_home2"
  if mx_tap "${pre}_home2" 'إعدادات|^Settings$|⚙' || mx_tap_gear "${pre}_home2"; then
    mx_shot "${pre}_settings"
    local i=1 lab
    while [ "$i" -le 7 ]; do
      lab=$(mx_nodes "$OUT/ui/${pre}_settings.xml" | awk -v n="$i" '
 $5 == "true" && ($4 - $2) >= 60 && ($3 - $1) >= 300 {
  lab = $6
  for (j = 7; j <= NF; j++) lab = lab " " $j
  if (lab == "") next
  if (lab ~ /مسح|حذف|إلغاء|شراء|اشتراك|تسجيل الخروج|reset|clear|delete|uninstall|sign out/) next
  c++
  if (c == n) { print lab }
 }')
      [ -z "$lab" ] && break
      if mx_tap "${pre}_settings" "^$(printf '%s' "$lab" | sed 's/[][\.*^$/]/\\&/g')\$"; then
        mx_shot "${pre}_settings_$(printf '%02d' "$i")"
        echo "-- [$pre] settings row $i: «$lab»"
        if ! mx_tap "${pre}_settings_$(printf '%02d' "$i")" 'رجوع|^Back$|‹'; then
          mx_open_app "$pkg" "$pre"
          mx_tap "${pre}_home2" 'إعدادات|^Settings$|⚙' || mx_tap_gear "${pre}_home2"
        fi
      else
        break
      fi
      i=$((i + 1))
    done
  else
    echo "-- no settings entry point on the home screen; the texts above are what it shows"
  fi
  # the audio screen last: the pictures above are the ones that matter most for the comparison
  if mx_tap "${pre}_home2" 'الموسيقى|^Music$'; then mx_shot "${pre}_music"; else echo "-- no music tab on screen"; fi
}

run_ours_round() { # $1 = our package (already installed), $2 = label. No third-party apk here.
  local pkg=$1 label=$2
  say "ours round[$label]: our player $pkg, Arabic, with the same media MX Player will see"
  mx_locale
  if ! mx_resolution_gate; then return 0; fi
  if ! mx_media; then return 0; fi
  mx_grant "$pkg"
  mx_walk ours "$pkg"
  say "ours round: done"
  return 0
}

run_mx_only() { # $1 = label. No private build, no token: this job must never be able to reach the repo.
  local label=${1:-mx}
  say "mx only[$label]: MX Player, Arabic, on the same screen and the same media"
  mx_locale
  if ! mx_resolution_gate; then return 0; fi
  if ! mx_media; then return 0; fi
  say "mx: MX Player (free edition)"
  local apk="$MX_DIR/mx.apk"
  if [ ! -s "$apk" ]; then
    echo "-- fetching $MX_APK_URL"
    curl -sL --max-time 300 -A 'Mozilla/5.0 (X11; Linux x86_64) Chrome/124.0' -o "$apk" "$MX_APK_URL" || true
  fi
  local size
  size=$(stat -c%s "$apk" 2>/dev/null || echo 0)
  echo "-- mx apk: $size bytes sha256=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)"
  if [ "$size" -lt 1000000 ]; then
    echo "-- the download is not an apk ($size bytes): MX Player could not be fetched"
    FAILED_STEPS=$((FAILED_STEPS + 1))
    return 0
  fi
  if ! unzip -l "$apk" 2>/dev/null | grep -q 'AndroidManifest.xml'; then
    echo "-- the file is not an apk/zip: NOT MEASURED"
    FAILED_STEPS=$((FAILED_STEPS + 1))
    return 0
  fi
  echo "-- abis inside the apk: $(unzip -l "$apk" 2>/dev/null | awk '{print $4}' | grep -oE '^lib/[^/]+' | sort -u | tr '\n' ' ')"
  adb uninstall "$MX_PKG" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r "$apk" 2>&1 | tr -d '\r' | tail -3 | tr '\n' ' ')"
  local d
  d=$(adb shell dumpsys package "$MX_PKG" 2>/dev/null | tr -d '\r' | grep -E 'versionName|versionCode' | head -2 | tr -s ' ' | tr '\n' ' ')
  echo "-- MX BUILD UNDER TEST: $d"
  if [ -z "$d" ]; then
    echo "-- MX Player did not install on this x86_64 emulator: that IS the answer to the question, not a harness failure"
    echo "-- the exact adb refusal is the install line above"
    FAILED_STEPS=$((FAILED_STEPS + 1))
    return 0
  fi
  mx_grant "$MX_PKG"
  mx_walk mx "$MX_PKG"
  say "mx only: done"
  return 0
}
