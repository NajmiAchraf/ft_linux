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
popdmd

rm md5sums wget-list-systemd

# ################################################
# Chapter 4
# ################################################

# In this chapter, we will perform a few additional tasks to prepare for building the temporary system. We will create a set of directories in $LFS (in which we will install the temporary tools), add an unprivileged user, and create an appropriate build environment for that user. We will also explain the units of time (“SBUs”) we use to measure how long it takes to build LFS packages, and provide some information about package test suites.

mkdir -pv $LFS/{etc,var} $LFS/usr/{bin,lib,sbin}

# symblic links for bin, lib and sbin
for i in bin lib sbin; do
  ln -sv usr/$i $LFS/$i
done

#create lib64 for x86_64
case $(uname -m) in
  x86_64) mkdir -pv $LFS/lib64 ;;
esac

mkdir -pv $LFS/tools

# 4.3 Adding the LFS User

groupadd lfs
useradd -s /bin/bash -g lfs -m -k /dev/null lfs
  # -s: default shell
  # -g: group
  # -m: create home directory
  # -k: prevents possible copying of files from a skeleton directory (default /etc/skel)
passwd lfs
  # set password to lfs


chown -v lfs $LFS/{usr{,/*},var,etc,tools}
case $(uname -m) in
  x86_64) chown -v lfs $LFS/lib64 ;;
esac
  # Grant lfs full access to all the directories under $LFS by making lfs the owner

su - lfs
  # logging in as lfs


# 4.4 Setting Up the Environment

cat > ~/.bash_profile << "EOF"
exec env -i HOME=$HOME TERM=$TERM PS1='\u:\w\$ ' /bin/bash
EOF
# replaces the running shell with a new one with a completely empty environment, except for the HOME, TERM, and PS1 variables.
# \u   username
# \w   current working directory
# \$   $ for a normal user, # for root

cat > ~/.bashrc << "EOF"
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
export LFS_VERSION=13.1 # added
EOF

  # set +h: turns off bash's hash function, bash uses a hash table to remember the full path to executable files to avoid searching the PATH
  # umask 022: Setting the umask to 022 ensures that newly created files and directories are only writable by their owner, but are readable and searchable (only for directories) by anyone
  # LC_ALL=POSIX: The LC_ALL variable controls the localization of certain programs, making their messages follow the conventions of a specified country.
  # if [ ! -L /bin ]; then PATH=/bin:$PATH; fi: If /bin is not a symbolic link, it must be added to the PATH variable.
  # PATH=$LFS/tools/bin:$PATH: putting $LFS/tools/bin ahead of the standard PATH
  # CONFIG_SITE=$LFS/usr/share/config.site: if this variable is not set, configure scripts may attempt to load configuration items specific to some distributions from /usr/share/config.site on the host system.
  # export MAKEFLAGS=-j32: performing a "parallel make" by telling the make program how many processors are available via a command line

source ~/.bash_profile
  # ensure the environment is fully prepared for building the temporary tools, force the bash shell to read the new user profile


# 4.5 About SBUs

# Standard Build Unit or SBU: the time it takes to compile `binutils` using one core
# When multiple processors are used in this way, the SBU units in the book will vary even more than they normally would.
# SBUs are not entirely accurate because they depend on many factors, including the host system's version of GCC.

# 4.6 About the Test Suites

# Most packages provide a test suite. Running the test suite for a newly built package is a good idea because it can provide a “sanity check”
# Running the test suites in Chapter 5 and Chapter 6 is pointless; since the test programs are compiled with a cross-compiler, they probably can't run on the build host.

# #################################################################
# Important Preliminary Material
# #################################################################

# By using the chroot command, the compilations in the remaining chapters will be isolated within that environment, ensuring a clean, trouble-free build of the target LFS system.
# This build process is based on cross-compilation. Cross-compilation is normally used to build a compiler and its associated toolchain for a machine different from the one that is used for the build.
# anything that is cross-compiled cannot depend on the host environment.

# The build: is the machine where we build programs.
# The host: is the machine/system where the built programs will run.
# The target: is only used for compilers. It is the machine the compiler produces code for.

# https://www.linuxfromscratch.org/lfs/view/13.1-systemd/partintro/toolchaintechnotes.html
# Build(A), Host(B), Target(C): Build cross-compiler cc2 using cc1 on machine A.
# what machine used to build -> is the machine A
# where this build program will work on -> is the machine B
# What is the target of that compiler -> is the machine C

# System triplet: Autoconf identifies the machine/platform using a name conventionally called a system triplet: pu-vendor-kernel-os
  # aarch64-unknown-linux-android
  # aarch64-unknown-linux-gnu
# That distinction matters because having the same CPU architecture and kernel does not by itself make two environments binary-compatible.
# You can determine the host's canonical system type using: gcc -dumpmachine


# -----
# ld is primarily involved when building/linking an executable. The runtime dynamic linker is involved when running a dynamically linked executable: it loads the required shared libraries and performs the necessary runtime linking before transferring control to the program.
# To see which interpreter an existing ELF executable requests, use: readelf -l /path/to/binary | grep interpreter
"""
CPU architecture
       +
kernel
       +
userspace/ABI
       ↓
target system identity
"""

# -----
# The three stages
"""
                 STAGE 1
 Existing distro
       |
       | native compiler
       v
 Cross-compiler
 runs on PC, produces LFS code
       |
       |
       v
                 STAGE 2
 Temporary LFS compiler/toolchain
 built while still operating from PC
       |
       |
       v
 Enter chroot
       |
       v
                 STAGE 3
 Build final LFS packages
 using LFS's own environment
"""
# Stage 1 is therefore a genuine cross-compiler
  # builds a compiler that runs on pc but produces LFS programs.
# Stage 2 produces what will become a native LFS compiler
  # The cross-compiler builds programs and a compiler that will run inside LFS. --host=$LFS_TGT
# Stage 3 Final system build = host = target = LFS
  # Enter chroot; now LFS has enough tools to build itself.


# ------
# order used to construct the temporary LFS toolchain

"""
1. Binutils first → provides the assembler (as) and linker (ld) needed by GCC and glibc.
2. GCC pass 1 → creates the initial cross-compiler. The temporary toolchain lives in $LFS/tools.
3. Linux API headers → provide the kernel interface definitions needed by glibc.
4. glibc → cross-compiled for LFS using --host=$LFS_TGT; --build=... forces cross-compilation mode, and DESTDIR installs it into the LFS filesystem.
5. libstdc++ + temporary programs → provide additional components needed to break dependency cycles.
6. Binutils pass 2 + GCC pass 2 → create the compiler/toolchain that will actually run inside LFS.
7. Chapter 7: enter chroot → LFS now has a sufficiently self-contained/self-hosted toolchain and builds the remaining temporary tools.
8. Chapter 8 → rebuild, test, and install the final versions of all packages.
"""


# General Compilation Instructions
- bash is the shell in use.
- sh is a symbolic link to bash.
- /usr/bin/awk is a symbolic link to gawk.
- /usr/bin/yacc is a symbolic link to bison, or to a small script that executes bison.

- Change to the /mnt/lfs/sources/ directory.
- Using the tar program, extract the package to be built.
- Change to the directory created when the package was extracted.
- Follow the instructions for building the package.
- Delete the extracted source directory unless instructed otherwise.

# ################################################
# Chapter 5. Compiling a Cross-Toolchain
# ################################################

# 1. Binutils-2.47 - Pass 1

- tar -xzf file.tar.gz || tar -xJf file.tar.xz || tar -xf file.tar
  # x: extract
  # f: archive filename
  # z: gzip
  # J: xz
  # j: bzip2
  # v: show extracted files

mkdir build
cd build
../configure --prefix=$LFS/tools \
             --with-sysroot=$LFS \
             --target=$LFS_TGT   \
             --disable-nls       \
             --enable-gprofng=no \
             --disable-werror    \
             --enable-new-dtags  \
             --enable-default-hash-style=gnu
  # --prefix=$LFS/tools: install the Binutils programs in the $LFS/tools directory.
  # --with-sysroot=$LFS: look in $LFS for the target system libraries as needed.
  # --target=$LFS_TGT: Because the machine description in the LFS_TGT variable is slightly different than the value returned by the config.guess script, this switch will tell the configure script to adjust binutil's build system for building a cross linker.
  # --disable-nls: This disables internationalization as i18n is not needed for the temporary tools.
  # --enable-gprofng=no: This disables building gprofng which is not needed for the temporary tools.
  # --disable-werror: This prevents the build from stopping in the event that there are warnings from the host's compiler.
  # --enable-new-dtags : This makes the linker use the “runpath” tag for embedding library search paths into executables and shared libraries, instead of the traditional “rpath” tag.
  # --enable-default-hash-style=gnu: By default, the linker would generate both the GNU-style hash table and the classic ELF hash table for shared libraries and dynamically linked executables. The hash tables are only intended for a dynamic linker to perform symbol lookup. On LFS the dynamic linker (provided by the Glibc package) will always use the GNU-style hash table which is faster to query. So the classic ELF hash table is completely useless. 

make
make install
cd ../.. && rm -rf binutils-2.47

# 2. GCC-16.2.0 - Pass 1
GCC requires the GMP, MPFR and MPC packages.

tar -xJf gcc-16.2.0.tar.xz
cd gcc-16.2.0
tar -xf ../mpfr-4.2.2.tar.xz
mv -v mpfr-4.2.2 mpfr
tar -xf ../gmp-6.3.0.tar.xz
mv -v gmp-6.3.0 gmp
tar -xf ../mpc-1.4.1.tar.xz
mv -v mpc-1.4.1 mpc

#On x86_64 hosts, set the default directory name for 64-bit libraries to “lib”:
case $(uname -m) in
  x86_64)
    sed -e '/m64=/s/lib64/lib/' \
        -i.orig gcc/config/i386/t-linux64
 ;;
esac
  # sed '/m64=/s/lib64/lib/' → on lines containing m64=, replaces lib64 with lib.
  # -i.orig → modifies the file in place while saving the original as t-linux64.orig.

mkdir build
cd build
../configure                  \
    --target=$LFS_TGT         \
    --prefix=$LFS/tools       \
    --with-glibc-version=2.44 \
    --with-sysroot=$LFS       \
    --with-newlib             \
    --without-headers         \
    --enable-default-pie      \
    --enable-default-ssp      \
    --disable-fixincludes     \
    --disable-nls             \
    --disable-shared          \
    --disable-multilib        \
    --disable-threads         \
    --disable-libatomic       \
    --disable-libgomp         \
    --disable-libquadmath     \
    --disable-libssp          \
    --disable-libvtv          \
    --disable-libstdcxx       \
    --enable-languages=c,c++

  # --with-glibc-version=2.44
  # This option specifies the version of Glibc which will be used on the target. It is not relevant to the libc of the host distro.

  # --with-newlib
  # Since a working C library is not yet available, this ensures that the inhibit_libc constant is defined when building libgcc. This prevents the compiling of any code that requires libc support.

  # --without-headers
  # When creating a complete cross-compiler, GCC requires standard headers compatible with the target system. For our purposes these headers will not be needed. This switch prevents GCC from looking for them.

  # --enable-default-pie and --enable-default-ssp
  # Those switches allow GCC to compile programs with some hardening security features

  # --disable-fixincludes
  # By default, during the installation of GCC some system headers would be “fixed” to be used with GCC. At this point we've installed no headers for the cross-compiler to use

  # --disable-shared
  # This switch forces GCC to link its internal libraries statically. We need this because the shared libraries require Glibc, which is not yet installed on the target system.

  # --disable-multilib
  # On x86_64, LFS does not support a multilib configuration. This switch is harmless for x86.

  # --disable-threads, --disable-libatomic, --disable-libgomp, --disable-libquadmath, --disable-libssp, --disable-libvtv, --disable-libstdcxx
  # These switches disable support for threading, libatomic, libgomp, libquadmath, libssp, libvtv, and the C++ standard library respectively. These features may fail to compile when building a cross-compiler and are not necessary for the task of cross-compiling the temporary libc.

  # --enable-languages=c,c++
  # This option ensures that only the C and C++ compilers are built. These are the only languages needed now.

make
make install
cat ../gcc/{limitx,glimits,limity}.h  > \
  $($LFS_TGT-gcc -print-file-name=include)/limits.h
  # $($LFS_TGT-gcc -print-file-name=include) : /lfs/tools/lib/gcc/x86_64-lfs-linux-gnu/16.2.0/include
# delete GCC folder 


## ------------------
# 3. Linux-7.1.8 API Headers

# The Linux API Headers (in linux-7.1.8.tar.xz) expose the kernel's API for use by Glibc.
# The Linux kernel needs to expose an Application Programming Interface (API) for the system's C library (Glibc in LFS) to use. 

# Extract and go to the directory
make mrproper # Make sure there are no stale files embedded in the package
make headers #Extract the user-visible kernel headers from the source.
find usr/include -type f ! -name '*.h' -delete
cp -rv usr/include $LFS/usr

Short Descriptions
  # /usr/include/asm/*.h: The Linux API ASM Headers
  # /usr/include/asm-generic/*.h: The Linux API ASM Generic Headers
  # /usr/include/drm/*.h: The Linux API DRM Headers
  # /usr/include/linux/*.h: The Linux API Linux Headers
  # /usr/include/misc/*.h: The Linux API Miscellaneous Headers
  # /usr/include/mtd/*.h: The Linux API MTD Headers
  # /usr/include/rdma/*.h: The Linux API RDMA Headers
  # /usr/include/scsi/*.h: The Linux API SCSI Headers
  # /usr/include/sound/*.h: The Linux API Sound Headers
  # /usr/include/video/*.h: The Linux API Video Headers
  # /usr/include/xen/*.h: The Linux API Xen Headers

## --------------------------------
# 4. Glibc-2.44

# The Glibc package contains the main C library. This library provides the basic routines for allocating memory, searching directories, opening and closing files, reading and writing files, string handling, pattern matching, arithmetic, and so on.

# Before extracting
# create a symbolic link for LSB compliance. Additionally, for x86_64, create a compatibility symbolic link required for proper operation of the dynamic library loader
# Some programs expect the dynamic linker at /lib64/ld-linux-x86-64.so.2, while LFS places it under /lib. The symbolic link makes both paths work.
case $(uname -m) in
    i?86)   ln -sfv ld-linux.so.2 $LFS/lib/ld-lsb.so.3
    ;;
    x86_64) ln -sfv ../lib/ld-linux-x86-64.so.2 $LFS/lib64
            ln -sfv ../lib/ld-linux-x86-64.so.2 $LFS/lib64/ld-lsb-x86-64.so.3
    ;;
esac

# Extract
patch -Np1 -i ../glibc-fhs-1.patch
  # Glibc programs use the non-FHS-compliant /var/db directory to store their runtime data. Apply the following patch to make such programs store their runtime data in the FHS-compliant locations
patch -Np1 -i ../glibc-2.44-upstream_fixes-1.patch
  # Fix an issue causing the tanh(3) function to crash on some old x86_64 processors and to fix installing with multiple make jobs
mkdir -v build
cd       build

echo "rootsbindir=/usr/sbin" > configparms
  # Ensure that the ldconfig and sln utilities are installed into /usr/sbin

../configure                             \
      --prefix=/usr                      \
      --host=$LFS_TGT                    \
      --build=$(../scripts/config.guess) \
      --disable-nscd                     \
      libc_cv_slibdir=/usr/lib           \
      --enable-kernel=5.10

# --host=$LFS_TGT, --build=$(../scripts/config.guess)
  # The combined effect of these switches is that Glibc's build system configures itself to be cross-compiled, using the cross-linker and cross-compiler in $LFS/tools.

# --disable-nscd
  # Do not build the name service cache daemon which is no longer used.

# libc_cv_slibdir=/usr/lib
  # This ensures that the library is installed in /usr/lib instead of the default /lib64 on 64-bit machines.

# --enable-kernel=5.10
  # This tells Glibc to compile the library with support for 5.10 and later Linux kernels.

make
make DESTDIR=$LFS install
  # DESTDIR=$LFS
  # The DESTDIR make variable is used by almost all packages to define the location where the package should be installed. If it is not set, it defaults to the root (/) directory.


# Fix a hard coded path to the executable loader in the ldd script:
sed '/RTLDLIST=/s@/usr@@g' -i $LFS/usr/bin/ldd

# Now that our cross toolchain is in place, it is important to ensure that compiling and linking will work as expected. We do this by performing some sanity checks
echo 'int main(){}' | $LFS_TGT-gcc -x c - -v -Wl,--verbose &> dummy.log
$LFS_TGT-readelf -l a.out | grep ': /lib'

# There should be no errors, and the output of the last command will be (allowing for platform-specific differences in the dynamic linker name):
# Note that this path should not contain /mnt/lfs

"""
[Requesting program interpreter: /lib64/ld-linux-x86-64.so.2]
"""

# Now make sure that we're set up to use the correct start files:
grep -E -o "$LFS/lib.*/S?crt[1in].*succeeded" dummy.log
"""
/mnt/lfs/lib/../lib/Scrt1.o succeeded
/mnt/lfs/lib/../lib/crti.o succeeded
/mnt/lfs/lib/../lib/crtn.o succeeded
"""

# Verify that the compiler is searching for the correct header files:
grep -B3 "^ $LFS/usr/include" dummy.log
"""
#include <...> search starts here:
 /mnt/lfs/tools/lib/gcc/x86_64-lfs-linux-gnu/16.2.0/include
 /mnt/lfs/tools/lib/gcc/x86_64-lfs-linux-gnu/16.2.0/include-fixed
 /mnt/lfs/usr/include
"""

# Next, verify that the new linker is being used with the correct search paths:
grep 'SEARCH.*/usr/lib' dummy.log |sed 's|; |\n|g'
"""
SEARCH_DIR("=/mnt/lfs/tools/x86_64-lfs-linux-gnu/lib64")
SEARCH_DIR("=/usr/local/lib64")
SEARCH_DIR("=/lib64")
SEARCH_DIR("=/usr/lib64")
SEARCH_DIR("=/mnt/lfs/tools/x86_64-lfs-linux-gnu/lib")
SEARCH_DIR("=/usr/local/lib")
SEARCH_DIR("=/lib")
SEARCH_DIR("=/usr/lib");
"""

# Next make sure that we're using the correct libc:
grep "/lib.*/libc.so.6 " dummy.log
"""
attempt to open /mnt/lfs/usr/lib/libc.so.6 succeeded
"""

# Make sure GCC is using the correct dynamic linker:
grep found dummy.log
"""
found ld-linux-x86-64.so.2 at /mnt/lfs/usr/lib/ld-linux-x86-64.so.2
"""

# Libstdc++ from GCC-16.2.0
# Libstdc++ is the standard C++ library. It is needed to compile C++ code (part of GCC is written in C++), but we had to defer its installation when we built gcc-pass1 because Libstdc++ depends on Glibc, which was not yet available in the target directory.

# Libstdc++ is part of the GCC sources. You should first unpack the GCC tarball and change to the gcc-16.2.0 directory.
mkdir -v build
cd       build
../libstdc++-v3/configure      \
    --host=$LFS_TGT            \
    --build=$(../config.guess) \
    CXX=$LFS_TGT-gcc           \
    --prefix=/usr              \
    --disable-multilib         \
    --disable-nls              \
    --disable-libstdcxx-pch    \
    --with-gxx-include-dir=/tools/$LFS_TGT/include/c++/16.2.0

# --host=...
# Specifies that the cross-compiler we have just built should be used instead of the one in /usr/bin.

# CXX=$LFS_TGT-gcc
# Specifies to use $LFS_TGT-gcc to compile the C++ code. The default, $LFS_TGT-g++, would automatically specify linking against libstdc++ when invoking the linker, but in our case libstdc++ is not installed yet so some checks in the configure script would misbehave with $LFS_TGT-g++.

# --disable-libstdcxx-pch
# This switch prevents the installation of precompiled include files, which are not needed at this stage.

# --with-gxx-include-dir=/tools/$LFS_TGT/include/c++/16.2.0
# This specifies the installation directory for include files. Because Libstdc++ is the standard C++ library for LFS, this directory should match the location where the C++ compiler ($LFS_TGT-g++) would search for the standard C++ include files. In a normal build, this information is automatically passed to the Libstdc++ configure options from the top level directory. In our case, this information must be explicitly given. The C++ compiler will prepend the sysroot path $LFS (specified when building GCC-pass1) to the include file search path, so it will actually search in $LFS/tools/$LFS_TGT/include/c++/16.2.0. The combination of the DESTDIR variable (in the make install command below) and this switch causes the headers to be installed there.

make
make DESTDIR=$LFS install
rm -v $LFS/usr/lib/lib{stdc++{,exp,fs},supc++}.la
  # Remove the libtool archive files because they are harmful for cross-compilation

# ###################################################################
# Chapter 6. Cross Compiling Temporary Tools
# ###################################################################


#  Installation of M4

# Ensure packages that use gnulib detect some newer functions found in glibc-2.44.
cat > $LFS/usr/share/config.site << EOF
ac_cv_func_posix_spawn_file_actions_addchdir=yes
ac_cv_func_posix_spawn_file_actions_addfchdir=yes
EOF

# Prepare M4 for compilation:
./configure --prefix=/usr   \
            --host=$LFS_TGT \
            --build=$(build-aux/config.guess)
# Compile the package:
make
make DESTDIR=$LFS install

# 6.3 Ncurses-6.6
# The Ncurses package contains libraries for terminal-independent handling of character screens.

# First, run the following commands to build the tic program on the build host. 
# We install it in $LFS/tools, so that it is found in the PATH when needed:

mkdir build
pushd build
  ../configure --prefix=$LFS/tools AWK=gawk
  make -C include
  make -C progs tic
  install progs/tic $LFS/tools/bin
popd

# Prepare Ncurses for compilation:
./configure --prefix=/usr                \
            --host=$LFS_TGT              \
            --build=$(./config.guess)    \
            --mandir=/usr/share/man      \
            --with-manpage-format=normal \
            --with-shared                \
            --without-normal             \
            --with-cxx-shared            \
            --without-debug              \
            --without-ada                \
            --disable-stripping          \
            AWK=gawk

make
make DESTDIR=$LFS install
ln -sv libncursesw.so $LFS/usr/lib/libncurses.so
sed -e 's/^#if.*XOPEN.*$/#if 1/' \
    -i $LFS/usr/include/curses.h


## --------------
# 6.4 Bash-5.3

./configure --prefix=/usr                      \
            --build=$(sh support/config.guess) \
            --host=$LFS_TGT                    \
            --without-bash-malloc              \
            --docdir=/usr/share/doc/bash-5.3

make
make DESTDIR=$LFS install
ln -sv bash $LFS/bin/sh
# creates /bin/sh in the LFS system as a symbolic link to Bash

## --------------
# 6.5 Coreutils-9.11
# The Coreutils package contains the basic utility programs needed by every operating system.

./configure --prefix=/usr                     \
            --host=$LFS_TGT                   \
            --build=$(build-aux/config.guess) \
            --enable-install-program=hostname


make
make DESTDIR=$LFS install

# Move programs to their final expected locations. Although this is not necessary in this temporary environment, we must do so because some programs hardcode executable locations
mv -v $LFS/usr/bin/chroot              $LFS/usr/sbin
mkdir -pv $LFS/usr/share/man/man8
mv -v $LFS/usr/share/man/man1/chroot.1 $LFS/usr/share/man/man8/chroot.8
sed -i 's/"1"/"8"/'                    $LFS/usr/share/man/man8/chroot.8


## ---------------------
# 6.6 Diffutils-3.12
# The Diffutils package contains programs that show the differences between files or directories.

./configure --prefix=/usr   \
            --host=$LFS_TGT \
            gl_cv_func_strcasecmp_works=yes \
            --build=$(./build-aux/config.guess)

make
make DESTDIR=$LFS install

## ---------------------
# 6.7 File-5.48
# The File package contains a utility for determining the type of a given file or files.

# The file command on the build host needs to be the same version as the one we are building in order to create the signature file. Run the following commands to make a temporary copy of the file command
mkdir build
pushd build
  ../configure --disable-bzlib      \
               --disable-libseccomp \
               --disable-xzlib      \
               --disable-zlib
  make
popd

./configure --prefix=/usr --host=$LFS_TGT --build=$(./config.guess)
make FILE_COMPILE=$(pwd)/build/src/file
make DESTDIR=$LFS install
# Remove the libtool archive file because it is harmful for cross compilation
rm -v $LFS/usr/lib/libmagic.la

## ---------------------
# 6.8 Findutils-4.11.0
# The Findutils package contains programs to find files.

./configure --prefix=/usr                   \
            --localstatedir=/var/lib/locate \
            --host=$LFS_TGT                 \
            --build=$(build-aux/config.guess)

make
make DESTDIR=$LFS install

## ---------------------
# 6.9 Gawk-5.4.1
# The Gawk package contains programs for manipulating text files.

# First, ensure some unneeded files are not installed:
sed -i 's/extras//' Makefile.in

./configure --prefix=/usr   \
            --host=$LFS_TGT \
            --build=$(build-aux/config.guess)

make
make DESTDIR=$LFS install

## ---------------------
# 6.10 Grep-3.12
# The Grep package contains programs for searching through the contents of files.

./configure --prefix=/usr   \
            --host=$LFS_TGT \
            --build=$(./build-aux/config.guess)

make
make DESTDIR=$LFS install

## -------------------------
# 6.11 Gzip-1.14
# The Gzip package contains programs for compressing and decompressing files.

./configure --prefix=/usr --host=$LFS_TGT
make
make DESTDIR=$LFS install


## ----------------------------------
# 6.12 Make-4.4.1
# The Make package contains a program for controlling the generation of executables and other non-source files of a package from source files.

./configure --prefix=/usr   \
            --host=$LFS_TGT \
            --build=$(build-aux/config.guess)

make
make DESTDIR=$LFS install

## ------------------------------------
# 6.13 Patch-2.8
# The Patch package contains a program for modifying or creating files by applying a “patch” file typically created by the diff program.

./configure --prefix=/usr   \
            --host=$LFS_TGT \
            --build=$(build-aux/config.guess)

make
make DESTDIR=$LFS install


## --------------------------------------------
# 6.14 Sed-4.10
# The Sed package contains a stream editor.

./configure --prefix=/usr   \
            --host=$LFS_TGT \
            --build=$(./build-aux/config.guess)

make
make DESTDIR=$LFS install

## --------------------------------------------
# 6.15 Tar-1.35
# The Tar package provides the ability to create tar archives as well as perform various other kinds of archive manipulation. Tar can be used on previously created archives to extract files, to store additional files, or to update or list files which were already stored.

./configure --prefix=/usr   \
            --host=$LFS_TGT \
            --build=$(build-aux/config.guess)

make
make DESTDIR=$LFS install


## --------------------------------------------
# 6.16 Xz-5.8.3
# The Xz package contains programs for compressing and decompressing files. It provides capabilities for the lzma and the newer xz compression formats. Compressing text files with xz yields a better compression percentage than with the traditional gzip or bzip2 commands.


./configure --prefix=/usr                     \
            --host=$LFS_TGT                   \
            --build=$(build-aux/config.guess) \
            --disable-static                  \
            --docdir=/usr/share/doc/xz-5.8.3

make
make DESTDIR=$LFS install
# Remove the libtool archive file because it is harmful for cross compilation
rm -v $LFS/usr/lib/liblzma.la

## --------------------------------------------
# 6.17 Binutils-2.47 - Pass 2
# The Binutils package contains a linker, an assembler, and other tools for handling object files.

sed '6031s/$add_dir//' -i ltmain.sh
mkdir -v build
cd       build

../configure                   \
    --prefix=/usr              \
    --build=$(../config.guess) \
    --host=$LFS_TGT            \
    --disable-nls              \
    --enable-shared            \
    --enable-gprofng=no        \
    --disable-werror           \
    --enable-64-bit-bfd        \
    --enable-new-dtags         \
    --enable-default-hash-style=gnu

make
make DESTDIR=$LFS install

# Remove the libtool archive files because they are harmful for cross compilation, and remove unnecessary static libraries
rm -v $LFS/usr/lib/lib{bfd,ctf,ctf-nobfd,opcodes,sframe}.{a,la}

## --------------------------------------------
# 6.18 GCC-16.2.0 - Pass 2
# The GCC package contains the GNU compiler collection, which includes the C and C++ compilers.

# As in the first build of GCC, the GMP, MPFR, and MPC packages are required. Unpack the tarballs and move them into the required directories

tar -xf ../mpfr-4.2.2.tar.xz
mv -v mpfr-4.2.2 mpfr
tar -xf ../gmp-6.3.0.tar.xz
mv -v gmp-6.3.0 gmp
tar -xf ../mpc-1.4.1.tar.xz
mv -v mpc-1.4.1 mpc

# If you are building on x86_64, change the default directory name for 64-bit libraries to “lib”

case $(uname -m) in
  x86_64)
    sed -e '/m64=/s/lib64/lib/' \
        -i.orig gcc/config/i386/t-linux64
  ;;
esac

# Create a separate build directory again
mkdir -v build
cd       build


../configure                   \
    --build=$(../config.guess) \
    --host=$LFS_TGT            \
    --target=$LFS_TGT          \
    --prefix=/usr              \
    --with-build-sysroot=$LFS  \
    --enable-default-pie       \
    --enable-default-ssp       \
    --disable-fixincludes      \
    --disable-nls              \
    --disable-multilib         \
    --disable-libatomic        \
    --disable-libgomp          \
    --disable-libquadmath      \
    --disable-libsanitizer     \
    --disable-libssp           \
    --disable-libvtv           \
    --enable-languages=c,c++   \
    CXX_FOR_TARGET="$LFS_TGT-gcc -nostdinc++" \
    LDFLAGS_FOR_TARGET=-L$PWD/$LFS_TGT/libgcc \
    target_configargs=gcc_cv_target_thread_file=posix

# --target=$LFS_TGT
# We are cross-compiling GCC, so it's impossible to build target libraries (libgcc and libstdc++) with the GCC binaries compiled in this pass—those binaries won't run on the host. The GCC build system will attempt to use the host's C and C++ compilers as a workaround by default. Building the GCC target libraries with a different version of GCC is not supported, so using the host's compilers may cause the build to fail. This parameter ensures the libraries are built by GCC pass 1.

# --with-build-sysroot=$LFS
# Normally, using --host ensures that a cross-compiler is used for building GCC, and that compiler knows that it has to look for headers and libraries in $LFS. However, the build system for GCC uses additional tools which are not aware of this location. This switch is needed so those tools will find the needed files in $LFS, and not on the host.

# --disable-fixincludes
# By default, during the installation of GCC some system headers would be “fixed” to be used with GCC. This is not necessary for a modern Linux system, and potentially harmful if a package is reinstalled after installing GCC. This switch prevents GCC from “fixing” the headers.

# --disable-libsanitizer
# Disable GCC sanitizer runtime libraries. They are not needed for the temporary installation. In gcc-pass1 it was implied by --disable-libstdcxx, and now we can explicitly pass it.

# CXX="$LFS_TGT-gcc -nostdinc++"
# Specifies to use $LFS_TGT-gcc to compile the C++ code like Section 5.6, “Libstdc++ from GCC-16.2.0” and prevent the compiler from using the headers from the previous libstdc++ installation. Mixing those headers and the C++ headers from the current libstdc++ build can cause the #include_next directives fail to find the C headers. In a normal build, this override is automatically passed to the configure script from the top level directory. Here we explicitly pass it.

# LDFLAGS_FOR_TARGET=...
# Allow libstdc++ to use the libgcc being built in this pass, instead of the previous version built in gcc-pass1. The previous version cannot properly support C++ exception handling because it was built without libc support.

# target_configargs=gcc_cv_target_thread_file=posix
# Build the target libraries libgcc and libstdc++ with POSIX thread support enabled. The default is following the configuration of the compiler used for building the target library (in this case, gcc-pass1 which was configured with none thread support).


# Compile the package
make
make DESTDIR=$LFS install


# As a finishing touch, create a utility symlink. Many programs and scripts run cc instead of gcc, which is used to keep programs generic and therefore usable on all kinds of UNIX systems where the GNU C compiler is not always installed. Running cc leaves the system administrator free to decide which C compiler to install

ln -sv gcc $LFS/usr/bin/cc



# ###################################################################
# Chapter 7. Entering Chroot and Building Additional Temporary Tools
# ###################################################################

# the tools needed to build the various packages. Now that all circular dependencies have been resolved, a “chroot” environment, completely isolated from the host operating system (except for the running kernel)

# For proper operation of the isolated environment, some communication with the running kernel must be established

# This is done via the so-called Virtual Kernel File Systems, which will be mounted before entering the chroot environment.

# the commands must be run as root, with the LFS variable set. After entering chroot, all commands are run as root


# ------------------------------
# 7.2 Changing Ownership

# Currently, the whole directory hierarchy in $LFS is owned by the user lfs, a user that exists only on the host system. If the directories and files under $LFS are kept as they are, they will be owned by a user ID without a corresponding account. 
#  To address this issue, change the ownership of the $LFS/* directories to user root by running the following command:

# -> Change the user to root before starting.

export LFS=/lfs
export LFS_VERSION=13.1

chown --from lfs -R root:root $LFS/{usr,var,etc,tools}
case $(uname -m) in
  x86_64) chown --from lfs -R root:root $LFS/lib64 ;;
