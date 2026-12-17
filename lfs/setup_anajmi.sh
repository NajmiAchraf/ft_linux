#!/usr/bin/env bash
# ft_linux single-file builder for LFS 13.1-systemd, x86_64, VirtualBox.
# Project continuation: preserve the existing /lfs and completed Chapters 5-6.
# The remaining build stages are Chapters 7-10; do not clean/reformat /lfs
# or rerun disk-prepare/prepare/Chapters 5-6 unless intentionally restarting.
# Target disk: separate VirtualBox VDI, DOS/MBR, legacy BIOS (EFI disabled).
# Temporary host account lfs is only for Chapters 5-6 and is never a sudoer.
# Permanent LOGIN is created inside the target LFS system during Chapter 10.
set -Eeuo pipefail

LFS="${LFS:-/lfs}"
DISK_DEVICE="${DISK_DEVICE:-/dev/sdb}"
LOGIN="${LOGIN:-anajmi}"
HOSTNAME_LFS="${HOSTNAME_LFS:-anajmi}"
KVER="${KVER:-7.1.8}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 2)}"
TERM_LFS="${TERM:-linux}"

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
  build-chapter7       Automate LFS Chapter 7 inside the target chroot
  build-chapter8       Build all Chapter 8 packages from official 13.1-systemd instructions
  check-toolchain      Check Chapter 6 outputs before entering chroot
  chroot               Enter LFS chroot with virtual filesystems mounted (manual shell)
  build-chapter9       Configure the installed system (fstab, hostname, network, locale)
  build-chapter10      Build/install the kernel, install BIOS GRUB and create LOGIN
  check-final          Check that Chapter 8 final system is actually installed
  finalize             Run Chapter 9 then Chapter 10 (convenience command)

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
  ./setup.sh build-chapter7            # automatic Chapter 7, including cleanup
  ./setup.sh build-chapter8            # automatic, resumable Chapter 8 package build
  ./setup.sh check-final
  ./setup.sh build-chapter9            # Chapter 9 system configuration
  ./setup.sh build-chapter10           # Chapter 10 kernel and BIOS GRUB
  # or use ./setup.sh finalize to run both stages in sequence
  ./setup.sh umount

This is a single-file setup: Chapter 5/6 build worker and Chapter 8 instruction generator are embedded in setup.sh and materialized automatically under the mounted LFS filesystem. No companion scripts directory is required. Chapters 5 and 6 are automated from the official LFS 13.1-systemd instructions. Chapters 7 and 8 are automated by their respective build commands. Chapter 8 command blocks are extracted from the official 13.1-systemd book, checked for shell syntax, and tracked per package page so a failed page can be retried. finalize applies the Chapter 9 configuration and performs the Chapter 10 kernel/GRUB installation.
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


# The project is intentionally self-contained: helper payloads are embedded below.
# They are materialized only under the mounted LFS filesystem when needed.
ensure_embedded_helpers() {
  need_root
  require_lfs_mount
  local state="$LFS/.ft-linux-build-state"
  install -d -m 0755 "$state"
  cat > "$state/build-lfs-stage.sh" <<'FT_LINUX_STAGE_WORKER'
#!/usr/bin/env bash
# Build LFS 13.1-systemd Chapters 5 and 6 as the temporary host-side lfs user.
# Commands follow the official LFS 13.1-systemd book, not the older mixed notes.
set -Eeuo pipefail

LFS="${LFS:?LFS is not set}"
LFS_TGT="${LFS_TGT:?LFS_TGT is not set}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 2)}"
SOURCES="$LFS/sources"
STATE_DIR="$LFS/.ft-linux-build-state"
LOG_DIR="$LFS/logs"

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
info() { printf '\n==> %s\n' "$*"; }

[[ "$(id -un)" == lfs ]] || fail 'This worker must run as the unprivileged host-side lfs account.'
[[ "$LFS" == /* && -d "$LFS/sources" ]] || fail "Invalid LFS sources directory: $LFS/sources"
[[ "$LFS_TGT" == x86_64-lfs-linux-gnu ]] || fail "Unexpected target triplet: $LFS_TGT"
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail "JOBS must be a positive integer, got: $JOBS"

mkdir -p "$STATE_DIR" "$LOG_DIR"
chmod 0755 "$STATE_DIR" "$LOG_DIR"
STAGE="${1:-}"
[[ "$STAGE" == chapter5 || "$STAGE" == chapter6 ]] || fail 'Usage: build-lfs-stage.sh chapter5|chapter6'
LOG_FILE="$LOG_DIR/$STAGE-$(date +%Y%m%d-%H%M%S).log"
printf 'Build log: %s\n' "$LOG_FILE"
exec > >(tee -a "$LOG_FILE") 2>&1
trap 'status=$?; printf "\nERROR: %s failed (exit %s). See build log: %s\n" "$STAGE" "$status" "$LOG_FILE" >&2; exit "$status"' ERR

cd "$SOURCES"

require_sources() {
  local f
  for f in "$@"; do
    [[ -s "$SOURCES/$f" ]] || fail "Missing source archive/patch: $SOURCES/$f. Run ./setup.sh sources again."
  done
}

# Start each package from a clean extracted source tree. The archive is always
# extracted with tar, preserving the timestamps required by LFS.
extract_package() {
  local archive="$1" directory="$2"
  [[ -s "$SOURCES/$archive" ]] || fail "Missing archive: $SOURCES/$archive"
  rm -rf -- "$SOURCES/$directory"
  tar -xf "$SOURCES/$archive" -C "$SOURCES"
  [[ -d "$SOURCES/$directory" ]] || fail "Archive $archive did not create expected directory $directory"
  cd "$SOURCES/$directory"
}

run_step() {
  local marker="$STATE_DIR/$1.done"
  shift
  local label="$1"
  shift
  if [[ -f "$marker" ]]; then
    info "SKIP $label (already completed; marker: ${marker##*/})"
    return 0
  fi
  info "BUILD $label"
  "$@"
  touch "$marker"
  info "DONE $label"
}

build_binutils_pass1() {
  extract_package binutils-2.47.tar.xz binutils-2.47
  mkdir -v build
  cd build
  ../configure --prefix="$LFS/tools" \
    --with-sysroot="$LFS" \
    --target="$LFS_TGT" \
    --disable-nls \
    --enable-gprofng=no \
    --disable-werror \
    --enable-new-dtags \
    --enable-default-hash-style=gnu
  make
  make install
  cd "$SOURCES"
  rm -rf binutils-2.47
}

