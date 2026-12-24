#!/bin/bash
# Review round: install every build named in ci/review-manifest.txt, open it, walk it the way the owner would,
# and print what the screen actually shows. One line per finding; NOT MEASURED when a screen cannot be reached.
#
# Manifest lines: label|url|sha256|size|version_code
# url a public release asset, fetched anonymously
# version_code the versionCode the build must report on the device (optional, but the check is loud when present)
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
 adb shell cat /sdcard/ui.xml 2>/dev/null | tr -d '\r' | grep -o '<node[^>]*>' | awk '
 {
  tag = $0
  tx = ""
  de = ""
  if (match(tag, /text="[^"]*"/)) tx = substr(tag, RSTART + 6, RLENGTH - 7)
  if (match(tag, /content-desc="[^"]*"/)) de = substr(tag, RSTART + 14, RLENGTH - 15)
  if (tx == "" && de == "") next
  if (length(tx) > 30) tx = substr(tx, 1, 30)
  if (length(de) > 30) de = substr(de, 1, 30)
  b = ""
  if (match(tag, /bounds="[^"]*"/)) b = substr(tag, RSTART + 8, RLENGTH - 9)
  printf "%s|%s|%s ;; ", tx, de, b
  c++
  if (c >= 45) exit
 }'
}

rv_pick() { # prints 'label<TAB>x<TAB>y' for the best label-bearing tap target, or nothing
 adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || true
 adb shell cat /sdcard/ui.xml 2>/dev/null | tr -d '\r' | grep -o '<node[^>]*>' | awk '
 {
  tag = $0
  t = ""
  d = ""
  if (match(tag, /text="[^"]*"/)) t = substr(tag, RSTART + 6, RLENGTH - 7)
  if (match(tag, /content-desc="[^"]*"/)) d = substr(tag, RSTART + 14, RLENGTH - 15)
  lab = t
  if (lab == "") lab = d
  if (lab == "" || length(lab) > 40) next
  low = tolower(lab)
  if (low ~ /شراء|اشتراك|حذف|مسح|إلغاء|تفعيل|تسجيل الخروج|خروج|حظر|buy|subscribe|purchase|delete|uninstall|sign out|logout|remove/) next
  if (!match(tag, /bounds="\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]"/)) next
  b = substr(tag, RSTART + 9, RLENGTH - 10)
  gsub(/[][,]/, " ", b)
  split(b, a, " ")
  bw = a[3] - a[1]
  bh = a[4] - a[2]
  if (bw < 80 || bh < 50) next
  cl = 0
  if (tag ~ /clickable="true"/) cl = 1
  score = cl * 100000000 + bw * bh
  if (score > best) {
   best = score
   out = lab "\t" int((a[1] + a[3]) / 2) "\t" int((a[2] + a[4]) / 2)
  }
 }
 END { if (best > 0) print out }'
}

rv_crashes() { # $1 = package
 adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE "FATAL EXCEPTION|ANR in |$1.*(Exception|Error:)" | tail -4 | tr '\n' '|' | head -c 500
}

rv_fetch() { # $1 url, $2 dest: anonymous first, then the checkout token, so a private release is still fetchable
 local url=$1 dest=$2 code
 code=$(curl -sL -o "$dest" -w '%{http_code}' "$url" 2>/dev/null || echo 000)
 if [ "$code" = "200" ]; then echo "-- fetch: anonymous http $code"; return 0; fi
 echo "-- fetch: anonymous http $code — retrying with the checkout token (a private release needs it)"
 python3 - "$url" "$dest" <<'PYFETCH'
import json, os, re, sys, urllib.request
url, dest = sys.argv[1], sys.argv[2]
tok = os.environ.get("GH_TOKEN") or ""
m = re.match(r"https://github\.com/([^/]+)/([^/]+)/releases/download/([^/]+)/(.+)$", url)
if not tok:
    print("-- fetch: no token in the environment"); raise SystemExit(1)
if not m:
    print("-- fetch: not a release url, so the token route does not apply"); raise SystemExit(1)
owner, repo, tag, name = m.groups()
h = {"Authorization": "Bearer " + tok, "Accept": "application/vnd.github+json"}
try:
    req = urllib.request.Request("https://api.github.com/repos/%s/%s/releases/tags/%s" % (owner, repo, tag), headers=h)
    rel = json.load(urllib.request.urlopen(req, timeout=60))
except Exception as e:
    print("-- fetch: the release %s is not readable with this token (%s)" % (tag, e)); raise SystemExit(1)
aid = None
for a in rel.get("assets", []):
    if a.get("name") == name:
        aid = a["id"]
if not aid:
    print("-- fetch: release %s has no asset named %s" % (tag, name)); raise SystemExit(1)
h2 = {"Authorization": "Bearer " + tok, "Accept": "application/octet-stream"}
try:
    req2 = urllib.request.Request("https://api.github.com/repos/%s/%s/releases/assets/%d" % (owner, repo, aid), headers=h2)
    with urllib.request.urlopen(req2, timeout=900) as r, open(dest, "wb") as f:
        while True:
            b = r.read(1 << 20)
            if not b:
                break
            f.write(b)
except Exception as e:
    print("-- fetch: the asset download failed with the token (%s)" % e); raise SystemExit(1)
print("-- fetch: token route ok, %d bytes" % os.path.getsize(dest))
PYFETCH
}

rv_is_apk() { # $1 file, $2 label: the download must be a real apk, not an HTML error page
 python3 - "$1" "$2" <<'PYAPK'
import sys, zipfile
f, label = sys.argv[1], sys.argv[2]
try:
    z = zipfile.ZipFile(f)
    names = z.namelist()
except Exception as e:
    print("-- [%s] NOT AN APK: the download is not a zip at all (%s)" % (label, e)); raise SystemExit(1)
if "AndroidManifest.xml" not in names:
    print("-- [%s] NOT AN APK: the zip has no AndroidManifest.xml (first entries: %s)" % (label, names[:5])); raise SystemExit(1)
print("-- [%s] the download is a real apk (%d entries)" % (label, len(names)))
PYAPK
}

rv_rigsign() { # $1 in apk, $2 out apk, $3 label: sign with a throwaway rig key so an unsigned build can install
 local in=$1 out=$2 label=$3 ks=/tmp/ci/rig.keystore bt za as
 bt=$(ls -d "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/* 2>/dev/null | sort -V | tail -1)
 za=$(ls -1 "$bt"/zipalign 2>/dev/null | head -1)
 as=$(ls -1 "$bt"/apksigner 2>/dev/null | head -1)
 if [ -z "$za" ] || [ -z "$as" ]; then echo "-- [$label] NOT MEASURED: zipalign/apksigner are not in the SDK, so the build cannot be signed"; return 1; fi
 if [ ! -f "$ks" ]; then
 echo "-- [$label] creating the rig key (throwaway, this run only, never leaves the runner)"
 keytool -genkeypair -keystore "$ks" -storepass rigpass -keypass rigpass -alias rig \
 -keyalg RSA -keysize 2048 -validity 3650 -dname "CN=rig,O=vudzy,C=EG" >/dev/null 2>&1 || \
 { echo "-- [$label] NOT MEASURED: keytool could not create the rig key"; return 1; }
 fi
 rm -f "$out" /tmp/ci/rv-aligned.apk
 if ! "$za" -p 4 -f "$in" /tmp/ci/rv-aligned.apk >/tmp/ci/rv-za.txt 2>&1; then
 echo "-- [$label] NOT MEASURED: zipalign failed: $(tr -d '\r' < /tmp/ci/rv-za.txt | tail -2 | tr '\n' ' ')"
 return 1
 fi
 if ! "$as" sign --ks "$ks" --ks-pass pass:rigpass --key-pass pass:rigpass --ks-key-alias rig \
 --out "$out" /tmp/ci/rv-aligned.apk >/tmp/ci/rv-as.txt 2>&1; then
 echo "-- [$label] NOT MEASURED: apksigner failed: $(tr -d '\r' < /tmp/ci/rv-as.txt | tail -2 | tr '\n' ' ')"
 return 1
 fi
 echo "-- [$label] rig-signed with a throwaway key for this run only (the file on the release is untouched)"
 echo "-- [$label] apksigner verify: $("$as" verify --print-certs "$out" 2>&1 | tr -d '\r' | head -2 | tr '\n' ' ')"
 return 0
}

rv_app() { # $1 label, $2 public url, $3 sha256, $4 size, $5 expected versionCode
 local label=$1 url=$2 sha=$3 size=$4 wantvc=${5:-}
 local apk="/tmp/ci/rv-$label.apk" got sz pkg before after vn vc devsha pick lab cx cy t1 t2 fgnow pick0 lab0 x0 y0
 say "review[$label]: fetch $url"
 rm -f "$apk"
 echo "-- [$label] downloading the public asset (no token)"
 rv_fetch "$url" "$apk" || true
 sz=$(stat -c%s "$apk" 2>/dev/null || echo 0)
 got=$(sha256sum "$apk" 2>/dev/null | cut -d' ' -f1)
 echo "-- [$label] download -> $sz bytes sha256=${got:-none} (expected $size bytes, $sha)"
 if { [ -n "$size" ] && [ "$sz" != "$size" ]; } || [ "$got" != "$sha" ]; then
 echo "-- [$label] NOT MEASURED: the downloaded file is not the build named in the manifest"
 return 1
 fi
 echo "-- [$label] the file matches the manifest: $sha"
 manifest_sha=$sha
 # the release file may be unsigned (vc121 was), and adb cannot install an unsigned apk at all, so the
 # build is signed here with a throwaway rig key. That proves layout and behaviour exactly as the release
 # key would; the signed file stays inside this run and is never uploaded or handed back.
 rv_is_apk "$apk" "$label" || { echo "-- [$label] NOT MEASURED: the downloaded file is not an apk"; return 1; }
 if ! rv_rigsign "$apk" "/tmp/ci/rv-$label-signed.apk" "$label"; then
 echo "-- [$label] NOT MEASURED: the build could not be signed for the emulator, so nothing was installed"
 return 1
 fi
 apk="/tmp/ci/rv-$label-signed.apk"
 sha=$(sha256sum "$apk" | cut -d' ' -f1)
 echo "-- [$label] the file that will be installed is the rig-signed copy: $sha ($(stat -c%s "$apk") bytes)"
 adb logcat -b all -c >/dev/null 2>&1 || true
 # an earlier pass leaves a signed build of the same app on the image, and an unsigned build cannot
 # replace it: the install fails on a signature mismatch that says nothing about the build under test.
 # a rig key cannot install over any other signature, so whatever is already on the image must go first.
 # The package name is read from the apk itself, so this works for every app without a lookup table.
 AAPT0=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -1)
 AAPT1B=$(ls -1 "${ANDROID_HOME:-$ANDROID_SDK_ROOT}"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1)
 oldpkg=""
 if [ -n "$AAPT0" ]; then oldpkg=$("$AAPT0" dump packagename "$apk" 2>/dev/null | tr -d '\r' | head -1)
 elif [ -n "$AAPT1B" ]; then oldpkg=$("$AAPT1B" dump badging "$apk" 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p" | head -1)
 fi
 case "$label" in tube) oldpkg=${oldpkg:-app.vd.videosaver} ;; player) oldpkg=${oldpkg:-app.vd.player} ;; esac
 if [ -n "$oldpkg" ]; then
 echo "-- [$label] uninstalling $oldpkg first (a rig key cannot install over another signature): $(adb uninstall "$oldpkg" 2>&1 | tr -d '\r' | tail -1)"
 fi
 before=$(mktemp); after=$(mktemp)
 adb shell pm list packages -3 2>/dev/null | tr -d '\r' | sed 's/^package://' | sort > "$before"
 # A silent install is a failed install: adb sometimes returns nothing at all (a 62 MB APK on a cold
 # emulator did exactly that on run 51618853678), so the output is captured in full, retried twice, and
 # the device state is printed with it instead of a blank "install:" line.
 local inst="" try
 for try in 1 2 3; do
 inst=$(adb install -r -g "$apk" 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 400)
 echo "-- [$label] install attempt $try: ${inst:-NO OUTPUT AT ALL FROM ADB}"
 case "$inst" in *Success*) break ;; esac
 [ "$try" = 3 ] && break
 echo "-- [$label] the device before the retry: $(adb devices | tr -d '\r' | tr '\n' ' ') / free on /data: $(adb shell df -h /data 2>&1 | tr -d '\r' | tail -1)"
 sleep 6
 done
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
 echo "-- [$label] package from the APK: ${pkg:-}"
 fi
 if [ -z "$pkg" ]; then
 echo "-- [$label] NOT MEASURED: the install added no new package, so the app could not be identified"
 return 1
 fi
 vn=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionName=[^ ]+')
 vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+')
 devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" "/tmp/ci/rv-dev-$label.apk" >/dev/null 2>&1 && sha256sum "/tmp/ci/rv-dev-$label.apk" | cut -d' ' -f1; done)
 echo "-- [$label] BUILD UNDER TEST: package=$pkg versionName=${vn#versionName=} versionCode=${vc#versionCode=} apk_sha256=${devsha:-none} rig_signed_sha256=$sha manifest_sha256=${manifest_sha:-$sha} manifest_version_code=${wantvc:-}"
 if [ "${devsha:-}" != "$sha" ]; then
 echo "-- [$label] BUILD MISMATCH: the apk on the device is not the file in the manifest — this run proves nothing about the build and the job fails here"
 return 1
 fi
 if [ -n "$wantvc" ] && [ "${vc#versionCode=}" != "$wantvc" ]; then
 echo "-- [$label] BUILD MISMATCH: the device reports versionCode=${vc#versionCode=} but the manifest says $wantvc — the job fails here"
 return 1
 fi
 echo "-- [$label] the device is running exactly the build the manifest names (sha256 and versionCode agree)"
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
 echo "-- [$label] first screen texts: ${t1:-}"
 echo "-- [$label] first screen nodes: $(rv_nodes)"
 echo "-- [$label] first screen crashes: $(rv_crashes "$pkg")"
 case "$label" in
 ours*)
   source ci/mx-body.sh || { echo "-- [$label] ci/mx-body.sh is missing, so the ours round cannot run"; FAILED_STEPS=$((FAILED_STEPS + 1)); }
   run_ours_round "$pkg" "$label"
   adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
   echo "-- [$label] app force-stopped"
   return 0 ;;
 smoke*)
   if ! run_smoke "$pkg" "$label"; then
     adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
     echo "-- [$label] the smoke pass did not produce a verdict; the job fails"
     return 1
   fi
   adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
   echo "-- [$label] app force-stopped"
   return 0 ;;
 esac
 if [ "$label" = player ]; then
 player_review "$label" || { adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; echo "-- [$label] a player stage did not produce a verdict; the job fails"; return 1; }
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 echo "-- [$label] app force-stopped"
 return 0
 fi
 if [ "$label" = tube ]; then
 if ! run_tube121 "$pkg"; then
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 echo "-- [$label] a tube stage did not produce a verdict; the job fails"
 return 1
 fi
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 echo "-- [$label] app force-stopped"
 return 0
 fi
 pick=$(rv_pick)
 lab=${pick%%$'\t'*}; cx=$(printf '%s' "$pick" | cut -f2); cy=$(printf '%s' "$pick" | cut -f3)
 if [ -z "$pick" ]; then
 echo "-- [$label] the main action: NOT MEASURED — no labelled tap target on the first screen, so nothing was exercised; the job fails"
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 return 1
 else
 echo "-- [$label] tapping the main target «$lab» at $cx,$cy"
 adb shell input tap "$cx" "$cy" >/dev/null 2>&1 || true
 sleep 8
 capture "rv-$label-02-action"
 t2=$(rv_texts)
 echo "-- [$label] after the tap texts: ${t2:-}"
 echo "-- [$label] after the tap nodes: $(rv_nodes)"
 if [ "$t1" = "$t2" ]; then
 echo "-- [$label] FINDING: the tap on «$lab» changed nothing on screen (same texts before and after)"
 fi
 echo "-- [$label] after the tap crashes: $(rv_crashes "$pkg")"
 fi
 if [ -z "$t1" ]; then
 echo "-- [$label] NOT MEASURED: the first screen rendered no text at all, so this build was not exercised; the job fails"
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 return 1
 fi
 echo "-- [$label] error strings on screen: $(printf '%s / %s' "$t1" "$t2" | tr '/' '\n' | grep -aE 'خطأ|تعذر|فشل|مشكلة|لا يوجد|غير متاح|حاول|Error|error|failed|Failed|unavailable' | tr '\n' ' ' | head -c 400)"
 echo "-- [$label] surface: $(adb shell dumpsys SurfaceFlinger --list 2>/dev/null | tr -d '\r' | grep -ci "$pkg") window(s) in the list"
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 echo "-- [$label] app force-stopped"
}

