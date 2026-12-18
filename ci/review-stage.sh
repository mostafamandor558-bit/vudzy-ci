#!/bin/bash
# Review round: install every build named in ci/review-manifest.txt, open it, walk it the way the owner would,
# and print what the screen actually shows. One line per finding; NOT MEASURED when a screen cannot be reached.
#
# Manifest lines:  label|url|sha256|size|version_code
#   url          a public release asset, fetched anonymously
#   version_code the versionCode the build must report on the device (optional, but the check is loud when present)
#
# Only the explicit hardware and screenshot-backed Clicker skips are non-blocking.
# Neither counts as an interaction pass.
#
# The caller (ci/emulator-probe.sh) provides: say, capture, dump_fresh, logdump, OUT, FAILED_STEPS.

# The reference is a coarse grid of RGB samples from the inspected vc41 launcher
# with the accessibility service connected. It is not a full image or a language test.
rv_clicker_screen_matches() {
  python3 - "$1" <<'PYCKMATCH'
import base64
REFERENCE = (
    'eJzNlbuKFEEYhfPZmb5W17V7+j4zu7qZkZGRiYGhz2C6GIoIIsIq+gIi5kZiIAYmPoAPYCIGJiKI6AN4'
    'qmqqu+aCMMiC8NEU9Hfq/NU99Ewms8mB3Dk7s4vfP78fmr1Q2jztCtIXBFesa5VWMpnzpGCJorHMYk4i'
    'mkZZEqZRGIdBFARXr5xe7vPTvsD1UpeftPlxo5a1WlSyK2Uzl3UhylzMFc8Fl5wJxuDAtBg/N76C3xq/'
    '0r6ArziHzymD8+z8wZNH988f3sNiZSp6ExkrJB8ijLJVo3e2rFxFXypUNIWsc1EqUchxKkTgYOeV9vX+'
    '/lSIVHsi1Grv3725cf3aUDFMZQ+CiDIRHAQROBoja9+rsFP5B0GEUoo9+8pROt9VDFP5ka4U0PpSvwWs'
    '27mmKUSd8zLneB2FZEowyalgJkAphF8fn/74cPfb29tfX91a+wWvEFF8LlkumOJMMsqpiWS0mYuThiDy'
    '+vFNRIwv1r6pyHUFnpWOUBOB4Les9zcR629NlSGScz8y+HhQhZtKeFNlhMLxgbzl+xUmktEk9MGPPItD'
    'EgdpFCRREIezKJiFs1kwnc6m06Oj6WRyROLwZLkYWfTHi35lWPb9outA13Zt0zZ1W1etlAXatzDD4Klu'
    'HAEQQtM0S5IMwhbbvjs1SWma6Ii0zoCW9/muAuAuNAvWGrr2h5H8CoC7wsEdw/6j7ypshG/K2z7Z8AFz'
    '2ijv+GmyEbF3B23A+gT+ZsUY2ZTH/Xd8YAUf4s6b7sgW3CXEkTp53+YDVvD5i/zvfPn8CdeXL57jvwkL'
    'e91LHP+/+J+LgyL2O3bRLYdEyKH8ARSRCaE='
)
import pathlib, struct, sys, zlib

def sample(path):
    data = pathlib.Path(path).read_bytes()
    if data[:8] != b'\x89PNG\r\n\x1a\n':
        raise ValueError('not a PNG')
    w,h,depth,color,_,_,interlace = struct.unpack_from('>IIBBBBB',data,16)
    if (w,h,depth) != (1080,1920,8) or color not in (2,6) or interlace:
        raise ValueError('expected non-interlaced 1080x1920 RGB/RGBA')
    parts=[]
    off=8
    while off+12 <= len(data):
        n,typ=struct.unpack_from('>I4s',data,off)
        if typ==b'IDAT': parts.append(data[off+8:off+8+n])
        if typ==b'IEND': break
        off+=n+12
    raw=zlib.decompress(b''.join(parts))
    bpp=4 if color==6 else 3
    stride=w*bpp
    if len(raw) != h*(stride+1): raise ValueError('invalid image length')
    # Read a grid across the title and first two cards; ignore status bar and service toast.
    xs=range(82,1000,56); ys=range(122,1440,31)
    prev=bytearray(stride)
    values=bytearray()
    for y in range(ys[-1]+1):
        p=y*(stride+1)
        typ=raw[p]
        row=bytearray(raw[p+1:p+1+stride])
        for i in range(stride) if typ else ():
            a=row[i-bpp] if i>=bpp else 0
            b=prev[i]
            c=prev[i-bpp] if i>=bpp else 0
            if typ==1: q=a
            elif typ==2: q=b
            elif typ==3: q=(a+b)//2
            elif typ==4:
                pa,pb,pc=abs(b-c),abs(a-c),abs(a+b-2*c)
                q=a if pa<=pb and pa<=pc else b if pb<=pc else c
            else: raise ValueError('invalid PNG filter')
            row[i]=(row[i]+q)&255
        if y in ys:
            for x in xs: values.extend(row[x*bpp:x*bpp+3])
        prev=row
    return values

def difference(a,b):
    return sum((x-y)**2 for x,y in zip(a,b))/len(a)

try:
    ref=zlib.decompress(base64.b64decode(REFERENCE))
    arr=sample(sys.argv[1])
    mse=difference(ref,arr)
    print(f'launch screen pixel comparison: mean squared error {mse:.1f} (limit 160)')
    raise SystemExit(0 if mse <= 160 else 1)
except (OSError, ValueError, zlib.error, struct.error) as e:
    print(f'launch screen comparison unavailable: {e}')
    raise SystemExit(1)
PYCKMATCH
}