build_gcc_pass1() {
  extract_package gcc-16.2.0.tar.xz gcc-16.2.0
  tar -xf mpfr-4.2.2.tar.xz
  mv -v mpfr-4.2.2 mpfr
  tar -xf gmp-6.3.0.tar.xz
  mv -v gmp-6.3.0 gmp
  tar -xf mpc-1.4.1.tar.xz
  mv -v mpc-1.4.1 mpc
  sed -e '/m64=/s/lib64/lib/' -i.orig gcc/config/i386/t-linux64
  mkdir -v build
  cd build
  ../configure \
    --target="$LFS_TGT" \
    --prefix="$LFS/tools" \
    --with-glibc-version=2.44 \
    --with-sysroot="$LFS" \
    --with-newlib \
    --without-headers \
    --enable-default-pie \
    --enable-default-ssp \
    --disable-fixincludes \
    --disable-nls \
    --disable-shared \
    --disable-multilib \
    --disable-threads \
    --disable-libatomic \
    --disable-libgomp \
    --disable-libquadmath \
    --disable-libssp \
    --disable-libvtv \
    --disable-libstdcxx \
    --enable-languages=c,c++
  make
  make install
  cat ../gcc/{limitx,glimits,limity}.h > "$($LFS_TGT-gcc -print-file-name=include)/limits.h"
  cd "$SOURCES"
  rm -rf gcc-16.2.0
}

build_linux_headers() {
  extract_package linux-7.1.8.tar.xz linux-7.1.8
  make mrproper
  make headers
  find usr/include -type f ! -name '*.h' -delete
  cp -rv usr/include "$LFS/usr"
  cd "$SOURCES"
  rm -rf linux-7.1.8
}

build_glibc() {
  extract_package glibc-2.44.tar.xz glibc-2.44
  ln -sfv ../lib/ld-linux-x86-64.so.2 "$LFS/lib64"
  ln -sfv ../lib/ld-linux-x86-64.so.2 "$LFS/lib64/ld-lsb-x86-64.so.3"
  patch -Np1 -i ../glibc-fhs-1.patch
  patch -Np1 -i ../glibc-2.44-upstream_fixes-1.patch
  mkdir -v build
  cd build
  echo 'rootsbindir=/usr/sbin' > configparms
  ../configure \
    --prefix=/usr \
    --host="$LFS_TGT" \
    --build="$(../scripts/config.guess)" \
    --disable-nscd \
    libc_cv_slibdir=/usr/lib \
    --enable-kernel=5.10
  if ! make; then
    info 'Parallel Glibc build failed; retrying the make step serially as allowed by the LFS book.'
    make -j1
  fi
  make DESTDIR="$LFS" install
  sed '/RTLDLIST=/s@/usr@@g' -i "$LFS/usr/bin/ldd"

  # LFS toolchain sanity checks: ensure the target loader, startup objects,
  # headers, linker search path, and libc all come from the LFS sysroot.
  echo 'int main(){}' | "$LFS_TGT-gcc" -x c - -v -Wl,--verbose &> "$SOURCES/dummy.log"
  "$LFS_TGT-readelf" -l a.out | grep -Fq '/lib64/ld-linux-x86-64.so.2'
  grep -Fq "$LFS/usr/include" "$SOURCES/dummy.log"
  grep -Fq "attempt to open $LFS/usr/lib/libc.so.6 succeeded" "$SOURCES/dummy.log"
  grep -Fq 'found' "$SOURCES/dummy.log"
  grep -Fq "$LFS/usr/lib/ld-linux-x86-64.so.2" "$SOURCES/dummy.log"
  rm -f a.out "$SOURCES/dummy.log"
  cd "$SOURCES"
  rm -rf glibc-2.44
}

build_libstdcxx() {
  extract_package gcc-16.2.0.tar.xz gcc-16.2.0
  mkdir -v build
  cd build
  ../libstdc++-v3/configure \
    --host="$LFS_TGT" \
    --build="$(../config.guess)" \
    CXX="$LFS_TGT-gcc" \
    --prefix=/usr \
    --disable-multilib \
    --disable-nls \
    --disable-libstdcxx-pch \
    --with-gxx-include-dir="/tools/$LFS_TGT/include/c++/16.2.0"
  make
  make DESTDIR="$LFS" install
  rm -v "$LFS"/usr/lib/libstdc++{,exp,fs}.la "$LFS/usr/lib/libsupc++.la"
  cd "$SOURCES"
  rm -rf gcc-16.2.0
}

build_m4() {
  extract_package m4-1.4.21.tar.xz m4-1.4.21
  mkdir -p "$LFS/usr/share"
  cat > "$LFS/usr/share/config.site" <<'CONFIG_SITE'
ac_cv_func_posix_spawn_file_actions_addchdir=yes
ac_cv_func_posix_spawn_file_actions_addfchdir=yes
CONFIG_SITE
  ./configure --prefix=/usr --host="$LFS_TGT" --build="$(build-aux/config.guess)"
  make
  make DESTDIR="$LFS" install
  cd "$SOURCES"
  rm -rf m4-1.4.21
}

build_ncurses() {
  extract_package ncurses-6.6.tar.gz ncurses-6.6
  mkdir build
  pushd build
  ../configure --prefix="$LFS/tools" AWK=gawk
  make -C include
  make -C progs tic
  install -v -m755 progs/tic "$LFS/tools/bin"
  popd
  ./configure --prefix=/usr \
    --host="$LFS_TGT" \
    --build="$(./config.guess)" \
    --mandir=/usr/share/man \
    --with-manpage-format=normal \
    --with-shared \
    --without-normal \
    --with-cxx-shared \
    --without-debug \
    --without-ada \
    --disable-stripping \
    AWK=gawk
  make
  make DESTDIR="$LFS" install
  ln -sfv libncursesw.so "$LFS/usr/lib/libncurses.so"
  sed -e 's/^#if.*XOPEN.*$/#if 1/' -i "$LFS/usr/include/curses.h"
  cd "$SOURCES"
  rm -rf ncurses-6.6
}

