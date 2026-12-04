#!/usr/bin/env python3
"""Progress shown as a CD that fills in like a pie chart, drawn in the terminal.

  cdprogress.py init                     clear the screen, pin a disc area at the top
  cdprogress.py pipe --done D --total T --title TEXT [--label TEXT]
                                         copy stdin to stdout, redrawing the disc as bytes flow;
                                         D bytes were already done before this pipe started
  cdprogress.py draw --done D --total T --title TEXT [--label TEXT]   draw once
  cdprogress.py finish                   unpin, cursor below

Works on the Linux text console (16 colors, half-block characters) and in Mac Terminal.
When stderr isn't a terminal, it prints a plain percent line now and then instead.
"""
import math, os, shutil, sys, time

ROWS = 14            # disc height in text rows (2 "pixels" per row with half blocks)
TOP = 2              # rows of status text under the disc
RAINBOW = [91, 93, 92, 96, 94, 95]   # bright red, yellow, green, cyan, blue, magenta
GREY, LIGHT, RIM = 90, 37, 97


def tty():
    return sys.stderr.isatty()


def size():
    # Ask stderr: in pipe mode stdout is the data pipe, not the terminal.
    try:
        s = os.get_terminal_size(sys.stderr.fileno())
        return s.columns, s.lines
    except OSError:
        s = shutil.get_terminal_size((80, 24))
        return s.columns, s.lines


def disc_rows():
    """Disc height that still leaves room for a few log lines; 0 = too short, text only."""
    _, lines = size()
    rows = min(ROWS, lines - TOP - 6)
    return rows if rows >= 5 else 0


# Album cover (coverart.py output: "ART2", palette, N, N*N palette indices). When set, the
# filled part of the disc shows the cover in its own colors instead of the rainbow. mediacap
# passes it in a file named by MEDIACAP_ART; mediacap-screen sets it from the stream.
# ART_MODE "rgb" draws true colors (Mac terminals); "slots" uses console color slots that
# mediacap-screen has loaded with the palette (the laptop's screen can't do true color).
ART = None
ART_MODE = "rgb"
SLOT_CODES = [31, 32, 33, 34, 35, 36, 91, 92, 93, 94, 95, 96]   # slots 1-6 and 9-14


def parse_art(text):
    try:
        lines = text.split()
        if lines[0] != "ART2":
            return None
        pal = [tuple(int(h[i:i + 2], 16) for i in (0, 2, 4)) for h in lines[1].split(",")]
        n = int(lines[2])
        idx = [int(ch) for ch in lines[3]]
        if len(idx) != n * n or not pal or max(idx) >= len(pal):
            return None
        return {"pal": pal[:len(SLOT_CODES)], "n": n, "idx": idx, "grids": {}}
    except (ValueError, IndexError):
        return None


if os.environ.get("MEDIACAP_ART"):
    try:
        ART = parse_art(open(os.environ["MEDIACAP_ART"]).read())
    except OSError:
        ART = None


# Data-disc map (discmap.py): the pie is colored by the type of file at each spot on the
# disc (photos yellow, video magenta, ...; red = unreadable). mediacap passes the map file in
# MEDIACAP_MAP; mediacap-screen gets the color runs from the stream. MAP = {"total", "runs", "m"}.
MAP = None
# Map colors drawn as something other than the console's own: video (35) is purple. On the
# Mac it's true color; on the laptop's screen mediacap-screen loads it into that slot (SLOTS = True).
CUSTOM = {35: (139, 92, 246)}
SLOTS = False


def set_runs(total, text):
    global MAP
    try:
        runs = [tuple(int(v) for v in r.split(":")) for r in text.split(",") if r]
        MAP = {"total": max(1, int(total)), "runs": runs, "starts": [r[0] for r in runs], "m": None}
    except ValueError:
        MAP = None


if os.environ.get("MEDIACAP_MAP"):
    try:
        sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
        import discmap
        _m = discmap.load(os.environ["MEDIACAP_MAP"])
        if _m:
            set_runs(_m["total"], ",".join("%d:%d:%d" % r for r in discmap.runs(_m)))
            MAP["m"] = _m
    except Exception:
        MAP = None


def map_color(a):
    import bisect
    lba = a * MAP["total"]
    i = bisect.bisect_right(MAP["starts"], lba) - 1
    if i < 0:
        return str(GREY)
    c = MAP["runs"][i][2]
    if c in CUSTOM and not SLOTS:
        return "38;2;%d;%d;%d" % CUSTOM[c]
    return str(c)


