#!/usr/bin/env bash
# One vc219 grant-and-library check. No move actions or user account.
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
  local api perm grant_status state critical=0 pid focus clip src size row i
  local PLAYER_CLIP="vudzy-ci-home-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}.mp4"
  api=$(adb shell getprop ro.build.version.sdk | tr -d '\r')
  local -a runtime=(READ_EXTERNAL_STORAGE)
  if [ "$api" -ge 33 ]; then runtime=(READ_MEDIA_AUDIO READ_MEDIA_VIDEO READ_MEDIA_IMAGES POST_NOTIFICATIONS); fi
  for perm in "${runtime[@]}"; do
    grant_status=$(adb shell pm grant "$pkg" "android.permission.$perm" 2>&1); rc=$?
    state=$(adb shell dumpsys package "$pkg" | grep -F "android.permission.$perm: granted=" | tr -d '\r')
    echo "$perm pm_grant_rc=$rc ${state:-not present in runtime grant state} ${grant_status:-}"
    if [[ "$state" != *granted=true* && "$grant_status" != *'has not requested permission'* ]]; then critical=1; fi
  done
  adb shell appops set "$pkg" MANAGE_EXTERNAL_STORAGE allow 2>&1 || true
  adb shell appops get "$pkg" MANAGE_EXTERNAL_STORAGE 2>&1 || true
  clip=$(player_fixture)
  if [ ! -s "$clip" ]; then echo 'NOT MEASURED: local video fixture unavailable'; return 1; fi
  size=$(stat -c %s "$clip"); src="/storage/emulated/0/Movies/$PLAYER_CLIP"
  [[ "$PLAYER_CLIP" =~ ^[a-zA-Z0-9.-]+$ ]] && player_clip_to_mediastore "$clip" || return 1
  for i in {1..12}; do
    row=$(adb shell content query --uri content://media/external/video/media --projection _id:_data:_size:is_pending | tr -d '\r' | grep -aF "$src," | head -1)
    if [[ "$row" == *"_size=$size,"* && "$row" == *is_pending=0* ]]; then break; fi
    sleep 3
  done
  echo "Verified local video fixture: ${row:-<none>}"
  [[ "$row" == *"_size=$size,"* && "$row" == *is_pending=0* ]] || critical=1
  adb logcat -b all -c || return 1
  adb shell am start -W -n "$pkg/app.vp.MainActivity" || true; sleep 20
  focus=$(adb shell dumpsys window | grep -m1 mCurrentFocus); pid=$(adb shell pidof "$pkg" | tr -d '\r')
  echo "After 20s: $focus; pid=$pid"
  capture player-vc219-permitted-home; shot_b64_full player-vc219-permitted-home || true
  echo "Home texts: $(dl_texts player-vc219-permitted-home)"
  { adb logcat -b crash -d -v threadtime; adb shell dumpsys activity exit-info "$pkg"; } > "$out"; cat "$out"
  if [ "$critical" != 0 ] || [[ "$focus" != *"$pkg/"* || -z "$pid" ]]; then echo 'NOT MEASURED: permissions, fixture or foreground requirement missing'; return 1; fi
  if dl_texts player-vc219-permitted-home | grep -Fq 'مفيش فيديوهات'; then echo 'FINDING: ready Movies fixture present, but home still shows no videos'; return 1; fi
  if dl_texts player-vc219-permitted-home | grep -Eq 'Movies|فيديو واحد'; then echo 'PASS: Player is foreground after 20s and the media library lists the local fixture folder'; return 0; fi
  echo 'NOT MEASURED: Player foreground verified; library state needs screenshot inspection'; return 1
}
