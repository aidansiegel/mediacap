#!/bin/bash
# setup.sh: run as root on the Debian laptop (the Mac's `mediacap setup` does this).
# Safe to run again; on a live stick without persistence, run it after each boot.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo" >&2; exit 1; }
here=$(cd "$(dirname "$0")" && pwd)
user=${SUDO_USER:-$(logname 2>/dev/null || echo root)}
samba=0; [ "${1:-}" = --samba ] && samba=1

pkgs=(xorriso cdparanoia eject util-linux util-linux-extra udev coreutils python3 python3-libdiscid)
# Services only where systemd runs (not in the laptop's in-memory chroot).
has_systemd=0; [ -d /run/systemd/system ] && has_systemd=1
[ "$has_systemd" = 1 ] && pkgs+=(avahi-daemon)
[ "$samba" = 1 ] && pkgs+=(samba)

missing=()
for p in "${pkgs[@]}"; do dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p"); done
if [ "${#missing[@]}" -gt 0 ]; then
  echo "installing: ${missing[*]}"
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}"
fi

install -m 0755 "$here/mediacap-remote" /usr/local/bin/mediacap-remote
install -m 0755 "$here/mediacap-mount"  /usr/local/sbin/mediacap-mount
install -m 0755 "$here/mediacap-screen" /usr/local/sbin/mediacap-screen
install -m 0644 "$here/cdprogress.py" /usr/local/bin/cdprogress.py

# Local extras `mediacap setup` may bring along (not part of this repo): .deb libraries are
# unpacked rather than installed (so a package's build-time dependencies can't upset later
# apt-get runs), and an external reader (mediacap-reader) is installed if present.
for deb in "$here"/*.deb; do
  [ -f "$deb" ] || continue
  dpkg-deb -x "$deb" / && echo "unpacked $(basename "$deb")"
done
ldconfig 2>/dev/null || true
[ -f "$here/mediacap-reader" ] && install -m 0755 "$here/mediacap-reader" /usr/local/bin/mediacap-reader

# Let the cdrom group mount/unmount the disc and draw on the console (only through these).
echo '%cdrom ALL=(root) NOPASSWD: /usr/local/sbin/mediacap-mount, /usr/local/sbin/mediacap-screen' > /etc/sudoers.d/mediacap
chmod 0440 /etc/sudoers.d/mediacap
visudo -cf /etc/sudoers.d/mediacap >/dev/null

if [ "$user" != root ] && [[ " $(id -nG "$user") " != *" cdrom "* ]]; then
  usermod -aG cdrom "$user"
  echo "added $user to the cdrom group (takes effect on the next login)"
fi

# The laptop's installer kernel has no screen driver bound (its console is a "dummy device"), so
# the display stays frozen on the boot loader's text. Load the graphics driver from the
# kernel package of the exact running version, so mediacap-screen has a screen to draw on.
# Only when no framebuffer exists; never fatal.
if [ ! -s /proc/fb ] && [ ! -d "/lib/modules/$(uname -r)" ]; then
  kv=$(uname -r); km=/var/cache/mediacap-kmod
  if [ ! -d "$km/usr/lib/modules/$kv" ]; then
    echo "fetching graphics drivers for kernel $kv (about 100 MB, so the laptop's screen works)..."
    dpkg -s kmod >/dev/null 2>&1 || DEBIAN_FRONTEND=noninteractive apt-get install -y -qq kmod >/dev/null 2>&1 || true
    mkdir -p "$km" && ( cd "$km" && apt-get download -qq "linux-image-$kv" >/dev/null 2>&1 \
      && dpkg-deb --fsys-tarfile linux-image-*.deb | tar -x -C "$km" ./usr/lib/modules; rm -f "$km"/linux-image-*.deb ) || true
    [ -d "$km/usr/lib/modules/$kv" ] && { mkdir -p "$km/lib"; ln -sfn ../usr/lib/modules "$km/lib/modules"; depmod -b "$km" "$kv"; }
  fi
  if [ -d "$km/usr/lib/modules/$kv" ]; then
    for dev in /sys/bus/pci/devices/*; do         # every display controller (PCI class 03)
      case "$(cat "$dev/class")" in 0x03*) modprobe -d "$km" -S "$kv" "$(cat "$dev/modalias")" 2>/dev/null || true ;; esac
    done
    sleep 2
  fi
  [ -s /proc/fb ] && echo "screen: $(cut -d' ' -f2 /proc/fb | head -n1)" || echo "screen: no driver found (mediacap-screen will have nothing to show)"
fi

[ "$has_systemd" = 1 ] && { systemctl enable --now avahi-daemon >/dev/null 2>&1 || true; }

if [ "$samba" = 1 ]; then
  mkdir -p /srv/disc
  if ! grep -q '^\[disc\]' /etc/samba/smb.conf; then
    cat >> /etc/samba/smb.conf <<'EOF'

[disc]
   comment = Optical drive (read-only, mounted by mediacap)
   path = /srv/disc
   read only = yes
   guest ok = yes
   browseable = yes
EOF
  fi
  if [ "$has_systemd" = 1 ]; then systemctl restart smbd >/dev/null 2>&1 || true; else pkill -x smbd; smbd -D; fi
  echo "samba share: smb://$(hostname).local/disc"
fi

echo "mediacap-remote installed for $user on $(hostname)"