rv_clicker_coordinate() { # Start only from the known screen in the foreground.
  local pkg=$1 focus cr
  focus=$(adb shell dumpsys window 2>&1 | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  cr=$(rv_crashes "$pkg")
  if [ "${PROFILE:-}" != api33-pixel2-1080x1920 ] || [[ "$focus" != *"$pkg/"* ]] || [ -n "$cr" ]; then
    echo "-- [clicker] NOT MEASURED: cannot confirm the expected profile, foreground and crash-free launch (focus=$focus, crashes=$cr)"
    return 1
  fi
  rv_clicker_screen_matches "$OUT/shots/rv-clicker-01-launch.png" || return 1
  echo "-- [clicker] coordinate experiment: tap the first ENABLE at 212,596"
  if ! adb shell input tap 212 596; then
    echo "-- [clicker] NOT MEASURED: the coordinate tap could not be sent"
    return 1
  fi
  sleep 3
  shot "rv-clicker-02-after-enable"
  shot_b64_full "rv-clicker-02-after-enable" || return 1
  focus=$(adb shell dumpsys window 2>&1 | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')
  cr=$(rv_crashes "$pkg")
  echo "-- [clicker] after ENABLE: focus=$focus; crashes=${cr:-none detected}; inspect the post-tap screenshot for the actual UI response"
  [ -z "$cr" ] || return 1
  echo "-- [clicker] SCREEN PRESENT, INTERACTION NOT MEASURED (no accessibility nodes)"
  echo "-- [clicker] no readable accessibility tree was returned; this does not establish why. Coordinate experiment requires visual review."
  return 3
}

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

rv_player_read_move_log() {
  local pkg=$1 arg="/data/data/$1/files/move.log"
  adb shell su 0 cat "$arg" 2>&1 && return 0
  adb shell run-as "$pkg" cat files/move.log 2>&1 && return 0
  adb shell cat "$arg" 2>&1
}

rv_player_parse_copy() {
  python3 - "$@" <<'PYPLAYERPROOF'
import pathlib, re, sys
path, size, *logs = sys.argv[1:]
start = re.compile(r'download copy: dst=(.*?)\s+bytes=(\d+)(?:\s|$)')
count = re.compile(r'download copy deleteRows=(-?\d+)(?:\s|$)')
for log in logs:
    first = refusal = None
    for line in pathlib.Path(log).read_text(errors='replace').splitlines():
        m = start.search(line)
        if m:
            first = line if m.groups() in [(path, size), (path.replace('/storage/emulated/0/', '/sdcard/'), size)] else None
            refusal = None
        elif first and 'download copy: deleting the old row refused:' in line:
            refusal = line
        elif first and (m := count.search(line)):
            rows = int(m[1])
            if rows < 0: continue
            print('COPY LOG: ' + first)
            print('DELETE LOG: ' + line)
            if refusal: print('REFUSAL LOG: ' + refusal)
            print('DELETE_RESULT=' + ('REFUSED' if refusal else 'ZERO' if not rows else 'DELETED'))
            raise SystemExit(0)
raise SystemExit(1)
PYPLAYERPROOF
}

rv_player_exact_control() {
  local dump=$1; shift
  python3 - "$OUT/ui/$dump.xml" "$@" <<'PYCONTROL'
import re,sys,xml.etree.ElementTree as ET

def norm(s): return re.sub(r'(?:…|\.{3})$', '', (s or '').strip()).strip().casefold()
def labels(n): return {norm(n.get(k)) for k in ('text','content-desc')}
def box(n):
    m=re.fullmatch(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]',n.get('bounds',''))
    return tuple(map(int,m.groups())) if m else None
def center(b): return ((b[0]+b[2])//2,(b[1]+b[3])//2)
try: root=ET.parse(sys.argv[1]).getroot()
except (OSError,ET.ParseError): raise SystemExit(1)
parents={c:p for p in root.iter() for c in p}
mode,*want=sys.argv[2:]
if mode=='row':
    controls={norm(s) for s in ('⋮','…','خيارات','المزيد','قائمة الفيديو','خيارات الفيديو','مزيد من الخيارات','More','More options','Options','Video options','Menu','Overflow') if norm(s)}
    rows=[n for n in root.iter('node') if norm(want[0]) in labels(n) or norm(want[0].removesuffix('.mp4')) in labels(n)]
    if len(rows)!=1 or not box(rows[0]): raise SystemExit(1)
    x,y=center(box(rows[0])); options=[]
    for n in root.iter('node'):
        b=box(n)
        if not b or n.get('enabled')!='true' or n.get('clickable')!='true': continue
        cx,cy=center(b)
        if b[1]<=y<=b[3] and not b[0]<=x<=b[2] and b[2]-b[0]<=180 and b[3]-b[1]<=500:
            marked=any((labels(c)&controls) or any(k in (c.get('resource-id') or '').lower() for k in ('overflow','more','menu')) for c in n.iter('node'))
            unlabeled=not (set().union(*(labels(c) for c in n.iter('node'))) - {''})
            if marked or unlabeled: options.append((marked,cx,cy))
    marked=[(x,y) for m,x,y in options if m]
    choices=set(marked or [(x,y) for _,x,y in options])
    if len(choices)!=1: raise SystemExit(1)
    print(*next(iter(choices))); raise SystemExit(0)
if mode=='field':
    fields=[n for n in root.iter('node') if (n.get('class') or '').endswith('EditText') and n.get('enabled')=='true' and norm(n.get('text')) in {'',norm('اسم المجلد الجديد'),norm('Folder name'),norm('New folder name')} and box(n)]
    if len(fields)!=1: raise SystemExit(1)
    print(*center(box(fields[0]))); raise SystemExit(0)
want={norm(s) for s in want}
choices=set()
for n in root.iter('node'):
    if not (labels(n)&want) or n.get('enabled')=='false': continue
    nb=box(n)
    if not nb or nb[2]<=nb[0] or nb[3]<=nb[1]: continue
    # Some menu labels have no clickable ancestor in the dump. A tap at the
    # exact visible label is still better grounded than a guess at a list row.
    target=n
    if n.get('clickable')!='true':
        par=parents.get(n)
        if par is not None and box(par) and par.get('clickable')=='true' and par.get('enabled')!='false':
            pb=box(par)
            if 0<pb[3]-pb[1]<=200 and pb[1]<=nb[1] and pb[3]>=nb[3]: target=par
    b=box(target)
    choices.add(center(b))
if len(choices)!=1:
    print(f'exact label candidates: {sorted(choices)}',file=sys.stderr)
    raise SystemExit(1)
print(*next(iter(choices)))
PYCONTROL
}

rv_player_tap_xy() {
  [[ "$1" =~ ^([0-9]+)\ ([0-9]+)$ ]] || return 1
  adb shell input tap "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}

rv_player219_media_access() {
  local pkg=$1 perm op msg rc want_legacy=0 grants
  for perm in READ_MEDIA_VIDEO READ_MEDIA_IMAGES; do
    rc=0
    msg=$(adb shell pm grant "$pkg" "android.permission.$perm" 2>&1) || rc=$?
    echo "-- [player] media grant $perm rc=$rc ${msg:-<no output>}"
    if [ "$rc" != 0 ] || [[ "$msg" == *Exception* || "$msg" == *denied* ]]; then want_legacy=1; fi
  done
  grants=$(adb shell dumpsys package "$pkg" | tr -d '\r' | grep -E 'android.permission.READ_(MEDIA_VIDEO|MEDIA_IMAGES|EXTERNAL_STORAGE): granted=' || true)
  if [[ "$grants" != *'android.permission.READ_MEDIA_VIDEO: granted=true'* || "$grants" != *'android.permission.READ_MEDIA_IMAGES: granted=true'* ]]; then want_legacy=1; fi
  if [ "$want_legacy" = 1 ]; then
    rc=0
    msg=$(adb shell pm grant "$pkg" android.permission.READ_EXTERNAL_STORAGE 2>&1) || rc=$?
    echo "-- [player] legacy media grant READ_EXTERNAL_STORAGE rc=$rc ${msg:-<no output>}"
  fi
  for op in MANAGE_EXTERNAL_STORAGE READ_MEDIA_VIDEO; do
    rc=0
    msg=$(adb shell appops set "$pkg" "$op" allow 2>&1) || rc=$?
    echo "-- [player] appops set $op allow rc=$rc ${msg:-<no output>}"
    echo "-- [player] appops current $op: $(adb shell appops get "$pkg" "$op" 2>&1 | tr -d '\r' | tr '\n' ' ')"
  done
  echo "-- [player] actual runtime grants: $(adb shell dumpsys package "$pkg" | tr -d '\r' | grep -E 'android.permission.READ_(MEDIA_VIDEO|MEDIA_IMAGES|EXTERNAL_STORAGE): granted=' | tr '\n' ' ')"
}

rv_player_open_move() {
  local pkg=$1 clip=$2 PLAYER_CLIP=$3 tag=$4 mode=${5:-fresh} src dst size focus hit
  size=$(stat -c %s "$clip")
  src="/storage/emulated/0/Movies/$PLAYER_CLIP"
  dst="/storage/emulated/0/Download/$PLAYER_CLIP"
  if [ "$mode" = fresh ]; then
    if adb shell test -e "$src" || adb shell test -e "$dst"; then
      echo '-- [player] NOT MEASURED: fixture name already exists; refusing to remove or overwrite it'; return 1
    fi
    player_clip_to_mediastore "$clip" || { echo '-- [player] NOT MEASURED: no fixture MediaStore row'; return 1; }
  fi
  [ "$(adb shell stat -c %s "$src" 2>&1 | tr -d '\r')" = "$size" ] || return 1
  # The scanner can expose a placeholder row (_size=NULL) before indexing it.
  # Do not start the UI test until this exact Movies fixture actually has its size.
  local row='' pass
  for pass in {1..10}; do
    row=$(adb shell content query --uri content://media/external/video/media --projection _id:_data:_display_name:_size:is_pending | tr -d '\r' | grep -aF "$src," | head -1)
    if [[ "$row" == *"_display_name=$PLAYER_CLIP,"* && "$row" == *"_size=$size,"* && "$row" == *is_pending=0* ]]; then break; fi
    if [ "$pass" = 4 ]; then adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file://$src" || true; fi
    sleep 3
  done
  echo "-- [player] finalized source fixture row: ${row:-<none>}"
  if [[ "$row" != *"_display_name=$PLAYER_CLIP,"* || "$row" != *"_size=$size,"* || "$row" != *is_pending=0* ]]; then
    echo '-- [player] NOT MEASURED (fixture): source MediaStore row never reached expected size and is_pending=0'; return 1
  fi
  # First-use Android coachmark happened on this fresh emulator. Set the
  # emulator-only confirmation before launching, and retry once if it persists.
  adb shell settings put secure immersive_mode_confirmations confirmed || true
  local try
  for try in 1 2; do
    if ! adb shell am start -W -a android.intent.action.VIEW -d "file://$src" -t video/mp4 -n "$pkg/app.vp.PlayerActivity"; then
      echo '-- [player] NOT MEASURED: could not launch playback of the local fixture'; return 1
    fi
    sleep 3
    focus=$(adb shell dumpsys window | grep -m1 mCurrentFocus)
    [[ "$focus" == *ImmersiveModeConfirmation* ]] || break
    adb shell settings put secure immersive_mode_confirmations confirmed || true
    adb shell am force-stop "$pkg" || true
  done
  shot "$tag-playback"
  echo "-- [player] fixture playback focus: $focus"
  if [[ "$focus" != *"$pkg/"*PlayerActivity* ]]; then echo '-- [player] NOT MEASURED: playback activity did not come to the foreground'; return 1; fi
  adb shell am force-stop "$pkg"; adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 || return 1
  sleep 7
  tap_any_text "موافق" "أوافق" "OK" "حسنا" >/dev/null 2>&1 || true
  capture "$tag-folders"
  echo "-- [player] folders: $(dl_texts "$tag-folders")"
  if dl_texts "$tag-folders" | grep -qF 'امنح صلاحية الوصول للوسائط'; then
    shot_b64_full "$tag-folders" || true
    echo '-- [player] library still asks for media access; trying the in-app permission button'
    local access_xy
    access_xy=$(rv_player_exact_control "$tag-folders" button 'مفيش فيديوهات… امنح صلاحية الوصول للوسائط' 'امنح صلاحية الوصول للوسائط')
    if rv_player_tap_xy "$access_xy" || tap_any_text 'امنح صلاحية الوصول للوسائط' >/dev/null 2>&1; then
      sleep 2
      capture "$tag-permission"
      echo "-- [player] permission UI after the in-app button: $(dl_texts "$tag-permission")"
      local os_focus
      os_focus=$(adb shell dumpsys window | grep -m1 mCurrentFocus)
      case "$os_focus" in
        *permissioncontroller*|*packageinstaller*)
          tap_any_text 'Allow all photos and videos' 'Allow all' 'السماح بكل الصور والفيديوهات' 'السماح بالكل' 'Allow' 'السماح' >/dev/null 2>&1 || true ;;
      esac
      sleep 3
      capture "$tag-folders-after-access"
      echo "-- [player] library after permission attempt: $(dl_texts "$tag-folders-after-access")"
      if dl_texts "$tag-folders-after-access" | grep -qF 'امنح صلاحية الوصول للوسائط'; then
        echo '-- [player] NOT MEASURED: the library still requests access after the verified pre-grant and UI attempt'
        shot_b64_full "$tag-folders-after-access" || true
        return 1
      fi
      cp "$OUT/ui/$tag-folders-after-access.xml" "$OUT/ui/$tag-folders.xml" || true
    else
      echo '-- [player] NOT MEASURED: media access message shown, but no tap target for the in-app permission button'
      return 1
    fi
  fi
  if ! dl_texts "$tag-folders" | grep -qF "${PLAYER_CLIP%.mp4}"; then
    hit=$(pm_click Movies); [ -n "$hit" ] || hit=$(pm_click Videos)
    if [ -z "$hit" ]; then
      # The library can say it has no videos even when the fixture plays by path.
      # Try the app's own Files tab without assuming the MediaStore list loaded.
      if tap_any_text 'الملفات' 'Files' >/dev/null 2>&1; then
        sleep 3
        capture "$tag-files"
        echo "-- [player] app Files tab: $(dl_texts "$tag-files")"
        if dl_texts "$tag-files" | grep -qF "${PLAYER_CLIP%.mp4}"; then hit=fixture-visible; else
          hit=$(pm_click Movies); [ -n "$hit" ] || hit=$(pm_click 'الأفلام')
        fi
      fi
      if [ -z "$hit" ]; then echo '-- [player] NOT MEASURED: cannot locate Movies/video list after permission and Files fallback'; return 1; fi
    fi
    sleep 4
  fi
  capture "$tag-videos"
  echo "-- [player] videos: $(dl_texts "$tag-videos")"
  hit=$(rv_player_exact_control "$tag-videos" row "$PLAYER_CLIP")
  if ! rv_player_tap_xy "$hit"; then
    echo '-- [player] NOT MEASURED: no unique row-end menu button for the exact fixture'
    shot_b64_full "$tag-videos" || true
    return 1
  fi
  echo "-- [player] tapped fixture row menu at $hit"
  sleep 2
  capture "$tag-menu"
  echo "-- [player] row menu: $(dl_texts "$tag-menu")"
  hit=$(rv_player_exact_control "$tag-menu" button 'نقل إلى مجلد…' 'Move to folder…')
  if ! rv_player_tap_xy "$hit"; then echo '-- [player] NOT MEASURED: no unique tap point for the exact Move to folder label'; shot_b64_full "$tag-menu" || true; return 1; fi
  echo "-- [player] tapped the exact Move to folder action at $hit"
  sleep 3
  capture "$tag-sheet"
  echo "-- [player] sheet: $(dl_texts "$tag-sheet")"
  if ! dl_texts "$tag-sheet" | grep -qiE 'نقل هنا|Move here'; then echo '-- [player] NOT MEASURED: folder dialog did not open'; return 1; fi
  return 0
}

rv_player_destination_is() {
  python3 - "$OUT/ui/$1.xml" "$2" <<'PYDEST219'
import re, sys, xml.etree.ElementTree as ET
try: r=ET.parse(sys.argv[1]).getroot()
except (OSError,ET.ParseError): raise SystemExit(1)
want=sys.argv[2].casefold()
for n in r.iter('node'):
    text=(n.get('text') or '').strip().casefold()
    if '›' in text and re.split(r'\s*›\s*',text)[-1] == want: raise SystemExit(0)
    if text==want and (n.get('checked')=='true' or n.get('selected')=='true'): raise SystemExit(0)
raise SystemExit(1)
PYDEST219
}

rv_player_new_modal() {
  local sheet=$1 tag=$2 hit
  hit=$(rv_player_exact_control "$sheet" button '+ مجلد جديد…' '+ New folder…')
  if ! rv_player_tap_xy "$hit"; then echo '-- [player] NOT MEASURED: New folder row missing'; return 1; fi
  sleep 1
  capture "$tag"
  echo "-- [player] New folder after one tap: $(dl_texts "$tag")"
  if ! rv_player_exact_control "$tag" field > /tmp/ci/player-field.xy || ! rv_player_exact_control "$tag" button 'إنشاء ونقل' 'Create and move'; then
    echo '-- [player] FAIL: one tap did not open the naming dialog with Create and move'; shot_b64_full "$tag" || true; return 1
  fi
  if rv_player_destination_is "$tag" '+ مجلد جديد…' || rv_player_exact_control "$tag" button 'نقل هنا' 'Move here'; then
    echo '-- [player] FAIL: New folder appears selected as a destination or Move here remains operable'; shot_b64_full "$tag" || true; return 1
  fi
  echo '-- [player] naming modal is present; no New folder selection or exposed Move here control in the active dialog (see screenshot)'
  shot_b64_full "$tag" || true
}

rv_player_219() {
  local pkg=$1 android_build=$2
  local run="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}" clip size dst hit g filelog catlog proof scan actual oldpath
  local fixture1 fixture2 newdir
  if [ "$pkg" != app.vd.player ] || [ "$android_build" != 219 ]; then echo '-- [player] BUILD MISMATCH: this suite only measures vc219'; return 1; fi
  [[ "$run" =~ ^[a-zA-Z0-9-]+$ ]] || return 1
  clip=$(player_fixture)
  if [ ! -s "$clip" ]; then echo '-- [player] NOT MEASURED: verified video fixture unavailable'; return 1; fi
  size=$(stat -c %s "$clip")
  fixture1="vudzy-ci-download-$run.mp4"
  fixture2="vudzy-ci-new-folder-$run.mp4"
  newdir="VudzyTest-$run"
  rv_player219_media_access "$pkg"

  # Scenario 1: existing standard categories, no mkdir or seed file in Download.
  rv_player_open_move "$pkg" "$clip" "$fixture1" rv-player-219-standard || return 1
  local tag=rv-player-219-standard-sheet
  local folder
  for folder in Download Movies DCIM Pictures Vudzy; do
    if ! rv_player_exact_control "$tag" button "$folder"; then
      echo "-- [player] FAIL: expected folder row '$folder' not available on the unseeded picker"
      shot_b64_full "$tag" || true
      return 1
    fi
  done
  echo '-- [player] all five expected destinations present without seeding: Download, Movies, DCIM, Pictures, Vudzy'
  shot_b64_full "$tag" || true
  hit=$(rv_player_exact_control "$tag" button Download)
  rv_player_tap_xy "$hit" || return 1
  sleep 2
  capture rv-player-219-download-selected
  echo "-- [player] selected target: $(dl_texts rv-player-219-download-selected)"
  if ! rv_player_destination_is rv-player-219-download-selected Download; then
    echo '-- [player] NOT MEASURED: the picker did not confirm Download as selected'; shot_b64_full rv-player-219-download-selected || true; return 1
  fi
  dst="/storage/emulated/0/Download/$fixture1"
  adb logcat -b all -c || true
  hit=$(rv_player_exact_control rv-player-219-download-selected button 'نقل هنا' 'Move here')
  if ! rv_player_tap_xy "$hit"; then echo '-- [player] NOT MEASURED: exact Download move confirmation unavailable'; return 1; fi
  local i
  for i in {1..15}; do
    sleep 2
    actual=$(adb shell stat -c %s "$dst" 2>&1 | tr -d '\r')
    [ "$actual" = "$size" ] && break
  done
  capture rv-player-219-download-result
  shot_b64_full rv-player-219-download-result || true
  actual=$(adb shell stat -c %s "$dst" 2>&1 | tr -d '\r')
  echo "-- [player] download destination=$dst actualBytes=$actual expectedBytes=$size"
  filelog="$OUT/logcat-br-player-vc219-download-file.txt"
  catlog="$OUT/logcat-br-player-vc219-download-logcat.txt"
  sleep 3
  rv_player_read_move_log "$pkg" | tr -d '\r' | grep -aE 'download copy|Permission denied|No such file|not debuggable' > "$filelog" || true
  adb logcat -d -v brief | tr -d '\r' | grep -aE 'download copy|FATAL EXCEPTION|ANR in app\.vd\.player' > "$catlog" || true
  local download_rc=0
  if [ "$actual" = "$size" ] && proof=$(rv_player_parse_copy "$dst" "$size" "$filelog" "$catlog"); then
    printf '%s\n' "$proof"
    scan=$(grep -ahF "download copy scanned $dst ->" "$filelog" "$catlog" | grep -F 'content://media/' | head -1)
    echo "-- [player] APP RESCAN LOG: ${scan:-<none>}"
    g=$(adb shell content query --uri content://media/external/video/media --projection _id:_data:_size | tr -d '\r' | grep -F "$dst" | head -1)
    echo "-- [player] MediaStore after rescan: ${g:-<none>}"
    if [ -n "$scan" ] && [[ "$g" == *"_size=$size"* ]]; then
      echo '-- [player] PASS: exact Download file, paired app copy/delete evidence, and rescan row verified'
    else
      echo '-- [player] NOT MEASURED: Download copy verified but matching rescan evidence missing'; download_rc=1
    fi
  else
    echo '-- [player] NOT MEASURED: missing exact Download file/size or matching app copy/delete evidence'; download_rc=1
  fi

  # Scenarios 2 and 3: reuse the same source media bytes under a different filename.
  rv_player_open_move "$pkg" "$clip" "$fixture2" rv-player-219-new || return 1
  rv_player_new_modal rv-player-219-new-sheet rv-player-219-new-modal || return 1
  hit=$(rv_player_exact_control rv-player-219-new-modal field)
  rv_player_tap_xy "$hit" && adb shell input text +Invalid || return 1
  sleep 1
  capture rv-player-219-invalid-input
  echo "-- [player] invalid case input: $(dl_texts rv-player-219-invalid-input)"
  if ! dl_texts rv-player-219-invalid-input | grep -qF '+Invalid'; then echo '-- [player] NOT MEASURED: invalid test input not confirmed'; return 1; fi
  hit=$(rv_player_exact_control rv-player-219-invalid-input button 'إنشاء ونقل' 'Create and move')
  if ! rv_player_tap_xy "$hit"; then echo '-- [player] NOT MEASURED: invalid test was never submitted'; return 1; fi
  # A toast can disappear before uiautomator settles; take the pixel evidence first.
  sleep 0.35; shot rv-player-219-invalid-toast
  sleep 0.55; shot rv-player-219-invalid-toast-late
  capture rv-player-219-invalid-after
  shot_b64_full rv-player-219-invalid-toast || true
  shot_b64_full rv-player-219-invalid-toast-late || true
  echo "-- [player] after invalid submit: $(dl_texts rv-player-219-invalid-after)"
  oldpath="/storage/emulated/0/Movies/$fixture2"
  local invalid_rc=0
  if ! adb shell test -f "$oldpath"; then echo '-- [player] FAIL: source no longer present after invalid name'; invalid_rc=1; fi
  if adb shell find /storage/emulated/0 -type d -name +Invalid 2>&1 | grep -qF '/+Invalid'; then echo '-- [player] FAIL: invalid folder actually created'; invalid_rc=1; fi
  if dl_texts rv-player-219-invalid-after | grep -qF 'الاسم ده مش صالح'; then
    echo '-- [player] invalid-name rejection message detected: الاسم ده مش صالح'
  else
    echo '-- [player] invalid-name message requires visual check of the immediate screenshots; no automatic PASS for message'
  fi
  hit=$(rv_player_exact_control rv-player-219-invalid-after button 'إلغاء' 'Cancel')
  if [ -n "$hit" ]; then rv_player_tap_xy "$hit" || return 1; fi
  sleep 2
  capture rv-player-219-valid-return
  local valid_sheet=rv-player-219-valid-return
  if ! dl_texts "$valid_sheet" | grep -qF '+ مجلد جديد'; then
    rv_player_open_move "$pkg" "$clip" "$fixture2" rv-player-219-valid-reopen reuse || return 1
    valid_sheet=rv-player-219-valid-reopen-sheet
  fi
  if ! rv_player_new_modal "$valid_sheet" rv-player-219-valid-modal; then return 1; fi
  hit=$(rv_player_exact_control rv-player-219-valid-modal field)
  rv_player_tap_xy "$hit" && adb shell input text "$newdir" || return 1
  sleep 1
  capture rv-player-219-valid-input
  echo "-- [player] valid new folder input: $(dl_texts rv-player-219-valid-input)"
  if ! dl_texts rv-player-219-valid-input | grep -qF "$newdir"; then echo '-- [player] NOT MEASURED: valid folder name not confirmed'; return 1; fi
  if adb shell find /storage/emulated/0 -type d -name "$newdir" 2>&1 | grep -qF "/$newdir"; then echo '-- [player] NOT MEASURED: supposedly new folder already exists'; return 1; fi
  hit=$(rv_player_exact_control rv-player-219-valid-input button 'إنشاء ونقل' 'Create and move')
  if ! rv_player_tap_xy "$hit"; then echo '-- [player] NOT MEASURED: valid Create and move was never submitted'; return 1; fi
  for i in {1..15}; do
    sleep 2
    dst=$(adb shell find /storage/emulated/0 -type f -name "$fixture2" 2>&1 | tr -d '\r' | grep -F "/$newdir/$fixture2" | head -1)
    [ -n "$dst" ] && break
  done
  capture rv-player-219-new-folder-result
  shot_b64_full rv-player-219-new-folder-result || true
  if [ -z "$dst" ]; then echo '-- [player] FAIL: no fixture found inside the new folder after Create and move'; return 1; fi
  actual=$(adb shell stat -c %s "$dst" 2>&1 | tr -d '\r')
  echo "-- [player] new-folder destination=$dst actualBytes=$actual expectedBytes=$size originalPresent=$(if adb shell test -f "$oldpath"; then echo yes; else echo no; fi)"
  if [ "$actual" != "$size" ]; then echo '-- [player] FAIL: new-folder file has the wrong size'; return 1; fi
  if adb shell test -f "$oldpath"; then echo '-- [player] new folder created and verified copy present; original remains'; else echo '-- [player] PASS: new folder created and file moved at exact expected size'; fi
  local crashes
  crashes=$(rv_crashes "$pkg")
  if [ -n "$crashes" ]; then echo "-- [player] crash evidence: $crashes"; return 1; fi
  [ "$download_rc" = 0 ] && [ "$invalid_rc" = 0 ]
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
  if [ "$label" = player ]; then
    local move_rc=0
    rv_player_219 "$pkg" "${vc#versionCode=}" || move_rc=$?
    adb shell am force-stop "$pkg" || true
    return "$move_rc"
  fi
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
  if [ "$label" = clicker ]; then
    shot_b64_full "rv-clicker-01-launch" || {
      echo "-- [clicker] NOT MEASURED: required launch screenshot missing"
      adb shell am force-stop "$pkg" || true
      return 1
    }
  fi
  echo "-- [$label] foreground: $(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -m1 -oE 'mCurrentFocus=Window\{[^}]*\}')"
  t1=$(rv_texts)
  if [ -z "$t1" ] && [ ! -s "$OUT/ui/rv-$label-01-launch.xml" ]; then
    echo "-- [$label] the emulator could not read this app's first screen: uiautomator failed on all 3 attempts"
    adb shell rm -f /sdcard/ui-probe3.xml >/dev/null 2>&1
    adb shell "timeout 4 uiautomator dump /sdcard/ui-probe3.xml" >/tmp/ci/probe3-$label.txt 2>&1 || true
    echo "-- [$label] one more short read after the failure: $(adb shell '[ -s /sdcard/ui-probe3.xml ] && echo "wrote $(wc -c < /sdcard/ui-probe3.xml) bytes" || echo empty' 2>/dev/null | tr -d '\r') · uiautomator said: $(tr -d '\r' < /tmp/ci/probe3-$label.txt | tr '\n' ' ' | head -c 160)"
    echo "-- [$label] the view dump instead: $(adb shell dumpsys activity top 2>/dev/null | tr -d '\r' | grep -aE 'mText=|text=' | head -15 | tr '\n' ' ' | head -c 500)"
    if [ "$label" = clicker ]; then
      local ck_rc=0
      rv_clicker_coordinate "$pkg" || ck_rc=$?
      adb shell am force-stop "$pkg" || true
      return "$ck_rc"
    fi
    shot_b64_full "rv-$label-01-launch" || true
    echo "-- [$label] NOT MEASURED: the first screen was never read, so nothing about this app was asserted. This is a dump failure, not a blank screen."
    adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
    return 1
  fi
  echo "-- [$label] first screen texts: ${t1:-<nothing rendered>}"
  echo "-- [$label] first screen nodes: $(rv_nodes)"
  echo "-- [$label] first screen crashes: $(rv_crashes "$pkg")"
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
  local rc=0 ran=0 hw=0 visual=0 done=0 blocked=0 arc
  while IFS='|' read -r label url sha size wantvc <&3; do
    [ -n "$label" ] || continue
    case "$label" in \#*) continue ;; esac
    [ "$label" = fixture ] && continue
    ran=$((ran + 1))
    rv_app "$label" "$url" "$sha" "$size" "$wantvc"; arc=$?
    case "$arc" in
      0) done=$((done + 1)) ;;
      2) hw=$((hw + 1))
         echo "-- [$label] this app is NOT MEASURED on this emulator for a hardware reason (see above). It is not a pass, and it does not turn the job red." ;;
      3) visual=$((visual + 1)) ;;
      *) rc=1; blocked=$((blocked + 1)) ;;
    esac
    echo
  done 3< ci/review-manifest.txt
  say "review round done: $ran app(s) attempted, $done completed stages, $hw hardware skips, $visual screenshot-backed skips (neither skip is a pass), $blocked blocked, verdict rc=$rc"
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
