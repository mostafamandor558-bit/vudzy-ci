#!/bin/bash
# Review round: install every build named in ci/review-manifest.txt, open it, walk it the way the owner would,
# and print what the screen actually shows. One line per finding; NOT MEASURED when a screen cannot be reached.
#
# Manifest lines:  label|url|sha256|size   (url = a public release asset, fetched anonymously)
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

rv_app() { # $1 label, $2 public url, $3 sha256, $4 size
  local label=$1 url=$2 sha=$3 size=$4
  local apk="/tmp/ci/rv-$label.apk" got sz pkg before after vn vc devsha pick lab cx cy t1 t2 fgnow pick0 lab0 x0 y0
  say "review[$label]: fetch $url"
  rm -f "$apk"
  echo "-- [$label] downloading the public asset (no token)"
  curl -sL -o "$apk" "$url"
  sz=$(stat -c%s "$apk" 2>/dev/null || echo 0)
  got=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)
  echo "-- [$label] download -> $sz bytes sha256=${got:-none} (expected $size bytes, $sha)"
  if [ "$sz" != "$size" ] || [ "$got" != "$sha" ]; then
    echo "-- [$label] NOT MEASURED: the downloaded file is not the build named in the manifest"
    return 0
  fi
  echo "-- [$label] the file matches the manifest: $sha"
  adb logcat -b all -c >/dev/null 2>&1 || true
  before=$(mktemp); after=$(mktemp)
  adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sed 's/^package://' | sort > "$before"
  echo "-- [$label] install: $(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tail -1)"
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
    return 0
  fi
  vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
  vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
  devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" "/tmp/ci/rv-dev-$label.apk" >/dev/null 2>&1 && sha256sum "/tmp/ci/rv-dev-$label.apk" | cut -d' ' -f1; done)
  echo "-- [$label] package=$pkg ${vn:-<none>} ${vc:-<none>} apk on the device sha256=${devsha:-none}"
  case "${devsha:-}" in
    "$sha") echo "-- [$label] the device is running exactly the release file" ;;
    *) echo "-- [$label] NOT MEASURED: the apk on the device is not the release file — anything below is not this build"; return 0 ;;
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
  capture "rv-$label-01-launch"
  echo "-- [$label] foreground: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')"
  t1=$(rv_texts)
  echo "-- [$label] first screen texts: ${t1:-<nothing rendered>}"
  echo "-- [$label] first screen nodes: $(rv_nodes)"
  echo "-- [$label] first screen crashes: $(rv_crashes "$pkg")"
  if [ "$label" = player ]; then
    player_review "$label"
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
    echo "-- [$label] app force-stopped"
    return 0
  fi
  pick=$(rv_pick)
  lab=${pick%%$'\t'*}; cx=$(printf '%s' "$pick" | cut -f2); cy=$(printf '%s' "$pick" | cut -f3)
  if [ -z "$pick" ]; then
    echo "-- [$label] the main action: NOT MEASURED — no labelled tap target on the first screen"
  else
    echo "-- [$label] tapping the main target «$lab» at $cx,$cy"
    adb shell input tap "$cx" "$cy" >/dev/null 2>&1 || true
    sleep 8
    capture "rv-$label-02-action"
    t2=$(rv_texts)
    echo "-- [$label] after the tap texts: ${t2:-<nothing rendered>}"
    echo "-- [$label] after the tap nodes: $(rv_nodes)"
    if [ "$t1" = "$t2" ]; then
      echo "-- [$label] FINDING: the tap on «$lab» changed nothing on screen (same texts before and after)"
    fi
    echo "-- [$label] after the tap crashes: $(rv_crashes "$pkg")"
  fi
  echo "-- [$label] error strings on screen: $(printf '%s / %s' "$t1" "$t2" | tr '/' '\n' | grep -aE 'خطأ|تعذر|فشل|مشكلة|لا يوجد|غير متاح|حاول|Error|error|failed|Failed|unavailable' | tr '\n' ' ' | head -c 400)"
  echo "-- [$label] surface: $(adb shell dumpsys SurfaceFlinger --list 2>/dev/null | tr -d '\r' | grep -ci "$pkg") window(s) in the list"
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  echo "-- [$label] app force-stopped"
}

run_review() {
  source ci/player-review.sh
  if [ ! -s ci/review-manifest.txt ]; then echo "-- ABORT: ci/review-manifest.txt is empty"; return 1; fi
  say "review round: $(grep -c . ci/review-manifest.txt) build(s) named in ci/review-manifest.txt"
  while IFS='|' read -r label url sha size <&3; do
    [ -n "$label" ] || continue
    case "$label" in \#*) continue ;; esac
    rv_app "$label" "$url" "$sha" "$size" || true
    echo
  done 3< ci/review-manifest.txt
  say "review round done"
  return 0
}
