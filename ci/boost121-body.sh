#!/usr/bin/env bash
# Vudzy Boost vc121 / 2.7.9, the TEXTURE restyle, unsigned as the builder delivered it.
#
# 1 the surface on the main screen: the gradient, the warm glow, the grain, and whether the grain
# reads as grain or as flat black
# 2 the game row: 92dp, no fill, one hairline under it inset 20dp, title 16 bold, meta 11 in ink.4,
# and no gold marker on it
# 3 the app lists: rows at 72dp, two lines, a hairline under each, the control on the right edge
# 4 the settings groups: no cards, no outlines, a thin rule.section line, the chips as gold pills
# 5 the bar: 80dp, two slots, icons drawn in code, the label at 52dp, a gold pill behind the selection
# 6 first launch, to be sure nothing throws
#
# The emulator carries no game, so Boost draws no game row: this round installs four empty APKs that
# only carry a game's package name (eFootball, FIFA, PUBG, Minecraft) so the detector has something
# to find. They are built on the runner from a manifest with aapt2 and signed with the same
# throwaway key as the build under test. No app source, nothing of ours, nothing published.
#
# Every screen is dumped through tx_dump, which retries and says why when it fails: a tap is never
# aimed at a node read from an older screen. A still cannot prove a motion timing, and this file
# never pretends it can.

source "$(dirname "${BASH_SOURCE[0]}")/tex-lib.sh"

bz_band() { # $1 = dump label, $2 = low px, $3 = high px: every node whose height falls in that band
 python3 - "${OUT:-/tmp/ci}/ui/$1.xml" "${TX_DENS:-2.625}" "$2" "$3" <<'PYB'
import sys, re, xml.etree.ElementTree as ET
D = float(sys.argv[2]); lo = int(sys.argv[3]); hi = int(sys.argv[4])
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('   dump unreadable: %s' % sys.argv[1]); raise SystemExit(0)
rows = []
for n in root.iter('node'):
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m:
        continue
    l, tp, r, b = [int(v) for v in m.groups()]
    h = b - tp
    if h < lo or h > hi:
        continue
    lab = ((n.get('text') or '').strip() or (n.get('content-desc') or '').strip())
    rows.append((tp, l, '   %s |%d,%d,%d,%d| h=%dpx=%.1fdp %s' % (
        lab[:60] or '(no label)', l, tp, r, b, h, h / D, 'C' if n.get('clickable') == 'true' else '-')))
for _, _, line in sorted(rows):
    print(line)
PYB
}

