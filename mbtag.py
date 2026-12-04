#!/usr/bin/env python3
"""Look up an audio CD on MusicBrainz from its table of contents.

stdin: one line per audio track, "NUMBER START_SECTOR LENGTH_SECTORS" (cdparanoia -Q numbers,
which start at 0 for the first track's audio). If the first line is JSON {"id", "toc"} from
libdiscid (mediacap-remote discid), that exact disc id and TOC are used instead of computing them. Prints JSON: artist, album, date, tracks,
discid, release_id; or {"discid": ..., "found": false} when nothing matches.

MusicBrainz asks clients to send a User-Agent with contact info; this uses
noreply@example.com (Dec 3, 2026). One request per disc, well inside their 1/s limit.
"""
import base64, hashlib, json, os, sys, time, urllib.error, urllib.parse, urllib.request

UA = "mediacap/1.0 ( noreply@example.com )"


def disc_id(first, last, leadout, offsets):
    s = "%02X%02X%08X" % (first, last, leadout)
    padded = offsets + [0] * (99 - len(offsets))
    s += "".join("%08X" % o for o in padded)
    b = base64.b64encode(hashlib.sha1(s.encode("ascii")).digest()).decode("ascii")
    return b.replace("+", ".").replace("/", "_").replace("=", "-")


def main():
    lines = [l for l in sys.stdin.read().splitlines() if l.strip()]
    given = None
    if lines and lines[0].lstrip().startswith("{"):
        try:
            given = json.loads(lines.pop(0))
        except ValueError:
            given = None
    rows = [l.split() for l in lines]
    tracks = [(int(n), int(b), int(ln)) for n, b, ln in rows]
    if given and given.get("id") and given.get("toc"):
        did, toc = given["id"], given["toc"]
        f, l = (int(x) for x in toc.split()[:2])
        ntracks = l - f + 1
    else:
        if not tracks:
            print(json.dumps({"found": False, "error": "no tracks"}))
            return
        # MusicBrainz offsets include the 2-second (150-sector) pregap. For an enhanced CD
        # the first session's lead-out is the end of the last audio track.
        offsets = [b + 150 for _, b, _ in tracks]
        leadout = tracks[-1][1] + tracks[-1][2] + 150
        first, last = tracks[0][0], tracks[-1][0]
        did = disc_id(first, last, leadout, offsets)
        toc = " ".join(str(x) for x in [first, last, leadout] + offsets)
        ntracks = len(tracks)
    url = "https://musicbrainz.org/ws/2/discid/%s?%s" % (
        did, urllib.parse.urlencode({"toc": toc, "inc": "artist-credits recordings", "fmt": "json"}))
    # MusicBrainz answers 503 when it's busy or we're over its 1-per-second limit: wait and
    # try again (3 tries, 2 then 5 seconds apart) rather than give up on the names.
    data = None
    for wait in (2, 5, None):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA, "Accept": "application/json"})
            with urllib.request.urlopen(req, timeout=20) as r:
                data = json.load(r)
            break
        except urllib.error.HTTPError as e:
            if e.code in (502, 503, 504) and wait:
                time.sleep(wait); continue
            print(json.dumps({"discid": did, "found": False, "error": "HTTP %d" % e.code}))
            return
        except Exception as e:  # offline, DNS, timeout
            if wait:
                time.sleep(wait); continue
            print(json.dumps({"discid": did, "found": False, "error": str(e)}))
            return

    releases = data.get("releases") or []
    best = None
    # MEDIACAP_DATA_TRACKS > 0 means the disc has a data session (an "Enhanced CD"). Some old
    # pressings share a disc id with the remaster (the 2009 Rubber Soul matches the 1987 CD),
    # so prefer media whose format agrees with what's actually in the drive.
    try:
        enhanced = int(os.environ.get("MEDIACAP_DATA_TRACKS") or 0) > 0
    except ValueError:
        enhanced = False
    fmt_off = lambda m: (m.get("format") == "Enhanced CD") != enhanced
    # Releases whose medium carries this exact disc id. One pressing often belongs to
    # several releases (the album and a box set): prefer the one with the fewest discs,
    # then an official status, then the right format (above), then the earliest date.
    cands = []
    for rel in releases:
        for m in rel.get("media", []):
            ids = [d.get("id") for d in m.get("discs", [])]
            if did in ids and len(m.get("tracks", [])) == ntracks:
                cands.append((len(rel.get("media", [])), rel.get("status") != "Official", fmt_off(m),
                              rel.get("date") or "9999", rel, m))
    if cands:
        cands.sort(key=lambda c: c[:4])
        best = (cands[0][4], cands[0][5])
    exact = bool(best)
    if not best:  # fuzzy TOC match: same track count, same preference order
        fz = [(len(rel.get("media", [])), rel.get("status") != "Official", fmt_off(m), rel.get("date") or "9999", rel, m)
              for rel in releases for m in rel.get("media", []) if len(m.get("tracks", [])) == ntracks]
        if fz:
            fz.sort(key=lambda c: c[:4])
            best = (fz[0][4], fz[0][5])
    if not best:
        print(json.dumps({"discid": did, "found": False, "error": "no matching release"}))
        return

    rel, m = best
    credit = lambda ac: "".join(a.get("name", "") + a.get("joinphrase", "") for a in ac or [])
    artist = credit(rel.get("artist-credit")) or "Unknown Artist"
    out = {
        "found": True,
        "exact": exact,
        "discid": did,
        "release_id": rel.get("id"),
        "artist": artist,
        "album": rel.get("title") or "Unknown Album",
        "date": (rel.get("date") or "")[:4],
        "disc": m.get("position"),
        "discs": len(rel.get("media", [])),
        "tracks": [{"title": t.get("title") or "Track %d" % (i + 1),
                    "artist": credit(t.get("artist-credit")) or artist}
                   for i, t in enumerate(m.get("tracks", []))],
    }
    print(json.dumps(out))


if __name__ == "__main__":
    main()
