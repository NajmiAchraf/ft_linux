#!/usr/bin/env bash
# ft_linux helper for an x86_64 VirtualBox guest, based on LFS 13.1-systemd.
# This script manages the host, target disk, Chapters 5-6 builds, chroot and final boot setup.
set -Eeuo pipefail

LFS="${LFS:-/lfs}"
DISK_DEVICE="${DISK_DEVICE:-/dev/sdb}"
LOGIN="${LOGIN:-anajmi}"
HOSTNAME_LFS="${HOSTNAME_LFS:-anajmi}"
KVER="${KVER:-7.1.8}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 2)}"
TERM_LFS="${TERM:-linux}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
info() { printf '\n==> %s\n' "$*"; }
need_root() { [[ ${EUID} -eq 0 ]] || fail "Run this command as root (sudo -i), not as user lfs."; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1. Run: ./setup.sh host-deps"; }

usage() {
cat <<USAGE
ft_linux LFS 13.1-systemd helper (VirtualBox x86_64)

Configuration defaults (override with environment variables):
  LFS=/lfs                 LFS build/target root (must be the second disk root partition)
  DISK_DEVICE=/dev/sdb     second VirtualBox disk (verify with lsblk!)
  LOGIN=anajmi             final LFS login created inside the target system
  HOSTNAME_LFS=anajmi      target hostname
  KVER=7.1.8               Linux kernel source version
  JOBS=$(nproc 2>/dev/null || echo 2)                   parallel build jobs

Commands:
  help                 Show this help
  host-check           Check architecture and host prerequisites
  host-deps            Install Ubuntu/Debian host build and disk tools
  disk-list            Show disks and mount points; identify the extra VDI
  disk-prepare DEVICE  ERASE DEVICE, create MBR + /boot + swap + root, mount at LFS
  mount [DEVICE]       Mount existing target partitions at LFS and enable swap
  umount               Unmount LFS virtual filesystems, boot, swap and root safely
  sources              Download official LFS 13.1-systemd sources and verify MD5
  prepare              Create LFS directories and the temporary host-side lfs user
  enter-lfs            Open a login shell as the temporary host-side lfs user (manual use)
  build-chapter5       Automatically build all official LFS Chapter 5 packages as lfs
  build-chapter6       Automatically build all official LFS Chapter 6 packages as lfs
  check-toolchain      Check Chapter 6 outputs before entering chroot
  chroot               Enter LFS chroot with virtual filesystems mounted
  check-final          Check that Chapter 8 final system is actually installed
  finalize             Build kernel, write fstab/network config, install GRUB,
                       then create the permanent LOGIN inside the LFS system

Typical sequence:
  sudo -i
  ./setup.sh host-check
  ./setup.sh host-deps
  ./setup.sh disk-list
  ./setup.sh disk-prepare /dev/sdb      # DESTRUCTIVE: erases the selected disk
  ./setup.sh sources
  ./setup.sh prepare
  ./setup.sh build-chapter5            # script runs the build as unprivileged lfs
  ./setup.sh build-chapter6            # script runs the build as unprivileged lfs
  ./setup.sh check-toolchain
  ./setup.sh chroot                    # complete Chapters 7 and 8 inside this shell
  ./setup.sh check-final
  ./setup.sh finalize
  ./setup.sh umount

Chapters 5 and 6 are automated from the official LFS 13.1-systemd instructions.
Chapters 7-9 still require the official book's package-by-package procedures.
Never run the old setup(3).sh as a shell script; it is a mixed notes/commands document.
USAGE
}

check_arch() {
  [[ "$(uname -m)" == x86_64 ]] || fail "This helper targets x86_64 VirtualBox guests. Detected: $(uname -m). The supplied README_aceyzz.md is ARM64/SysV and is not directly compatible."
}

host_check() {
  check_arch
  local missing=() c
  for c in bash gcc g++ make ld as awk bison diff find grep gzip m4 patch perl python3 sed tar makeinfo xz wget md5sum chroot mount umount lsblk blkid parted mkfs.ext4 mkswap swapon; do
    command -v "$c" >/dev/null 2>&1 || missing+=("$c")
  done
  printf 'Architecture: %s\n' "$(uname -m)"
  printf 'Kernel: %s\n' "$(uname -r)"
  printf 'Compiler: %s\n' "$(gcc -dumpmachine 2>/dev/null || echo unavailable)"
  printf 'LFS target triplet: %s-lfs-linux-gnu\n' "$(uname -m)"
  if ((${#missing[@]})); then
    printf 'Missing commands: %s\n' "${missing[*]}"
    printf 'Run: ./setup.sh host-deps\n'
    return 1
  fi
  echo 'Host command check: OK (still compare versions with the official LFS host requirements).'
  if [[ -e /bin/sh ]]; then printf '/bin/sh -> %s (left unchanged by this helper)\n' "$(readlink -f /bin/sh)"; fi
}

host_deps() {
  need_root
  [[ -r /etc/os-release ]] || fail 'Cannot identify host distribution.'
  . /etc/os-release
  [[ "${ID:-}" == ubuntu || "${ID_LIKE:-}" == *debian* || "${ID:-}" == debian ]] || fail 'host-deps supports Ubuntu/Debian apt systems only.'
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y \
    bash binutils bison coreutils diffutils findutils gawk gcc g++ grep gzip m4 make patch perl python3 \
    sed tar texinfo xz-utils wget ca-certificates file bc \
    util-linux e2fsprogs parted rsync
  info 'Host packages installed. No host /bin/sh symlink or bootloader was changed.'
}

disk_list() {
  need_cmd lsblk
  lsblk -e7 -o NAME,PATH,SIZE,TYPE,FSTYPE,PARTTYPE,MOUNTPOINTS,MODEL
  printf '\nRoot filesystem source: '
  findmnt -no SOURCE /
  printf '\nChoose the additional VirtualBox VDI by its size/model. Do not guess /dev/sdb.\n'
}

partition_nodes() {
  local disk="$1"
  mapfile -t PARTS < <(lsblk -lnpo NAME,TYPE "$disk" | awk '$2 == "part" {print $1}')
  ((${#PARTS[@]} >= 3)) || fail "Expected three partitions on $disk; found ${#PARTS[@]}. Run disk-prepare first."
  BOOT_PART="${PARTS[0]}"; SWAP_PART="${PARTS[1]}"; ROOT_PART="${PARTS[2]}"
}

require_lfs_mount() {
  mountpoint -q "$LFS" || fail "$LFS is not a mounted LFS partition. Run disk-prepare or mount first."
  [[ -b "$DISK_DEVICE" ]] || fail "Set DISK_DEVICE to the target VirtualBox disk (for example: export DISK_DEVICE=/dev/sdb)."
  local source parent
  source="$(findmnt -no SOURCE "$LFS")"
  [[ -b "$source" ]] || fail "$LFS is not mounted directly from a block-device partition (source: $source)."
  parent="$(lsblk -dnro PKNAME "$source")"
  [[ "$parent" == "${DISK_DEVICE##*/}" ]] || fail "$LFS is mounted from $source, not from target disk $DISK_DEVICE. Refusing to build on the host filesystem."
}

assert_safe_disk() {
  local disk="$1" root_src root_parent
  [[ "$disk" == /dev/* ]] || fail 'Disk path must start with /dev/.'
  [[ -b "$disk" ]] || fail "$disk is not a block device. Attach a second VirtualBox virtual disk first."
  [[ "$(lsblk -dnro TYPE "$disk")" == disk ]] || fail "$disk is not a whole disk. Pass e.g. /dev/sdb, not a partition."
  root_src="$(findmnt -no SOURCE / | sed 's/\[.*$//')"
  if [[ -b "$root_src" ]]; then
    while read -r root_parent; do
      [[ "$root_parent" != "$disk" ]] || fail "SAFETY STOP: $disk contains the running host root filesystem."
    done < <(lsblk -s -nrpo NAME "$root_src")
  fi
  if lsblk -nrpo MOUNTPOINTS "$disk" | grep -q '[^[:space:]]'; then
    fail "$disk or one of its partitions is mounted. Unmount it before preparing it."
  fi
}

disk_prepare() {
  export PATH=$PATH:/sbin:/usr/sbin
  need_root; need_cmd parted; need_cmd mkfs.ext4; need_cmd mkswap; need_cmd partprobe
  local disk="${1:-}"
  [[ -n "$disk" ]] || fail 'Usage: ./setup.sh disk-prepare /dev/sdX'
  assert_safe_disk "$disk"
  #[[ ! -e "$LFS" ]] || { [[ -d "$LFS" ]] || fail "$LFS exists and is not a directory."; [[ -z "$(find "$LFS" -mindepth 1 -maxdepth 1 -print -quit)" ]] || fail "$LFS is non-empty. Refusing to hide or overwrite existing data. Choose a clean LFS path or back up its contents first."; }
  printf '\nTHIS WILL ERASE ALL PARTITIONS AND DATA ON %s (%s).\n' "$disk" "$(lsblk -dnro SIZE,MODEL "$disk")"
  read -r -p "Type exactly 'ERASE $disk' to continue: " answer
  [[ "$answer" == "ERASE $disk" ]] || fail 'Disk preparation cancelled.'
  parted -s "$disk" mklabel msdos
  parted -s "$disk" mkpart primary ext4 1MiB 1025MiB
  parted -s "$disk" set 1 boot on
  parted -s "$disk" mkpart primary linux-swap 1025MiB 3073MiB
  parted -s "$disk" mkpart primary ext4 3073MiB 100%
  partprobe "$disk"
  udevadm settle 2>/dev/null || true
  sleep 1
  partition_nodes "$disk"
  mkfs.ext4 -F -L LFSBOOT "$BOOT_PART"
  mkswap -L LFSSWAP "$SWAP_PART"
  mkfs.ext4 -F -L LFSROOT "$ROOT_PART"
  DISK_DEVICE="$disk"; export DISK_DEVICE
  mkdir -p "$LFS"
  mount "$ROOT_PART" "$LFS"
  mkdir -p "$LFS/boot"
  mount "$BOOT_PART" "$LFS/boot"
  swapon "$SWAP_PART"
  info "Disk ready: $BOOT_PART=/boot, $SWAP_PART=swap, $ROOT_PART=/"
  lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINTS "$disk"
}

mount_lfs() {
  need_root; need_cmd mount; need_cmd swapon
  local disk="${1:-$DISK_DEVICE}"
  [[ -b "$disk" ]] || fail "Disk not found: $disk"
  partition_nodes "$disk"
  [[ "$(blkid -o value -s TYPE "${PARTS[0]}")" == ext4 ]] || fail "${PARTS[0]} must be ext4 (boot)."
  [[ "$(blkid -o value -s TYPE "${PARTS[1]}")" == swap ]] || fail "${PARTS[1]} must be swap."
  [[ "$(blkid -o value -s TYPE "${PARTS[2]}")" == ext4 ]] || fail "${PARTS[2]} must be ext4 (root)."
  [[ "$(lsblk -dnro PTTYPE "$disk")" == dos ]] || fail "$disk must use an MBR/DOS partition table for this BIOS workflow."
  mkdir -p "$LFS" "$LFS/boot"
  mountpoint -q "$LFS" || mount "$ROOT_PART" "$LFS"
  mountpoint -q "$LFS/boot" || mount "$BOOT_PART" "$LFS/boot"
  if ! swapon --show=NAME --noheadings | grep -Fxq "$SWAP_PART"; then swapon "$SWAP_PART"; fi
  DISK_DEVICE="$disk"; export DISK_DEVICE
  info "Mounted LFS at $LFS and boot at $LFS/boot."
  lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINTS "$disk"
}

umount_lfs() {
  need_root
  local p
  for p in "$LFS/run" "$LFS/sys" "$LFS/proc" "$LFS/dev"; do
    if mountpoint -q "$p"; then umount -R "$p"; fi
  done
  if mountpoint -q "$LFS/boot"; then umount "$LFS/boot"; fi
  if mountpoint -q "$LFS"; then umount "$LFS"; fi
  if [[ -b "$DISK_DEVICE" ]]; then
    local parts=(); mapfile -t parts < <(lsblk -lnpo NAME,TYPE "$DISK_DEVICE" | awk '$2=="part"{print $1}')
    if ((${#parts[@]} >= 2)); then swapoff "${parts[1]}" 2>/dev/null || true; fi
  fi
  info 'LFS mount points have been unmounted.'
}

sources() {
  need_root; need_cmd wget; need_cmd md5sum
  check_arch
  require_lfs_mount
  mkdir -p "$LFS/sources"
  chmod a+wt "$LFS/sources"
  wget -O "$LFS/wget-list-systemd" 'https://www.linuxfromscratch.org/lfs/view/13.1-systemd/wget-list-systemd'
  wget -O "$LFS/md5sums" 'https://www.linuxfromscratch.org/lfs/view/13.1-systemd/md5sums'
  wget --input-file="$LFS/wget-list-systemd" --continue --directory-prefix="$LFS/sources"
  (cd "$LFS/sources" && md5sum -c "$LFS/md5sums")
  info 'Official LFS source archives downloaded and checksummed.'
}

prepare() {
  need_root
  require_lfs_mount
  mkdir -p "$LFS/sources" "$LFS/tools" "$LFS/etc" "$LFS/var" "$LFS/usr/bin" "$LFS/usr/lib" "$LFS/usr/sbin"
  for d in bin lib sbin; do
    if [[ ! -e "$LFS/$d" && ! -L "$LFS/$d" ]]; then ln -s "usr/$d" "$LFS/$d"; fi
  done
  [[ "$(uname -m)" != x86_64 ]] || mkdir -p "$LFS/lib64"
  getent group lfs >/dev/null || groupadd lfs
  id lfs >/dev/null 2>&1 || useradd -s /bin/bash -g lfs -m -k /dev/null lfs
  chown -R lfs:lfs "$LFS/usr" "$LFS/var" "$LFS/etc" "$LFS/tools"
  install -d -m 0755 -o lfs -g lfs "$LFS/.ft-linux-build-state" "$LFS/logs"
  [[ ! -d "$LFS/lib64" ]] || chown -R lfs:lfs "$LFS/lib64"
  install -d -m 0755 -o lfs -g lfs /home/lfs
  cat > /home/lfs/.bash_profile <<'PROFILE'
exec env -i HOME="$HOME" TERM="${TERM:-linux}" PS1='\u:\w\$ ' /bin/bash
PROFILE
  cat > /home/lfs/.bashrc <<RC
set +h
umask 022
LFS='$LFS'
LC_ALL=POSIX
LFS_TGT=\$(uname -m)-lfs-linux-gnu
PATH=/usr/bin
if [ ! -L /bin ]; then PATH=/bin:\$PATH; fi
PATH=\$LFS/tools/bin:\$PATH
CONFIG_SITE=\$LFS/usr/share/config.site
export LFS LC_ALL LFS_TGT PATH CONFIG_SITE
export MAKEFLAGS=-j$JOBS
export LFS_VERSION=13.1
RC
  chown lfs:lfs /home/lfs/.bash_profile /home/lfs/.bashrc
  chmod 0644 /home/lfs/.bash_profile /home/lfs/.bashrc
  info "LFS directories and host-side lfs user prepared. Set the lfs password with: passwd lfs"
}

enter_lfs() {
  need_root
  id lfs >/dev/null 2>&1 || fail 'Run ./setup.sh prepare first.'
  mountpoint -q "$LFS" || fail "$LFS is not mounted."
  info 'You are entering the temporary HOST user lfs. This user is not the final LFS login.'
  exec su - lfs
}

run_lfs_build() {
  need_root
  need_cmd runuser
  check_arch
  require_lfs_mount
  id lfs >/dev/null 2>&1 || fail 'Run ./setup.sh prepare first to create the temporary lfs account.'
  [[ -d "$LFS/sources" ]] || fail 'LFS sources directory is missing. Run ./setup.sh sources first.'
  [[ -w "$LFS/sources" ]] || fail "$LFS/sources is not writable. Re-run ./setup.sh prepare."
  install -d -m 0755 -o lfs -g lfs "$LFS/.ft-linux-build-state" "$LFS/logs"
  local stage="$1" target="$(uname -m)-lfs-linux-gnu"
  local worker="$LFS/.ft-linux-build-state/build-lfs-stage.sh"
  [[ "$stage" == chapter5 || "$stage" == chapter6 ]] || fail 'Internal error: invalid build stage.'
  [[ -f "$SCRIPT_DIR/scripts/build-lfs-stage.sh" ]] || fail "Missing build worker: $SCRIPT_DIR/scripts/build-lfs-stage.sh"
  # The project may be stored below /root, which the lfs user cannot traverse.
  # Copy the worker to the mounted LFS filesystem and execute that accessible copy.
  install -m 0755 -o lfs -g lfs "$SCRIPT_DIR/scripts/build-lfs-stage.sh" "$worker"
  if [[ "$stage" == chapter6 ]]; then
    [[ -x "$LFS/tools/bin/$target-gcc" ]] || fail 'Chapter 5 cross GCC is missing. Run ./setup.sh build-chapter5 first.'
    [[ -f "$LFS/usr/lib/libc.so.6" ]] || fail 'Chapter 5 Glibc is missing. Run ./setup.sh build-chapter5 first.'
  fi
  info "Starting official LFS $stage build as the unprivileged host-side lfs account."
  info "Parallel jobs: $JOBS. Build logs will be saved under $LFS/logs/ once the worker starts."
  runuser -u lfs -- env \
    HOME=/home/lfs USER=lfs LOGNAME=lfs \
    LFS="$LFS" LFS_TGT="$target" JOBS="$JOBS" \
    PATH="$LFS/tools/bin:/usr/bin:/bin" \
    CONFIG_SITE="$LFS/usr/share/config.site" LC_ALL=POSIX \
    MAKEFLAGS="-j$JOBS" \
    "$worker" "$stage"
  info "$stage completed successfully."
}

check_toolchain() {
  check_arch
  require_lfs_mount
  local failed=0 p
  for p in "$LFS/tools/bin/$(uname -m)-lfs-linux-gnu-gcc" "$LFS/usr/bin/env" "$LFS/usr/bin/bash" "$LFS/usr/lib/libc.so.6"; do
    if [[ -e "$p" ]]; then printf 'OK   %s\n' "$p"; else printf 'MISS %s\n' "$p"; failed=1; fi
  done
  [[ $failed -eq 0 ]] || fail 'Chapter 6 toolchain is incomplete. Do not enter chroot or run finalization yet.'
  info 'Chapter 6 basic checks passed. Continue with Chapter 7 inside chroot.'
}

enter_chroot() {
  need_root
  require_lfs_mount
  [[ -x "$LFS/usr/bin/env" ]] || fail "Missing $LFS/usr/bin/env. Complete Chapter 6 Coreutils before chroot."
  [[ -x "$LFS/bin/bash" ]] || fail "Missing $LFS/bin/bash. Complete Chapter 6 Bash before chroot."
  local p
  for p in dev proc sys run; do
    mkdir -p "$LFS/$p"
    mountpoint -q "$LFS/$p" && fail "$LFS/$p is already mounted; unmount it before retrying."
  done
  cleanup_chroot_mounts() {
    set +e
    for p in run sys proc dev; do mountpoint -q "$LFS/$p" && umount -R "$LFS/$p"; done
  }
  trap cleanup_chroot_mounts EXIT INT TERM
  mount --rbind /dev "$LFS/dev"; mount --make-rslave "$LFS/dev"
  mount -t proc proc "$LFS/proc"
  mount --rbind /sys "$LFS/sys"; mount --make-rslave "$LFS/sys"
  mount -t tmpfs tmpfs "$LFS/run"
  info 'Entering LFS chroot. Commands typed at this prompt run inside the target LFS system.'
  chroot "$LFS" /usr/bin/env -i HOME=/root TERM="$TERM_LFS" PS1='(lfs chroot) \u:\w\$ ' \
    PATH=/usr/bin:/usr/sbin MAKEFLAGS="-j$JOBS" TESTSUITEFLAGS="-j$JOBS" /bin/bash --login
  cleanup_chroot_mounts
  trap - EXIT INT TERM
  info 'Exited chroot; virtual filesystems unmounted. The LFS root and /boot remain mounted.'
}

check_final() {
  need_root
  require_lfs_mount
  local missing=0 p
  for p in "$LFS/etc/passwd" "$LFS/etc/group" "$LFS/usr/bin/bash" "$LFS/usr/bin/env" "$LFS/usr/bin/systemctl" "$LFS/usr/lib/systemd/systemd" "$LFS/usr/src" "$LFS/sources/linux-$KVER.tar.xz"; do
    if [[ -e "$p" ]]; then printf 'OK   %s\n' "$p"; else printf 'MISS %s\n' "$p"; missing=1; fi
  done
  [[ -x "$LFS/usr/sbin/grub-install" || -x "$LFS/usr/bin/grub-install" ]] && echo 'OK   GRUB installer' || { echo 'MISS GRUB installer (Chapter 8 package 8.65)'; missing=1; }
  [[ $missing -eq 0 ]] || fail 'The final Chapter 8 system is not complete. The Chapter 8 list in the old file is not a build: follow all official package instructions first.'
  info 'Final-system preflight passed.'
}

finalize() {
  need_root
  check_arch
  check_final
  mountpoint -q "$LFS/boot" || fail "$LFS/boot is not mounted. Run ./setup.sh mount first."
  local disk="$DISK_DEVICE"; [[ -b "$disk" ]] || fail "Target disk missing: $disk"
  partition_nodes "$disk"
  [[ "$(findmnt -no SOURCE "$LFS")" == "$ROOT_PART" ]] || fail "$LFS is not mounted from expected root partition $ROOT_PART."
  [[ "$(findmnt -no SOURCE "$LFS/boot")" == "$BOOT_PART" ]] || fail "$LFS/boot is not mounted from expected boot partition $BOOT_PART."
  # Refuse to install GRUB on the host's own boot disk.
  local root_src parent
  root_src="$(findmnt -no SOURCE / | sed 's/\[.*$//')"
  if [[ -b "$root_src" ]]; then
    while read -r parent; do [[ "$parent" != "$disk" ]] || fail 'Refusing to install GRUB on the host system disk.'; done < <(lsblk -s -nrpo NAME "$root_src")
  fi
  local root_uuid boot_uuid root_partuuid swap_uuid
  root_uuid="$(blkid -s UUID -o value "$ROOT_PART")"
  boot_uuid="$(blkid -s UUID -o value "$BOOT_PART")"
  root_partuuid="$(blkid -s PARTUUID -o value "$ROOT_PART")"
  swap_uuid="$(blkid -s UUID -o value "$SWAP_PART")"
  [[ -n "$root_uuid" && -n "$boot_uuid" && -n "$root_partuuid" && -n "$swap_uuid" ]] || fail 'Could not read partition identifiers.'
  cat > "$LFS/etc/fstab" <<FSTAB
# <file system> <mount point> <type> <options> <dump> <pass>
UUID=$root_uuid  /      ext4  defaults  1  1
UUID=$boot_uuid  /boot  ext4  defaults  1  2
UUID=$swap_uuid  swap   swap  pri=1     0  0
FSTAB
  mkdir -p "$LFS/etc/systemd/network" "$LFS/etc/systemd/system/getty@tty1.service.d"
  cat > "$LFS/etc/systemd/network/10-virtualbox-dhcp.network" <<'NETWORK'
[Match]
Name=en* eth*

[Network]
DHCP=yes
NETWORK
  cat > "$LFS/etc/hostname" <<HOST
$HOSTNAME_LFS
HOST
  cat > "$LFS/etc/hosts" <<HOSTS
127.0.0.1 localhost
127.0.1.1 $HOSTNAME_LFS
::1 localhost ip6-localhost ip6-loopback
ff02::1 ip6-allnodes
ff02::2 ip6-allrouters
HOSTS
  cat > "$LFS/etc/locale.conf" <<'LOCALE'
LANG=en_US.UTF-8
LOCALE
  cat > "$LFS/etc/systemd/system/getty@tty1.service.d/noclear.conf" <<'GETTY'
[Service]
TTYVTDisallocate=no
GETTY
  printf '/bin/sh\n/bin/bash\n' > "$LFS/etc/shells"
  ln -sfn /run/systemd/resolve/stub-resolv.conf "$LFS/etc/resolv.conf"
  # Enable services offline; systemctl --root edits target symlinks without starting host services.
  if command -v systemctl >/dev/null 2>&1; then
    systemctl --root="$LFS" enable systemd-networkd.service systemd-resolved.service >/dev/null
  fi

  local vfs=(dev proc sys run) p
  for p in "${vfs[@]}"; do mkdir -p "$LFS/$p"; mountpoint -q "$LFS/$p" && fail "$LFS/$p is already mounted."; done
  cleanup_finalize_mounts() { set +e; for p in run sys proc dev; do mountpoint -q "$LFS/$p" && umount -R "$LFS/$p"; done; }
  trap cleanup_finalize_mounts EXIT INT TERM
  mount --rbind /dev "$LFS/dev"; mount --make-rslave "$LFS/dev"
  mount -t proc proc "$LFS/proc"
  mount --rbind /sys "$LFS/sys"; mount --make-rslave "$LFS/sys"
  mount -t tmpfs tmpfs "$LFS/run"

  info 'Building the kernel and installing GRUB inside the target LFS system.'
  chroot "$LFS" /usr/bin/env -i HOME=/root TERM="$TERM_LFS" PATH=/usr/bin:/usr/sbin \
    LOGIN="$LOGIN" HOSTNAME_LFS="$HOSTNAME_LFS" KVER="$KVER" JOBS="$JOBS" \
    DISK_DEVICE="$disk" ROOT_PARTUUID="$root_partuuid" BOOT_UUID="$boot_uuid" /bin/bash -s <<'CHROOT'
set -Eeuo pipefail
command -v make >/dev/null || { echo 'make missing in LFS; Chapter 8 is incomplete.' >&2; exit 1; }
command -v grub-install >/dev/null || { echo 'grub-install missing in LFS; install LFS Chapter 8 GRUB first.' >&2; exit 1; }
[[ -f "/sources/linux-$KVER.tar.xz" ]] || { echo "Missing /sources/linux-$KVER.tar.xz" >&2; exit 1; }
mkdir -p /usr/src
rm -rf "/usr/src/linux-$KVER"
tar -xf "/sources/linux-$KVER.tar.xz" -C /usr/src
cd "/usr/src/linux-$KVER"
make mrproper
make defconfig
scripts/config --disable LOCALVERSION_AUTO
scripts/config --set-str LOCALVERSION "-$LOGIN"
scripts/config --enable DEVTMPFS
scripts/config --enable DEVTMPFS_MOUNT
scripts/config --enable EXT4_FS
scripts/config --enable ATA
scripts/config --enable ATA_PIIX
scripts/config --enable SATA_AHCI
scripts/config --enable SCSI
scripts/config --enable BLK_DEV_SD
scripts/config --enable E1000
scripts/config --enable E1000E
make olddefconfig
make -j"$JOBS"
make modules_install
install -Dm0644 arch/x86/boot/bzImage "/boot/vmlinuz-$KVER-$LOGIN"
install -Dm0644 System.map "/boot/System.map-$KVER-$LOGIN"
install -Dm0644 .config "/boot/config-$KVER-$LOGIN"
cat > /etc/os-release <<OSREL
NAME="$LOGIN-linux"
VERSION="1.0"
ID=${LOGIN}linux
PRETTY_NAME="$LOGIN-linux 1.0"
OSREL
mkdir -p /boot/grub
cat > /boot/grub/grub.cfg <<GRUB
set default=0
set timeout=5
insmod part_msdos
insmod ext2
search --no-floppy --fs-uuid --set=root $BOOT_UUID
menuentry "$LOGIN-linux, Linux $KVER-$LOGIN" {
    linux /vmlinuz-$KVER-$LOGIN root=PARTUUID=$ROOT_PARTUUID ro rootwait loglevel=3
}
GRUB
grub-install --target=i386-pc --recheck --boot-directory=/boot "$DISK_DEVICE"
pwconv
grpconv
if getent passwd tester >/dev/null 2>&1; then userdel --remove tester; fi
if ! getent group "$LOGIN" >/dev/null 2>&1; then groupadd "$LOGIN"; fi
if ! id "$LOGIN" >/dev/null 2>&1; then
  useradd --create-home --gid "$LOGIN" --shell /bin/bash --groups wheel,audio,video,input "$LOGIN"
fi
printf 'Set password for final LFS user %s:\n' "$LOGIN"
passwd "$LOGIN"
printf 'Set password for LFS root:\n'
passwd root
CHROOT
  cleanup_finalize_mounts
  trap - EXIT INT TERM
  info 'Finalization completed. Kernel, GRUB, fstab and permanent user were created inside the target LFS system.'
  printf 'Final login: %s\nTarget disk: %s\nBoot mode: Legacy BIOS (VirtualBox EFI must be OFF)\n' "$LOGIN" "$disk"
}

cmd="${1:-help}"; shift || true
case "$cmd" in
  help|-h|--help) usage ;;
  host-check) host_check ;;
  host-deps) host_deps ;;
  disk-list) disk_list ;;
  disk-prepare) disk_prepare "${1:-}" ;;
  mount) mount_lfs "${1:-$DISK_DEVICE}" ;;
  umount|unmount) umount_lfs ;;
  sources) sources ;;
  prepare) prepare ;;
  enter-lfs) enter_lfs ;;
  build-chapter5) run_lfs_build chapter5 ;;
  build-chapter6) run_lfs_build chapter6 ;;
  check-toolchain) check_toolchain ;;
  chroot) enter_chroot ;;
  check-final) check_final ;;
  finalize) finalize ;;
  *) usage >&2; fail "Unknown command: $cmd" ;;
esac