esac

# -----------------------------------------------
# 7.3 Preparing Virtual Kernel File Systems

# Applications running in userspace utilize various file systems created by the kernel to communicate with the kernel itself. These file systems are virtual: no disk space is used for them. The content of these file systems resides in memory. These file systems must be mounted in the $LFS directory tree so the applications can find them in the chroot environment.

# Begin by creating the directories on which these virtual file systems will be mounted:
mkdir -pv $LFS/{dev,proc,sys,run}


# First: what is /dev?
# Linux represents devices using special files called device nodes.

"""
/dev/null       → special "discard everything" device
/dev/zero       → produces zero bytes
/dev/sda        → a disk
/dev/tty        → terminal
/dev/random     → random data
"""

# These aren't ordinary files stored on your disk. They are interfaces through which programs communicate with devices via the kernel.

# When a normal Linux system boots, the kernel can mount a special virtual filesystem called: devtmpfs at /dev

"""
Host Linux
│
├── /dev/        ← working /dev
│
└── /lfs/
      └── dev/   ← LFS needs a working /dev
"""
# LFS therefore needs some way to make devices available inside


# But some host kernels lack devtmpfs support; these host distros use different methods to create the content of /dev. So the only host-agnostic way to populate the $LFS/dev directory is by "bind mounting" the host system's /dev directory. A bind mount is a special type of mount that makes a directory subtree or a file visible at some other location. Use the following command to do this.

