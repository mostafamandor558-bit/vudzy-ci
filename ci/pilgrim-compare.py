#!/usr/bin/env python3
"""Compare the reference dump taken before the upgrade with the dump taken after it.

Prints, table by table, how many rows the reference had, how many the upgraded app has, which rows
are missing, which are new, and which changed a value. It never guesses: a table that is absent
from either side is reported as absent.
"""
import json
import sys


def key_of(row):
    for k in ('id', 'rowid', '_id'):
        if k in row:
            return '%s=%s' % (k, row[k])
    return None


def main():
    ref = json.load(open(sys.argv[1]))
    now = json.load(open(sys.argv[2]))
    rc, nc = ref.get('counts', {}), now.get('counts', {})
    print('table counts before -> after:')
    for t in sorted(set(rc) | set(nc)):
        b, a = rc.get(t, 'absent'), nc.get(t, 'absent')
        flag = '' if b == a else '   <-- changed'
        print('   %-32s %-8s %-8s%s' % (t, b, a, flag))
    rr, nr = ref.get('rows', {}), now.get('rows', {})
    print('row level:')
    for t in sorted(set(rr) | set(nr)):
        if t not in rr or t not in nr:
            print('   %-32s present on one side only' % t)
            continue
        before = {key_of(r) or repr(sorted(r.items())): r for r in rr[t]}
        after = {key_of(r) or repr(sorted(r.items())): r for r in nr[t]}
        missing = [k for k in before if k not in after]
        new = [k for k in after if k not in before]
        changed = []
        for k in before:
            if k in after:
                for col in before[k]:
                    if col in after[k] and str(before[k][col]) != str(after[k][col]):
                        changed.append((k, col, before[k][col], after[k][col]))
        print('   %-32s same=%d missing=%d new=%d changed=%d' % (
            t, len([k for k in before if k in after]), len(missing), len(new), len(changed)))
        for k in missing[:5]:
            print('      missing %s' % k)
        for k in new[:5]:
            print('      new     %s' % k)
        for c in changed[:8]:
            print('      changed %s %s: %r -> %r' % (c[0], c[1], c[2], c[3]))


if __name__ == '__main__':
    main()
