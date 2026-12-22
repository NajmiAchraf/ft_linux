#!/usr/bin/env bash
# ft_linux_chapter8.sh -- LFS Chapter 8 "Installing Basic System Software", automated.
#
# Runs INSIDE the LFS chroot (setup.sh build-chapter8 copies it to /root and runs it).
# Commands are taken from the Chapter 8 text (8.3 - 8.85), in book order, with:
#   * test suites skipped (they are optional and take many hours);
#   * no hard-coded package versions: tarballs are found by glob in /sources and the
#     version is exposed as $V (so it works with the 13.1 source set as well);
#   * resumable: finished packages are recorded in /var/lib/ft-linux/chapter8.done,
#     logs go to /var/log/ft-linux-ch8/<package>.log;
#   * interactive steps removed (passwd root, tzselect, exec bash): the root password
#     and timezone are handled by setup.sh (chapter 9/10).
#
# Edition is detected from /sources:
#   sysvinit tarball present -> SysV book (Udev from systemd tarball, Sysklogd, SysVinit,
#                                XML::Parser, Intltool)
#   otherwise                -> systemd book (full Systemd + D-Bus replace the udev-only
#                                section; their commands are NOT in chapter_8.txt, they
#                                follow the LFS systemd book's 8.x pages)
# Optional packages whose tarball is absent are skipped with a warning.
set -Eeuo pipefail

trap 'rc=$?; printf "\n\033[1;31mERROR: Script failed at line %d (exit code %d): %s\033[0m\n" "$LINENO" "$rc" "$BASH_COMMAND" >&2' ERR

SRC=/sources
STATE_DIR=/var/lib/ft-linux
STATE=$STATE_DIR/chapter8.done
LOGDIR=/var/log/ft-linux-ch8
mkdir -p "$STATE_DIR" "$LOGDIR"
touch "$STATE"
export MAKEFLAGS=${MAKEFLAGS:--j$(nproc)}

if [[ -L /dev/shm ]]; then
    mkdir -pv "/$(readlink /dev/shm)"
fi
mountpoint -q /dev/shm || mount -vt tmpfs tmpfs /dev/shm
chmod 1777 /dev/shm


