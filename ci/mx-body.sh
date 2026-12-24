#!/bin/bash
# MX Player side-by-side round.
#
# The owner wants our player compared with MX Player pixel by pixel, on the same emulator, same
# screen, same content, same language. This stage does the setup that makes such a comparison
# honest, then takes the pictures:
#
#   1. Arabic system locale (both apps must be in the same language; ours is Arabic).
#   2. The same media for both: same folders, same file names, pushed and verified in MediaStore.
#   3. Our build (already installed by the caller) with its media permission granted, so its
#      library is full instead of the empty "امنح الصلاحية" screen.
#   4. MX Player, free edition, from the APK the official site no longer serves.
#
# Every picture is printed into the log as base64 as well as written to $OUT/shots, because the
# artifact expires and the pictures are the deliverable.
#
# Names: ours_<screen>.png and mx_<screen>.png, the same <screen> for the same screen.
# Helpers expected from ci/emulator-probe.sh: say, capture, dump_fresh, FAILED_STEPS, OUT.

MX_PKG=com.mxtech.videoplayer.ad
MX_APK_URL="https://d.apkpure.net/b/APK/com.mxtech.videoplayer.ad?version=latest"
MX_DIR=/tmp/mx
MX_W=0
MX_H=0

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

mx_b64() { # $1 = shot label
  local f="$OUT/shots/$1.png"
  if [ ! -s "$f" ]; then echo "-- no picture at $f"; return 1; fi
  echo "-- B64 $1 $(stat -c%s "$f") bytes"
  base64 -w 200 "$f" | sed 's/^/B64 /'
}

mx_texts() { # $1 = dump label
  grep -o 'text="[^"]*"' "$OUT/ui/$1.xml" 2>/dev/null | sed 's/^text="//; s/"$//' | grep -v '^$' | sort -u | tr '\n' '|' | head -c 700
}

mx_shot() { # $1 = picture name: shot + dump + text list + the picture itself in the log
  capture "$1"
  echo "-- MX[$1] texts: $(mx_texts "$1")"
  mx_b64 "$1"
}

