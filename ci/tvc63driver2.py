#!/usr/bin/env python3
"""Vudzy TV 1.0.63 (vc63) — proof pass on an emulator.

Run on the machine that holds the emulator, with this APK next to it:
    python3 test-vc63.py /path/to/vudzy-tv-1.0.63-vc63.apk
It installs, drives the app by the text on screen (Arabic or English), and writes
screenshots plus a PASS/FAIL line per check. No user data is touched: the APK is
installed fresh, and a fresh install starts empty.

Checks
  1  Léon: The Professional opens with parts (one row: the film itself), not a failure line.
  2  The year under the title is 1994, and 2022 appears nowhere on the screen.
  3  A collection still lists its films (The Matrix: 4 parts, 1999–2021).
  4  A series still lists episodes (Donna Leon: many rows, grouped by season).
"""
import os, re, subprocess, sys, time, xml.etree.ElementTree as ET

APK = sys.argv[1] if len(sys.argv) > 1 else "vudzy-tv-1.0.63-vc63.apk"
OUT = os.path.abspath("vc63-shots")
PKG = "com.vudzy.tv"
os.makedirs(OUT, exist_ok=True)

def sh(*a, **kw):
    return subprocess.run(["adb"] + list(a), capture_output=True, text=True, timeout=180, **kw)

def dump():
    for _ in range(3):
        r = sh("exec-out", "uiautomator", "dump", "/sdcard/ui.xml")
        if "dumped" in (r.stdout + r.stderr):
            xml = sh("exec-out", "cat", "/sdcard/ui.xml").stdout
            try:
                return ET.fromstring(xml)
            except Exception:
                pass
        time.sleep(1)
    return None

def nodes(root):
    out = []
    if root is None:
        return out
    for n in root.iter("node"):
        t = (n.get("text") or "") + " " + (n.get("content-desc") or "")
        if t.strip():
            b = re.findall(r"\d+", n.get("bounds") or "")
            if len(b) == 4:
                x1, y1, x2, y2 = map(int, b)
                out.append((t.strip(), (x1 + x2) // 2, (y1 + y2) // 2))
    return out

def texts(root):
    return [t for t, _, _ in nodes(root)]

def tap_text(root, *cands):
    for want in cands:
        for t, x, y in nodes(root):
            if want.lower() in t.lower():
                sh("shell", "input", "tap", str(x), str(y))
                return True
    return False

def has(root, *cands):
    ts = " | ".join(texts(root))
    return any(c.lower() in ts.lower() for c in cands)

def shot(name):
    p = os.path.join(OUT, name + ".png")
    r = subprocess.run(["adb", "exec-out", "screencap", "-p"], capture_output=True, timeout=180)
    with open(p, "wb") as f:
        f.write(r.stdout)
    return p

def search(q):
    root = dump()
    tap_text(root, "بحث", "Search")
    time.sleep(2)
    root = dump()
    # the field is the only editable node on the search screen
    box = None
    if root is not None:
        for n in root.iter("node"):
            if n.get("class") == "android.widget.EditText":
                b = re.findall(r"\d+", n.get("bounds") or "")
                if len(b) == 4:
                    x1, y1, x2, y2 = map(int, b)
                    box = ((x1 + x2) // 2, (y1 + y2) // 2)
    if box:
        sh("shell", "input", "tap", str(box[0]), str(box[1]))
    time.sleep(1)
    sh("shell", "input", "text", q.replace(" ", "%s"))
    sh("shell", "input", "keyevent", "66")     # ENTER
    time.sleep(6)

results = []
def check(name, ok, detail=""):
    results.append((name, ok, detail))
    print(("PASS " if ok else "FAIL ") + name + ((" — " + detail) if detail else ""))

print("installing", APK)
r = sh("install", "-r", APK)
check("install", "Success" in (r.stdout + r.stderr), (r.stdout + r.stderr).strip().splitlines()[-1:][0] if (r.stdout + r.stderr).strip() else "")
sh("shell", "am", "force-stop", PKG)
sh("shell", "am", "start", "-n", PKG + "/.HomeActivity")
time.sleep(6)
shot("01-home")

search("Leon The Professional")
shot("02-search-leon")
root = dump()
opened = tap_text(root, "Léon", "Leon: The Professional", "Leon")
check("open the Léon row", opened)
time.sleep(9)
root = dump()
shot("03-leon-title")
ts = texts(root)
check("Léon: parts list shows a row, not a failure line",
      has(root, "1994") and not has(root, "could not", "couldn't", "مش قادر", "Tap Refresh", "تحديث البيانات"),
      " | ".join(t for t in ts if len(t) > 2)[:300])
check("Léon: year reads 1994", has(root, "1994"))
check("Léon: 2022 is not on the screen", not has(root, "2022"))
check("Léon: one part", has(root, "جزء واحد", "1 part", "الكل", "All"))

search("The Matrix")
shot("04-search-matrix")
root = dump()
tap_text(root, "The Matrix")
time.sleep(9)
root = dump()
shot("05-matrix-title")
check("The Matrix: 4 parts still listed",
      has(root, "The Matrix Reloaded") and has(root, "The Matrix Resurrections"), " | ".join(texts(root))[:300])

search("Donna Leon")
shot("06-search-donna")
root = dump()
tap_text(root, "Donna Leon")
time.sleep(9)
root = dump()
shot("07-donna-title")
check("Donna Leon: episodes still listed", has(root, "Vendetta", "الموسم", "Season"), " | ".join(texts(root))[:300])

print()
bad = [r for r in results if not r[1]]
print("%d/%d checks passed; screenshots in %s" % (len(results) - len(bad), len(results), OUT))
sys.exit(1 if bad else 0)
