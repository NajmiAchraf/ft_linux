#!/usr/bin/env bash
set -Eeuo pipefail

# ==============================================================================
# Configuration (override via environment variables before running)
# ==============================================================================
export LOGIN="${LOGIN:-anajmi}"
export LFS="${LFS:-/lfs}"
export LFS_VERSION="${LFS_VERSION:-13.1}"
export KVER="${KVER:-7.1.8}"
export DISK_DEVICE="${DISK_DEVICE:-/dev/sdb}"

# Support /dev/nvme*n*p1 vs /dev/sdX1 or /dev/vdb1
if [[ "$DISK_DEVICE" =~ nvme|mmcblk|loop ]]; then
  _PSEP="p"
else
  _PSEP=""
fi
export BOOT_PART="${BOOT_PART:-${DISK_DEVICE}${_PSEP}1}"
export SWAP_PART="${SWAP_PART:-${DISK_DEVICE}${_PSEP}2}"
export ROOT_PART="${ROOT_PART:-${DISK_DEVICE}${_PSEP}3}"

export LFS_TGT="${LFS_TGT:-$(uname -m)-lfs-linux-gnu}"
export JOBS="${JOBS:-$(nproc)}"
export MAKEFLAGS="${MAKEFLAGS:--j${JOBS}}"
export TESTSUITEFLAGS="${TESTSUITEFLAGS:--j${JOBS}}"
export MENUCONFIG="${MENUCONFIG:-0}"

STATE_DIR="${STATE_DIR:-${PWD}/.lfs_state}"
LOG_DIR="${LOG_DIR:-${PWD}/logs}"
LFS_ARCHIVE="${LFS_ARCHIVE:-${PWD}/lfs-final-system-${LFS_VERSION}.tar.xz}"
DISK_MNT="/mnt/ft_linux_target"

mkdir -p "$STATE_DIR" "$LOG_DIR"

# ==============================================================================
# Helpers & Traps
# ==============================================================================
log()  { printf '\n[%s] ==> %s\n' "$(date '+%H:%M:%S')" "$*"; }
warn() { printf '[%s] WARN: %s\n' "$(date '+%H:%M:%S')" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "$(date '+%H:%M:%S')" "$*" >&2; exit 1; }

require_root() {
  [[ "${EUID:-$(id -u)}" -eq 0 ]] || die "This step requires root privileges."
}

validate_login() {
  [[ "$LOGIN" =~ ^[a-z_][a-z0-9_-]*$ ]] || die "Invalid LOGIN='$LOGIN' (must be lowercase Linux username)."
}

mark_done() {
  touch "${STATE_DIR}/$1.done"
}

is_done() {
  [[ -f "${STATE_DIR}/$1.done" ]]
}

reset_step() {
  local step="$1"
  rm -f "${STATE_DIR}/${step}.done"
  log "Cleared state marker for '$step'."
}

mount_vfs() {
  require_root
  mkdir -pv "$LFS"/{dev,proc,sys,run}
  mountpoint -q "$LFS/dev"     || mount -v --bind /dev "$LFS/dev"
  mountpoint -q "$LFS/dev/pts" || mount -vt devpts devpts -o gid=5,mode=0620 "$LFS/dev/pts"
  mountpoint -q "$LFS/proc"    || mount -vt proc proc "$LFS/proc"
  mountpoint -q "$LFS/sys"     || mount -vt sysfs sysfs "$LFS/sys"
  mountpoint -q "$LFS/run"     || mount -vt tmpfs tmpfs "$LFS/run"

  if [ -h "$LFS/dev/shm" ]; then
    install -v -d -m 1777 "$LFS$(realpath /dev/shm)"
  else
    mountpoint -q "$LFS/dev/shm" || mount -vt tmpfs -o nosuid,nodev tmpfs "$LFS/dev/shm"
  fi
}

umount_vfs() {
  set +e
  mountpoint -q "$LFS/dev/shm" && umount -l "$LFS/dev/shm"
  mountpoint -q "$LFS/dev/pts" && umount -l "$LFS/dev/pts"
  for d in sys proc run dev; do
    mountpoint -q "$LFS/$d" && umount -l "$LFS/$d"
  done
  set -e
}

cleanup_all_mounts() {
  set +e
  if mountpoint -q "$DISK_MNT/boot"; then
    umount -l "$DISK_MNT/boot"
  fi
  if mountpoint -q "$DISK_MNT"; then
    umount -l "$DISK_MNT"
  fi
  umount_vfs
  set -e
}

run_in_chroot() {
  mount_vfs
  chroot "$LFS" /usr/bin/env -i \
    HOME=/root \
    TERM="${TERM:-linux}" \
    PS1='(lfs chroot) \u:\w\$ ' \
    PATH=/usr/bin:/usr/sbin \
    LOGIN="$LOGIN" \
    KVER="$KVER" \
    LFS_VERSION="$LFS_VERSION" \
    MAKEFLAGS="-j${JOBS}" \
    TESTSUITEFLAGS="-j${JOBS}" \
    /bin/bash --login "$@"
}

