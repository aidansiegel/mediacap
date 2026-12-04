#!/usr/bin/env python3
"""Map of the files on a data disc, by type, for the progress pie and damage reports.

  discmap.py build BLOCKS < report    xorriso "File data lba:" lines (mediacap-remote filemap) -> map
  discmap.py summary MAP              "photos 62% · video 20% · ..." (by space on the disc)
  discmap.py screen MAP               one line for the laptop's screen: total, summary, color runs
  discmap.py damage MAP RANGES        RANGES like "100-120,130": add them to the map (drawn red)
                                      and print each file they hit, one per line
  discmap.py is-dvd-video MAP         exit 0 if the disc is a DVD-Video (has VIDEO_TS)
  discmap.py movie-name LABEL         THE_MATRIX_WS -> The Matrix

Only the disc's directory is read (where each file starts and how long it is); no file
contents. Map file format:
  MAP2
  <total blocks>
  F<TAB>start<TAB>blocks<TAB>type<TAB>path       one per file extent
  D<TAB>start<TAB>blocks                         unreadable sectors (after a rescue read)
"""
import bisect, os, sys

# Colors (SGR codes) by type; the same legend on every disc. Red is only ever damage.
# Video is 35 shown as purple: cdprogress draws it in true color on the Mac,
# and mediacap-screen loads purple into console slot 5 on the laptop's screen.
TYPES = [  # (type, label, color, extensions)
    ("photo", "photos", 93, "jpg jpeg jpe png gif bmp tif tiff heic heif psd crw cr2 nef orf arw dng "
                            "raf pef srf thm pct pict jp2"),
    ("video", "video", 35, "mov avi mpg mpeg mpe mp4 m4v wmv asf vob ifo bup m2ts mts m2t 3gp 3g2 dv "
                           "flv mkv rm rmvb mod tod divx xvid ogm"),
    ("audio", "music/audio", 96, "mp3 m4a m4p m4b aac wav aif aiff aifc wma ogg flac mid midi amr ra caf"),
    ("doc", "documents", 94, "doc docx dot pdf txt rtf rtfd xls xlsx csv ppt pptx pps pages numbers key "
                             "odt ods odp html htm xml wpd wps eml mbox msg vcf ics tex md"),
    ("program", "programs/archives", 92, "exe dll msi dmg pkg mpkg app zip sit sitx rar 7z gz tgz bz2 "
                                         "xz tar iso img toast bin cue cab jar sys drv ocx"),
]
OTHER = ("other", "other", 37)
DAMAGE = 91
BY_EXT = {e: t for t, _, _, exts in TYPES for e in exts.split()}
LABEL = {t: l for t, l, _, _ in TYPES}; LABEL[OTHER[0]] = OTHER[1]
COLOR = {t: c for t, _, c, _ in TYPES}; COLOR[OTHER[0]] = OTHER[2]


def kind(path):
    base = path.rsplit("/", 1)[-1]
    ext = base.rsplit(".", 1)[-1].lower() if "." in base else ""
    return BY_EXT.get(ext, OTHER[0])


def unquote(s):
    """xorriso quotes paths shell-style: 'it'"'"'s.JPG' -> it's.JPG"""
    s = s.strip()
    if len(s) >= 2 and s[0] == "'" and s[-1] == "'":
        s = s[1:-1].replace("'\"'\"'", "'")
    return s


def build(total, lines):
    files = []
    for line in lines:
        if not line.startswith("File data lba:"):
            continue
        parts = line[len("File data lba:"):].split(",", 4)
        if len(parts) < 5:
            continue
        try:
            start, blocks = int(parts[1]), int(parts[2])
        except ValueError:
            continue
        path = unquote(parts[4]).lstrip("/")
        if blocks > 0:
            files.append((start, blocks, kind(path), path))
    files.sort()
    out = ["MAP2", str(total)]
    out += ["F\t%d\t%d\t%s\t%s" % (s, b, k, p.replace("\t", " ").replace("\n", " ")) for s, b, k, p in files]
    return "\n".join(out) + "\n" if files else ""


def load(path):
    m = {"total": 1, "files": [], "damage": []}
    with open(path, encoding="utf-8", errors="replace") as f:
        lines = f.read().splitlines()
    if not lines or lines[0] != "MAP2":
        return None
    m["total"] = max(1, int(lines[1]))
    for l in lines[2:]:
        p = l.split("\t")
        if p[0] == "F" and len(p) >= 5:
            m["files"].append((int(p[1]), int(p[2]), p[3], p[4]))
        elif p[0] == "D" and len(p) >= 3:
            m["damage"].append((int(p[1]), int(p[2])))
    m["files"].sort()
    return m


def summary(m):
    size = {}
    for _, b, k, _ in m["files"]:
        size[k] = size.get(k, 0) + b
    used = sum(size.values()) or 1
    parts = ["%s %d%%" % (LABEL[k], round(100.0 * b / used)) for k, b in
             sorted(size.items(), key=lambda kv: -kv[1]) if 100.0 * b / used >= 1]
    return " · ".join(parts) or "data disc"


