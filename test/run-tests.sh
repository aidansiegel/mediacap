#!/bin/bash
# Tests `mediacap` + the real mediacap-remote against a fake drive (a disc-image file).
# Real xorriso does the burning (into the file via stdio:), so the burn path is real;
# Linux-only tools (udevadm, cdparanoia, flock, GNU dd flags) are stubbed.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d) || exit 1
trap 'chmod -R u+w "${T:?}"; rm -rf "${T:?}"' EXIT
mkdir -p "$T/stubs" "$T/out"
export T
pass=0; fail=0
ok()  { echo "PASS  $1"; pass=$((pass+1)); }
bad() { echo "FAIL  $1"; fail=$((fail+1)); }

# ---- fake laptop: runs mediacap-remote locally with stubs on PATH
cat > "$T/fake-remote" <<EOF
#!/bin/bash
export PATH="$T/stubs:\$PATH" MEDIACAP_DEV="$T/disc.img" MEDIACAP_XDEV="stdio:$T/disc.img" MEDIACAP_LOCK="$T/mediacap.lock"
exec bash "$ROOT/server/mediacap-remote" "\$@"
EOF
chmod +x "$T/fake-remote"
export MEDIACAP_FAKE_REMOTE="$T/fake-remote" MEDIACAP_NO_LOOKUP=1 MEDIACAP_NO_PROGRESS=1 MEDIACAP_SCREEN=0 MEDIACAP_NO_ART=1   # no network in tests