# ==============================================================================
# Chapter 2: Host Preparation
# ==============================================================================
step_host_prep() {
  require_root
  log "Chapter 2: Preparing Host System"

  apt-get update
  apt-get install -y --no-install-recommends \
    binutils coreutils bison gcc gawk make g++ patch python3 \
    texinfo xz-utils diffutils findutils grep gzip wget vim \
    ca-certificates fdisk e2fsprogs util-linux tar

  if [[ "$(readlink -f /bin/sh || true)" != "/bin/bash" ]]; then
    ln -sfv /bin/bash /bin/sh
  fi

  if [[ -f ./version-check.sh ]]; then
    bash ./version-check.sh || warn "version-check.sh reported a warning; review output above."
  fi

  uname -a
  mark_done "host-prep"
}

# ==============================================================================
# Chapter 3: Sources & Patches
# ==============================================================================
step_sources() {
  require_root
  log "Chapter 3: Downloading & Verifying LFS ${LFS_VERSION}-systemd Sources"

  mkdir -pv "$LFS" "$LFS/sources"
  chmod -v a+wt "$LFS/sources"

  local workdir
  workdir="$(mktemp -d)"
  pushd "$workdir" >/dev/null

  wget -c "https://www.linuxfromscratch.org/lfs/view/${LFS_VERSION}-systemd/wget-list-systemd"
  wget -c "https://www.linuxfromscratch.org/lfs/view/${LFS_VERSION}-systemd/md5sums"
  wget --input-file=wget-list-systemd --continue --directory-prefix="$LFS/sources"

  cp -f md5sums "$LFS/sources/md5sums"
  pushd "$LFS/sources" >/dev/null
    md5sum -c md5sums
  popd >/dev/null

  popd >/dev/null
  rm -rf "$workdir"
  mark_done "sources"
}