mount -v --bind /dev $LFS/dev

# --------------
# 7.3.2 Mounting Virtual Kernel File Systems
# Now mount the remaining virtual kernel file systems:
mount -vt devpts devpts -o gid=5,mode=0620 $LFS/dev/pts
mount -vt proc proc $LFS/proc
mount -vt sysfs sysfs $LFS/sys
mount -vt tmpfs tmpfs $LFS/run

-> -t  filesystem type (proc, devpts, sysfs and tmpfs)

"""
/mnt/lfs/
├── dev/
│   └── pts/  ← terminals
├── proc/      ← processes/kernel information
├── sys/       ← exposes the kernel's view of hardware and devices.
└── run/       ← is used for temporary information about the currently running system, such as PID files, sockets, and other runtime state.
"""

-> devpts provides pseudo-terminals.
"""
gid=5       device nodes belong to group ID 5 ("tty" in LFS)
mode=0620   owner: read+write
            group: write
            others: nothing
            who may read from or write to that terminal.
"""

# you're asking why /dev uses --bind, while /proc, /sys, etc. use -t to mount a filesystem directly.
# /dev: reuse an existing filesystem
# For /proc, however: Kernel, create/mount a proc filesystem directly at $LFS/proc.
# LFS could mount a fresh devtmpfs at $LFS/dev if the host kernel supports it appropriately.