if compgen -G "$SRC/sysvinit-[0-9]*.tar.*" >/dev/null; then EDITION=sysv; else EDITION=systemd; fi
echo "==> Chapter 8, edition: $EDITION, MAKEFLAGS=$MAKEFLAGS"

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33mWARN: %s\033[0m\n' "$*" >&2; }

# patches <prefix> [pattern...]: apply $SRC/<prefix>-*.patch (patterns first, in order, then the rest)
patches() {
    local pre=$1; shift
    local -a done_=() all=()
    local p pat f
    for pat in "$@"; do
        for f in "$SRC/$pre"-*"$pat"*.patch; do
            [[ -e $f ]] || continue
            patch -Np1 -i "$f"; done_+=("$f")
        done
    done
    for f in "$SRC/$pre"-*.patch; do
        [[ -e $f ]] || continue
        for p in "${done_[@]:-}"; do [[ $p == "$f" ]] && continue 2; done
        patch -Np1 -i "$f"
    done
}

# build <tarball-glob> <function> [args]  -- unpack, cd, run, cleanup, record
build() {
    local pat=$1 fn=$2 key tb first dir rc; shift 2
    key=${pat//[^A-Za-z0-9._-]/_}
    if grep -qx "$key" "$STATE"; then log "skip $pat (done)"; return 0; fi
    for tb in "$SRC"/$pat.tar.*; do break; done
    if [[ ! -f $tb ]]; then warn "no tarball for '$pat' in $SRC: package skipped"; return 0; fi

    tar -tf "$tb" >/dev/null || { echo "ERROR: Corrupted tarball $tb" >&2; return 1; }
    first=$(set +o pipefail; tar -tf "$tb" | head -n1)
    dir=${first%%/*}
    V=$(sed -E 's/^[^0-9]*-?([0-9].*)$/\1/' <<<"$dir"); export V
    log "$dir  (V=$V)"
    rm -rf "${SRC:?}/$dir"; tar -xf "$tb" -C "$SRC"
    cd "$SRC/$dir"

    set +e
    (
        set -Eeuo pipefail
        trap 'printf "\n[FAIL] %s failed at line %d: %s\n" "'"$fn"'" "$LINENO" "$BASH_COMMAND" >&2' ERR
        "$fn" "$@"
    ) 2>&1 | tee "$LOGDIR/$key.log"
    rc=${PIPESTATUS[0]}
    set -e

    if (( rc != 0 )); then
        printf '\n\033[1;31m==> BUILD FAILED: %s (exit code %d)\033[0m\n' "$dir" "$rc" >&2
        printf '\033[1;31m==> Full log: %s/%s.log\033[0m\n' "$LOGDIR" "$key" >&2
        tail -n 20 "$LOGDIR/$key.log" >&2
        exit "$rc"
    fi

    cd "$SRC"; rm -rf "${SRC:?}/$dir"
    echo "$key" >> "$STATE"
}


# std [configure args]: ./configure --prefix=/usr ...; make; make install
std() { ./configure --prefix=/usr "$@"; make; make install; }
pip_pkg() {
    pip3 wheel -w dist --no-cache-dir --no-build-isolation --no-deps "$PWD"
    pip3 install --no-index --find-links dist "$1"
}

# ---------------------------------------------------------------- 8.3 - 8.5
pkg_man_pages() { rm -v man3/crypt*; make -R GIT=false prefix=/usr install; }
pkg_iana_etc()  { cp services protocols /etc; }

pkg_glibc() {
    patches glibc fhs
    sed -e '/unistd.h/i #include <string.h>' \
        -e '/libc_rwlock_init/c\
__libc_rwlock_define_initialized (, reset_lock);\
memcpy (&lock, &reset_lock, sizeof (lock));' \
        -i stdlib/abort.c
    mkdir -v build; cd build
    echo "rootsbindir=/usr/sbin" > configparms
    ../configure --prefix=/usr --disable-werror --disable-nscd \
        libc_cv_slibdir=/usr/lib --enable-stack-protector=strong --enable-kernel=5.4
    make
    touch /etc/ld.so.conf
    sed '/test-installation/s@$(PERL)@echo not running@' -i ../Makefile
    make install
    sed '/RTLDLIST=/s@/usr@@g' -i /usr/bin/ldd

    # minimum set of locales (book: "will install the minimum set of locales")
    localedef -i C -f UTF-8 C.UTF-8
    localedef -i cs_CZ -f UTF-8 cs_CZ.UTF-8
    localedef -i de_DE -f ISO-8859-1 de_DE
    localedef -i de_DE@euro -f ISO-8859-15 de_DE@euro
    localedef -i de_DE -f UTF-8 de_DE.UTF-8
    localedef -i el_GR -f ISO-8859-7 el_GR
    localedef -i en_GB -f ISO-8859-1 en_GB
    localedef -i en_GB -f UTF-8 en_GB.UTF-8
    localedef -i en_HK -f ISO-8859-1 en_HK
    localedef -i en_PH -f ISO-8859-1 en_PH
    localedef -i en_US -f ISO-8859-1 en_US
    localedef -i en_US -f UTF-8 en_US.UTF-8
    localedef -i es_ES -f ISO-8859-15 es_ES@euro
    localedef -i es_MX -f ISO-8859-1 es_MX
    localedef -i fa_IR -f UTF-8 fa_IR
    localedef -i fr_FR -f ISO-8859-1 fr_FR
    localedef -i fr_FR@euro -f ISO-8859-15 fr_FR@euro
    localedef -i fr_FR -f UTF-8 fr_FR.UTF-8
    localedef -i is_IS -f ISO-8859-1 is_IS
    localedef -i is_IS -f UTF-8 is_IS.UTF-8
    localedef -i it_IT -f ISO-8859-1 it_IT
    localedef -i it_IT -f ISO-8859-15 it_IT@euro
    localedef -i it_IT -f UTF-8 it_IT.UTF-8
    localedef -i ja_JP -f EUC-JP ja_JP
    localedef -i ja_JP -f UTF-8 ja_JP.UTF-8
    localedef -i nl_NL@euro -f ISO-8859-15 nl_NL@euro
    localedef -i ru_RU -f KOI8-R ru_RU.KOI8-R
    localedef -i ru_RU -f UTF-8 ru_RU.UTF-8
    localedef -i se_NO -f UTF-8 se_NO.UTF-8
    localedef -i ta_IN -f UTF-8 ta_IN.UTF-8
    localedef -i tr_TR -f UTF-8 tr_TR.UTF-8
    localedef -i zh_CN -f GB18030 zh_CN.GB18030
    localedef -i zh_HK -f BIG5-HKSCS zh_HK.BIG5-HKSCS
    localedef -i zh_TW -f UTF-8 zh_TW.UTF-8

if [[ $EDITION == sysv ]]; then
cat > /etc/nsswitch.conf << "EOF"
# Begin /etc/nsswitch.conf

passwd: files
group: files
shadow: files

hosts: files dns
networks: files

protocols: files
services: files
ethers: files
rpc: files

# End /etc/nsswitch.conf
EOF
else
cat > /etc/nsswitch.conf << "EOF"
# Begin /etc/nsswitch.conf

passwd: files systemd
group: files systemd
shadow: files systemd

hosts: mymachines resolve [!UNAVAIL=return] files myhostname dns
networks: files

protocols: files
services: files
ethers: files
rpc: files

# End /etc/nsswitch.conf
EOF
fi

    # time zone data (tarball is extracted in the build tree, as in the book)
    mkdir -v tz; cd tz
    tar -xf "$SRC"/tzdata*.tar.*
    ZONEINFO=/usr/share/zoneinfo
    mkdir -pv $ZONEINFO/{posix,right}
    for tz in etcetera southamerica northamerica europe africa antarctica \
              asia australasia backward; do
        zic -L /dev/null   -d $ZONEINFO       ${tz}
        zic -L /dev/null   -d $ZONEINFO/posix ${tz}
        zic -L leapseconds -d $ZONEINFO/right ${tz}
    done
    cp -v zone.tab zone1970.tab iso3166.tab $ZONEINFO
    zic -d $ZONEINFO -p America/New_York
    unset ZONEINFO tz
    # /etc/localtime is created by setup.sh (chapter 9) from $TIMEZONE; default to UTC here
    [[ -e /etc/localtime ]] || ln -sfv /usr/share/zoneinfo/UTC /etc/localtime

cat > /etc/ld.so.conf << "EOF"
# Begin /etc/ld.so.conf
/usr/local/lib
/opt/lib

EOF
cat >> /etc/ld.so.conf << "EOF"
# Add an include directory
include /etc/ld.so.conf.d/*.conf

EOF
    mkdir -pv /etc/ld.so.conf.d
}

# ---------------------------------------------------------------- 8.6 - 8.19
pkg_zlib() { std; rm -fv /usr/lib/libz.a; }

pkg_bzip2() {
    patches bzip2 install_docs
    sed -i 's@\(ln -s -f \)$(PREFIX)/bin/@\1@' Makefile
    sed -i "s@(PREFIX)/man@(PREFIX)/share/man@g" Makefile
    make -f Makefile-libbz2_so
    make clean
    make
    make PREFIX=/usr install
    cp -av libbz2.so.* /usr/lib
    ln -sfv "$(basename /usr/lib/libbz2.so.1.0.*)" /usr/lib/libbz2.so
    cp -v bzip2-shared /usr/bin/bzip2
    for i in /usr/bin/{bzcat,bunzip2}; do ln -sfv bzip2 $i; done
    rm -fv /usr/lib/libbz2.a
}

pkg_xz()   { std --disable-static --docdir=/usr/share/doc/xz-$V; }
pkg_lz4()  { make BUILD_STATIC=no PREFIX=/usr; make BUILD_STATIC=no PREFIX=/usr install; }
pkg_zstd() { make prefix=/usr; make prefix=/usr install; rm -v /usr/lib/libzstd.a; }

pkg_readline() {
    patches readline
    sed -i '/MV.*old/d' Makefile.in
    sed -i '/{OLDSUFF}/c:' support/shlib-install
    sed -i 's/-Wl,-rpath,[^ ]*//' support/shobj-conf
    ./configure --prefix=/usr --disable-static --with-curses --docdir=/usr/share/doc/readline-$V
    make SHLIB_LIBS="-lncursesw"
    make install
    install -v -m644 doc/*.{ps,pdf,html,dvi} /usr/share/doc/readline-$V
}

pkg_bc() { CC='gcc -std=c99' ./configure --prefix=/usr -G -O3 -r; make; make install; }

pkg_flex() {
    std --docdir=/usr/share/doc/flex-$V --disable-static
    ln -sfv flex /usr/bin/lex
    ln -sfv flex.1 /usr/share/man/man1/lex.1
}

pkg_tcl() {
    local mm p d
    SRCDIR=$(pwd)
    cd unix
    ./configure --prefix=/usr --mandir=/usr/share/man --disable-rpath
    make
    mm=$(sed -n "s/^TCL_VERSION='\(.*\)'/\1/p" tclConfig.sh)
    sed -e "s|$SRCDIR/unix|/usr/lib|" -e "s|$SRCDIR|/usr/include|" -i tclConfig.sh
    for p in tdbc itcl; do            # book hard-codes tdbc1.1.10 / itcl4.3.2: use what is unpacked
        d=$(cd pkgs && echo "$p"[0-9]*)
        sed -e "s|$SRCDIR/unix/pkgs/$d|/usr/lib/$d|" \
            -e "s|$SRCDIR/pkgs/$d/generic|/usr/include|" \
            -e "s|$SRCDIR/pkgs/$d/library|/usr/lib/tcl$mm|" \
            -e "s|$SRCDIR/pkgs/$d|/usr/include|" -i "pkgs/$d/${p}Config.sh"
    done
    unset SRCDIR
    make install
    chmod 644 "/usr/lib/libtclstub$mm.a"
    chmod -v u+w "/usr/lib/libtcl$mm.so"
    make install-private-headers
    ln -sfv "tclsh$mm" /usr/bin/tclsh
    mv /usr/share/man/man3/{Thread,Tcl_Thread}.3
    cd ..
    local html=("$SRC"/tcl*-html.tar.*)
    if [[ -f ${html[0]} ]]; then
        tar -xf "${html[0]}" --strip-components=1
        mkdir -v -p "/usr/share/doc/tcl-$V"
        cp -v -r ./html/* "/usr/share/doc/tcl-$V"
    fi
}

pkg_expect() {
    python3 -c 'from pty import spawn; spawn(["echo", "ok"])'
    patches expect
    ./configure --prefix=/usr --with-tcl=/usr/lib --enable-shared --disable-rpath \
        --mandir=/usr/share/man --with-tclinclude=/usr/include
    make
    make install
    ln -svf "expect$V/libexpect$V.so" /usr/lib
}

pkg_dejagnu() {
    mkdir -v build; cd build
    ../configure --prefix=/usr
    makeinfo --html --no-split -o doc/dejagnu.html ../doc/dejagnu.texi
    makeinfo --plaintext       -o doc/dejagnu.txt  ../doc/dejagnu.texi
    make install
    install -v -dm755  /usr/share/doc/dejagnu-$V
    install -v -m644   doc/dejagnu.{html,txt} /usr/share/doc/dejagnu-$V
}

pkg_pkgconf() {
    std --disable-static --docdir=/usr/share/doc/pkgconf-$V
    ln -sfv pkgconf /usr/bin/pkg-config
    ln -sfv pkgconf.1 /usr/share/man/man1/pkg-config.1
}

# ---------------------------------------------------------------- 8.20 - 8.30
pkg_binutils() {
    mkdir -v build; cd build
    ../configure --prefix=/usr --sysconfdir=/etc --enable-ld=default --enable-plugins \
        --enable-shared --disable-werror --enable-64-bit-bfd --enable-new-dtags \
        --with-system-zlib --enable-default-hash-style=gnu
    make tooldir=/usr
    make tooldir=/usr install
    rm -rfv /usr/lib/lib{bfd,ctf,ctf-nobfd,gprofng,opcodes,sframe}.a /usr/share/doc/gprofng/
}

pkg_gmp() {
    sed -i '/long long t1;/,+1s/()/(...)/' configure    # compatibility with gcc-15 and later
    ./configure --prefix=/usr --enable-cxx --disable-static --docdir=/usr/share/doc/gmp-$V
    make
    make html
    make install
    make install-html
}

pkg_mpfr() {
    ./configure --prefix=/usr --disable-static --enable-thread-safe --docdir=/usr/share/doc/mpfr-$V
    make; make html; make install; make install-html
}

pkg_mpc() {
    ./configure --prefix=/usr --disable-static --docdir=/usr/share/doc/mpc-$V
    make; make html; make install; make install-html
}

pkg_libcap() {
    sed -i '/install -m.*STA/d' libcap/Makefile
    make prefix=/usr lib=lib
    make prefix=/usr lib=lib install
}

pkg_libxcrypt() {
    # fix 
    sed -i 's/(const char \*)/(char *)/g' /sources/libxcrypt-4.5.2/lib/crypt-sm3-yescrypt.c /sources/libxcrypt-4.5.2/lib/crypt-gost-yescrypt.c
    std --enable-hashes=strong,glibc --enable-obsolete-api=no --disable-static --disable-failure-tokens
    make
    make install
}

pkg_shadow() {
    sed -i 's/groups$(EXEEXT) //' src/Makefile.in
    find man -name Makefile.in -exec sed -i 's/groups\.1 / /'   {} \;
    find man -name Makefile.in -exec sed -i 's/getspnam\.3 / /' {} \;
    find man -name Makefile.in -exec sed -i 's/passwd\.5 / /'   {} \;
    sed -e 's:#ENCRYPT_METHOD DES:ENCRYPT_METHOD YESCRYPT:' \
        -e 's:/var/spool/mail:/var/mail:' \
        -e '/PATH=/{s@/sbin:@@;s@/bin:@@}' -i etc/login.defs
    touch /usr/bin/passwd
    ./configure --sysconfdir=/etc --disable-static --with-{b,yes}crypt \
        --without-libbsd --disable-logind --with-group-name-max-length=32
    make
    make exec_prefix=/usr install
    make -C man install-man
    pwconv
    grpconv
    mkdir -p /etc/default
    useradd -D --gid 999
    sed -i '/MAIL/s/yes/no/' /etc/default/useradd
    # "passwd root" is interactive: the root password is set by setup.sh (chapter 10)
}

pkg_gcc() {
    case $(uname -m) in
      x86_64) sed -e '/m64=/s/lib64/lib/' -i.orig gcc/config/i386/t-linux64 ;;
    esac
    mkdir -v build; cd build
    ../configure --prefix=/usr LD=ld --enable-languages=c,c++ --enable-default-pie \
        --enable-default-ssp --enable-host-pie --disable-multilib --disable-bootstrap \
        --disable-fixincludes --with-system-zlib
    make
    make install
    chown -v -R root:root "/usr/lib/gcc/$(gcc -dumpmachine)/$V/include"{,-fixed}
    ln -svfr /usr/bin/cpp /usr/lib
    ln -sfv gcc.1 /usr/share/man/man1/cc.1
    mkdir -pv /usr/lib/bfd-plugins
    ln -sfv "../../libexec/gcc/$(gcc -dumpmachine)/$V/liblto_plugin.so" /usr/lib/bfd-plugins/
    # sanity checks from the book (the first must succeed)
    echo 'int main(){}' | cc -x c - -v -Wl,--verbose &> dummy.log
    readelf -l a.out | grep ': /lib'
    grep -E -o '/usr/lib.*/S?crt[1in].*succeeded' dummy.log
    grep -B4 '^ /usr/include' dummy.log
    grep 'SEARCH.*/usr/lib' dummy.log | sed 's|; |\n|g'
    grep "/lib.*/libc.so.6 " dummy.log
    grep found dummy.log
    rm -v a.out dummy.log
    mkdir -pv /usr/share/gdb/auto-load/usr/lib
    mv -v /usr/lib/*gdb.py /usr/share/gdb/auto-load/usr/lib
}

# ---------------------------------------------------------------- 8.30 - 8.45
pkg_ncurses() {
    ./configure --prefix=/usr --mandir=/usr/share/man --with-shared --without-debug \
        --without-normal --with-cxx-shared --enable-pc-files \
        --with-pkg-config-libdir=/usr/lib/pkgconfig
    make
    make DESTDIR=$PWD/dest install
    install -vm755 dest/usr/lib/libncursesw.so.6.* /usr/lib
    rm -v dest/usr/lib/libncursesw.so.6.*
    sed -e 's/^#if.*XOPEN.*$/#if 1/' -i dest/usr/include/curses.h
    cp -av dest/* /
    for lib in ncurses form panel menu ; do
        ln -sfv lib${lib}w.so /usr/lib/lib${lib}.so
        ln -sfv ${lib}w.pc    /usr/lib/pkgconfig/${lib}.pc
    done
    ln -sfv libncursesw.so /usr/lib/libcurses.so
    cp -v -R doc -T /usr/share/doc/ncurses-$V
    # non-wide-character ABI 5 libraries
    make distclean
    ./configure --prefix=/usr --with-shared --without-normal --without-debug \
        --without-cxx-binding --with-abi-version=5
    make sources libs
    cp -av lib/lib*.so.5* /usr/lib
}

pkg_sed() {
    std
    make html
    install -d -m755 /usr/share/doc/sed-$V
    install -m644 doc/sed.html /usr/share/doc/sed-$V
}

pkg_gettext() { std --disable-static --docdir=/usr/share/doc/gettext-$V; chmod -v 0755 /usr/lib/preloadable_libintl.so; }
pkg_grep()    { std; }
pkg_bash()    { patches bash; std --without-bash-malloc --with-installed-readline --docdir=/usr/share/doc/bash-$V; }
pkg_libtool() { std; rm -fv /usr/lib/libltdl.a; }
pkg_expat()   { std --disable-static --docdir=/usr/share/doc/expat-$V; install -v -m644 doc/*.{html,css} /usr/share/doc/expat-$V; }

pkg_inetutils() {
    sed -i 's/def HAVE_TERMCAP_TGETENT/ 1/' telnet/telnet.c
    std --bindir=/usr/bin --localstatedir=/var --disable-logger --disable-whois \
        --disable-rcp --disable-rexec --disable-rlogin --disable-rsh --disable-servers
    mv -v /usr/{,s}bin/ifconfig
}

pkg_perl() {
    local mm=${V%.*}
    export BUILD_ZLIB=False BUILD_BZIP2=0
    sh Configure -des \
        -D prefix=/usr -D vendorprefix=/usr \
        -D privlib=/usr/lib/perl5/$mm/core_perl -D archlib=/usr/lib/perl5/$mm/core_perl \
        -D sitelib=/usr/lib/perl5/$mm/site_perl -D sitearch=/usr/lib/perl5/$mm/site_perl \
        -D vendorlib=/usr/lib/perl5/$mm/vendor_perl -D vendorarch=/usr/lib/perl5/$mm/vendor_perl \
        -D man1dir=/usr/share/man/man1 -D man3dir=/usr/share/man/man3 \
        -D pager="/usr/bin/less -isR" -D useshrplib -D usethreads
    make
    make install
    unset BUILD_ZLIB BUILD_BZIP2
}

pkg_xml_parser() { perl Makefile.PL; make; make install; }

pkg_intltool() {
    sed -i 's:\\\${:\\\$\\{:' intltool-update.in
    std
    install -v -Dm644 doc/I18N-HOWTO /usr/share/doc/intltool-$V/I18N-HOWTO
}

# ---------------------------------------------------------------- 8.46 - 8.58
pkg_openssl() {
    ./config --prefix=/usr --openssldir=/etc/ssl --libdir=lib shared zlib-dynamic
    make
    sed -i '/INSTALL_LIBS/s/libcrypto.a libssl.a//' Makefile
    make MANSUFFIX=ssl install
    mv -v /usr/share/doc/openssl /usr/share/doc/openssl-$V
    cp -vfr doc/* /usr/share/doc/openssl-$V
}

pkg_libelf() {
    ./configure --prefix=/usr --disable-debuginfod --enable-libdebuginfod=dummy
    make
    make -C libelf install
    install -vm644 config/libelf.pc /usr/lib/pkgconfig
    rm -fv /usr/lib/libelf.a
}

# book uses --with-gcc-arch=native; generic x86-64 keeps the disk bootable on any VM CPU
pkg_libffi() { std --disable-static --with-gcc-arch=x86-64; }

pkg_sqlite() {      # present in the 13.1 list (not in the 12.4 text): BLFS-style flags
    std --disable-static --enable-fts{4,5} \
        CPPFLAGS="-D SQLITE_ENABLE_COLUMN_METADATA=1 -D SQLITE_ENABLE_UNLOCK_NOTIFY=1 \
                  -D SQLITE_ENABLE_DBSTAT_VTAB=1 -D SQLITE_SECURE_DELETE=1"
}

pkg_python() {
    patches Python

    ./configure --prefix=/usr \
                --enable-shared \
                --with-system-expat \
                --without-static-libpython

    make
    make -j1 COMPILEALL_OPT="-j1" install

    cat > /etc/pip.conf << "EOF"
[global]
root-user-action = ignore
disable-pip-version-check = true
EOF

    shopt -s nullglob
    local docs=("$SRC"/python-*-docs-html.tar.*)
    shopt -u nullglob

    if (( ${#docs[@]} > 0 )); then
        install -v -dm755 "/usr/share/doc/python-$V/html"
        tar --strip-components=1 \
            --no-same-owner \
            --no-same-permissions \
            -C "/usr/share/doc/python-$V/html" \
            -xvf "${docs[0]}"
    fi
}



pkg_ninja() {
    export NINJAJOBS=${NINJAJOBS:-4}
    sed -i '/int Guess/a \
int   j = 0;\
char* jobs = getenv( "NINJAJOBS" );\
if ( jobs != NULL ) j = atoi( jobs );\
if ( j > 0 ) return j;\
' src/ninja.cc
    python3 configure.py --bootstrap --verbose
    install -vm755 ninja /usr/bin/
    install -vDm644 misc/bash-completion /usr/share/bash-completion/completions/ninja
    install -vDm644 misc/zsh-completion  /usr/share/zsh/site-functions/_ninja
}

pkg_meson() {
    pip_pkg meson
    install -vDm644 data/shell-completions/bash/meson /usr/share/bash-completion/completions/meson
    install -vDm644 data/shell-completions/zsh/_meson  /usr/share/zsh/site-functions/_meson
}

pkg_kmod() {
    mkdir -p build; cd build
    meson setup --prefix=/usr .. --buildtype=release -D manpages=false
    ninja
    ninja install
}

# ---------------------------------------------------------------- 8.59 - 8.73
pkg_coreutils() {
    patches coreutils upstream_fix i18n
    autoreconf -fv
    automake -af
    FORCE_UNSAFE_CONFIGURE=1 ./configure --prefix=/usr --enable-no-install-program=kill,uptime
    make
    make install
    mv -v /usr/bin/chroot /usr/sbin
    mv -v /usr/share/man/man1/chroot.1 /usr/share/man/man8/chroot.8
    sed -i 's/"1"/"8"/' /usr/share/man/man8/chroot.8
}

pkg_gawk() {
    sed -i 's/extras//' Makefile.in
    ./configure --prefix=/usr
    make
    rm -f /usr/bin/gawk-$V
    make install
    ln -sfv gawk.1 /usr/share/man/man1/awk.1
    install -vDm644 doc/{awkforai.txt,*.{eps,pdf,jpg}} -t /usr/share/doc/gawk-$V
}

pkg_groff() { PAGE=${PAGE:-A4} ./configure --prefix=/usr; make; make install; }

pkg_grub() {
    unset {C,CPP,CXX,LD}FLAGS
    echo depends bli part_gpt > grub-core/extra_deps.lst
    TARGET_LDFLAGS="-Wl,--no-rosegment,--build-id=none" \
        std --sysconfdir=/etc --disable-efiemu --disable-werror
    if [[ -e /etc/bash_completion.d/grub ]]; then
        mv -v /etc/bash_completion.d/grub /usr/share/bash-completion/completions
    fi
}

pkg_iproute2() {
    sed -i /ARPD/d Makefile
    rm -fv man/man8/arpd.8
    make NETNS_RUN_DIR=/run/netns
    make SBINDIR=/usr/sbin install
    install -vDm644 COPYING README* -t /usr/share/doc/iproute2-$V
}

pkg_kbd() {
    patches kbd backspace
    std --disable-vlock
    cp -R -v docs/doc -T /usr/share/doc/kbd-$V
}

pkg_tar() {
    patches tar

    # Fix symbol collision with newer libacl (<sys/acl.h> defines acl_*_at)
    sed -i -e 's/acl_get_file_at/tar_acl_get_file_at/g' \
           -e 's/acl_set_file_at/tar_acl_set_file_at/g' \
           -e 's/acl_delete_def_file_at/tar_acl_delete_def_file_at/g' \
           src/xattrs.c

    FORCE_UNSAFE_CONFIGURE=1 std
    make -C doc install-html docdir=/usr/share/doc/tar-$V
}

pkg_texinfo() {
    if compgen -G "tp/Texinfo/Convert/*.pm" >/dev/null; then
        sed 's/! $output_file eq/$output_file ne/' -i tp/Texinfo/Convert/*.pm
    fi
    std
    make TEXMF=/usr/share/texmf install-tex
    pushd /usr/share/info
        rm -fv dir
        for f in *; do install-info "$f" dir 2>/dev/null || true; done
    popd
}

pkg_vim() {
    echo '#define SYS_VIMRC_FILE "/etc/vimrc"' >> src/feature.h
    std
    ln -sfv vim /usr/bin/vi
    for L in /usr/share/man/{,*/}man1/vim.1; do
        [[ -e $L ]] || continue
        ln -sfv vim.1 "$(dirname "$L")/vi.1"
    done
    ln -sfv "../vim/$(basename /usr/share/vim/vim[0-9]*)/doc" "/usr/share/doc/vim-$V"
cat > /etc/vimrc << "EOF"
" Begin /etc/vimrc

" Ensure defaults are set before customizing settings, not after
source $VIMRUNTIME/defaults.vim
let skip_defaults_vim=1

set nocompatible
set backspace=2
set mouse=
syntax on
if (&term == "xterm") || (&term == "putty")
  set background=dark
endif

" End /etc/vimrc
EOF
}

# ---------------------------------------------------------------- 8.76 udev | systemd
pkg_udev() {          # SysV book 8.76: udev only, from the systemd tarball
    sed -e 's/GROUP="render"/GROUP="video"/' -e 's/GROUP="sgx", //' \
        -i rules.d/50-udev-default.rules.in
    sed -i '/systemd-sysctl/s/^/#/' rules.d/99-systemd.rules.in
    sed -e '/NETWORK_DIRS/s/systemd/udev/' -i src/libsystemd/sd-network/network-util.h
    mkdir -p build; cd build
    meson setup .. --prefix=/usr --buildtype=release -D mode=release -D dev-kvm-mode=0660 \
        -D link-udev-shared=false -D logind=false -D vconsole=false
    export udev_helpers=$(grep "'name' :" ../src/udev/meson.build | \
                          awk '{print $3}' | tr -d ",'" | grep -v 'udevadm')
    ninja udevadm systemd-hwdb \
          $(ninja -n | grep -Eo '(src/(lib)?udev|rules.d|hwdb.d)/[^ ]*') \
          $(realpath libudev.so --relative-to .) \
          $udev_helpers
    install -vm755 -d {/usr/lib,/etc}/udev/{hwdb.d,rules.d,network}
    install -vm755 -d /usr/{lib,share}/pkgconfig
    install -vm755 udevadm                             /usr/bin/
    install -vm755 systemd-hwdb                        /usr/bin/udev-hwdb
    ln      -svfn  ../bin/udevadm                      /usr/sbin/udevd
    cp      -av    libudev.so{,*[0-9]}                 /usr/lib/
    install -vm644 ../src/libudev/libudev.h            /usr/include/
    install -vm644 src/libudev/*.pc                    /usr/lib/pkgconfig/
    install -vm644 src/udev/*.pc                       /usr/share/pkgconfig/
    install -vm644 ../src/udev/udev.conf               /etc/udev/
    install -vm644 rules.d/* ../rules.d/README         /usr/lib/udev/rules.d/
    install -vm644 $(find ../rules.d/*.rules \
                          -not -name '*power-switch*') /usr/lib/udev/rules.d/
    install -vm644 hwdb.d/*  ../hwdb.d/{*.hwdb,README} /usr/lib/udev/hwdb.d/
    install -vm755 $udev_helpers                       /usr/lib/udev
    install -vm644 ../network/99-default.link          /usr/lib/udev/network
    tar -xvf "$SRC"/udev-lfs-*.tar.xz
    make -f udev-lfs-*/Makefile.lfs install
    local mp=("$SRC"/systemd-man-pages-*.tar.*)
    tar -xf "${mp[0]}" --no-same-owner --strip-components=1 \
        -C /usr/share/man --wildcards '*/udev*' '*/libudev*' \
                                      '*/systemd.link.5' \
                                      '*/systemd-'{hwdb,udevd.service}.8
    sed 's|systemd/network|udev/network|' /usr/share/man/man5/systemd.link.5 \
        > /usr/share/man/man5/udev.link.5
    sed 's/systemd\(\\\?-\)/udev\1/' /usr/share/man/man8/systemd-hwdb.8 \
        > /usr/share/man/man8/udev-hwdb.8
    sed 's|lib.*udevd|sbin/udevd|' /usr/share/man/man8/systemd-udevd.service.8 \
        > /usr/share/man/man8/udevd.8
    rm /usr/share/man/man*/systemd*
    unset udev_helpers
    udev-hwdb update
}

pkg_systemd() {       # systemd book (NOT in chapter_8.txt): full systemd replaces udev-only
    sed -e 's/GROUP="render"/GROUP="video"/' -e 's/GROUP="sgx", //' \
        -i rules.d/50-udev-default.rules.in
    mkdir -p build; cd build
    meson setup .. --prefix=/usr --buildtype=release \
        -D default-dnssec=no -D firstboot=false -D install-tests=false -D ldconfig=false \
        -D sysusers=false -D rpmmacrosdir=no -D homed=disabled -D userdb=false \
        -D man=disabled -D mode=release -D pamconfdir=no -D dev-kvm-mode=0660 \
        -D nobody-group=nogroup -D sysupdate=disabled -D ukify=disabled \
        -D docdir=/usr/share/doc/systemd-$V
    ninja
    ninja install
    local mp=("$SRC"/systemd-man-pages-*.tar.*)
    [[ -f ${mp[0]} ]] && tar -xf "${mp[0]}" --no-same-owner --strip-components=1 -C /usr/share/man
    systemd-machine-id-setup
    systemctl preset-all
}

pkg_dbus() {
    mkdir -p build; cd build
    meson setup --prefix=/usr --buildtype=release --wrap-mode=nofallback ..
    ninja
    ninja install
    ln -sfv /etc/machine-id /var/lib/dbus
}

pkg_mandb() {
    local extra=()
    [[ $EDITION == sysv ]] && extra=(--with-systemdtmpfilesdir= --with-systemdsystemunitdir=)
    std --docdir=/usr/share/doc/man-db-$V --sysconfdir=/etc --disable-setuid \
        --enable-cache-owner=bin --with-browser=/usr/bin/lynx --with-vgrind=/usr/bin/vgrind \
        --with-grap=/usr/bin/grap "${extra[@]}"
}

pkg_procps() {
    local extra=()
    [[ $EDITION == systemd ]] && extra=(--with-systemd)
    std --docdir=/usr/share/doc/procps-ng-$V --disable-static --disable-kill \
        --enable-watch8bit "${extra[@]}"
}

pkg_util_linux() {
    local extra=()
    [[ $EDITION == sysv ]] && extra=(--without-systemd --without-systemdsystemunitdir)
    mkdir -pv /var/lib/hwclock
    touch /etc/fstab
    std --bindir=/usr/bin --libdir=/usr/lib --runstatedir=/run --sbindir=/usr/sbin \
        --disable-chfn-chsh --disable-login --disable-nologin --disable-su \
        --disable-setpriv --disable-runuser --disable-pylibmount --disable-liblastlog2 \
        --disable-static --without-python "${extra[@]}" \
        ADJTIME_PATH=/var/lib/hwclock/adjtime --docdir=/usr/share/doc/util-linux-$V
}

pkg_e2fsprogs() {
    mkdir -v build; cd build
    ../configure --prefix=/usr --sysconfdir=/etc --enable-elf-shlibs --disable-libblkid \
        --disable-libuuid --disable-uuidd --disable-fsck
    make
    make install
    rm -fv /usr/lib/{libcom_err,libe2p,libext2fs,libss}.a
    gunzip -v /usr/share/info/libext2fs.info.gz
    install-info --dir-file=/usr/share/info/dir /usr/share/info/libext2fs.info
    makeinfo -o doc/com_err.info ../lib/et/com_err.texinfo
    install -v -m644 doc/com_err.info /usr/share/info
    install-info --dir-file=/usr/share/info/dir /usr/share/info/com_err.info
    sed 's/metadata_csum_seed,//' -i /etc/mke2fs.conf
}

pkg_sysklogd() {
    std --sysconfdir=/etc --runstatedir=/run --without-logger --disable-static \
        --docdir=/usr/share/doc/sysklogd-$V
cat > /etc/syslog.conf << "EOF"
# Begin /etc/syslog.conf

auth,authpriv.* -/var/log/auth.log
*.*;auth,authpriv.none -/var/log/sys.log
daemon.* -/var/log/daemon.log
kern.* -/var/log/kern.log
mail.* -/var/log/mail.log
user.* -/var/log/user.log
*.emerg *

# Do not open any internet ports.
secure_mode 2

# End /etc/syslog.conf
EOF
}

pkg_sysvinit() { patches sysvinit consolidated; make; make install; }

pkg_pcre2()     { std --docdir=/usr/share/doc/pcre2-$V --enable-unicode --enable-jit --enable-pcre2-16 --enable-pcre2-32 --enable-pcre2grep-libz --enable-pcre2grep-libbz2 --enable-pcre2test-libreadline --disable-static; }
pkg_attr()      { std --disable-static --sysconfdir=/etc --docdir=/usr/share/doc/attr-$V; }
pkg_acl()       { std --disable-static --docdir=/usr/share/doc/acl-$V; }
pkg_bison()     { std --docdir=/usr/share/doc/bison-$V; }
pkg_gdbm()      { std --disable-static --enable-libgdbm-compat; }
pkg_gperf()     { std --docdir=/usr/share/doc/gperf-$V; }
pkg_less()      { std --sysconfdir=/etc; }
pkg_automake()  { std --docdir=/usr/share/doc/automake-$V; }
pkg_mpdecimal() { std --disable-static --docdir=/usr/share/doc/mpdecimal-$V; }
pkg_findutils() { std --localstatedir=/var/lib/locate; }

# ================================================================ build order (book order)
build 'man-pages-[0-9]*'     pkg_man_pages
build 'iana-etc-[0-9]*'      pkg_iana_etc
build 'glibc-[0-9]*'         pkg_glibc
build 'zlib-[0-9]*'          pkg_zlib
build 'bzip2-[0-9]*'         pkg_bzip2
build 'xz-[0-9]*'            pkg_xz
build 'lz4-[0-9]*'           pkg_lz4
build 'zstd-[0-9]*'          pkg_zstd
build 'file-[0-9]*'          std
build 'readline-[0-9]*'      pkg_readline
build 'pcre2-[0-9]*'         pkg_pcre2
build 'm4-[0-9]*'            std
build 'bc-[0-9]*'            pkg_bc
build 'flex-[0-9]*'          pkg_flex
build 'tcl[0-9]*-src'        pkg_tcl
build 'expect[0-9]*'         pkg_expect
build 'dejagnu-[0-9]*'       pkg_dejagnu
build 'ninja-[0-9]*'         pkg_ninja
build 'pkgconf-[0-9]*'       pkg_pkgconf
build 'binutils-[0-9]*'      pkg_binutils
build 'gmp-[0-9]*'           pkg_gmp
build 'mpfr-[0-9]*'          pkg_mpfr
build 'mpc-[0-9]*'           pkg_mpc
build 'attr-[0-9]*'          pkg_attr
build 'acl-[0-9]*'           pkg_acl
build 'libcap-[0-9]*'        pkg_libcap
build 'libxcrypt-[0-9]*'     pkg_libxcrypt
build 'shadow-[0-9]*'        pkg_shadow
build 'gawk-[0-9]*'          pkg_gawk
build 'gcc-[0-9]*'           pkg_gcc
build 'ncurses-[0-9]*'       pkg_ncurses
build 'sed-[0-9]*'           pkg_sed
build 'psmisc-[0-9]*'        std
build 'gettext-[0-9]*'       pkg_gettext
build 'bison-[0-9]*'         pkg_bison
build 'grep-[0-9]*'          pkg_grep
build 'bash-[0-9]*'          pkg_bash
build 'libtool-[0-9]*'       pkg_libtool
build 'gdbm-[0-9]*'          pkg_gdbm
build 'gperf-[0-9]*'         pkg_gperf
build 'expat-[0-9]*'         pkg_expat
build 'inetutils-[0-9]*'     pkg_inetutils
build 'less-[0-9]*'          pkg_less
build 'perl-[0-9]*'          pkg_perl
build 'XML-Parser-[0-9]*'    pkg_xml_parser
build 'intltool-[0-9]*'      pkg_intltool
build 'autoconf-[0-9]*'      std
build 'automake-[0-9]*'      pkg_automake
build 'openssl-[0-9]*'       pkg_openssl
build 'elfutils-[0-9]*'      pkg_libelf
build 'libffi-[0-9]*'        pkg_libffi
build 'sqlite-autoconf-[0-9]*' pkg_sqlite
build 'mpdecimal-[0-9]*'     pkg_mpdecimal
build 'Python-[0-9]*'        pkg_python
build 'flit_core-[0-9]*'     pip_pkg flit_core
build 'packaging-[0-9]*'     pip_pkg packaging
build 'wheel-[0-9]*'         pip_pkg wheel
build 'setuptools-[0-9]*'    pip_pkg setuptools
build 'meson-[0-9]*'         pkg_meson
build 'kmod-[0-9]*'          pkg_kmod
build 'coreutils-[0-9]*'     pkg_coreutils
build 'diffutils-[0-9]*'     std
build 'findutils-[0-9]*'     pkg_findutils
build 'groff-[0-9]*'         pkg_groff
build 'grub-[0-9]*'          pkg_grub
build 'gzip-[0-9]*'          std
build 'iproute2-[0-9]*'      pkg_iproute2
build 'kbd-[0-9]*'           pkg_kbd
build 'libpipeline-[0-9]*'   std
build 'make-[0-9]*'          std
build 'patch-[0-9]*'         std
build 'tar-[0-9]*'           pkg_tar
build 'texinfo-[0-9]*'       pkg_texinfo
build 'vim-[0-9]*'           pkg_vim
build '[Mm]arkup[Ss]afe-[0-9]*' pip_pkg MarkupSafe
build '[Jj]inja2-[0-9]*'     pip_pkg Jinja2
if [[ $EDITION == sysv ]]; then
    build 'systemd-[0-9]*'   pkg_udev
else
    build 'systemd-[0-9]*'   pkg_systemd
    build 'dbus-[0-9]*'      pkg_dbus
fi
build 'man-db-[0-9]*'        pkg_mandb
build 'procps-ng-[0-9]*'     pkg_procps
build 'util-linux-[0-9]*'    pkg_util_linux
build 'e2fsprogs-[0-9]*'     pkg_e2fsprogs
build 'sysklogd-[0-9]*'      pkg_sysklogd
build 'sysvinit-[0-9]*'      pkg_sysvinit

# ---------------------------------------------------------------- 8.85 Cleaning up
# (8.84 stripping is optional and skipped: keep debug symbols for gdb/valgrind)
log "8.85 Cleaning up"
rm -rf /tmp/{*,.[!.]*}
find /usr/lib /usr/libexec -name \*.la -delete
find /usr -depth -name "$(uname -m)-lfs-linux-gnu"\* | xargs -r rm -rf
userdel -r tester 2>/dev/null || true
log "Chapter 8 complete."
