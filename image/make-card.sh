#!/bin/bash
# make-card.sh: runs as root on the laptop's in-memory Debian (/mediacap). Turns a card/stick into
# the bootable mediacap menu system.
#
#   make-card.sh show                 list USB disks (never the installer stick) and what's on them
#   make-card.sh partition /dev/sdX SIZE   ERASES sdX: GPT, 1 GiB FAT32 "MEDIACAP" (boot) + exFAT "RIPS"
#                                     SIZE must match lsblk's size, as a guard against the wrong disk
#   make-card.sh build                debootstrap + configure the system (in a scratch file on RIPS)
#   make-card.sh install              squash it, copy kernel, GRUB (32- and 64-bit EFI), folders
#   make-card.sh clean                delete the scratch build file from RIPS
# The Mac copies this script and STAGE files to the laptop first (mediacap card).
set -euo pipefail
STAGE=/srv/stage
BOOT_MNT=/mnt/mediacapboot
RIPS_MNT=/mnt/rips
BUILD_IMG=$RIPS_MNT/.mediacap-build.ext4
BUILD_MNT=/srv/build
export DEBIAN_FRONTEND=noninteractive PATH=/usr/sbin:/usr/bin:/sbin:/bin STAGE

need() { local p=(); for t in "$@"; do command -v "${t%%:*}" >/dev/null || p+=("${t#*:}"); done
         [ ${#p[@]} -eq 0 ] || { apt-get update -qq; apt-get install -y -qq "${p[@]}" >/dev/null; }; }
# Disks we must never touch: anything holding an iso9660 image (the Debian installer stick
# boots from one; its /cdrom mount isn't visible from inside the /mediacap chroot) or that isn't USB.
protected() {  # protected /dev/sdX -> exit 0 if it must not be erased
  local d=$1
  [ "$(lsblk -dno TRAN "$d")" = usb ] || return 0
  [ "$(lsblk -dno TYPE "$d")" = disk ] || return 0
  grep -qx iso9660 <<< "$(lsblk -rno FSTYPE "$d")" && return 0
  return 1
}
candidates() { lsblk -dpno NAME,TYPE,TRAN | awk '$2=="disk" && $3=="usb" {print $1}' | while read -r d; do protected "$d" || echo "$d"; done; }
part() { case "$1" in *[0-9]) echo "${1}p$2" ;; *) echo "$1$2" ;; esac; }
by_label() { blkid -L "$1" 2>/dev/null || true; }

mount_card() {
  local b r; b=$(by_label MEDIACAP); r=$(by_label RIPS)
  [ -n "$b" ] && [ -n "$r" ] || { echo "no MEDIACAP/RIPS partitions found; partition the card first"; exit 1; }
  mkdir -p "$BOOT_MNT" "$RIPS_MNT"
  mountpoint -q "$BOOT_MNT" || mount "$b" "$BOOT_MNT"
  mountpoint -q "$RIPS_MNT" || mount -t exfat "$r" "$RIPS_MNT"
}

case "${1:-}" in
  show)
    need lsblk:util-linux
    echo "USB disks that could become the mediacap card (the installer stick is left out):"
    found=0
    for d in $(candidates); do
      found=1
      echo; lsblk -dpno NAME,SIZE,MODEL "$d"
      echo "  contains:"; lsblk -pno NAME,SIZE,FSTYPE,LABEL "$d" | tail -n +2 | sed 's/^/    /'
      [ "$(lsblk -no NAME "$d" | wc -l)" -le 1 ] && echo "    (no partitions)"
    done
    [ "$found" = 1 ] || echo "  none yet: plug the card reader into the laptop's free USB port"
    ;;

  check)    # read-only: is this disk protected from erasing?
    if protected "${2:?device}"; then echo "${2} is PROTECTED (won't be erased)"; else echo "${2} could be erased"; fi
    ;;

  partition)
    dev=${2:?device}; want=${3:?size as lsblk shows it}
    [ -b "$dev" ] || { echo "$dev isn't a disk"; exit 1; }
    if protected "$dev"; then echo "refusing: $dev is protected (not a USB disk, or it holds the installer image)"; exit 1; fi
    got=$(lsblk -dno SIZE "$dev" | tr -d ' ')
    [ "$got" = "$want" ] || { echo "refusing: $dev is $got, not $want"; exit 1; }
    need sfdisk:fdisk mkfs.vfat:dosfstools mkfs.exfat:exfatprogs wipefs:util-linux
    for p in $(lsblk -rpno NAME "$dev" | tail -n +2); do umount "$p" 2>/dev/null || true; done
    wipefs -a -q "$dev"
    # p1: EFI System partition (FAT32) so the Mac's firmware offers it at boot; p2: data.
    sfdisk -q --label gpt "$dev" <<EOF
