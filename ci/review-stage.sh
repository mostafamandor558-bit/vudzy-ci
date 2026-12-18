#!/usr/bin/env bash
# One vc219 cold start. No grants, fixture, account, or move action.
run_review() {
  local label url sha size vc apk out pkg path installed dir rc
  pkg=app.vd.player; dir=${OUT:-/tmp/ci}; mkdir -p "$dir/shots"
  apk="$dir/player-vc219.apk"; out="$dir/logcat-br-player-vc219-crash.txt"
  read -r label url sha size vc < <(awk -F'|' '$1=="player" {print $1,$2,$3,$4,$5;exit}' ci/review-manifest.txt)
  if [[ "$label" != player || "$vc" != 219 || ! "$sha" =~ ^[0-9a-f]{64}$ || ! "$size" =~ ^[0-9]+$ || "$url" != https://* ]]; then
    echo 'BUILD MISMATCH: the manifest must name Player vc219 with HTTPS URL, size and SHA'; return 1
  fi
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --max-time 180 -o "$apk" "$url" || return 1
  if [[ $(stat -c %s "$apk") != "$size" || $(sha256sum "$apk" | cut -d' ' -f1) != "$sha" ]]; then
    echo 'BUILD MISMATCH: downloaded APK differs from manifest'; return 1
  fi
  adb install "$apk" || return 1
  path=$(adb shell pm path "$pkg" | tr -d '\r' | sed -n 's/^package://p' | head -1)
  [[ -n "$path" ]] && adb pull "$path" "$dir/player-vc219-installed.apk" || return 1
  installed=$(adb shell dumpsys package "$pkg" | sed -nE 's/.*versionCode=([0-9]+).*/\1/p' | head -1)
  if [[ "$installed" != "$vc" || $(sha256sum "$dir/player-vc219-installed.apk" | cut -d' ' -f1) != "$sha" ]]; then
    echo 'BUILD MISMATCH: installed APK digest or versionCode does not match'; return 1
  fi
  echo "BUILD UNDER TEST: $pkg/$installed sha256=$sha"
  adb logcat -b all -c || return 1
  rc=0
  adb shell am start -W -n "$pkg/app.vp.MainActivity" || rc=$?
  sleep 15
  {
    echo '=== DropBox data_app_crash ==='; adb shell dumpsys dropbox --print data_app_crash | tail -250
    echo '=== Crash buffer ==='; adb logcat -b crash -d | tail -200
    echo '=== Player exit info ==='; adb shell dumpsys activity exit-info "$pkg"
    echo '=== Foreground after 15s ==='; adb shell dumpsys window | grep -m1 mCurrentFocus
  } > "$out" 2>&1
  cat "$out"
  adb exec-out screencap -p > "$dir/shots/player-vc219-launch.png"
  if declare -F shot_b64_full >/dev/null; then shot_b64_full player-vc219-launch || true; fi
  adb shell am force-stop "$pkg" || true
  if grep -Eq 'Process: app\.vd\.player[, :]|process=app\.vd\.player reason=4 \(APP CRASH' "$out"; then return 1; fi
  return "$rc"
}
