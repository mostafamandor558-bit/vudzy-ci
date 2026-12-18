#!/usr/bin/env bash
# Fresh CI emulator only. No account, consent, default-browser or permission actions.
set -uo pipefail
export LC_ALL=C.UTF-8
pkg=com.brave.browser
src=https://github.com/brave/brave-browser/releases/download/v1.101.67/BraveMonox64.apk
expected=5fa7aaea5dbd53a69ae97e4dadc3af57d7772deac3fec933a7d7d93c218a7bec
size=408709348
out=${1:-/tmp/brave-inspection}
mkdir -p "$out"; work=$(mktemp -d)
status="$out/status.txt"
: > "$status"
owned=0
version=unknown
note(){
  case "$1" in
    ACTIVITY:*|PASS:*|FAIL:*|NOT\ MEASURED*) printf '%s\n' "$*" >> "$status" ;;
  esac
}
finish(){
  if [ "$owned" = 1 ]; then adb shell am force-stop "$pkg" >/dev/null 2>&1 || true; fi
  printf 'APP: %s\n' "$pkg"
  [ "$version" = unknown ] || printf 'VERSION: %s\n' "$version"
  if [ -s "$status" ]; then cat "$status"; else printf 'NOT MEASURED\n'; fi
  rm -rf "$work"
}
trap finish EXIT
stop(){ note 'NOT MEASURED'; exit 1; }
focus(){ adb shell dumpsys window | grep -m1 -oE "$pkg/[^[:space:]]+" | tr -d '\r'; }
inspect_xml(){
  python3 - "$@" <<'PYUI'
import re,sys,xml.etree.ElementTree as ET
f,mode,*wanted=sys.argv[1:]
try: r=ET.parse(f).getroot()
except (OSError,ET.ParseError): raise SystemExit(1)
nodes=list(r.iter('node')); parents={c:p for p in nodes for c in p}
def norm(s): return (s or '').strip().casefold()
def vals(n): return [str(n.get('text') or '').strip(),str(n.get('content-desc') or '').strip()]
def box(n):
 m=re.fullmatch(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]',n.get('bounds','')); return tuple(map(int,m.groups())) if m else None
if mode=='text':
 for text in dict.fromkeys(x for n in nodes for x in vals(n) if x): print(text.replace('\n',' '))
 raise SystemExit(0)
if mode=='gate':
 pattern=r'\b(accept and continue|agree and continue|terms of (service|use)|privacy notice|sign in to continue|consent|allow notifications)\b'
 raise SystemExit(0 if any(re.search(pattern,x,re.I) for n in nodes for x in vals(n)) else 1)
want={norm(v) for v in wanted}; options=set()
for n in nodes:
 if not (want & set(map(norm,vals(n)))): continue
 target=n
 while target is not None and target.get('clickable')!='true': target=parents.get(target)
 b=box(target) if target is not None and target.get('enabled')!='false' else None
 if b and b[2]>b[0] and b[3]>b[1]: options.add(((b[0]+b[2])//2,(b[1]+b[3])//2))
if len(options)!=1: raise SystemExit(1)
print(*next(iter(options)))
PYUI
}
record(){
  local label=$1 remote=/sdcard/brave-ci-window.xml i activity
  adb exec-out screencap -p > "$out/$label.png" || return 1
  LAST="$out/$label.xml"
  for i in 1 2; do
    adb shell rm -f "$remote" >/dev/null 2>&1 || true
    timeout 14 adb shell uiautomator dump "$remote" > "$work/dump.txt" 2>&1 || true
    adb exec-out cat "$remote" > "$LAST" 2>> "$work/dump.txt" || true
    if inspect_xml "$LAST" text > "$out/$label.txt"; then break; fi
  done
  if [ ! -s "$out/$label.txt" ]; then cp "$work/dump.txt" "$out/$label.txt"; fi
  activity=$(focus || true)
  if [[ "$activity" == "$pkg/"* ]]; then note "ACTIVITY: $activity"; fi
}
nav(){
  local xy
  [[ $(focus) == *"$pkg/"* ]] || return 1
  if inspect_xml "$LAST" gate; then return 1; fi
  xy=$(inspect_xml "$LAST" button "$@") || return 1
  [[ "$xy" =~ ^([0-9]+)\ ([0-9]+)$ ]] || return 1
  adb shell input tap "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}
launch(){ adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 && sleep 5; }
open_settings(){
  local prefix=$1 i page
  record "$prefix-browser" || return 1
  for i in 1 2 3; do
    if inspect_xml "$LAST" gate; then return 1; fi
    if nav 'More options' 'Customize and control Brave' 'Menu' 'Settings and more' '⋮'; then
      sleep 2; record "$prefix-menu" || return 1
      for page in 1 2 3; do
        if nav 'Settings' 'الإعدادات'; then sleep 2; record "$prefix-settings"; return $?; fi
        inspect_xml "$LAST" gate && return 1
        adb shell input swipe "$((W * 72 / 100))" "$((H * 80 / 100))" "$((W * 72 / 100))" "$((H * 40 / 100))" 350 || return 1
        sleep 1; record "$prefix-menu-page-$page" || return 1
      done
      return 1
    fi
    # Only decline/dismiss optional onboarding; never accept or advance an agreement.
    if ! nav 'Skip' 'No thanks' 'Not now' 'Maybe later' 'تخطي' 'لا شكرًا' 'ليس الآن'; then return 1; fi
    sleep 2; record "$prefix-optional-dismissed-$i" || return 1
  done
  return 1
}
scan_section(){
  local label=$1; shift; local i previous current
  for i in 0 1 2 3 4; do
    if nav "$@"; then
      sleep 2; record "$label-01" || return 1
      if ! grep -Fxqi -e "$1" "$out/$label-01.txt"; then
        local v matched=0
        for v in "$@"; do if grep -Fxqi -e "$v" "$out/$label-01.txt"; then matched=1; fi; done
        [ "$matched" = 1 ] || { note 'NOT MEASURED'; return 1; }
      fi
      for i in 2 3 4 5; do
        previous=$LAST; adb shell input swipe "$((W / 2))" "$((H * 78 / 100))" "$((W / 2))" "$((H * 35 / 100))" 350 || return 1
        sleep 1; record "$label-0$i" || return 1; current=$LAST
        if cmp -s "${previous%.xml}.txt" "${current%.xml}.txt"; then break; fi
      done
      note 'PASS: section inspected'; return 0
    fi
    inspect_xml "$LAST" gate && return 1
    adb shell input swipe "$((W / 2))" "$((H * 78 / 100))" "$((W / 2))" "$((H * 35 / 100))" 350 || return 1
    sleep 1; record "$label-search-$i" || return 1
  done
  return 1
}
[[ $(adb shell getprop ro.product.cpu.abilist) == *x86_64* ]] || stop 'emulator does not advertise x86_64'
if adb shell pm path "$pkg" | grep -q '^package:'; then stop 'Brave already exists on this emulator; need fresh state'; fi
curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 --max-time 900 -o "$work/BraveMonox64.apk" "$src" || stop 'official APK download failed'
[[ $(stat -c%s "$work/BraveMonox64.apk") == "$size" && $(sha256sum "$work/BraveMonox64.apk" | cut -d' ' -f1) == "$expected" ]] || stop 'official APK size/digest mismatch'
adb install "$work/BraveMonox64.apk" >/dev/null 2>&1 || stop 'installation failed'
owned=1
path=$(adb shell pm path "$pkg" | tr -d '\r' | sed -n 's/^package://p' | head -1)
[ -n "$path" ] && adb pull "$path" "$work/device.apk" >/dev/null 2>&1 || stop 'could not verify installed APK'
[[ $(sha256sum "$work/device.apk" | cut -d' ' -f1) == "$expected" ]] || stop 'installed digest did not match official APK'
version=$(adb shell dumpsys package "$pkg" | grep -m1 versionName= | tr -d '\r')
version=${version#*=}
note "PASS: app version verified"
res=$(adb shell wm size | tr -d '\r' | sed -nE 's/.* ([0-9]+x[0-9]+)$/\1/p' | tail -1)
[[ "$res" =~ ^([0-9]+)x([0-9]+)$ ]] || stop 'screen size not available'
W=${BASH_REMATCH[1]}; H=${BASH_REMATCH[2]}
launch || stop 'Brave could not be launched'
record 00-startup || stop 'startup evidence unavailable'
[[ $(focus) == *"$pkg/"* ]] || stop 'Brave did not reach foreground'
if inspect_xml "$LAST" gate; then stop 'onboarding asked for consent or sign-in; untouched; menu/settings not reached'; fi
open_settings 01 || stop 'menu or settings inaccessible without accepting or signing in'
note 'PASS: settings reached'
rc=0
scan_section 02-appearance 'Appearance' 'Display' 'المظهر' 'العرض' || { note 'NOT MEASURED'; rc=1; }
# Each section starts from a new normal launch; never use system BACK or tap settings values.
for section in privacy downloads tabs; do
  adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
  launch && open_settings "root-$section" || { note 'NOT MEASURED'; rc=1; continue; }
  case "$section" in
    privacy) scan_section 03-privacy 'Brave Shields & privacy' 'Privacy and security' 'Privacy' 'الخصوصية والأمان' || { note 'NOT MEASURED'; rc=1; };;
    downloads) scan_section 04-downloads 'Downloads' 'التنزيلات' || { note 'NOT MEASURED'; rc=1; };;
    tabs) scan_section 05-tabs 'Tabs' 'Tab settings' 'Tab manager' 'التبويبات' 'علامات التبويب' || { note 'NOT MEASURED'; rc=1; };;
  esac
done
if [ "$rc" = 0 ]; then note 'PASS: configured sections inspected'; else note 'NOT MEASURED'; fi
exit "$rc"
