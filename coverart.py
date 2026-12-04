#!/usr/bin/env python3
"""Album cover -> a blocky picture in the cover's own colors, for the CD progress pie.

  coverart.py RELEASE_ID      (an album, by MusicBrainz release id) print it as four lines:
                                ART2
                                8 palette colors as rrggbb, comma-separated
                                N (the grid size, 84)
                                N*N digits, each a palette index, row by row

Fetches the release's small front thumbnail from the Cover Art Archive, averages it down
to 84x84 with macOS `sips`, picks the cover's 8 main colors (k-means), and snaps every cell
to one of them. 84 divides evenly into both disc sizes (28 blocks on the Mac, 42 on the laptop);
the pie averages it down to whatever size it draws. Prints nothing (exit 1) when there's no
cover, no network, or no sips; the pie then uses its rainbow.

  coverart.py --movie "TITLE [(YEAR)]"   a film's poster instead, from its Wikipedia article
                                         (the middle square of it, since posters are tall)
"""
import json, os, re, struct, subprocess, sys, tempfile, urllib.parse, urllib.request

# Contact in the User-Agent, as MusicBrainz and Wikimedia ask (Wikimedia's image server
# refuses requests without a working contact).
UA = "mediacap/1.0 (https://github.com/aidansiegel/mediacap) python-urllib"
N, K = 84, 8


def download(url, path):
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=20) as r, open(path, "wb") as f:
        f.write(r.read())


def fetch(release_id, path):
    download("https://coverartarchive.org/release/%s/front-250" % release_id, path)


def pick_poster(data, title, year=None):
    """From a Wikipedia search (pageimages + short descriptions), the film's thumbnail URL.
    A film's short description reads like "1999 film by the Wachowskis" or "2001 Japanese
    animated film": a year, then "film". (A director's, "American film director (born
    1965)", has no year before "film".) Exact title matches and YEAR, if given, rank first."""
    pages = (data.get("query") or {}).get("pages", {}).values()
    def score(p):
        d = ((p.get("pageprops") or {}).get("wikibase-shortdesc") or "").lower()
        m = re.search(r"\b((?:19|20)\d\d)\b[^()]*\bfilm\b", d)
        if "thumbnail" not in p or not m:
            return None
        t = re.sub(r"\s*\((?:\d{4} )?film\)$", "", p.get("title", "")).lower()
        return (0 if year and m.group(1) == year else 1, 0 if t == title.lower() else 1, p.get("index", 99))
    ranked = sorted((sc, p) for p in pages for sc in [score(p)] if sc is not None)
    return ranked[0][1]["thumbnail"]["source"] if ranked else None


def poster_url(name):
    m = re.match(r"^(.*?)\s*\((\d{4})\)\s*(?:\(disc \d+\))?\s*$", name)
    title, year = (m.group(1), m.group(2)) if m else (re.sub(r"\s*\(disc \d+\)$", "", name), None)
    q = "%s %s film" % (title, year) if year else '"%s" film' % title
    url = "https://en.wikipedia.org/w/api.php?" + urllib.parse.urlencode({
        "action": "query", "format": "json", "generator": "search", "gsrsearch": q,
        "gsrnamespace": 0, "gsrlimit": 6, "prop": "pageimages|pageprops",
        "piprop": "thumbnail", "pithumbsize": 300, "pilicense": "any", "ppprop": "wikibase-shortdesc"})
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=20) as r:
        return pick_poster(json.load(r), title, year)


def bmp_pixels(path):
    """24- or 32-bit uncompressed BMP -> rows of (r, g, b), top row first."""
    d = open(path, "rb").read()
    off, = struct.unpack_from("<I", d, 10)
    w, h, _, bpp = struct.unpack_from("<iiHH", d, 18)
    step = bpp // 8
    stride = (w * step + 3) & ~3
    rows = []
    for y in range(abs(h)):
        base = off + y * stride
        rows.append([(d[base + x * step + 2], d[base + x * step + 1], d[base + x * step]) for x in range(w)])
    return rows[::-1] if h > 0 else rows       # positive height = stored bottom-up


def dist2(p, q):
    return (p[0] - q[0]) ** 2 + (p[1] - q[1]) ** 2 + (p[2] - q[2]) ** 2


def kmeans(px, k=K, rounds=15):
    """The cover's k main colors. Starts from the darkest pixel, then the farthest ones."""
    cent = [min(px, key=sum)]
    while len(cent) < k:
        cent.append(max(px, key=lambda p: min(dist2(p, c) for c in cent)))
    for _ in range(rounds):
        groups = [[] for _ in cent]
        for p in px:
            groups[min(range(len(cent)), key=lambda i: dist2(p, cent[i]))].append(p)
        cent = [tuple(sum(ch) / len(g) for ch in zip(*g)) if g else cent[i] for i, g in enumerate(groups)]
    return [tuple(int(v + 0.5) for v in c) for c in cent]


def square(src, bmp):
    """Shrink so the short side is N, take the middle N x N, save as BMP (sips)."""
    out = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", src], capture_output=True, text=True).stdout
    w = int(re.search(r"pixelWidth: (\d+)", out).group(1)); h = int(re.search(r"pixelHeight: (\d+)", out).group(1))
    nw, nh = (N, max(N, round(h * N / w))) if w <= h else (max(N, round(w * N / h)), N)
    q = dict(stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
    subprocess.run(["sips", "-s", "format", "bmp", "--resampleHeightWidth", str(nh), str(nw), src, "--out", bmp], **q)
    subprocess.run(["sips", "--cropToHeightWidth", str(N), str(N), bmp], **q)


def picture(release_id=None, url=None):
    with tempfile.TemporaryDirectory() as t:
        src, bmp = os.path.join(t, "cover"), os.path.join(t, "cover.bmp")
        if url:
            download(url, src)
        else:
            fetch(release_id, src)
        square(src, bmp)
        px = [p for row in bmp_pixels(bmp) for p in row]
    pal = kmeans(px[::3])                       # a third of the cells is plenty to find colors
    idx = [min(range(len(pal)), key=lambda i: dist2(p, pal[i])) for p in px]
    return pal, idx


def main():
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    try:
        if sys.argv[1] == "--movie":
            url = poster_url(sys.argv[2])
            if not url:
                sys.exit(1)
            pal, idx = picture(url=url)
        else:
            pal, idx = picture(sys.argv[1])
    except Exception:
        sys.exit(1)
    print("ART2")
    print(",".join("%02x%02x%02x" % c for c in pal))
    print(N)
    print("".join(str(i) for i in idx))


if __name__ == "__main__":
    main()