# In some host systems, /dev/shm is a symbolic link to a directory, typically /run/shm. The /run tmpfs was mounted above so in this case only a directory needs to be created with the correct permissions.

# In other host systems /dev/shm is a mount point for a tmpfs. In that case the mount of /dev above will only create /dev/shm as a directory in the chroot environment. In this situation we must explicitly mount a tmpfs:

"""
if [ -h $LFS/dev/shm ]; then
  install -v -d -m 1777 $LFS$(realpath /dev/shm)
else
  mount -vt tmpfs -o nosuid,nodev tmpfs $LFS/dev/shm
fi
"""


# ------------------------------
# 7.4 Entering the Chroot Environment
# Now that all the packages which are required to build the rest of the needed tools are on the system, it is time to enter the chroot environment and finish installing the temporary tools. \


chroot "$LFS" /usr/bin/env -i   \
    HOME=/root                  \
    TERM="$TERM"                \
    PS1='(lfs chroot) \u:\w\$ ' \
    PATH=/usr/bin:/usr/sbin     \
    MAKEFLAGS="-j$(nproc)"      \
    TESTSUITEFLAGS="-j$(nproc)" \
    /bin/bash --login


# note that the bash prompt will say I have no name! This is normal because the /etc/passwd file has not been created yet.
# The -i option given to the env command will clear all the variables in the chroot environment. After that, only the HOME, TERM, PS1, and PATH variables are set again. The TERM=$TERM construct sets the TERM variable inside chroot to the same value as outside chroot. This variable is needed so programs like vim and less can operate properly. If other variables are desired, such as CFLAGS or CXXFLAGS, this is a good place to set them.