build_bash() {
  extract_package bash-5.3.tar.gz bash-5.3
  ./configure --prefix=/usr \
    --build="$(sh support/config.guess)" \
    --host="$LFS_TGT" \
    --without-bash-malloc \
    --docdir=/usr/share/doc/bash-5.3
  make
  make DESTDIR="$LFS" install
  ln -sfv bash "$LFS/bin/sh"
  cd "$SOURCES"
  rm -rf bash-5.3
}

build_coreutils() {
  extract_package coreutils-9.11.tar.xz coreutils-9.11
  ./configure --prefix=/usr \
    --host="$LFS_TGT" \
    --build="$(build-aux/config.guess)" \
    --enable-install-program=hostname
  make
  make DESTDIR="$LFS" install
  mv -fv "$LFS/usr/bin/chroot" "$LFS/usr/sbin/chroot"
  mkdir -pv "$LFS/usr/share/man/man8"
  mv -fv "$LFS/usr/share/man/man1/chroot.1" "$LFS/usr/share/man/man8/chroot.8"
  sed -i 's/"1"/"8"/' "$LFS/usr/share/man/man8/chroot.8"
  cd "$SOURCES"
  rm -rf coreutils-9.11
}

build_diffutils() {
  extract_package diffutils-3.12.tar.xz diffutils-3.12
  ./configure --prefix=/usr \
    --host="$LFS_TGT" \
    gl_cv_func_strcasecmp_works=yes \
    --build="$(./build-aux/config.guess)"
  make
  make DESTDIR="$LFS" install
  cd "$SOURCES"
  rm -rf diffutils-3.12
}

build_file() {
  extract_package file-5.48.tar.gz file-5.48
  mkdir build
  pushd build
  ../configure --disable-bzlib --disable-libseccomp --disable-xzlib --disable-zlib
  make
  popd
  ./configure --prefix=/usr --host="$LFS_TGT" --build="$(./config.guess)"
  make FILE_COMPILE="$(pwd)/build/src/file"
  make DESTDIR="$LFS" install
  rm -v "$LFS/usr/lib/libmagic.la"
  cd "$SOURCES"
  rm -rf file-5.48
}

build_findutils() {
  extract_package findutils-4.11.0.tar.xz findutils-4.11.0
  ./configure --prefix=/usr \
    --localstatedir=/var/lib/locate \
    --host="$LFS_TGT" \
    --build="$(build-aux/config.guess)"
  make
  make DESTDIR="$LFS" install
  cd "$SOURCES"
  rm -rf findutils-4.11.0
}

build_gawk() {
  extract_package gawk-5.4.1.tar.xz gawk-5.4.1
  sed -i 's/extras//' Makefile.in
  ./configure --prefix=/usr --host="$LFS_TGT" --build="$(build-aux/config.guess)"
  make
  make DESTDIR="$LFS" install
  cd "$SOURCES"
  rm -rf gawk-5.4.1
}

build_grep() {
  extract_package grep-3.12.tar.xz grep-3.12
  ./configure --prefix=/usr --host="$LFS_TGT" --build="$(./build-aux/config.guess)"
  make
  make DESTDIR="$LFS" install
  cd "$SOURCES"
  rm -rf grep-3.12
}

build_gzip() {
  extract_package gzip-1.14.tar.xz gzip-1.14
  ./configure --prefix=/usr --host="$LFS_TGT"
  make
  make DESTDIR="$LFS" install
  cd "$SOURCES"
  rm -rf gzip-1.14
}

build_make() {
  extract_package make-4.4.1.tar.gz make-4.4.1
  ./configure --prefix=/usr --host="$LFS_TGT" --build="$(build-aux/config.guess)"
  make
  make DESTDIR="$LFS" install
  cd "$SOURCES"
  rm -rf make-4.4.1
}

build_patch() {
  extract_package patch-2.8.tar.xz patch-2.8
  ./configure --prefix=/usr --host="$LFS_TGT" --build="$(build-aux/config.guess)"
  make
  make DESTDIR="$LFS" install
  cd "$SOURCES"
  rm -rf patch-2.8
}

build_sed() {
  extract_package sed-4.10.tar.xz sed-4.10
  ./configure --prefix=/usr --host="$LFS_TGT" --build="$(./build-aux/config.guess)"
  make
  make DESTDIR="$LFS" install
  cd "$SOURCES"
  rm -rf sed-4.10
}

build_tar() {
  extract_package tar-1.35.tar.xz tar-1.35
  ./configure --prefix=/usr --host="$LFS_TGT" --build="$(build-aux/config.guess)"
  make
  make DESTDIR="$LFS" install
  cd "$SOURCES"
  rm -rf tar-1.35
}

build_xz() {
  extract_package xz-5.8.3.tar.xz xz-5.8.3
  ./configure --prefix=/usr \
    --host="$LFS_TGT" \
    --build="$(build-aux/config.guess)" \
    --disable-static \
    --docdir=/usr/share/doc/xz-5.8.3
  make
  make DESTDIR="$LFS" install
  rm -v "$LFS/usr/lib/liblzma.la"
  cd "$SOURCES"
  rm -rf xz-5.8.3
}

build_binutils_pass2() {
  extract_package binutils-2.47.tar.xz binutils-2.47
  sed '6031s/$add_dir//' -i ltmain.sh
  mkdir -v build
  cd build
  ../configure \
    --prefix=/usr \
    --build="$(../config.guess)" \
    --host="$LFS_TGT" \
    --disable-nls \
    --enable-shared \
    --enable-gprofng=no \
    --disable-werror \
    --enable-64-bit-bfd \
    --enable-new-dtags \
    --enable-default-hash-style=gnu
  make
  make DESTDIR="$LFS" install
  rm -f "$LFS"/usr/lib/lib{bfd,ctf,ctf-nobfd,opcodes,sframe}.{a,la}
  cd "$SOURCES"
  rm -rf binutils-2.47
}

