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
  tar -xf ../mpfr-4.2.2.tar.xz
  mv -v mpfr-4.2.2 mpfr
  tar -xf ../gmp-6.3.0.tar.xz
  mv -v gmp-6.3.0 gmp
  tar -xf ../mpc-1.4.1.tar.xz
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
  tar -xf ../mpfr-4.2.2.tar.xz
  mv -v mpfr-4.2.2 mpfr
  tar -xf ../gmp-6.3.0.tar.xz
  mv -v gmp-6.3.0 gmp
  tar -xf ../mpc-1.4.1.tar.xz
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