# -----------------------------------------
# 7.5 Creating Directories

# It is time to create the full directory structure in the LFS file system.


mkdir -pv /{boot,home,mnt,opt,srv}

# Create the required set of subdirectories below the root-level by issuing the following commands:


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
  # install is a standard Linux command used to copy files or create directories while setting their permissions/ownership at the same time.


# Directories are, by default, created with permission mode 755, but this is not desirable everywhere. In the commands above, two changes are made—one to the home directory of user root, and another to the directories for temporary files.

# The first mode change ensures that not just anybody can enter the /root directory—just like a normal user would do with his or her own home directory. The second mode change makes sure that any user can write to the /tmp and /var/tmp directories, but cannot remove another user's files from them. The latter is prohibited by the so-called “sticky bit,” the highest bit (1) in the 1777 bit mask.



## ----------------------------------
# 7.6 Creating Essential Files and Symlinks

#  Linux maintained a list of the mounted file systems in the file /etc/mtab. Modern kernels maintain this list internally and expose it to the user via the /proc filesystem. To satisfy utilities that expect to find /etc/mtab, create the following symbolic link:

ln -sv /proc/self/mounts /etc/mtab

# Create a basic /etc/hosts file to be referenced in some test suites, and in one of Perl's configuration files as well:

cat > /etc/hosts << EOF
127.0.0.1  localhost $(hostname)
::1        localhost
EOF