def current_file(byte_pos):
    """Path of the file being read at this byte offset of the image, if known."""
    if MAP and MAP.get("m"):
        import discmap
        return discmap.file_at(MAP["m"], byte_pos // 2048)
    return None


def art_grid(w):
    """The cover averaged down to w x w blocks, each snapped to the nearest palette color."""
    g = ART["grids"].get(w)
    if g is None:
        n, idx, pal = ART["n"], ART["idx"], ART["pal"]
        g = []
        for gy in range(w):
            for gx in range(w):
                cells = [pal[idx[y * n + x]] for y in range(gy * n // w, max(gy * n // w + 1, (gy + 1) * n // w))
                         for x in range(gx * n // w, max(gx * n // w + 1, (gx + 1) * n // w))]
                avg = [sum(ch) / len(cells) for ch in zip(*cells)]
                g.append(min(range(len(pal)), key=lambda i: sum((a - b) ** 2 for a, b in zip(avg, pal[i]))))
        ART["grids"][w] = g
    return g


def art_color(x, y, cx, cy, r, w):
    gx = min(w - 1, max(0, int(((x - cx) / r + 1) / 2 * w)))
    gy = min(w - 1, max(0, int(((y - cy) / r + 1) / 2 * w)))
    i = art_grid(w)[gy * w + gx]
    if ART_MODE == "slots":
        return str(SLOT_CODES[i])
    return "38;2;%d;%d;%d" % ART["pal"][i]


def bg(c):
    """Background version of a foreground color."""
    return "48" + c[2:] if c.startswith("38;") else str(int(c) + 10)


def pixel(x, y, cx, cy, r, frac, w=0):
    """Foreground color (SGR parameters) for a pixel, or None for background.
    w = the disc's width in pixels, used to size the cover picture."""
    dx, dy = x - cx, (y - cy)
    d = math.hypot(dx, dy) / r
    if d > 1.0 or d < 0.14:
        return None                          # outside, or the center hole
    if d < 0.38:
        return str(LIGHT)                    # clear clamping ring
    if d > 0.97:
        return str(RIM)                      # outer edge
    a = (math.atan2(dx, -dy) / (2 * math.pi)) % 1.0   # 0 at 12 o'clock, clockwise
    if a <= frac:
        if ART and w:                        # an album cover or movie poster wins
            return art_color(x, y, cx, cy, r, w)
        if MAP:
            return map_color(a)
        return str(RAINBOW[min(len(RAINBOW) - 1, int(a * len(RAINBOW)))])   # clean wedges, like a pie
    return str(GREY)


def disc_lines(frac, rows=ROWS):
    w = rows * 2                             # console cells are ~1:2, half blocks make square pixels
    r = rows - 0.5
    cx, cy = w / 2 - 0.5, rows - 0.5
    out = []
    for row in range(rows):
        line = []
        for col in range(w):
            top = pixel(col, row * 2, cx, cy, r, frac, w)
            bot = pixel(col, row * 2 + 1, cx, cy, r, frac, w)
            if top is None and bot is None:
                line.append("\033[0m ")
            elif bot is None:
                line.append("\033[0;%sm▀" % top)
            elif top is None:
                line.append("\033[0;%sm▄" % bot)
            else:
                line.append("\033[0;%s;%sm▀" % (top, bg(bot)))
        out.append("".join(line) + "\033[0m")
    return out


def disc_cells(frac, rows):
    """The disc one pixel per text cell (two full blocks wide), foreground colors only.
    For the Linux console (the laptop's own screen), which has no bright backgrounds."""
    r = rows / 2.0
    c = r - 0.5
    out = []
    for y in range(rows):
        line = []
        for x in range(rows):
            p = pixel(x, y, c, c, r, frac, rows)
            line.append("\033[0m  " if p is None else "\033[0;%sm██" % p)
        out.append("".join(line) + "\033[0m")
    return out


# Mirror to the laptop's screen (server/mediacap-screen): when `mediacap` opened that stream, it passes
# the file descriptor in MEDIACAP_SCREEN_FD and we send "P<TAB>frac<TAB>title<TAB>label<TAB>eta".
try:
    SCREEN_FD = int(os.environ.get("MEDIACAP_SCREEN_FD", "-1"))
except ValueError:
    SCREEN_FD = -1


def screen(frac, title, label, eta=None):
    if SCREEN_FD < 0:
        return
    clean = lambda s: str(s or "").replace("\t", " ").replace("\n", " ")
    line = "P\t%.4f\t%s\t%s\t%s\n" % (frac, clean(title), clean(label), int(eta) if eta else "")
    try:
        import select
        if select.select([], [SCREEN_FD], [], 0)[1]:      # never block a rip on the screen
            os.write(SCREEN_FD, line.encode("utf-8")[:500])
    except OSError:
        pass


def fmt_eta(sec):
    if sec is None or sec <= 0 or sec > 6 * 3600:
        return ""
    m, s = divmod(int(sec + 0.5), 60)
    return "%d:%02d left" % (m, s)


def render(frac, title, label, eta=None):
    cols, height = size()
    rows = disc_rows()
    lines = disc_lines(frac, rows) if rows else []
    pad = " " * max(0, (cols - rows * 2) // 2)
    pct = "%d%%" % int(frac * 100 + 0.0001)
    status1 = "\033[1m%s\033[0m   %s" % (pct, title)
    status2 = "%s%s" % (label or "", ("   " + fmt_eta(eta)) if eta else "")
    # Save the cursor, re-pin the scrolling log area for the tab's current size (the app
    # resizes it when the panel opens or closes), then draw from the top.
    buf = ["\0337", "\033[%d;%dr" % (rows + TOP + 2, height), "\0338\0337", "\033[1;1H"]
    for l in lines:
        buf.append("\033[2K" + pad + l + "\n")
    for s in (status1, status2):
        visible = len(s.replace("\033[1m", "").replace("\033[0m", ""))
        buf.append("\033[2K" + " " * max(0, (cols - visible) // 2) + s[: cols + 12] + "\n")
    buf.append("\0338")                      # restore cursor (in the scrolling log below)
    sys.stderr.write("".join(buf))
    sys.stderr.flush()


def pin():
    _, lines = size()
    top = disc_rows() + TOP + 2
    sys.stderr.write("\033[2J\033[%d;%dr\033[%d;1H" % (top, lines, top))
    sys.stderr.flush()


def unpin():
    _, lines = size()
    sys.stderr.write("\033[r\033[%d;1H\n" % lines)
    sys.stderr.flush()


def args(argv):
    o = {"done": 0, "total": 1, "title": "", "label": ""}
    i = 0
    while i < len(argv):
        k = argv[i].lstrip("-")
        o[k] = argv[i + 1]
        i += 2
    o["done"], o["total"] = int(o["done"]), max(1, int(o["total"]))
    return o


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "init":
        if tty():
            pin()
            render(0.0, "", "")
        return
    if cmd == "finish":
        if tty():
            unpin()
        return
    o = args(sys.argv[2:])
    if cmd == "draw":
        screen(min(1.0, o["done"] / o["total"]), o["title"], o["label"])
        if tty():
            render(min(1.0, o["done"] / o["total"]), o["title"], o["label"])
        else:
            print("%d%% %s %s" % (100 * o["done"] // o["total"], o["title"], o["label"]), file=sys.stderr)
        return
    if cmd != "pipe":
        print(__doc__, file=sys.stderr)
        sys.exit(2)

    inp, outp = sys.stdin.buffer, sys.stdout.buffer
    got, start, last, last_line, last_screen = 0, time.time(), 0.0, -1, 0.0
    while True:
        chunk = inp.read1(65536) if hasattr(inp, "read1") else inp.read(65536)
        if not chunk:
            break
        outp.write(chunk)
        got += len(chunk)
        now = time.time()
        if now - last >= 0.3:
            last = now
            frac = min(1.0, (o["done"] + got) / o["total"])
            rate = got / max(0.001, now - start)
            eta = (o["total"] - o["done"] - got) / rate if rate > 0 else None
            label = current_file(o["done"] + got) or o["label"]
            if now - last_screen >= 1.0:
                last_screen = now
                screen(frac, o["title"], label, eta)
            if tty():
                render(frac, o["title"], label, eta)
            elif int(frac * 10) != last_line:
                last_line = int(frac * 10)
                print("%d%% %s" % (int(frac * 100), o["label"]), file=sys.stderr)
    outp.flush()
    screen(min(1.0, (o["done"] + got) / o["total"]), o["title"], o["label"])
    if tty():
        render(min(1.0, (o["done"] + got) / o["total"]), o["title"], o["label"])


if __name__ == "__main__":
    try:
        main()
    except BrokenPipeError:
        sys.exit(1)
    except KeyboardInterrupt:
        sys.exit(130)
