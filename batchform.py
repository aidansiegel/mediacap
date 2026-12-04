#!/usr/bin/env python3
"""Ask where a batch goes: a name, then a place. Answer on this Mac's terminal or on
the laptop's own keyboard, whichever comes first. Prints the folder to use (created) on stdout.

The places offered: drives mounted on this Mac, network shares already mounted, and file
servers Bonjour finds on any network link (the home network or a direct Ethernet cable).
Picking a server that isn't mounted opens macOS's own connect window (share + password,
remembered by the Keychain); this script never sees a password.

  batchform.py          (mediacap batch runs it; MEDIACAP_SCREEN_FD / MEDIACAP_BACK_FD are the laptop's screen)

Remembers the last place and name in ~/.config/mediacap/batch.
"""
import os, re, select, shutil, socket, subprocess, sys, time, urllib.parse

CONF = os.path.expanduser("~/.config/mediacap/batch")
SCREEN = int(os.environ.get("MEDIACAP_SCREEN_FD", "-1") or -1)
BACK = int(os.environ.get("MEDIACAP_BACK_FD", "-1") or -1)
TTY = sys.stdin.isatty()
SKIP = {"Macintosh HD", "Recovery", "Preboot", "VM", "Update"}


def say(msg):
    print(msg, file=sys.stderr)
    screen("L\t" + msg)


def screen(line):
    if SCREEN >= 0:
        try:
            os.write(SCREEN, (line.replace("\n", " ") + "\n").encode("utf-8"))
        except OSError:
            pass


def gb(path):
    try:
        return "%.1f GB free" % (shutil.disk_usage(path).free / 1e9)
    except OSError:
        return "?"


def mounts():
    """(mount point, server or None) for writable volumes worth offering."""
    out = []
    for line in subprocess.run(["mount"], capture_output=True, text=True).stdout.splitlines():
        m = re.match(r"^(.*?) on (/Volumes/.*?) \((.*)\)$", line)
        if not m:
            continue
        src, point, flags = m.groups()
        flags = [f.strip() for f in flags.split(",")]
        if "read-only" in flags or "nobrowse" in flags or os.path.basename(point) in SKIP:
            continue
        if not os.access(point, os.W_OK):
            continue
        server = None
        if flags[0] in ("smbfs", "afpfs", "nfs", "webdav"):
            server = re.sub(r"^//([^@]*@)?", "", src).split("/")[0]
        out.append((point, server))
    return out


def bonjour(seconds=2.5):
    """SMB servers on any link: [(name, interface)]."""
    try:
        p = subprocess.Popen(["dns-sd", "-B", "_smb._tcp", "local."], stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, text=True)
    except OSError:
        return []
    time.sleep(seconds)
    p.terminate()
    me = subprocess.run(["scutil", "--get", "LocalHostName"], capture_output=True, text=True).stdout.strip()
    found = {}
    for line in p.stdout.read().splitlines():
        m = re.match(r"^\s*\S+\s+Add\s+\d+\s+(\d+)\s+local\.\s+_smb\._tcp\.\s+(.+)$", line)
        if not m or m.group(2).strip().lower() == me.lower():
            continue
        try:
            ifname = socket.if_indextoname(int(m.group(1)))
        except OSError:
            ifname = "?"
        found.setdefault(m.group(2).strip(), ifname)
    return sorted(found.items())


def wifi_ifaces():
    out = subprocess.run(["networksetup", "-listallhardwareports"], capture_output=True, text=True).stdout
    return set(re.findall(r"Hardware Port: Wi-Fi\nDevice: (\S+)", out))


def ask_text(fid, prompt, default, timeout=None):
    screen("F\t%s\ttext\t%s\t%s" % (fid, prompt, default))
    return wait(fid, "%s [%s]: " % (prompt, default), lambda s: s or default, timeout=timeout)


def ask_choice(fid, prompt, opts, default=0):
    screen("F\t%s\tchoice\t%s\t%d\t%s" % (fid, prompt, default, "\t".join(opts)))
    if TTY:
        print(prompt + ":", file=sys.stderr)
        for i, o in enumerate(opts):
            print("  %d) %s" % (i + 1, o), file=sys.stderr)
    def pick(s):
        if not s:
            return default
        if s.isdigit() and 1 <= int(s) <= len(opts):
            return int(s) - 1
        return None
    return wait(fid, "Choose [%d]: " % (default + 1), pick, back_is_index=True)


