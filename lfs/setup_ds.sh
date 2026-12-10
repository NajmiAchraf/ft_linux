#!/bin/bash
# LFS 13.1-systemd — complete build script
# Requires: sdb already partitioned as sdb1=/boot sdb2=swap sdb3=root
set -e

export LFS=/lfs
export LFS_VERSION=13.1
export LOGIN=anajmi
export KVER=7.1.8
export LFS_TGT=$(uname -m)-lfs-linux-gnu
export MAKEFLAGS="-j$(nproc)"

# =====================================================================
# Chapter 2. Preparing the Host System
# =====================================================================
apt update
apt install -y binutils=2.44-3 coreutils bison gcc gawk make g++ patch \
               python3 texinfo xz-utils diffutils findutils grep gzip \
               wget vim
ln -sf /bin/bash /bin/sh
bash version-check.sh || true
uname -a

# =====================================================================
# Chapter 3. Packages and Patches
# =====================================================================
mkdir -p $LFS/sources
chmod a+wt $LFS/sources
cd $LFS/sources
wget https://www.linuxfromscratch.org/lfs/view/${LFS_VERSION}-systemd/wget-list-systemd
wget https://www.linuxfromscratch.org/lfs/view/${LFS_VERSION}-systemd/md5sums
wget --input-file=wget-list-systemd --continue --directory-prefix=$LFS/sources
md5sum -c md5sums
rm -f md5sums wget-list-systemd

# =====================================================================
# Chapter 4. Final Preparations
# =====================================================================
mkdir -pv $LFS/{etc,var} $LFS/usr/{bin,lib,sbin}
for i in bin lib sbin; do ln -sv usr/$i $LFS/$i; done
case $(uname -m) in x86_64) mkdir -pv $LFS/lib64 ;; esac
mkdir -pv $LFS/tools

