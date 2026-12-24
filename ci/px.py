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
            'attrs': dict(n.attrib),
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




# ---------------------------------------------------------------- audit mode
# The TEXTURE contract asks for named, pass/fail numbers. This mode prints each one with its
# check id, the raw sampled value, and the unit, so a pass or a fail is read off the number.

def hexc(c):
    return '#%02X%02X%02X' % (int(c[0]), int(c[1]), int(c[2]))


def mode_of(vals):
    if not vals:
        return None
    freq = {}
    for v in vals:
        k = int(round(v))
        freq[k] = freq.get(k, 0) + 1
    return max(freq.items(), key=lambda kv: kv[1])[0]


def patch_stats(img, x0, y0, x1, y1):
    vals = []
    for y in range(max(0, y0), min(img.h, y1 + 1)):
        for x in range(max(0, x0), min(img.w, x1 + 1)):
            vals.append(lum(img.px(x, y)))
    if not vals:
        return None, None, None
    m = sum(vals) / len(vals)
    sd = math.sqrt(sum((v - m) ** 2 for v in vals) / len(vals))
    mo = mode_of(vals)
    above = sum(1 for v in vals if v >= mo + 4)
    return sd, mo, 100.0 * above / len(vals)


def hairline_in(img, rect, scale):
    """The separator at the bottom of a row: its y, colour, and the x range it actually covers."""
    l, t, r, b = [int(rect[k] * s) for k, s in (('l', scale[0]), ('t', scale[1]), ('r', scale[0]), ('b', scale[1]))]
    fill_l = lum(img.px(max(0, l + 4), t + (b - t) // 2))
    best = None
    for y in range(max(0, b - 4), min(img.h, b + 6)):
        run = 0
        longest = 0
        x0 = x1 = None
        start = None
        for x in range(0, img.w):
            if abs(lum(img.px(x, y)) - fill_l) >= 2.0:
                if start is None:
                    start = x
                run += 1
                if run > longest:
                    longest = run
                    x0 = start
                    x1 = x
            else:
                start = None
                run = 0
        if longest > img.w * 0.4 and (best is None or longest > best[3]):
            best = (y, img.px((x0 + x1) // 2, y), x0, longest, x1)
    if not best:
        return None
    y, col, x0, cnt, x1 = best
    return {'y': y, 'colour': col, 'x0': x0, 'x1': x1}


def bar_top(img):
    """Where the bottom bar starts: walk up the left margin until the colour changes."""
    x = int(img.w * 0.06)
    ref = img.px(x, img.h - 6)
    for y in range(img.h - 8, int(img.h * 0.55), -1):
        if dist(img.px(x, y), ref) > 6:
            return y + 1
    return None


def audit():
    if len(sys.argv) < 6 or sys.argv[1] != 'audit':
        raise SystemExit(__doc__)
    png, xml, density = sys.argv[2], sys.argv[3], float(sys.argv[4])
    label = sys.argv[5]
    scale = density / 160.0
    img = Img(png)
    root, ns = nodes(xml)
    rm = root.get('bounds') or '[0,0][1080,1920]'
    try:
        a, b = rm.split('][')
        sw = int(b.strip(']').split(',')[0]) or img.w
        sh = int(b.strip(']').split(',')[1]) or img.h
    except Exception:
        sw, sh = img.w, img.h
    sx, sy = img.w / float(sw), img.h / float(sh)
    print('-- [%s] picture %dx%d, screen %dx%d, density %g = %.3f px per dp'
          % (label, img.w, img.h, sw, sh, density, scale))

    # S2.1 surface colour: the top of the screen and just above the bar
    bt = bar_top(img)
    top = img.px(int(img.w * 0.06), int(img.h * 0.06))
    above_bar = img.px(int(img.w * 0.06), (bt - 14) if bt else int(img.h * 0.86))
    print('-- [%s] S2.1 surface: top %s, just above the bar %s' % (label, hexc(top), hexc(above_bar)))

    # S5.1 the gradient, sampled at four heights down the left margin
    def med_patch(cx, cy, half=10):
        vals = []
        for y in range(max(0, cy - half), min(img.h, cy + half)):
            for x in range(max(0, cx - half), min(img.w, cx + half)):
                vals.append(lum(img.px(x, y)))
        vals.sort()
        return vals[len(vals) // 2] if vals else 0.0

    g = []
    for frac in (0.08, 0.30, 0.60, 0.90):
        g.append(hexc(img.px(int(img.w * 0.02), int(img.h * frac))))
    print('-- [%s] S5.1 gradient at 8/30/60/90%% of the height: %s' % (label, ', '.join(g)))

    # S5.2 glow: the top centre against the two top corners
    yg = int(img.h * 0.075)
    lc = med_patch(int(img.w * 0.03), yg)
    cc = med_patch(img.w // 2, yg)
    rc = med_patch(int(img.w * 0.97), yg)
    print('-- [%s] S5.2 glow: top centre %.1f vs corners %.1f / %.1f (centre minus corner %.1f)'
          % (label, cc, lc, rc, cc - (lc + rc) / 2.0))

    # S2.5 the bar fill
    if bt:
        print('-- [%s] S2.5 bar fill %s, bar top y=%d, bar height %d px = %.1f dp'
              % (label, hexc(img.px(img.w // 2, min(img.h - 4, bt + 8))), bt, img.h - bt, (img.h - bt) / scale))
    else:
        print('-- [%s] S2.5 bar fill NOT MEASURED: no bottom bar edge was found' % label)

    rows = rows_from(ns, sw)
    if rows:
        r0 = rows[0]
        hpx = sorted(n['h'] for n in rows)[len(rows) // 2]
        print('-- [%s] S4.2/S4.3 rows found: %d, row height %d px = %.1f dp' % (label, len(rows), hpx, hpx / scale))

        # S8.4 the hairline under a row: exact bounds from the dump when it carries a divider,
        # and the pixel scan only when it does not
        divs = [n for n in ns if n['h'] <= 4 and n['w'] >= 0.4 * sw and not n['text']]
        divs = [n for n in divs if r0['b'] - 3 <= n['t'] <= r0['b'] + 8]
        if divs:
            d = sorted(divs, key=lambda n: abs(n['t'] - r0['b']))[0]
            ins_l = d['l'] / sx
            ins_r = (sw - d['r']) / sx
            print('-- [%s] S8.4 hairline from the dump: x %d..%d px (inset left %.1f px = %.1f dp, right %.1f px = %.1f dp), height %d px'
                  % (label, d['l'], d['r'], ins_l, ins_l / scale, ins_r, ins_r / scale, d['h']))
            print('-- [%s] S2.4 hairline colour %s (sampled at y=%d)'
                  % (label, hexc(img.px(int(((d['l'] + d['r']) / 2.0) * sx), int(d['t'] * sy))), d['t']))
        else:
            hl = hairline_in(img, r0, (sx, sy))
            if hl:
                ins_l = hl['x0'] / sx
                ins_r = (sw - hl['x1']) / sx
                print('-- [%s] S8.4 hairline from the pixels: x %d..%d px (inset left %.1f px = %.1f dp, right %.1f px = %.1f dp)'
                      % (label, hl['x0'], hl['x1'], ins_l, ins_l / scale, ins_r, ins_r / scale))
                print('-- [%s] S2.4 hairline colour %s' % (label, hexc(hl['colour'])))
            else:
                print('-- [%s] S8.4 hairline NOT MEASURED: the dump carries no divider node under row 1 and no rule is visible in the picture' % label)

        # S5.3 the grain: a 40x20dp patch of flat surface. The flattest window anywhere on the
        # surface is the honest place to read it, because the grain covers the surface, not the row.
        pw = int(40 * scale)
        ph = int(20 * scale)
        top = int(img.h * 0.06)
        bottom = (bt - int(8 * scale)) if bt else int(img.h * 0.85)
        best = None
        seen = 0
        y = top
        while y + ph <= bottom:
            x = 0
            while x + pw <= img.w:
                sd, mo, pct = patch_stats(img, x, y, x + pw, y + ph)
                seen += 1
                if sd is not None and (best is None or sd < best[1]):
                    best = (x, sd, mo, pct, y)
                x += int(20 * scale)
            y += int(20 * scale)
        if best is None:
            print('-- [%s] S5.3 grain NOT MEASURED: no patch of the surface could be read' % label)
        else:
            x0, sd, mo, pct, y0 = best
            print('-- [%s] S5.3 grain on the flattest %dx%d px (%dx%d dp) patch of surface, at x %d y %d, out of %d patches tried: stdev %.2f, mode %d, pixels four or more levels above the mode %.1f%%'
                  % (label, pw, ph, 40, 20, x0, y0, seen, sd, mo, pct))

        # S3.5 the row title as the dump describes it, every attribute it carries
        for n in ns:
            if n['text'] and r0['t'] - 6 <= n['t'] and n['b'] <= r0['b'] + 6:
                raw = ''
                for k, v in n.get('attrs', {}).items():
                    if 'size' in k.lower() or 'font' in k.lower():
                        raw += ' %s=%s' % (k, v)
                print('-- [%s] S3.5 row title «%s» line box %d px = %.1f dp; textSize in the dump: %s'
                      % (label, n['text'][:26], n['h'], n['h'] / scale, raw.strip() or 'not carried by the dump'))
                break

    # The empty band above the bar: the thing that makes a screen look half-built even when
    # every measurement passes. Measured, not judged: content rows above lum 30, then the gap.
    lastc = None
    for yy in range(int(img.h * 0.45), (bt - 6) if bt else img.h):  # stop above the bar's own hairline
        n = sum(1 for xx in range(int(img.w * 0.04), int(img.w * 0.96), 3) if lum(img.px(xx, yy)) > 30)
        if n > 15:
            lastc = yy
    if lastc and bt:
        gap = bt - lastc
        print('-- [%s] EMPTY BAND above the bar: content ends at y=%d (%.1f dp), the bar starts at %d, so %.1f dp of nothing'
              % (label, lastc, lastc / scale, bt, gap / scale))
        if gap / scale >= 96:
            print('   NOTE [%s] a gap of %.0f dp reads as unfinished: either fill it or do not draw the surface that far' % (label, gap / scale))

    # S11 the bar: height, fill, the labels on it, and the selected pill
    if bt:
        labels = [n for n in ns if n['text'] and n['t'] >= bt]
        labels.sort(key=lambda n: n['l'])
        for n in labels:
            print('-- [%s] S11 bar label «%s» at x %d..%d, y %d..%d (%.1f dp tall)'
                  % (label, n['text'][:20], n['l'], n['r'], n['t'], n['b'], n['h'] / scale))
        # the selected pill: the clickable node on the bar whose own fill is not the bar fill
        barfill = img.px(img.w // 2, min(img.h - 4, bt + 8))
        picked = None
        for n in ns:
            if not n['clickable'] or n['t'] < bt or n['h'] < 20:
                continue
            c = img.px(int(((n['l'] + n['r']) / 2.0) * sx), int((bt + 30) * sy))
            if dist(c, barfill) > 3:
                picked = n
                break
        if picked:
            rr, why = radius_of(img, picked, sx, sy)
            print('-- [%s] S11 selected item on the bar: box %d x %d px = %.1f x %.1f dp, fill %s, radius %s'
                  % (label, picked['w'], picked['h'], picked['w'] / scale, picked['h'] / scale,
                     hexc(img.px(int(((picked['l'] + picked['r']) / 2.0) * sx), int((picked['t'] + 6) * sy))),
                     ('%.1f dp' % (rr / scale)) if rr else 'NOT MEASURED (%s)' % why))
        else:
            print('-- [%s] S11 selected item on the bar NOT MEASURED: no clickable node on the bar carries a fill of its own' % label)

    # S2.3 the gold: the colour most of the strongly warm pixels actually are
    freq = {}
    for y in range(0, img.h, 2):
        for x in range(0, img.w, 2):
            c = img.px(x, y)
            if c[0] > 120 and c[0] - c[2] > 60 and c[1] > 0.55 * c[0]:
                k = (c[0] // 8 * 8, c[1] // 8 * 8, c[2] // 8 * 8)
                freq[k] = freq.get(k, 0) + 1
    if freq:
        k = max(freq.items(), key=lambda kv: kv[1])[0]
        print('-- [%s] S2.3 gold %s (the dominant warm colour over %d sampled pixels)' % (label, hexc(k), sum(freq.values())))
    else:
        print('-- [%s] S2.3 gold NOT MEASURED: no warm pixel found' % label)

def near(hexval, target, tol):
    try:
        a = [int(hexval[i:i + 2], 16) for i in (1, 3, 5)]
        b = [int(target[i:i + 2], 16) for i in (1, 3, 5)]
    except Exception:
        return False, 0
    d = max(abs(a[i] - b[i]) for i in range(3))
    return d <= tol, d


def verdict(ok, text):
    print('   %s %s' % ('PASS' if ok else 'FAIL', text))


def contract():
    png, xml, density, label = sys.argv[2], sys.argv[3], float(sys.argv[4]), sys.argv[5]
    scale = density / 160.0
    img = Img(png)
    root, ns = nodes(xml)
    try:
        rm = root.get('bounds')
        a, b = rm.split('][')
        sw = int(b.strip(']').split(',')[0]) or img.w
        sh = int(b.strip(']').split(',')[1]) or img.h
    except Exception:
        sw, sh = img.w, img.h
    sx, sy = img.w / float(sw), img.h / float(sh)
    X8 = int(8 * scale * sx)          # the page margin the contract samples in
    print('== contract [%s] picture %dx%d, screen %dx%d, 1dp = %.3f px, margin x = %d px' % (label, img.w, img.h, sw, sh, scale, X8))

    bt = bar_top(img)
    bar_h = (img.h - bt) if bt else None

    # S2.1 surface
    ca = hexc(img.px(X8, int(img.h * 0.08)))
    cb = hexc(img.px(X8, int(img.h * 0.90)))
    la = [int(ca[1:3], 16), int(ca[3:5], 16), int(ca[5:7], 16)]
    lo = [0x0E, 0x0C, 0x08]
    hi = [0x13, 0x0F, 0x0A]
    inband = all(lo[i] - 2 <= la[i] <= hi[i] + 2 for i in range(3))
    print('-- S2.1 surface: A %s at x8dp y8%%, B %s at x8dp y90%%' % (ca, cb))
    verdict(inband, 'S2.1 A inside #0E0C08..#130F0A (band widened by 4 levels for the glow)')
    verdict(near(cb, '#060503', 3)[0], 'S2.1 B is #060503 +-3 (off by %d)' % near(cb, '#060503', 3)[1])

    # S5.1 gradient: four samples, luminance must fall, the last within +-3 of #060503
    pts = [img.px(X8, int(img.h * f)) for f in (0.08, 0.30, 0.60, 0.90)]
    lums = [lum(p) for p in pts]
    print('-- S5.1 gradient at 8/30/60/90%%: %s (luminance %.1f, %.1f, %.1f, %.1f)'
          % (', '.join(hexc(p) for p in pts), *lums))
    verdict(all(lums[i] > lums[i + 1] for i in range(3)), 'S5.1 luminance falls strictly top to bottom')
    verdict(near(hexc(pts[3]), '#060503', 3)[0], 'S5.1 the 90%% sample is #060503 +-3')

    # S5.2 glow: three sample points on plain surface. The y is chosen per screen, below any header
    # or chrome, because a corner patch that lands on an icon is a reading of the icon.
    PW, PH = 169, 21

    def patch(cx, cy, w=PW, h=PH, anchor=None):
        if anchor == 'left':
            x0 = 0
        elif anchor == 'right':
            x0 = img.w - w
        else:
            x0 = cx - w // 2
        y0 = cy - h // 2
        vals = [lum(img.px(x, y)) for y in range(max(0, y0), min(img.h, y0 + h))
                for x in range(max(0, x0), min(img.w, x0 + w))]
        if not vals:
            return None, None
        m = sum(vals) / len(vals)
        sd = math.sqrt(sum((v - m) ** 2 for v in vals) / len(vals))
        return m, sd

    # A fixed y samples wherever the glow happens to sit on that screen, which is how a glow that
    # exists reads as absent. Sweep the whole content area instead, keep only bands of plain surface,
    # and report the maximum and the y it was found at.
    best = None
    plain = 0
    swept = 0
    cy = int(img.h * 0.04)
    limit = (bt - int(8 * scale)) if bt else int(img.h * 0.85)
    while cy + PH < limit:
        cl, sdl = patch(0, cy, anchor='left')
        cc, sdc = patch(img.w // 2, cy)
        cr, sdr = patch(0, cy, anchor='right')
        if None not in (cl, cc, cr):
            rough = max(sdl, sdc, sdr)
            swept += 1
            if rough <= 2.5:
                plain += 1
                d = cc - max(cl, cr)
                if best is None or d > best[1]:
                    best = (cy, d, rough, cl, cc, cr)
        cy += int(4 * scale)
    if best is None:
        print('-- S5.2 glow NOT MEASURED: no band of plain surface was found to sample (%d bands swept)' % swept)
    else:
        cy, dgl, rough, cl, cc, cr = best
        ydp = cy / scale
        print('-- S5.2 glow patch %dx%d px (%.0f x %.0f dp), three points, swept %d bands of which %d are plain surface: maximum at y = %.0fdp'
              % (PW, PH, PW / scale, PH / scale, swept, plain, ydp))
        print('-- S5.2 glow: centre %.2f, corners %.2f / %.2f, centre minus brighter corner %+.2f at y=%.0fdp (roughness %.2f)'
              % (cc, cl, cr, dgl, ydp, rough))
        verdict(0.6 <= dgl <= 3.0, 'S5.2 glow in the contract band +0.6..+3.0 at this geometry')
        if dgl > 3.0:
            print('   NOTE S5.2 reads above +3.0, which is saturation (the corner patches sit inside the falloff and lift with the centre), not a stronger glow')
        if dgl < 0.6:
            print('   NOTE S5.2 the maximum anywhere on the plain surface is below the floor, so the glow is absent on this screen, not merely off-centre')

    # S2.5 bar fill, in a slot that is not selected: the left third
    if bt:
        cf = hexc(img.px(int(img.w * 0.12), min(img.h - 2, bt + int(60 * scale * sy))))
        print('-- S2.5 bar fill %s at x 12%%, y bar top + 60dp' % cf)
        verdict(near(cf, '#060503', 3)[0], 'S2.5 bar fill is #060503 +-3')
    else:
        print('-- S2.5 NOT MEASURED: no bar edge found')

    # S11.1 bar geometry: the top hairline, the fill, the height
    if bt:
        print('-- S11.1 bar height %d px = %.1f dp (expected 80.0 +-1)' % (bar_h, bar_h / scale))
        verdict(abs(bar_h / scale - 80.0) <= 1.0, 'S11.1 bar height')
        # the bar's own top hairline: the brightest row in the 6px above the bar
        best = None
        for y in range(max(0, bt - 6), bt + 2):
            vals = [lum(img.px(x, y)) for x in range(X8, img.w - X8, 4)]
            m = sum(vals) / len(vals)
            if best is None or m > best[1]:
                best = (y, m, hexc(img.px(img.w // 2, y)))
        print('-- S11.1 bar top rule at y=%d, colour %s' % (best[0], best[2]))
        verdict(near(best[2], '#3A3020', 6)[0], 'S11.1 bar top rule is #3A3020 +-6')

    # S11.2 the slots
    # the bar's slots are whatever the app puts there: read them from the dump, do not assume labels
    # the Scores bar names its three slots; another app may not, so fall back to the bar's own
    # geometry (three clickable thirds) and take whatever text sits inside each one.
    # the bar top is found from the pixels, so it can sit a pixel or two below the slot nodes themselves
    named = [n for n in ns if n['text'] in ('المباريات', 'الدوريات', 'الإعدادات') and n['t'] >= (bt or 0) - 8]
    slots = named if len(named) == 3 else []
    for n in ([] if slots else ns):
        if not n['clickable'] or n['t'] < (bt or 0) - 8 or n['h'] < 20:
            continue
        if abs(n['w'] - sw / 3.0) <= 6:
            label = n['text'] or next((c['text'] for c in ns
                                       if c['text'] and n['t'] <= c['t'] <= n['b']
                                       and n['l'] <= c['l'] <= n['r']), '')
            if label:
                slots.append(dict(n, text=label))
    slots.sort(key=lambda n: n['l'])
    print('-- S11.2 slots found: %d (%s)' % (len(slots), ', '.join('«%s» %dpx' % (n['text'], n['w']) for n in slots)))
    if not slots:
        print('   S11.2 NOT MEASURED: no slot nodes in the bar band, so this screen carries no bottom bar to read')
    else:
        verdict(len(slots) == 3, 'S11.2 exactly three slots')
    for n in slots:
        verdict(abs(n['w'] / scale - sw / 3.0 / scale) <= 1.0, 'S11.2 «%s» width %.1f dp against %.1f dp' % (n['text'], n['w'] / scale, sw / 3.0 / scale))

    # S11.3 the pill: the painted fill inside the bar, not the slot node (a slot is icon plus label,
    # so its box is always taller than the pill). Modal fill in the bar band, then the band of rows
    # that actually carry it.
    if bt:
        freq = {}
        for y in range(bt, img.h, 2):
            for x in range(0, img.w, 2):
                c = img.px(x, y)
                if lum(c) > 8:
                    freq[c] = freq.get(c, 0) + 1
        if not freq:
            print('-- S11.3 NOT MEASURED: the bar carries no fill colour')
        else:
            fillc = max(freq.items(), key=lambda kv: kv[1])[0]
            # a neutral grey is label ink or a divider, never the gold-tinted pill fill; judging it
            # as a pill turns a bar with no selection into a bogus width verdict
            if max(fillc) - min(fillc) <= 6 and lum(fillc) > 40:
                print('-- S11.3 NOT MEASURED: the modal colour in the bar band is the neutral grey %s, which is label ink, so this screen paints no pill' % hexc(fillc))
                fillc = None
            if fillc is not None:
                rows = {}
                for y in range(bt, img.h):
                    xs = [x for x in range(img.w) if dist(img.px(x, y), fillc) <= 4]
                    if xs:
                        rows[y] = (len(xs), min(xs), max(xs))
                if not rows:
                    print('-- S11.3 NOT MEASURED: no pill-shaped block of %s was found in the bar' % hexc(fillc))
                else:
                    mx = max(v[0] for v in rows.values())
                    core = [y for y, v in rows.items() if v[0] >= 0.3 * mx]
                    y0, y1 = min(core), max(core)
                    x0 = min(rows[y][1] for y in core)
                    x1 = max(rows[y][2] for y in core)
                    w, h = (x1 - x0) / scale, (y1 - y0) / scale
                    print('-- S11.3 pill fill %s, solid box x %d..%d y %d..%d = %.1f x %.1f dp; with a 2px antialiased edge %.1f x %.1f dp (expected 64 x 32 +-2)'
                          % (hexc(fillc), x0, x1, y0, y1, w, h, (x1 - x0 + 4) / scale, (y1 - y0 + 4) / scale))
                    verdict(abs(w - 64) <= 2, 'S11.3 pill width')
                    verdict(abs(h - 32) <= 2, 'S11.3 pill height')
                    yprobe = y0 + int(1 * scale)
                    row = [x for x in range(img.w) if dist(img.px(x, yprobe), fillc) <= 4]
                    if row:
                        wid = (max(row) - min(row)) / scale
                        print('-- S11.3 at 1dp below the pill top the filled width is %.1f dp against the full %.1f dp' % (wid, w))
                        verdict(w - wid >= 9, 'S11.3 corner reads as a 16dp radius by the width test')

    # S11.4 icon and label geometry
    if bt:
        for n in slots:
            ink = None
            for cand in ns:
                if cand['text'] == n['text'] and cand['t'] >= bt:
                    ink = cand
                    break
            if not ink:
                continue
            barfill = img.px(int(img.w * 0.12), min(img.h - 2, bt + int(60 * scale)))
            ih = ink_of(img, ink, sx, sy, barfill)
            ys = []
            for y in range(ink['t'], min(img.h, ink['b'])):
                for x in range(ink['l'], min(img.w, ink['r'])):
                    if lum(img.px(x, y)) > 60:
                        ys.append(y)
                        break
            centre_dp = (((min(ys) + max(ys)) / 2.0) - (bt or 0)) / scale if ys else ((ink['t'] + ink['b']) / 2.0 - (bt or 0)) / scale
            print('-- S11.4 «%s» label ink y %s..%s, ink %s dp, centre %.1f dp below the bar top (ink band 9..14 dp, centre 52 +-2)'
                  % (n['text'], min(ys) if ys else ink['t'], max(ys) if ys else ink['b'], ('%.1f' % (ih / scale)) if ih else 'NOT MEASURED', centre_dp))
            break

    # S11.5 the bar colours, from the label nodes themselves
    for n in slots:
        if n['t'] < (bt or 0):
            continue
        lit = [img.px(x, y) for y in range(n['t'], min(img.h, n['b']))
               for x in range(n['l'], min(img.w, n['r']))]
        lit = [c for c in lit if lum(c) > 60]
        if lit:
            mx = max(lum(c) for c in lit)
            core = [c for c in lit if lum(c) >= mx - 6]
            k = tuple(int(sum(c[i] for c in core) / len(core)) for i in range(3))
            col = hexc(k)
            print('-- S11.5 «%s» label colour %s (the glyph core: %d pixels within 6 levels of the brightest)' % (n['text'], col, len(core)))
            okg, dg = near(col, '#D9AF4A', 6)
            okc, dc = near(col, '#8C8C8C', 6)
            if okg:
                print('   PASS S11.5 «%s» reads as the selected colour #D9AF4A (off by %d)' % (n['text'], dg))
            elif okc:
                print('   PASS S11.5 «%s» reads as the unselected colour #8C8C8C (off by %d)' % (n['text'], dc))
            else:
                print('   FAIL S11.5 «%s» is neither #D9AF4A (off by %d) nor #8C8C8C (off by %d)' % (n['text'], dg, dc))
    # S3.5 the row title ink, for the band and the scale test
    rows = rows_from(ns, sw)
    if rows:
        r0 = rows[0]
        fill = img.px(int((r0['l'] + 6) * sx), int((r0['t'] + r0['h'] / 2.0) * sy))
        for n in ns:
            if n['text'] and r0['t'] - 6 <= n['t'] and n['b'] <= r0['b'] + 6:
                ih = ink_of(img, n, sx, sy, fill)
                if ih:
                    print('-- S3.5 row title «%s» ink %d px = %.1f dp (band at scale 1.0: 14..21 dp)'
                          % (n['text'][:24], ih, ih / scale))
                break


if len(sys.argv) > 1 and sys.argv[1] == 'contract':
    contract()
elif len(sys.argv) > 1 and sys.argv[1] == 'audit':
    audit()
else:
    main()
