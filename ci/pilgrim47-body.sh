#!/usr/bin/env bash
# al-Nour pilgrims vc47 / 2.25, x86_64, unsigned as delivered. Not a Vudzy app: it keeps the
# business's dark green and gold, so nothing here is compared to the black ones.
#
# 1 the surface on every main screen: the dark green gradient, the warm glow, the grain
# 2 a pilgrim row: no card fill, one hairline under it inset 20dp, name 16 bold, meta 11, the
#   remaining balance in gold at the leading edge with the paid amount under it
# 3 the settings list: ten rows on the surface, no cards, no outlines, thin rules between them,
#   the switches gold when on
# 4 an empty state on any list that has one
# 5 the paper strip on a pilgrim row, which should read as a 2dp gold bar
# 6 first launch, and one record opened, so the database and its fields are shown to still be there
#
# The point of this build is the row separator: the contract's normal separator measures about 1:1
# against this green, so the builder moved the hairlines to a lighter rule. The log prints where the
# hairlines are and the pictures carry the colour; the contrast figure is measured afterwards from
# the pixels, not guessed here.

source "$(dirname "${BASH_SOURCE[0]}")/tex-lib.sh"

run_pilgrim47() {
 local line url sha size vc apk ins insha pkg dir=${OUT:-/tmp/ci} fg
 echo '===== al-Nour pilgrims vc47: the dark green surface, the rows and the separators ====='
 line=$(grep -m1 '^pilgrim|' ci/review-manifest.txt 2>/dev/null)
 [ -z "$line" ] && { echo '-- FAIL: no pilgrim line in the manifest'; return 1; }
 url=$(printf '%s' "$line" | cut -d'|' -f2); sha=$(printf '%s' "$line" | cut -d'|' -f3)
 size=$(printf '%s' "$line" | cut -d'|' -f4); vc=$(printf '%s' "$line" | cut -d'|' -f5)
 apk="$dir/pilgrim-delivered.apk"; ins="$dir/pilgrim-install.apk"
 tx_fetch pilgrim "$url" "$sha" "$size" "$apk" || return 1
 echo '===== the build is unsigned, so the harness signs it with a throwaway key to install it ====='
 tx_sign "$apk" "$ins" || return 1
 insha=$(sha256sum "$ins" | cut -d' ' -f1)
 pkg=$(tx_pkg "$ins"); echo "-- the package the APK declares: ${pkg:-none}"
 [ -z "$pkg" ] && { echo '-- FAIL: the APK declares no package name'; return 1; }
 tx_install pilgrim "$ins" "$pkg" "$vc" "$insha" || return 1
 tx_screen

 echo '===== 6a: first launch ====='
 adb logcat -b all -c >/dev/null 2>&1 || true
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 16
 fg=$(pr_focus); echo "-- the window after the first launch: $fg"
 tx_shot pilgrim-first
 echo '-- the first screen nodes:'
 tx_nodes pilgrim-first
 for r in 'Allow|السماح|موافق|حسناً|^OK$|Got it|تخطي|Skip|ليس الآن|Not now|إغلاق|تم'; do
 if [ -n "$(tx_find "$r")" ]; then tx_tap "$r" >/dev/null 2>&1 && sleep 3; fi
 done
 echo "-- the first launch crashes: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -3 | tr '\n' '|' | head -c 300)]"

 echo '===== 1: the surface on the main screen ====='
 tx_shot pilgrim-surface
 echo '-- the main screen nodes, with heights in dp:'
 tx_nodes pilgrim-surface

 echo '===== 2, 4 and 5: the pilgrim list, the empty state, and a row ====='
 if tx_tap 'المتعمرين|المعتمرين|الحجاج|المسافرين|القوائم|الأسماء|Pilgrims|Pilgrim|List'; then
 sleep 7
 tx_shot pilgrim-list
 echo '-- the list nodes:'
 tx_nodes pilgrim-list
 else
 echo '-- NOT MEASURED: no pilgrim list control was on screen, so the list, the empty state and the row were not opened'
 fi
 if tx_tap 'إضافة|اضافة|جديد|Add|new|^\+$'; then
 sleep 5
 echo '-- an add form opened; what it holds:'
 tx_shot pilgrim-add
 tx_nodes pilgrim-add
 for r in 'إلغاء|Cancel|رجوع'; do
 if [ -n "$(tx_find "$r")" ]; then tx_tap "$r" >/dev/null 2>&1 && sleep 3; fi
 done
 fi

 echo '===== 6b: one record opened ====='
 if tx_tap '^[^ ].{2,30}$'; then
 sleep 7
 tx_shot pilgrim-record
 echo '-- the record nodes:'
 tx_nodes pilgrim-record
 echo "-- the database files the app holds: [$(adb shell run-as "$pkg" ls -l databases 2>/dev/null | tr -d '\r' | tr '\n' ' ' | head -c 300)]"
 echo "-- the record screen crashes: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in |SQLite' | tail -3 | tr '\n' '|' | head -c 300)]"
 else
 echo '-- NOT MEASURED: no row could be tapped, so no record was opened'
 fi

 echo '===== 3: the settings list ====='
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 10
 if tx_tap 'الإعدادات|الاعدادات|إعدادات|Settings'; then
 sleep 7
 tx_shot pilgrim-settings
 echo '-- the settings nodes, with heights in dp:'
 tx_nodes pilgrim-settings
 echo "-- the switches and their state: [$(adb shell uiautomator dump /sdcard/pg.xml >/dev/null 2>&1; adb shell cat /sdcard/pg.xml 2>/dev/null | tr -d '\r' | grep -o 'class="android.widget.Switch"[^>]*checked="[a-z]*"' | head -12 | tr '\n' ' ')]"
 else
 echo '-- NOT MEASURED: no settings control was on screen'
 fi

 echo '===== what this round captured ====='
 for l in pilgrim-first pilgrim-surface pilgrim-list pilgrim-add pilgrim-record pilgrim-settings; do
 if [ -s "$dir/shots/$l.png" ]; then echo "-- $l: $(stat -c %s "$dir/shots/$l.png") bytes"; else echo "-- $l: NOT MEASURED, no picture was written"; fi
 done
 echo "-- every fatal line: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -5 | tr '\n' '|' | head -c 400)]"
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 return 0
}
