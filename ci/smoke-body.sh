#!/bin/bash
# Smoke pass for the seven builds that reached the owner's phone.
#
# v2, after run #82 showed the v1 pass calling five identical screens "five main screens":
#   1. clear any gate the app puts in front of its own screens (onboarding / what's-new / system dialog),
#   2. read the real bottom bar out of the dump instead of tapping a blind y=h-45,
#   3. print the picture into the log, so a screen that did not change can be looked at,
#   4. say NOT MEASURED when no tap changed the screen, instead of claiming a pass.
#
# Helpers expected from ci/emulator-probe.sh: say, capture, dump_fresh, FAILED_STEPS, OUT.
# No BACK is ever sent: only on-screen taps.

LABEL=""
W=0
H=0

sm_texts() { # $1 = dump label
  grep -o 'text="[^"]*"' "$OUT/ui/$1.xml" 2>/dev/null | sed 's/^text="//; s/"$//' | grep -v '^$' | sort -u | tr '\n' '|' | head -c 900
}

sm_crash() { # $1 = package: the crash signature for this app, or nothing
  adb logcat -d -v brief 2>/dev/null | tr -d '\r' \
    | grep -aE "FATAL EXCEPTION|AndroidRuntime.*$1|ANR in $1" | tail -6 | tr '\n' '|' | head -c 500
}

sm_nodes() { # $1 = xml path -> "x1 y1 x2 y2 clickable label" per node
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

sm_b64() { # $1 = shot label: the picture survives in the log even though the artifact expires
  local f="$OUT/shots/$1.png"
  if [ ! -s "$f" ]; then echo "-- no picture at $f"; return 1; fi
  echo "-- B64 $1 $(stat -c%s "$f") bytes"
  base64 -w 200 "$f" | sed 's/^/B64 /'
}

sm_foreground() {
  adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}'
}