mx_tap() { # $1 = dump label, $2 = regex of the label to tap: taps the centre of the first match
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

mx_gates() { # $1 = dump label prefix, $2 = how many: clear the first-run sheets in front of the app
  local i=0 tag
  while [ "$i" -lt "$2" ]; do
    tag="$1_gate$i"
    capture "$tag"
    if mx_tap "$tag" 'موافق|تمام|متابعة|حسنا|بعدين|تخطى|اسمح|السماح|Allow|Continue|Next|Got it|Skip|OK|أوافق|قبول|ليس الآن|مش دلوقتي|لاحقاً'; then
      i=$((i + 1))
    else
      break
    fi
  done
  echo "-- MX gates tapped: $i"
}

mx_locale() { # Arabic everywhere, the same language the owner sees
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
  adb shell input keyevent 82 >/dev/null 2>&1 || true
  echo "-- locale after: $(adb shell getprop persist.sys.locale | tr -d '\r')"
  echo "-- screen after the reboot: $(adb shell wm size | tr -d '\r') / $(adb shell wm density | tr -d '\r')"
}

mx_media() { # the same folders and the same file names for both apps
  say "mx: the same media for both apps"
  mkdir -p "$MX_DIR"
  if ! command -v ffmpeg >/dev/null 2>&1; then
    echo "-- ffmpeg is missing on the runner: cannot build the fixture clips (NOT MEASURED)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
    return 1
  fi
  local spec
  for spec in "Trips/beach 00:00:06 1280x720" "Trips/desert 00:00:04 854x480" "Family/birthday 00:00:05 640x360" "Family/old_camera 00:00:03 480x270"; do
    local name=${spec%% *}
    local rest=${spec#* }
    local dur=${rest%% *}
    local res=${rest#* }
    local f="$MX_DIR/$(basename "$name").mp4"
    [ -s "$f" ] && continue
    ffmpeg -hide_banner -loglevel error -y -f lavfi -i "testsrc2=size=$res:rate=25:duration=$dur" \
      -f lavfi -i "sine=frequency=440:duration=$dur" -shortest \
      -c:v libx264 -pix_fmt yuv420p -c:a aac -movflags +faststart "$f" >/dev/null 2>&1 || true
    echo "-- clip $name.mp4 $(stat -c%s "$f" 2>/dev/null || echo 0) bytes ($res, $dur)"
  done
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
  *_display_name=beach.mp4*|*beach*) echo "-- the clips are in MediaStore, so both apps can list them" ;;
  *) echo "-- the clips did not reach MediaStore: a library screen would be empty for both apps (NOT MEASURED)"
     FAILED_STEPS=$((FAILED_STEPS + 1)) ;;
  esac
}

mx_grant() { # $1 = package: media + notification permissions, so a library screen is not an empty screen
  local p
  for p in android.permission.READ_MEDIA_VIDEO android.permission.READ_MEDIA_AUDIO android.permission.READ_MEDIA_IMAGES \
           android.permission.READ_EXTERNAL_STORAGE android.permission.POST_NOTIFICATIONS; do
    adb shell pm grant "$1" "$p" >/dev/null 2>&1 || true
  done
  echo "-- [$1] granted: $(adb shell dumpsys package "$1" 2>/dev/null | tr -d '\r' | grep -E 'READ_MEDIA_VIDEO|READ_EXTERNAL_STORAGE' | grep -m2 granted | tr -s ' ' | tr '\n' ' ')"
}

mx_install_mx() {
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
    echo "-- the download is not an apk ($size bytes): MX Player could not be fetched, so the comparison cannot run"
    FAILED_STEPS=$((FAILED_STEPS + 1))
    return 1
  fi
  if ! unzip -l "$apk" 2>/dev/null | grep -q 'AndroidManifest.xml'; then
    echo "-- the file is not a zip/apk: NOT MEASURED"
    FAILED_STEPS=$((FAILED_STEPS + 1))
    return 1
  fi
  echo "-- abis inside the apk: $(unzip -l "$apk" 2>/dev/null | awk '{print $4}' | grep -oE '^lib/[^/]+' | sort -u | tr '\n' ' ')"
  adb uninstall "$MX_PKG" >/dev/null 2>&1 || true
  echo "-- install: $(adb install -r "$apk" 2>&1 | tr -d '\r' | tail -3 | tr '\n' ' ')"
  local d
  d=$(adb shell dumpsys package "$MX_PKG" 2>/dev/null | tr -d '\r' | grep -E 'versionName|versionCode' | head -2 | tr -s ' ' | tr '\n' ' ')
  echo "-- MX BUILD UNDER TEST: $d"
  if [ -z "$d" ]; then
    echo "-- MX Player did not install on this x86_64 emulator: that is the answer to the question, not a harness failure"
    FAILED_STEPS=$((FAILED_STEPS + 1))
    return 1
  fi
  mx_grant "$MX_PKG"
  return 0
}

mx_open_app() { # $1 = package, $2 = label: launch and let it settle
  adb shell am force-stop "$1" >/dev/null 2>&1 || true
  adb shell monkey -p "$1" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 10
  echo "-- [$2] foreground: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')"
}

mx_library_set() { # $1 = prefix (ours|mx), $2 = package: the screens that exist in both apps
  local pre=$1 pkg=$2
  mx_open_app "$pkg" "$pre"
  mx_gates "$pre" 4
  mx_shot "${pre}_library"
  local tag="${pre}_library"
  if mx_tap "$tag" 'المجلدات|^Folders$'; then capture "${pre}_folders"; echo "-- MX[${pre}_folders] texts: $(mx_texts "${pre}_folders")"; mx_b64 "${pre}_folders"; else echo "-- no folders tab on screen"; fi
  if mx_tap "${pre}_folders" 'الفيديوهات|^Videos$'; then capture "${pre}_library2"; echo "-- back on the videos tab"; fi
  if mx_tap "${pre}_library2" 'الموسيقى|^Music$'; then capture "${pre}_music"; echo "-- MX[${pre}_music] texts: $(mx_texts "${pre}_music")"; mx_b64 "${pre}_music"; else echo "-- no music tab on screen"; fi
}

run_mx_round() { # $1 = our package (already installed), $2 = label
  local pkg=$1 label=$2
  say "mx round[$label]: our player $pkg against MX Player, same emulator, same screen, same content, Arabic"
  mx_locale
  local size
  size=$(adb shell wm size | tr -d '\r' | grep -oE '[0-9]+x[0-9]+' | tail -1)
  MX_W=${size%x*}; MX_H=${size#*x}
  if [ "$MX_W" != "1080" ] || [ "$MX_H" != "1920" ]; then
    echo "-- RESOLUTION GATE FAILED: ${MX_W}x${MX_H}, not 1080x1920 — no picture from here can be compared"
    FAILED_STEPS=$((FAILED_STEPS + 1))
    return 0
  fi
  if ! mx_media; then return 0; fi
  mx_grant "$pkg"
  mx_library_set ours "$pkg"
  if mx_install_mx; then
    mx_library_set mx "$MX_PKG"
  fi
  say "mx round: done"
  return 0
}
