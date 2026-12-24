#!/usr/bin/env python3
"""Read and fill the pilgrims app database on the emulator.

Two jobs, both on a database file pulled off the device:
  dump <db> <out.json>   print the schema, every row count, and every row as JSON
  seed <db> <out.json>   insert three pilgrims with real-looking values, a trip, paper payments
                         and two date changes, then delete one pilgrim so its child rows are left
                         pointing at a row that is gone

Nothing here changes the schema: Room checks its identity hash on open, and inserting rows leaves
that hash alone. Values are chosen from the column names and types and every insert is printed, so
the log says exactly what went in.
"""
import json
import sqlite3
import sys
import time

SKIP = ('android_metadata', 'room_master_table')

PEOPLE = ('ahmed ali', 'sara mohamed', 'khaled hassan')
PHONES = ('01000000001', '01000000002', '01000000003')
PASSPORTS = ('A1234567', 'B2345678', 'C3456789')


def tables(con):
    return [r[0] for r in con.execute(
        "select name from sqlite_master where type='table' and name not like 'sqlite_%'") if r[0] not in SKIP]


def cols(con, t):
    return [(r[1], (r[2] or '').upper(), r[3], r[4], r[5]) for r in con.execute('pragma table_info("%s")' % t)]


def counts(con):
    return {t: con.execute('select count(*) from "%s"' % t).fetchone()[0] for t in tables(con)}


def schema(con):
    return [r[0] for r in con.execute("select sql from sqlite_master where sql is not null order by type desc, name")]


def rows(con, t):
    cur = con.execute('select * from "%s"' % t)
    names = [d[0] for d in cur.description]
    return [dict(zip(names, r)) for r in cur.fetchall()]


def pick_person_table(con):
    best = None
    for t in tables(con):
        low = t.lower()
        cs = cols(con, t)
        textish = [c for c in cs if 'CHAR' in c[1] or 'TEXT' in c[1] or not c[1]]
        named = any(('name' in c[0].lower()) or ('اسم' in c[0]) for c in textish)
        score = 0
        if any(k in low for k in ('pilgrim', 'mutamer', 'hajj', 'person', 'visitor', 'client')):
            score += 2
        if named:
            score += 1
        if score and (best is None or score > best[0]):
            best = (score, t)
    return best[1] if best else None


def value_for(name, typ, i):
    low = name.lower()
    if 'phone' in low or 'mobile' in low or 'هاتف' in name or 'موبايل' in name:
        return PHONES[i % 3]
    if 'passport' in low or 'جواز' in name:
        return PASSPORTS[i % 3]
    if 'name' in low or 'اسم' in name:
        return PEOPLE[i % 3]
    if 'date' in low or 'تاريخ' in name or low.endswith('_at') or 'time' in low:
        return int(time.time() * 1000) - i * 86400000 if 'INT' in typ or typ == '' else '2026-12-%02d' % (20 + i)
    if any(k in low for k in ('amount', 'price', 'cost', 'paid', 'total', 'balance', 'مبلغ')):
        return 1500 + i * 500
    if 'count' in low or 'number' in low or 'qty' in low:
        return 1 + i
    if 'INT' in typ or 'REAL' in typ or 'NUM' in typ:
        return 1
    return 'harness'


def seed(con):
    report = {'inserted': [], 'deleted': [], 'errors': []}
    before = counts(con)
    ptab = pick_person_table(con)
    if not ptab:
        report['errors'].append('no table looks like the pilgrims table')
        return before, counts(con), report
    pcs = cols(con, ptab)
    pid_col = next((c[0] for c in pcs if c[4]), None) or next((c[0] for c in pcs if 'id' in c[0].lower()), None)
    pids = []
    for i in range(3):
        names, vals = [], []
        for (n, typ, notnull, dflt, pk) in pcs:
            if pk and ('INT' in typ or typ == ''):
                continue
            if dflt is not None and not notnull:
                continue
            names.append('"%s"' % n)
            vals.append(value_for(n, typ, i))
        sql = 'insert into "%s" (%s) values (%s)' % (ptab, ','.join(names), ','.join('?' * len(vals)))
        try:
            cur = con.execute(sql, vals)
            pids.append(cur.lastrowid)
            report['inserted'].append({'table': ptab, 'sql': sql, 'values': vals, 'rowid': cur.lastrowid})
        except Exception as e:
            report['errors'].append('%s insert failed: %s' % (ptab, e))
    if not pids:
        return before, counts(con), report

    for t in tables(con):
        if t == ptab:
            continue
        cs = cols(con, t)
        for i in range(2):
            names, vals = [], []
            for (n, typ, notnull, dflt, pk) in cs:
                if pk and ('INT' in typ or typ == ''):
                    continue
                low = n.lower()
                if low.endswith('_id') or low == 'id':
                    parent = low[:-3] if low.endswith('_id') else ''
                    if parent and ('pilgrim' in parent or 'mutamer' in parent or parent in ('person', 'client')):
                        names.append('"%s"' % n)
                        vals.append(pids[i % len(pids)])
                        continue
                    if parent:
                        names.append('"%s"' % n)
                        vals.append(i + 1)
                        continue
                if dflt is not None and not notnull:
                    continue
                names.append('"%s"' % n)
                vals.append(value_for(n, typ, i))
            sql = 'insert into "%s" (%s) values (%s)' % (t, ','.join(names), ','.join('?' * len(vals)))
            try:
                con.execute(sql, vals)
                report['inserted'].append({'table': t, 'sql': sql, 'values': vals})
            except Exception as e:
                report['errors'].append('%s insert failed: %s' % (t, e))

    if pid_col and len(pids) >= 3:
        gone = pids[2]
        try:
            con.execute('delete from "%s" where "%s" = ?' % (ptab, pid_col), (gone,))
            report['deleted'].append({'table': ptab, 'column': pid_col, 'value': gone,
                                      'note': 'the child rows of this pilgrim are left behind on purpose'})
        except Exception as e:
            report['errors'].append('delete failed: %s' % e)
    con.commit()
    return before, counts(con), report


def main():
    mode, db, out = sys.argv[1], sys.argv[2], sys.argv[3]
    con = sqlite3.connect(db)
    con.execute('pragma foreign_keys=OFF')
    payload = {'mode': mode, 'schema': schema(con)}
    if mode == 'seed':
        before, after, report = seed(con)
        payload.update({'counts_before': before, 'counts_after': after, 'report': report})
    payload['counts'] = counts(con)
    payload['rows'] = {t: rows(con, t) for t in tables(con)}
    try:
        con.execute('pragma wal_checkpoint(TRUNCATE)')
        con.commit()
        print('the write-ahead log was checkpointed into the database file, so the copy that goes back holds every row')
    except Exception as e:
        print('the write-ahead log could not be checkpointed: %s' % e)
    open(out, 'w').write(json.dumps(payload, ensure_ascii=False, indent=1, default=str))
    print('SEED/DUMP %s: tables=%d counts=%s' % (mode, len(payload['counts']), json.dumps(payload['counts'])))
    for e in payload.get('report', {}).get('errors', []):
        print('   error: %s' % e)


if __name__ == '__main__':
    main()
