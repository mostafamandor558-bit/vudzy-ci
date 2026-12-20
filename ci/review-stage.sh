#!/usr/bin/env bash
# Launch check across the shipped builds: install each app named on an `app|` line, open it, wait,
# and report whether it is alive, what its first screen says, and the exact crash if it died.
# One attempt per app, no retries. Nothing is tapped inside any app.

app_line() { :; }

app_focus() { adb shell dumpsys window | grep -m1 mCurrentFocus | tr -d '\r'; }

app_texts() { # $1 label
  python3 - "$OUT/ui/$1.xml" <<'PYA'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('<no dump>'); raise SystemExit(0)
out = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip() or (n.get('content-desc') or '').strip()
    if t:
        out.append(t)
print(' | '.join(out)[:600])
PYA
}

app_check() { # $1 name, $2 url, $3 sha, $4 size, $5 vc
  local name=$1 url=$2 sha=$3 size=$4 vc=$5 dir apk before after pkg act installed i focus pid
  dir=${OUT:-/tmp/ci}; apk="$dir/app-$name.apk"
  echo; echo "===== app: $name (vc$vc) ====="
  echo "APK: $url"
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --max-time 300 -o "$apk" "$url" || { echo "VERDICT $name: NOT MEASURED — the APK could not be downloaded"; return 1; }
  if [[ $(stat -c %s "$apk") != "$size" || $(sha256sum "$apk" | cut -d' ' -f1) != "$sha" ]]; then
    echo "VERDICT $name: NOT MEASURED — the APK does not match the published size or sha256"; return 1
  fi
  before=$(adb shell pm list packages -3 | tr -d '\r' | sed 's/^package://' | sort)
  local inst
  inst=$(adb install -r "$apk" 2>&1); echo "$inst"
  if printf '%s' "$inst" | grep -q 'INSTALL_FAILED_NO_MATCHING_ABIS'; then
    echo "VERDICT $name: SKIPPED — the APK carries no x86_64 native code, so this emulator cannot run it (not an app defect)"
    return 2
  fi
  if ! printf '%s' "$inst" | grep -q 'Success'; then
    echo "VERDICT $name: NOT MEASURED — the APK would not install"
    return 1
  fi
  after=$(adb shell pm list packages -3 | tr -d '\r' | sed 's/^package://' | sort)
  pkg=$(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | head -1)
  if [ -z "$pkg" ]; then
    pkg=$(adb shell dumpsys package "$name" 2>/dev/null | head -1)
    echo "VERDICT $name: NOT MEASURED — could not tell which package the APK installed"; return 1
  fi
  installed=$(adb shell dumpsys package "$pkg" | sed -nE 's/.*versionCode=([0-9]+).*/\1/p' | head -1)
  echo "BUILD UNDER TEST: $pkg/$installed sha256=$sha"
  [ "$installed" = "$vc" ] || echo "NOTE: installed versionCode $installed is not $vc"
  act=$(adb shell cmd package resolve-activity --brief -c android.intent.category.LAUNCHER "$pkg" | tr -d '\r' | tail -1)
  case "$act" in "$pkg"/*) ;; *) act="";; esac
  echo "launcher activity: ${act:-<unresolved, will use monkey>}"
  adb logcat -b all -c >/dev/null 2>&1 || true
  if [ -n "$act" ]; then adb shell am start -W -n "$act" >/dev/null 2>&1 || true; fi
  sleep 6
  pid=$(adb shell pidof "$pkg" | tr -d '\r')
  if [ -z "$pid" ]; then
    echo 'the activity did not start; trying the launcher intent'
    adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  fi
  for i in 1 2 3; do
    sleep 5
    focus=$(app_focus)
    case "$focus" in
      *"$pkg/"*) echo "FOCUS HELD by $pkg (check $i): $focus"; break;;
      *) echo "focus not on $pkg yet (check $i): $focus";;
    esac
  done
  sleep 4
  capture "app-$name-first"; shot "app-$name-first"
  focus=$(app_focus); pid=$(adb shell pidof "$pkg" | tr -d '\r')
  echo "AFTER 20s: $focus; pid=${pid:-<none>}"
  echo "FIRST SCREEN TEXTS: $(app_texts "app-$name-first")"
  echo '--- FATAL block ---'
  adb logcat -d -v threadtime | grep -a -A30 'FATAL EXCEPTION' | head -40
  echo '--- exit-info ---'
  adb shell dumpsys activity exit-info "$pkg" 2>/dev/null | tr -d '\r' | head -6
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' | grep -aE "AndroidRuntime|$pkg" | tail -12 > "$dir/logcat-br-$name-app.txt" || true
  if [[ -n "$pid" && "$focus" == *"$pkg/"* ]]; then
    echo "VERDICT $name: ALIVE — opened and still in front"
    return 0
  fi
  shot_b64_full "app-$name-first" || true
  if [ -n "$pid" ]; then
    echo "VERDICT $name: ALIVE BUT NOT IN FRONT — pid $pid runs, the window belongs to someone else ($focus)"
    return 1
  fi
  echo "VERDICT $name: CRASH — no live pid; the FATAL block above is the evidence"
  return 1
}

run_review() {
  local dir line name url sha size vc rc=0 total=0 bad=0
  dir=${OUT:-/tmp/ci}; mkdir -p "$dir/shots" "$dir/ui" "$dir/pull"
  echo "===== launch check: every app line in ci/review-manifest.txt ====="
  echo "DEVICE: sdk=$(adb shell getprop ro.build.version.sdk | tr -d '\r') abi=$(adb shell getprop ro.product.cpu.abi | tr -d '\r') model=$(adb shell getprop ro.product.model | tr -d '\r')"
  : > "$dir/pull/summary.txt"
  while IFS='|' read -r _ name url sha size vc <&3; do
    [ -z "${name:-}" ] && continue
    total=$((total + 1))
    app_check "$name" "$url" "$sha" "$size" "$vc"
    case $? in
      0) echo "SUMMARY $name vc$vc ALIVE" >> "$dir/pull/summary.txt";;
      2) echo "SUMMARY $name vc$vc SKIPPED-NO-X86" >> "$dir/pull/summary.txt";;
      *) echo "SUMMARY $name vc$vc NOT-ALIVE" >> "$dir/pull/summary.txt"; bad=$((bad + 1)); rc=1;;
    esac
  done 3< <(grep '^app|' ci/review-manifest.txt 2>/dev/null)
  echo; echo '===== summary ====='
  cat "$dir/pull/summary.txt" 2>/dev/null
  echo "TOTAL apps=$total not-alive=$bad"
  return $rc
}
