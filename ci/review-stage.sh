#!/usr/bin/env bash
# Player vc223, then Clicker vc53, on the same API 33 profile that reproduced the vc219 crash in #40.
# Each app: install only the APK named on its line of ci/review-manifest.txt, verify the installed
# digest and versionCode, grant the runtime permissions by name, (Player only) seed and index one
# public-domain clip, launch the main activity, wait 20s, and judge only what it can prove.
# The second app runs even when the first one fails. No account, no move action, no publish.

review_apk_from_manifest() { # $1 label -> sets R_URL R_SHA R_SIZE R_VC
  local line
  line=$(grep -m1 "^$1|" ci/review-manifest.txt 2>/dev/null)
  [ -n "$line" ] || { echo "BUILD MISMATCH: ci/review-manifest.txt has no $1 line"; return 1; }
  R_URL=$(printf '%s' "$line" | cut -d'|' -f2)
  R_SHA=$(printf '%s' "$line" | cut -d'|' -f3)
  R_SIZE=$(printf '%s' "$line" | cut -d'|' -f4)
  R_VC=$(printf '%s' "$line" | cut -d'|' -f5)
  if [[ ! "$R_SHA" =~ ^[0-9a-f]{64}$ || ! "$R_SIZE" =~ ^[0-9]+$ || ! "$R_VC" =~ ^[0-9]+$ ]]; then
    echo "BUILD MISMATCH: the $1 line needs a 64-hex SHA-256, a byte size and a versionCode"; return 1
  fi
}

