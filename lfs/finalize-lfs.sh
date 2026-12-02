#!/usr/bin/env bash
# Finalize an already-built LFS root filesystem for a BIOS/QEMU boot.
# Run as root from the build environment after mounting the target root at /lfs.
set -Eeuo pipefail

LFS=${LFS:-/lfs}
LOGIN=${LOGIN:-anajmi}
KVER=${KVER:-7.1.8}
DISK_DEVICE=${DISK_DEVICE:-/dev/loop0}
JOBS=${JOBS:-$(nproc)}

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || fail 'Run this script as root.'
[[ -d "$LFS/usr" && -d "$LFS/etc" ]] || fail "$LFS does not look like the mounted LFS root."
[[ -b "$DISK_DEVICE" ]] || fail "$DISK_DEVICE is not a block device. Attach the image loop device first."
[[ -f "$LFS/sources/linux-$KVER.tar.xz" ]] || fail "Missing $LFS/sources/linux-$KVER.tar.xz"
[[ "$LOGIN" =~ ^[a-z_][a-z0-9_-]*$ ]] || fail 'LOGIN must be a valid lowercase Linux username.'

cleanup_mounts() {
  set +e
  for p in "$LFS/dev/shm" "$LFS/dev/pts" "$LFS/sys" "$LFS/proc" "$LFS/run" "$LFS/dev"; do
    mountpoint -q "$p" && umount -R "$p"
  done
}
trap cleanup_mounts EXIT

mkdir -p "$LFS/dev/pts" "$LFS/proc" "$LFS/sys" "$LFS/run" "$LFS/boot/grub"
mountpoint -q "$LFS/dev" || mount --rbind /dev "$LFS/dev"
mount --make-rslave "$LFS/dev"
mountpoint -q "$LFS/proc" || mount -t proc proc "$LFS/proc"
mountpoint -q "$LFS/sys" || mount --rbind /sys "$LFS/sys"
mount --make-rslave "$LFS/sys"
mountpoint -q "$LFS/run" || mount -t tmpfs tmpfs "$LFS/run"

# Keep all final-system operations inside the target LFS root, never the host.
chroot "$LFS" /usr/bin/env LOGIN="$LOGIN" KVER="$KVER" DISK_DEVICE="$DISK_DEVICE" JOBS="$JOBS" /bin/bash -Eeuo pipefail <<'CHROOT'
: "${LOGIN:?}" "${KVER:?}" "${DISK_DEVICE:?}"

# Persistent machine identity and filesystem table for the three-partition image.
cat > /etc/fstab <<'FSTAB'
# device     mountpoint  type  options   dump pass
/dev/sda3    /           ext4  defaults  1    1
/dev/sda1    /boot       ext4  defaults  1    2
/dev/sda2    swap        swap  pri=1     0    0
FSTAB
printf '%s\n' "$LOGIN" > /etc/hostname
cat > /etc/hosts <<HOSTS
127.0.0.1 localhost
127.0.1.1 $LOGIN
::1 localhost ip6-localhost ip6-loopback
HOSTS

# Build and install the kernel into the target filesystem.
mkdir -p /usr/src
if [[ ! -d "/usr/src/kernel-$KVER" ]]; then
  tar -xf "/sources/linux-$KVER.tar.xz" -C /usr/src
  mv "/usr/src/linux-$KVER" "/usr/src/kernel-$KVER"
fi
cd "/usr/src/kernel-$KVER"
make mrproper
make defconfig
scripts/config --disable LOCALVERSION_AUTO
scripts/config --set-str LOCALVERSION "-$LOGIN"
scripts/config --enable DEVTMPFS
scripts/config --enable DEVTMPFS_MOUNT
scripts/config --enable EXT4_FS
scripts/config --enable SATA_AHCI
scripts/config --enable E1000
scripts/config --enable E1000E
make olddefconfig
make -j"$JOBS"
make modules_install
install -Dm0644 arch/x86/boot/bzImage "/boot/vmlinuz-$KVER-$LOGIN"
install -Dm0644 System.map "/boot/System.map-$KVER-$LOGIN"
install -Dm0644 .config "/boot/config-$KVER-$LOGIN"

cat > /etc/os-release <<OSREL
NAME="$LOGIN Linux"
VERSION="1.0"
ID=${LOGIN}linux
PRETTY_NAME="$LOGIN Linux 1.0"
OSREL

# Install GRUB to the image's whole disk, not to the host's physical disk.
mkdir -p /boot/grub
cat > /boot/grub/grub.cfg <<GRUB
set default=0
set timeout=5
insmod part_msdos
insmod ext2
set root=(hd0,1)
menuentry "$LOGIN Linux, Linux $KVER-$LOGIN" {
    linux /vmlinuz-$KVER-$LOGIN root=/dev/sda3 ro rootwait loglevel=3
}
GRUB
grub-install --target=i386-pc --recheck --boot-directory=/boot "$DISK_DEVICE"

# Remove the temporary Chapter 8 test account from the final installed system.
if id tester >/dev/null 2>&1; then userdel --remove tester; fi

# Create the actual login account only in the installed LFS system, after GRUB.
if ! getent group "$LOGIN" >/dev/null; then groupadd "$LOGIN"; fi
if ! id "$LOGIN" >/dev/null 2>&1; then
  useradd --create-home --gid "$LOGIN" --shell /bin/bash --groups wheel,audio,video,input "$LOGIN"
fi
printf 'Set password for the new LFS user %s:\n' "$LOGIN"
passwd "$LOGIN"

# Ensure root has a password too, so local administration is possible.
printf 'Set a root password for the new LFS system:\n'
passwd root
CHROOT

cleanup_mounts
trap - EXIT
printf '\nLFS finalization completed. Root filesystem: %s\n' "$LFS"
printf 'Image boot configuration expects an IDE disk: root=/dev/sda3, /boot=/dev/sda1.\n'
