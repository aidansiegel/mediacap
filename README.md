Written by Claude Code (Claude Opus 5.5, high effort) for Aidan Siegel.

# mediacap

A home capture station: an old Linux laptop with an optical drive does the reading and
shows the progress on its own screen, and a Mac drives it over the network and keeps the
results. It was built around a white 2007 MacBook, but any Debian machine with
SSH and a CD/DVD drive should do.

The command is `mediacap`. It runs on the Mac.

## What it does

- **Audio CDs** become FLAC files named and tagged from MusicBrainz (exact disc ID first,
  then track lengths), one folder per album, with disc numbers for multi-disc sets.
- **Data CDs and DVDs** become exact `.iso` images. Multi-session discs are read to the end
  of the last session. A disc with unreadable spots gets a second, careful pass that keeps
  every good sector and fills bad ones with zeros, plus a text file naming the files those
  sectors fall in.
- **Batch mode** (`mediacap batch`): put in a disc, it reads it, ejects it, and waits for the
  next. Stopping always ejects. With no folder given, it asks for a batch name and a place,
  on the Mac or on the laptop's own keyboard: local drives, mounted network shares, or file
  servers found with Bonjour on any link (a direct Ethernet cable included). Picking a server
  opens macOS's own connect window.
- **Progress** is a CD drawn in the terminal that fills in like a pie chart, mirrored
  full-screen on the laptop. Audio CDs fill with a blocky version of the album cover (Cover
  Art Archive); data discs are colored by what's on them (photos yellow, video purple,
  music cyan, documents blue, programs green, other grey, red only for unreadable sectors).
- **Movie DVDs** are recognized, given a tidied title, filed under `Movies/<Title>/`, and
  their pie uses the film's poster colors (from Wikipedia). Copy-protected discs are
  detected and skipped. Home-made video DVDs are treated as ordinary data discs.
- **Burning** an `.iso` or a folder (`mediacap burn`), with a read-back check.
- **Direct cable**: if the laptop isn't at its usual address, `mediacap` tries the addresses
  listed in `~/.config/mediacap/alt-hosts` and any link-local neighbor.

## Setup

On the Mac: Homebrew `flac` and `xorriso` (xorriso only for the tests), Python 3, and an SSH
host entry for the laptop. Then:

```bash
./mediacap host mylaptop    # the ssh host name of the laptop
./mediacap setup            # installs the helper and tools on the laptop (asks for sudo there)
./mediacap check
```

`mediacap boot` covers a special case: a laptop booted from a Debian installer stick in
network-console mode, with nothing installed. It builds a small Debian in the laptop's
memory, wires up SSH, and runs setup. `image/` is a work in progress, not yet tested on
hardware: a bootable card with a full-screen menu for using the laptop on its own.

## Use

```bash
./mediacap status                    # what's in the drive
./mediacap rip [FOLDER]              # one disc
./mediacap batch [FOLDER]            # keep going until stopped
./mediacap burn FILE.iso|FOLDER      # write a disc
./mediacap eject
```

## Tests

`test/run-tests.sh` runs the real laptop helper against disc-image files, with real
xorriso burning into them and the Linux-only tools stubbed out.

## Status

A personal project, tested on one 2007 MacBook with an LG GSA-S10N drive. Expect rough edges.

## License

MIT; see LICENSE.
