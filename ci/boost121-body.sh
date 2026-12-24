#!/usr/bin/env bash
# Vudzy Boost vc121 / 2.7.9, the TEXTURE restyle, unsigned as the builder delivered it.
#
# 1 the surface on the main screen: the gradient, the warm glow, the grain, and whether the grain
#   reads as grain or as flat black
# 2 the game row: 92dp, no fill, one hairline under it inset 20dp, title 16 bold, meta 11 in ink.4,
#   and no gold marker on it
# 3 the app lists: rows at 72dp, two lines, a hairline under each, the control on the right edge
# 4 the settings groups: no cards, no outlines, a thin rule.section line, the chips as gold pills
# 5 the bar: 80dp, two slots, icons drawn in code, the label at 52dp, a gold pill behind the selection
# 6 first launch, to be sure nothing throws
#
# Nothing here fixes the app. A stage that cannot be reached prints what was on screen and says so;
# a still cannot prove a motion timing and this file never pretends otherwise.

source "$(dirname "${BASH_SOURCE[0]}")/tex-lib.sh"

run_boost121() {
 local line url sha size vc apk ins insha pkg dir=${OUT:-/tmp/ci} fg
 echo '===== Vudzy Boost vc121: the TEXTURE restyle on the emulator ====='
 line=$(grep -m1 '^boost|' ci/review-manifest.txt 2>/dev/null)
 [ -z "$line" ] && { echo '-- FAIL: no boost line in the manifest'; return 1; }
 url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
 size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
 apk="$dir/boost-delivered.apk"; ins="$dir/boost-install.apk"
 tx_fetch boost "$url" "$sha" "$size" "$apk" || return 1
 echo '===== the build is unsigned, so the harness signs it with a throwaway key to install it ====='
 tx_sign "$apk" "$ins" || return 1
 insha=$(sha256sum "$ins" | cut -d' ' -f1)
 pkg=$(tx_pkg "$ins"); echo "-- the package the APK declares: ${pkg:-none}"
 [ -z "$pkg" ] && { echo '-- FAIL: the APK declares no package name'; return 1; }
 tx_install boost "$ins" "$pkg" "$vc" "$insha" || return 1
 tx_screen

 echo '===== 6: first launch ====='
 adb logcat -b all -c >/dev/null 2>&1 || true
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 14
 fg=$(pr_focus); echo "-- the window after the first launch: $fg"
 case "$fg" in
 *"$pkg"*) ;;
 *) echo "-- the first launch did not land on the app; what is in front: [$(br_all boost-first 2>/dev/null | tr -s ' \n' ' ' | head -c 400)]" ;;
 esac
 tx_shot boost-first
 dump_fresh boost-first >/dev/null 2>&1 || true
 echo '-- the first screen nodes:'
 tx_nodes boost-first
 for r in 'Allow|السماح|موافق|حسناً|^OK$|Got it|تخطي|Skip|ليس الآن|Not now'; do
 if [ -n "$(tx_find "$r")" ]; then tx_tap "$r" >/dev/null 2>&1 && sleep 3; fi
 done
 echo "-- the first launch crashes: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -3 | tr '\n' '|' | head -c 300)]"

 echo '===== 1 and 2: the surface, and the game row on it ====='
 tx_shot boost-surface
 dump_fresh boost-surface >/dev/null 2>&1 || true
 echo '-- the main screen nodes, with every height in dp:'
 tx_nodes boost-surface
 adb shell input swipe 540 1200 540 800 400 >/dev/null 2>&1 || true
 sleep 3
 tx_shot boost-gamerow
 dump_fresh boost-gamerow >/dev/null 2>&1 || true
 echo '-- after one scroll:'
 tx_nodes boost-gamerow

 echo '===== 3: the app lists ====='
 if tx_tap 'تطبيقات|apps|التطبيقات|^Apps$'; then
 sleep 6
 tx_shot boost-apps
 dump_fresh boost-apps >/dev/null 2>&1 || true
 echo '-- the app list nodes:'
 tx_nodes boost-apps
 else
 echo '-- NOT MEASURED: the apps slot was not on screen, so the app lists were not opened'
 echo "-- what was on screen instead: [$(br_all boost-gamerow 2>/dev/null | tr -s ' \n' ' ' | head -c 500)]"
 fi

 echo '===== 4: the settings groups ====='
 if tx_tap 'إعدادات|settings|^Settings$'; then
 sleep 6
 tx_shot boost-settings
 dump_fresh boost-settings >/dev/null 2>&1 || true
 echo '-- the settings nodes:'
 tx_nodes boost-settings
 else
 echo '-- NOT MEASURED: no settings control was on screen'
 fi

 echo '===== 5: the bar ====='
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 10
 tx_shot boost-bar
 dump_fresh boost-bar >/dev/null 2>&1 || true
 echo '-- the bottom of the screen, every node with its height in dp:'
 tx_bottom boost-bar

 echo '===== what this round captured ====='
 for l in boost-first boost-surface boost-gamerow boost-apps boost-settings boost-bar; do
 if [ -s "$dir/shots/$l.png" ]; then echo "-- $l: $(stat -c %s "$dir/shots/$l.png") bytes"; else echo "-- $l: NOT MEASURED, no picture was written"; fi
 done
 echo "-- every fatal line: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -5 | tr '\n' '|' | head -c 400)]"
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 return 0
}