build_gcc_pass2() {
  extract_package gcc-16.2.0.tar.xz gcc-16.2.0
  tar -xf mpfr-4.2.2.tar.xz
  mv -v mpfr-4.2.2 mpfr
  tar -xf gmp-6.3.0.tar.xz
  mv -v gmp-6.3.0 gmp
  tar -xf mpc-1.4.1.tar.xz
  mv -v mpc-1.4.1 mpc
  sed -e '/m64=/s/lib64/lib/' -i.orig gcc/config/i386/t-linux64
  mkdir -v build
  cd build
  ../configure \
    --build="$(../config.guess)" \
    --host="$LFS_TGT" \
    --target="$LFS_TGT" \
    --prefix=/usr \
    --with-build-sysroot="$LFS" \
    --enable-default-pie \
    --enable-default-ssp \
    --disable-fixincludes \
    --disable-nls \
    --disable-multilib \
    --disable-libatomic \
    --disable-libgomp \
    --disable-libquadmath \
    --disable-libsanitizer \
    --disable-libssp \
    --disable-libvtv \
    --enable-languages=c,c++ \
    CXX_FOR_TARGET="$LFS_TGT-gcc -nostdinc++" \
    LDFLAGS_FOR_TARGET="-L$PWD/$LFS_TGT/libgcc" \
    target_configargs=gcc_cv_target_thread_file=posix
  make
  make DESTDIR="$LFS" install
  ln -sfv gcc "$LFS/usr/bin/cc"
  cd "$SOURCES"
  rm -rf gcc-16.2.0
}

chapter5() {
  require_sources \
    binutils-2.47.tar.xz gcc-16.2.0.tar.xz mpfr-4.2.2.tar.xz \
    gmp-6.3.0.tar.xz mpc-1.4.1.tar.xz linux-7.1.8.tar.xz \
    glibc-2.44.tar.xz glibc-fhs-1.patch glibc-2.44-upstream_fixes-1.patch
  run_step ch5-binutils-pass1 'Binutils 2.47 pass 1' build_binutils_pass1
  run_step ch5-gcc-pass1 'GCC 16.2.0 pass 1' build_gcc_pass1
  run_step ch5-linux-headers 'Linux 7.1.8 API headers' build_linux_headers
  run_step ch5-glibc 'Glibc 2.44 and toolchain sanity checks' build_glibc
  run_step ch5-libstdcxx 'Libstdc++ from GCC 16.2.0' build_libstdcxx
  [[ -x "$LFS/tools/bin/$LFS_TGT-gcc" ]] || fail 'Chapter 5 did not produce the cross GCC compiler.'
  [[ -f "$LFS/usr/lib/libc.so.6" ]] || fail 'Chapter 5 did not install target Glibc.'
  info 'Chapter 5 completed. Chapter 6 can now be started.'
}

chapter6() {
  [[ -x "$LFS/tools/bin/$LFS_TGT-gcc" ]] || fail 'Chapter 5 cross GCC is missing. Run ./setup.sh build-chapter5 first.'
  [[ -f "$LFS/usr/lib/libc.so.6" ]] || fail 'Chapter 5 target Glibc is missing. Run ./setup.sh build-chapter5 first.'
  require_sources \
    m4-1.4.21.tar.xz ncurses-6.6.tar.gz bash-5.3.tar.gz coreutils-9.11.tar.xz \
    diffutils-3.12.tar.xz file-5.48.tar.gz findutils-4.11.0.tar.xz \
    gawk-5.4.1.tar.xz grep-3.12.tar.xz gzip-1.14.tar.xz make-4.4.1.tar.gz \
    patch-2.8.tar.xz sed-4.10.tar.xz tar-1.35.tar.xz xz-5.8.3.tar.xz \
    binutils-2.47.tar.xz gcc-16.2.0.tar.xz mpfr-4.2.2.tar.xz gmp-6.3.0.tar.xz mpc-1.4.1.tar.xz
  run_step ch6-m4 'M4 1.4.21' build_m4
  run_step ch6-ncurses 'Ncurses 6.6' build_ncurses
  run_step ch6-bash 'Bash 5.3' build_bash
  run_step ch6-coreutils 'Coreutils 9.11' build_coreutils
  run_step ch6-diffutils 'Diffutils 3.12' build_diffutils
  run_step ch6-file 'File 5.48' build_file
  run_step ch6-findutils 'Findutils 4.11.0' build_findutils
  run_step ch6-gawk 'Gawk 5.4.1' build_gawk
  run_step ch6-grep 'Grep 3.12' build_grep
  run_step ch6-gzip 'Gzip 1.14' build_gzip
  run_step ch6-make 'Make 4.4.1' build_make
  run_step ch6-patch 'Patch 2.8' build_patch
  run_step ch6-sed 'Sed 4.10' build_sed
  run_step ch6-tar 'Tar 1.35' build_tar
  run_step ch6-xz 'Xz 5.8.3' build_xz
  run_step ch6-binutils-pass2 'Binutils 2.47 pass 2' build_binutils_pass2
  run_step ch6-gcc-pass2 'GCC 16.2.0 pass 2' build_gcc_pass2
  [[ -x "$LFS/usr/bin/env" ]] || fail 'Coreutils did not install /usr/bin/env.'
  [[ -x "$LFS/usr/bin/bash" ]] || fail 'Bash did not install /usr/bin/bash.'
  [[ -f "$LFS/usr/lib/libc.so.6" ]] || fail 'Target Glibc is missing.'
  [[ -x "$LFS/usr/bin/$LFS_TGT-gcc" || -x "$LFS/usr/bin/gcc" ]] || fail 'GCC pass 2 did not install the target compiler.'
  info 'Chapter 6 completed. The temporary tools are ready for the Chapter 7 transition.'
}

info "Starting $STAGE as $(id -un); LFS=$LFS; target=$LFS_TGT; jobs=$JOBS"
case "$STAGE" in
  chapter5) chapter5 ;;
  chapter6) chapter6 ;;
esac
info "Build log: $LOG_FILE"

FT_LINUX_STAGE_WORKER
  chmod 0755 "$state/build-lfs-stage.sh"
  cat > "$state/build-lfs-chapter8.py" <<'FT_LINUX_CHAPTER8_GENERATOR'
#!/usr/bin/env python3
"""Generate a resumable Chapter 8 runner from the official LFS 13.1-systemd HTML book.

Only DocBook userinput blocks from the Chapter 8 package pages are extracted.
The generated script is executed inside the already-built LFS chroot as root.
"""
from __future__ import annotations

import html
import re
import subprocess
import sys
import urllib.parse
import urllib.request
from html.parser import HTMLParser
from pathlib import Path

