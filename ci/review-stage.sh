#!/usr/bin/env bash
run_review() {
  local pkg=app.vd.player dir=${OUT:-/tmp/ci} apk url sha size vc id path op perm requested dangerous label wait log stream focus pid prev_pid caseA=0 caseB=0 caseC=0
  mkdir -p "$dir/shots"; apk="$dir/player-219.apk"
  [[ $(adb devices | awk '$2=="device"{print $1}') =~ ^emulator-[0-9]+$ ]] || { echo 'Requires one disposable CI emulator'; return 1; }
  if adb shell pm path "$pkg" | grep -q '^package:'; then echo 'Existing Player installation; refusing to modify it'; return 1; fi
  IFS='|' read -r id url sha size vc < <(grep -m1 '^player|' ci/review-manifest.txt)
  [[ "$id" = player && "$vc" = 219 && "$sha" =~ ^[0-9a-f]{64}$ && "$size" =~ ^[0-9]+$ && "$url" = https://* ]] || { echo 'BUILD MISMATCH: expected Player vc219 in manifest'; return 1; }
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --max-time 180 -o "$apk" "$url" || return 1
  [[ $(stat -c %s "$apk") = "$size" && $(sha256sum "$apk" | cut -d' ' -f1) = "$sha" ]] || { echo 'BUILD MISMATCH: APK bytes or SHA'; return 1; }
  player_diag_install() {
    local base installed
    adb install "$apk" || return 1
    base=$(adb shell pm path "$pkg" | tr -d '\r' | sed -n 's/^package://p' | head -1)
    [[ -n "$base" ]] && adb pull "$base" "$dir/player-219-on-device.apk" || return 1
    installed=$(adb shell dumpsys package "$pkg" | sed -nE 's/.*versionCode=([0-9]+).*/\1/p' | head -1)
    [[ "$installed" = 219 && $(sha256sum "$dir/player-219-on-device.apk" | cut -d' ' -f1) = "$sha" ]] || return 1
    echo "BUILD UNDER TEST: $pkg/$installed sha256=$sha profile=${PROFILE:-unknown}"
  }
  player_diag_grants() {
    requested=$(adb shell dumpsys package "$pkg" | tr -d '\r' | awk '/requested permissions:/{p=1;next} p && /^[[:space:]]+[A-Za-z0-9_.]+[[:space:]]*$/{print $1;next} p{exit}')
    dangerous=$(adb shell pm list permissions -d | tr -d '\r' | sed -n 's/^[[:space:]]*permission://p')
    printf 'Declared permissions:\n%s\n' "$requested"
    for perm in $requested; do
      if grep -Fxq "$perm" <<< "$dangerous"; then echo "GRANT $perm"; adb shell pm grant "$pkg" "$perm" 2>&1; echo "grant rc=$?"; fi
      case "$perm" in android.permission.MANAGE_EXTERNAL_STORAGE) op=MANAGE_EXTERNAL_STORAGE;; android.permission.POST_NOTIFICATIONS) op=POST_NOTIFICATION;; android.permission.READ_MEDIA_VIDEO|android.permission.READ_MEDIA_IMAGES|android.permission.READ_MEDIA_AUDIO) op=${perm##*.};; *) op=;; esac
      if [ -n "$op" ]; then adb shell appops set "$pkg" "$op" allow 2>&1; echo "appop $op rc=$?"; adb shell appops get "$pkg" "$op"; fi
    done
    adb shell dumpsys package "$pkg" | grep 'granted=' || true
  }
  player_diag_case() {
    label=$1; wait=$2; log="$dir/logcat-br-player-219-$label"
    echo "=== CASE $label: $3 ==="; adb shell dumpsys activity exit-info "$pkg" > "$log.exit-before" 2>&1
    adb shell dumpsys dropbox --print data_app_crash > "$log.drop-before" 2>&1
    adb logcat -b all -c || return 1
    adb logcat -b all -v threadtime > "$log.txt" 2>&1 & stream=$!
    if [ "$label" = C ]; then
      prev_pid=$(adb shell pidof "$pkg" | tr -d '\r'); echo "Before HOME: pid=$prev_pid"
      adb shell input keyevent KEYCODE_HOME; sleep 2; adb shell dumpsys window | grep -m1 mCurrentFocus || true
    fi
    adb shell am start -W -n "$pkg/app.vp.MainActivity"; echo "am start rc=$?"; adb shell dumpsys window | grep -m1 mCurrentFocus || true
    sleep "$wait"
    focus=$(adb shell dumpsys window | grep -m1 mCurrentFocus); pid=$(adb shell pidof "$pkg" | tr -d '\r'); echo "After ${wait}s: $focus; pid=$pid"
    kill "$stream" 2>&1 || true; wait "$stream" 2>&1 || true
    adb exec-out screencap -p > "$dir/shots/player-219-case-$label.png"
    if declare -F shot_b64_full >/dev/null; then shot_b64_full "player-219-case-$label" || true; fi
    if [[ "$focus" == *permissioncontroller* ]]; then adb shell uiautomator dump /sdcard/diag-permission.xml; adb shell cat /sdcard/diag-permission.xml || true; fi
    adb shell dumpsys dropbox --print data_app_crash > "$log.drop-after" 2>&1
    adb shell dumpsys activity exit-info "$pkg" > "$log.exit-after" 2>&1
    { adb shell ls -la /data/tombstones 2>&1 || adb shell su 0 ls -la /data/tombstones 2>&1; } > "$log.tombstones.txt"
    echo '--- DropBox (new sections) ---'; diff -u "$log.drop-before" "$log.drop-after" || true
    echo '--- ActivityManager exit-info ---'; cat "$log.exit-after"
    echo '--- Tombstone list (or access error) ---'; cat "$log.tombstones.txt"
    echo '--- Crash buffer ---'; adb logcat -b crash -d -v threadtime
    echo '--- FATAL EXCEPTION with surrounding lines ---'; grep -a -C 40 'FATAL EXCEPTION' "$log.txt" || true
    echo '--- Player PID / process events ---'
    { printf '%s\n' "$pid"; grep -a 'am_proc_start:' "$log.txt" | sed -n 's/.*\[[0-9]*,\([0-9][0-9]*\),[0-9]*,app\.vd\.player,.*/\1/p'; } | sort -u | while read -r path; do if [[ "$path" =~ ^[0-9]+$ ]]; then echo "pid=$path"; awk -v pid="$path" '$3==pid' "$log.txt"; fi; done
    if grep -aEq 'Process: app\.vd\.player[, :]' "$log.txt" || diff -u "$log.exit-before" "$log.exit-after" | grep -Eq '^\+.*process=app\.vd\.player reason=[45] \(APP CRASH'; then echo "CASE $label: APP CRASH"; return 1; fi
    if [[ "$focus" == *"$pkg/"* && -n "$pid" ]]; then echo "CASE $label: Player foreground, no Player crash observed"; else echo "CASE $label: no Player crash observed, but Player foreground not verified"; [ "$label" = A ] || return 2; fi
  }
  player_diag_install || return 1
  player_diag_case A 20 'fresh install without permission pre-grants' || caseA=$?
  adb uninstall "$pkg" || return 1  # only the disposable copy installed above; B must be fresh
  player_diag_install || return 1
  player_diag_grants
  player_diag_case B 60 'fresh install with declared runtime permissions and applicable AppOps' || caseB=$?
  if [[ "$focus" == *"$pkg/"* && -n "$pid" ]]; then player_diag_case C 60 'same process, HOME then explicit foreground return' || caseC=$?; else echo 'CASE C: NOT MEASURED; B had no live foreground Player to background'; caseC=2; fi
  echo "CASE RETURN CODES: A=$caseA B=$caseB C=$caseC"
  [[ "$caseA$caseB$caseC" = 000 ]]
}