# 4.3 — transient builder (NO password; deleted at end)
groupadd -f lfs
useradd -s /bin/bash -g lfs -m -k /dev/null lfs 2>/dev/null || true
chown -v lfs $LFS/{usr{,/*},var,etc,tools}
case $(uname -m) in x86_64) chown -v lfs $LFS/lib64 ;; esac

# 4.4 — environment for the lfs builder
cat > /home/lfs/.bash_profile << "EOF"
exec env -i HOME=$HOME TERM=$TERM PS1='\u:\w\$ ' /bin/bash
EOF
cat > /home/lfs/.bashrc << "EOF"
set +h
umask 022
LFS=/lfs
LC_ALL=POSIX
LFS_TGT=$(uname -m)-lfs-linux-gnu
PATH=/usr/bin
if [ ! -L /bin ]; then PATH=/bin:$PATH; fi
PATH=$LFS/tools/bin:$PATH
CONFIG_SITE=$LFS/usr/share/config.site
export LFS LC_ALL LFS_TGT PATH CONFIG_SITE
export MAKEFLAGS=-j8
export LFS_VERSION=13.1
EOF
chown lfs:lfs /home/lfs/.bash_profile /home/lfs/.bashrc

# =====================================================================
# Chapter 5. Cross Toolchain (run as lfs)
# =====================================================================
su - lfs << 'LFS_EOF'
set -e
cd $LFS/sources

# --- Binutils pass 1 ---
tar -xf binutils-2.47.tar.xz
cd binutils-2.47 && mkdir build && cd build
../configure --prefix=$LFS/tools --with-sysroot=$LFS --target=$LFS_TGT \
             --disable-nls --enable-gprofng=no --disable-werror \
             --enable-new-dtags --enable-default-hash-style=gnu
make && make install
cd ../.. && rm -rf binutils-2.47

# --- GCC pass 1 ---
tar -xf gcc-16.2.0.tar.xz && cd gcc-16.2.0
tar -xf ../mpfr-4.2.2.tar.xz && mv mpfr-4.2.2 mpfr
tar -xf ../gmp-6.3.0.tar.xz  && mv gmp-6.3.0 gmp
tar -xf ../mpc-1.4.1.tar.xz  && mv mpc-1.4.1 mpc
case $(uname -m) in
  x86_64) sed -e '/m64=/s/lib64/lib/' -i.orig gcc/config/i386/t-linux64 ;;
esac
mkdir build && cd build
../configure --target=$LFS_TGT --prefix=$LFS/tools \
             --with-glibc-version=2.44 --with-sysroot=$LFS --with-newlib \
             --without-headers --enable-default-pie --enable-default-ssp \
             --disable-fixincludes --disable-nls --disable-shared \
             --disable-multilib --disable-threads --disable-libatomic \
             --disable-libgomp --disable-libquadmath --disable-libssp \
             --disable-libvtv --disable-libstdcxx --enable-languages=c,c++
make && make install
cat ../gcc/{limitx,glimits,limity}.h > \
    $($LFS_TGT-gcc -print-file-name=include)/limits.h
cd ../.. && rm -rf gcc-16.2.0

# --- Linux API headers ---
tar -xf linux-7.1.8.tar.xz && cd linux-7.1.8
make mrproper
make headers
find usr/include -type f ! -name '*.h' -delete
cp -rv usr/include $LFS/usr
cd .. && rm -rf linux-7.1.8

# --- Glibc ---
case $(uname -m) in
  x86_64) ln -sfv ../lib/ld-linux-x86-64.so.2 $LFS/lib64
          ln -sfv ../lib/ld-linux-x86-64.so.2 $LFS/lib64/ld-lsb-x86-64.so.3 ;;
esac
tar -xf glibc-2.44.tar.xz && cd glibc-2.44
patch -Np1 -i ../glibc-fhs-1.patch
patch -Np1 -i ../glibc-2.44-upstream_fixes-1.patch
mkdir build && cd build
echo "rootsbindir=/usr/sbin" > configparms
../configure --prefix=/usr --host=$LFS_TGT --build=$(../scripts/config.guess) \
             --disable-nscd libc_cv_slibdir=/usr/lib --enable-kernel=5.10
make && make DESTDIR=$LFS install
sed '/RTLDLIST=/s@/usr@@g' -i $LFS/usr/bin/ldd
cd ../.. && rm -rf glibc-2.44

# --- Libstdc++ ---
tar -xf gcc-16.2.0.tar.xz && cd gcc-16.2.0
mkdir build && cd build
../libstdc++-v3/configure --host=$LFS_TGT --build=$(../config.guess) \
    CXX=$LFS_TGT-gcc --prefix=/usr --disable-multilib --disable-nls \
    --disable-libstdcxx-pch \
    --with-gxx-include-dir=/tools/$LFS_TGT/include/c++/16.2.0
make && make DESTDIR=$LFS install
rm -v $LFS/usr/lib/lib{stdc++{,exp,fs},supc++}.la
cd ../.. && rm -rf gcc-16.2.0
LFS_EOF

# =====================================================================
# Chapter 6. Cross Compiling Temporary Tools (run as lfs)
# =====================================================================
su - lfs << 'LFS_EOF'
set -e
cd $LFS/sources

cat > $LFS/usr/share/config.site << EOF
ac_cv_func_posix_spawn_file_actions_addchdir=yes
ac_cv_func_posix_spawn_file_actions_addfchdir=yes
EOF

build() {  # build <tarball> <srcdir> <extra-configure-args>
  local tb=$1 dir=$2; shift 2
  tar -xf $tb; cd $dir
  ./configure --prefix=/usr --host=$LFS_TGT --build=$(build-aux/config.guess) "$@"
  make && make DESTDIR=$LFS install
  cd .. && rm -rf $dir
}

# M4
build m4-1.4.21.tar.xz m4-1.4.21

# Ncurses (host tic first)
tar -xf ncurses-6.6.tar.xz && cd ncurses-6.6
mkdir build && pushd build
  ../configure --prefix=$LFS/tools AWK=gawk
  make -C include && make -C progs tic
  install progs/tic $LFS/tools/bin
popd
./configure --prefix=/usr --host=$LFS_TGT --build=$(./config.guess) \
            --mandir=/usr/share/man --with-manpage-format=normal \
            --with-shared --without-normal --with-cxx-shared \
            --without-debug --without-ada --disable-stripping AWK=gawk
make && make DESTDIR=$LFS install
ln -sv libncursesw.so $LFS/usr/lib/libncurses.so
sed -e 's/^#if.*XOPEN.*$/#if 1/' -i $LFS/usr/include/curses.h
cd .. && rm -rf ncurses-6.6

# Bash
build bash-5.3.tar.gz bash-5.3 --without-bash-malloc --docdir=/usr/share/doc/bash-5.3
ln -sv bash $LFS/bin/sh

# Coreutils
build coreutils-9.11.tar.xz coreutils-9.11 --enable-install-program=hostname
mv -v $LFS/usr/bin/chroot $LFS/usr/sbin
mkdir -pv $LFS/usr/share/man/man8
mv -v $LFS/usr/share/man/man1/chroot.1 $LFS/usr/share/man/man8/chroot.8
sed -i 's/"1"/"8"/' $LFS/usr/share/man/man8/chroot.8

build diffutils-3.12.tar.xz diffutils-3.12

# File
tar -xf file-5.48.tar.gz && cd file-5.48
mkdir build && pushd build
  ../configure --disable-bzlib --disable-libseccomp --disable-xzlib --disable-zlib
  make
popd
./configure --prefix=/usr --host=$LFS_TGT --build=$(./config.guess)
make FILE_COMPILE=$(pwd)/build/src/file
make DESTDIR=$LFS install
rm -v $LFS/usr/lib/libmagic.la
cd .. && rm -rf file-5.48

build findutils-4.11.0.tar.xz findutils-4.11.0 --localstatedir=/var/lib/locate
build gawk-5.4.1.tar.xz gawk-5.4.1
build grep-3.12.tar.xz grep-3.12
build gzip-1.14.tar.xz gzip-1.14
build make-4.4.1.tar.gz make-4.4.1
build patch-2.8.tar.xz patch-2.8
build sed-4.10.tar.xz sed-4.10
build tar-1.35.tar.xz tar-1.35
build xz-5.8.3.tar.xz xz-5.8.3 --disable-static --docdir=/usr/share/doc/xz-5.8.3
rm -v $LFS/usr/lib/liblzma.la

# --- Binutils pass 2 ---
tar -xf binutils-2.47.tar.xz && cd binutils-2.47
sed '6031s/$add_dir//' -i ltmain.sh
mkdir build && cd build
../configure --prefix=/usr --build=$(../config.guess) --host=$LFS_TGT \
             --disable-nls --enable-shared --enable-gprofng=no \
             --disable-werror --enable-64-bit-bfd --enable-new-dtags \
             --enable-default-hash-style=gnu
make && make DESTDIR=$LFS install
rm -v $LFS/usr/lib/lib{bfd,ctf,ctf-nobfd,opcodes,sframe}.{a,la}
cd ../.. && rm -rf binutils-2.47

# --- GCC pass 2 ---
tar -xf gcc-16.2.0.tar.xz && cd gcc-16.2.0
tar -xf ../mpfr-4.2.2.tar.xz && mv mpfr-4.2.2 mpfr
tar -xf ../gmp-6.3.0.tar.xz  && mv gmp-6.3.0 gmp
tar -xf ../mpc-1.4.1.tar.xz  && mv mpc-1.4.1 mpc
case $(uname -m) in
  x86_64) sed -e '/m64=/s/lib64/lib/' -i.orig gcc/config/i386/t-linux64 ;;
esac
mkdir build && cd build
../configure --build=$(../config.guess) --host=$LFS_TGT --target=$LFS_TGT \
             --prefix=/usr --with-build-sysroot=$LFS --enable-default-pie \
             --enable-default-ssp --disable-fixincludes --disable-nls \
             --disable-multilib --disable-libatomic --disable-libgomp \
             --disable-libquadmath --disable-libsanitizer --disable-libssp \
             --disable-libvtv --enable-languages=c,c++ \
             CXX_FOR_TARGET="$LFS_TGT-gcc -nostdinc++" \
             LDFLAGS_FOR_TARGET=-L$PWD/$LFS_TGT/libgcc \
             target_configargs=gcc_cv_target_thread_file=posix
make && make DESTDIR=$LFS install
ln -sv gcc $LFS/usr/bin/cc
cd ../.. && rm -rf gcc-16.2.0
LFS_EOF

# =====================================================================
# Chapter 7. Entering Chroot — Temporary Tools (run as root)
# =====================================================================
chown --from lfs -R root:root $LFS/{usr,var,etc,tools}
case $(uname -m) in x86_64) chown --from lfs -R root:root $LFS/lib64 ;; esac

mkdir -pv $LFS/{dev,proc,sys,run}
mount -v --bind /dev $LFS/dev
mount -vt devpts devpts -o gid=5,mode=0620 $LFS/dev/pts
mount -vt proc proc $LFS/proc
mount -vt sysfs sysfs $LFS/sys
mount -vt tmpfs tmpfs $LFS/run
[ -h $LFS/dev/shm ] && install -v -d -m 1777 "$LFS$(realpath /dev/shm)" \
                    || mount -vt tmpfs -o nosuid,nodev tmpfs $LFS/dev/shm

chroot "$LFS" /usr/bin/env -i HOME=/root TERM="$TERM" \
    PS1='(lfs chroot) \u:\w\$ ' PATH=/usr/bin:/usr/sbin \
    MAKEFLAGS="$MAKEFLAGS" TESTSUITEFLAGS="$MAKEFLAGS" \
    /bin/bash --login << 'CHROOT7'
set -e
cd /sources

# 7.5 directory structure
mkdir -pv /{boot,home,mnt,opt,srv}
mkdir -pv /etc/{opt,sysconfig} /lib/firmware
mkdir -pv /media/{floppy,cdrom}
mkdir -pv /usr/{,local/}{include,src} /usr/lib/locale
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

# 7.6 essential files
ln -sv /proc/self/mounts /etc/mtab
cat > /etc/hosts << EOF
127.0.0.1  localhost $(hostname)
::1        localhost
EOF
cat > /etc/passwd << "EOF"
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
cat > /etc/group << "EOF"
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
echo "tester:x:101:101::/home/tester:/bin/bash" >> /etc/passwd
echo "tester:x:101:" >> /etc/group
install -o tester -d /home/tester

touch /var/log/{btmp,lastlog,faillog,wtmp}
chgrp -v utmp /var/log/lastlog
chmod -v 664  /var/log/lastlog
chmod -v 600  /var/log/btmp

# 7.7 Gettext
tar -xf gettext-1.0.tar.xz && cd gettext-1.0
./configure --disable-shared
make
cp -v gettext-tools/src/{msgfmt,msgmerge,xgettext} /usr/bin
cd .. && rm -rf gettext-1.0

# 7.8 Bison
tar -xf bison-3.8.2.tar.xz && cd bison-3.8.2
./configure --prefix=/usr --docdir=/usr/share/doc/bison-3.8.2
make && make install
cd .. && rm -rf bison-3.8.2

# 7.9 Perl
tar -xf perl-5.44.0.tar.xz && cd perl-5.44.0
sh Configure -des -D prefix=/usr -D vendorprefix=/usr -D useshrplib \
   -D privlib=/usr/lib/perl5/5.44/core_perl \
   -D archlib=/usr/lib/perl5/5.44/core_perl \
   -D sitelib=/usr/lib/perl5/5.44/site_perl \
   -D sitearch=/usr/lib/perl5/5.44/site_perl \
   -D vendorlib=/usr/lib/perl5/5.44/vendor_perl \
   -D vendorarch=/usr/lib/perl5/5.44/vendor_perl
make && make install
cd .. && rm -rf perl-5.44.0

# 7.10 Zlib
tar -xf zlib-1.3.2.tar.gz && cd zlib-1.3.2
./configure --prefix=/usr
make && make install
rm -fv /usr/lib/libz.a
cd .. && rm -rf zlib-1.3.2

# 7.11 mpdecimal
tar -xf mpdecimal-4.0.1.tar.gz && cd mpdecimal-4.0.1
./configure --prefix=/usr --disable-static --docdir=/usr/share/doc/mpdecimal-4.0.1
make && make install
cd .. && rm -rf mpdecimal-4.0.1

# 7.12 Python
tar -xf Python-3.14.7.tar.xz && cd Python-3.14.7
./configure --prefix=/usr --enable-shared --without-ensurepip --without-static-libpython
make && make install
cd .. && rm -rf Python-3.14.7

# 7.13 Texinfo
tar -xf texinfo-7.3.tar.xz && cd texinfo-7.3
./configure --prefix=/usr
make && make install
cd .. && rm -rf texinfo-7.3

# 7.14 Util-linux
tar -xf util-linux-2.42.2.tar.xz && cd util-linux-2.42.2
mkdir -pv /var/lib/hwclock
./configure --libdir=/usr/lib --runstatedir=/run --disable-chfn-chsh \
   --disable-login --disable-nologin --disable-su --disable-setpriv \
   --disable-runuser --disable-pylibmount --disable-static \
   --disable-liblastlog2 --without-python \
   ADJTIME_PATH=/var/lib/hwclock/adjtime \
   --docdir=/usr/share/doc/util-linux-2.42.2
make && make install
cd .. && rm -rf util-linux-2.42.2

# 7.15 cleanup
rm -rf /usr/share/{info,man,doc}/*
find /usr/{lib,libexec} -name \*.la -delete
rm -rf /tools
CHROOT7

# =====================================================================
# Chapter 8 + 9 + 10 + GUI  — one big chroot
# =====================================================================
chroot "$LFS" /usr/bin/env -i HOME=/root TERM="$TERM" \
    PS1='(lfs chroot) \u:\w\$ ' PATH=/usr/bin:/usr/sbin \
    MAKEFLAGS="$MAKEFLAGS" TESTSUITEFLAGS="$MAKEFLAGS" \
    LOGIN="$LOGIN" KVER="$KVER" \
    /bin/bash --login << 'CHROOT_ALL'
set -e
cd /sources
J="-j$(nproc)"

# =====================================================================
# Chapter 8 — Basic System Software
# =====================================================================

# 8.3 Man-pages
tar -xf man-pages-6.18.tar.xz && cd man-pages-6.18
rm -v man3/crypt*
make prefix=/usr install
cd .. && rm -rf man-pages-6.18

# 8.4 Iana-Etc
tar -xf iana-etc-20260805.tar.gz && cd iana-etc-20260805
cp -v services protocols /etc
cd .. && rm -rf iana-etc-20260805

# 8.5 Glibc (chapter-8 rebuild)
tar -xf glibc-2.44.tar.xz && cd glibc-2.44
patch -Np1 -i ../glibc-fhs-1.patch
patch -Np1 -i ../glibc-2.44-upstream_fixes-1.patch
mkdir build && cd build
echo "rootsbindir=/usr/sbin" > configparms
../configure --prefix=/usr --disable-werror --enable-kernel=5.10 \
             --enable-stack-protector=strong --disable-nscd \
             libc_cv_slibdir=/usr/lib
make $J
touch /etc/ld.so.conf
sed '/test-installation/s@$(PERL)@echo not running@' -i ../Makefile
make install
sed '/RTLDLIST=/s@/usr@@g' -i /usr/bin/ldd
mkdir -pv /usr/lib/locale
localedef -i C -f UTF-8 C.UTF-8
cd ../.. && rm -rf glibc-2.44

cat > /etc/nsswitch.conf << "EOF"
passwd: files systemd
group: files systemd
shadow: files
hosts: files dns myhostname
networks: files
protocols: files
services: files
ethers: files
rpc: files
EOF
tar -xf tzdata2025b.tar.gz
cd tzdata2025b
zic -L /dev/null -d /usr/share/zoneinfo \
    $(awk '/^Zone/ { print $2 }' /dev/null 2>/dev/null) 2>/dev/null || \
    zic -L /dev/null -d /usr/share/zoneinfo
cd .. && rm -rf tzdata2025b

cat > /etc/ld.so.conf << "EOF"
/usr/local/lib
/opt/lib
include /etc/ld.so.conf.d/*.conf
EOF
mkdir -pv /etc/ld.so.conf.d

# 8.6 Zlib
tar -xf zlib-1.3.2.tar.gz && cd zlib-1.3.2
./configure --prefix=/usr
make && make install
rm -fv /usr/lib/libz.a
cd .. && rm -rf zlib-1.3.2

# 8.7 Bzip2
tar -xf bzip2-1.0.8.tar.gz && cd bzip2-1.0.8
patch -Np1 -i ../bzip2-1.0.8-install_docs-1.patch
sed -i 's@\(ln -s -f \)$(PREFIX)/bin/@\1@' Makefile
sed -i "s@(PREFIX)/man@(PREFIX)/share/man@g" Makefile
make -f Makefile-libbz2_so
make clean
make $J
make PREFIX=/usr install
cp -av libbz2.so.* /usr/lib
ln -sv libbz2.so.1.0.8 /usr/lib/libbz2.so
cp -v bzip2-shared /usr/bin/bzip2
for i in /usr/bin/{bzcat,bunzip2}; do ln -sfv bzip2 $i; done
rm -fv /usr/lib/libbz2.a
cd .. && rm -rf bzip2-1.0.8

# 8.8 Xz
tar -xf xz-5.8.3.tar.xz && cd xz-5.8.3
./configure --prefix=/usr --disable-static --docdir=/usr/share/doc/xz-5.8.3
make && make install
cd .. && rm -rf xz-5.8.3

# 8.9 Lz4
tar -xf lz4-1.10.0.tar.gz && cd lz4-1.10.0
make BUILD_STATIC=no PREFIX=/usr
make BUILD_STATIC=no PREFIX=/usr install
cd .. && rm -rf lz4-1.10.0

# 8.10 Zstd
tar -xf zstd-1.5.7.tar.gz && cd zstd-1.5.7
make $J prefix=/usr
make prefix=/usr install
rm -v /usr/lib/libzstd.a
cd .. && rm -rf zstd-1.5.7

# 8.11 File
tar -xf file-5.48.tar.gz && cd file-5.48
./configure --prefix=/usr
make && make install
cd .. && rm -rf file-5.48

# 8.12 Readline
tar -xf readline-8.3.tar.gz && cd readline-8.3
sed -i '/MV.*old/d' Makefile.in
sed -i '/{OLDSUFF}/c:' support/shlib-install
sed -i 's/ARFLAGS.*/ARFLAGS = rvU/' Makefile.in
patch -Np1 -i ../readline-8.3-upstream_fixes-1.patch
./configure --prefix=/usr --disable-static --with-curses \
            --docdir=/usr/share/doc/readline-8.3
make SHLIB_LIBS="-lncursesw"
make SHLIB_LIBS="-lncursesw" install
install -v -m644 doc/*.{ps,pdf,html,dvi} /usr/share/doc/readline-8.3
cd .. && rm -rf readline-8.3

# 8.13 Pcre2
tar -xf pcre2-10.47.tar.bz2 && cd pcre2-10.47
./configure --prefix=/usr --docdir=/usr/share/doc/pcre2-10.47 \
            --enable-unicode --enable-jit --enable-pcre2-16 \
            --enable-pcre2-32 --enable-pcre2grep-libz \
            --enable-pcre2grep-libbz2 --enable-pcre2test-libreadline \
            --disable-static
make && make install
cd .. && rm -rf pcre2-10.47

# 8.14 M4
tar -xf m4-1.4.21.tar.xz && cd m4-1.4.21
./configure --prefix=/usr
make && make install
cd .. && rm -rf m4-1.4.21

# 8.15 Bc
tar -xf bc-7.0.3.tar.xz && cd bc-7.0.3
CC=gcc ./configure --prefix=/usr -G -O3 -r
make && make install
cd .. && rm -rf bc-7.0.3

# 8.16 Flex
tar -xf flex-2.6.4.tar.gz && cd flex-2.6.4
./configure --prefix=/usr --docdir=/usr/share/doc/flex-2.6.4 --disable-static
make && make install
ln -sv flex /usr/bin/lex
ln -sv flex.1 /usr/share/man/man1/lex.1
cd .. && rm -rf flex-2.6.4

# 8.17 Tcl
tar -xf tcl8.6.18-src.tar.gz && cd tcl8.6.18
SRCDIR=$(pwd)
cd unix
./configure --prefix=/usr --mandir=/usr/share/man --disable-rpath
make
sed -e "s|$SRCDIR/unix|/usr/lib|" -e "s|$SRCDIR|/usr/include|" \
    -i tclConfig.sh
sed -e "s|$SRCDIR/unix/pkgs/tdbc1.1.10|/usr/lib/tdbc1.1.10|" \
    -e "s|$SRCDIR/pkgs/tdbc1.1.10/generic|/usr/include|" \
    -e "s|$SRCDIR/pkgs/tdbc1.1.10/library|/usr/lib/tcl8.6|" \
    -e "s|$SRCDIR/pkgs/tdbc1.1.10|/usr/include|" \
    -i pkgs/tdbc1.1.10/tdbcConfig.sh
make install
make install-private-headers
ln -sv tclsh8.6 /usr/bin/tclsh
cd ../.. && rm -rf tcl8.6.18

# 8.18 Expect
tar -xf expect5.45.4.tar.gz && cd expect5.45.4
python3 -c 'from pathlib import Path
for p in ["configure", "example/configure", "testsuite/configure"]:
    f = Path(p); s = f.read_text()
    s = s.replace("autoconf", "autoconf")
    f.write_text(s)'
patch -Np1 -i ../expect-5.45.4-gcc15-1.patch
./configure --prefix=/usr --with-tcl=/usr/lib --enable-shared \
            --disable-rpath --with-tclinclude=/usr/include \
            --mandir=/usr/share/man
make && make install
ln -sv expect5.45.4/libexpect5.45.4.so /usr/lib
cd .. && rm -rf expect5.45.4

# 8.19 DejaGNU
tar -xf dejagnu-1.6.3.tar.gz && cd dejagnu-1.6.3
mkdir build && cd build
../configure --prefix=/usr
makeinfo --html --no-split -o doc/dejagnu.html ../doc/dejagnu.texi
makeinfo --plaintext       -o doc/dejagnu.txt  ../doc/dejagnu.texi
make install
install -v -dm755 /usr/share/doc/dejagnu-1.6.3
install -v -m644 doc/dejagnu.{html,txt} /usr/share/doc/dejagnu-1.6.3
cd ../.. && rm -rf dejagnu-1.6.3

# 8.20 Ninja
tar -xf ninja-1.13.2.tar.gz && cd ninja-1.13.2
python3 configure.py --bootstrap
install -vm755 ninja /usr/bin/
install -vDm644 misc/bash-completion /usr/share/bash-completion/completions/ninja
cd .. && rm -rf ninja-1.13.2

# 8.21 Pkgconf
tar -xf pkgconf-3.0.5.tar.xz && cd pkgconf-3.0.5
./configure --prefix=/usr --disable-static --docdir=/usr/share/doc/pkgconf-3.0.5
make && make install
ln -sv pkgconf   /usr/bin/pkg-config
ln -sv pkgconf.1 /usr/share/man/man1/pkg-config.1
cd .. && rm -rf pkgconf-3.0.5

# 8.22 Binutils (chapter-8)
tar -xf binutils-2.47.tar.xz && cd binutils-2.47
mkdir build && cd build
../configure --prefix=/usr --sysconfdir=/etc --enable-ld=default \
             --enable-plugins --enable-shared --disable-werror \
             --enable-64-bit-bfd --enable-new-dtags \
             --with-system-zlib --enable-default-hash-style=gnu
make tooldir=/usr
make tooldir=/usr install
rm -fv /usr/lib/lib{bfd,ctf,ctf-nobfd,gprofng,opcodes,sframe}.a
cd ../.. && rm -rf binutils-2.47

# 8.23 GMP
tar -xf gmp-6.3.0.tar.xz && cd gmp-6.3.0
sed -i '/long long t1;/,+1s/()/(...)/' configure
./configure --prefix=/usr --enable-cxx --disable-static --docdir=/usr/share/doc/gmp-6.3.0
make $J && make html
make install && make install-html
cd .. && rm -rf gmp-6.3.0

# 8.24 MPFR
tar -xf mpfr-4.2.2.tar.xz && cd mpfr-4.2.2
./configure --prefix=/usr --disable-static --enable-thread-safe \
            --docdir=/usr/share/doc/mpfr-4.2.2
make $J && make html
make install && make install-html
cd .. && rm -rf mpfr-4.2.2

# 8.25 MPC
tar -xf mpc-1.4.1.tar.xz && cd mpc-1.4.1
./configure --prefix=/usr --disable-static --docdir=/usr/share/doc/mpc-1.4.1
make $J && make html
make install && make install-html
cd .. && rm -rf mpc-1.4.1

# 8.26 Attr
tar -xf attr-2.6.0.tar.gz && cd attr-2.6.0
./configure --prefix=/usr --disable-static --sysconfdir=/etc \
            --docdir=/usr/share/doc/attr-2.6.0
make && make install
cd .. && rm -rf attr-2.6.0

# 8.27 Acl
tar -xf acl-2.4.0.tar.xz && cd acl-2.4.0
./configure --prefix=/usr --disable-static --docdir=/usr/share/doc/acl-2.4.0
make && make install
cd .. && rm -rf acl-2.4.0

# 8.28 Libcap
tar -xf libcap-2.78.tar.xz && cd libcap-2.78
sed -i '/install -m.*STA/d' libcap/Makefile
make prefix=/usr lib=lib $J
make prefix=/usr lib=lib install
cd .. && rm -rf libcap-2.78

# 8.29 Libxcrypt
tar -xf libxcrypt-4.5.2.tar.xz && cd libxcrypt-4.5.2
./configure --prefix=/usr --enable-hashes=strong,glibc \
            --enable-obsolete-api=no --disable-static \
            --disable-failure-tokens
make && make install
cd .. && rm -rf libxcrypt-4.5.2

# 8.30 Shadow
tar -xf shadow-4.20.2.tar.xz && cd shadow-4.20.2
sed -i 's/groups$(EXEEXT) //' src/Makefile.in
find man -name Makefile.in -exec sed -i 's/groups\.1 / /'   {} \;
find man -name Makefile.in -exec sed -i 's/getspnam\.3 / /' {} \;
find man -name Makefile.in -exec sed -i 's/passwd\.5 / /'   {} \;
sed -e 's@#ENCRYPT_METHOD DES@ENCRYPT_METHOD YESCRYPT@' \
    -e 's@/var/spool/mail@/var/mail@' \
    -e '/PATH=/{s@/sbin:@@;s@/bin:@@}' \
    -i etc/login.defs
touch /usr/bin/passwd
./configure --sysconfdir=/etc --disable-static \
            --with-{b,yes}crypt --without-libbsd \
            --with-group-name-max-length=32
make
make exec_prefix=/usr install
make -C man install-man
pwconv
grpconv
mkdir -p /etc/default
useradd -D --gid 999
sed -i '/MAIL/s/yes/no/' /etc/default/useradd
cd .. && rm -rf shadow-4.20.2

# 8.31 Gawk
tar -xf gawk-5.4.1.tar.xz && cd gawk-5.4.1
sed -i 's/extras//' Makefile.in
./configure --prefix=/usr
make && make install
mkdir -pv /usr/share/doc/gawk-5.4.1
cp -v doc/{awkforai.txt,*.{eps,pdf,jpg}} /usr/share/doc/gawk-5.4.1
cd .. && rm -rf gawk-5.4.1

# 8.32 GCC (chapter-8)
tar -xf gcc-16.2.0.tar.xz && cd gcc-16.2.0
tar -xf ../mpfr-4.2.2.tar.xz && mv mpfr-4.2.2 mpfr
tar -xf ../gmp-6.3.0.tar.xz  && mv gmp-6.3.0 gmp
tar -xf ../mpc-1.4.1.tar.xz  && mv mpc-1.4.1 mpc
case $(uname -m) in
  x86_64) sed -e '/m64=/s/lib64/lib/' -i.orig gcc/config/i386/t-linux64 ;;
esac
sed '/thread_header =/s/@.*@/gthr-posix.h/' \
    -i libgcc/Makefile.in libstdc++-v3/include/Makefile.in
mkdir build && cd build
../configure --build=$(../config.guess) --host=x86_64-lfs-linux-gnu \
             --target=x86_64-lfs-linux-gnu \
             LDFLAGS_FOR_TARGET=-L$PWD/$LFS_TGT/libgcc \
             --prefix=/usr --with-build-sysroot=/ \
             --enable-default-pie --enable-default-ssp \
             --disable-fixincludes --enable-languages=c,c++ \
             --disable-multilib --disable-libatomic --disable-libgomp \
             --disable-libquadmath --disable-libsanitizer --disable-libssp \
             --disable-libvtv
make $J
make install
ln -sv gcc /usr/bin/cc
cd ../.. && rm -rf gcc-16.2.0

# 8.33 Ncurses
tar -xf ncurses-6.6.tar.gz && cd ncurses-6.6
./configure --prefix=/usr --mandir=/usr/share/man \
            --with-shared --without-debug --without-normal \
            --with-cxx-shared --enable-pc-files \
            --with-pkg-config-libdir=/usr/lib/pkgconfig
make $J
make DESTDIR=$PWD/dest install
install -vm755 dest/usr/lib/libncursesw.so.6.6 /usr/lib
rm -v dest/usr/lib/libncursesw.so.6.6
sed -e 's/^#if.*XOPEN.*$/#if 1/' -i dest/usr/include/curses.h
cp -av dest/* /
for lib in ncurses form panel menu; do
    ln -sfv lib${lib}w.so /usr/lib/lib${lib}.so
    ln -sfv ${lib}w.pc /usr/lib/pkgconfig/${lib}.pc
done
ln -sfv libncursesw.so /usr/lib/libcurses.so
cd .. && rm -rf ncurses-6.6

# 8.34 Sed
tar -xf sed-4.10.tar.xz && cd sed-4.10
./configure --prefix=/usr
make && make install
install -d -m755 /usr/share/doc/sed-4.10
install -m644 doc/sed.html /usr/share/doc/sed-4.10
cd .. && rm -rf sed-4.10

# 8.35 Psmisc
tar -xf psmisc-23.7.tar.xz && cd psmisc-23.7
./configure --prefix=/usr
make && make install
cd .. && rm -rf psmisc-23.7

# 8.36 Gettext (full)
tar -xf gettext-1.0.tar.xz && cd gettext-1.0
./configure --prefix=/usr --disable-static --docdir=/usr/share/doc/gettext-1.0
make && make install
chmod -v 0755 /usr/lib/preloadable_libintl.so
cd .. && rm -rf gettext-1.0

# 8.37 Bison (full)
tar -xf bison-3.8.2.tar.xz && cd bison-3.8.2
./configure --prefix=/usr --docdir=/usr/share/doc/bison-3.8.2
make && make install
cd .. && rm -rf bison-3.8.2

# 8.38 Grep
tar -xf grep-3.12.tar.xz && cd grep-3.12
sed -i "s/echo/#echo/" src/egrep.sh
./configure --prefix=/usr
make && make install
cd .. && rm -rf grep-3.12

# 8.39 Bash (final)
tar -xf bash-5.3.tar.gz && cd bash-5.3
./configure --prefix=/usr --without-bash-malloc \
            --with-installed-readline --docdir=/usr/share/doc/bash-5.3
make && make install
cd .. && rm -rf bash-5.3

# 8.40 Libtool
tar -xf libtool-2.6.2.tar.xz && cd libtool-2.6.2
./configure --prefix=/usr
make && make install
rm -fv /usr/lib/libltdl.a
cd .. && rm -rf libtool-2.6.2

# 8.41 GDBM
tar -xf gdbm-1.26.tar.gz && cd gdbm-1.26
./configure --prefix=/usr --disable-static --enable-libgdbm-compat
make && make install
cd .. && rm -rf gdbm-1.26

# 8.42 Gperf
tar -xf gperf-3.3.tar.gz && cd gperf-3.3
./configure --prefix=/usr --docdir=/usr/share/doc/gperf-3.3
make && make install
cd .. && rm -rf gperf-3.3

# 8.43 Expat
tar -xf expat-2.8.3.tar.xz && cd expat-2.8.3
./configure --prefix=/usr --disable-static --docdir=/usr/share/doc/expat-2.8.3
make && make install
cd .. && rm -rf expat-2.8.3

# 8.44 Inetutils
tar -xf inetutils-2.8.tar.xz && cd inetutils-2.8
sed -i 's/def HAVE_TERMCAP_TGETENT/ 1/' telnet/telnet.c
./configure --prefix=/usr --bindir=/usr/bin --localstatedir=/var \
            --disable-logger --disable-whois --disable-rcp \
            --disable-rexec --disable-rlogin --disable-rsh \
            --disable-servers
make && make install
mv -v /usr/{,s}bin/ifconfig
cd .. && rm -rf inetutils-2.8

# 8.45 Less
tar -xf less-704.tar.gz && cd less-704
./configure --prefix=/usr --sysconfdir=/etc
make && make install
cd .. && rm -rf less-704

# 8.46 Perl (final)
tar -xf perl-5.44.0.tar.xz && cd perl-5.44.0
sh Configure -des -D prefix=/usr -D vendorprefix=/usr \
   -D privlib=/usr/lib/perl5/5.44/core_perl \
   -D archlib=/usr/lib/perl5/5.44/core_perl \
   -D sitelib=/usr/lib/perl5/5.44/site_perl \
   -D sitearch=/usr/lib/perl5/5.44/site_perl \
   -D vendorlib=/usr/lib/perl5/5.44/vendor_perl \
   -D vendorarch=/usr/lib/perl5/5.44/vendor_perl
make && make install
cd .. && rm -rf perl-5.44.0

# 8.47 Autoconf
tar -xf autoconf-2.73.tar.xz && cd autoconf-2.73
./configure --prefix=/usr
make && make install
cd .. && rm -rf autoconf-2.73

# 8.48 Automake
tar -xf automake-1.18.1.tar.xz && cd automake-1.18.1
./configure --prefix=/usr --docdir=/usr/share/doc/automake-1.18.1
make $J && make install
cd .. && rm -rf automake-1.18.1

# 8.49 OpenSSL
tar -xf openssl-4.0.1.tar.gz && cd openssl-4.0.1
./config --prefix=/usr --openssldir=/etc/ssl --libdir=lib \
         no-shared zlib-dynamic
make
sed -i '/INSTALL_LIBS/s/libcrypto.a libssl.a//' Makefile
make MANSUFFIX=ssl install
mv -v /usr/share/doc/openssl{,-4.0.1}
cd .. && rm -rf openssl-4.0.1

# 8.50 Libelf
tar -xf elfutils-0.195.tar.bz2 && cd elfutils-0.195
./configure --prefix=/usr --disable-debuginfod --enable-libdebuginfod=dummy
make && make -C libelf install
install -vm644 config/libelf.pc /usr/lib/pkgconfig
rm /usr/lib/libelf.a
cd .. && rm -rf elfutils-0.195

# 8.51 Libffi
tar -xf libffi-3.8.0.tar.gz && cd libffi-3.8.0
./configure --prefix=/usr --disable-static --with-gcc-arch=native
make && make install
cd .. && rm -rf libffi-3.8.0

# 8.52 Sqlite
tar -xf sqlite-autoconf-3530400.tar.gz && cd sqlite-autoconf-3530400
./configure --prefix=/usr --disable-static \
            --enable-fts{4,5} CPPFLAGS="-D SQLITE_ENABLE_COLUMN_METADATA=1"
make && make install
cd .. && rm -rf sqlite-autoconf-3530400

# 8.53 mpdecimal (final)
tar -xf mpdecimal-4.0.1.tar.gz && cd mpdecimal-4.0.1
./configure --prefix=/usr --disable-static --docdir=/usr/share/doc/mpdecimal-4.0.1
make && make install
cd .. && rm -rf mpdecimal-4.0.1

# 8.54 Python (final)
tar -xf Python-3.14.7.tar.xz && cd Python-3.14.7
./configure --prefix=/usr --enable-shared --without-static-libpython \
            --with-ensurepip=install
make && make install
cd .. && rm -rf Python-3.14.7

# 8.55 Flit-Core
python3 -m pip install --upgrade --no-build-isolation flit_core-4.0.2.tar.gz

# 8.56 Packaging
python3 -m pip install --upgrade --no-build-isolation packaging-26.3.tar.gz

# 8.57 Wheel
python3 -m pip install --upgrade --no-build-isolation wheel-0.48.0.tar.gz

# 8.58 Setuptools
python3 -m pip install --upgrade --no-build-isolation setuptools-84.0.0.tar.gz

# 8.59 Meson
tar -xf meson-1.12.0.tar.gz && cd meson-1.12.0
python3 -m pip install --no-build-isolation .
cd .. && rm -rf meson-1.12.0

# 8.60 Kmod
tar -xf kmod-34.2.tar.xz && cd kmod-34.2
./configure --prefix=/usr --sysconfdir=/etc --disable-manpages \
            --with-openssl --with-xz --with-zstd --with-zlib
make && make install
for target in depmod insmod modinfo modprobe rmmod; do
    ln -sfv ../bin/kmod /usr/sbin/$target
done
ln -sfv kmod /usr/bin/lsmod
cd .. && rm -rf kmod-34.2

# 8.61 Coreutils (final)
tar -xf coreutils-9.11.tar.xz && cd coreutils-9.11
patch -Np1 -i ../coreutils-9.11-i18n-1.patch
autoreconf -fv
FORCE_UNSAFE_CONFIGURE=1 ./configure --prefix=/usr --enable-no-install-program=kill,uptime
make && make install
mv -v /usr/bin/chroot /usr/sbin
mv -v /usr/share/man/man1/chroot.1 /usr/share/man/man8/chroot.8
sed -i 's/"1"/"8"/' /usr/share/man/man8/chroot.8
cd .. && rm -rf coreutils-9.11

# 8.62 Diffutils (final)
tar -xf diffutils-3.12.tar.xz && cd diffutils-3.12
./configure --prefix=/usr
make && make install
cd .. && rm -rf diffutils-3.12

# 8.63 Findutils (final)
tar -xf findutils-4.11.0.tar.xz && cd findutils-4.11.0
./configure --prefix=/usr --localstatedir=/var/lib/locate
make && make install
cd .. && rm -rf findutils-4.11.0

# 8.64 Groff
tar -xf groff-1.24.1.tar.gz && cd groff-1.24.1
PAGE=letter ./configure --prefix=/usr
make && make install
cd .. && rm -rf groff-1.24.1

# 8.65 GRUB (as package; installed later to disk)
tar -xf grub-2.14.tar.xz && cd grub-2.14
unset {C,CPP,CXX,LD}FLAGS
echo depends bli part_gpt > grub-core/extra_deps.lst
./configure --prefix=/usr --sysconfdir=/etc --disable-efiemu --disable-werror
make && make install
mv -v /etc/bash_completion.d/grub /usr/share/bash-completion/completions
cd .. && rm -rf grub-2.14

# 8.66 Gzip (final)
tar -xf gzip-1.14.tar.xz && cd gzip-1.14
./configure --prefix=/usr
make && make install
cd .. && rm -rf gzip-1.14

# 8.67 IPRoute2
tar -xf iproute2-7.1.0.tar.xz && cd iproute2-7.1.0
sed -i /ARPD/d Makefile
rm -fv man/man8/arpd.8
make NETNS_RUN_DIR=/run/netns
make SBINDIR=/usr/sbin install
mkdir -pv /usr/share/doc/iproute2-7.1.0
cp -v COPYING README* /usr/share/doc/iproute2-7.1.0
cd .. && rm -rf iproute2-7.1.0

# 8.68 Kbd
tar -xf kbd-2.10.0.tar.xz && cd kbd-2.10.0
patch -Np1 -i ../kbd-2.10.0-backspace-1.patch
sed -i 's/\(RESIZECONS_PROGS=\)yes/\1no/' configure
sed -i 's/resizecons.8 //' docs/man/man8/Makefile.in
./configure --prefix=/usr --disable-vlock
make && make install
mkdir -pv /usr/share/doc/kbd-2.10.0
cp -R -v docs/doc/* /usr/share/doc/kbd-2.10.0
cd .. && rm -rf kbd-2.10.0

# 8.69 Libpipeline
tar -xf libpipeline-1.5.8.tar.gz && cd libpipeline-1.5.8
./configure --prefix=/usr
make && make install
cd .. && rm -rf libpipeline-1.5.8

# 8.70 Make (final)
tar -xf make-4.4.1.tar.gz && cd make-4.4.1
./configure --prefix=/usr
make && make install
cd .. && rm -rf make-4.4.1

# 8.71 Patch (final)
tar -xf patch-2.8.tar.xz && cd patch-2.8
./configure --prefix=/usr
make && make install
cd .. && rm -rf patch-2.8

# 8.72 Tar (final)
tar -xf tar-1.35.tar.xz && cd tar-1.35
FORCE_UNSAFE_CONFIGURE=1 ./configure --prefix=/usr
make && make install
make -C doc install-html docdir=/usr/share/doc/tar-1.35
cd .. && rm -rf tar-1.35

# 8.73 Texinfo (final)
tar -xf texinfo-7.3.tar.xz && cd texinfo-7.3
./configure --prefix=/usr
make && make install
make TEXMF=/usr/share/texmf install-tex
cd .. && rm -rf texinfo-7.3

# 8.74 Vim
tar -xf vim-9.2.1025.tar.gz && cd vim-9.2.1025
echo '#define SYS_VIMRC_FILE "/etc/vimrc"' >> src/feature.h
./configure --prefix=/usr
make && make install
ln -sv vim /usr/bin/vi
for L in /usr/share/man/{,*/}man1/vim.1; do
    ln -sv vim.1 $(dirname $L)/vi.1
done
ln -sv ../vim/vim92/doc /usr/share/doc/vim-9.2.1025
cat > /etc/vimrc << "EOF"
source $VIMRUNTIME/defaults.vim
let skip_defaults_vim=1
set nocompatible
set backspace=2
set mouse=
syntax on
if (&term == "xterm") || (&term == "putty")
  set background=dark
endif
EOF
cd .. && rm -rf vim-9.2.1025

# 8.75-8.76 Python modules
tar -xf markupsafe-3.0.3.tar.gz && cd markupsafe-3.0.3
python3 -m pip install --no-build-isolation --no-deps .
cd .. && rm -rf markupsafe-3.0.3
tar -xf jinja2-3.1.6.tar.gz && cd jinja2-3.1.6
python3 -m pip install --no-build-isolation --no-deps .
cd .. && rm -rf jinja2-3.1.6

# 8.77 Systemd
tar -xf systemd-261.2.tar.gz && cd systemd-261.2
mkdir -pv build && cd build
meson setup --prefix=/usr --buildtype=release \
      -D default-dnssec=no -D firstboot=false -D install-tests=false \
      -D ldconfig=false -D sysusers=false -D rpmmacrosdir=no -D homed=disabled \
      -D userdb=false -D man=disabled -D mode=release -D pamconfdir=no \
      -D dev-kvm-mode=0660 -D nobody-group=nogroup -D sysupdate=disabled \
      -D ukify=disabled -D docdir=/usr/share/doc/systemd-261.2 ..
ninja
ninja install
tar -xf ../../systemd-man-pages-261.2.tar.xz --no-same-owner \
    --strip-components=1 -C /usr/share/man
systemd-machine-id-setup
systemctl preset-all
cd ../.. && rm -rf systemd-261.2

# 8.78 D-Bus
tar -xf dbus-1.16.2.tar.xz && cd dbus-1.16.2
mkdir build && cd build
meson setup --prefix=/usr --buildtype=release --wrap-mode=nofallback ..
ninja
ninja install
ln -sfv /etc/machine-id /var/lib/dbus
cd ../.. && rm -rf dbus-1.16.2

# 8.79 Man-DB
tar -xf man-db-2.13.1.tar.xz && cd man-db-2.13.1
./configure --prefix=/usr --docdir=/usr/share/doc/man-db-2.13.1 \
            --sysconfdir=/etc --disable-setuid --enable-cache-owner=bin \
            --with-browser=/usr/bin/lynx --with-vgrind=/usr/bin/vgrind \
            --with-grap=/usr/bin/grap
make && make install
cd .. && rm -rf man-db-2.13.1

# 8.80 Procps-ng
tar -xf procps-ng-4.0.7.tar.xz && cd procps-ng-4.0.7
./configure --prefix=/usr --docdir=/usr/share/doc/procps-ng-4.0.7 \
            --disable-static --disable-kill --enable-watch8bit
make && make install
cd .. && rm -rf procps-ng-4.0.7

# 8.81 Util-linux (final)
tar -xf util-linux-2.42.2.tar.xz && cd util-linux-2.42.2
./configure --bindir=/usr/bin --libdir=/usr/lib --runstatedir=/run \
            --sbindir=/usr/sbin --disable-chfn-chsh --disable-login \
            --disable-nologin --disable-su --disable-setpriv \
            --disable-runuser --disable-pylibmount --disable-liblastlog2 \
            --without-python ADJTIME_PATH=/var/lib/hwclock/adjtime \
            --docdir=/usr/share/doc/util-linux-2.42.2
make && make install
cd .. && rm -rf util-linux-2.42.2

# 8.82 E2fsprogs
tar -xf e2fsprogs-1.47.4.tar.gz && cd e2fsprogs-1.47.4
mkdir build && cd build
../configure --prefix=/usr --sysconfdir=/etc --enable-elf-shlibs \
             --disable-libblkid --disable-libuuid --disable-uuidd --disable-fsck
make && make install
rm -fv /usr/lib/{libcom_err,libe2p,libext2fs,libss}.a
gunzip -v /usr/share/info/libext2fs.info.gz
install-info --dir-file=/usr/share/info/dir /usr/share/info/libext2fs.info
makeinfo -o doc/com_err.info ../lib/et/com_err.texinfo
install -v -m644 doc/com_err.info /usr/share/info
install-info --dir-file=/usr/share/info/dir /usr/share/info/com_err.info
cd ../.. && rm -rf e2fsprogs-1.47.4

# strip debug symbols
save_usrlib="$(cd /usr/lib; ls ld-linux*)" 
for lib in $save_usrlib; do
    objcopy --only-keep-debug /usr/lib/$lib /usr/lib/$lib.debug
    objcopy --strip-debug --add-gnu-debuglink=/usr/lib/$lib.debug /usr/lib/$lib
done

# =====================================================================
# Chapter 9 — System Configuration (inside chroot)
# =====================================================================
ln -sfv /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf

echo "$LOGIN" > /etc/hostname
cat > /etc/hosts << EOF
127.0.0.1  localhost
127.0.1.1  $LOGIN
::1        localhost ip6-localhost ip6-loopback
ff02::1    ip6-allnodes
ff02::2    ip6-allrouters
EOF

cat > /etc/locale.conf << "EOF"
LANG=en_US.UTF-8
EOF
localedef -i en_US -f UTF-8 en_US.UTF-8

cat > /etc/shells << "EOF"
/bin/sh
/bin/bash
EOF

mkdir -pv /etc/systemd/system/getty@tty1.service.d
cat > /etc/systemd/system/getty@tty1.service.d/noclear.conf << "EOF"
[Service]
TTYVTDisallocate=no
EOF

cat > /etc/systemd/network/10-net-dhcp.network << "EOF"
[Match]
Name=en* eth*

[Network]
DHCP=yes
EOF
systemctl enable systemd-networkd
systemctl enable systemd-resolved

systemctl mask tmp.mount

# =====================================================================
# Chapter 10 — Kernel, GRUB, and FINAL USER (inside chroot)
# =====================================================================

cat > /etc/fstab << EOF
# file system  mount-point  fs-type  options     dump  fsck
/dev/sda3      /            ext4     defaults    1     1
/dev/sda1      /boot        ext4     defaults    1     2
/dev/sda2      swap         swap     pri=1       0     0
EOF

mkdir -pv /usr/src
tar -xf /sources/linux-$KVER.tar.xz -C /usr/src
mv -v /usr/src/linux-$KVER /usr/src/kernel-$KVER
cd /usr/src/kernel-$KVER
make mrproper

scripts/config --disable LOCALVERSION_AUTO
scripts/config --set-str LOCALVERSION "-$LOGIN"
scripts/config --enable DEVTMPFS
scripts/config --enable DEVTMPFS_MOUNT
scripts/config --enable SATA_AHCI
scripts/config --enable EXT4_FS
scripts/config --enable EXT4_FS_POSIX_ACL
scripts/config --enable EXT4_FS_SECURITY
scripts/config --enable E1000
scripts/config --enable E1000E
scripts/config --enable CGROUPS
scripts/config --enable FHANDLE
scripts/config --enable TMPFS_POSIX_ACL
make oldconfig
make -j"$(nproc)"
make modules_install

cp -iv arch/x86/boot/bzImage  /boot/vmlinuz-$KVER-$LOGIN
cp -iv System.map            /boot/System.map-$KVER
cp -iv .config               /boot/config-$KVER

cat > /etc/os-release << EOF
NAME="$LOGIN-linux"
VERSION="1.0"
ID=${LOGIN}linux
PRETTY_NAME="$LOGIN-linux 1.0"
EOF

# ---- FINAL USER (inside LFS, not host) ----
useradd -m -G wheel,users -s /bin/bash "$LOGIN"
echo "$LOGIN:ChangeMe_123!" | chpasswd
# wheel: allow sudo
sed -i 's/^# %wheel ALL=(ALL) ALL/%wheel ALL=(ALL) ALL/' /etc/sudoers 2>/dev/null || true

# ---- GRUB config and install ----
cat > /boot/grub/grub.cfg << EOF
set default=0
set timeout=5

insmod ext2
set root=(hd0,1)

menuentry "$LOGIN-linux, Linux $KVER-$LOGIN" {
    linux /vmlinuz-$KVER-$LOGIN root=/dev/sda3 ro loglevel=3
}
EOF

grub-install --target=i386-pc /dev/sdb
CHROOT_ALL

# =====================================================================
# GUI — Xorg + XFCE (second chroot — optional but recommended)
# =====================================================================
chroot "$LFS" /usr/bin/env -i HOME=/root TERM="$TERM" \
    PS1='(lfs chroot) \u:\w\$ ' PATH=/usr/bin:/usr/sbin \
    MAKEFLAGS="$MAKEFLAGS" \
    /bin/bash --login << 'CHROOT_GUI'
set -e
cd /sources
J="-j$(nproc)"

# ---- Minimal Xorg stack ----
for p in xorgproto libXau libXdmcp xcb-proto libxcb xtrans \
         libX11 libXext libXrender libXi libXtst libXfixes \
         libXrandr libXcursor libXinerama libXcomposite \
         libXdamage libXv libXxf86vm libfontenc libXfont2 \
         libxkbfile libxkbcommon libdrm mesa xkeyboard-config \
         xcb-util xcb-util-image xcb-util-keysyms \
         xcb-util-renderutil xcb-util-wm; do
    echo ">>> Building $p"
    tarball=$(ls ${p}-*.tar.* 2>/dev/null | head -1) || continue
    [ -z "$tarball" ] && continue
    tar -xf $tarball
    dir=${tarball%.tar.*}; dir=${dir%.tar}
    cd $dir
    ./configure --prefix=/usr --sysconfdir=/etc 2>/dev/null || \
    meson setup build --prefix=/usr 2>/dev/null && ninja -C build && ninja -C build install || true
    [ -f Makefile ] && make $J && make install
    cd ..
    rm -rf $dir
done

# xorg-server (meson)
tar -xf xorg-server-*.tar.xz
dir=$(ls -d xorg-server-* | head -1)
cd $dir
meson setup builddir --prefix=/usr --libdir=/usr/lib --sysconfdir=/etc \
      -Dxorg=true -Dxvfb=false -Dxnest=false -Dxephyr=false \
      -Ddmx=false -Dxwayland=false -Dsuid_wrapper=false
ninja -C builddir
ninja -C builddir install
cd .. && rm -rf $dir

# xf86 drivers (video + input)
for p in xf86-video-vesa xf86-video-fbdev xf86-input-libinput xf86-input-evdev; do
    tarball=$(ls ${p}-*.tar.* 2>/dev/null | head -1) || continue
    [ -z "$tarball" ] && continue
    tar -xf $tarball
    dir=${tarball%.tar.*}; dir=${dir%.tar}
    cd $dir
    ./configure --prefix=/usr --sysconfdir=/etc
    make $J && make install
    cd .. && rm -rf $dir
done

# ---- Fonts / fontconfig ----
for p in freetype fontconfig harfbuzz dejavu-fonts-ttf; do
    tarball=$(ls ${p}-*.tar.* 2>/dev/null | head -1) || continue
    [ -z "$tarball" ] && continue
    tar -xf $tarball
    dir=${tarball%.tar.*}; dir=${dir%.tar}
    cd $dir
    meson setup build --prefix=/usr 2>/dev/null || ./configure --prefix=/usr
    [ -f build/build.ninja ] && ninja -C build && ninja -C build install \
                             || (make $J && make install)
    cd .. && rm -rf $dir
done

# ---- XFCE core ----
xfce_pkgs="
  libxfce4util xfconf libxfce4ui exo garcon thunar libwnck
  xfwm4 xfce4-panel xfce4-session xfce4-settings
  xfce4-appfinder xfdesktop xfce4-terminal
  gtk3 pango cairo gdk-pixbuf at-spi2-core
  libglade glib2 glib-networking json-glib
  libnotify startup-notification
"
for p in $xfce_pkgs; do
    tarball=$(ls ${p}-*.tar.* 2>/dev/null | head -1) || continue
    [ -z "$tarball" ] && continue
    echo ">>> XFCE: $p"
    tar -xf $tarball
    dir=${tarball%.tar.*}; dir=${dir%.tar}
    cd $dir
    ./configure --prefix=/usr --sysconfdir=/etc --disable-static
    make $J && make install
    cd .. && rm -rf $dir
done

# ---- LightDM (login manager) ----
if ls lightdm-*.tar.* &>/dev/null; then
    tar -xf lightdm-*.tar.*
    dir=$(ls -d lightdm-* | head -1)
    cd $dir
    ./configure --prefix=/usr --sysconfdir=/etc --localstatedir=/var \
                --disable-static --disable-tests
    make $J && make install
    cd .. && rm -rf $dir
fi

# enable graphical login
systemctl set-default graphical.target
systemctl enable lightdm 2>/dev/null || true
CHROOT_GUI

# =====================================================================
# Cleanup
# =====================================================================
mountpoint -q $LFS/dev/shm && umount $LFS/dev/shm
umount $LFS/dev/pts
umount $LFS/{sys,proc,run,dev}

# remove transient builder from host
userdel -r lfs 2>/dev/null || true
groupdel lfs 2>/dev/null || true

echo
echo "============================================================"
echo " Build complete."
echo " Reboot and select 'anajmi-linux' in GRUB."
echo " Login: anajmi  /  password: ChangeMe_123!"
echo "============================================================"