BASE = "https://www.linuxfromscratch.org/lfs/view/13.1-systemd/chapter08/"
CACHE = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("/tmp/ft-linux-lfs-ch8")
OUTPUT = Path(sys.argv[2]) if len(sys.argv) > 2 else Path("/tmp/ft-linux-chapter8.generated.sh")

class PageParser(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.links: list[tuple[str, str]] = []
        self._href: str | None = None
        self._link_text: list[str] = []
        self.blocks: list[str] = []
        self._userinput_depth = 0
        self._div_userinput_stack: list[bool] = []
        self._pre_depth = 0
        self._capture: list[str] | None = None

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        classes = attrs.get("class", "").split()
        if tag == "a" and attrs.get("href"):
            self._href = attrs["href"]
            self._link_text = []
        if tag == "div":
            is_userinput = "userinput" in classes
            self._div_userinput_stack.append(is_userinput)
            if is_userinput:
                self._userinput_depth += 1
        if tag == "pre" and (self._userinput_depth or "userinput" in classes):
            self._pre_depth += 1
            if self._capture is None:
                self._capture = []

    def handle_endtag(self, tag):
        if tag == "a" and self._href is not None:
            self.links.append((self._href, " ".join("".join(self._link_text).split())))
            self._href = None
            self._link_text = []
        if tag == "pre" and self._pre_depth:
            self._pre_depth -= 1
            if self._pre_depth == 0 and self._capture is not None:
                block = "".join(self._capture).strip()
                if block:
                    self.blocks.append(block)
                self._capture = None
        if tag == "div" and self._div_userinput_stack:
            if self._div_userinput_stack.pop():
                self._userinput_depth -= 1

    def handle_data(self, data):
        if self._href is not None:
            self._link_text.append(data)
        if self._capture is not None and self._pre_depth:
            self._capture.append(data)


def fetch(url: str, dest: Path) -> str:
    if dest.exists() and dest.stat().st_size > 1000:
        return dest.read_text(encoding="utf-8", errors="replace")
    request = urllib.request.Request(url, headers={"User-Agent": "ft_linux-LFS-build/1.0"})
    with urllib.request.urlopen(request, timeout=45) as response:
        raw = response.read()
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_bytes(raw)
    return raw.decode("utf-8", errors="replace")


def safe_name(url: str) -> str:
    name = Path(urllib.parse.urlparse(url).path).name
    if not name or not name.endswith(".html"):
        raise RuntimeError(f"Unexpected Chapter 8 page URL: {url}")
    return re.sub(r"[^A-Za-z0-9_.-]", "_", name)


def main() -> None:
    CACHE.mkdir(parents=True, exist_ok=True)
    index_url = BASE + "chapter08.html"
    index_html = fetch(index_url, CACHE / "chapter08.html")
    index = PageParser(); index.feed(index_html)

    pages: list[tuple[str, str]] = []
    seen = set()
    for href, label in index.links:
        absolute = urllib.parse.urljoin(index_url, href)
        parsed = urllib.parse.urlparse(absolute)
        if parsed.netloc != "www.linuxfromscratch.org":
            continue
        if "/lfs/view/13.1-systemd/chapter08/" not in parsed.path:
            continue
        if not parsed.path.endswith(".html") or parsed.path.endswith("/chapter08.html"):
            continue
        if Path(parsed.path).name in {"introduction.html", "package-management.html"}:
            continue
        if parsed.path not in seen:
            seen.add(parsed.path)
            pages.append((absolute, label or Path(parsed.path).stem))

    # The Chapter 8 table of contents contains more than sixty package sections.
    # Fail closed rather than silently generating an incomplete installation.
    if len(pages) < 60:
        raise RuntimeError(f"Only found {len(pages)} Chapter 8 package pages in the official index; refusing to run an incomplete build.")

    sections: list[tuple[str, str, list[str]]] = []
    for number, (url, label) in enumerate(pages, 1):
        filename = safe_name(url)
        page_html = fetch(url, CACHE / filename)
        parser = PageParser(); parser.feed(page_html)
        if not parser.blocks:
            raise RuntimeError(f"No official userinput command blocks found in {filename}; refusing to generate an incomplete Chapter 8 build.")
        section_id = re.sub(r"[^a-z0-9]+", "_", Path(filename).stem.lower()).strip("_")
        sections.append((section_id, label, parser.blocks))

    lines = [
        "#!/usr/bin/env bash",
        "set -Eeuo pipefail",
        "export PATH=/usr/bin:/usr/sbin",
        "export MAKEFLAGS=\"-j${JOBS:-2}\"",
        "export TESTSUITEFLAGS=\"-j${JOBS:-2}\"",
        "STATE=/var/lib/ft-linux/chapter8.done",
        "mkdir -p /var/lib/ft-linux",
        "touch \"$STATE\"",
        "cd /sources",
        "",
        "run_section() {",
        "  local id=\"$1\" title=\"$2\"",
        "  if grep -Fxq \"$id\" \"$STATE\"; then",
        "    printf '\\n[SKIP] %s (already completed)\\n' \"$title\"",
        "    return 0",
        "  fi",
        "  printf '\\n========== Chapter 8: %s ==========\\n' \"$title\"",
        "  local before after newdirs rc",
        "  before=$(find /sources -mindepth 1 -maxdepth 1 -type d -printf '%f\\n' | sort)",
        "  if ( set -Eeuo pipefail; cd /sources; section_body ); then",
        "    printf '%s\\n' \"$id\" >> \"$STATE\"",
        "  else",
        "    rc=$?",
        "    after=$(find /sources -mindepth 1 -maxdepth 1 -type d -printf '%f\\n' | sort)",
        "    newdirs=$(comm -13 <(printf '%s\\n' \"$before\" | sed '/^[[:space:]]*$/d' | sort -u) <(printf '%s\\n' \"$after\" | sed '/^[[:space:]]*$/d' | sort -u))",
        "    while IFS= read -r d; do [[ -n \"$d\" ]] && rm -rf -- \"/sources/$d\"; done <<< \"$newdirs\"",
        "    return \"$rc\"",
        "  fi",
        "  printf '[DONE] %s\\n' \"$title\"",
        "}",
        "",
    ]
    for section_id, label, blocks in sections:
        lines.append("section_body() {")
        for block in blocks:
            # Keep each official command block intact and separated. The shell
            # evaluates commands in the same section shell, preserving cd/export.
            lines.append(block)
            lines.append("")
        lines.append("}")
        lines.append(f"run_section {section_id!r} {label!r}")
        lines.append("")

    lines.extend([
        "printf '\\nChapter 8 package pages completed.\\n'",
        "printf 'Completion ledger: %s\\n' \"$STATE\"",
    ])
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    generated = "\n".join(lines) + "\n"
    check = subprocess.run(["bash", "-n"], input=generated, text=True, capture_output=True)
    if check.returncode:
        raise RuntimeError(f"Generated Chapter 8 runner failed bash -n: {check.stderr}")
    OUTPUT.write_text(generated, encoding="utf-8")
    OUTPUT.chmod(0o755)
    print(f"Generated {OUTPUT} from {len(sections)} official Chapter 8 pages.")

if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        raise SystemExit(1)

FT_LINUX_CHAPTER8_GENERATOR
  chmod 0644 "$state/build-lfs-chapter8.py"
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
  ensure_embedded_helpers
  chown lfs:lfs "$worker"
  chmod 0755 "$worker"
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

run_chroot_script() {
  need_root
  require_lfs_mount
  [[ -x "$LFS/usr/bin/env" && -x "$LFS/bin/bash" ]] || fail 'Chapter 6 is incomplete; run check-toolchain first.'
  local p
  for p in dev proc sys run; do
    mkdir -p "$LFS/$p"
    mountpoint -q "$LFS/$p" && fail "$LFS/$p is already mounted. Unmount it before retrying."
  done
  cleanup_stage_mounts() { set +e; for p in run sys proc dev; do mountpoint -q "$LFS/$p" && umount -R "$LFS/$p"; done; }
  trap cleanup_stage_mounts EXIT INT TERM
  mount --rbind /dev "$LFS/dev"; mount --make-rslave "$LFS/dev"
  mount -t devpts devpts -o gid=5,mode=0620 "$LFS/dev/pts"
  mount -t proc proc "$LFS/proc"
  mount -t sysfs sysfs "$LFS/sys"
  mount -t tmpfs tmpfs "$LFS/run"
  chroot "$LFS" /usr/bin/env -i HOME=/root TERM="$TERM_LFS" PATH=/usr/bin:/usr/sbin JOBS="$JOBS" \
    MAKEFLAGS="-j$JOBS" TESTSUITEFLAGS="-j$JOBS" /bin/bash --login -s
  cleanup_stage_mounts
  trap - EXIT INT TERM
}

build_chapter7() {
  need_root
  check_arch
  require_lfs_mount
  check_toolchain
  info 'Running Chapter 7 in the LFS chroot. Existing Chapters 5 and 6 are preserved.'
  run_chroot_script <<'CHAPTER7'
set -Eeuo pipefail
cd /sources

# Chapter 7.2: transfer ownership from the temporary host-side lfs account.
chown --from lfs -R root:root /usr /var /etc /tools 2>/dev/null || true
[[ ! -d /lib64 ]] || chown --from lfs -R root:root /lib64 2>/dev/null || true

# Chapter 7.3: virtual kernel filesystems are mounted by the host wrapper.
mkdir -pv /{boot,home,mnt,opt,srv}
mkdir -pv /etc/{opt,sysconfig} /lib/firmware /media/{floppy,cdrom}
mkdir -pv /usr/{,local/}{include,src} /usr/lib/locale /usr/local/{bin,lib,sbin}
mkdir -pv /usr/{,local/}share/{color,dict,doc,info,locale,man,misc,terminfo,zoneinfo}
mkdir -pv /usr/{,local/}share/man/man{1..8}
mkdir -pv /var/{cache,local,log,mail,opt,spool} /var/lib/{color,misc,locate}
ln -snfv /run /var/run
ln -snfv /run/lock /var/lock
install -dv -m 0750 /root
install -dv -m 1777 /tmp /var/tmp
ln -snfv /proc/self/mounts /etc/mtab

if [[ ! -e /etc/passwd ]]; then
cat > /etc/passwd <<'EOF'
root:x:0:0:root:/root:/bin/bash
bin:x:1:1:bin:/dev/null:/usr/bin/false
daemon:x:6:6:Daemon User:/dev/null:/usr/bin/false
messagebus:x:18:18:D-Bus Message Daemon User:/run/dbus:/usr/bin/false
systemd-journal-gateway:x:73:73:systemd Journal Gateway:/:/usr/bin/false
systemd-journal-remote:x:74:74:systemd Journal Remote:/:/usr/bin/false
systemd-journal-upload:x:75:75:systemd Journal Upload:/:/usr/bin/false
systemd-network:x:76:76:systemd Network Management:/:/usr/bin/false
systemd-resolve:x:77:77:systemd Resolver:/:/usr/bin/false
systemd-timesync:x:78:78:systemd Time Synchronization:/:/usr/bin/false
systemd-coredump:x:79:79:systemd Core Dumper:/:/usr/bin/false
uuidd:x:80:80:UUID Generation Daemon User:/dev/null:/usr/bin/false
systemd-oom:x:81:81:systemd Out Of Memory Daemon:/:/usr/bin/false
nobody:x:65534:65534:Unprivileged User:/dev/null:/usr/bin/false
EOF
fi
if [[ ! -e /etc/group ]]; then
cat > /etc/group <<'EOF'
root:x:0:
bin:x:1:daemon
sys:x:2:
kmem:x:3:
tape:x:4:
tty:x:5:
daemon:x:6:
floppy:x:7:
disk:x:8:
lp:x:9:
dialout:x:10:
audio:x:11:
video:x:12:
utmp:x:13:
clock:x:14:
cdrom:x:15:
adm:x:16:
messagebus:x:18:
systemd-journal:x:23:
input:x:24:
mail:x:34:
kvm:x:61:
systemd-journal-gateway:x:73:
systemd-journal-remote:x:74:
systemd-journal-upload:x:75:
systemd-network:x:76:
systemd-resolve:x:77:
systemd-timesync:x:78:
systemd-coredump:x:79:
uuidd:x:80:
systemd-oom:x:81:
wheel:x:97:
users:x:999:
nogroup:x:65534:
EOF
fi
if ! getent passwd tester >/dev/null 2>&1; then
  echo 'tester:x:101:101::/home/tester:/bin/bash' >> /etc/passwd
  echo 'tester:x:101:' >> /etc/group
  install -o 101 -g 101 -d /home/tester
fi
touch /var/log/{btmp,lastlog,faillog,wtmp}
chgrp utmp /var/log/lastlog
chmod 664 /var/log/lastlog
chmod 600 /var/log/btmp

build_pkg() {
  local archive="$1" dir="$2"; shift 2
  [[ -f "/sources/$archive" ]] || { echo "Missing /sources/$archive" >&2; return 1; }
  rm -rf "/sources/$dir"
  tar -xf "/sources/$archive" -C /sources
  cd "/sources/$dir"
  "$@"
  cd /sources
  rm -rf "/sources/$dir"
}

# 7.7 Gettext 1.0: temporary tools only, no full installation.
build_pkg gettext-1.0.tar.xz gettext-1.0 bash -c './configure --disable-shared && make -j"${JOBS:-1}" && cp -v gettext-tools/src/{msgfmt,msgmerge,xgettext} /usr/bin'
# The official source archive may use a versioned top-level directory.
# 7.8 Bison
build_pkg bison-3.8.2.tar.xz bison-3.8.2 bash -c './configure --prefix=/usr --docdir=/usr/share/doc/bison-3.8.2 && make -j"${JOBS:-1}" && make install'
# 7.9 Perl
build_pkg perl-5.44.0.tar.xz perl-5.44.0 bash -c 'sh Configure -des -D prefix=/usr -D vendorprefix=/usr -D useshrplib -D privlib=/usr/lib/perl5/5.44/core_perl -D archlib=/usr/lib/perl5/5.44/core_perl -D sitelib=/usr/lib/perl5/5.44/site_perl -D sitearch=/usr/lib/perl5/5.44/site_perl -D vendorlib=/usr/lib/perl5/5.44/vendor_perl -D vendorarch=/usr/lib/perl5/5.44/vendor_perl && make -j"${JOBS:-1}" && make install'
# 7.10 Zlib
build_pkg zlib-1.3.2.tar.gz zlib-1.3.2 bash -c './configure --prefix=/usr && make -j"${JOBS:-1}" && make install && rm -fv /usr/lib/libz.a'
# 7.11 mpdecimal
build_pkg mpdecimal-4.0.1.tar.gz mpdecimal-4.0.1 bash -c './configure --prefix=/usr --disable-static --docdir=/usr/share/doc/mpdecimal-4.0.1 && make -j"${JOBS:-1}" && make install'
# 7.12 Python (capital P in the archive and directory)
build_pkg Python-3.14.7.tar.xz Python-3.14.7 bash -c './configure --prefix=/usr --enable-shared --without-ensurepip --without-static-libpython && make -j"${JOBS:-1}" && make install'
# 7.13 Texinfo
build_pkg texinfo-7.3.tar.xz texinfo-7.3 bash -c './configure --prefix=/usr && make -j"${JOBS:-1}" && make install'
# 7.14 Util-linux
build_pkg util-linux-2.42.2.tar.xz util-linux-2.42.2 bash -c 'mkdir -pv /var/lib/hwclock && ./configure --libdir=/usr/lib --runstatedir=/run --disable-chfn-chsh --disable-login --disable-nologin --disable-su --disable-setpriv --disable-runuser --disable-pylibmount --disable-static --disable-liblastlog2 --without-python ADJTIME_PATH=/var/lib/hwclock/adjtime --docdir=/usr/share/doc/util-linux-2.42.2 && make -j"${JOBS:-1}" && make install'

rm -rf /usr/share/{info,man,doc}/*
find /usr/{lib,libexec} -name '*.la' -delete 2>/dev/null || true
rm -rf /tools
printf '\nChapter 7 completed. Temporary tools cleaned.\n'
CHAPTER7
  info 'Chapter 7 stage finished.'
}


run_chroot_file() {
  need_root
  require_lfs_mount
  local script="$1" p
  [[ -f "$script" ]] || fail "Missing chroot build script: $script"
  [[ -x "$LFS/usr/bin/env" && -x "$LFS/bin/bash" ]] || fail 'Chapter 6 is incomplete; run check-toolchain first.'
  for p in dev proc sys run; do
    mkdir -p "$LFS/$p"
    mountpoint -q "$LFS/$p" && fail "$LFS/$p is already mounted. Unmount it before retrying."
  done
  cleanup_file_mounts() { set +e; for p in run sys proc dev; do mountpoint -q "$LFS/$p" && umount -R "$LFS/$p"; done; }
  trap cleanup_file_mounts EXIT INT TERM
  mount --rbind /dev "$LFS/dev"; mount --make-rslave "$LFS/dev"
  mount -t devpts devpts -o gid=5,mode=0620 "$LFS/dev/pts"
  mount -t proc proc "$LFS/proc"
  mount -t sysfs sysfs "$LFS/sys"
  mount -t tmpfs tmpfs "$LFS/run"
  chroot "$LFS" /usr/bin/env -i HOME=/root TERM="$TERM_LFS" PATH=/usr/bin:/usr/sbin JOBS="$JOBS" \
    MAKEFLAGS="-j$JOBS" TESTSUITEFLAGS="-j$JOBS" /bin/bash --login "$script"
  cleanup_file_mounts
  trap - EXIT INT TERM
}

build_chapter8() {
  need_root
  check_arch
  require_lfs_mount
  [[ -x "$LFS/usr/bin/python3" ]] || fail 'Chapter 7 Python is missing. Complete ./setup.sh build-chapter7 first.'
  [[ -x "$LFS/usr/bin/gettext" || -x "$LFS/usr/bin/msgfmt" ]] || fail 'Chapter 7 Gettext tools are missing. Complete ./setup.sh build-chapter7 first.'
  [[ -f "$LFS/sources/wget-list-systemd" || -f "$LFS/wget-list-systemd" ]] || info 'Source manifest not found locally; Chapter 8 will stop on the first missing archive.'
  ensure_embedded_helpers
  local helper="$LFS/.ft-linux-build-state/build-lfs-chapter8.py"
  need_cmd python3
  local cache="$LFS/var/cache/ft-linux/chapter8-book"
  local generated="$LFS/root/.ft-linux-chapter8.generated.sh"
  mkdir -p "$cache" "$LFS/root"
  info 'Extracting the official LFS 13.1-systemd Chapter 8 command blocks and validating the generated runner.'
  python3 "$helper" "$cache" "$generated"
  chmod 0700 "$generated"
  info 'Starting resumable Chapter 8 build inside the LFS chroot. Existing Chapter 5-7 work is preserved.'
  info 'Completed package pages are recorded in /var/lib/ft-linux/chapter8.done inside the target system.'
  run_chroot_file /root/.ft-linux-chapter8.generated.sh
  info 'Chapter 8 package pages completed. Run ./setup.sh check-final before finalization.'
}

check_final() {
  need_root
  require_lfs_mount
  local missing=0 p
  for p in "$LFS/etc/passwd" "$LFS/etc/group" "$LFS/usr/bin/bash" "$LFS/usr/bin/env" "$LFS/usr/bin/systemctl" "$LFS/usr/lib/systemd/systemd" "$LFS/usr/src" "$LFS/sources/linux-$KVER.tar.xz"; do
    if [[ -e "$p" ]]; then printf 'OK   %s\n' "$p"; else printf 'MISS %s\n' "$p"; missing=1; fi
  done
  [[ -x "$LFS/usr/sbin/grub-install" || -x "$LFS/usr/bin/grub-install" ]] && echo 'OK   GRUB installer' || { echo 'MISS GRUB installer (Chapter 8 package 8.65)'; missing=1; }
  [[ $missing -eq 0 ]] || fail 'The final Chapter 8 system is not complete. Run ./setup.sh build-chapter8 and resolve any package failures first.'
  info 'Final-system preflight passed.'
}

chapter9_config() {
  need_root
  check_arch
  require_lfs_mount
  check_final
  mountpoint -q "$LFS/boot" || fail "$LFS/boot is not mounted. Run ./setup.sh mount first."
  local disk="$DISK_DEVICE"; [[ -b "$disk" ]] || fail "Target disk missing: $disk"
  partition_nodes "$disk"
  [[ "$(findmnt -no SOURCE "$LFS")" == "$ROOT_PART" ]] || fail "$LFS is not mounted from expected root partition $ROOT_PART."
  [[ "$(findmnt -no SOURCE "$LFS/boot")" == "$BOOT_PART" ]] || fail "$LFS/boot is not mounted from expected boot partition $BOOT_PART."
  local root_uuid boot_uuid swap_uuid
  root_uuid="$(blkid -s UUID -o value "$ROOT_PART")"
  boot_uuid="$(blkid -s UUID -o value "$BOOT_PART")"
  swap_uuid="$(blkid -s UUID -o value "$SWAP_PART")"
  [[ -n "$root_uuid" && -n "$boot_uuid" && -n "$swap_uuid" ]] || fail 'Could not read partition UUIDs.'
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
  if command -v systemctl >/dev/null 2>&1; then
    systemctl --root="$LFS" enable systemd-networkd.service systemd-resolved.service >/dev/null
  fi
  install -d -m 0755 "$LFS/var/lib/ft-linux"
  touch "$LFS/var/lib/ft-linux/chapter9.done"
  info 'Chapter 9 configuration completed. Chapter 10 can now build the kernel and install GRUB.'
}

chapter10_install() {
  need_root
  check_arch
  require_lfs_mount
  [[ -f "$LFS/var/lib/ft-linux/chapter9.done" ]] || fail 'Run ./setup.sh build-chapter9 before Chapter 10.'
  check_final
  mountpoint -q "$LFS/boot" || fail "$LFS/boot is not mounted. Run ./setup.sh mount first."
  local disk="$DISK_DEVICE"; [[ -b "$disk" ]] || fail "Target disk missing: $disk"
  partition_nodes "$disk"
  [[ "$(findmnt -no SOURCE "$LFS")" == "$ROOT_PART" ]] || fail "$LFS is not mounted from expected root partition $ROOT_PART."
  [[ "$(findmnt -no SOURCE "$LFS/boot")" == "$BOOT_PART" ]] || fail "$LFS/boot is not mounted from expected boot partition $BOOT_PART."
  local root_src parent root_partuuid boot_uuid
  root_src="$(findmnt -no SOURCE / | sed 's/\[.*$//')"
  if [[ -b "$root_src" ]]; then
    while read -r parent; do [[ "$parent" != "$disk" ]] || fail 'Refusing to install GRUB on the host system disk.'; done < <(lsblk -s -nrpo NAME "$root_src")
  fi
  root_partuuid="$(blkid -s PARTUUID -o value "$ROOT_PART")"
  boot_uuid="$(blkid -s UUID -o value "$BOOT_PART")"
  [[ -n "$root_partuuid" && -n "$boot_uuid" ]] || fail 'Could not read root PARTUUID or boot UUID.'
  local vfs=(dev proc sys run) p
  for p in "${vfs[@]}"; do mkdir -p "$LFS/$p"; mountpoint -q "$LFS/$p" && fail "$LFS/$p is already mounted."; done
  cleanup_ch10_mounts() { set +e; for p in run sys proc dev; do mountpoint -q "$LFS/$p" && umount -R "$LFS/$p"; done; }
  trap cleanup_ch10_mounts EXIT INT TERM
  mount --rbind /dev "$LFS/dev"; mount --make-rslave "$LFS/dev"
  mount -t proc proc "$LFS/proc"
  mount --rbind /sys "$LFS/sys"; mount --make-rslave "$LFS/sys"
  mount -t tmpfs tmpfs "$LFS/run"
  info 'Chapter 10: building the kernel and installing GRUB inside the target LFS system.'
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
  cleanup_ch10_mounts
  trap - EXIT INT TERM
  touch "$LFS/var/lib/ft-linux/chapter10.done"
  info 'Chapter 10 completed: kernel, GRUB and permanent login installed.'
  printf 'Final login: %s\nTarget disk: %s\nBoot mode: Legacy BIOS (VirtualBox EFI must be OFF)\n' "$LOGIN" "$disk"
}

finalize() {
  chapter9_config
  chapter10_install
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
  build-chapter7) build_chapter7 ;;
  build-chapter8) build_chapter8 ;;
  build-chapter9) chapter9_config ;;
  build-chapter10) chapter10_install ;;
  chroot) enter_chroot ;;
  check-final) check_final ;;
  finalize) finalize ;;
  *) usage >&2; fail "Unknown command: $cmd" ;;
esac
