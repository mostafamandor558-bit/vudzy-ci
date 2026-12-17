#!/usr/bin/env bash
# br51 stage engine: exact counting, per-stage verdicts, and a summary that can
# never report a full success when any stage is NOT MEASURED.
#
# Sourced by the real probe and by the dry-run. No emulator, no GitHub.

BR51_LOG="${BR51_LOG:-/tmp/fixture/access.log}"
BR51_STAGES="${BR51_STAGES:-/tmp/ci/stages.txt}"

br51_reset() { : > "$BR51_STAGES"; }

# literal match only: grep -F, so '?' and '.' are never regex
br51_count() { # $1 = literal substring to count
  if [ -f "$BR51_LOG" ]; then grep -aFc -- "$1" "$BR51_LOG" 2>/dev/null || echo 0; else echo 0; fi
}

br51_count_many() { # $1.. = literals, prints "literal=count" pairs
  local p out=""
  for p in "$@"; do out="$out $p=$(br51_count "$p")"; done
  echo "$out"
}

br51_record() { # $1 stage, $2 PASS|FAIL|NOT MEASURED, $3 detail
  printf '%s|%s|%s\n' "$1" "$2" "$3" >> "$BR51_STAGES"
  echo "-- STAGE [$1] $2 — $3"
}

br51_assert() { # $1 stage, $2 condition (0=ok), $3 detail when ok, $4 detail when not
  if [ "$2" -eq 0 ]; then br51_record "$1" PASS "$3"; else br51_record "$1" FAIL "$4"; fi
}

br51_not_measured() { br51_record "$1" "NOT MEASURED" "$2"; }

br51_num() { # $1 file, $2 pattern -> a clean integer on one line
  local n
  n=$(grep -ac -- "$2" "$1" 2>/dev/null | head -1)
  echo "${n:-0}"
}

br51_summary() { # prints the table; returns 1 if any FAIL, 0 otherwise
  local total pass fail nm
  total=$( [ -f "$BR51_STAGES" ] && wc -l < "$BR51_STAGES" | tr -d ' ' || echo 0 )
  pass=$(br51_num "$BR51_STAGES" '|PASS|')
  fail=$(br51_num "$BR51_STAGES" '|FAIL|')
  nm=$(br51_num "$BR51_STAGES" '|NOT MEASURED|')
  echo
  echo "===== br51 summary ====="
  sed 's/^/--   /' "$BR51_STAGES" 2>/dev/null
  echo "-- stages=${total:-0} pass=${pass:-0} fail=${fail:-0} not_measured=${nm:-0}"
  if [ "${fail:-0}" -gt 0 ]; then
    echo "-- RESULT: FAIL (${fail} stage(s) failed)"
    return 1
  fi
  if [ "${nm:-0}" -gt 0 ]; then
    echo "-- RESULT: NOT FULLY MEASURED (${nm} stage(s) produced no evidence)"
    return 0
  fi
  if [ "${pass:-0}" -eq 0 ]; then
    echo "-- RESULT: NOTHING RAN"
    return 1
  fi
  echo "-- RESULT: ALL PASS (${pass} stage(s))"
  return 0
}

# Shield scope: compare the SAME resource identity in two shield states.
# identity is the exact path (query included) so two different resources can
# never be compared by accident.
br51_shield_scope() { # $1 label-before, $2 label-after, $3 resource path
  local before after
  before=$(br51_count "path=$3 range=none")
  echo "-- shield scope [$3]: count while '$1' = $before"
  echo "$before"
}

br51_shield_compare() { # $1 resource, $2 count_before, $3 count_after, $4 stage
  local r=$1 b=$2 a=$3 st=$4
  if [ "${b:-0}" -le 0 ]; then
    br51_not_measured "$st" "the resource $r was never requested in the control state, so the shield could not be judged"
    return 0
  fi
  if [ "${a:-0}" -eq 0 ]; then
    br51_record "$st" PASS "the same resource $r arrived $b time(s) in the control state and 0 time(s) with the shield on"
  else
    br51_record "$st" FAIL "the same resource $r still arrived $a time(s) with the shield on"
  fi
}

br51_download_verdict() { # $1 stage, $2 host hash, $3 device hash, $4 range requests
  local st=$1 h=$2 d=$3 r=$4
  if [ -z "$d" ]; then
    br51_not_measured "$st" "no file reached the device, so nothing was downloaded by this path"
    return 0
  fi
  if [ "${r:-0}" -le 0 ]; then
    br51_not_measured "$st" "the file arrived but no Range request was seen, so resume was never exercised"
    return 0
  fi
  if [ "$h" = "$d" ]; then
    br51_record "$st" PASS "the resumed file matches the served bytes (sha256 $h) and $r Range request(s) were served"
  else
    br51_record "$st" FAIL "the device hash $d does not match the served hash $h"
  fi
}

# A stage may only run on a clean screen: no known cover or dialog may be up.
br51_cover_markers() { echo 'فحص الرابط|إعادة المحاولة|جارٍ التحميل|جاري التحميل'; }

br51_screen_is_clean() { # $1 = ui dump path ; 0 = clean
  local f=$1
  [ -s "$f" ] || return 2
  if grep -aqE "$(br51_cover_markers)" "$f"; then return 1; fi
  return 0
}

br51_require_clean() { # $1 stage, $2 ui dump path
  br51_screen_is_clean "$2"
  case $? in
    0) echo "-- [$1] screen is clean (no cover, no dialog)"; return 0 ;;
    1) br51_not_measured "$1" "a cover or dialog was on screen before the stage, so nothing below it would be evidence"; return 1 ;;
    *) br51_not_measured "$1" "no usable ui dump, so the screen state is unknown"; return 1 ;;
  esac
}
