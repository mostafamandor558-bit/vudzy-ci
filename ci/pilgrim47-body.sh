#!/usr/bin/env bash
# al-Nour pilgrims vc47 / 2.25 over vc39 / 2.17, x86_64, both unsigned as delivered.
#
# The migration is the point of this round, so it runs as a chain in one job:
#  1 install vc39, let it create its database, photograph what it shows
#  2 pull that database, print its schema, fill it with three pilgrims (names, phones, trips, paper
#    payments and two date changes), then delete one pilgrim so its child rows are left pointing at
#    a row that is gone, push it back, and photograph the app showing the records
#  3 install vc48 OVER it without uninstalling, confirm the device reports vc47 and the data
#    directory survived, then photograph the same screens and pull the database again
#  4 compare the two databases row by row, and say plainly whether the upgraded one is still a
#    SQLite file or is now encrypted and therefore not comparable by me
#  5 the TEXTURE checks: the green surface, the row separators, the settings list
#
# No BACK key is ever pressed: the way out of a screen is to reopen the main activity. A still
# cannot prove a motion timing and this file never pretends it can.

source "$(dirname "${BASH_SOURCE[0]}")/tex-lib.sh"

PL_OUT="${OUT:-/tmp/ci}/pilgrim"
mkdir -p "$PL_OUT"

pl_dbfile() { # $1 = package: the name of the database file inside the app's databases directory
 adb shell "ls /data/data/$1/databases/ 2>/dev/null" | tr -d '\r' | grep -aE '\.db$' | head -1
}

pl_pull() { # $1 = package, $2 = db file name, $3 = destination on the runner
 local pkg=$1 db=$2 out=$3
 rm -f "$out" "$out-wal" "$out-shm"
 adb pull "/data/data/$pkg/databases/$db" "$out" >/dev/null 2>&1 || adb shell "run-as $pkg cat databases/$db" > "$out" 2>/dev/null
 adb pull "/data/data/$pkg/databases/$db-wal" "$out-wal" >/dev/null 2>&1 || adb shell "run-as $pkg cat databases/$db-wal" > "$out-wal" 2>/dev/null
 adb pull "/data/data/$pkg/databases/$db-shm" "$out-shm" >/dev/null 2>&1 || adb shell "run-as $pkg cat databases/$db-shm" > "$out-shm" 2>/dev/null
 echo "-- pulled [$(stat -c %s "$out" 2>/dev/null || echo 0)] bytes of database, [$(stat -c %s "$out-wal" 2>/dev/null || echo 0)] bytes of write-ahead log, [$(stat -c %s "$out-shm" 2>/dev/null || echo 0)] bytes of shared memory"
 [ -s "$out" ]
}

pl_push() { # $1 = package, $2 = db file name, $3 = the file to install
 adb shell "rm -f /data/data/$1/databases/$2-wal /data/data/$1/databases/$2-shm" >/dev/null 2>&1 || true
 adb push "$3" "/data/local/tmp/pl.db" >/dev/null 2>&1 || return 1
 if adb shell "run-as $1 cp /data/local/tmp/pl.db databases/$2" >/dev/null 2>&1; then
  echo '-- the database went back through run-as'
  return 0
 fi
 adb shell "cp /data/local/tmp/pl.db /data/data/$1/databases/$2" >/dev/null 2>&1 || return 1
 adb shell "chown \$(stat -c %u:%g /data/data/$1/databases) /data/data/$1/databases/$2" >/dev/null 2>&1 || true
 echo '-- the database went back with root, and the owner was set to the app'
 return 0
}

pl_head() { # $1 = file: what the file actually is, so an encrypted database is not called a database
 python3 - "$1" <<'PYH'
import sys
p = sys.argv[1]
try:
    head = open(p, 'rb').read(16)
except Exception as e:
    print('   the file could not be read: %s' % e); raise SystemExit(0)
print('   size=%d first16=%r sqlite=%s' % (len(open(p, 'rb').read()), head, head.startswith(b'SQLite format 3')))
PYH
}