run_review() {
 # a TEXTURE build named in the manifest is walked by its own driver: the owner asks for named
 # screens, and the generic walk below would photograph the wrong ones.
 if [ -f ci/tv90-body.sh ] && grep -q '^tv|' ci/review-manifest.txt 2>/dev/null; then
 source ci/tv90-body.sh; run_tv90; return $?
 fi
 if [ -f ci/boost121-body.sh ] && grep -q '^boost|' ci/review-manifest.txt 2>/dev/null; then
 source ci/boost121-body.sh; run_boost121; return $?
 fi
 if [ -f ci/clicker86-body.sh ] && grep -q '^clicker|' ci/review-manifest.txt 2>/dev/null; then
 source ci/clicker86-body.sh; run_clicker86; return $?
 fi
 if [ -f ci/pilgrim47-body.sh ] && grep -q '^pilgrim|' ci/review-manifest.txt 2>/dev/null; then
 source ci/pilgrim47-body.sh; run_pilgrim47; return $?
 fi
 if [ -f ci/scores83-body.sh ] && grep -q '^scores|' ci/review-manifest.txt 2>/dev/null; then
 source ci/scores83-body.sh; run_scores83; return $?
 fi
 if [ -f ci/tube-body.sh ]; then source ci/tube-body.sh; fi
 if [ -f ci/smoke-body.sh ]; then source ci/smoke-body.sh; fi
 source ci/player-review.sh
 if [ ! -s ci/review-manifest.txt ]; then echo "-- ABORT: ci/review-manifest.txt is empty"; return 1; fi
 say "review round: $(grep -c . ci/review-manifest.txt) build(s) named in ci/review-manifest.txt"
 local rc=0 ran=0
 while IFS='|' read -r label url sha size wantvc <&3; do
 [ -n "$label" ] || continue
 case "$label" in \#*) continue ;; esac
 [ "$label" = fixture ] && continue
 ran=$((ran + 1))
 rv_app "$label" "$url" "$sha" "$size" "$wantvc" || rc=1
 echo
 done 3< ci/review-manifest.txt
 say "review round done: $ran app(s) attempted, verdict rc=$rc"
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