stub() { printf '#!/bin/bash\n%s\n' "$2" > "$T/stubs/$1"; chmod +x "$T/stubs/$1"; }
stub udevadm  'cat "$T/props" 2>/dev/null'
stub flock    'exit 0'
stub blkid    'cat "$T/label" 2>/dev/null'
stub isosize  'echo $(( $(stat -f %z "${@: -1}") / 2048 ))'
stub blockdev 'stat -f %z "${@: -1}"'
stub eject    'echo ejected'
stub mountpoint 'exit 1'
stub md5sum   'if [ -n "${CORRUPT:-}" ]; then cat >/dev/null; echo "deadbeef  -"; else echo "$(md5 -q)  -"; fi'
# GNU dd flags -> BSD dd
cat > "$T/stubs/dd" <<'DD'
#!/bin/bash
# GNU dd flags -> BSD dd. FAIL_AT=N simulates unreadable sectors from block N on.
a=(); noerr=0; cnt=""
for x in "$@"; do case "$x" in status=*|iflag=*) ;; conv=noerror,sync) noerr=1 ;; count=*) cnt=${x#count=}; a+=("$x") ;; *) a+=("$x") ;; esac; done
if [ -n "${FAIL_AT:-}" ] && [ -n "$cnt" ] && [ "$cnt" -gt "$FAIL_AT" ]; then
  if [ "$noerr" = 1 ]; then
    /bin/dd "${a[@]}" 2>/dev/null | head -c $((FAIL_AT * 2048)); head -c $(( (cnt - FAIL_AT) * 2048 )) /dev/zero
    echo "$FAIL_AT+$((cnt - FAIL_AT)) records in" >&2; exit 0
  fi
  /bin/dd "${a[@]}" 2>/dev/null | head -c $((FAIL_AT * 2048)); echo "$FAIL_AT+0 records in" >&2
  echo "dd: error reading '/dev/sr0': Input/output error" >&2; exit 1
fi
exec /bin/dd "${a[@]}" 2>/dev/null
DD
chmod +x "$T/stubs/dd"
# cdparanoia: 3 tracks; each read is a 1-second WAV
ffmpeg -loglevel error -f lavfi -i sine=frequency=440:duration=1 -ar 44100 -ac 2 "$T/tone.wav"
stub cdparanoia 'if [[ " $* " == *" -Q "* ]]; then printf "  1.      75 [00:01.00]        0 [00:00.00]    no   no  2\n  2.      75 [00:01.00]       75 [00:01.00]    no   no  2\n  3.      75 [00:01.00]      150 [00:02.00]    no   no  2\nTOTAL\n" >&2; else cat "$T/tone.wav"; fi'

props() {  # props TYPE STATE [audio]
  { echo "ID_VENDOR=MATSHITA"; echo "ID_MODEL=DVD-R_UJ-857"
    [ "$1" = none ] && return
    echo "ID_CDROM_MEDIA=1"; echo "ID_CDROM_MEDIA_$1=1"; echo "ID_CDROM_MEDIA_STATE=$2"
    [ -n "${3:-}" ] && echo "ID_CDROM_MEDIA_TRACK_COUNT_AUDIO=$3"
  } > "$T/props"
}

MC="$ROOT/mediacap"

# folder to burn
mkdir -p "$T/src/Sub Folder"
echo "hello disc" > "$T/src/readme.txt"
head -c 3000000 /dev/urandom > "$T/src/Sub Folder/big file.bin"

# 1 no disc
props none x
"$MC" status | grep -q "Disc:  none" && ok "status: no disc" || bad "status: no disc"

# 2 blank DVD+R
props DVD_PLUS_R blank; : > "$T/disc.img"
s=$("$MC" status); echo "$s" | grep -q "DVD+R, blank" && ok "status: blank DVD+R ($s)" || bad "status: blank DVD+R: $s"

# 3 space parse from real xorriso
sp=$("$T/fake-remote" space); [ -n "$sp" ] && [ "$sp" -gt 0 ] && ok "space: $sp blocks" || bad "space parse: '$sp'"

# 4 burn without -y and no tty -> must NOT burn
props DVD_PLUS_R blank; : > "$T/disc.img"
"$MC" burn "$T/src" </dev/null >/dev/null 2>&1 < /dev/null; s=$(stat -f %z "$T/disc.img")
[ "$s" = 0 ] && ok "burn refuses without confirmation" || bad "burn wrote $s bytes without confirmation"

# 5 burn folder, verify
props DVD_PLUS_R blank; : > "$T/disc.img"
if out=$("$MC" burn "$T/src" -y 2>&1) && echo "$out" | grep -q "burned and verified"; then
  ok "burn folder + verify"
  mkdir "$T/x"; xorriso -osirrox on -indev "$T/disc.img" -extract / "$T/x" >/dev/null 2>&1
  diff -r "$T/src" "$T/x" >/dev/null && ok "burned disc contents match folder" || bad "burned contents differ"
  xorriso -indev "$T/disc.img" -pvd_info 2>/dev/null | grep -q "Volume Id *: SRC" && ok "volume label SRC" || bad "volume label"
else bad "burn folder: $out"; fi

# 6 non-blank write-once -> refuse
props DVD_PLUS_R complete
out=$("$MC" burn "$T/src" -y 2>&1) && bad "burned onto finished DVD+R" || { echo "$out" | grep -q "isn't blank" && ok "refuses finished DVD+R"; }

# 7 burn ISO file onto used DVD+RW (blank flag path)
xorriso -as mkisofs -r -J -V ISOFILE -o "$T/test.iso" "$T/src" >/dev/null 2>&1
props DVD_PLUS_RW complete
if out=$("$MC" burn "$T/test.iso" -y 2>&1) && echo "$out" | grep -q "burned and verified"; then
  echo "$out" | grep -q "erased first" && ok "burn ISO onto used DVD+RW (erase noted) + verify" || bad "no erase note: $out"
  cmp -n "$(stat -f %z "$T/test.iso")" "$T/test.iso" "$T/disc.img" && ok "disc bytes == ISO" || bad "disc bytes differ"
else bad "burn ISO to RW: $out"; fi

# 8 verify failure is caught
props DVD_PLUS_R blank; : > "$T/disc.img"
out=$(CORRUPT=1 "$MC" burn "$T/test.iso" -y 2>&1) && bad "corrupt verify passed" \
  || { echo "$out" | grep -q "VERIFY FAILED" && ok "verify mismatch reported" || bad "verify: $out"; }

# 9 not an image
head -c 1000 /dev/urandom > "$T/junk.bin"
out=$("$MC" burn "$T/junk.bin" -y 2>&1) && bad "burned junk" || { echo "$out" | grep -q "isn't a disc image" && ok "rejects non-image file"; }

# 10 rip data disc to ISO
cp "$T/test.iso" "$T/disc.img"; echo ISOFILE > "$T/label"; props DVD_ROM complete
if "$MC" rip "$T/out" >/dev/null 2>&1 && cmp -s "$T/out/ISOFILE.iso" "$T/test.iso"; then ok "rip DVD to ISOFILE.iso (byte-identical)"; else bad "rip image"; fi
out=$("$MC" rip "$T/out" 2>&1); echo "$out" | grep -q "already have this exact disc" && [ ! -e "$T/out/ISOFILE (2).iso" ] && ok "same disc again: kept one copy" || bad "dup: $out"
# different disc, same label -> numbered
head -c 2048 /dev/urandom >> "$T/disc.img"
out=$("$MC" rip "$T/out" 2>&1); [ -f "$T/out/ISOFILE (2).iso" ] && ok "same name, different disc -> ISOFILE (2).iso" || bad "clash: $out"
# bad sectors -> rescue copy marked damaged, with the files they hit listed beside it
nb=$(( $(stat -f %z "$T/disc.img") / 2048 ))
big=$("$T/fake-remote" filemap | awk -F, '/big file.bin/ {gsub(/ /,"",$2); print $2}')
out=$(FAIL_AT=100 MEDIACAP_TEST_BAD="$((big + 5))-$((big + 7))" "$MC" rip "$T/out" 2>&1)
rep="$T/out/ISOFILE (3) (damaged) - damaged files.txt"
if [ -f "$T/out/ISOFILE (3) (damaged).iso" ] && echo "$out" | grep -q "3 unreadable sectors" \
   && grep -q "Sub Folder/big file.bin" "$rep" && ! grep -q "readme.txt" "$rep"; then ok "bad sectors -> rescue copy '(damaged)' + list of hit files"
else bad "rescue: $out $(cat "$rep" 2>/dev/null)"; fi
cmp -s <(head -c $(( (big + 5) * 2048 )) "$T/out/ISOFILE (3) (damaged).iso") <(head -c $(( (big + 5) * 2048 )) "$T/disc.img") \
  && [ "$(dd if="$T/out/ISOFILE (3) (damaged).iso" bs=2048 skip=$((big + 5)) count=3 2>/dev/null | tr -d '\0' | wc -c | tr -d ' ')" = 0 ] \
  && ok "rescue copy: good sectors intact, bad ones zeroed" || bad "rescue copy contents"
# the file map: types and summary from the real ISO's directory
"$T/fake-remote" filemap | python3 -I "$ROOT/discmap.py" build "$nb" > "$T/disc.map"
grep -q "doc	readme.txt" "$T/disc.map" && grep -q "program	Sub Folder/big file.bin" "$T/disc.map" && [ "$(python3 -I "$ROOT/discmap.py" summary "$T/disc.map")" = "programs/archives 100%" ] \
  && ok "file map: $(python3 -I "$ROOT/discmap.py" summary "$T/disc.map")" || bad "file map: $(cat "$T/disc.map")"
# a short run-out at the end is fine
n=$(( $(stat -f %z "$T/disc.img") / 2048 ))
out=$(FAIL_AT=$((n - 2)) "$MC" rip "$T/out" 2>&1); echo "$out" | grep -q "normal run-out" && ok "2-sector run-out padded, not damaged" || bad "runout: $out"

# 11 rip audio CD to FLAC
: > "$T/label"; props CD complete 3
if "$MC" rip "$T/out" >/dev/null 2>&1; then
  n=$(ls "$T"/out/disc-*/*.flac 2>/dev/null | wc -l | tr -d ' ')
  f=$(ls "$T"/out/disc-*/"Track 02.flac" 2>/dev/null)
  [ "$n" = 3 ] && flac -t -s "$f" 2>/dev/null && ok "rip audio CD: 3 valid FLAC tracks" || bad "audio: $n tracks"
else bad "rip audio"; fi

# 12 blank, eject, status types
props CD_RW complete; out=$("$MC" blank -y 2>&1); echo "$out" | grep -q erased && ok "blank CD-RW" || bad "blank: $out"
props DVD_PLUS_R complete; out=$("$MC" blank -y 2>&1) && bad "blanked DVD+R" || ok "won't blank DVD+R"
"$MC" eject | grep -q ejected && ok "eject" || bad "eject"
props DVD_PLUS_R_DL blank; "$MC" status | grep -q "DVD+R-DL" && ok "type name DVD+R-DL" || bad "type DL"

# 13 the laptop's own screen: mediacap streams the log and the pie; mediacap-screen draws them
: > "$T/label"; props CD complete 3; mkdir -p "$T/out3"
if MEDIACAP_SCREEN=1 MEDIACAP_NO_PROGRESS=0 MEDIACAP_SCREEN_CMD="cat > '$T/screen.log'" "$MC" rip "$T/out3" >/dev/null 2>&1; then
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ "$(tail -n1 "$T/screen.log" 2>/dev/null)" = Q ] && break; sleep 0.3; done
  if grep -q "^L.saved 3 tracks" "$T/screen.log" && grep -q "^P.1.0000" "$T/screen.log" && [ "$(head -n1 "$T/screen.log")" = C ] \
     && [ "$(tail -n1 "$T/screen.log")" = Q ]; then ok "screen stream: clear, log, pie to 100%, quit"
  else bad "screen stream: $(tr '\t' '|' < "$T/screen.log" | head -c 600)"; fi
  python3 -I "$ROOT/server/mediacap-screen" --tty "$T/tty.out" --size 25x80 --no-switch < "$T/screen.log"
  if grep -q "100%" "$T/tty.out" && grep -q "saved 3 tracks" "$T/tty.out" && grep -q "██" "$T/tty.out"; then ok "mediacap-screen draws the pie and log"
  else bad "mediacap-screen output"; fi