pl_install_over() { # $1 = apk, $2 = package, $3 = expected versionCode, $4 = sha of the installable copy
 local apk=$1 pkg=$2 want=$3 sha=$4 before after vc devsha
 before=$(adb shell "ls /data/data/$pkg/databases/ 2>/dev/null" | tr -d '\r' | tr '\n' ' ')
 echo "-- the data directory before the upgrade: [$before]"
 echo "-- install over, no uninstall: $(adb install -r "$apk" 2>&1 | tr -d '\r' | tr '\n' ' ')"
 after=$(adb shell "ls /data/data/$pkg/databases/ 2>/dev/null" | tr -d '\r' | tr '\n' ' ')
 echo "-- the data directory after the upgrade: [$after]"
 vc=$(adb shell dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | grep -m1 -oE 'versionCode=[0-9]+' | cut -d= -f2)
 devsha=$(adb shell pm path "$pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | head -1 | while read -r p; do adb pull "$p" /tmp/ci/pl-dev.apk >/dev/null 2>&1 && sha256sum /tmp/ci/pl-dev.apk | cut -d' ' -f1; done)
 echo "-- [pilgrim] BUILD UNDER TEST after the upgrade: $pkg versionCode=${vc:-none} apk_sha256=${devsha:-none} installed_copy_sha256=$sha expected_versionCode=$want"
 [ "${vc:-}" = "$want" ] || { echo '-- BUILD MISMATCH: the device does not report the new versionCode, so this is not the upgrade under test'; return 1; }
 [ "${devsha:-}" != "$sha" ] && { echo '-- BUILD MISMATCH: the apk on the device is not the copy this run installed'; return 1; }
 return 0
}

run_pilgrim47() {
 local l39 l47 url39 sha39 size39 vc39 url47 sha47 size47 vc47 apk39 apk47 ins39 ins47 sha_ins39 sha_ins47 pkg db before after
 echo '===== al-Nour pilgrims: vc39 then vc47 over it, without losing a row ====='
 l39=$(grep -m1 '^pilgrim39|' ci/review-manifest.txt 2>/dev/null)
 l47=$(grep -m1 '^pilgrim|' ci/review-manifest.txt 2>/dev/null)
 [ -z "$l39" ] && { echo '-- FAIL: no pilgrim39 line in the manifest'; return 1; }
 [ -z "$l47" ] && { echo '-- FAIL: no pilgrim line in the manifest'; return 1; }
 url39=$(printf '%s' "$l39" | cut -d'|' -f2); sha39=$(printf '%s' "$l39" | cut -d'|' -f3); size39=$(printf '%s' "$l39" | cut -d'|' -f4); vc39=$(printf '%s' "$l39" | cut -d'|' -f5)
 url47=$(printf '%s' "$l47" | cut -d'|' -f2); sha47=$(printf '%s' "$l47" | cut -d'|' -f3); size47=$(printf '%s' "$l47" | cut -d'|' -f4); vc47=$(printf '%s' "$l47" | cut -d'|' -f5)
 apk39=/tmp/ci/pl-vc39.apk; apk47=/tmp/ci/pl-vc47.apk; ins39=/tmp/ci/pl-vc39-install.apk; ins47=/tmp/ci/pl-vc47-install.apk
 tx_fetch pilgrim39 "$url39" "$sha39" "$size39" "$apk39" || return 1
 tx_fetch pilgrim "$url47" "$sha47" "$size47" "$apk47" || return 1
 echo '===== both builds are unsigned: the harness signs both with the SAME throwaway key, or the install over would be refused ====='
 tx_sign "$apk39" "$ins39" || return 1
 sha_ins39=$(sha256sum "$ins39" | cut -d' ' -f1)
 tx_sign "$apk47" "$ins47" || return 1
 sha_ins47=$(sha256sum "$ins47" | cut -d' ' -f1)
 pkg=$(tx_pkg "$ins39"); echo "-- the package the old APK declares: ${pkg:-none}"
 [ -z "$pkg" ] && { echo '-- FAIL: the old APK declares no package name'; return 1; }
 echo "-- the package the new APK declares: $(tx_pkg "$ins47")"
 tx_screen

 echo '===== 1: the old build, fresh, so it creates its own database ====='
 tx_install pilgrim39 "$ins39" "$pkg" "$vc39" "$sha_ins39" || return 1
 adb root >/dev/null 2>&1 || true
 sleep 3
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 28
 echo "-- the window after the first launch: $(pr_focus)"
 echo '===== the update alarm the old build registers ====='
 tx_alarm "$pkg" || true
 tx_shot pl-39-first
 echo '-- the labels the old build puts on its first screen:'
 tx_nodes pl-39-first
 echo '-- every tap target the old build offers, so the next round can find its lists:'
 tx_nodes pl-39-first | grep -a 'C$' | head -20
 echo '-- the first screen of the old build:'
 tx_nodes pl-39-first
 echo "-- any count on this screen: [$(br_all pl-39-first 2>/dev/null | tr -s ' \n' ' ' | head -c 400)]"
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 sleep 2

 echo '===== 2: the database, its schema, and the records ====='
 db=$(pl_dbfile "$pkg"); echo "-- the database file: [${db:-none}]"
 if [ -z "$db" ]; then echo '-- FAIL: the app created no database, so there is nothing to migrate'; return 1; fi
 pl_pull "$pkg" "$db" "$PL_OUT/before.db" || { echo '-- FAIL: the database could not be pulled off the device'; return 1; }
 pl_head "$PL_OUT/before.db"
 echo '-- the schema the old build ships:'
 python3 - "$PL_OUT/before.db" <<'PYS'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
for sql in [r[0] for r in con.execute("select sql from sqlite_master where sql is not null order by type desc, name")]:
    print('   ' + ' '.join(sql.split()))
PYS
 python3 "$(dirname "${BASH_SOURCE[0]}")/pilgrim-seed.py" seed "$PL_OUT/before.db" "$PL_OUT/seed.json"
 pl_push "$pkg" "$db" "$PL_OUT/before.db" || { echo '-- FAIL: the seeded database could not be put back'; return 1; }
 echo "-- the data directory now: [$(adb shell "ls /data/data/$pkg/databases/" 2>/dev/null | tr -d '\r' | tr '\n' ' ')]"

 echo '===== the old build, with the records in it ====='
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 14
 tx_shot pl-39-seeded
 echo '-- what the old build shows with the records in:'
 tx_nodes pl-39-seeded
 echo "-- any count on this screen: [$(br_all pl-39-seeded 2>/dev/null | tr -s ' \n' ' ' | head -c 400)]"
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 sleep 2
 pl_pull "$pkg" "$db" "$PL_OUT/reference.db" && pl_head "$PL_OUT/reference.db"
 python3 "$(dirname "${BASH_SOURCE[0]}")/pilgrim-seed.py" dump "$PL_OUT/reference.db" "$PL_OUT/reference.json"

 echo '===== 3: the new build, installed over the old one ====='
 pl_install_over "$ins47" "$pkg" "$vc47" "$sha_ins47" || return 1
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 18
 echo "-- the window after the upgraded launch: $(pr_focus)"
 echo '===== the update alarm the upgraded build registers ====='
 tx_alarm "$pkg" || true
 tx_shot pl-47-first
 echo '-- the labels the upgraded build puts on its first screen:'
 tx_nodes pl-47-first
 echo '===== the app own database-upgrade dialog ====='
 if tx_dump pl-47-dialog; then
  if grep -qa 'ترقية قاعدة البيانات' "${OUT:-/tmp/ci}/ui/pl-47-dialog.xml"; then
   echo '-- the app asks to upgrade its database: answering it the way the owner would'
   if ! tx_tap 'تمام، كمّل|تمّام، كمّل|^تمام$'; then
    echo '-- the button could not be found by its label; tapping the right-hand button where the captured layout puts it'
    adb shell input tap 880 1196 >/dev/null 2>&1 || true
   fi
   sleep 14
   tx_shot pl-47-migrated
   echo '-- after answering the upgrade dialog:'
   tx_nodes pl-47-migrated
   echo '===== the protection screen, and its own sentence about the database ====='
   if tx_dump pl-protect-list; then
    tx_nodes pl-protect-list
    if tx_tap 'الحماية|التشفير|حماية قاعدة البيانات|الخصوصية'; then
     sleep 8
     tx_shot pl-47-protection
     echo '-- the protection screen says:'
     tx_nodes pl-47-protection
     echo "-- its words, whole: [$(br_all pl-47-protection 2>/dev/null | tr -s ' \n' ' ' | head -c 900)]"
     echo "-- the sentence about the database: [$(br_all pl-47-protection 2>/dev/null | tr '\n' ' ' | grep -aoE '[^|]*قاعدة البيانات[^|]*' | head -3 | tr '\n' '|' | head -c 500)]"
    else
     echo '-- NOT MEASURED: no protection or encryption control carries a label on this screen'
    fi
   fi
   echo "-- the crashes after the migration: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -4 | tr '\n' '|' | head -c 400)]"
  else
   echo '-- no database-upgrade dialog on this screen'
  fi
 fi
 echo '-- the first screen of the upgraded app:'
 tx_nodes pl-47-first
 echo "-- the crashes on the upgraded launch: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -4 | tr '\n' '|' | head -c 400)]"

 echo '===== the records after the upgrade ====='
 for step in 'pilgrims|الحجاج| pilgrims' 'trips|الرحلات| trips' 'payments|المدفوعات| payments'; do
  lab=${step%%|*}; rest=${step#*|}; ar=${rest%%|*}
  if [ -n "$(tx_find "$ar")" ]; then
   tx_tap "$ar" >/dev/null 2>&1 || true
   sleep 6
   tx_shot "pl-47-$lab"
   echo "-- [$lab] the screen says: [$(br_all "pl-47-$lab" 2>/dev/null | tr -s ' \n' ' ' | head -c 500)]"
   tx_nodes "pl-47-$lab"
  else
   echo "-- [$lab] NOT MEASURED: no control labelled $ar on this screen"
  fi
 done
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 sleep 2
 pl_pull "$pkg" "$db" "$PL_OUT/after.db" && pl_head "$PL_OUT/after.db"
 if python3 - "$PL_OUT/after.db" "$PL_OUT/after.json" <<'PYD'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
out = {'counts': {}, 'rows': {}}
for (t,) in con.execute("select name from sqlite_master where type='table' and name not like 'sqlite_%' and name not in ('android_metadata','room_master_table')"):
    cur = con.execute('select * from "%s"' % t)
    names = [d[0] for d in cur.description]
    out['rows'][t] = [dict(zip(names, r)) for r in cur.fetchall()]
    out['counts'][t] = len(out['rows'][t])
open(sys.argv[2], 'w').write(json.dumps(out, ensure_ascii=False, indent=1, default=str))
print('the upgraded database read back as SQLite with %d tables' % len(out['counts']))
PYD
 then
  echo '===== 4: the two databases, row by row ====='
  python3 "$(dirname "${BASH_SOURCE[0]}")/pilgrim-compare.py" "$PL_OUT/reference.json" "$PL_OUT/after.json"
 else
  echo '-- the upgraded database is NOT a readable SQLite file: it is encrypted, so I cannot compare rows myself'
  echo '-- the honest proof is therefore the screens above plus the counts, and nothing more'
 fi

 echo '===== 5: the TEXTURE checks on the upgraded build ====='
 adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
 sleep 12
 tx_shot pl-47-surface
 echo '-- the surface:'
 tx_nodes pl-47-surface
 if tx_tap 'إعدادات|الإعدادات|Settings'; then
  sleep 7
  tx_shot pl-47-settings
  echo '-- the settings list:'
  tx_nodes pl-47-settings
 else
  echo '-- NOT MEASURED: no settings control on the surface'
 fi

 echo '===== what this round captured ====='
 for l in pl-39-first pl-39-seeded pl-47-first pl-47-pilgrims pl-47-trips pl-47-payments pl-47-surface pl-47-settings; do
  if [ -s "${OUT:-/tmp/ci}/shots/$l.png" ]; then echo "-- $l: $(stat -c %s "${OUT:-/tmp/ci}/shots/$l.png") bytes"; else echo "-- $l: NOT MEASURED, no picture was written"; fi
 done
 echo "-- every fatal line: [$(adb logcat -d -v brief 2>/dev/null | tr -d '\r' | grep -aE 'FATAL EXCEPTION|ANR in ' | tail -5 | tr '\n' '|' | head -c 400)]"
 adb shell am force-stop "$pkg" >/dev/null 2>&1 || true
 return 0
}
