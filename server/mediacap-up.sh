#!/bin/sh
# mediacap-up.sh: runs as root in the Debian *installer's* shell on the laptop (busybox ash).
# The laptop never installs Debian; it boots the installer stick and runs in RAM. This wires a
# debootstrapped Debian at /mediacap into a usable system: mounts, user `rip` with the given
# SSH key, passwordless sudo, and its own sshd on port 2222 (the installer's sshd on 22
# only offers the installer menu, so it can't run commands).
# Usage: sh mediacap-up.sh 'ssh-ed25519 AAAA... comment'
set -e
R=/mediacap
PUB=$1
[ -x "$R/bin/bash" ] || { echo "no Debian at $R yet (debootstrap first)"; exit 1; }
[ -n "$PUB" ] || { echo "usage: mediacap-up.sh 'PUBKEY'"; exit 1; }

mounted() { grep -q " $1 " /proc/mounts; }
mkdir -p "$R/dev" "$R/proc" "$R/sys" "$R/run/udev"
mounted "$R/dev"      || mount --bind /dev "$R/dev"
mounted "$R/dev/pts"  || mount -t devpts devpts "$R/dev/pts"
mounted "$R/proc"     || mount -t proc proc "$R/proc"
mounted "$R/sys"      || mount -t sysfs sysfs "$R/sys"
if [ -d /run/udev ]; then mounted "$R/run/udev" || mount --bind /run/udev "$R/run/udev"; fi
cp /etc/resolv.conf "$R/etc/resolv.conf" 2>/dev/null || true
mkdir -p "$R/tmp"
for k in /tmp/odd_host_key /tmp/odd_host_key.pub; do if [ -s "$k" ]; then cp "$k" "$R$k"; fi; done

# The installer leaves the drive root-only; this RAM system is single-user.
chmod 0666 /dev/sr0 2>/dev/null || true
for g in /dev/sg*; do if [ -e "$g" ]; then chmod 0666 "$g"; fi; done

chroot "$R" /bin/bash -s "$PUB" <<'EOF'
set -e
PUB=$1
export DEBIAN_FRONTEND=noninteractive PATH=/usr/sbin:/usr/bin:/sbin:/bin
echo mediacap > /etc/hostname
grep -q mediacap /etc/hosts || echo "127.0.1.1 mediacap" >> /etc/hosts
command -v sudo >/dev/null || { apt-get update -qq && apt-get install -y -qq sudo >/dev/null; }
id rip >/dev/null 2>&1 || useradd -m -s /bin/bash -G cdrom rip
echo 'rip ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/rip && chmod 0440 /etc/sudoers.d/rip
install -d -m 700 -o rip -g rip /home/rip/.ssh
printf '%s\n' "$PUB" > /home/rip/.ssh/authorized_keys
chown rip:rip /home/rip/.ssh/authorized_keys && chmod 600 /home/rip/.ssh/authorized_keys
mkdir -p /etc/ssh/sshd_config.d /run/sshd
cat > /etc/ssh/sshd_config.d/mediacap.conf <<'CONF'
Port 2222
PidFile /run/sshd-mediacap.pid
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
CONF
# A fixed host key from the Mac (sent to /tmp by `mediacap boot`) keeps known_hosts valid across boots.
if [ -s /tmp/odd_host_key ]; then
  install -m 600 /tmp/odd_host_key /etc/ssh/ssh_host_ed25519_key
  install -m 644 /tmp/odd_host_key.pub /etc/ssh/ssh_host_ed25519_key.pub
fi
ssh-keygen -A >/dev/null
if [ -f /run/sshd-mediacap.pid ] && kill -0 "$(cat /run/sshd-mediacap.pid)" 2>/dev/null; then
  kill -HUP "$(cat /run/sshd-mediacap.pid)" && echo "sshd on 2222 reloaded"
else
  /usr/sbin/sshd && echo "sshd started on 2222"
fi
EOF
echo "mediacap-up: ready (ssh -p 2222 rip@mediacap)"
