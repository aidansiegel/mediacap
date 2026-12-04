#!/bin/bash
# configure.sh: runs inside the mediacap rootfs (chroot) during build-rootfs.sh.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo mediacap > /etc/hostname
cat > /etc/hosts <<'EOF'
127.0.0.1 localhost
127.0.1.1 mediacap
EOF
ln -sf /usr/share/zoneinfo/America/New_York /etc/localtime
echo America/New_York > /etc/timezone

# User rip: autologin on the console into the menu; SSH key login from the Mac.
for g in cdrom sudo plugdev netdev; do getent group "$g" >/dev/null || groupadd "$g"; done
id rip >/dev/null 2>&1 || useradd -m -s /bin/bash -G cdrom,sudo,plugdev,netdev rip
passwd -l rip >/dev/null
echo 'rip ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/rip && chmod 0440 /etc/sudoers.d/rip
install -d -m 700 -o rip -g rip /home/rip/.ssh
install -m 600 -o rip -g rip /dev/null /home/rip/.ssh/authorized_keys
cat /tmp/authorized_keys > /home/rip/.ssh/authorized_keys

cat > /home/rip/.bash_profile <<'EOF'
# On the laptop's own screen, go straight to the menu. SSH logins get a normal shell.
if [ "$(tty)" = /dev/tty1 ]; then
  while true; do mediacap-menu; echo "Restarting the menu... (Ctrl-C now for a shell)"; sleep 2; done
fi
EOF
chown rip:rip /home/rip/.bash_profile

mkdir -p /etc/systemd/system/getty@tty1.service.d
cat > /etc/systemd/system/getty@tty1.service.d/autologin.conf <<'EOF'
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin rip --noclear %I $TERM
EOF

# Bigger console text on the laptop's 1280x800 screen.
sed -i 's/^FONTFACE=.*/FONTFACE="TerminusBold"/; s/^FONTSIZE=.*/FONTSIZE="12x24"/' /etc/default/console-setup || true

# SSH: keys only, on 22 and 2222 (the Mac's ssh alias uses 2222).
mkdir -p /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/mediacap.conf <<'EOF'
Port 22
Port 2222
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
EOF
# Keep the fixed ed25519 host key; drop the other types so the Mac only ever sees that one.
rm -f /etc/ssh/ssh_host_rsa_key* /etc/ssh/ssh_host_ecdsa_key*
cat >> /etc/ssh/sshd_config.d/mediacap.conf <<'EOF'
HostKey /etc/ssh/ssh_host_ed25519_key
EOF
systemctl disable ssh.socket >/dev/null 2>&1 || true
systemctl enable ssh.service >/dev/null 2>&1 || true
# Debian regenerates missing host keys on first boot; ours is present, so nothing changes.

# The RIPS partition (exFAT, label RIPS) on the same card, if present.
mkdir -p /srv/rips
echo 'LABEL=RIPS /srv/rips exfat defaults,nofail,uid=1000,gid=1000,umask=022,x-systemd.device-timeout=5s 0 0' >> /etc/fstab

# Network share of the rips (read-only, guest) so a Mac can browse them.
cat > /etc/samba/smb.conf <<'EOF'
[global]
   workgroup = WORKGROUP
   server string = mediacap
   map to guest = Bad User
   server min protocol = SMB2
   disable netbios = yes
   fruit:metadata = stream
   vfs objects = catia fruit streams_xattr
[rips]
   comment = CD rips on the mediacap card
   path = /srv/rips
   read only = yes
   guest ok = yes
   browseable = yes
EOF
systemctl enable smbd avahi-daemon NetworkManager >/dev/null 2>&1 || true
systemctl disable nmbd samba-ad-dc >/dev/null 2>&1 || true

# The optical drive is shared between the menu and remote `mediacap`; mediacap-remote's lock handles it.
echo 'KERNEL=="sr[0-9]*", MODE="0666"' > /etc/udev/rules.d/60-mediacap-sr.rules
echo 'KERNEL=="sg[0-9]*", MODE="0666"' >> /etc/udev/rules.d/60-mediacap-sr.rules

# live-boot: no live-config, so the user above is the only one. Quiet boot.
cat > /etc/issue <<'EOF'
mediacap \n  (\l)
EOF

update-initramfs -u -k all >/dev/null 2>&1
echo "configure: done"