sm_gate() { # $1 = dump label: tap a gate button if one is on screen; 0 when it tapped
  local pick x y lab
  pick=$(sm_nodes "$OUT/ui/$1.xml" | awk -v w="$W" -v h="$H" '
 $5 == "true" && ($4 - $2) >= h * 0.015 && ($3 - $1) >= w * 0.08 {
  lab = $6
  for (i = 7; i <= NF; i++) lab = lab " " $i
  if (lab ~ /موافق|تمام|بعدين|تخطى|متابعة|حسنا|Allow|Continue|Next|Skip|Got it|^OK$/) {
   printf "%d %d %s\n", int(($1 + $3) / 2), int(($2 + $4) / 2), lab
   exit
  }
 }')
  [ -z "$pick" ] && return 1
  x=$(printf '%s' "$pick" | cut -f1)
  y=$(printf '%s' "$pick" | cut -f2)
  lab=$(printf '%s' "$pick" | cut -f3-)
  echo "-- SMOKE[$LABEL] GATE on screen: «$lab» — tapping it at $x,$y (no BACK, on-screen only)"
  adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
  sleep 3
  return 0
}

sm_bar() { # $1 = dump label -> "cx cy label" for the clickable nodes along the bottom of the screen
  sm_nodes "$OUT/ui/$1.xml" | awk -v w="$W" -v h="$H" '
 $5 == "true" && ($2 + $4) / 2 >= h * 0.80 && ($3 - $1) >= w * 0.05 && ($3 - $1) <= w * 0.45 {
  lab = $6
  for (i = 7; i <= NF; i++) lab = lab " " $i
  if (lab == "") lab = "-"
  printf "%d %d %s\n", int(($1 + $3) / 2), int(($2 + $4) / 2), lab
 }' | sort -n -k2 -k1 | awk '!seen[$1" "$2]++'
}

run_smoke() { # $1 = package, $2 = label
  local pkg=$1 label=$2 size n=0 g=0 crash="" first prev cur taps x y lbl changed=0 printed=0 fg
  LABEL=$label
  say "smoke[$label]: gates first, then the real bottom bar, then any crash"
  size=$(adb shell wm size | tr -d '\r' | grep -oE '[0-9]+x[0-9]+' | tail -1)
  W=${size%x*}
  H=${size#*x}
  if [ "$W" != "1080" ] || [ "$H" != "1920" ]; then
    echo "-- SMOKE[$label]: RESOLUTION GATE FAILED — the screen is ${W}x${H}, not 1080x1920, so nothing on it can be measured"
    FAILED_STEPS=$((FAILED_STEPS + 1))
    return 0
  fi
  while [ "$g" -lt 3 ]; do
    capture "sm-$label-gate$g"
    sm_gate "sm-$label-gate$g" || break
    g=$((g + 1))
  done
  capture "sm-$label-home"
  first=$(sm_texts "sm-$label-home")
  echo "-- SMOKE[$label] first screen after $g gate tap(s): ${first:-<none>}"
  echo "-- SMOKE[$label] foreground: $(sm_foreground)"
  echo "-- SMOKE[$label] bottom-of-screen clickable nodes:"
  sm_bar "sm-$label-home" | sed "s/^/--   bar /"
  sm_b64 "sm-$label-home"
  if [ -z "$first" ]; then
    echo "-- SMOKE[$label]: FAIL — the first screen rendered no text at all"
    FAILED_STEPS=$((FAILED_STEPS + 1))
    return 0
  fi
  taps=$(sm_bar "sm-$label-home")
  if [ -z "$taps" ]; then
    echo "-- SMOKE[$label] no bottom bar in the dump: falling back to five blind taps at y=$((H - 45)), marked blind"
    taps=$(printf '%s %s blind%s\n' 108 $((H - 45)) 1)
    taps="$taps$(printf '%s %s blind%s\n' 324 $((H - 45)) 2)"
    taps="$taps$(printf '%s %s blind%s\n' 540 $((H - 45)) 3)"
    taps="$taps$(printf '%s %s blind%s\n' 756 $((H - 45)) 4)"
    taps="$taps$(printf '%s %s blind%s\n' 972 $((H - 45)) 5)"
  fi
  prev="$first"
  while read -r x y lbl; do
    [ -z "$x" ] && continue
    adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
    sleep 3
    n=$((n + 1))
    capture "sm-$label-tab$n"
    cur=$(sm_texts "sm-$label-tab$n")
    echo "-- SMOKE[$label] tap$n at $x,$y («$lbl»): ${cur:-<none>}"
    if [ "$cur" = "$prev" ]; then
      echo "-- SMOKE[$label] tap$n changed nothing on screen (identical text to the screen before it)"
      if [ "$printed" -eq 0 ]; then
        fg=$(sm_foreground)
        echo "-- SMOKE[$label] what the screen looked like after that dead tap: $fg"
        sm_b64 "sm-$label-tab$n"
        printed=1
      fi
    elif [ -z "$cur" ]; then
      echo "-- SMOKE[$label] tap$n left a blank screen: $(sm_foreground)"
      if [ "$printed" -eq 0 ]; then sm_b64 "sm-$label-tab$n"; printed=1; fi
    else
      changed=$((changed + 1))
    fi
    prev="$cur"
    crash=$(sm_crash "$pkg")
    if [ -n "$crash" ]; then
      echo "-- SMOKE[$label]: CRASH after tap$n: $crash"
      FAILED_STEPS=$((FAILED_STEPS + 1))
      break
    fi
  done <<< "$taps"
  echo "-- SMOKE[$label] foreground at the end: $(sm_foreground)"
  if [ -n "$crash" ]; then
    echo "-- SMOKE[$label]: FAIL — crashed: $crash"
    return 0
  fi
  if [ "$changed" -eq 0 ]; then
    echo "-- SMOKE[$label]: NOT MEASURED — the app opened and drew, but none of the $n taps changed the screen, so its screens were never seen"
    FAILED_STEPS=$((FAILED_STEPS + 1))
    return 0
  fi
  echo "-- SMOKE[$label]: PASS — opened, $n taps, $changed of them changed the screen, no crash"
  return 0
}