bz_decoys() { # install empty APKs that carry a game's package name, so the game row has a game
 local aj aapt bt ks=/tmp/ci/harness.keystore d=/tmp/ci/decoy pkg
 mkdir -p "$d"
 aj=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/platforms/*/android.jar 2>/dev/null | sort -V | tail -1)
 aapt=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -1)
 bt=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
 if [ -z "$aj" ] || [ -z "$aapt" ] || [ -z "$bt" ]; then
  echo '-- NOT MEASURED: no android.jar, aapt2 or apksigner on the runner, so no decoy game could be built and Boost has nothing to detect'
  return 1
 fi
 for pkg in com.konami.pesam com.ea.gp.fifamobile com.tencent.ig com.mojang.minecraftpe; do
  cat > "$d/AndroidManifest.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="$pkg" android:versionCode="1" android:versionName="1.0">
  <uses-sdk android:minSdkVersion="21" android:targetSdkVersion="33" />
  <application android:label="$pkg" android:appCategory="game">
    <activity android:name=".Main" android:exported="true">
      <intent-filter>
        <action android:name="android.intent.action.MAIN" />
        <category android:name="android.intent.category.LAUNCHER" />
      </intent-filter>
    </activity>
  </application>
</manifest>
XML
  echo "-- decoy $pkg link: [$("$aapt" link -o "$d/$pkg-raw.apk" --manifest "$d/AndroidManifest.xml" -I "$aj" 2>&1 | tr -d '\r' | tail -1)]"
  echo "-- decoy $pkg sign: [$("$bt" sign --ks "$ks" --ks-pass pass:android --key-pass pass:android --out "$d/$pkg.apk" "$d/$pkg-raw.apk" 2>&1 | tr -d '\r' | tail -1)]"
  echo "-- decoy $pkg install: $(adb install -r "$d/$pkg.apk" 2>&1 | tr -d '\r' | tail -1)"
 done
 echo "-- the packages that carry a game name now: [$(adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -aE 'konami|fifamobile|tencent|minecraft' | tr '\n' ' ')]"
}

run_boost121() {
 local line url sha size vc apk ins insha pkg dir=${OUT:-/tmp/ci} fg l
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

 echo '===== the version line: is the number in brackets the app own string ====='
 aapt2_=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -1)
 echo "-- strings in the APK that build a version line: [$("$aapt2_" dump strings "$ins" 2>/dev/null | tr -d '\r' | grep -aE '\(%|%[0-9]?\$?[ds]|version' | head -12 | tr '\n' '|' | head -c 600)]"

 echo '===== the decoy games, so the game row has something to draw ====='
 bz_decoys || echo '-- the decoy step did not run; the game row will be missing and will be reported as NOT MEASURED'

 echo '===== 6: first launch ====='
 adb logcat -b all -c >/dev/null 2>&1 || true
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 16
 fg=$(pr_focus); echo "-- the window after the first launch: $fg"
 if tx_dump boost-launch; then
  echo '-- the screen the first launch landed on:'
  tx_nodes boost-launch
  for r in 'Allow|السماح|موافق|حسناً|Got it|تخطي|Skip|ليس الآن|Not now'; do
   if [ -n "$(tx_find "$r")" ]; then tx_tap "$r" >/dev/null 2>&1 && sleep 4; fi
  done
 else
  echo '-- the first screen could not be dumped; nothing on it is measured'
 fi
 tx_shot boost-first
 echo '-- the first screen nodes, with heights in dp:'
 tx_nodes boost-first
 echo "-- the first launch crashes: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -3 | tr '\n' '|' | head -c 300)]"

 echo '===== 1: the surface ====='
 tx_shot boost-surface
 echo '-- every node in the 76 to 100 dp band, which is where a 92dp row would sit:'
 bz_band boost-surface 200 262
 echo '-- the whole screen, with heights in dp:'
 tx_nodes boost-surface

 echo '===== 2: the game row ====='
 adb shell input swipe 540 1200 540 800 400 >/dev/null 2>&1 || true
 sleep 3
 tx_shot boost-gamerow
 echo '-- every node in the 76 to 100 dp band after the scroll:'
 bz_band boost-gamerow 200 262
 echo '-- the whole screen after the scroll:'
 tx_nodes boost-gamerow

 echo '===== 3: the app lists ====='
 if tx_tap '^التطبيقات$|تطبيقات|apps'; then
  sleep 7
  tx_shot boost-apps
  echo '-- every node in the 57 to 80 dp band, which is where a 72dp row would sit:'
  bz_band boost-apps 150 210
  echo '-- the app list nodes:'
  tx_nodes boost-apps
 else
  echo '-- NOT MEASURED: the apps slot was not on screen, so the app lists were not opened'
 fi

 echo '===== 4: the settings groups ====='
 if tx_tap 'إعدادات|settings'; then
  sleep 7
  tx_shot boost-settings
  echo '-- the settings nodes:'
  tx_nodes boost-settings
 else
  echo '-- NOT MEASURED: no settings control was on screen'
 fi

 echo '===== 5: the bar ====='
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 12
 tx_shot boost-bar
 echo '-- the bar labels and the bar container, in px and dp:'
 tx_bar boost-bar 'التطبيقات' 'الرئيسية'
 echo '-- every node in the bottom 260px:'
 tx_bottom boost-bar

 echo '===== what this round captured ====='
 for l in boost-launch boost-first boost-surface boost-gamerow boost-apps boost-settings boost-bar; do
  if [ -s "$dir/shots/$l.png" ]; then echo "-- $l: $(stat -c %s "$dir/shots/$l.png") bytes"; else echo "-- $l: NOT MEASURED, no picture was written"; fi
  if [ -s "$dir/ui/$l.xml" ]; then echo "   dump $l: $(stat -c %s "$dir/ui/$l.xml") bytes"; else echo "   dump $l: NOT MEASURED"; fi
 done
 echo "-- every fatal line: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -5 | tr '\n' '|' | head -c 400)]"
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 return 0
}