# Create the /etc/passwd file by running the following command:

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

# Create the /etc/group file by running the following command:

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


# Some tests in Chapter 8 need a regular user. We add this user here and delete this account at the end of that chapter.
echo "tester:x:101:101::/home/tester:/bin/bash" >> /etc/passwd
echo "tester:x:101:" >> /etc/group
install -o tester -d /home/tester

# To remove the “I have no name!” prompt, start a new shell. Since the /etc/passwd and /etc/group files have been created, user name and group name resolution will now work:
exec /usr/bin/bash --login

# The login, agetty, and init programs (and others) use a number of log files to record information such as who was logged into the system and when. However, these programs will not write to the log files if they do not already exist. Initialize the log files and give them proper permissions

touch /var/log/{btmp,lastlog,faillog,wtmp}
chgrp -v utmp /var/log/lastlog
chmod -v 664  /var/log/lastlog
chmod -v 600  /var/log/btmp

# The /var/log/wtmp file records all logins and logouts. The /var/log/lastlog file records when each user last logged in. The /var/log/faillog file records failed login attempts. The /var/log/btmp file records the bad login attempts.


## ------------------------------------------------
# 7.7 Gettext-1.0

# The Gettext package contains utilities for internationalization and localization. These allow programs to be compiled with NLS (Native Language Support), enabling them to output messages in the user's native language.

./configure --disable-shared

make

cp -v gettext-tools/src/{msgfmt,msgmerge,xgettext} /usr/bin

# 7.8 Bison-3.8.2

# The Bison package contains a parser generator.

./configure --prefix=/usr \
            --docdir=/usr/share/doc/bison-3.8.2

make && make install

# 7.9 Perl-5.44.0

# The Perl package contains the Practical Extraction and Report Language.

sh Configure -des                                         \
             -D prefix=/usr                               \
             -D vendorprefix=/usr                         \
             -D useshrplib                                \
             -D privlib=/usr/lib/perl5/5.44/core_perl     \
             -D archlib=/usr/lib/perl5/5.44/core_perl     \
             -D sitelib=/usr/lib/perl5/5.44/site_perl     \
             -D sitearch=/usr/lib/perl5/5.44/site_perl    \
             -D vendorlib=/usr/lib/perl5/5.44/vendor_perl \
             -D vendorarch=/usr/lib/perl5/5.44/vendor_perl
  
# The meaning of the Configure options:

# -des
# This is a combination of three options: -d uses defaults for all items; -e ensures completion of all tasks; -s silences non-essential output.

# -D vendorprefix=/usr
# This ensures perl knows how to tell packages where they should install their Perl modules.

# -D useshrplib
# Build libperl needed by some Perl modules as a shared library, instead of a static library.

# -D privlib,-D archlib,-D sitelib,...
# These settings define where Perl looks for installed modules. The LFS editors chose to put them in a directory structure based on the MAJOR.MINOR version of Perl (5.44) which allows upgrading Perl to newer patch levels (the patch level is the last dot separated part in the full version string like 5.44.0) without reinstalling all of the modules.

make && make install

# 7.10 Zlib-1.3.2

# The Zlib package contains compression and decompression routines used by some programs.

./configure --prefix=/usr

make && make install

rm -fv /usr/lib/libz.a

# 7.11 mpdecimal-4.0.1

# The mpdecimal package contains fast C/C++ libraries for correctly-rounded arbitrary precision decimal floating point arithmetic.

./configure --prefix=/usr    \
            --disable-static \
            --docdir=/usr/share/doc/mpdecimal-4.0.1

make && make install

# 7.12 Python-3.14.7

./configure --prefix=/usr       \
            --enable-shared     \
            --without-ensurepip \
            --without-static-libpython

make && make install

# 7.13 Texinfo-7.3

# The Texinfo package contains programs for reading, writing, and converting info pages.