else bad "rip with screen on"; fi
# a stream that dies mid-rip must not stop the rip
: > "$T/label"; props CD complete 3; mkdir -p "$T/out4"
MEDIACAP_SCREEN=1 MEDIACAP_NO_PROGRESS=0 MEDIACAP_SCREEN_CMD="head -n 1 >/dev/null" "$MC" rip "$T/out4" >/dev/null 2>&1 \
  && [ "$(ls "$T"/out4/disc-*/*.flac 2>/dev/null | wc -l | tr -d ' ')" = 3 ] && ok "screen stream dying doesn't stop a rip" || bad "rip after screen died"

# 14 album-cover picture: true color on the Mac, console color slots on the laptop's screen
printf 'ART2\nff0000,0000ff\n4\n0011001100110011\n' > "$T/cover.art"
out=$(MEDIACAP_ART="$T/cover.art" python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import cdprogress as c; print("\n".join(c.disc_lines(1.0, 10)))' "$ROOT")
echo "$out" | grep -q "38;2;255;0;0" && echo "$out" | grep -q "38;2;0;0;255" && ok "pie fills with the cover's colors (true color)" || bad "cover colors on the Mac"
{ printf 'C\n'; printf 'A\t%s\n' "$(paste -s -d '\t' - < "$T/cover.art")"; printf 'P\t1.0\tT\tL\t\n'; } \
  | python3 -I "$ROOT/server/mediacap-screen" --tty "$T/tty2.out" --size 50x160 --no-switch
python3 - "$T/tty2.out" <<'CHK' && ok "laptop screen loads the cover colors into console slots" || bad "cover colors on the laptop"
import sys; d = open(sys.argv[1], encoding="utf-8", errors="replace").read()
assert "\x1b]P1ff0000" in d and "\x1b]P20000ff" in d and "\x1b]R" in d
assert "\x1b[0;31m\u2588\u2588" in d and "\x1b[0;32m\u2588\u2588" in d
CHK

# 15 mediacap batch with no folder: the batch is named and placed from the laptop's keyboard
cat > "$T/fake-laptop-keys" <<'KEYS'
#!/bin/bash
# Pretend someone at the laptop answers each question: name, then "Another folder", then a path.
while IFS=$'\t' read -r kind id what prompt default rest; do
  [ "$kind" = F ] || continue
  case "$id" in
    name) printf 'R\tname\tKeyboard batch\n' ;;
    dest) n=$(printf '%s' "$rest" | awk -F'\t' '{print NF - 1}'); printf 'R\tdest\t%d\n' "$n" ;;   # last option
    path) printf 'R\tpath\t%s\n' "$T/places" ;;
  esac