review_fetch() { # $1 url, $2 destination
  local url=$1 dest=$2 rel
  if [[ "$url" == local:* ]]; then
    rel=${url#local:}
    if [[ ! "$rel" =~ ^[A-Za-z0-9._-]+\.apk$ || ! -s "$rel" ]]; then
      echo "BUILD MISMATCH: the APK '$rel' named on the manifest is not in the checkout"; return 1
    fi
    echo "APK source: the checkout's own $rel ($(stat -c %s "$rel") bytes)"
    cp "$rel" "$dest" || return 1
  elif [[ "$url" == https://* ]]; then
    echo "APK source: $url"
    curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --max-time 180 -o "$dest" "$url" || return 1
  else
    echo 'BUILD MISMATCH: the manifest URL is neither https:// nor local:'; return 1
  fi
  if [[ $(stat -c %s "$dest") != "$R_SIZE" || $(sha256sum "$dest" | cut -d' ' -f1) != "$R_SHA" ]]; then
    echo 'BUILD MISMATCH: the APK differs from the size or SHA-256 on the manifest'; return 1
  fi
}

review_install_verify() { # $1 tag, $2 pkg, $3 apk path, $4 dir
  local tag=$1 pkg=$2 apk=$3 dir=$4 path installed pulled
  pulled="$dir/$tag-installed.apk"
  adb install -r "$apk" || return 1
  path=$(adb shell pm path "$pkg" | tr -d '\r' | sed -n 's/^package://p' | head -1)
  [ -n "$path" ] && adb pull "$path" "$pulled" >/dev/null || return 1
  installed=$(adb shell dumpsys package "$pkg" | sed -nE 's/.*versionCode=([0-9]+).*/\1/p' | head -1)
  if [[ "$installed" != "$R_VC" || $(sha256sum "$pulled" | cut -d' ' -f1) != "$R_SHA" ]]; then
    echo "BUILD MISMATCH: the installed $pkg digest or versionCode does not match the manifest (installed=$installed want=$R_VC)"; return 1
  fi
  echo "BUILD UNDER TEST: $pkg/$installed sha256=$R_SHA"
  echo "DEVICE: sdk=$(adb shell getprop ro.build.version.sdk | tr -d '\r') abi=$(adb shell getprop ro.product.cpu.abi | tr -d '\r') model=$(adb shell getprop ro.product.model | tr -d '\r') size=$(adb shell wm size | tr -d '\r')"
}

review_grant_explicit() { # $1 pkg, $2 dir, rest = permission names -> prints; sets R_CRITICAL
  local pkg=$1 dir=$2; shift 2
  local declared perm state rc
  declared=$(adb shell dumpsys package "$pkg" | tr -d '\r' | sed -n '/requested permissions:/,/install permissions:/p')
  echo "DECLARED runtime permissions: $(printf '%s\n' "$declared" | grep -oE 'android\.permission\.[A-Z_]+' | tr '\n' ' ')"
  for perm in "$@"; do
    state=$(adb shell pm grant "$pkg" "android.permission.$perm" 2>&1); rc=$?
    local seen
    seen=$(adb shell dumpsys package "$pkg" | tr -d '\r' | grep -F "android.permission.$perm: granted=" | head -1)
    echo "$perm pm_grant_rc=$rc ${seen:-<not in the runtime grant table>} ${state:-}"
    if printf '%s\n' "$declared" | grep -qF "android.permission.$perm"; then
      [[ "$seen" == *granted=true* ]] || { R_CRITICAL=1; echo "$perm DECLARED BUT NOT GRANTED"; }
    else
      echo "$perm not declared by this app; not required and not counted as granted"
    fi
  done
}

review_grant_declared() { # $1 pkg: grant every declared permission that is dangerous on this API
  local pkg=$1 declared perm state rc
  declared=$(adb shell dumpsys package "$pkg" | tr -d '\r' | sed -n '/requested permissions:/,/install permissions:/p' | grep -oE 'android\.permission\.[A-Z_]+' | sort -u)
  echo "DECLARED permissions: $(printf '%s\n' "$declared" | tr '\n' ' ')"
  if [ -z "$declared" ]; then echo 'this app declares no permissions at all'; return 0; fi
  for perm in $declared; do
    case "$perm" in
      android.permission.READ_MEDIA_*|android.permission.READ_EXTERNAL_STORAGE|android.permission.POST_NOTIFICATIONS|android.permission.RECORD_AUDIO|android.permission.CAMERA|android.permission.ACCESS_*|android.permission.READ_PHONE_STATE|android.permission.READ_CONTACTS|android.permission.WRITE_CONTACTS|android.permission.READ_CALENDAR|android.permission.WRITE_CALENDAR|android.permission.CALL_PHONE|android.permission.SEND_SMS|android.permission.READ_SMS|android.permission.RECEIVE_SMS|android.permission.BODY_SENSORS|android.permission.ACTIVITY_RECOGNITION|android.permission.BLUETOOTH_*) ;;
      *) continue ;;
    esac
    state=$(adb shell pm grant "$pkg" "$perm" 2>&1); rc=$?
    local seen
    seen=$(adb shell dumpsys package "$pkg" | tr -d '\r' | grep -F "${perm#android.permission.}: granted=" | head -1)
    echo "$perm pm_grant_rc=$rc ${seen:-<not in the runtime grant table>} ${state:-}"
    [[ "$seen" == *granted=true* ]] || { R_CRITICAL=1; echo "$perm DECLARED BUT NOT GRANTED"; }
  done
}

review_seed_fixture() { # $1 dir: sets R_ROW, R_CRITICAL
  local dir=$1 clip src row i
  local PLAYER_CLIP="vudzy-ci-vc223-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}.mp4"
  clip=$(player_fixture)
  if [ ! -s "$clip" ]; then echo 'NOT MEASURED: the public-domain video fixture could not be fetched and verified'; return 1; fi
  src="/storage/emulated/0/Movies/$PLAYER_CLIP"
  [[ "$PLAYER_CLIP" =~ ^[a-zA-Z0-9.-]+$ ]] && player_clip_to_mediastore "$clip" || return 1
  for i in {1..12}; do
    row=$(adb shell content query --uri content://media/external/video/media --projection _id:_data:_size:is_pending | tr -d '\r' | grep -aF "$src," | head -1)
    if [[ "$row" == *"_size=$(stat -c %s "$clip"),"* && "$row" == *is_pending=0* ]]; then break; fi
    sleep 3
  done
  echo "Verified local video fixture: ${row:-<none>}"
  if [[ "$row" != *"_size=$(stat -c %s "$clip"),"* || "$row" != *is_pending=0* ]]; then R_CRITICAL=1; return 1; fi
  return 0
}

review_last_crash() { # $1 pkg, $2 dir, $3 tag
  local pkg=$1 dir=$2 tag=$3 f="$dir/logcat-br-$3-last-crash.txt"
  : > "$f"
  adb shell "run-as $pkg cat files/last-crash.txt" 2>/dev/null | tr -d '\r' > "$f" || true
  if ! grep -q . "$f"; then
    adb root >/dev/null 2>&1 || true; adb wait-for-device >/dev/null 2>&1 || true; sleep 2
    adb shell "su 0 cat /data/data/$pkg/files/last-crash.txt" 2>/dev/null | tr -d '\r' > "$f" || true
  fi
  echo "--- files/last-crash.txt ($pkg) ---"
  if grep -q . "$f"; then head -60 "$f"; else
    local fileslist
    fileslist=$(adb shell "su 0 ls -l /data/data/$pkg/files" 2>&1 | tr -d '\r' | tr '\n' ' ' | head -c 600)
    echo "no last-crash.txt readable via run-as or su 0; app files dir: ${fileslist}"
  fi
}

review_crash_evidence() { # $1 pkg, $2 dir, $3 tag
  local pkg=$1 dir=$2 tag=$3
  adb logcat -d -v threadtime | grep -a -A45 'FATAL EXCEPTION' | head -70 > "$dir/pull/$tag-fatal.txt" 2>&1 || true
  adb logcat -b crash -d -v threadtime > "$dir/pull/$tag-crashbuf.txt" 2>&1 || true
  adb shell dumpsys activity exit-info "$pkg" > "$dir/pull/$tag-exit-info.txt" 2>&1 || true
  { adb logcat -b crash -d -v threadtime; adb shell dumpsys activity exit-info "$pkg"; } > "$dir/logcat-br-$tag-crash.txt" 2>&1 || true
  echo "--- FATAL block ($pkg) ---"; cat "$dir/pull/$tag-fatal.txt"
  echo "--- exit-info ($pkg) ---"; cat "$dir/pull/$tag-exit-info.txt"
}

review_tabs() { # $1 pkg, $2 label: taps the tab bar it can read, then BACK
  local pkg=$1 label=$2 x y lab n=0 pid focus
  dump_fresh "$label-tabs" >/dev/null 2>&1 || true
  python3 - "$OUT/ui/$label-tabs.xml" > "$OUT/pull/$label-tabs.txt" 2>/dev/null <<'PYTABS' || true
import sys, xml.etree.ElementTree as ET
from collections import defaultdict
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
rows = defaultdict(list)
for n in root.iter('node'):
    if n.get('clickable') != 'true':
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    if x2 <= x1 or y2 <= y1:
        continue
    rows[(y1 + y2) // 2].append(((x1 + x2) // 2, (y1 + y2) // 2, (n.get('text') or n.get('content-desc') or n.get('resource-id') or '?').strip()))
best = max(rows.values(), key=len) if rows else []
if len(best) >= 3:
    for cx, cy, lab in sorted(best):
        print('%d|%d|%s' % (cx, cy, lab.replace('|', ' ')[:30]))
PYTABS
  echo "Tab bar read from the dump: $(tr '\n' ' ' < "$OUT/pull/$label-tabs.txt" 2>/dev/null | head -c 400)"
  if [ ! -s "$OUT/pull/$label-tabs.txt" ]; then
    echo "TAB WALK: NOT MEASURED — no row of three or more clickable tabs could be read from the dump"
    echo "Screen texts: $(dl_texts "$label-tabs")"
    return 2
  fi
  while IFS='|' read -r x y lab; do
    [ -z "${x:-}" ] && continue
    n=$((n + 1))
    adb shell input tap "$x" "$y" >/dev/null 2>&1 || true
    sleep 4
    pid=$(adb shell pidof "$pkg" | tr -d '\r')
    focus=$(adb shell dumpsys window | grep -m1 mCurrentFocus | tr -d '\r')
    echo "TAB $n tap($x,$y) «$lab»: pid=${pid:-<dead>} focus=$focus"
    shot "$label-tab$n"
    if [ -z "$pid" ]; then
      review_crash_evidence "$pkg" "$OUT" "$label-tab$n"
      review_last_crash "$pkg" "$OUT" "$label-tab$n"
      echo "TAB WALK: the app died on tap $n («$lab»)"
      return 1
    fi
  done < "$OUT/pull/$label-tabs.txt"
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true
  sleep 3
  pid=$(adb shell pidof "$pkg" | tr -d '\r')
  focus=$(adb shell dumpsys window | grep -m1 mCurrentFocus | tr -d '\r')
  echo "After BACK: pid=${pid:-<dead>} focus=$focus"
  shot "$label-after-back"
  if [ -z "$pid" ]; then
    review_crash_evidence "$pkg" "$OUT" "$label-after-back"
    review_last_crash "$pkg" "$OUT" "$label-after-back"
    echo 'TAB WALK: the app died on BACK'
    return 1
  fi
  echo "TAB WALK: alive after $n tab taps and after BACK"
  return 0
}

review_app() { # $1 tag, $2 pkg, $3 activity, $4 grant mode (explicit|declared), $5 seed fixture (yes|no)
  local tag=$1 pkg=$2 activity=$3 gmode=$4 seed=$5 dir=${OUT:-/tmp/ci}
  local apk="$dir/$tag.apk" focus pid walk
  R_CRITICAL=0
  echo; echo "===== $tag: $pkg ====="
  review_apk_from_manifest "$tag" || return 1
  review_fetch "$R_URL" "$apk" || return 1
  review_install_verify "$tag" "$pkg" "$apk" "$dir" || return 1
  if [ "$gmode" = explicit ]; then
    if [ "$(adb shell getprop ro.build.version.sdk | tr -d '\r')" -ge 33 ]; then
      review_grant_explicit "$pkg" "$dir" READ_MEDIA_AUDIO READ_MEDIA_VIDEO POST_NOTIFICATIONS
    else
      review_grant_explicit "$pkg" "$dir" READ_EXTERNAL_STORAGE POST_NOTIFICATIONS
    fi
  else
    review_grant_declared "$pkg"
  fi
  adb shell appops set "$pkg" MANAGE_EXTERNAL_STORAGE allow 2>&1 || true
  echo "MANAGE_EXTERNAL_STORAGE appop: $(adb shell appops get "$pkg" MANAGE_EXTERNAL_STORAGE 2>&1 | tr -d '\r')"
  if [ "$seed" = yes ]; then review_seed_fixture "$dir" || true; fi
  if [ "$R_CRITICAL" != 0 ]; then
    echo "VERDICT $tag: NOT MEASURED — a declared permission or the indexed fixture was missing, so the launch is not judged"
    return 1
  fi
  adb logcat -b all -c || return 1
  adb shell am start -W -n "$pkg/$activity" || true
  sleep 20
  focus=$(adb shell dumpsys window | grep -m1 mCurrentFocus | tr -d '\r'); pid=$(adb shell pidof "$pkg" | tr -d '\r')
  echo "After 20s: $focus; pid=$pid"
  capture "$tag-after-20s"; shot_b64_full "$tag-after-20s" || true
  echo "Screen texts: $(dl_texts "$tag-after-20s")"
  review_crash_evidence "$pkg" "$dir" "$tag"
  review_last_crash "$pkg" "$dir" "$tag"
  if [[ -z "$pid" || "$focus" != *"$pkg/"* ]]; then
    echo "VERDICT $tag: CRASH — not in the foreground after 20s; the FATAL block and exit-info above are the evidence"
    return 1
  fi
  echo "VERDICT $tag: ALIVE after 20s with a live pid"
  review_tabs "$pkg" "$tag"; walk=$?
  if [ "$walk" = 1 ]; then echo "VERDICT $tag: CRASHED DURING THE TAB WALK"; return 1; fi
  if [ "$walk" = 2 ]; then echo "VERDICT $tag: PASS on launch only — alive after 20s; the tab walk could not be read"; return 0; fi
  echo "VERDICT $tag: PASS — alive after 20s, after the tab taps and after BACK"
  return 0
}

run_review() {
  local dir=${OUT:-/tmp/ci} rc=0 r
  mkdir -p "$dir/shots" "$dir/ui" "$dir/pull"
  # every job named in the manifest runs, in this order, and a failure never stops the next one
  if grep -q '^task|' ci/review-manifest.txt; then
    task_check; r=$?; echo "QUEUE: task finished rc=$r"; [ "$r" != 0 ] && rc=$r
  fi
  if grep -q '^player|' ci/review-manifest.txt; then
    review_app player app.vd.player app.vp.MainActivity explicit yes; r=$?
    echo "QUEUE: player finished rc=$r"; [ "$r" != 0 ] && rc=$r
  fi
  if grep -q '^clicker|' ci/review-manifest.txt; then
    review_app clicker com.mandor.vudzyclicker .MainActivity declared no; r=$?
    echo "QUEUE: clicker finished rc=$r"; [ "$r" != 0 ] && rc=$r
  fi
  echo "QUEUE RESULT: rc=$rc"
  return $rc
}

# ---------------------------------------------------------------------------------------------
# Vudzy Task vc18: does the stop actually work with accessibility on? A neutral F-Droid target,
# pid evidence before and after, the cancel path, the blocklist gate, and a cold launch.
# Every tap is inside app.vt only; nothing is ever tapped inside Settings.
# ---------------------------------------------------------------------------------------------

task_dump() { # $1 label -> $OUT/ui/$1.xml, prints a node table and the raw XML when small
  local label=$1 sz
  dump_fresh "$label" >/dev/null 2>&1 || { echo "-- [$label] uiautomator dump FAILED"; return 1; }
  sz=$(stat -c %s "$OUT/ui/$label.xml" 2>/dev/null || echo 0)
  echo "-- [$label] dump ${sz} bytes"
  python3 - "$OUT/ui/$label.xml" <<'PYN'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('<no dump>'); raise SystemExit(0)
for n in root.iter('node'):
    t = (n.get('text') or '').strip(); d = (n.get('content-desc') or '').strip()
    rid = (n.get('resource-id') or '').split('/')[-1]
    if not (t or d or rid):
        continue
    print('NODE text=%r desc=%r id=%s clickable=%s enabled=%s %s' % (t[:48], d[:48], rid[:26], n.get('clickable'), n.get('enabled'), n.get('bounds')))
PYN
  if [ "$sz" -lt 60000 ]; then echo "-- [$label] raw XML follows"; cat "$OUT/ui/$label.xml"; echo; echo "-- [$label] end raw XML"; fi
}

task_focus() { adb shell dumpsys window | grep -m1 mCurrentFocus | tr -d '\r'; }

task_tap() { # $1 label, $2 regex, $3 optional exclusion -> taps the best matching node inside app.vt only
  local label=$1 re=$2 excl=${3:-} xy f
  f=$(task_focus)
  case "$f" in
    *app.vt/*) ;;
    *) echo "-- [$label] the foreground app is not app.vt ($f); nothing is tapped here"; return 1;;
  esac
  task_dump "$label" >/dev/null 2>&1 || return 1
  xy=$(python3 - "$OUT/ui/$label.xml" "$re" "$excl" <<'PYT'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
pat = re.compile(sys.argv[2], re.I)
exc = re.compile(sys.argv[3], re.I) if len(sys.argv) > 3 and sys.argv[3] else None
best = None
for n in root.iter('node'):
    hay = ' '.join([(n.get('text') or ''), (n.get('content-desc') or ''), (n.get('resource-id') or '')]).strip()
    if not pat.search(hay):
        continue
    if exc and exc.search(hay):
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    score = 2 if n.get('clickable') == 'true' else 1
    if best is None or score > best[0]:
        best = (score, (x1 + x2) // 2, (y1 + y2) // 2, hay[:70])
if best:
    print('%d|%d|%s' % (best[1], best[2], best[3]))
PYT
)
  if [ -z "$xy" ]; then echo "-- [$label] no node matched /$re/"; return 1; fi
  echo "-- [$label] tap ($(printf '%s' "$xy" | cut -d'|' -f1),$(printf '%s' "$xy" | cut -d'|' -f2)) «$(printf '%s' "$xy" | cut -d'|' -f3- )»"
  adb shell input tap "$(printf '%s' "$xy" | cut -d'|' -f1)" "$(printf '%s' "$xy" | cut -d'|' -f2)" >/dev/null 2>&1 || true
  sleep 3
}

task_texts() { # $1 label, $2 regex: every node text matching, verbatim
  python3 - "$OUT/ui/$1.xml" "$2" <<'PYX'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print('<no dump>'); raise SystemExit(0)
pat = re.compile(sys.argv[2], re.I)
out = []
for n in root.iter('node'):
    t = (n.get('text') or '').strip() or (n.get('content-desc') or '').strip()
    if t and pat.search(t):
        out.append(t)
print(' | '.join(out) if out else '<nothing matched>')
PYX
}

task_dismiss() { # taps the app's own first-run or re-prompt dialog, inside app.vt only
  local f
  f=$(task_focus)
  case "$f" in
    *app.vt/*) ;;
    *) return 0;;
  esac
  dump_fresh task-dialog >/dev/null 2>&1 || return 0
  if grep -qE 'مش دلوقتي|لاحقا|لاحقًا|تخطي|تخطّي|Not now|Later|Skip' "$OUT/ui/task-dialog.xml" 2>/dev/null; then
    echo "the app is showing its own dialog: $(task_texts task-dialog '.')"
    task_tap task-dismiss 'مش دلوقتي|لاحقا|لاحقًا|تخطي|تخطّي|Not now|Later|Skip' || true
    echo 'dismissed it'
    sleep 2
  elif grep -qE 'فعّله|تفعيل|Enable' "$OUT/ui/task-dialog.xml" 2>/dev/null; then
    echo "the app is asking to enable its service although dumpsys shows it bound; the enable button is NOT tapped because it leads into Settings"
  fi
}

task_search_field() { # taps the app's own search box and types the given text
  local text=$1 xy
  task_dump task-search >/dev/null 2>&1 || return 1
  xy=$(python3 - "$OUT/ui/task-search.xml" <<'PYE'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
for n in root.iter('node'):
    cls = n.get('class') or ''; rid = (n.get('resource-id') or '').lower()
    t = (n.get('text') or '')
    if 'EditText' in cls or 'search' in rid or 'بحث' in t or 'دوّر' in t or 'دور على' in t:
        b = n.get('bounds') or ''
        try:
            x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
        except Exception:
            continue
        print('%d|%d' % ((x1 + x2) // 2, (y1 + y2) // 2))
        break
PYE
)
  [ -z "$xy" ] && return 1
  adb shell input tap "${xy%|*}" "${xy#*|}" >/dev/null 2>&1 || true
  sleep 1
  adb shell input text "$text" >/dev/null 2>&1 || true
  sleep 3
  echo "-- typed '$text' into the search field at ($xy)"
  return 0
}

T_B64=${T_B64:-0}
T_SURFACE_SEARCH='the search field'

task_tap_exact() { # $1 tag, $2 exact label, $3 exclusion regex: taps the app's own action button
  local tag=$1 want=$2 excl=${3:-} xy f
  f=$(task_focus)
  case "$f" in
    *app.vt/*) ;;
    *) echo "-- [$tag] the foreground app is not app.vt ($f); nothing is tapped here"; return 1;;
  esac
  dump_fresh "$tag" >/dev/null 2>&1 || return 1
  xy=$(python3 - "$OUT/ui/$tag.xml" "$want" "$excl" <<'PYX'
import sys, re, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    raise SystemExit(0)
want = sys.argv[2].strip()
exc = re.compile(sys.argv[3], re.I) if len(sys.argv) > 3 and sys.argv[3] else None
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    if t != want:
        continue
    hay = ' '.join([t, (n.get('content-desc') or ''), (n.get('resource-id') or '')])
    if exc and exc.search(hay):
        continue
    b = n.get('bounds') or ''
    try:
        x1, y1, x2, y2 = [int(v) for v in b.replace('][', ',').strip('[]').split(',')]
    except Exception:
        continue
    print('%d|%d|%s' % ((x1 + x2) // 2, (y1 + y2) // 2, t))
    break
PYX
)
  if [ -z "$xy" ]; then echo "-- [$tag] no node whose text is exactly «$want»"; return 1; fi
  echo "-- [$tag] tap ($(printf '%s' "$xy" | cut -d'|' -f1),$(printf '%s' "$xy" | cut -d'|' -f2)) «$want»"
  adb shell input tap "$(printf '%s' "$xy" | cut -d'|' -f1)" "$(printf '%s' "$xy" | cut -d'|' -f2)" >/dev/null 2>&1 || true
  sleep 3
  return 0
}

task_stop_target() { # $1 tag, $2 text to search for: filters the list, then taps the app's own «إيقاف»
  local tag=$1 text=$2
  task_dismiss
  if ! task_search_field "$text"; then echo "-- [$tag] no search box was on screen"; return 1; fi
  sleep 2
  task_dump "$tag-list"
  echo "COUNT LINE: $(task_texts "$tag-list" 'من .* تطبيق|تطبيق')"
  if task_tap_exact "$tag-stop" 'إيقاف' 'أوقف الكل|إيقاف الكل'; then
    echo "tapped the app's own «إيقاف» on $T_SURFACE_SEARCH"
    return 0
  fi
  echo "-- [$tag] the filtered list shows no «إيقاف» button"
  return 1
}

task_find_and_tap() { # $1 tag, $2 row regex, $3 exclusion, $4 scrolls, $5 search text
  local tag=$1 re=$2 excl=$3 scrolls=${4:-3} text=${5:-} i
  T_SURFACE=''
  if task_tap "$tag-landing" "$re" "$excl"; then T_SURFACE='the recent-apps landing screen'; return 0; fi
  if task_tap "$tag-allapps" 'كل التطبيقات|جميع التطبيقات|All apps'; then
    echo '-- opened the full app list'
    sleep 2
    shot "$tag-fulllist"
    [ "${T_B64:-0}" = 1 ] && shot_b64_full "$tag-fulllist"
    if task_tap "$tag-list0" "$re" "$excl"; then T_SURFACE='the full app list'; return 0; fi
    for i in 1 2 3 4 5 6; do
      [ "$i" -gt "$scrolls" ] && break
      echo "-- scrolling the full list (try $i)"
      adb shell input swipe 540 1500 540 700 300 >/dev/null 2>&1 || true
      sleep 2
      if task_tap "$tag-list$i" "$re" "$excl"; then T_SURFACE="the full app list after $i scroll(s)"; return 0; fi
    done
  else
    echo '-- no «كل التطبيقات» control was on screen'
  fi
  if [ -n "$text" ] && task_search_field "$text"; then
    echo "RAM CARD WHILE SEARCHING: $(task_texts task-search 'تطبيق|RAM|رام|ذاكرة')"
    shot "$tag-results"
    [ "${T_B64:-0}" = 1 ] && shot_b64_full "$tag-results"
    if task_tap "$tag-search" "$re" "$excl"; then T_SURFACE="the search field (typed '$text')"; return 0; fi
  fi
  return 1
}

task_bring() { # bring the Task app to the front and report the focus
  wake
  adb shell am start -n app.vt/.MainActivity >/dev/null 2>&1 || true
  sleep 4
  echo "focus: $(task_focus)"
  task_dismiss
}

task_open_target() { # $1 victim pkg: launch it
  wake
  adb shell monkey -p "$1" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || {
    local a
    a=$(adb shell cmd package resolve-activity --brief -c android.intent.category.LAUNCHER "$1" | tr -d '\r' | tail -1)
    [ -n "$a" ] && adb shell am start -n "$a" >/dev/null 2>&1 || true
  }
  sleep 5
}

task_victim_state() { # $1 pkg -> one line of pid, focus and the stopped flag
  local pid focus stopped
  pid=$(adb shell pidof "$1" | tr -d '\r'); focus=$(task_focus)
  stopped=$(adb shell dumpsys package "$1" | tr -d '\r' | grep -m1 -E 'stopped=' )
  echo "pid=${pid:-<none>} | ${focus} | ${stopped:-<no stopped= line>}"
}

task_check() {
  local dir=${OUT:-/tmp/ci} pkg=app.vt apk="$dir/task-vc18.apk" victim_apk="$dir/victim.apk"
  local before after i pid_before pid_after tlabel
  T_SURFACE='the search field'
  echo; echo '===== task: app.vt (Vudzy Task vc18) ====='
  review_apk_from_manifest task || return 1
  review_fetch "$R_URL" "$apk" || return 1
  review_install_verify task "$pkg" "$apk" "$dir" || return 1

  # a neutral, disposable target from a public URL, not one of his apps
  before=$(adb shell pm list packages -3 | tr -d '\r' | sed 's/^package://' | sort)
  review_apk_from_manifest victim || return 1
  review_fetch "$R_URL" "$victim_apk" || return 1
  adb install -r "$victim_apk" || { echo 'NOT MEASURED: the target app would not install'; return 1; }
  after=$(adb shell pm list packages -3 | tr -d '\r' | sed 's/^package://' | sort)
  T_VICTIM=$(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | head -1)
  if [ -z "$T_VICTIM" ]; then echo 'NOT MEASURED: could not tell which package the target APK installed'; return 1; fi
  echo "TARGET: $T_VICTIM vc=$(adb shell dumpsys package "$T_VICTIM" | sed -nE 's/.*versionCode=([0-9]+).*/\1/p' | head -1) sha256=$(sha256sum "$victim_apk" | cut -d' ' -f1)"
  tlabel=$(python3 - "$victim_apk" <<'PYL'
import sys, zipfile, re
try:
    b = zipfile.ZipFile(sys.argv[1]).read('resources.arsc')
except Exception:
    raise SystemExit(0)
c = re.findall(rb'[A-Z][A-Za-z0-9 ]{3,24}', b)
print(c[0].decode() if c else '')
PYL
)
  echo "target label hint: ${tlabel:-<none>}"

  # ----- STEP 1: accessibility and usage access -----
  echo; echo '----- STEP 1: accessibility and usage access -----'
  adb shell settings put secure enabled_accessibility_services "$pkg/$pkg.StopService" 2>&1 || true
  adb shell settings put secure accessibility_enabled 1 2>&1 || true
  adb shell appops set "$pkg" GET_USAGE_STATS allow 2>&1 || true
  sleep 4
  echo "enabled_accessibility_services: $(adb shell settings get secure enabled_accessibility_services | tr -d '\r')"
  echo "accessibility_enabled: $(adb shell settings get secure accessibility_enabled | tr -d '\r')"
  echo "usage access appop: $(adb shell appops get "$pkg" GET_USAGE_STATS 2>&1 | tr -d '\r' | head -2 | tr '\n' ' ')"
  echo "bound: $(adb shell dumpsys accessibility 2>&1 | tr -d '\r' | grep -iE 'Service\[|Bound' | head -4 | tr '\n' ' ')"

  # ----- STEP 5: a cold launch, the landing screen and the RAM card line -----
  echo; echo '----- STEP 5: cold launch, landing screen, RAM card -----'
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  sleep 2
  adb shell am start -W -n "$pkg/.MainActivity" >/dev/null 2>&1 || true
  sleep 6
  echo "focus: $(task_focus)"
  capture task-cold-launch; shot_b64_full task-cold-launch || true
  task_dump task-cold-launch
  echo "RAM CARD: $(task_texts task-cold-launch 'تطبيق|RAM|رام|ذاكرة')"
  task_dismiss
  capture task-landing
  shot_b64_full task-landing || true
  dump_fresh task-landing >/dev/null 2>&1 || true
  echo "LANDING TEXTS: $(task_texts task-landing '.')"
  echo "RAM CARD AFTER DISMISS: $(task_texts task-landing 'تطبيق|RAM|رام|ذاكرة')"

  # ----- STEP 2: one real stop, with pid evidence -----
  echo; echo '----- STEP 2: stop the target -----'
  task_open_target "$T_VICTIM"
  pid_before=$(adb shell pidof "$T_VICTIM" | tr -d '\r')
  echo "PID BEFORE: ${pid_before:-<none>}"
  echo "FOCUS BEFORE: $(task_focus)"
  shot task-target-running; shot_b64_full task-target-running || true
  task_bring
  T_B64=1
  if task_stop_target task-main "Editor"; then
    echo "stop control reached through $T_SURFACE_SEARCH"
    capture task-target-row; shot_b64_full task-target-row || true
    if true; then
      sleep 2
      echo "focus at the confirmation: $(task_focus)"
      capture task-confirm; shot_b64_full task-confirm || true
      task_dump task-confirm
      echo "CONFIRM TEXT: $(task_texts task-confirm '.')"
      if task_tap task-confirm-yes "تأكيد|موافق|نعم|^OK$|إيقاف"; then
        echo 'confirmation accepted'
      else
        echo 'no confirmation control was reachable; nothing was accepted'
      fi
      for i in 1 2 3 4 5; do
        sleep 3
        pid_after=$(adb shell pidof "$T_VICTIM" | tr -d '\r')
        echo "  after ${i}: $(task_victim_state "$T_VICTIM")"
        [ -z "$pid_after" ] && break
      done
      echo "PID AFTER: ${pid_after:-<none>}"
      capture task-after-stop; shot_b64_full task-after-stop || true
      echo "AFTER STOP: $(task_victim_state "$T_VICTIM")"
      if [ -n "$pid_before" ] && [ -z "$pid_after" ]; then
        echo "VERDICT step2: PASS — the target process is gone (pid $pid_before before, none after); row found on $T_SURFACE"
      else
        echo "VERDICT step2: FINDING — the target process is still there (before=${pid_before:-<none>} after=${pid_after:-<none>}); row found on $T_SURFACE"
      fi
    else
      echo 'NOT MEASURED: no stop action was reachable after the row tap'
    fi
  else
    echo 'NOT MEASURED: the target row was not reachable on the main screen'
  fi

  # ----- STEP 3: cancel must leave the target running -----
  echo; echo '----- STEP 3: the cancel path -----'
  task_open_target "$T_VICTIM"
  pid_before=$(adb shell pidof "$T_VICTIM" | tr -d '\r')
  echo "PID BEFORE CANCEL: ${pid_before:-<none>}"
  task_bring
  T_B64=0
  if task_stop_target task3-main "Editor"; then
    echo "stop control reached through $T_SURFACE_SEARCH (cancel run)"
    if true; then
      sleep 2
      capture task3-confirm; shot_b64_full task3-confirm || true
      task_dump task3-confirm
      echo "CONFIRM TEXT (cancel run): $(task_texts task3-confirm '.')"
      if task_tap task3-cancel "إلغاء|رجوع|Cancel"; then
        echo 'cancel tapped'
      else
        echo 'no cancel control was reachable'
      fi
      sleep 4
      echo "AFTER CANCEL: $(task_victim_state "$T_VICTIM")"
      pid_after=$(adb shell pidof "$T_VICTIM" | tr -d '\r')
      echo "PID AFTER CANCEL: ${pid_after:-<none>}"
      capture task3-after-cancel; shot_b64_full task3-after-cancel || true
      if [ -n "$pid_after" ]; then
        echo 'VERDICT step3: PASS — cancelling left the target running'
      else
        echo 'VERDICT step3: FINDING — the target died even though the confirmation was cancelled'
      fi
    else
      echo 'NOT MEASURED: no stop action was reachable in the cancel run'
    fi
  else
    echo 'NOT MEASURED: the target row was not reachable in the cancel run'
  fi

  # ----- STEP 4: the blocklist gate -----
  echo; echo '----- STEP 4: the blocklist gate -----'
  adb shell am start -a android.settings.SETTINGS >/dev/null 2>&1 || true
  sleep 4
  echo "settings running: pid=$(adb shell pidof com.android.settings | tr -d '\r')"
  adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true
  sleep 2
  task_bring
  if task_stop_target task4-main "الإعدادات"; then
    echo "protected stop control reached through $T_SURFACE_SEARCH"
    capture task4-protected-row; shot_b64_full task4-protected-row || true
    if true; then
      sleep 2
      capture task4-confirm; shot_b64_full task4-confirm || true
      task_dump task4-confirm
      echo "CONFIRM TEXT (protected): $(task_texts task4-confirm '.')"
      task_tap task4-yes "تأكيد|موافق|نعم|^OK$|إيقاف" >/dev/null 2>&1 || true
      sleep 5
      echo "SETTINGS AFTER: pid=$(adb shell pidof com.android.settings | tr -d '\r') | $(adb shell dumpsys package com.android.settings | tr -d '\r' | grep -m1 'stopped=')"
      capture task4-after; shot_b64_full task4-after || true
      echo "BLOCKLIST SCREEN: $(task_texts task4-after '.')"
    else
      echo "BLOCKLIST: the protected app offered no stop action; screen said: $(task_texts task4-main '.')"
    fi
  else
    echo 'NOT MEASURED: the protected app was not listed on the main screen'
  fi

  # ----- logcat -----
  echo; echo '----- logcat, the app and anything about uninstall -----'
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' | grep -aE 'app\.vt|StopService|Accessibility' | tail -40
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' | grep -aiE 'uninstall|محظور|blocklist|blocked' | tail -15
  adb logcat -d -v threadtime 2>/dev/null | tr -d '\r' | grep -a -A25 'FATAL EXCEPTION' | head -40
  return 0
}