def wait(fid, mac_prompt, convert, back_is_index=False, timeout=None):
    """First answer from the Mac's terminal or the laptop's keyboard. With a timeout, no answer
    means the default; someone starting to type on the laptop ("K") cancels the timeout."""
    if TTY:
        sys.stderr.write(mac_prompt); sys.stderr.flush()
    watch = ([0] if TTY else []) + ([BACK] if BACK >= 0 else [])
    if not watch:
        return convert("")
    deadline = time.time() + timeout if timeout else None
    while True:
        left = None if deadline is None else deadline - time.time()
        if left is not None and left <= 0:
            screen("X")
            if TTY:
                sys.stderr.write("\n")
            return convert("")
        ready = select.select(watch, [], [], left)[0]
        if BACK in ready:
            line = b""
            while not line.endswith(b"\n"):
                c = os.read(BACK, 1)
                if not c:
                    watch.remove(BACK); break
                line += c
            parts = line.decode("utf-8", "replace").rstrip("\n").split("\t")
            if len(parts) >= 2 and parts[0] == "K" and parts[1] == fid:
                deadline = None                     # they're typing on the laptop: wait for them
                continue
            if len(parts) >= 3 and parts[0] == "R" and parts[1] == fid:
                if back_is_index:
                    v = convert(str(int(parts[2]) + 1)) if parts[2].isdigit() else None
                    if v is None:
                        continue                    # not a valid choice: keep waiting
                else:
                    v = convert(parts[2])
                if TTY:
                    sys.stderr.write("(answered on the laptop)\n")
                return v
            if not watch:
                return convert("")
        if 0 in ready:
            s = sys.stdin.readline()
            if not s:
                watch.remove(0)
                if not watch:
                    return convert("")
                continue
            v = convert(s.strip())
            if v is None:
                sys.stderr.write(mac_prompt); sys.stderr.flush()
                continue
            screen("X")
            return v


def connect(server):
    """Mount an SMB server through macOS's own window; returns the new mount point."""
    before = {p for p, _ in mounts()}
    say("Connecting to %s: finish in the window on the Mac (pick the share, sign in once)." % server)
    host = server if "." in server else server + ".local"
    subprocess.run(["osascript", "-e", 'mount volume "smb://%s"' % urllib.parse.quote(host)],
                   capture_output=True, text=True, timeout=300)
    for _ in range(20):
        new = [p for p, _ in mounts() if p not in before]
        if new:
            return new[0]
        time.sleep(0.5)
    return None


def load():
    d = {}
    try:
        for line in open(CONF):
            k, _, v = line.rstrip("\n").partition("=")
            d[k] = v
    except OSError:
        pass
    return d


def disc_name(default, seconds, prompt="Name this disc"):
    """Name for a data disc: the burned label suggested, Enter keeps it, and after a few
    untouched seconds it goes ahead with the suggestion."""
    name = ask_text("disc", "%s (goes ahead in %d s)" % (prompt, seconds), default, timeout=seconds)
    print(re.sub(r"[/:]", "-", name).strip(" .") or default)


def main():
    if len(sys.argv) > 2 and sys.argv[1] == "disc-name":
        disc_name(sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 10,
                  sys.argv[4] if len(sys.argv) > 4 else "Name this disc")
        return
    last = load()
    name = ask_text("name", "Name this batch", last.get("name") or time.strftime("Batch %Y-%m-%d"))
    name = re.sub(r"[/:]", "-", name).strip(" .") or time.strftime("Batch %Y-%m-%d")

    places = []                                   # (label, path or None, server to connect)
    wifi = wifi_ifaces()
    mounted = mounts()
    for point, server in mounted:
        what = "network share on %s" % server if server else "drive"
        places.append(("%s  (%s, %s)" % (os.path.basename(point), what, gb(point)), point, None))
    mounted_servers = {s.split(".")[0].lower() for _, s in mounted if s}
    for srv, ifname in bonjour():
        if srv.split(".")[0].lower() in mounted_servers:
            continue
        via = "direct cable" if ifname not in wifi and ifname.startswith("en") else "network"
        places.append(("%s  (file server on the %s: connect...)" % (srv, via), None, srv))
    home = os.path.expanduser("~")
    places.append(("This Mac's home folder  (%s)" % gb(home), home, None))
    places.append(("Another folder (type its path)...", None, ""))

    default = 0
    for i, (_, path, _) in enumerate(places):
        if path and path == last.get("base"):
            default = i
    i = ask_choice("dest", "Save \"%s\" in" % name, [p[0] for p in places], default)
    label, base, server = places[i]
    if base is None and server:
        base = connect(server)
        if not base:
            say("Couldn't connect to %s." % server)
            sys.exit(1)
    elif base is None:
        base = os.path.expanduser(ask_text("path", "Folder path", last.get("base") or home))
    folder = os.path.join(base, name)
    try:
        os.makedirs(folder, exist_ok=True)
    except OSError as e:
        say("Can't make %s: %s" % (folder, e.strerror))
        sys.exit(1)
    os.makedirs(os.path.dirname(CONF), exist_ok=True)
    with open(CONF, "w") as f:
        f.write("name=%s\nbase=%s\n" % (name, base))
    say("Saving to %s (%s)" % (folder, gb(folder)))
    print(folder)


if __name__ == "__main__":
    main()
