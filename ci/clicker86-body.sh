#!/usr/bin/env bash
# Vudzy Clicker vc86 / 1.1.74, the TEXTURE restyle rebased on the vc84 tree, unsigned as delivered.
#
# 1 the surface: the gradient, the warm wash, the grain tile, and whether the grain reads on screen
# 2 a saved script row: no fill, one hairline under it inset 20dp, the point count in gold at the
#   leading edge, and the row at least 92dp tall
# 3 the settings list: no cards, no outlines, radios and checkboxes gold when on and ink.5 when off
# 4 the empty saved-scripts state: one 12sp ink.4 line, right aligned
# 5 the floating panel, to confirm it kept its shape and only took the colours
# 6 first launch, and one saved script tapped so the press dim shows
#
# The press dim is 120ms and the toggle scale is part of the same motion set: a still cannot prove
# either, and this file says so instead of signing them off.

source "$(dirname "${BASH_SOURCE[0]}")/tex-lib.sh"

run_clicker86() {
 local line url sha size vc apk ins insha pkg dir=${OUT:-/tmp/ci} fg svc a
 echo '===== Vudzy Clicker vc86: the TEXTURE restyle on the emulator ====='
 line=$(grep -m1 '^clicker|' ci/review-manifest.txt 2>/dev/null)
 [ -z "$line" ] && { echo '-- FAIL: no clicker line in the manifest'; return 1; }
 url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
 size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
 apk="$dir/clicker-delivered.apk"; ins="$dir/clicker-install.apk"
 tx_fetch clicker "$url" "$sha" "$size" "$apk" || return 1
 echo '===== the build is unsigned, so the harness signs it with a throwaway key to install it ====='
 tx_sign "$apk" "$ins" || return 1
 insha=$(sha256sum "$ins" | cut -d' ' -f1)
 pkg=$(tx_pkg "$ins"); echo "-- the package the APK declares: ${pkg:-none}"
 [ -z "$pkg" ] && { echo '-- FAIL: the APK declares no package name'; return 1; }
 tx_install clicker "$ins" "$pkg" "$vc" "$insha" || return 1
 tx_screen

 echo '===== 6a and 4: first launch, which on a clean device is also the empty state ====='
 adb logcat -b all -c >/dev/null 2>&1 || true
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 14
 fg=$(pr_focus); echo "-- the window after the first launch: $fg"
 echo '===== the update alarm this build registers ====='
 tx_alarm "$pkg" || true
 tx_shot clicker-first
 dump_fresh clicker-first >/dev/null 2>&1 || true
 echo '-- the first screen nodes:'
 tx_nodes clicker-first
 for r in 'Allow|السماح|موافق|حسناً|^OK$|Got it|تخطي|Skip|ليس الآن|Not now|إغلاق'; do
 if [ -n "$(tx_find "$r")" ]; then tx_tap "$r" >/dev/null 2>&1 && sleep 3; fi
 done
 echo "-- the first launch crashes: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -3 | tr '\n' '|' | head -c 300)]"

 echo '===== 1: the surface ====='
 tx_shot clicker-surface
 dump_fresh clicker-surface >/dev/null 2>&1 || true
 echo '-- the main screen nodes, with every height in dp:'
 tx_nodes clicker-surface

 echo '===== 2 and 6b: one saved script, so a row exists to look at and to press ====='
 if tx_tap '^\+$|إضافة|اضافة|جديد|Add|new'; then
 sleep 5
 tx_shot clicker-after-add
 dump_fresh clicker-after-add >/dev/null 2>&1 || true
 echo '-- after the add:'
 tx_nodes clicker-after-add
 for r in 'حفظ|Save|تم|^OK$'; do
 if [ -n "$(tx_find "$r")" ]; then tx_tap "$r" >/dev/null 2>&1 && sleep 4; fi
 done
 else
 echo '-- NOT MEASURED: no add control was on screen, so no saved row could be made'
 fi
 tx_shot clicker-rows
 dump_fresh clicker-rows >/dev/null 2>&1 || true
 echo '-- the saved scripts screen:'
 tx_nodes clicker-rows
 echo '-- the press dim itself cannot be proved from a still: a capture taken after the tap shows the row at rest'
 adb shell input tap 540 900 >/dev/null 2>&1 || true
 shot clicker-press
 pr_b64 clicker-press || true

 echo '===== 3: the settings list ====='
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 8
 if tx_tap 'إعدادات|settings|^Settings$'; then
 sleep 6
 tx_shot clicker-settings
 dump_fresh clicker-settings >/dev/null 2>&1 || true
 echo '-- the settings nodes:'
 tx_nodes clicker-settings
 else
 echo '-- NOT MEASURED: no settings control was on screen'
 fi

 echo '===== 5: the floating panel ====='
 svc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -oE "$pkg/[A-Za-z0-9_.]+Service" | sort -u | head -3 | tr '\n' ' ')
 echo "-- the services the package declares: [$svc]"
 for a in $svc; do
 adb shell settings put secure enabled_accessibility_services "$a" >/dev/null 2>&1 || true
 adb shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true
 sleep 2
 echo "-- the secure setting now reads: [$(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')]"
 break
 done
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 8
 if tx_tap 'ابدأ|بدء|Start|^▶$'; then
 sleep 5
 echo "-- the window on top after the start: $(pr_focus)"
 echo "-- the surfaces on screen: [$(adb shell dumpsys SurfaceFlinger --list 2>/dev/null | tr -d '\r' | grep -i "$pkg" | head -4 | tr '\n' ' ')]"
 tx_shot clicker-panel
 dump_fresh clicker-panel >/dev/null 2>&1 || true
 echo '-- the panel nodes:'
 tx_nodes clicker-panel
 else
 echo '-- NOT MEASURED: no start control was on screen, so the floating panel was not raised'
 fi

 echo '===== what this round captured ====='
 for l in clicker-first clicker-surface clicker-after-add clicker-rows clicker-press clicker-settings clicker-panel; do
 if [ -s "$dir/shots/$l.png" ]; then echo "-- $l: $(stat -c %s "$dir/shots/$l.png") bytes"; else echo "-- $l: NOT MEASURED, no picture was written"; fi
 done
 echo "-- every fatal line: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -5 | tr '\n' '|' | head -c 400)]"
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 return 0
}