done
KEYS
chmod +x "$T/fake-laptop-keys"; mkdir -p "$T/places" "$T/home"; props none x
( HOME="$T/home" MEDIACAP_SCREEN=1 MEDIACAP_SCREEN_CMD="'$T/fake-laptop-keys'" "$MC" batch < /dev/null > "$T/batch.log" 2>&1 & echo $! > "$T/batch.pid"; wait ) &
for _ in $(seq 1 40); do grep -q "Batch mode" "$T/batch.log" 2>/dev/null && break; sleep 0.25; done
kill -INT "$(cat "$T/batch.pid")" 2>/dev/null; sleep 1
grep -q "rips go to $T/places/Keyboard batch" "$T/batch.log" && [ -d "$T/places/Keyboard batch" ] \
  && grep -q "base=$T/places" "$T/home/.config/mediacap/batch" && ok "batch named and placed from the laptop's keyboard" || bad "batch form: $(cat "$T/batch.log")"

# 16 data disc name: typed on the laptop (typing stops the 1 s countdown), or the label after it
cat > "$T/fake-namer" <<'KEYS'
#!/bin/bash
while IFS=$'\t' read -r kind id rest; do
  [ "$kind" = F ] && [ "$id" = disc ] || continue
  printf 'K\tdisc\n'; sleep 2; printf 'R\tdisc\tTyped Name\n'