./configure --prefix=/usr

make && make install

# 7.14 Util-linux-2.42.2

# The Util-linux package contains miscellaneous utility programs.

mkdir -pv /var/lib/hwclock

./configure --libdir=/usr/lib     \
            --runstatedir=/run    \
            --disable-chfn-chsh   \
            --disable-login       \
            --disable-nologin     \
            --disable-su          \
            --disable-setpriv     \
            --disable-runuser     \
            --disable-pylibmount  \
            --disable-static      \
            --disable-liblastlog2 \
            --without-python      \
            ADJTIME_PATH=/var/lib/hwclock/adjtime \
            --docdir=/usr/share/doc/util-linux-2.42.2

make && make install


## -----------------------------------------------------
# 7.15 Cleaning up and Saving the Temporary System

# First, remove the currently installed documentation files to prevent them from ending up in the final system, and to save about 35 MB:
rm -rf /usr/share/{info,man,doc}/*

# Second, on a modern Linux system, the libtool .la files are only useful for libltdl. No libraries in LFS are loaded by libltdl, and it's known that some .la files can cause BLFS package failures. Remove those files now:

find /usr/{lib,libexec} -name \*.la -delete

# The current system size is now about 3 GB, however the /tools directory is no longer needed. It uses about 1 GB of disk space. Delete it now:

rm -rf /tools

# Backup

- leave the chroot environment
- unmount the virtual file systems

mountpoint -q $LFS/dev/shm && umount $LFS/dev/shm
umount $LFS/dev/pts
umount $LFS/{sys,proc,run,dev}

cd $LFS
tar -cJpf $HOME/lfs-temp-tools-13.1-systemd.tar.xz .

- Restore
cd $LFS
rm -rf ./*
tar -xpf $HOME/lfs-temp-tools-13.1-systemd.tar.xz

# ################################################
## Chapter 8. Installing Basic System Software
# ################################################

## 8.1 Introduction

# In general, the LFS editors discourage building and installing static libraries. Most static libraries have been made obsolete in a modern Linux system. In addition, linking a static library into a program can be detrimental. If an update to the library is needed to remove a security problem, every program that uses the static library will need to be relinked with the new library. Since the use of static libraries is not always obvious, the relevant programs (and the procedures needed to do the linking) may not even be known.

# The procedures in this chapter remove or disable installation of most static libraries. Usually this is done by passing a --disable-static option to configure. In other cases, alternate means are needed. In a few cases, especially Glibc and GCC, the use of static libraries remains an essential feature of the package building process.

# install packages

8.1 Introduction
8.2 Package Management
#---------------------------
8.3 Man-pages-6.18
8.4 Iana-Etc-20260805
8.5 Glibc-2.44
8.6 Zlib-1.3.2
8.7 Bzip2-1.0.8
8.8 Xz-5.8.3
8.9 Lz4-1.10.0
8.10 Zstd-1.5.7
8.11 File-5.48
8.12 Readline-8.3
8.13 Pcre2-10.47
8.14 M4-1.4.21
8.15 Bc-7.0.3
8.16 Flex-2.6.4
8.17 Tcl-8.6.18
8.18 Expect-5.45.4
8.19 DejaGNU-1.6.3
8.20 Ninja-1.13.2
8.21 Pkgconf-3.0.5
8.22 Binutils-2.47
8.23 GMP-6.3.0
8.24 MPFR-4.2.2
8.25 MPC-1.4.1
8.26 Attr-2.6.0
8.27 Acl-2.4.0
8.28 Libcap-2.78
8.29 Libxcrypt-4.5.2
8.30 Shadow-4.20.2
8.31 Gawk-5.4.1
8.32 GCC-16.2.0
8.33 Ncurses-6.6
8.34 Sed-4.10
8.35 Psmisc-23.7
8.36 Gettext-1.0
8.37 Bison-3.8.2
8.38 Grep-3.12
8.39 Bash-5.3
8.40 Libtool-2.6.2
8.41 GDBM-1.26
8.42 Gperf-3.3
8.43 Expat-2.8.3
8.44 Inetutils-2.8
8.45 Less-704
8.46 Perl-5.44.0
8.47 Autoconf-2.73
8.48 Automake-1.18.1
8.49 OpenSSL-4.0.1
8.50 Libelf from Elfutils-0.195
8.51 Libffi-3.8.0
8.52 Sqlite-3530400
8.53 mpdecimal-4.0.1
8.54 Python-3.14.7
8.55 Flit-Core-4.0.2
8.56 Packaging-26.3
8.57 Wheel-0.48.0
8.58 Setuptools-84.0.0
8.59 Meson-1.12.0
8.60 Kmod-34.2
8.61 Coreutils-9.11
8.62 Diffutils-3.12
8.63 Findutils-4.11.0
8.64 Groff-1.24.1
8.65 GRUB-2.14
8.66 Gzip-1.14
8.67 IPRoute2-7.1.0
8.68 Kbd-2.10.0
8.69 Libpipeline-1.5.8
8.70 Make-4.4.1
8.71 Patch-2.8
8.72 Tar-1.35
8.73 Texinfo-7.3
8.74 Vim-9.2.1025
8.75 MarkupSafe-3.0.3
8.76 Jinja2-3.1.6
8.77 Systemd-261.2
8.78 D-Bus-1.16.2
8.79 Man-DB-2.13.1
8.80 Procps-ng-4.0.7
8.81 Util-linux-2.42.2
8.82 E2fsprogs-1.47.4

# chapter 9 - configuration


## DHCP conf
cat > /etc/systemd/network/10-net-dhcp.network << "EOF"
[Match]
Name=en* eth*

[Network]
DHCP=yes
EOF

systemctl enable systemd-networkd
systemctl enable systemd-resolved
ln -sfv /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf


## HOSTNAME && HOSTS
echo "anajmi" > /etc/hostname

cat > /etc/hosts << "EOF"
127.0.0.1  localhost
127.0.1.1  anajmi
::1        localhost ip6-localhost ip6-loopback
ff02::1    ip6-allnodes
ff02::2    ip6-allrouters
EOF

# LOCALS
cat > /etc/locale.conf << "EOF"
LANG=en_US.UTF-8
EOF


## Disable Screen clearing
mkdir -pv /etc/systemd/system/getty@tty1.service.d
cat > /etc/systemd/system/getty@tty1.service.d/noclear.conf << "EOF"
[Service]
TTYVTDisallocate=no
EOF

## /etc/shells
cat > /etc/shells << "EOF"
/bin/sh
/bin/bash
EOF

systemctl mask tmp.mount



# ###################################################
# Chapter 10
# ###################################################

# ###################################################
# Chapter 10. Install the built LFS system to /dev/sdb
# ###################################################
set -Eeuo pipefail

export LFS="${LFS:-/lfs}"
export LOGIN="${LOGIN:-anajmi}"
export KVER="${KVER:-7.1.8}"
DISK_DEVICE="${DISK_DEVICE:-/dev/sdb}"
BOOT_PART="${BOOT_PART:-${DISK_DEVICE}1}"
SWAP_PART="${SWAP_PART:-${DISK_DEVICE}2}"
ROOT_PART="${ROOT_PART:-${DISK_DEVICE}3}"
JOBS="${JOBS:-$(nproc)}"
LFS_ARCHIVE="${LFS_ARCHIVE:-${HOME}/lfs-final-system.tar.xz}"

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

[[ $EUID -eq 0 ]] || fail "Run setup.sh as root."
[[ "$LOGIN" =~ ^[a-z_][a-z0-9_-]*$ ]] || fail "LOGIN must be a lowercase Linux username."
[[ -d "$LFS/usr" && -d "$LFS/etc" ]] || fail "$LFS does not contain the built LFS system."
[[ -f "$LFS/sources/linux-$KVER.tar.xz" ]] || fail "Missing $LFS/sources/linux-$KVER.tar.xz."
[[ -b "$DISK_DEVICE" ]] || fail "$DISK_DEVICE is not an attached block device."
[[ -b "$BOOT_PART" && -b "$SWAP_PART" && -b "$ROOT_PART" ]] ||
  fail "Prepare $BOOT_PART (ext4), $SWAP_PART (swap), and $ROOT_PART (ext4) manually."

disk_name="${DISK_DEVICE##*/}"
for partition in "$BOOT_PART" "$SWAP_PART" "$ROOT_PART"; do
  [[ "$(lsblk -dnro PKNAME "$partition")" == "$disk_name" ]] ||
    fail "$partition is not a partition of $DISK_DEVICE."
