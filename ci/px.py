#!/usr/bin/env python3
"""Measure what a screen actually renders, from the screenshot and the dump together.

usage: px.py measure <shot.png> <dump.xml> <density_dpi> [<label>]
Every number is printed with its unit. Nothing is inferred: a number that cannot be
read off the pixels is printed as NOT MEASURED with the reason.
Pure standard library, so it runs on the CI runner with no packages.
"""
import sys, zlib, struct, math
import xml.etree.ElementTree as ET


def read_png(path):
    d = open(path, 'rb').read()
    if d[:8] != b'\x89PNG\r\n\x1a\n':
        raise SystemExit('not a png')
    pos, idat, pal = 8, [], None
    w = h = bd = ct = None
    while pos + 8 <= len(d):
        ln = struct.unpack('>I', d[pos:pos + 4])[0]
        typ = d[pos + 4:pos + 8]
        data = d[pos + 8:pos + 8 + ln]
        pos += 12 + ln
        if typ == b'IHDR':
            w, h, bd, ct = struct.unpack('>IIBB', data[:10])
        elif typ == b'IDAT':
            idat.append(data)
        elif typ == b'PLTE':
            pal = data
        elif typ == b'IEND':
            break
    if bd != 8:
        raise SystemExit('only 8-bit png: bitdepth=%s' % bd)
    ch = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[ct]
    raw = zlib.decompress(b''.join(idat))
    stride = w * ch
    out = bytearray(h * stride)
    prev = bytearray(stride)
    p = 0
    for y in range(h):
        f = raw[p]
        p += 1
        line = bytearray(raw[p:p + stride])
        p += stride
        if f == 1:
            for i in range(ch, stride):
                line[i] = (line[i] + line[i - ch]) & 255
        elif f == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 255
        elif f == 3:
            for i in range(stride):
                a = line[i - ch] if i >= ch else 0
                line[i] = (line[i] + ((a + prev[i]) >> 1)) & 255
        elif f == 4:
            for i in range(stride):
                a = line[i - ch] if i >= ch else 0
                b = prev[i]
                c = prev[i - ch] if i >= ch else 0
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + pr) & 255
        out[y * stride:(y + 1) * stride] = line
        prev = line
    return w, h, ch, pal, bytes(out)


class Img:
    def __init__(self, path):
        self.w, self.h, self.ch, self.pal, self.buf = read_png(path)

    def px(self, x, y):
        if x < 0 or y < 0 or x >= self.w or y >= self.h:
            return (0, 0, 0)
        i = (y * self.w + x) * self.ch
        b = self.buf
        if self.ch >= 3:
            return (b[i], b[i + 1], b[i + 2])
        v = b[i]
        if self.pal:
            return (self.pal[v * 3], self.pal[v * 3 + 1], self.pal[v * 3 + 2])
        return (v, v, v)


def lum(c):
    return 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]


def dist(a, b):
    return max(abs(a[0] - b[0]), abs(a[1] - b[1]), abs(a[2] - b[2]))


