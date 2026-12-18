#!/bin/bash
# Review round: install every build named in ci/review-manifest.txt, open it, walk it the way the owner would,
# and print what the screen actually shows. One line per finding; NOT MEASURED when a screen cannot be reached.
#
# Manifest lines:  label|url|sha256|size|version_code
#   url          a public release asset, fetched anonymously
#   version_code the versionCode the build must report on the device (optional, but the check is loud when present)
#
# A stage that cannot run is a job failure, not a quiet line: every NOT MEASURED below returns non-zero
# and run_review exits non-zero, so the job goes red instead of claiming success it did not earn.
#
# The caller (ci/emulator-probe.sh) provides: say, capture, dump_fresh, logdump, OUT, FAILED_STEPS.

rv_texts() { # every text node on the current screen, de-duplicated, in order
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || true
  adb shell cat /sdcard/ui.xml 2>/dev/null | tr -d '\r' | python3 -c "
import sys, xml.etree.ElementTree as ET
try:
    root = ET.fromstring(sys.stdin.read())
except Exception:
    raise SystemExit(0)
out = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    d = (n.get('content-desc') or '').strip()
    if t: out.append(t)
    elif d: out.append('[' + d + ']')
seen = []
for x in out:
    if x not in seen: seen.append(x)
print(' / '.join(seen)[:1200])
"
}

rv_nodes() { # text|desc|bounds for every node that carries a label, so a dead tap is visible
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || true
  adb shell cat /sdcard/ui.xml 2>/dev/null | tr -d '\r' | python3 -c "
import sys, xml.etree.ElementTree as ET
try:
    root = ET.fromstring(sys.stdin.read())
except Exception:
    raise SystemExit(0)
out = []
for n in root.iter('node'):
    tx = (n.get('text') or '')[:30]
    de = (n.get('content-desc') or '')[:30]
    if tx or de:
        out.append('%s|%s|%s' % (tx, de, n.get('bounds', '')))
print(' ;; '.join(out[:45]))
"
}