def runs(m, max_runs=400):
    """Color runs over the whole disc: (start, end, color). Gaps (the filesystem's own
    records) take the color of the file before them; damage is laid on top in red."""
    out = []
    pos, color = 0, OTHER[2]
    for s, b, k, _ in m["files"]:
        if s > pos:
            out.append([pos, s, color])
        color = COLOR[k]
        out.append([max(s, pos), s + b, color])
        pos = max(pos, s + b)
    if pos < m["total"]:
        out.append([pos, m["total"], color])
    for s, b in m["damage"]:                    # paint damage over whatever was there
        cut = []
        for r in out:
            if r[1] <= s or r[0] >= s + b:
                cut.append(r)
                continue
            if r[0] < s:
                cut.append([r[0], s, r[2]])
            if r[1] > s + b:
                cut.append([s + b, r[1], r[2]])
        cut.append([s, s + b, DAMAGE])
        out = sorted(cut)
    merged = []                                 # join neighbors of the same color
    for r in out:
        if r[1] <= r[0]:
            continue
        if merged and merged[-1][2] == r[2] and merged[-1][1] >= r[0]:
            merged[-1][1] = max(merged[-1][1], r[1])
        else:
            merged.append(list(r))
    if len(merged) > max_runs:                  # thousands of tiny files: keep the screen line short
        tiny = m["total"] / (max_runs * 2.0)
        kept = [r for r in merged if r[1] - r[0] >= tiny or r[2] == DAMAGE]
        merged = kept or merged[:max_runs]
    return [tuple(r) for r in merged]


def file_at(m, lba):
    starts = [f[0] for f in m["files"]]
    i = bisect.bisect_right(starts, lba) - 1
    if i >= 0 and lba < m["files"][i][0] + m["files"][i][1]:
        return m["files"][i][3]
    return None


def parse_ranges(text):
    out = []
    for part in (text or "").replace(" ", "").split(","):
        if not part:
            continue
        a, _, b = part.partition("-")
        a = int(a); b = int(b) if b else a
        out.append((a, b - a + 1))
    return out


def is_dvd_video(m):
    return any(p.upper().endswith("VIDEO_TS/VIDEO_TS.IFO") or p.upper() == "VIDEO_TS.IFO" for _, _, _, p in m["files"])


# Labels on pressed movie DVDs carry packaging words; drop them for the suggested name.
JUNK = {"WS", "FS", "WIDESCREEN", "FULLSCREEN", "FULL", "SCREEN", "NTSC", "PAL", "16X9", "4X3",
        "R1", "R2", "DVD", "SE", "CE", "DISC", "DISK", "D1", "D2", "D3", "SIDE", "A", "B"}


def movie_name(label):
    import re
    words = [w for w in re.split(r"[_\s.]+", label.strip()) if w]
    disc = None
    keep = []
    for i, w in enumerate(words):
        u = w.upper()
        m = re.fullmatch(r"(?:DISC|DISK|D)(\d)", u)
        if m:
            disc = m.group(1); continue
        if u in ("DISC", "DISK") and i + 1 < len(words) and words[i + 1].isdigit():
            disc = words[i + 1]; continue
        if u in JUNK or (disc and w == disc):
            continue
        keep.append(w)
    small = {"a", "an", "and", "the", "of", "in", "on", "at", "to", "for", "or"}
    def case(i, w):
        if not w.isupper():
            return w[:1].upper() + w[1:]           # mixed case on the label: keep it
        return w.capitalize() if i == 0 or w.lower() not in small else w.lower()
    title = " ".join(case(i, w) for i, w in enumerate(keep)) or label
    return title + (" (disc %s)" % disc if disc else "")


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "movie-name":
        print(movie_name(sys.argv[2]))
        return
    if cmd == "is-dvd-video":
        m = load(sys.argv[2])
        sys.exit(0 if m and is_dvd_video(m) else 1)
    if cmd == "build":
        sys.stdout.write(build(int(sys.argv[2]), sys.stdin.read().splitlines()))
    elif cmd in ("summary", "screen", "damage"):
        m = load(sys.argv[2])
        if not m:
            sys.exit(1)
        if cmd == "summary":
            print(summary(m))
        elif cmd == "screen":
            print("%d\t%s\t%s" % (m["total"], summary(m), ",".join("%d:%d:%d" % r for r in runs(m))))
        else:
            bad = parse_ranges(sys.argv[3])
            with open(sys.argv[2], "a") as f:
                for s, b in bad:
                    f.write("D\t%d\t%d\n" % (s, b))
            hit = []
            for s, b, _, p in m["files"]:
                if any(s < bs + bb and bs < s + b for bs, bb in bad) and p not in hit:
                    hit.append(p)
            print("\n".join(hit))
    else:
        print(__doc__, file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