done

[[ "$(lsblk -dnro PTTYPE "$DISK_DEVICE")" == "dos" ]] ||
  fail "Legacy BIOS mode requires an MBR/DOS partition table for this three-partition layout."
[[ "$(blkid -o value -s TYPE "$BOOT_PART")" == "ext4" ]] ||
  fail "$BOOT_PART must already contain an ext4 filesystem."
[[ "$(blkid -o value -s TYPE "$ROOT_PART")" == "ext4" ]] ||
  fail "$ROOT_PART must already contain an ext4 filesystem."
[[ "$(blkid -o value -s TYPE "$SWAP_PART")" == "swap" ]] ||
  fail "$SWAP_PART must already be initialized as swap."

LFS_ARCHIVE="$(realpath -m "$LFS_ARCHIVE")"
case "$LFS_ARCHIVE" in
  "$LFS"/*) fail "LFS_ARCHIVE must be outside $LFS so mounting the target cannot hide it." ;;
esac
[[ ! -e "$LFS_ARCHIVE" ]] || fail "$LFS_ARCHIVE already exists; choose a different LFS_ARCHIVE path."
! mountpoint -q "$LFS" || fail "$LFS is already a mountpoint; use a separate build directory."

for path in "$LFS/dev" "$LFS/proc" "$LFS/sys" "$LFS/run"; do
  ! mountpoint -q "$path" || fail "Unmount $path before finalizing the disk."
done
for partition in "$BOOT_PART" "$SWAP_PART" "$ROOT_PART"; do
  ! findmnt -rn -S "$partition" >/dev/null ||
    fail "$partition is already mounted; unmount it before finalizing."
done

mkdir -p "$(dirname "$LFS_ARCHIVE")"
printf 'Saving the completed LFS tree to %s...\n' "$LFS_ARCHIVE"
tar -cJpf "$LFS_ARCHIVE" -C "$LFS" .

mkdir -p "$LFS"
mount "$ROOT_PART" "$LFS"
unexpected_entry="$(find "$LFS" -mindepth 1 -maxdepth 1 ! -name lost+found -print -quit)"
[[ -z "$unexpected_entry" ]] ||
  fail "$ROOT_PART is not empty (found $unexpected_entry); refusing to overwrite its contents."
tar -xJpf "$LFS_ARCHIVE" -C "$LFS"

mkdir -p "$LFS/boot"
mount "$BOOT_PART" "$LFS/boot"

root_uuid="$(blkid -s UUID -o value "$ROOT_PART")"
boot_uuid="$(blkid -s UUID -o value "$BOOT_PART")"
root_partuuid="$(blkid -s PARTUUID -o value "$ROOT_PART")"
[[ -n "$root_uuid" && -n "$boot_uuid" && -n "$root_partuuid" ]] ||
  fail "Could not read UUIDs for the prepared LFS partitions."

cat > "$LFS/etc/fstab" <<EOF
# device       mountpoint  type  options   dump  pass
UUID=$root_uuid  /          ext4  defaults  1     1
UUID=$boot_uuid  /boot      ext4  defaults  1     2
UUID=$(blkid -s UUID -o value "$SWAP_PART")  swap  swap  pri=1  0  0
EOF

cleanup_mounts() {
  set +e
  for path in "$LFS/run" "$LFS/sys" "$LFS/proc" "$LFS/dev"; do
    mountpoint -q "$path" && umount -R "$path"
  done
}
trap cleanup_mounts EXIT

mkdir -p "$LFS/dev" "$LFS/proc" "$LFS/sys" "$LFS/run" "$LFS/boot/grub"
mount --rbind /dev "$LFS/dev"
mount --make-rslave "$LFS/dev"
mount -t proc proc "$LFS/proc"
mount --rbind /sys "$LFS/sys"
mount --make-rslave "$LFS/sys"
mount -t tmpfs tmpfs "$LFS/run"

# Keep kernel, bootloader, and account changes inside the installed LFS root.
chroot "$LFS" /usr/bin/env -i \
  HOME=/root \
  TERM="${TERM:-linux}" \
  PATH=/usr/bin:/usr/sbin \
  LOGIN="$LOGIN" \
  KVER="$KVER" \
  DISK_DEVICE="$DISK_DEVICE" \
  ROOT_PARTUUID="$root_partuuid" \
  BOOT_UUID="$boot_uuid" \
  JOBS="$JOBS" \
  /bin/bash --login -c '
set -Eeuo pipefail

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
scripts/config --enable ATA
scripts/config --enable SCSI
scripts/config --enable BLK_DEV_SD
scripts/config --enable SATA_AHCI
scripts/config --enable EXT4_FS
scripts/config --enable E1000
scripts/config --enable E1000E
make olddefconfig
make menuconfig
scripts/config --disable LOCALVERSION_AUTO
scripts/config --set-str LOCALVERSION "-$LOGIN"
scripts/config --enable DEVTMPFS
scripts/config --enable DEVTMPFS_MOUNT
scripts/config --enable ATA
scripts/config --enable SCSI
scripts/config --enable BLK_DEV_SD
scripts/config --enable SATA_AHCI
scripts/config --enable EXT4_FS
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
if getent passwd tester >/dev/null; then
  userdel --remove tester
fi
if ! getent group "$LOGIN" >/dev/null; then
  groupadd "$LOGIN"
fi
if ! id "$LOGIN" >/dev/null 2>&1; then
  useradd --create-home --gid "$LOGIN" --shell /bin/bash \
    --groups wheel,audio,video,input "$LOGIN"
fi

printf "Set the password for the new LFS user %s:\n" "$LOGIN"
passwd "$LOGIN"
printf "Set the root password for the new LFS system:\n"
passwd root
'

cleanup_mounts
trap - EXIT
printf '\nLFS finalization completed.\n'
printf 'The prepared disk was not partitioned or formatted.\n'
printf 'Boot in legacy BIOS mode from %s.\n' "$DISK_DEVICE"
printf 'The final LFS login is %s; the temporary build account remains in the build environment only.\n' "$LOGIN"