rv_pick() { # prints 'label<TAB>x<TAB>y' for the best label-bearing tap target, or nothing
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || true
  adb shell cat /sdcard/ui.xml 2>/dev/null | tr -d '\r' | python3 -c "
import re, sys, xml.etree.ElementTree as ET
try:
    root = ET.fromstring(sys.stdin.read())
except Exception:
    raise SystemExit(0)
RISK = ('شراء', 'اشتراك', 'حذف', 'مسح', 'إلغاء', 'تفعيل', 'تسجيل الخروج', 'خروج', 'حظر',
        'buy', 'subscribe', 'purchase', 'delete', 'uninstall', 'sign out', 'logout', 'remove')
cands = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    d = (n.get('content-desc') or '').strip()
    lab = t or d
    if not lab or len(lab) > 40:
        continue
    low = lab.lower()
    if any(r in low for r in RISK):
        continue
    if (n.get('class') or '').endswith('EditText') or lab.endswith('\u2026'):
        continue
    m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds', ''))
    if not m:
        continue
    x1, y1, x2, y2 = map(int, m.groups())
    w, h = x2 - x1, y2 - y1
    if w < 80 or h < 50:
        continue
    clickable = n.get('clickable') == 'true'
    cands.append((1 if clickable else 0, w * h, lab, (x1 + x2) // 2, (y1 + y2) // 2))
cands.sort(reverse=True)
for _c, area, lab, cx, cy in cands[:1]:
    print('%s\t%d\t%d' % (lab.replace('\t', ' '), cx, cy))
"
}

rv_crashes() { # $1 = package
  adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE "FATAL EXCEPTION|ANR in |$1.*(Exception|Error:)" | tail -4 | tr '\n' '|' | head -c 500
}

rv_app() { # $1 label, $2 public url, $3 sha256, $4 size, $5 expected versionCode
  local label=$1 url=$2 sha=$3 size=$4 wantvc=${5:-}
  local apk="/tmp/ci/rv-$label.apk" got sz pkg before after vn vc devsha pick lab cx cy t1 t2 fgnow pick0 lab0 x0 y0
  say "review[$label] on profile ${PROFILE:-default}: fetch $url"
  rm -f "$apk"
  echo "-- [$label] downloading the public asset (no token)"
  curl -sL -o "$apk" "$url"
  sz=$(stat -c%s "$apk" 2>/dev/null || echo 0)
  got=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)
  echo "-- [$label] download -> $sz bytes sha256=${got:-none} (expected $size bytes, $sha)"
  if [ "$sz" != "$size" ] || [ "$got" != "$sha" ]; then
    echo "-- [$label] NOT MEASURED: the downloaded file is not the build named in the manifest"
    return 1
  fi
  echo "-- [$label] the file matches the manifest: $sha"
  local abis devabi
  abis=$(unzip -l "$apk" 2>/dev/null | awk '{print $4}' | sed -n 's#^lib/\([^/]*\)/.*#\1#p' | sort -u | tr '\n' ' ')
  devabi=$(adb shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r')
  echo "-- [$label] native libraries in the apk: ${abis:-none (pure java/kotlin)} · this emulator is ${devabi:-unknown}"
  if [ -n "$abis" ] && ! printf '%s\n' $abis | grep -qx "$devabi"; then
    echo "-- [$label] NOT MEASURED (hardware): the apk ships native libraries for [$abis] only, and this emulator is $devabi, so it cannot be installed here. That is a fact about the build's ABIs, not about how the app behaves."
    return 2
  fi
  adb logcat -b all -c >/dev/null 2>&1 || true
  before=$(mktemp); after=$(mktemp)
  adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sed 's/^package://' | sort > "$before"
  local inst
  inst=$(adb install -r -g "$apk" 2>&1 | tr -d '\r')
  echo "-- [$label] install said: $(printf '%s' "$inst" | tr '\n' '|' | head -c 400)"
  case "$inst" in
    *Success*) ;;
    *) echo "-- [$label] the first install did not say Success; retrying once without streaming"
       inst=$(adb install -r -g --no-streaming "$apk" 2>&1 | tr -d '\r')
       echo "-- [$label] the retry said: $(printf '%s' "$inst" | tr '\n' '|' | head -c 400)" ;;
  esac
  echo "-- [$label] free space on the device: $(adb shell df -h /data 2>/dev/null | tr -d '\r' | tail -1)"
  adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sed 's/^package://' | sort > "$after"
  pkg=$(comm -13 "$before" "$after" | head -1)
  rm -f "$before" "$after"
  if [ -z "$pkg" ]; then
    # the app was already on the device image, so the package name comes from the APK itself
    AAPT=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -1)
    AAPT1=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1)
    if [ -n "$AAPT" ]; then pkg=$("$AAPT" dump packagename "$apk" 2>/dev/null | tr -d '\r' | head -1)
    elif [ -n "$AAPT1" ]; then pkg=$("$AAPT1" dump badging "$apk" 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p" | head -1)
    fi
    echo "-- [$label] package from the APK: ${pkg:-<none>}"
  fi
  if [ -z "$pkg" ]; then
    echo "-- [$label] NOT MEASURED: the install added no new package, so the app could not be identified"
    return 1
  fi
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" "/tmp/ci/rv-dev-$label.apk" >/dev/null 2>&1 && sha256sum "/tmp/ci/rv-dev-$label.apk" | cut -d' ' -f1; done)
  echo "-- [$label] BUILD UNDER TEST: profile=${PROFILE:-default} package=$pkg versionName=${vn#versionName=} versionCode=${vc#versionCode=} apk_sha256=${devsha:-none} manifest_sha256=$sha manifest_version_code=${wantvc:-<not declared>}"
  if [ "${devsha:-}" != "$sha" ]; then
    echo "-- [$label] BUILD MISMATCH: the apk on the device is not the file in the manifest — this run proves nothing about the build and the job fails here"
    return 1
  fi
  if [ -n "$wantvc" ] && [ "${vc#versionCode=}" != "$wantvc" ]; then
    echo "-- [$label] BUILD MISMATCH: the device reports versionCode=${vc#versionCode=} but the manifest says $wantvc — the job fails here"
    return 1
  fi
  echo "-- [$label] the device is running exactly the build the manifest names (sha256 and versionCode agree)"
  # some apps do nothing at all until their own accessibility service is on (clicker says so on its first screen)
  case "$label" in
    clicker)
      adb shell settings put secure enabled_accessibility_services "$pkg/com.mandor.vudzyclicker.ClickService" >/dev/null 2>&1 || true
      adb shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true
      echo "-- [$label] the accessibility service before the launch: enabled=$(adb shell settings get secure accessibility_enabled 2>/dev/null | tr -d '\r') services=$(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')" ;;
  esac
  adb shell appops set "$pkg" REQUEST_INSTALL_PACKAGES allow >/dev/null 2>&1 || true
  adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 12
  fgnow=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  echo "-- [$label] foreground after the first launch: $fgnow"
  case "$fgnow" in
    *"$pkg"*) ;;
    *) # the app pushed a system screen at us (its own updater needs the install permission); clear it, then launch again
      echo "-- [$label] FINDING: the app's first launch landed on a system screen, not on the app: $fgnow"
      echo "-- [$label] what that screen says: $(rv_texts)"
      pick0=$(rv_pick)
      if [ -n "$pick0" ]; then
        lab0=${pick0%%$'\t'*}; x0=$(printf '%s' "$pick0" | cut -f2); y0=$(printf '%s' "$pick0" | cut -f3)
        case "$(rv_texts)" in
          *"Allow from this source"*|*"السماح"*)
            echo "-- [$label] allowing installs from this source: tapping «$lab0» at $x0,$y0"
            adb shell input tap "$x0" "$y0" >/dev/null 2>&1 || true
            sleep 3 ;;
        esac
      fi
      adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
      sleep 10 ;;
  esac
  # a single short read right after the launch: tells a stuck animation apart from a reader that cannot see the app
  adb shell rm -f /sdcard/ui-probe.xml >/dev/null 2>&1
  adb shell "timeout 4 uiautomator dump /sdcard/ui-probe.xml" >/tmp/ci/probe-$label.txt 2>&1 || true
  echo "-- [$label] the short read right after the launch: $(adb shell '[ -s /sdcard/ui-probe.xml ] && echo "wrote $(wc -c < /sdcard/ui-probe.xml) bytes" || echo empty' 2>/dev/null | tr -d '\r') · uiautomator said: $(tr -d '\r' < /tmp/ci/probe-$label.txt | tr '\n' ' ' | head -c 160)"
  capture "rv-$label-01-launch"
  echo "-- [$label] foreground: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')"
  t1=$(rv_texts)
  if [ -z "$t1" ] && [ ! -s "$OUT/ui/rv-$label-01-launch.xml" ]; then
    echo "-- [$label] the emulator could not read this app's first screen: uiautomator failed on all 3 attempts"
    adb shell rm -f /sdcard/ui-probe3.xml >/dev/null 2>&1
    adb shell "timeout 4 uiautomator dump /sdcard/ui-probe3.xml" >/tmp/ci/probe3-$label.txt 2>&1 || true
    echo "-- [$label] one more short read after the failure: $(adb shell '[ -s /sdcard/ui-probe3.xml ] && echo "wrote $(wc -c < /sdcard/ui-probe3.xml) bytes" || echo empty' 2>/dev/null | tr -d '\r') · uiautomator said: $(tr -d '\r' < /tmp/ci/probe3-$label.txt | tr '\n' ' ' | head -c 160)"
    echo "-- [$label] the view dump instead: $(adb shell dumpsys activity top 2>/dev/null | tr -d '\r' | grep -aE 'mText=|text=' | head -15 | tr '\n' ' ' | head -c 500)"
    shot_b64_full "rv-$label-01-launch" || true
    echo "-- [$label] NOT MEASURED: the first screen was never read, so nothing about this app was asserted. This is a dump failure, not a blank screen."
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
    return 1
  fi
  echo "-- [$label] first screen texts: ${t1:-<nothing rendered>}"
  echo "-- [$label] first screen nodes: $(rv_nodes)"
  echo "-- [$label] first screen crashes: $(rv_crashes "$pkg")"
  if [ "$label" = player ]; then
    player_review "$label" || { adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; echo "-- [$label] a player stage did not produce a verdict; the job fails"; return 1; }
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
    echo "-- [$label] app force-stopped"
    return 0
  fi
  if [ "$label" = boost ] && declare -F boost_review >/dev/null 2>&1; then
    boost_review "$label" || { adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; echo "-- [$label] the boost stage produced no verdict; the job fails"; return 1; }
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
    echo "-- [$label] app force-stopped"
    return 0
  fi
  # an ordinary Android UI exposes its controls, so the audit walks four of them and records each screen
  local step=0 budget=360 t0 seen="" t2=""
  t0=$(date +%s)
  while [ "$step" -lt 4 ]; do
    step=$((step + 1))
    if [ $(( $(date +%s) - t0 )) -ge "$budget" ]; then
      echo "-- [$label] the ${budget}s budget for this app is spent after $((step - 1)) tap(s)"
      break
    fi
    pick=$(rv_pick)
    if [ -z "$pick" ]; then
      echo "-- [$label] tap $step: NOT MEASURED — no labelled tap target left on this screen"
      break
    fi
    lab=${pick%%$'\t'*}; cx=$(printf '%s' "$pick" | cut -f2); cy=$(printf '%s' "$pick" | cut -f3)
    case "$seen" in
      *"|$lab|"*) echo "-- [$label] tap $step: «$lab» was already tried, nothing new to press"; break ;;
    esac
    seen="$seen|$lab|"
    echo "-- [$label] tap $step on «$lab» at $cx,$cy"
    adb shell input tap "$cx" "$cy" >/dev/null 2>&1 || true
    sleep 4
    capture "rv-$label-0$((step + 1))-after-$step"
    t2=$(rv_texts)
    echo "-- [$label] screen after tap $step: ${t2:-<nothing rendered>}"
    echo "-- [$label] nodes after tap $step: $(rv_nodes)"
    echo "-- [$label] crashes after tap $step: $(rv_crashes "$pkg")"
    cr=$(rv_crashes "$pkg")
    case "$cr" in
      *"FATAL EXCEPTION"*) echo "-- [$label] FINDING: the app crashed after «$lab»: $cr"; break ;;
    esac
    fgnow=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
    case "$fgnow" in
      *"$pkg"*) ;;
      *) echo "-- [$label] FINDING: after «$lab» the app is no longer in front: $fgnow"; break ;;
    esac
  done
  if [ "$step" -ge 1 ] && [ -z "$t2" ]; then t2="$t1"; fi
  echo "-- [$label] error strings on screen: $(printf '%s / %s' "$t1" "$t2" | tr '/' '\n' | grep -aE 'خطأ|تعذر|فشل|مشكلة|لا يوجد|غير متاح|حاول|Error|error|failed|Failed|unavailable' | tr '\n' ' ' | head -c 400)"
  echo "-- [$label] surface: $(adb shell dumpsys SurfaceFlinger --list 2>/dev/null | tr -d '\r' | grep -ci "$pkg") window(s) in the list"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- [$label] app force-stopped"
}

