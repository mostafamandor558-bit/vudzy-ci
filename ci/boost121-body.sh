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
# The emulator carries no game, so Boost draws no game row: this round builds four empty APKs that
# carry nothing but a game's package name (eFootball, FIFA, PUBG, Minecraft) and installs them, so
# the detector has something to find. Built on the runner with aapt2, signed with the same throwaway
# key as the build under test. No app source, nothing of ours, nothing published.
#
# The battery-optimisation dialog is pre-answered with the deviceidle whitelist so the first screen
# is the app, and if any system dialog still gets in front, only a short exact button label is
# tapped: a long paragraph that merely contains the word "Allow" is never a tap target.
#
# Every screen is dumped through tx_dump, which retries and says why when it fails, and every
# capture checks the window in front before it claims a measurement. A still cannot prove a motion
# timing, and this file never pretends it can.

source "$(dirname "${BASH_SOURCE[0]}")/tex-lib.sh"

bz_exact() { # $1 = anchored regex over the WHOLE label: tap coordinates of the clickable match
 tx_dump __find >/dev/null 2>&1 || return 0
 python3 - "${OUT:-/tmp/ci}/ui/__find.xml" "$1" <<'PYE'
import sys, re, xml.etree.ElementTree as ET
pat = re.compile(sys.argv[2], re.I)
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
c = []
for n in root.iter('node'):
    lab = ((n.get('text') or '').strip() or (n.get('content-desc') or '').strip())
    if not lab or len(lab) > 30 or n.get('clickable') != 'true':
        continue
    if not pat.fullmatch(lab):
        continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
    if not m:
        continue
    l, tp, r, b = [int(v) for v in m.groups()]
    c.append((tp, l, (l + r) // 2, (tp + b) // 2, lab))
if not c:
    raise SystemExit(0)
c.sort()
print('%d|%d|%s' % (c[0][2], c[0][3], c[0][4]))
PYE
}

bz_tap_exact() { # $1 = anchored regex: tap the first clickable node whose whole label matches
 local hit x y lab
 hit=$(bz_exact "$1")
 [ -z "$hit" ] && return 1
 x=$(printf '%s' "$hit" | cut -d'|' -f1); y=$(printf '%s' "$hit" | cut -d'|' -f2); lab=$(printf '%s' "$hit" | cut -d'|' -f3)
 echo "-- tap ($x,$y) «$lab»"
 adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
 return 0
}

bz_dialog() { # clear a system dialog that got in front of the app, and say what is left
 local i=0 hit x y lab
 while [ "$i" -lt 4 ]; do
  if ! tx_dump bz-dialog >/dev/null 2>&1; then echo '-- the screen could not be dumped while clearing a dialog'; return 1; fi
  if ! grep -qa 'Let app always run in background\|Allow from this source\|Allow Vudzy Boost\|أثناء استخدام التطبيق' "${OUT:-/tmp/ci}/ui/bz-dialog.xml" 2>/dev/null; then
   [ "$i" -gt 0 ] && echo "-- the dialog is gone after $i answer(s)"
   return 0
  fi
  hit=$(bz_exact 'Allow|السماح|While using the app|أثناء استخدام التطبيق|OK')
  if [ -z "$hit" ]; then
   echo '-- a system dialog is in front and no short allow button is on it:'
   tx_nodes bz-dialog
   return 1
  fi
  x=$(printf '%s' "$hit" | cut -d'|' -f1); y=$(printf '%s' "$hit" | cut -d'|' -f2); lab=$(printf '%s' "$hit" | cut -d'|' -f3)
  echo "-- answering the system dialog: tap ($x,$y) «$lab»"
  adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
  sleep 3
  i=$((i + 1))
 done
 return 0
}

bz_intro() { # the app's own first-run dialog: answer it, then say what the screen holds now
 local i=0 hit x y lab
 while [ "$i" -lt 3 ]; do
  tx_dump bz-intro >/dev/null 2>&1 || return 1
  hit=$(bz_exact 'موافق|متابعة|التالي|ابدأ|حسناً|Agree|Continue|Next|Got it')
  if [ -z "$hit" ]; then
   [ "$i" -gt 0 ] && echo "-- the app's own first-run dialog is gone after $i answer(s)"
   return 0
  fi
  x=$(printf '%s' "$hit" | cut -d'|' -f1); y=$(printf '%s' "$hit" | cut -d'|' -f2); lab=$(printf '%s' "$hit" | cut -d'|' -f3)
  echo "-- answering the app's own dialog: tap ($x,$y) «$lab»"
  adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
  sleep 4
  i=$((i + 1))
 done
 return 0
}

bz_apptext() { # $1 = dump label: does this dump hold the app's own text, or something else
 local n
 n=$(grep -c 'Vudzy Boost\|الرئيسية\|التطبيقات\|شارك التطبيق' "${OUT:-/tmp/ci}/ui/$1.xml" 2>/dev/null || true)
 echo "-- [$1] nodes that carry the app's own text: ${n:-0}"
 [ "${n:-0}" -gt 0 ] || echo "-- [$1] WARNING: this dump does not hold the app's own text, so its node bounds are not the app's screen"
}

bz_in_front() { # $1 = the package: is it the app in front, or a system screen
 case "$(pr_focus)" in
 *"$1"*) return 0 ;;
 *) return 1 ;;
 esac
}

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
 local aj aapt bt ks=/tmp/ci/harness.keystore d=/tmp/ci/decoy pkg out rc
 mkdir -p "$d"
 aj=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/platforms/*/android.jar 2>/dev/null | sort -V | tail -1)
 aapt=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -1)
 bt=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
 echo "-- tools: android.jar=[${aj:-none}] aapt2=[${aapt:-none}] apksigner=[${bt:-none}] keystore=[$(stat -c %s "$ks" 2>/dev/null || echo none)]"
 if [ -z "$aj" ] || [ -z "$aapt" ] || [ -z "$bt" ]; then
  echo '-- NOT MEASURED: no android.jar, aapt2 or apksigner on the runner, so no decoy game could be built and Boost has nothing to detect'
  return 1
 fi
 for pkg in com.konami.pesam com.ea.gp.fifamobile com.tencent.ig com.mojang.minecraftpe; do
  cat > "$d/AndroidManifest.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="$pkg" android:versionCode="1" android:versionName="1.0">
  <uses-sdk android:minSdkVersion="21" android:targetSdkVersion="33" />
  <application android:label="$pkg" android:appCategory="game" android:hasCode="false">
    <activity android:name=".Main" android:exported="true">
      <intent-filter>
        <action android:name="android.intent.action.MAIN" />
        <category android:name="android.intent.category.LAUNCHER" />
      </intent-filter>
    </activity>
  </application>
</manifest>
XML
  out=$("$aapt" link -o "$d/$pkg-raw.apk" --manifest "$d/AndroidManifest.xml" -I "$aj" 2>&1 | tr -d '\r' | tr '\n' ' '); rc=$?
  echo "-- decoy $pkg link rc=$rc raw=$(stat -c %s "$d/$pkg-raw.apk" 2>/dev/null || echo none) out=[${out}]"
  out=$("$bt" sign --ks "$ks" --ks-pass pass:android --key-pass pass:android --out "$d/$pkg.apk" "$d/$pkg-raw.apk" 2>&1 | tr -d '\r' | tr '\n' ' '); rc=$?
  echo "-- decoy $pkg sign rc=$rc apk=$(stat -c %s "$d/$pkg.apk" 2>/dev/null || echo none) out=[${out}]"
  out=$(adb install -r "$d/$pkg.apk" 2>&1 | tr -d '\r' | tr '\n' ' ')
  echo "-- decoy $pkg install out=[${out}]"
 done
 echo "-- the packages that carry a game name now: [$(adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -aE 'konami|fifamobile|tencent|minecraft' | tr '\n' ' ')]"
}

run_boost121() {
 local line url sha size vc apk ins insha pkg dir=${OUT:-/tmp/ci}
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

 echo '===== the battery-optimisation dialog is pre-answered, so the first screen is the app ====='
 echo "-- deviceidle whitelist: [$(adb shell dumpsys deviceidle whitelist "+$pkg" 2>&1 | tr -d '\r' | tail -2 | tr '\n' ' ')]"
 echo "-- RUN_IN_BACKGROUND appop: [$(adb shell cmd appops set "$pkg" RUN_IN_BACKGROUND allow 2>&1 | tr -d '\r' | tail -1)]"

 echo '===== the version line: is the number in brackets the app own string ====='
 aapt2_=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -1)
 echo "-- strings that pair a number with a name: [$("$aapt2_" dump strings "$ins" 2>/dev/null | tr -d '\r' | grep -aE '\(%[0-9]*\$?[ds]|%[0-9]\$d|\(v?%s\)' | head -8 | tr '\n' '|' | head -c 500)]"

 echo '===== the decoy games, so the game row has something to draw ====='
 bz_decoys || echo '-- the decoy step did not run; a missing game row will be reported as NOT MEASURED'

 echo '===== 6: first launch ====='
 adb logcat -b all -c >/dev/null 2>&1 || true
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 14
 echo "-- the window after the first launch: $(pr_focus)"
 bz_dialog || true
 bz_intro || true
 echo '===== the update alarm this build registers ====='
 tx_alarm "$pkg" || true
 tx_shot boost-first
 bz_apptext boost-first
 echo '-- the first screen nodes, with heights in dp:'
 tx_nodes boost-first
 echo "-- the first launch crashes: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -3 | tr '\n' '|' | head -c 300)]"

 echo '===== 1: the surface ====='
 if bz_in_front "$pkg"; then
  tx_shot boost-surface
 bz_apptext boost-surface
  echo '-- every node in the 76 to 100 dp band, which is where a 92dp row would sit:'
  bz_band boost-surface 200 262
  echo '-- the whole screen, with heights in dp:'
  tx_nodes boost-surface
 else
  echo "-- NOT MEASURED: the app is not in front, this is [$(pr_focus)]"
  tx_shot boost-surface
  tx_nodes boost-surface
 fi

 echo '===== 2: the game row ====='
 adb shell input swipe 540 1200 540 800 400 >/dev/null 2>&1 || true
 sleep 3
 tx_shot boost-gamerow
 bz_apptext boost-gamerow
 echo '-- every node in the 76 to 100 dp band after the scroll:'
 bz_band boost-gamerow 200 262
 echo '-- the whole screen after the scroll:'
 tx_nodes boost-gamerow

 echo '===== 3: the app lists ====='
 if bz_tap_exact 'التطبيقات|Apps'; then
  sleep 7
  tx_shot boost-apps
  bz_apptext boost-apps
  echo "-- the window now: $(pr_focus)"
  echo '-- every node in the 57 to 80 dp band, which is where a 72dp row would sit:'
  bz_band boost-apps 150 210
  echo '-- the app list nodes:'
  tx_nodes boost-apps
 else
  echo '-- NOT MEASURED: no clickable node is labelled exactly التطبيقات or Apps, so the app lists were not opened'
 fi

 echo '===== 4: the settings groups ====='
 if bz_tap_exact 'الإعدادات|إعدادات|Settings'; then
  sleep 7
  tx_shot boost-settings
  bz_apptext boost-settings
  echo '-- the settings nodes:'
  tx_nodes boost-settings
 elif bz_tap_exact 'إعدادات الـVPN|إعدادات VPN'; then
  sleep 7
  tx_shot boost-settings
  echo '-- the chip opened this, and its nodes are:'
  tx_nodes boost-settings
 else
  echo '-- NOT MEASURED: no settings control carries a short exact label on this screen'
 fi

 echo '===== 5: the bar ====='
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 12
 bz_dialog || true
 tx_shot boost-bar
 bz_apptext boost-bar
 echo "-- the window now: $(pr_focus)"
 echo '-- the bar labels and the bar container, in px and dp:'
 tx_bar boost-bar 'التطبيقات' 'الرئيسية'
 echo '-- every node in the bottom 260px:'
 tx_bottom boost-bar

 echo '===== what this round captured ====='
 for l in boost-first boost-surface boost-gamerow boost-apps boost-settings boost-bar; do
  if [ -s "$dir/shots/$l.png" ]; then echo "-- $l: $(stat -c %s "$dir/shots/$l.png") bytes"; else echo "-- $l: NOT MEASURED, no picture was written"; fi
  if [ -s "$dir/ui/$l.xml" ]; then echo "   dump $l: $(stat -c %s "$dir/ui/$l.xml") bytes"; else echo "   dump $l: NOT MEASURED"; fi
 done
 echo "-- every fatal line: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -5 | tr '\n' '|' | head -c 400)]"
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 return 0
}
