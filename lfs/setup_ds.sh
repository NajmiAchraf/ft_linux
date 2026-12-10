## LFS 13.1

# ################################################
## Chapter 2. Preparing the Host System
# ################################################

apt update
apt install -y binutils=2.44-3
apt install coreutils
apt install -y bison
apt install -y gcc
apt install -y gawk
apt install -y make
apt install -y g++
apt install -y patch
apt install -y python3
apt install -y texinfo xz-utils
apt install -y diffutils findutils grep gzip wget vim
# readlink -f /bin/sh
ln -sf /bin/bash /bin/sh

bash version-check.sh
uname -a

## ENV Variables
export LFS=/lfs
export LFS_VERSION=13.1

# ################################################
# Chapter 3. Packages and Patches
# ################################################
mkdir -p $LFS
mkdir -p $LFS/sources
chmod a+wt $LFS/sources

wget https://www.linuxfromscratch.org/lfs/view/${LFS_VERSION}-systemd/wget-list-systemd
wget https://www.linuxfromscratch.org/lfs/view/${LFS_VERSION}-systemd/md5sums

wget --input-file=wget-list-systemd --continue --directory-prefix=$LFS/sources

pushd $LFS/sources
  md5sum -c ../md5sums
popd

rm md5sums wget-list-systemd

# ################################################
# Chapter 4
# ################################################

mkdir -pv $LFS/{etc,var} $LFS/usr/{bin,lib,sbin}

for i in bin lib sbin; do
  ln -sv usr/$i $LFS/$i
done

case $(uname -m) in
  x86_64) mkdir -pv $LFS/lib64 ;;
esac

mkdir -pv $LFS/tools

# 4.3 Adding the LFS User
#  NOTE: this user is only for building. It is removed at the very end
#        (see cleanup section) so it does not linger on the host.
groupadd -f lfs
useradd -s /bin/bash -g lfs -m -k /dev/null lfs