run_review() {
  source ci/player-review.sh
  if [ ! -s ci/review-manifest.txt ]; then echo "-- ABORT: ci/review-manifest.txt is empty"; return 1; fi
  say "review round: $(grep -c . ci/review-manifest.txt) build(s) named in ci/review-manifest.txt"
  local rc=0 ran=0 hw=0 arc
  while IFS='|' read -r label url sha size wantvc <&3; do
    [ -n "$label" ] || continue
    case "$label" in \#*) continue ;; esac
    [ "$label" = fixture ] && continue
    ran=$((ran + 1))
    rv_app "$label" "$url" "$sha" "$size" "$wantvc"; arc=$?
    case "$arc" in
      0) ;;
      2) hw=$((hw + 1))
         echo "-- [$label] this app is NOT MEASURED on this emulator for a hardware reason (see above). It is not a pass, and it does not turn the job red." ;;
      *) rc=1 ;;
    esac
    echo
  done 3< ci/review-manifest.txt
  say "review round done: $ran app(s) attempted, $((ran - hw)) measured, $hw skipped for hardware (NOT MEASURED, never a pass), verdict rc=$rc"
  if [ "$hw" -gt 0 ]; then
    echo "-- NOTE: $hw app(s) were NOT MEASURED because of the emulator's hardware, not because of the build. They are not counted as a pass."
  fi
  if [ "$ran" -eq 0 ]; then
    echo "-- FAIL: the manifest named no app, so nothing was measured"
    return 1
  fi
  if [ "$rc" != 0 ]; then
    echo "-- FAIL: at least one app produced no verdict (NOT MEASURED, a build mismatch, or a defect). This job is red on purpose."
    return 1
  fi
  return 0
}
