#!/bin/bash
# The tx_* helpers live in ci/tex-lib.sh, the same library every other review body uses.
source "$(dirname "${BASH_SOURCE[0]}")/tex-lib.sh"
# Scores vc83 / 1.7.59, the TEXTURE build: install it, open it, and put numbers on the lists.
# Every number carries the "-- app.vd.scores package:" line that says which build was photographed.
# A number that cannot be read off the pixels is printed as NOT MEASURED with the reason, never guessed.

px_measure() { # $1 = label: measure row height, corner radius, rendered text size and grain on that screen
 local l=$1 shot xml
 shot="${OUT:-/tmp/ci}/shots/$l.png"
 xml="${OUT:-/tmp/ci}/ui/$l.xml"
 if [ ! -s "$shot" ]; then echo "-- [$l] NOT MEASURED: no picture was written"; return 1; fi
 if [ ! -s "$xml" ]; then echo "-- [$l] NOT MEASURED: no dump was written"; return 1; fi
 python3 ci/px.py measure "$shot" "$xml" "${DEN:-420}" "$l" || echo "-- [$l] NOT MEASURED: the measurement itself failed"
}

sc_walk() { # $1 = label, $2 = the bar label to tap first: open that place and measure what it shows
 local l=$1 target=$2
 if ! tx_tap "^${target}$"; then echo "-- [$l] NOT MEASURED: nothing on the screen is called «$target»"; return 1; fi
 sleep 7
 tx_shot "$l"
 tx_nodes "$l" || true
 px_measure "$l"
}

run_scores83() {
 say "Scores vc83 / 1.7.59: the TEXTURE build, measured on the emulator"
 tx_screen
 local line url sha size wantvc isha vc vn den
 line=$(grep -m1 '^scores|' ci/review-manifest.txt 2>/dev/null)
 if [ -z "$line" ]; then
  echo '-- NOT MEASURED: ci/review-manifest.txt has no scores line, so there is nothing to install'
  FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
 fi
 url=$(printf '%s' "$line" | cut -d'|' -f2)
 sha=$(printf '%s' "$line" | cut -d'|' -f3)
 size=$(printf '%s' "$line" | cut -d'|' -f4)
 wantvc=$(printf '%s' "$line" | cut -d'|' -f5)

 tx_fetch scores "$url" "$sha" "$size" /tmp/ci/scores-delivered.apk || return 1
 tx_sign /tmp/ci/scores-delivered.apk /tmp/ci/scores-installable.apk || return 1
 isha=$(sha256sum /tmp/ci/scores-installable.apk 2>/dev/null | cut -d' ' -f1)
 tx_install scores /tmp/ci/scores-installable.apk app.vd.scores "${wantvc:-83}" "$isha" || return 1

 vc=$(adb shell dumpsys package app.vd.scores 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
 vn=$(adb shell dumpsys package app.vd.scores 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+' | cut -d= -f2)
 den=$(adb shell wm density 2>/dev/null | tr -d '\r' | sed -n 's/.*Override density: *\([0-9]*\).*/\1/p')
 [ -z "$den" ] && den=$(adb shell wm density 2>/dev/null | tr -d '\r' | sed -n 's/.*Physical density: *\([0-9]*\).*/\1/p')
 DEN=${den:-420}
 echo "-- app.vd.scores package: versionCode=${vc:-none} versionName=${vn:-none} delivered_sha256=$sha installed_sha256=$isha density=$DEN"
 if [ "${vc:-none}" != "${wantvc:-83}" ]; then
  echo "-- NOT MEASURED: the package line names versionCode=${vc:-none}, not ${wantvc:-83}. Stopping here, as asked."
  FAILED_STEPS=$((FAILED_STEPS + 1)); return 1
 fi

 adb shell monkey -p app.vd.scores -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 14
 tx_shot sc-0
 if tx_dump __perm >/dev/null 2>&1 && grep -qE 'text="(السماح|Allow)' "${OUT:-/tmp/ci}/ui/__perm.xml" 2>/dev/null; then
  echo '-- a permission sheet came up on the first launch; answering it once'
  tx_tap '^(السماح|Allow)$' || true
  sleep 4
  tx_shot sc-0
 fi
 echo '-- the screen the app opens on, measured as it stands'
 tx_nodes sc-0 || true
 px_measure sc-0

 say "the other places on the bar, one screen at a time"
 sc_walk sc-1 'الدوريات'
 sc_walk sc-2 'الإعدادات'
 tx_tap '^المباريات$' >/dev/null 2>&1 || true
 sleep 5
 sc_walk sc-3 'المفضلة'

 say "the numbers, one line each"
 echo '-- every number above was printed next to the screen it was read from, and the picture it was read off'
}