def stdev_region(img, x0, y0, x1, y1):
    x0, y0 = max(0, x0), max(0, y0)
    x1, y1 = min(img.w - 1, x1), min(img.h - 1, y1)
    vals = []
    step = max(1, (x1 - x0) // 24)
    for y in range(y0, y1 + 1, max(1, (y1 - y0) // 12 or 1)):
        for x in range(x0, x1 + 1, step):
            vals.append(lum(img.px(x, y)))
    if len(vals) < 4:
        return None
    m = sum(vals) / len(vals)
    return math.sqrt(sum((v - m) ** 2 for v in vals) / len(vals))


def nodes(xml_path):
    # The dump can arrive as one long line with a second copy (or a status line) after the tree,
    # so cut it down to exactly one document before parsing. Single-line dumps defeat a line-based
    # filter, which is why this is done on the text rather than with sed/awk.
    raw = open(xml_path, 'r', encoding='utf-8', errors='replace').read()
    i = raw.find('<?xml')
    if i < 0:
        i = raw.find('<hierarchy')
    j = raw.find('</hierarchy>')
    if j > i >= 0:
        raw = raw[i:j + len('</hierarchy>')]
    root = ET.fromstring(raw)
    out = []
    for n in root.iter('node'):
        m = n.get('bounds') or ''
        if not m.startswith('['):
            continue
        try:
            a, b = m.split('][')
            l, t = [int(v) for v in a.strip('[').split(',')]
            r, bo = [int(v) for v in b.strip(']').split(',')]
        except Exception:
            continue
        out.append({
            'text': (n.get('text') or '').strip(),
            'desc': (n.get('content-desc') or '').strip(),
            'clickable': n.get('clickable') == 'true',
            'l': l, 't': t, 'r': r, 'b': bo,
            'w': r - l, 'h': bo - t,
        })
    return root, out


def rows_from(ns, screen_w):
    """The repeated band of same-height, near-full-width nodes: a list's rows."""
    cand = [n for n in ns if 60 <= n['h'] <= 420 and n['w'] >= 0.55 * screen_w]
    best = {}
    for n in cand:
        k = round(n['h'] / 4.0)
        best.setdefault(k, []).append(n)
    pick = None
    for k, g in sorted(best.items(), key=lambda kv: (-len(kv[1]), kv[0])):
        ys = sorted(set(round(n['t'] / 4.0) for n in g))
        if len(g) >= 3 and len(ys) >= 3:
            pick = g
            break
    if not pick:
        return []
    seen, rows = set(), []
    for n in sorted(pick, key=lambda n: n['t']):
        key = round(n['t'] / 4.0)
        if key in seen:
            continue
        seen.add(key)
        rows.append(n)
    return rows


def radius_of(img, rect, sx, sy):
    """Walk down the left edge of the row and find where its fill reaches the row's left bound."""
    l, t, r, b = [int(rect[k] * s) for k, s in (('l', sx), ('t', sy), ('r', sx), ('b', sy))]
    h = b - t
    if l < 4 or h < 20:
        return None, 'the row is too close to the screen edge or too short to read a corner from'
    fill = img.px(l + min(30, (r - l) // 3), t + h // 2)
    bg = img.px(max(0, l - 6), t + h // 2)
    d = dist(fill, bg)
    if d < 3:
        bg = img.px(l + min(30, (r - l) // 3), max(0, t - 8))
        d = dist(fill, bg)
    if d < 3:
        return None, 'the row and what is behind it differ by less than 3 levels (%s vs %s), so there is no edge to follow' % (fill, bg)
    # the app's palette is dark on dark: the threshold has to come from the actual contrast, not a fixed 25
    thr = max(3.0, d * 0.5)
    maxr = min(80, h // 2)
    last = None
    for k in range(0, maxr):
        y = t + k
        first = None
        for x in range(l, min(r, l + 220)):
            if dist(img.px(x, y), bg) > thr:
                first = x
                break
        if first is None:
            continue
        last = first
        if first <= l + 1:
            return k, None
    if last is None:
        return None, 'no pixel inside the row differs from the background by more than %.0f levels' % thr
    return None, 'the fill never reached the row bound within %d px (closest %d px in)' % (maxr, last - l)


def ink_of(img, rect, sx, sy, fill):
    """How tall the glyphs actually are inside a text node: the rows of pixels that differ from the fill."""
    l, t, r, b = [int(rect[k] * s) for k, s in (('l', sx), ('t', sy), ('r', sx), ('b', sy))]
    if r - l < 3 or b - t < 3:
        return None
    top = bot = None
    for y in range(t, min(b + 1, img.h)):
        hit = False
        for x in range(l, min(r + 1, img.w)):
            if dist(img.px(x, y), fill) > 45:
                hit = True
                break
        if hit:
            if top is None:
                top = y
            bot = y
    if top is None:
        return None
    return bot - top + 1


def main():
    if len(sys.argv) < 5 or sys.argv[1] != 'measure':
        raise SystemExit(__doc__)
    png, xml, density = sys.argv[2], sys.argv[3], float(sys.argv[4])
    label = sys.argv[5] if len(sys.argv) > 5 else 'screen'
    scale = density / 160.0
    img = Img(png)
    root, ns = nodes(xml)
    rm = root.get('bounds') or '[0,0][1080,1920]'
    try:
        a, b = rm.split('][')
        sw = int(a.strip('[').split(',')[0])
        sh = int(a.strip('[').split(',')[1])
        sw = int(b.strip(']').split(',')[0]) or 1080
        sh = int(b.strip(']').split(',')[1]) or 1920
    except Exception:
        sw, sh = 1080, 1920
    sx, sy = img.w / float(sw), img.h / float(sh)
    print('-- [%s] picture %dx%d, screen %dx%d, so 1 screen px = %.3f picture px; density %g = %.3f px per dp'
          % (label, img.w, img.h, sw, sh, sx, density, scale))
    rows = rows_from(ns, sw)
    if not rows:
        print('-- [%s] NOT MEASURED: no repeated band of same-height, near-full-width rows on this screen' % label)
        return
    hpx = sorted(n['h'] for n in rows)[len(rows) // 2]
    print('-- [%s] rows found: %d, row height %d px = %.1f dp' % (label, len(rows), hpx, hpx / scale))
    r0 = rows[0]
    fill = img.px(int((r0['l'] + 20) * sx), int((r0['t'] + r0['h'] / 2) * sy))
    rpx, why = radius_of(img, r0, sx, sy)
    if rpx is None:
        print('-- [%s] corner radius NOT MEASURED: %s' % (label, why))
    else:
        print('-- [%s] corner radius %d px = %.1f dp (row 1, left edge)' % (label, rpx, rpx / scale))
    # the grain: how much a flat part of the row wanders, against the same test on the bar
    g = stdev_region(img, int((r0['l'] + 8) * sx), int((r0['t'] + 6) * sy),
                     int((r0['l'] + 48) * sx), int((r0['t'] + 26) * sy))
    print('-- [%s] grain: the flat left of row 1 wanders by %.1f (luminance stdev over a 40x20 dp patch); '
          '0-0.9 is flat paint, 1.0 and up is a texture' % (label, g if g is not None else -1))
    inks = []
    for n in ns:
        if not n['text']:
            continue
        if not (r0['t'] - 6 <= n['t'] and n['b'] <= r0['b'] + 6):
            continue
        ih = ink_of(img, n, sx, sy, fill)
        if ih:
            inks.append((n['text'][:22], ih, ih / scale))
    if inks:
        inks.sort(key=lambda x: -x[1])
        for t, ih, idp in inks[:4]:
            print('-- [%s] text «%s» ink %d px = %.1f dp tall' % (label, t, ih, idp))
    print('-- [%s] SUMMARY row_h=%.1f dp radius=%s grain=%.1f text_ink_dp=%s'
          % (label, hpx / scale,
             ('%.1f dp' % (rpx / scale)) if rpx is not None else 'NOT MEASURED',
             g if g is not None else -1,
             ','.join('%.1f' % i[2] for i in inks[:4]) or 'NOT MEASURED'))


main()
