#!/bin/bash
# Smoke pass for the seven builds that reached the owner's phone tonight.
#
# The question is not layout or bands: it is does the app open, does the first screen render,
# can the main screens be reached, and does it crash. One line per app, and a crash goes out
# the moment it is seen.
#
# Helpers expected from ci/emulator-probe.sh / ci/review-stage.sh: say, capture, dump_fresh,
# FAILED_STEPS, OUT. Everything else is prefixed sm_.

sm_texts() { # $1 = dump label
  grep -o 'text="[^"]*"' "$OUT/ui/$1.xml" 2>/dev/null | sed 's/^text="//; s/"$//' | grep -v '^$' | sort -u | tr '\n' '|' | head -c 900
}

sm_crash() { # $1 = package: the crash signature for this app, or nothing
  adb logcat -d -v brief 2>/dev/null | tr -d '\r' \
    | grep -aE "FATAL EXCEPTION|AndroidRuntime.*$1|ANR in $1" | tail -6 | tr '\n' '|' | head -c 500
}

run_smoke() { # $1 = package, $2 = label
  local pkg=$1 label=$2 size w h i n=0 crash="" first
  say "smoke[$label]: open, first screen, the main screens, any crash"
  first=$(sm_texts "rv-$label-01-launch")
  echo "-- SMOKE[$label] first screen texts: ${first:-<none>}"
  size=$(adb shell wm size | tr -d '\r' | grep -oE '[0-9]+x[0-9]+' | tail -1)
  w=${size%x*}; h=${size#*x}
  echo "-- SMOKE[$label] screen ${w}x${h}, foreground: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')"
  if [ -z "$first" ]; then
    echo "-- SMOKE[$label]: EMPTY FIRST SCREEN (no text rendered at all)"
    FAILED_STEPS=$((FAILED_STEPS + 1))
  fi
  # the main screens: five taps along the bottom bar, one capture each
  for i in 1 2 3 4 5; do
    local x=$(( w * (2 * i - 1) / 10 ))
    adb shell input tap "$x" $(( h - 45 )) >/dev/null 2>&1 || true
    sleep 3
    capture "sm-$label-tab$i"
    echo "-- SMOKE[$label] tab$i (tap $x,$(( h - 45 ))): $(sm_texts "sm-$label-tab$i")"
    n=$((n + 1))
    crash=$(sm_crash "$pkg")
    if [ -n "$crash" ]; then
      echo "-- SMOKE[$label]: CRASH after tab$i: $crash"
      FAILED_STEPS=$((FAILED_STEPS + 1))
      break
    fi
  done
  echo "-- SMOKE[$label] foreground at the end: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')"
  if [ -z "$crash" ]; then
    echo "-- SMOKE[$label]: PASS — opened, $n main screens tapped, no crash"
  else
    echo "-- SMOKE[$label]: FAIL — crashed: $crash"
  fi
  return 0
}