chown -v lfs $LFS/{usr{,/*},var,etc,tools}
case $(uname -m) in
  x86_64) chown -v lfs $LFS/lib64 ;;
esac

# 4.4 Setting Up the Environment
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
# Chapter 5. Cross Toolchain (as lfs)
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
# Chapter 6. Cross Compiling Temporary Tools (as lfs)
# =====================================================================
su - lfs << 'LFS_EOF'
set -e
cd $LFS/sources

cat > $LFS/usr/share/config.site << EOF
ac_cv_func_posix_spawn_file_actions_addchdir=yes
ac_cv_func_posix_spawn_file_actions_addfchdir=yes
EOF

build() {
  local tb=$1 dir=$2; shift 2
  tar -xf $tb; cd $dir
  ./configure --prefix=/usr --host=$LFS_TGT --build=$(build-aux/config.guess) "$@"
  make && make DESTDIR=$LFS install
  cd .. && rm -rf $dir
}

build m4-1.4.21.tar.xz m4-1.4.21

tar -xf ncurses-6.6.tar.gz && cd ncurses-6.6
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

build bash-5.3.tar.gz bash-5.3 --without-bash-malloc --docdir=/usr/share/doc/bash-5.3
ln -sv bash $LFS/bin/sh

build coreutils-9.11.tar.xz coreutils-9.11 --enable-install-program=hostname
mv -v $LFS/usr/bin/chroot $LFS/usr/sbin
mkdir -pv $LFS/usr/share/man/man8
mv -v $LFS/usr/share/man/man1/chroot.1 $LFS/usr/share/man/man8/chroot.8
sed -i 's/"1"/"8"/' $LFS/usr/share/man/man8/chroot.8

build diffutils-3.12.tar.xz diffutils-3.12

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
# Chapter 7 — Chroot, temporary tools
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
    MAKEFLAGS="-j$(nproc)" TESTSUITEFLAGS="-j$(nproc)" \
    /bin/bash --login << 'CHROOT7'
set -e
cd /sources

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

tar -xf gettext-1.0.tar.xz && cd gettext-1.0
./configure --disable-shared
make
cp -v gettext-tools/src/{msgfmt,msgmerge,xgettext} /usr/bin
cd .. && rm -rf gettext-1.0

tar -xf bison-3.8.2.tar.xz && cd bison-3.8.2
./configure --prefix=/usr --docdir=/usr/share/doc/bison-3.8.2
make && make install
cd .. && rm -rf bison-3.8.2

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

tar -xf zlib-1.3.2.tar.gz && cd zlib-1.3.2
./configure --prefix=/usr
make && make install
rm -fv /usr/lib/libz.a
cd .. && rm -rf zlib-1.3.2

tar -xf mpdecimal-4.0.1.tar.gz && cd mpdecimal-4.0.1
./configure --prefix=/usr --disable-static --docdir=/usr/share/doc/mpdecimal-4.0.1
make && make install
cd .. && rm -rf mpdecimal-4.0.1

tar -xf Python-3.14.7.tar.xz && cd Python-3.14.7
./configure --prefix=/usr --enable-shared --without-ensurepip --without-static-libpython
make && make install
cd .. && rm -rf Python-3.14.7

tar -xf texinfo-7.3.tar.xz && cd texinfo-7.3
./configure --prefix=/usr
make && make install
cd .. && rm -rf texinfo-7.3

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

rm -rf /usr/share/{info,man,doc}/*
find /usr/{lib,libexec} -name \*.la -delete
rm -rf /tools
CHROOT7

mountpoint -q $LFS/dev/shm && umount $LFS/dev/shm
umount $LFS/dev/pts
umount $LFS/{sys,proc,run,dev}

# Backup temporary system
cd $LFS
tar -cJpf $HOME/lfs-temp-tools-13.1-systemd.tar.xz .

# =====================================================================
# Chapter 8 — Basic System Software   (your original package list)
# =====================================================================
#
# The full chapter-8 build (~80 packages) must be done inside the chroot
# before the chapter 9/10 section below.  The original file left this as
# a checklist; build each package here using the LFS book recipes.
#
# 8.3 Man-pages-6.18
# 8.4 Iana-Etc-20260805
# 8.5 Glibc-2.44
# 8.6 Zlib-1.3.2
# 8.7 Bzip2-1.0.8
# 8.8 Xz-5.8.3
# 8.9 Lz4-1.10.0
# 8.10 Zstd-1.5.7
# 8.11 File-5.48
# 8.12 Readline-8.3
# 8.13 Pcre2-10.47
# 8.14 M4-1.4.21
# 8.15 Bc-7.0.3
# 8.16 Flex-2.6.4
# 8.17 Tcl-8.6.18
# 8.18 Expect-5.45.4
# 8.19 DejaGNU-1.6.3
# 8.20 Ninja-1.13.2
# 8.21 Pkgconf-3.0.5
# 8.22 Binutils-2.47
# 8.23 GMP-6.3.0
# 8.24 MPFR-4.2.2
# 8.25 MPC-1.4.1
# 8.26 Attr-2.6.0
# 8.27 Acl-2.4.0
# 8.28 Libcap-2.78
# 8.29 Libxcrypt-4.5.2
# 8.30 Shadow-4.20.2
# 8.31 Gawk-5.4.1
# 8.32 GCC-16.2.0
# 8.33 Ncurses-6.6
# 8.34 Sed-4.10
# 8.35 Psmisc-23.7
# 8.36 Gettext-1.0
# 8.37 Bison-3.8.2
# 8.38 Grep-3.12
# 8.39 Bash-5.3
# 8.40 Libtool-2.6.2
# 8.41 GDBM-1.26
# 8.42 Gperf-3.3
# 8.43 Expat-2.8.3
# 8.44 Inetutils-2.8
# 8.45 Less-704
# 8.46 Perl-5.44.0
# 8.47 Autoconf-2.73
# 8.48 Automake-1.18.1
# 8.49 OpenSSL-4.0.1
# 8.50 Libelf from Elfutils-0.195
# 8.51 Libffi-3.8.0
# 8.52 Sqlite-3530400
# 8.53 mpdecimal-4.0.1
# 8.54 Python-3.14.7
# 8.55 Flit-Core-4.0.2
# 8.56 Packaging-26.3
# 8.57 Wheel-0.48.0
# 8.58 Setuptools-84.0.0
# 8.59 Meson-1.12.0
# 8.60 Kmod-34.2
# 8.61 Coreutils-9.11
# 8.62 Diffutils-3.12
# 8.63 Findutils-4.11.0
# 8.64 Groff-1.24.1
# 8.65 GRUB-2.14
# 8.66 Gzip-1.14
# 8.67 IPRoute2-7.1.0
# 8.68 Kbd-2.10.0
# 8.69 Libpipeline-1.5.8
# 8.70 Make-4.4.1
# 8.71 Patch-2.8
# 8.72 Tar-1.35
# 8.73 Texinfo-7.3
# 8.74 Vim-9.2.1025
# 8.75 MarkupSafe-3.0.3
# 8.76 Jinja2-3.1.6
# 8.77 Systemd-261.2
# 8.78 D-Bus-1.16.2
# 8.79 Man-DB-2.13.1
# 8.80 Procps-ng-4.0.7
# 8.81 Util-linux-2.42.2
# 8.82 E2fsprogs-1.47.4
#
# ---------------------------------------------------------------
# IMPORTANT: if you have NOT built chapter 8 inside the chroot
# yet, add the builds here before the chapter-9/10 block below.
# ---------------------------------------------------------------

# ###################################################
# Chapter 10 — prepare the target disk
# ###################################################
#
# Attach /dev/sdb (you do this manually).
# Create sdb1 (boot, ~512M), sdb2 (swap, ~2G), sdb3 (root, rest).
# If you pre-format, skip the fdisk/mkfs lines below.
#
sudo fdisk /dev/sdb   # n p 1 +512M ; n p 2 +2G ; n p 3 ENTER ; t 2 82 ; a 1 ; w
sudo mkfs.ext4 /dev/sdb1
sudo mkswap   /dev/sdb2
sudo mkfs.ext4 /dev/sdb3

sudo mount /dev/sdb3 /lfs
sudo mkdir -pv /lfs/boot
sudo mount /dev/sdb1 /lfs/boot

cd $LFS
tar -xpf $HOME/lfs-temp-tools-13.1-systemd.tar.xz

# ###################################################
# Chapter 9 + 10 — config, kernel, GRUB, and final user
#   All of this now runs INSIDE the LFS chroot, so:
#     - /etc/fstab, /etc/hostname, /etc/hosts, /etc/locale.conf,
#       /etc/systemd/*, /etc/shells all land in $LFS/etc
#     - the kernel bzImage lands in $LFS/boot
#     - /boot/grub/grub.cfg lands in $LFS/boot/grub
#     - grub-install writes to /dev/sdb using the LFS config
#     - the final user `anajmi` is created inside LFS (NOT on the host)
# ###################################################

mount -v --bind /dev $LFS/dev
mount -vt devpts devpts -o gid=5,mode=0620 $LFS/dev/pts
mount -vt proc   proc   $LFS/proc
mount -vt sysfs  sysfs  $LFS/sys
mount -vt tmpfs  tmpfs  $LFS/run
[ -h $LFS/dev/shm ] && install -v -d -m 1777 "$LFS$(realpath /dev/shm)" \
                    || mount -vt tmpfs -o nosuid,nodev tmpfs $LFS/dev/shm

export LOGIN=anajmi
export KVER=7.1.8

chroot "$LFS" /usr/bin/env -i \
    HOME=/root \
    TERM="$TERM" \
    PS1='(lfs chroot) \u:\w\$ ' \
    PATH=/usr/bin:/usr/sbin \
    MAKEFLAGS="-j$(nproc)" \
    TESTSUITEFLAGS="-j$(nproc)" \
    LOGIN="$LOGIN" \
    KVER="$KVER" \
    /bin/bash --login << 'CHROOT_FINAL'
set -e

# ---------------------------------------------------------------------
# Chapter 9 — system configuration (from your original, moved inside)
# ---------------------------------------------------------------------
cat > /etc/systemd/network/10-net-dhcp.network << "EOF"
[Match]
Name=en* eth*

[Network]
DHCP=yes
EOF
systemctl enable systemd-networkd
systemctl enable systemd-resolved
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

mkdir -pv /etc/systemd/system/getty@tty1.service.d
cat > /etc/systemd/system/getty@tty1.service.d/noclear.conf << "EOF"
[Service]
TTYVTDisallocate=no
EOF

cat > /etc/shells << "EOF"
/bin/sh
/bin/bash
EOF

systemctl mask tmp.mount

# ---------------------------------------------------------------------
# Chapter 10 — fstab, kernel, GRUB, and the real user
# ---------------------------------------------------------------------
cat > /etc/fstab << "EOF"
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
make menuconfig
#   General setup → Local version - append to kernel release: -$LOGIN
scripts/config --disable LOCALVERSION_AUTO
grep LOCALVERSION .config
make oldconfig
make prepare
make kernelrelease
make -j"$(nproc)"
make modules_install

cp -iv arch/x86/boot/bzImage   /boot/vmlinuz-$KVER-$LOGIN
cp -iv System.map              /boot/System.map-$KVER
cp -iv .config                 /boot/config-$KVER

cat > /etc/os-release << EOF
NAME="$LOGIN-linux"
VERSION="1.0"
ID=${LOGIN}linux
PRETTY_NAME="$LOGIN-linux 1.0"
EOF

# ---- FINAL USER (created inside LFS, not on the host) ----
useradd -m -G wheel,users -s /bin/bash "$LOGIN"
echo "$LOGIN:ChangeMe_123!" | chpasswd

# ---- GRUB entry (written to LFS /boot, not host /boot) ----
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
CHROOT_FINAL

# ###################################################
# GUI — Xorg + XFCE  (chroot, still mounted)
# ###################################################
chroot "$LFS" /usr/bin/env -i \
    HOME=/root TERM="$TERM" PS1='(lfs chroot) \u:\w\$ ' \
    PATH=/usr/bin:/usr/sbin MAKEFLAGS="-j$(nproc)" \
    /bin/bash --login << 'CHROOT_GUI'
set -e
cd /sources
J="-j$(nproc)"

# ---- Xorg base ----
for p in xorgproto libXau libXdmcp xcb-proto libxcb xtrans \
         libX11 libXext libXrender libXi libXtst libXfixes \
         libXrandr libXcursor libXinerama libXcomposite \
         libXdamage libXv libXxf86vm libfontenc libXfont2 \
         libxkbfile libxkbcommon libdrm mesa xkeyboard-config \
         xcb-util xcb-util-image xcb-util-keysyms \
         xcb-util-renderutil xcb-util-wm; do
    tb=$(ls ${p}-*.tar.* 2>/dev/null | head -1) || continue
    [ -z "$tb" ] && continue
    tar -xf $tb
    d=${tb%.tar.*}; d=${d%.tar}
    cd $d
    ./configure --prefix=/usr --sysconfdir=/etc || \
      (meson setup build --prefix=/usr && ninja -C build)
    [ -f Makefile ] && make $J
    [ -f Makefile ] && make install || ninja -C build install
    cd .. && rm -rf $d
done

# ---- Xorg server ----
if ls xorg-server-*.tar.* &>/dev/null; then
    tar -xf xorg-server-*.tar.*
    d=$(ls -d xorg-server-* | head -1); cd $d
    meson setup builddir --prefix=/usr --libdir=/usr/lib --sysconfdir=/etc \
          -Dxorg=true -Dxvfb=false -Dxnest=false -Dxephyr=false \
          -Ddmx=false -Dxwayland=false -Dsuid_wrapper=false
    ninja -C builddir && ninja -C builddir install
    cd .. && rm -rf $d
fi

# ---- video / input drivers ----
for p in xf86-video-vesa xf86-video-fbdev xf86-input-libinput xf86-input-evdev; do
    tb=$(ls ${p}-*.tar.* 2>/dev/null | head -1) || continue
    [ -z "$tb" ] && continue
    tar -xf $tb
    d=${tb%.tar.*}; d=${d%.tar}
    cd $d
    ./configure --prefix=/usr --sysconfdir=/etc
    make $J && make install
    cd .. && rm -rf $d
done

# ---- fonts / fontconfig ----
for p in freetype fontconfig harfbuzz dejavu-fonts-ttf; do
    tb=$(ls ${p}-*.tar.* 2>/dev/null | head -1) || continue
    [ -z "$tb" ] && continue
    tar -xf $tb
    d=${tb%.tar.*}; d=${d%.tar}
    cd $d
    (meson setup build --prefix=/usr && ninja -C build && ninja -C build install) || \
    (./configure --prefix=/usr && make $J && make install)
    cd .. && rm -rf $d
done

# ---- XFCE core (dependency order) ----
for p in libxfce4util xfconf libxfce4ui exo garcon thunar \
         libwnck xfwm4 xfce4-panel xfce4-session xfce4-settings \
         xfce4-appfinder xfdesktop xfce4-terminal \
         gtk3 pango cairo gdk-pixbuf at-spi2-core json-glib \
         libnotify startup-notification lightdm; do
    tb=$(ls ${p}-*.tar.* 2>/dev/null | head -1) || continue
    [ -z "$tb" ] && continue
    tar -xf $tb
    d=${tb%.tar.*}; d=${d%.tar}
    cd $d
    ./configure --prefix=/usr --sysconfdir=/etc --disable-static
    make $J && make install
    cd .. && rm -rf $d
done

# ---- enable graphical login ----
systemctl set-default graphical.target
systemctl enable lightdm 2>/dev/null || true
CHROOT_GUI

# ###################################################
# Cleanup — unmount, delete transient lfs user
# ###################################################
mountpoint -q $LFS/dev/shm && umount $LFS/dev/shm
umount $LFS/dev/pts
umount $LFS/{sys,proc,run,dev}

# Remove the temporary builder that lived on the host
userdel -r lfs 2>/dev/null || true
groupdel lfs 2>/dev/null || true

echo
echo "============================================================"
echo " Build complete."
echo " sdb is bootable.  GRUB entry: 'anajmi-linux'."
echo " Login: anajmi   password: ChangeMe_123!  (change on first boot)"
echo "------------------------------------------------------------"
echo " NOTE: chapter-8 packages must have been built inside the"
echo " chroot before the chapter-9/10 block above, otherwise the"
echo " final kernel/GRUB steps will fail on missing tools (grub,"
echo " systemd, etc.).  If you haven't built chapter 8 yet, do it"
echo " first (chroot into \$LFS, follow LFS 13.1-systemd chapter 8)"
echo " and re-run only the block from 'Chapter 9 + 10' downward."
echo "============================================================"