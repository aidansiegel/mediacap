#!/bin/bash
# build-rootfs.sh: runs as root on a Debian machine (the laptop's in-memory /mediacap system).
# Builds the mediacap live system into $RFS, ready to be squashed. The Mac side
# (image/make-image.sh) sends this script plus the files in $STAGE first.
#   STAGE/usr-local-bin/*      -> /usr/local/bin (menu, rip engine, mediacap-remote, mbtag.py)
#   STAGE/authorized_keys      -> rip's SSH key(s)
#   STAGE/ssh_host_ed25519_key(.pub) -> fixed host key, so the Mac keeps trusting the laptop
set -euo pipefail
RFS=${RFS:-/srv/rfs}
STAGE=${STAGE:-/srv/stage}
MIRROR=http://deb.debian.org/debian
export DEBIAN_FRONTEND=noninteractive

PKGS=(
  linux-image-amd64 live-boot systemd-sysv udev kmod
  network-manager wpasupplicant iproute2 iputils-ping openssh-server avahi-daemon libnss-mdns
  samba xorriso cdparanoia flac eject util-linux util-linux-extra exfatprogs dosfstools
  rsync dialog python3 python3-libdiscid ca-certificates sudo kbd console-setup procps less nano pciutils usbutils
)

if [ ! -x "$RFS/bin/bash" ]; then
  command -v debootstrap >/dev/null || apt-get install -y -qq debootstrap
  mkdir -p "$RFS"
  echo "== debootstrap"
  debootstrap --variant=minbase --include="$(IFS=,; echo "${PKGS[*]}")" trixie "$RFS" "$MIRROR"
fi

mounted() { grep -q " $1 " /proc/mounts; }
for d in proc sys dev dev/pts; do mkdir -p "$RFS/$d"; done
mounted "$RFS/proc"    || mount -t proc proc "$RFS/proc"
mounted "$RFS/sys"     || mount -t sysfs sysfs "$RFS/sys"
mounted "$RFS/dev"     || mount --bind /dev "$RFS/dev"
mounted "$RFS/dev/pts" || mount -t devpts devpts "$RFS/dev/pts"
cp /etc/resolv.conf "$RFS/etc/resolv.conf"
cleanup() { for d in dev/pts dev sys proc; do umount "$RFS/$d" 2>/dev/null || true; done; }
trap cleanup EXIT

echo "== files"
install -d "$RFS/usr/local/bin"
install -m 0755 "$STAGE"/usr-local-bin/* "$RFS/usr/local/bin/"
install -m 0600 "$STAGE/ssh_host_ed25519_key" "$RFS/etc/ssh/ssh_host_ed25519_key"
install -m 0644 "$STAGE/ssh_host_ed25519_key.pub" "$RFS/etc/ssh/ssh_host_ed25519_key.pub"
install -m 0644 "$STAGE/authorized_keys" "$RFS/tmp/authorized_keys"

echo "== configure"
chroot "$RFS" /bin/bash -s < "$STAGE/configure.sh"

echo "== clean"
chroot "$RFS" apt-get clean
rm -rf "$RFS"/var/lib/apt/lists/* "$RFS"/tmp/* "$RFS"/var/tmp/* "$RFS/etc/resolv.conf"
: > "$RFS/etc/machine-id"
du -sh "$RFS"
ls "$RFS"/boot
echo "== rootfs ready"