# ==============================================================================
# Chapter 4: Layout, lfs User & Environment
# ==============================================================================
step_prepare_lfs() {
  require_root
  log "Chapter 4: Preparing LFS Directory Tree & 'lfs' User Environment"

  mkdir -pv "$LFS"/{etc,var} "$LFS"/usr/{bin,lib,sbin}
  for i in bin lib sbin; do
    [[ -L "$LFS/$i" ]] || ln -sv "usr/$i" "$LFS/$i"
  done

  case "$(uname -m)" in
    x86_64) mkdir -pv "$LFS/lib64" ;;
  esac

  mkdir -pv "$LFS/tools" "$LFS/usr/share"

  getent group lfs >/dev/null || groupadd lfs
  if ! id -u lfs >/dev/null 2>&1; then
    useradd -s /bin/bash -g lfs -m -k /dev/null lfs
  fi

  chown -v lfs "$LFS"/{usr{,/*},var,etc,tools}
  case "$(uname -m)" in
    x86_64) chown -v lfs "$LFS/lib64" ;;
  esac

  cat > /home/lfs/.bash_profile << "EOF"
exec env -i HOME=$HOME TERM=$TERM PS1='\u:\w\$ ' /bin/bash
EOF

  cat > /home/lfs/.bashrc << EOF
set +h
umask 022
LFS=${LFS}
LC_ALL=POSIX
LFS_TGT=\$(uname -m)-lfs-linux-gnu
PATH=/usr/bin
if [ ! -L /bin ]; then PATH=/bin:\$PATH; fi
PATH=\$LFS/tools/bin:\$PATH
CONFIG_SITE=\$LFS/usr/share/config.site
export LFS LC_ALL LFS_TGT PATH CONFIG_SITE
export MAKEFLAGS=-j${JOBS}
export LFS_VERSION=${LFS_VERSION}
EOF

  chown -R lfs:lfs /home/lfs
  mark_done "prepare-lfs"
}

# ==============================================================================
# Chapter 5: Cross-Toolchain (runs as user 'lfs')
# ==============================================================================
step_ch5() {
  require_root
  log "Chapter 5: Cross-Toolchain (running as user 'lfs')"

  su - lfs -c '
set -Eeuo pipefail
source ~/.bashrc
cd "$LFS/sources"

run_pkg() {
  local tarball="$1"
  local body="$2"
  local src_dir
  rm -rf /tmp/lfs_build && mkdir -p /tmp/lfs_build
  tar -xf "$LFS/sources/$tarball" -C /tmp/lfs_build
  src_dir="$(find /tmp/lfs_build -mindepth 1 -maxdepth 1 -type d | head -n1)"
  [[ -n "$src_dir" ]] || { echo "Failed to extract $tarball"; exit 1; }
  (
    cd "$src_dir"
    eval "$body"
  )
  rm -rf /tmp/lfs_build
}

# 5.2 Binutils - Pass 1
run_pkg "binutils-"*.tar.xz '\''
  mkdir -v build && cd build
  ../configure --prefix=$LFS/tools \
               --with-sysroot=$LFS \
               --target=$LFS_TGT \
               --disable-nls \
               --enable-gprofng=no \
               --disable-werror \
               --enable-default-hash-style=gnu
  make
  make install
'\''

# 5.3 GCC - Pass 1 (adjust --with-glibc-version if needed for your book)
run_pkg "gcc-"*.tar.xz '\''
  tar -xf "$LFS/sources/"mpfr-*.tar.xz -C . && mv -v mpfr-* mpfr
  tar -xf "$LFS/sources/"gmp-*.tar.xz  -C . && mv -v gmp-*  gmp
  tar -xf "$LFS/sources/"mpc-*.tar.gz  -C . && mv -v mpc-*  mpc

  case $(uname -m) in
    x86_64)
      sed -e '\''/m64=/s/lib64/lib/'\'' -i.orig gcc/config/i386/t-linux64
    ;;
  esac

  mkdir -v build && cd build
  ../configure --target=$LFS_TGT \
               --prefix=$LFS/tools \
               --with-glibc-version=2.44 \
               --with-sysroot=$LFS \
               --with-newlib \
               --without-headers \
               --enable-default-pie \
               --enable-default-ssp \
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

  cd ..
  cat gcc/limitx.h gcc/glimits.h gcc/limity.h > \
    `dirname $($LFS_TGT-gcc -print-libgcc-file-name)`/include/limits.h
'\''

# 5.4 Linux API Headers
run_pkg "linux-"*.tar.xz '\''
  make mrproper
  make headers
  find usr/include -type f ! -name '\''*.h'\'' -delete
  cp -rv usr/include $LFS/usr
'\''

# 5.5 Glibc
run_pkg "glibc-"*.tar.xz '\''
  case $(uname -m) in
    i?86)   ln -sfv ld-linux.so.2 $LFS/lib/ld-lsb.so.3 ;;
    x86_64) ln -sfv ../lib/ld-linux-x86-64.so.2 $LFS/lib64
            ln -sfv ../lib/ld-linux-x86-64.so.2 $LFS/lib64/ld-lsb-x86-64.so.3 ;;
  esac

  patch -Np1 -i "$LFS/sources/"glibc-*-fhs-1.patch

  mkdir -v build && cd build
  echo "rootsbindir=/usr/sbin" > configparms
  ../configure --prefix=/usr \
               --host=$LFS_TGT \
               --build=$(../scripts/config.guess) \
               --enable-kernel=5.4 \
               --with-headers=$LFS/usr/include \
               --disable-nscd \
               libc_cv_slibdir=/usr/lib
  make
  make DESTDIR=$LFS install

  sed '\''/RTLDLIST=/s@/usr@@g'\'' -i $LFS/usr/bin/ldd

  echo "int main(){}" | $LFS_TGT-gcc -xc -
  readelf -l a.out | grep ld-linux
  rm -v a.out
'\''

# 5.6 Libstdc++ from GCC (verify GCC version directory path in /usr/include/c++/)
run_pkg "gcc-"*.tar.xz '\''
  mkdir -v build && cd build
  ../libstdc++-v3/configure --host=$LFS_TGT \
                            --build=$(../config.guess) \
                            --prefix=/usr \
                            --disable-multilib \
                            --disable-nls \
                            --disable-libstdcxx-pch \
                            --with-gxx-include-dir=/tools/$LFS_TGT/include/c++/16.2.0
  make
  make DESTDIR=$LFS install
  rm -v $LFS/usr/lib/lib{stdc++{,exp,fs},supc++}.la
'\''
'
  mark_done "ch5"
}

# ==============================================================================
# Chapter 6: Temporary Tools (runs as user 'lfs')
# ==============================================================================
step_ch6() {
  require_root
  log "Chapter 6: Cross-Compiling Temporary Tools (running as user 'lfs')"

  su - lfs -c '
set -Eeuo pipefail
source ~/.bashrc
cd "$LFS/sources"

run_pkg() {
  local tarball="$1"
  local body="$2"
  local src_dir
  rm -rf /tmp/lfs_build && mkdir -p /tmp/lfs_build
  tar -xf "$LFS/sources/$tarball" -C /tmp/lfs_build
  src_dir="$(find /tmp/lfs_build -mindepth 1 -maxdepth 1 -type d | head -n1)"
  [[ -n "$src_dir" ]] || { echo "Failed to extract $tarball"; exit 1; }
  (
    cd "$src_dir"
    eval "$body"
  )
  rm -rf /tmp/lfs_build
}

# 6.2 M4
run_pkg "m4-"*.tar.xz '\''
  ./configure --prefix=/usr --host=$LFS_TGT --build=$(build-aux/config.guess)
  make && make DESTDIR=$LFS install
'\''

# 6.3 Ncurses
run_pkg "ncurses-"*.tar.gz '\''
  mkdir -v build
  pushd build
    ../configure --prefix=$LFS/tools --host=$LFS_TGT --build=$(../config.guess) --mandir=/usr/share/man --with-manpage-format=normal --with-shared --without-normal --with-cxx-shared --without-debug --without-ada --disable-stripping
    make && make install
  popd

  ./configure --prefix=/usr --host=$LFS_TGT --build=$(./config.guess) --mandir=/usr/share/man --with-shared --without-normal --with-cxx-shared --without-debug --without-ada --disable-stripping --enable-widec
  make
  make DESTDIR=$LFS TIC_PATH=$(pwd)/build/progs/tic install
  ln -sv libncursesw.so $LFS/usr/lib/libncurses.so
  sed -e '\''s/^#if.*XOPEN.*$/#if 1/'\'' -i $LFS/usr/include/curses.h
'\''

# 6.4 Bash
run_pkg "bash-"*.tar.gz '\''
  ./configure --prefix=/usr --build=$(sh support/config.guess) --host=$LFS_TGT --without-bash-malloc
  make && make DESTDIR=$LFS install
  ln -sv bash $LFS/bin/sh
'\''

# 6.5 Coreutils
run_pkg "coreutils-"*.tar.xz '\''
  ./configure --prefix=/usr --host=$LFS_TGT --build=$(build-aux/config.guess) --enable-install-program=hostname --without-selinux
  make && make DESTDIR=$LFS install
  mv -v $LFS/usr/bin/chroot $LFS/usr/sbin
  mkdir -pv $LFS/usr/share/man/man8
  mv -v $LFS/usr/share/man/man1/chroot.1 $LFS/usr/share/man/man8/chroot.8
  sed -i '\''s/"1"/"8"/'\'' $LFS/usr/share/man/man8/chroot.8
'\''

# 6.6 Diffutils
run_pkg "diffutils-"*.tar.xz '\''
  ./configure --prefix=/usr --host=$LFS_TGT gl_cv_func_strcasecmp_works=yes --build=$(./build-aux/config.guess)
  make && make DESTDIR=$LFS install
'\''

# 6.7 File
run_pkg "file-"*.tar.gz '\''
  mkdir -v build
  pushd build
    ../configure --disable-bzlib --disable-libseccomp --disable-xzlib --disable-zlib
    make
  popd
  ./configure --prefix=/usr --host=$LFS_TGT --build=$(./config.guess)
  make FILE_COMPILE=$(pwd)/build/src/file
  make DESTDIR=$LFS install
  rm -v $LFS/usr/lib/libmagic.la
'\''

# 6.8 Findutils
run_pkg "findutils-"*.tar.xz '\''
  ./configure --prefix=/usr --localstatedir=/var/lib/locate --host=$LFS_TGT --build=$(build-aux/config.guess)
  make && make DESTDIR=$LFS install
'\''

# 6.9 Gawk
run_pkg "gawk-"*.tar.xz '\''
  sed -i '\''s/extras//'\'' Makefile.in
  ./configure --prefix=/usr --host=$LFS_TGT --build=$(build-aux/config.guess)
  make && make DESTDIR=$LFS install
'\''

# 6.10 Grep
run_pkg "grep-"*.tar.xz '\''
  ./configure --prefix=/usr --host=$LFS_TGT --build=$(./config.guess)
  make && make DESTDIR=$LFS install
'\''

# 6.11 Gzip
run_pkg "gzip-"*.tar.xz '\''
  ./configure --prefix=/usr --host=$LFS_TGT
  make && make DESTDIR=$LFS install
'\''

# 6.12 Make
run_pkg "make-"*.tar.gz '\''
  ./configure --prefix=/usr --without-guile --host=$LFS_TGT --build=$(build-aux/config.guess)
  make && make DESTDIR=$LFS install
'\''

# 6.13 Patch
run_pkg "patch-"*.tar.xz '\''
  ./configure --prefix=/usr --host=$LFS_TGT --build=$(build-aux/config.guess)
  make && make DESTDIR=$LFS install
'\''

# 6.14 Sed
run_pkg "sed-"*.tar.xz '\''
  ./configure --prefix=/usr --host=$LFS_TGT --build=$(./config.guess)
  make && make DESTDIR=$LFS install
'\''

# 6.15 Tar
run_pkg "tar-"*.tar.xz '\''
  ./configure --prefix=/usr --host=$LFS_TGT --build=$(build-aux/config.guess)
  make && make DESTDIR=$LFS install
'\''

# 6.16 Xz
run_pkg "xz-"*.tar.xz '\''
  ./configure --prefix=/usr --host=$LFS_TGT --build=$(build-aux/config.guess) --disable-static --docdir=/usr/share/doc/xz
  make && make DESTDIR=$LFS install
  rm -v $LFS/usr/lib/liblzma.la
'\''

# 6.17 Binutils - Pass 2
run_pkg "binutils-"*.tar.xz '\''
  sed '\''6009s/$add_dir//'\'' -i ltmain.sh
  mkdir -v build && cd build
  ../configure --prefix=/usr \
               --build=$(../config.guess) \
               --host=$LFS_TGT \
               --disable-nls \
               --enable-shared \
               --enable-gprofng=no \
               --disable-werror \
               --enable-64-bit-bfd \
               --enable-default-hash-style=gnu
  make && make DESTDIR=$LFS install
  rm -v $LFS/usr/lib/lib{bfd,ctf,ctf-nobfd,gprofng,opcodes,sframe}.la
'\''

# 6.18 GCC - Pass 2
run_pkg "gcc-"*.tar.xz '\''
  tar -xf "$LFS/sources/"mpfr-*.tar.xz -C . && mv -v mpfr-* mpfr
  tar -xf "$LFS/sources/"gmp-*.tar.xz  -C . && mv -v gmp-*  gmp
  tar -xf "$LFS/sources/"mpc-*.tar.gz  -C . && mv -v mpc-*  mpc

  case $(uname -m) in
    x86_64)
      sed -e '\''/m64=/s/lib64/lib/'\'' -i.orig gcc/config/i386/t-linux64
    ;;
  esac

  sed '\''/thread_header =/s/@.*@/posix/'\'' -i libgcc/Makefile.in libstdc++-v3/include/Makefile.in

  mkdir -v build && cd build
  ../configure --build=$(../config.guess) \
               --host=$LFS_TGT \
               --target=$LFS_TGT \
               LDFLAGS_FOR_TARGET=-L$PWD/$LFS_TGT/libgcc \
               --prefix=/usr \
               --with-build-sysroot=$LFS \
               --enable-default-pie \
               --enable-default-ssp \
               --disable-nls \
               --disable-multilib \
               --disable-libatomic \
               --disable-libgomp \
               --disable-libquadmath \
               --disable-libssp \
               --disable-libvtv \
               --enable-languages=c,c++
  make && make DESTDIR=$LFS install
  ln -sv gcc $LFS/usr/bin/cc
'\''
'
  mark_done "ch6"
}

# ==============================================================================
# Chapter 7.2-7.3: Ownership & Virtual Kernel Filesystems
# ==============================================================================
step_ch7_prep() {
  require_root
  log "Chapter 7.2-7.3: Changing Ownership to root & Mounting Virtual FS"

  chown --from lfs -R root:root "$LFS"/{usr,var,etc,tools}
  case "$(uname -m)" in
    x86_64) chown --from lfs -R root:root "$LFS/lib64" ;;
  esac

  mount_vfs
  mark_done "ch7-prep"
}

# ==============================================================================
# Chapter 7.4-7.15: Chroot Skeleton, Temp Tools & Cleanup
# ==============================================================================
step_ch7_chroot() {
  require_root
  log "Chapter 7.4-7.15: Entering Chroot, Creating Layout & Temp Tools"

  trap umount_vfs EXIT

  run_in_chroot << "EOF"
set -Eeuo pipefail

mkdir -pv /{boot,home,mnt,opt,srv}
mkdir -pv /etc/{opt,sysconfig}
mkdir -pv /lib/firmware
mkdir -pv /media/{floppy,cdrom}
mkdir -pv /usr/{,local/}{include,src}
mkdir -pv /usr/lib/locale
mkdir -pv /usr/local/{bin,lib,sbin}
mkdir -pv /usr/{,local/}share/{color,dict,doc,info,locale,man}
mkdir -pv /usr/{,local/}share/{misc,terminfo,zoneinfo}
mkdir -pv /usr/{,local/}share/man/man{1..8}
mkdir -pv /var/{cache,local,log,mail,opt,spool}
mkdir -pv /var/lib/{color,misc,locate}

ln -sfv /run /var/run
ln -sfv /run/lock /var/lock

install -dv -m 0750 /root
install -dv -m 1777 /tmp /var/tmp
ln -sfv /proc/self/mounts /etc/mtab

cat > /etc/hosts << HOSTSEOF
127.0.0.1  localhost $(hostname)
::1        localhost
HOSTSEOF

cat > /etc/passwd << "PASSWDEOF"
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
PASSWDEOF

cat > /etc/group << "GROUPEOF"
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
GROUPEOF

if ! id -u tester >/dev/null 2>&1; then
  echo "tester:x:101:101::/home/tester:/bin/bash" >> /etc/passwd
  echo "tester:x:101:" >> /etc/group
  install -o tester -d /home/tester
fi

touch /var/log/{btmp,lastlog,faillog,wtmp}
chgrp -v utmp /var/log/lastlog
chmod -v 664  /var/log/lastlog
chmod -v 600  /var/log/btmp

# Add Ch. 7.7-7.14 temporary tools (gettext, bison, perl, zlib, mpdecimal,
# python, texinfo, util-linux) and Ch. 7.15 cleanup from your LFS 13.1 book.
EOF

  umount_vfs
  trap - EXIT
  mark_done "ch7-chroot"
}

# ==============================================================================
# Chapter 8: Basic System Software (Chroot)
# ==============================================================================
step_ch8() {
  require_root
  log "Chapter 8: Installing Basic System Software in Chroot"

  trap umount_vfs EXIT
  run_in_chroot << "EOF"
set -Eeuo pipefail
cd /sources

run_pkg() {
  local tarball="$1"
  local body="$2"
  local src_dir
  rm -rf /tmp/lfs_ch8 && mkdir -p /tmp/lfs_ch8
  tar -xf "/sources/$tarball" -C /tmp/lfs_ch8
  src_dir="$(find /tmp/lfs_ch8 -mindepth 1 -maxdepth 1 -type d | head -n1)"
  [[ -n "$src_dir" ]] || { echo "Failed to extract $tarball"; exit 1; }
  (
    cd "$src_dir"
    eval "$body"
  )
  rm -rf /tmp/lfs_ch8
}

# Early Chapter 8 packages — add remaining LFS 13.1-systemd Ch. 8 packages in order
run_pkg "iana-etc-"*.tar.gz '\''
  cp -v services protocols /etc
'\''

run_pkg "zlib-"*.tar.gz '\''
  ./configure --prefix=/usr
  make && make install
  rm -fv /usr/lib/libz.a
'\''

run_pkg "bzip2-"*.tar.gz '\''
  patch -Np1 -i /sources/bzip2-*-install_docs-1.patch
  sed -i '\''s@\(ln -s -f \)$(PREFIX)/bin/@\1@'\'' Makefile
  sed -i "s@(PREFIX)/man@(PREFIX)/share/man@g" Makefile
  make -f Makefile-libbz2_so && make clean
  make && make PREFIX=/usr install
  cp -av libbz2.so.* /usr/lib
  ln -sv libbz2.so.1.0.8 /usr/lib/libbz2.so
  cp -v bzip2-shared /usr/bin/bzip2
  for i in /usr/bin/{bunzip2,bzcat,bzip2}; do
    ln -sfv bzip2 ${i/bzip2/bunzip2}; ln -sfv bzip2 ${i/bzip2/bzcat}
  done 2>/dev/null || true
  rm -fv /usr/lib/libbz2.a
'\''

run_pkg "xz-"*.tar.xz '\''
  ./configure --prefix=/usr --disable-static --docdir=/usr/share/doc/xz
  make && make install
'\''

run_pkg "lz4-"*.tar.gz '\''
  make BUILD_STATIC=no PREFIX=/usr
  make BUILD_STATIC=no PREFIX=/usr install
'\''

run_pkg "zstd-"*.tar.gz '\''
  make prefix=/usr
  make prefix=/usr install
  rm -v /usr/lib/libzstd.a
'\''

# Remove temporary test user 'tester' once Chapter 8 test suites complete
if id -u tester >/dev/null 2>&1; then
  userdel -r tester
fi
EOF

  umount_vfs
  trap - EXIT
  mark_done "ch8"
}

# ==============================================================================
# Chapter 9: System Configuration (Chroot)
# ==============================================================================
step_ch9_config() {
  require_root
  validate_login
  log "Chapter 9: System Configuration for LOGIN='${LOGIN}'"

  trap umount_vfs EXIT
  run_in_chroot << EOF
set -Eeuo pipefail

mkdir -pv /etc/systemd/network
cat > /etc/systemd/network/10-net-dhcp.network << "NETEOF"
[Match]
Name=en* eth*

[Network]
DHCP=yes
NETEOF

systemctl enable systemd-networkd || true
systemctl enable systemd-resolved || true
ln -sfv /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf

echo "${LOGIN}" > /etc/hostname

cat > /etc/hosts << "HOSTSEOF"
127.0.0.1  localhost
127.0.1.1  ${LOGIN}
::1        localhost ip6-localhost ip6-loopback
ff02::1    ip6-allnodes
ff02::2    ip6-allrouters
HOSTSEOF

cat > /etc/locale.conf << "LOCEOF"
LANG=en_US.UTF-8
LOCEOF

mkdir -pv /etc/systemd/system/getty@tty1.service.d
cat > /etc/systemd/system/getty@tty1.service.d/noclear.conf << "TTYEOF"
[Service]
TTYVTDisallocate=no
TTYEOF

cat > /etc/shells << "SHELLSEOF"
/bin/sh
/bin/bash
SHELLSEOF

systemctl mask tmp.mount || true
EOF

  umount_vfs
  trap - EXIT
  mark_done "ch9-config"
}

# ==============================================================================
# Chapter 10: Install LFS to Target Disk, Kernel, GRUB & Accounts
# ==============================================================================
step_ch10_disk() {
  require_root
  validate_login
  log "Chapter 10: Installing LFS (${LOGIN}-linux, kernel ${KVER}) onto ${DISK_DEVICE}"

  [[ -d "$LFS/usr" && -d "$LFS/etc" ]] || die "$LFS does not contain a built LFS tree."
  [[ -f "$LFS/sources/linux-${KVER}.tar.xz" ]] || die "Missing $LFS/sources/linux-${KVER}.tar.xz."
  [[ -b "$DISK_DEVICE" ]] || die "$DISK_DEVICE is not a block device."
  [[ -b "$BOOT_PART" && -b "$SWAP_PART" && -b "$ROOT_PART" ]] ||
    die "Missing partitions: BOOT_PART=$BOOT_PART SWAP_PART=$SWAP_PART ROOT_PART=$ROOT_PART."

  local disk_name part
  disk_name="${DISK_DEVICE##*/}"
  for part in "$BOOT_PART" "$SWAP_PART" "$ROOT_PART"; do
    [[ "$(lsblk -dnro PKNAME "$part" 2>/dev/null || true)" == "$disk_name" ]] ||
      die "$part does not belong to $DISK_DEVICE."
    ! findmnt -rn -S "$part" >/dev/null ||
      die "$part is already mounted; unmount it before running ch10-disk."
  done

  [[ "$(lsblk -dnro PTTYPE "$DISK_DEVICE" 2>/dev/null || true)" == "dos" ]] ||
    die "$DISK_DEVICE must use a DOS/MBR partition table for i386-pc GRUB."
  [[ "$(blkid -o value -s TYPE "$BOOT_PART" 2>/dev/null || true)" == "ext4" ]] ||
    die "$BOOT_PART must be formatted as ext4."
  [[ "$(blkid -o value -s TYPE "$ROOT_PART" 2>/dev/null || true)" == "ext4" ]] ||
    die "$ROOT_PART must be formatted as ext4."
  [[ "$(blkid -o value -s TYPE "$SWAP_PART" 2>/dev/null || true)" == "swap" ]] ||
    die "$SWAP_PART must be initialized as swap."

  umount_vfs
  ! mountpoint -q "$LFS" || die "$LFS is a mountpoint; keep $LFS as your build directory and target mount at $DISK_MNT."

  LFS_ARCHIVE="$(realpath -m "$LFS_ARCHIVE")"
  case "$LFS_ARCHIVE" in
    "$LFS"/*|"$DISK_MNT"/*)
      die "LFS_ARCHIVE must not reside inside $LFS or $DISK_MNT."
      ;;
  esac
  mkdir -p "$(dirname "$LFS_ARCHIVE")"

  log "Archiving completed LFS tree (excluding ./sources and ./tmp/*) -> $LFS_ARCHIVE"
  rm -f "$LFS_ARCHIVE"
  tar --exclude='./sources' --exclude='./tmp/*' -cJpf "$LFS_ARCHIVE" -C "$LFS" .

  trap cleanup_all_mounts EXIT

  mkdir -p "$DISK_MNT"
  mount "$ROOT_PART" "$DISK_MNT"

  local unexpected
  unexpected="$(find "$DISK_MNT" -mindepth 1 -maxdepth 1 ! -name lost+found -print -quit)"
  [[ -z "$unexpected" ]] || die "$DISK_MNT ($ROOT_PART) is not empty (found: $unexpected)."

  log "Extracting LFS archive onto $ROOT_PART"
  tar -xJpf "$LFS_ARCHIVE" -C "$DISK_MNT"

  mkdir -p "$DISK_MNT/boot"
  mount "$BOOT_PART" "$DISK_MNT/boot"

  if [[ -f "$LFS/sources/linux-${KVER}.tar.xz" ]]; then
    mkdir -p "$DISK_MNT/sources"
    cp -f "$LFS/sources/linux-${KVER}.tar.xz" "$DISK_MNT/sources/"
  fi

  local root_uuid boot_uuid swap_uuid root_partuuid
  root_uuid="$(blkid -s UUID -o value "$ROOT_PART")"
  boot_uuid="$(blkid -s UUID -o value "$BOOT_PART")"
  swap_uuid="$(blkid -s UUID -o value "$SWAP_PART")"
  root_partuuid="$(blkid -s PARTUUID -o value "$ROOT_PART")"

  [[ -n "$root_uuid" && -n "$boot_uuid" && -n "$swap_uuid" && -n "$root_partuuid" ]] ||
    die "Failed to read UUID/PARTUUID values from target partitions."

  cat > "$DISK_MNT/etc/fstab" << EOF
# file system    mount-point  type    options   dump  fsck order
UUID=${root_uuid}  /            ext4    defaults  1     1
UUID=${boot_uuid}  /boot        ext4    defaults  1     2
UUID=${swap_uuid}  swap         swap    pri=1     0     0
EOF

  mkdir -p "$DISK_MNT"/{dev,proc,sys,run,boot/grub}
  mount --rbind /dev "$DISK_MNT/dev"
  mount --make-rslave "$DISK_MNT/dev"
  mount -t proc proc "$DISK_MNT/proc"
  mount --rbind /sys "$DISK_MNT/sys"
  mount --make-rslave "$DISK_MNT/sys"
  mount -t tmpfs tmpfs "$DISK_MNT/run"

  chroot "$DISK_MNT" /usr/bin/env -i \
    HOME=/root \
    TERM="${TERM:-linux}" \
    PATH=/usr/bin:/usr/sbin \
    LOGIN="$LOGIN" \
    KVER="$KVER" \
    DISK_DEVICE="$DISK_DEVICE" \
    ROOT_PARTUUID="$root_partuuid" \
    BOOT_UUID="$boot_uuid" \
    JOBS="$JOBS" \
    MENUCONFIG="$MENUCONFIG" \
    /bin/bash --login -c '
set -Eeuo pipefail

mkdir -p /usr/src
rm -rf "/usr/src/kernel-$KVER" "/usr/src/linux-$KVER"
tar -xf "/sources/linux-$KVER.tar.xz" -C /usr/src
mv "/usr/src/linux-$KVER" "/usr/src/kernel-$KVER"

cd "/usr/src/kernel-$KVER"
make mrproper
make defconfig
scripts/config --disable LOCALVERSION_AUTO
scripts/config --set-str LOCALVERSION "-$LOGIN"
scripts/config --enable DEVTMPFS
scripts/config --enable DEVTMPFS_MOUNT
scripts/config --enable ATA
scripts/config --enable SCSI
scripts/config --enable BLK_DEV_SD
scripts/config --enable SATA_AHCI
scripts/config --enable EXT4_FS
scripts/config --enable E1000
scripts/config --enable E1000E
make olddefconfig

if [[ "$MENUCONFIG" == "1" ]]; then
  make menuconfig
  scripts/config --disable LOCALVERSION_AUTO
  scripts/config --set-str LOCALVERSION "-$LOGIN"
  make olddefconfig
fi

make -j"$JOBS"
make modules_install

install -Dm0644 arch/x86/boot/bzImage "/boot/vmlinuz-$KVER-$LOGIN"
install -Dm0644 System.map "/boot/System.map-$KVER-$LOGIN"
install -Dm0644 .config "/boot/config-$KVER-$LOGIN"

cat > /etc/os-release << OSREL
NAME="$LOGIN-linux"
VERSION="1.0"
ID=${LOGIN}linux
PRETTY_NAME="$LOGIN-linux 1.0"
OSREL

mkdir -p /boot/grub
cat > /boot/grub/grub.cfg << GRUB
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
if getent passwd tester >/dev/null 2>&1; then
  userdel --remove tester || true
fi
if ! getent group "$LOGIN" >/dev/null 2>&1; then
  groupadd "$LOGIN"
fi
if ! id "$LOGIN" >/dev/null 2>&1; then
  useradd --create-home --gid "$LOGIN" --shell /bin/bash \
    --groups wheel,audio,video,input "$LOGIN"
fi

if [[ -t 0 && -t 1 ]]; then
  printf "Set password for LFS user %s:\n" "$LOGIN"
  passwd "$LOGIN"
  printf "Set password for LFS root:\n"
  passwd root
else
  echo "Non-interactive shell: set passwords manually inside target system or run chroot passwd."
fi
'

  cleanup_all_mounts
  trap - EXIT
  mark_done "ch10-disk"
  log "Chapter 10 completed for $DISK_DEVICE (user: $LOGIN, kernel: $KVER-$LOGIN)."
}

# ==============================================================================
# CLI / Status / Reset
# ==============================================================================
show_status() {
  echo "LOGIN=$LOGIN | LFS=$LFS | LFS_VERSION=$LFS_VERSION | KVER=$KVER | DISK_DEVICE=$DISK_DEVICE"
  echo "BOOT_PART=$BOOT_PART | SWAP_PART=$SWAP_PART | ROOT_PART=$ROOT_PART | JOBS=$JOBS"
  echo "--- Completed steps ---"
  ls -1 "$STATE_DIR" 2>/dev/null | sed 's/\.done$//' || echo "(none)"
  echo "--- Active mounts ---"
  grep -E "($LFS|$DISK_MNT)" /proc/self/mounts || echo "(none)"
}

show_help() {
  cat << EOF
Usage: $0 <command> [args]

Commands:
  all           Run all stages end-to-end
  host-prep     Ch. 2 host packages & checks
  sources       Ch. 3 download & verify sources
  prepare-lfs   Ch. 4 directories, lfs user & ~/.bashrc
  ch5           Ch. 5 cross-toolchain (as 'lfs')
  ch6           Ch. 6 temporary tools (as 'lfs')
  ch7-prep      Ch. 7.2-7.3 ownership & virtual kernel filesystems
  ch7-chroot    Ch. 7.4-7.15 chroot skeleton & temp tools
  ch8           Ch. 8 basic system software
  ch9-config    Ch. 9 network, hostname, hosts, locale, tty, shells
  ch10-disk     Ch. 10 archive, install to target disk, kernel, GRUB, users
  mount-vfs     Mount LFS virtual kernel filesystems
  umount-vfs    Unmount LFS & target disk filesystems
  retry <step>  Clear marker for <step> and re-run it
  status        Show config, completed steps, and active mounts
  help          Show this message
EOF
}

main() {
  local cmd="${1:-help}"
  case "$cmd" in
    all)
      for s in host-prep sources prepare-lfs ch5 ch6 ch7-prep ch7-chroot ch8 ch9-config ch10-disk; do
        is_done "$s" && log "Skipping '$s' (already marked done)" || "$0" "$s"
      done
      ;;
    host-prep)    step_host_prep 2>&1 | tee -a "$LOG_DIR/host-prep.log" ;;
    sources)      step_sources 2>&1 | tee -a "$LOG_DIR/sources.log" ;;
    prepare-lfs)  step_prepare_lfs 2>&1 | tee -a "$LOG_DIR/prepare-lfs.log" ;;
    ch5)          step_ch5 2>&1 | tee -a "$LOG_DIR/ch5.log" ;;
    ch6)          step_ch6 2>&1 | tee -a "$LOG_DIR/ch6.log" ;;
    ch7-prep)     step_ch7_prep 2>&1 | tee -a "$LOG_DIR/ch7-prep.log" ;;
    ch7-chroot)   step_ch7_chroot 2>&1 | tee -a "$LOG_DIR/ch7-chroot.log" ;;
    ch8)          step_ch8 2>&1 | tee -a "$LOG_DIR/ch8.log" ;;
    ch9-config)   step_ch9_config 2>&1 | tee -a "$LOG_DIR/ch9-config.log" ;;
    ch10-disk)    step_ch10_disk 2>&1 | tee -a "$LOG_DIR/ch10-disk.log" ;;
    mount-vfs)    mount_vfs ;;
    umount-vfs)   cleanup_all_mounts ;;
    retry)
      [[ -n "${2:-}" ]] || die "Usage: $0 retry <step>"
      reset_step "$2"
      "$0" "$2"
      ;;
    status)       show_status ;;
    help|-h|--help) show_help ;;
    *)            die "Unknown command '$cmd'. Run '$0 help'." ;;
  esac
}

main "$@"