size=1GiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="MEDIACAP"
type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="RIPS"
EOF
    sleep 2; partprobe "$dev" 2>/dev/null || blockdev --rereadpt "$dev" || true; sleep 1
    mkfs.vfat -F 32 -n MEDIACAP "$(part "$dev" 1)" >/dev/null
    mkfs.exfat -L RIPS "$(part "$dev" 2)" >/dev/null
    lsblk -pno NAME,SIZE,FSTYPE,LABEL "$dev"
    ;;

  build)
    need mkfs.ext4:e2fsprogs debootstrap:debootstrap
    mount_card
    if [ ! -f "$BUILD_IMG" ]; then
      echo "making a 4 GB scratch filesystem on the card (writes 4 GB; a few minutes)..."
      dd if=/dev/zero of="$BUILD_IMG" bs=4M count=1024 status=none
      mkfs.ext4 -q -F "$BUILD_IMG"
    fi
    mkdir -p "$BUILD_MNT"; mountpoint -q "$BUILD_MNT" || mount -o loop "$BUILD_IMG" "$BUILD_MNT"
    RFS=$BUILD_MNT/rfs bash "$STAGE/build-rootfs.sh"
    ;;

  install)
    need mksquashfs:squashfs-tools grub-mkstandalone:grub-common
    dpkg -s grub-efi-ia32-bin >/dev/null 2>&1 || apt-get install -y -qq grub-efi-ia32-bin grub-efi-amd64-bin >/dev/null
    mount_card
    mountpoint -q "$BUILD_MNT" || mount -o loop "$BUILD_IMG" "$BUILD_MNT"
    RFS=$BUILD_MNT/rfs
    mkdir -p "$BOOT_MNT/live" "$BOOT_MNT/EFI/BOOT" "$BOOT_MNT/boot/grub"
    echo "squashing the system (xz; ~10 minutes on this CPU)..."
    rm -f "$BOOT_MNT/live/filesystem.squashfs.new"
    mksquashfs "$RFS" "$BOOT_MNT/live/filesystem.squashfs.new" -comp xz -noappend -no-progress \
      -e proc sys dev run tmp >/dev/null
    mv "$BOOT_MNT/live/filesystem.squashfs.new" "$BOOT_MNT/live/filesystem.squashfs"
    cp "$(ls -1 "$RFS"/boot/vmlinuz-* | tail -n1)" "$BOOT_MNT/live/vmlinuz"
    cp "$(ls -1 "$RFS"/boot/initrd.img-* | tail -n1)" "$BOOT_MNT/live/initrd.img"
    # GRUB, standalone, for 32-bit EFI (this 2007 laptop) and 64-bit EFI machines.
    cat > /tmp/embed.cfg <<'EOF'
search --no-floppy --label MEDIACAP --set=root
set prefix=($root)/boot/grub
configfile ($root)/boot/grub/grub.cfg
EOF
    mods="part_gpt part_msdos fat search search_label configfile linux normal echo all_video efi_gop efi_uga gfxterm test"
    grub-mkstandalone -O i386-efi   --modules="$mods" -o "$BOOT_MNT/EFI/BOOT/BOOTIA32.EFI" "boot/grub/grub.cfg=/tmp/embed.cfg"
    grub-mkstandalone -O x86_64-efi --modules="$mods" -o "$BOOT_MNT/EFI/BOOT/BOOTX64.EFI"  "boot/grub/grub.cfg=/tmp/embed.cfg"
    cp "$STAGE/grub.cfg" "$BOOT_MNT/boot/grub/grub.cfg"
    # The data side, laid out for a Mac.
    mkdir -p "$RIPS_MNT/Rips" "$RIPS_MNT/Images" "$RIPS_MNT/Burn"
    [ -f "$RIPS_MNT/mediacap.conf" ] || cp "$STAGE/mediacap.conf" "$RIPS_MNT/mediacap.conf"
    cp "$STAGE/README.txt" "$RIPS_MNT/README.txt"
    sync
    du -sh "$BOOT_MNT"/live/* "$BOOT_MNT"/EFI/BOOT/*
    echo "== card installed"
    ;;

  clean)
    mountpoint -q "$BUILD_MNT" && umount "$BUILD_MNT"
    mount_card
    rm -f "$BUILD_IMG"
    sync; umount "$BOOT_MNT" "$RIPS_MNT"
    echo "scratch build removed; card unmounted, safe to unplug"
    ;;

  *) sed -n '2,12p' "$0"; exit 2 ;;
esac