done
KEYS
chmod +x "$T/fake-namer"; mkdir -p "$T/named"
cp "$T/test.iso" "$T/disc.img"; echo ISOFILE > "$T/label"; props CD_R complete
MEDIACAP_SCREEN=1 MEDIACAP_NAME_WAIT=1 MEDIACAP_SCREEN_CMD="'$T/fake-namer'" "$MC" rip "$T/named" < /dev/null > "$T/named.log" 2>&1
cmp -s "$T/named/Typed Name.iso" "$T/test.iso" && ok "data disc named on the laptop's keyboard (typing held the countdown)" || bad "disc name: $(ls "$T/named") $(cat "$T/named.log")"
MEDIACAP_SCREEN=1 MEDIACAP_NAME_WAIT=1 MEDIACAP_SCREEN_CMD="cat > /dev/null" "$MC" rip "$T/named" < /dev/null > "$T/named2.log" 2>&1
[ -f "$T/named/ISOFILE.iso" ] && ok "no answer: goes ahead with the disc's label" || bad "disc name timeout: $(ls "$T/named") $(cat "$T/named2.log")"

# 17 DVD-Video: home-burned stays put; pressed or copy-protected is a movie in Movies/<Name>/
mkdir -p "$T/dvdsrc/VIDEO_TS"; head -c 40000 /dev/urandom > "$T/dvdsrc/VIDEO_TS/VIDEO_TS.IFO"
head -c 900000 /dev/urandom > "$T/dvdsrc/VIDEO_TS/VTS_01_1.VOB"
xorriso -as mkisofs -quiet -V THE_MATRIX_WS -o "$T/dvd.iso" "$T/dvdsrc" 2>/dev/null; cp "$T/dvd.iso" "$T/disc.img"
mkdir -p "$T/mov"; echo THE_MATRIX_WS > "$T/label"
props DVD_PLUS_R complete; "$MC" rip "$T/mov" >/dev/null 2>&1
[ -f "$T/mov/THE_MATRIX_WS.iso" ] && [ ! -d "$T/mov/Movies" ] && ok "home-burned DVD-Video: not filed as a movie" || bad "home dvd: $(find "$T/mov")"
props DVD_ROM complete; out=$("$MC" rip "$T/mov" 2>&1)
cmp -s "$T/mov/Movies/The Matrix/The Matrix.iso" "$T/dvd.iso" && ok "pressed DVD-Video -> Movies/The Matrix/The Matrix.iso" || bad "movie: $out $(find "$T/mov")"
out=$(MEDIACAP_TEST_PROTECTION='MEDIACAP_PROTECTED=1\nMEDIACAP_EXTERNAL=0' "$MC" rip "$T/mov" 2>&1); rc=$?
[ "$rc" != 0 ] && echo "$out" | grep -q "copy-protected; skipping" && [ ! -e "$T/mov/Movies/The Matrix/The Matrix (2).iso" ] \
  && ok "copy-protected DVD, no external reader: skipped with a message" || bad "protected, no reader: $out"
rm -rf "${T:?}/mov/Movies"
out=$(MEDIACAP_TEST_PROTECTION='MEDIACAP_PROTECTED=1\nMEDIACAP_EXTERNAL=1' MEDIACAP_TEST_EXTERNAL=1 "$MC" rip "$T/mov" 2>&1)
echo "$out" | grep -q "external reader" && cmp -s "$T/mov/Movies/The Matrix/The Matrix.iso" "$T/dvd.iso" \
  && ok "copy-protected DVD with an external reader: used, filed as a movie" || bad "protected, external reader: $out"

# 18 movie poster choice from a (canned) Wikipedia search: the film, not its director
cat > "$T/wp.json" <<'JSON'
{"query":{"pages":{
 "1":{"index":1,"title":"Lana Wachowski","thumbnail":{"source":"https://x/director.jpg"},"pageprops":{"wikibase-shortdesc":"American film director (born 1965)"}},
 "2":{"index":2,"title":"The Matrix Reloaded","thumbnail":{"source":"https://x/reloaded.jpg"},"pageprops":{"wikibase-shortdesc":"2003 film by the Wachowskis"}},
 "3":{"index":3,"title":"The Matrix","thumbnail":{"source":"https://x/matrix.png"},"pageprops":{"wikibase-shortdesc":"1999 film by the Wachowskis"}},
 "4":{"index":4,"title":"The Matrix (franchise)","thumbnail":{"source":"https://x/franchise.jpg"},"pageprops":{"wikibase-shortdesc":"American media franchise"}}}}}
JSON
got=$(python3 -I -c 'import json,sys; sys.path.insert(0,sys.argv[1]); import coverart as c; d=json.load(open(sys.argv[2])); print(c.pick_poster(d,"The Matrix"), c.pick_poster(d,"The Matrix","2003"))' "$ROOT" "$T/wp.json")
[ "$got" = "https://x/matrix.png https://x/reloaded.jpg" ] && ok "movie poster: picks the film (title, then year), never the director" || bad "poster pick: $got"

echo; echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
