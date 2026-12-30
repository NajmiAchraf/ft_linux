#!/usr/bin/env bash
# install_git.sh -- Git and every dependency, following the BLFS 13.1 Git recipe
# book, pages checked: git, curl, rust, cmake, libpsl, libidn2, libunistring, libtasn1,
# p11-kit, make-ca, nghttp2, libarchive, libuv, libssh2.
#
# Dependency chain (build order):
#   libunistring -> libidn2 -> libpsl            (curl: libpsl recommended, security)
#   libtasn1 -> p11-kit -> make-ca               (system CA store; needed by curl/rust/git HTTPS)
#   nghttp2 -> curl                              (rust needs the system cURL, which needs nghttp2)
#   libarchive, libuv -> cmake                   (cmake recommended deps; rust requires cmake)
#   libssh2 (+ required security patch)          (cargo links the system libssh2)
#   rustc/cargo                                  (git can use Rust; NO_RUST=1 otherwise)
#   git
#
# Usage (as root):
#   install_git.sh fetch    download all sources + patches (needs curl or wget; run it on the
#                           host with SRC=/lfs/sources if LFS has no downloader yet)
#   install_git.sh build    build and install everything inside LFS (chroot or booted system)
#   install_git.sh all      fetch (if a downloader exists) then build
#   install_git.sh list     show packages and their state
#   install_git.sh reset <pkg|all>   forget a finished package so it is rebuilt
#
# Environment overrides:
#   SRC=/sources            where tarballs live            BUILD_DIR=$SRC   unpack/build area
#   WITH_RUST=0             skip rustc, build git with NO_RUST=1 (saves ~10 GB and hours)
#   JOBS=N                  parallel jobs (default nproc)  RUST_JOBS=N  jobs for x.py (default
#                           min(JOBS, RAM/2GB))
#   ONLY=pkg  FROM=pkg      build one package / start from a package
#   FORCE=pkg               rebuild a package even if it is recorded as done
#   CA_BUNDLE=/path/file    Mozilla PEM bundle used if make-ca creates no OpenSSL hashes
#   GIT_MANPAGES=0          do not install the prebuilt git man pages
#   KEEP_BUILD=1            keep unpacked source trees after success
#   VER_<pkg>=x.y.z         override a version, e.g. VER_nghttp2=1.70.0 (md5 check is then skipped
#                           unless MD5_<pkg> is also given)
#
# Finished packages are recorded as pkg@version in $STATE (legacy pkg-only entries are accepted);
# logs go to $LOGDIR/<pkg>.log. After any failure, fix the cause and rerun: finished packages skip.
set -Eeuo pipefail

SRC=${SRC:-/sources}
BUILD_DIR=${BUILD_DIR:-$SRC}
STATE_DIR=${STATE_DIR:-/var/lib/blfs-git}
STATE=$STATE_DIR/done
LOGDIR=${LOGDIR:-/var/log/blfs-git}
JOBS=${JOBS:-$(nproc)}
WITH_RUST=${WITH_RUST:-1}
GIT_MANPAGES=${GIT_MANPAGES:-1}
KEEP_BUILD=${KEEP_BUILD:-0}
export MAKEFLAGS="-j$JOBS"

# ----------------------------------------------------------------------------- helpers
c_b=$'\033[1;34m'; c_y=$'\033[1;33m'; c_r=$'\033[1;31m'; c_g=$'\033[1;32m'; c_0=$'\033[0m'
log()  { printf '\n%s==> %s%s\n' "$c_b" "$*" "$c_0"; }
info() { printf '%s    %s%s\n' "$c_g" "$*" "$c_0"; }
warn() { printf '%sWARN: %s%s\n' "$c_y" "$*" "$c_0" >&2; }
die()  { printf '%sERROR: %s%s\n' "$c_r" "$*" "$c_0" >&2; exit 1; }

on_err() {
    local rc=$? line=${1:-?}
    printf '%sERROR: command failed (exit %s) at line %s%s\n' "$c_r" "$rc" "$line" "$c_0" >&2
}
trap 'on_err $LINENO' ERR

# ----------------------------------------------------------------------------- package table
# Versions and MD5 sums from the BLFS 13.1 pages.
declare -A VER=(
    [libunistring]=1.4.2 [libidn2]=2.3.8     [libpsl]=0.23.3    [libtasn1]=4.21.0
    [p11-kit]=0.26.5     [make-ca]=1.16.1    [nghttp2]=1.70.0   [curl]=8.21.0
    [libarchive]=3.8.9   [libuv]=1.52.1      [cmake]=4.4.2      [libssh2]=1.11.1
    [rustc]=1.97.1       [git]=2.55.0
)
declare -A MD5=(
    [libunistring]=e033195d90d0803063f3fecc77148124
    [libidn2]=a8e113e040d57a523684e141970eea7a
    [libpsl]=596df43f3c2a8f1d4a677b032ccbc820
    [libtasn1]=2ee1d9f3aa66f1e308c46a283aa9a8c2
    [p11-kit]=308306e889850bff08fae74ae7897a21
    [make-ca]=bf9cea2d24fc5344d4951b49f275c595
    [nghttp2]=3df2b4b51caa13b76032bfd2d11d4ab2
    [curl]=230131079987135cbe1eadb77a04af57
    [libarchive]=535e3afec5f61d493f0b1b9e8bcf7539
    [libuv]=db711bbe3822dd4fe51fad0cd78baa57
    [cmake]=6911f0379d901db23619413f092b99ef
    [libssh2]=38857d10b5c5deb198d6989dacace2e6
    [rustc]=c6fc3febcd3b1235cf4f00c3e05559b3
    [git]=758c02a1b621cc0868ee0a0d99573e6b
)
ORDER=(libunistring libidn2 libpsl libtasn1 p11-kit make-ca nghttp2 curl
       libarchive libuv cmake libssh2 rustc git)

# user overrides: VER_<name> (dashes -> underscores), MD5_<name>
for _p in "${ORDER[@]}"; do
    _k=${_p//-/_}
    _v_var="VER_$_k"; _m_var="MD5_$_k"
    if [[ -n ${!_v_var:-} ]]; then
        VER[$_p]=${!_v_var}
        unset "MD5[$_p]"
    fi
    if [[ -n ${!_m_var:-} ]]; then MD5[$_p]=${!_m_var}; fi
done
unset _p _k _v_var _m_var

# url_for <pkg>: space separated candidate URLs (first = BLFS URL)
url_for() {
    local p=$1 v=${VER[$1]}
    case $p in
      libunistring) echo "https://ftpmirror.gnu.org/libunistring/libunistring-$v.tar.xz https://ftp.gnu.org/gnu/libunistring/libunistring-$v.tar.xz" ;;
      libidn2)      echo "https://ftpmirror.gnu.org/libidn/libidn2-$v.tar.gz https://ftp.gnu.org/gnu/libidn/libidn2-$v.tar.gz" ;;
      libpsl)       echo "https://github.com/rockdaboot/libpsl/releases/download/$v/libpsl-$v.tar.gz" ;;
      libtasn1)     echo "https://ftpmirror.gnu.org/libtasn1/libtasn1-$v.tar.gz https://ftp.gnu.org/gnu/libtasn1/libtasn1-$v.tar.gz" ;;
      p11-kit)      echo "https://github.com/p11-glue/p11-kit/releases/download/$v/p11-kit-$v.tar.xz" ;;
      make-ca)      echo "https://github.com/lfs-book/make-ca/archive/v$v/make-ca-$v.tar.gz" ;;
      nghttp2)      echo "https://github.com/nghttp2/nghttp2/releases/download/v$v/nghttp2-$v.tar.xz" ;;
      curl)         echo "https://curl.se/download/curl-$v.tar.xz https://github.com/curl/curl/releases/download/curl-${v//./_}/curl-$v.tar.xz" ;;
      libarchive)   echo "https://github.com/libarchive/libarchive/releases/download/v$v/libarchive-$v.tar.xz" ;;
      libuv)        echo "https://dist.libuv.org/dist/v$v/libuv-v$v.tar.gz" ;;
      cmake)        echo "https://cmake.org/files/v${v%.*}/cmake-$v.tar.gz https://github.com/Kitware/CMake/releases/download/v$v/cmake-$v.tar.gz" ;;
      libssh2)      echo "https://www.libssh2.org/download/libssh2-$v.tar.gz https://github.com/libssh2/libssh2/releases/download/libssh2-$v/libssh2-$v.tar.gz" ;;
      rustc)        echo "https://static.rust-lang.org/dist/rustc-$v-src.tar.xz" ;;
      git)          echo "https://www.kernel.org/pub/software/scm/git/git-$v.tar.xz https://mirrors.edge.kernel.org/pub/software/scm/git/git-$v.tar.xz" ;;
    esac
}
file_for() { basename "$(url_for "$1" | cut -d' ' -f1)"; }
# make-ca's GitHub archive URL ends in make-ca-<v>.tar.gz: same basename, fine.

LIBSSH2_PATCH_URL=${LIBSSH2_PATCH_URL:-https://www.linuxfromscratch.org/patches/blfs/13.1/libssh2-${VER[libssh2]}-security_fixes-1.patch}
LIBSSH2_PATCH=libssh2-${VER[libssh2]}-security_fixes-1.patch
GIT_MAN_URL="https://www.kernel.org/pub/software/scm/git/git-manpages-${VER[git]}.tar.xz https://mirrors.edge.kernel.org/pub/software/scm/git/git-manpages-${VER[git]}.tar.xz"
GIT_MAN=git-manpages-${VER[git]}.tar.xz

selected() { # selected <pkg>: is the package part of this run?
    [[ $1 == rustc && $WITH_RUST != 1 ]] && return 1
    return 0
}

valid_package() {
    local package
    for package in "${ORDER[@]}"; do
        [[ $package == "$1" ]] && return 0
    done
    return 1
}

validate_selection() {
    [[ -z ${ONLY:-} ]] || valid_package "$ONLY" || die "unknown package in ONLY: $ONLY"
    [[ -z ${FROM:-} ]] || valid_package "$FROM" || die "unknown package in FROM: $FROM"
    [[ -z ${FORCE:-} ]] || valid_package "$FORCE" || die "unknown package in FORCE: $FORCE"
    [[ -z ${ONLY:-} || -z ${FROM:-} ]] || die "ONLY and FROM cannot be used together"
}

# ----------------------------------------------------------------------------- download
downloader() {
    if command -v curl >/dev/null 2>&1; then echo curl
    elif command -v wget >/dev/null 2>&1; then echo wget
    else echo none; fi
}

dl() { # dl <url> <dest>
    local url=$1 dest=$2 tool; tool=$(downloader)
    case $tool in
      curl) curl -4 -fL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$dest.part" "$url" ;;
      wget) wget -4 -q --tries=3 --timeout=30 -O "$dest.part" "$url" ;;
      none) die "no curl/wget here: run '$0 fetch' on the build host (SRC=/lfs/sources) first" ;;
    esac
    mv -f "$dest.part" "$dest"
}

md5_ok() { # md5_ok <file> <md5|empty>
    [[ -z ${2:-} ]] && return 0
    [[ $(md5sum "$1" | cut -d' ' -f1) == "$2" ]]
}

fetch_one() { # fetch_one <file> "<urls>" <md5>
    local file=$1 urls=$2 md5=${3:-} u dest=$SRC/$1 tries
    if [[ -f $dest ]] && md5_ok "$dest" "$md5"; then info "have $file"; return 0; fi
    [[ -f $dest ]] && { warn "$file failed its MD5 check: downloading again"; rm -f "$dest"; }
    for u in $urls; do
        info "downloading $file from $u"
        if dl "$u" "$dest" 2>/dev/null; then
            if md5_ok "$dest" "$md5"; then
                [[ -z $md5 ]] && warn "$file: no MD5 known, not verified"
                return 0
            fi
            warn "$file from $u has a wrong MD5, trying next source"; rm -f "$dest"
        fi
    done
    die "could not download a valid $file (tried: $urls)"
}

do_fetch() {
    local p
    validate_selection
    mkdir -p "$SRC"
    fix_resolv
    [[ $(downloader) != none ]] || die "neither curl nor wget is installed"
    for p in "${ORDER[@]}"; do
        selected "$p" || continue
        [[ -n ${ONLY:-} && $p != "$ONLY" ]] && continue
        log "fetch $p-${VER[$p]}"
        fetch_one "$(file_for "$p")" "$(url_for "$p")" "${MD5[$p]:-}"
    done
    if [[ -z ${ONLY:-} || $ONLY == libssh2 ]]; then
        fetch_one "$LIBSSH2_PATCH" "$LIBSSH2_PATCH_URL" "${MD5_libssh2_patch:-}"
    fi
    if [[ $GIT_MANPAGES == 1 && ( -z ${ONLY:-} || $ONLY == git ) ]]; then
        fetch_one "$GIT_MAN" "$GIT_MAN_URL" "${MD5_git_manpages:-}"
    fi
    log "all sources present in $SRC"
}

# ----------------------------------------------------------------------------- state
is_done() {
    grep -Fqx "$1@${VER[$1]}" "$STATE" 2>/dev/null ||
        grep -Fqx "$1" "$STATE" 2>/dev/null
}
mark_done() {
    local marker="$1@${VER[$1]}"
    grep -Fqx "$marker" "$STATE" 2>/dev/null || printf '%s\n' "$marker" >> "$STATE"
}

# ----------------------------------------------------------------------------- environment checks
preflight() {
    [[ $(id -u) == 0 ]] || die "run as root"
    mkdir -p "$STATE_DIR" "$LOGDIR" "$BUILD_DIR"; touch "$STATE"
    local t missing=()
    for t in gcc g++ make perl python3 pkgconf tar xz gzip sed awk grep patch install openssl md5sum \
             meson ninja autoconf automake libtool msgfmt; do
        command -v "$t" >/dev/null 2>&1 || missing+=("$t")
    done
    [[ ${#missing[@]} -eq 0 ]] || die "missing LFS tools: ${missing[*]} (chapter 8 incomplete?)"
    local avail
    avail=$(df -Pk "$BUILD_DIR" | awk 'NR==2{print int($4/1048576)}')
    if [[ $WITH_RUST == 1 && ${avail:-0} -lt 14 ]]; then
        die "only ${avail} GB free in $BUILD_DIR: rustc needs ~10 GB (set WITH_RUST=0 to skip it)"
    fi
    [[ ${avail:-0} -ge 3 ]] || die "only ${avail} GB free in $BUILD_DIR"
}

# rust: jobs limited by RAM (BLFS: roughly 2 GB per core)
rust_jobs() {
    local mem_gb j
    mem_gb=$(awk '/MemTotal/{print int($2/1048576)}' /proc/meminfo)
    j=$(( mem_gb / 2 )); [[ $j -lt 1 ]] && j=1; [[ $j -gt $JOBS ]] && j=$JOBS
    echo "${RUST_JOBS:-$j}"
}

# A dangling /etc/resolv.conf (systemd-resolved link inside a chroot) breaks DNS for rust's
# stage0 download and make-ca: use a temporary one and put the link back at exit.
RESOLV_SAVED=
fix_resolv() {
    if [[ -L /etc/resolv.conf && ! -e /etc/resolv.conf ]]; then
        RESOLV_SAVED=$(readlink /etc/resolv.conf)
        rm -f /etc/resolv.conf
        printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /etc/resolv.conf
        info "temporary /etc/resolv.conf (was a dangling link to $RESOLV_SAVED)"
    elif [[ ! -e /etc/resolv.conf ]]; then
        printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /etc/resolv.conf
        RESOLV_SAVED=__none__
    fi
}
restore_resolv() {
    [[ -z $RESOLV_SAVED ]] && return 0
    rm -f /etc/resolv.conf
    [[ $RESOLV_SAVED != __none__ ]] && ln -s "$RESOLV_SAVED" /etc/resolv.conf
    RESOLV_SAVED=
}
trap restore_resolv EXIT

# ----------------------------------------------------------------------------- package recipes
# Each b_<pkg> runs inside the unpacked source tree as root; commands are those of the BLFS pages.

b_libunistring() {
    ./configure --prefix=/usr --disable-static --docdir=/usr/share/doc/libunistring-${VER[libunistring]}
    make
    make install
}

b_libidn2() {
    ./configure --prefix=/usr --disable-static
    make
    make install
}

b_libpsl() {
    mkdir build; cd build
    meson setup --prefix=/usr --buildtype=release
    ninja
    ninja install
}

b_libtasn1() {
    ./configure --prefix=/usr --disable-static
    make
    make install
    make -C doc/reference install-data-local
}

b_p11-kit() {
    # distribution specific anchor hook (calls make-ca, which is installed right after)
    sed '20,$ d' -i trust/trust-extract-compat
    cat >> trust/trust-extract-compat << "EOF"
# Copy existing anchor modifications to /etc/ssl/local
/usr/libexec/make-ca/copy-trust-modifications

# Update trust stores
/usr/sbin/make-ca -r
EOF
    mkdir p11-build; cd p11-build
    meson setup .. --prefix=/usr --buildtype=release -D trust_paths=/etc/pki/anchors
    ninja
    ninja install
    ln -sfv /usr/libexec/p11-kit/trust-extract-compat /usr/bin/update-ca-certificates
    ln -sfv ./pkcs11/p11-kit-trust.so /usr/lib/libnssckbi.so
}

find_mozilla_ca_bundle() {
    local candidate
    local candidates=()
    [[ -z ${CA_BUNDLE:-} ]] || candidates+=("$CA_BUNDLE")
    candidates+=(
        /etc/ssl/certs/ca-certificates.crt
        /etc/pki/tls/certs/ca-bundle.crt
        "$SRC/cacert.pem"
        "$SRC/ca-certificates.crt"
    )
    for candidate in "${candidates[@]}"; do
        if [[ -s $candidate ]] && grep -q -- '-----BEGIN CERTIFICATE-----' "$candidate"; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

install_mozilla_ca_bundle() {
    local bundle=$1 cert_count hash_count
    mkdir -p /etc/ssl/certs /etc/pki/tls/certs
    if [[ $bundle != /etc/pki/tls/certs/ca-bundle.crt ]]; then
        cp -f "$bundle" /etc/pki/tls/certs/ca-bundle.crt
    fi

    cert_count=$(python3 - "$bundle" /etc/ssl/certs <<'PY'
import pathlib
import re
import sys

bundle_path, cert_dir = map(pathlib.Path, sys.argv[1:])
contents = bundle_path.read_text()
certificates = re.findall(
    r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----",
    contents,
    re.DOTALL,
)
if not certificates:
    raise SystemExit(f"No PEM certificates found in {bundle_path}")
for index, certificate in enumerate(certificates):
    (cert_dir / f"mozilla_root_{index:03d}.pem").write_text(certificate + "\n")
print(len(certificates))
PY
    )
    [[ $cert_count =~ ^[1-9][0-9]*$ ]] || die "could not extract certificates from $bundle"
    openssl rehash /etc/ssl/certs
    hash_count=$(find /etc/ssl/certs -maxdepth 1 -type l -lname 'mozilla_root_*.pem' | wc -l)
    [[ $hash_count -gt 0 ]] || die "OpenSSL did not create hashed links for the Mozilla CA certificates"
    info "installed $cert_count Mozilla CA certificates ($hash_count hashed OpenSSL links)"
}

b_make-ca() {
    sed '/mktemp/s/-t //' -i make-ca
    python3 - <<'PY'
from pathlib import Path

path = Path("make-ca")
source = path.read_text()
old = 'head -n -33 "${CERTDATA}.tmp" > "${CERTDATA}"'
new = """awk '/^---$/ || /^read R BLOCK$/ || /^closed$/ {exit} {print}' \\
      "${CERTDATA}.tmp" > "${CERTDATA}""" + '"'
if old in source:
    path.write_text(source.replace(old, new, 1))
elif "head -n -33" in source:
    raise SystemExit("unrecognized make-ca certdata download cleanup; refusing an unsafe build")
PY

    make install
    install -vdm755 /etc/ssl/local
    # generate the system certificate stores. make-ca downloads certdata.txt itself with
    # openssl (no curl needed); a local copy in $SRC/certdata.txt is the offline fallback.
    if ! /usr/sbin/make-ca -g; then
        if [[ -f $SRC/certdata.txt ]]; then
            warn "online certdata download failed: using $SRC/certdata.txt"
            /usr/sbin/make-ca -C "$SRC/certdata.txt" || warn "make-ca could not process $SRC/certdata.txt"
        else
            warn "make-ca -g failed; checking for an existing Mozilla CA bundle"
        fi
    fi
    if ! find /etc/ssl/certs -maxdepth 1 -type l -name '*.0' -print -quit 2>/dev/null | grep -q .; then
        local bundle
        bundle=$(find_mozilla_ca_bundle) || die \
            "make-ca produced no hashed certificates and no valid Mozilla bundle was found; place ca-certificates.crt in /etc/ssl/certs or $SRC"
        warn "make-ca produced no hashed certificates; populating the OpenSSL and TLS stores from $bundle"
        install_mozilla_ca_bundle "$bundle"
    fi
}

b_nghttp2() {
    ./configure --prefix=/usr --disable-static --enable-lib-only --docdir=/usr/share/doc/nghttp2-${VER[nghttp2]}
    make
    make install
}

b_curl() {
    ./configure --prefix=/usr --disable-static --with-openssl --with-ca-path=/etc/ssl/certs
    make
    make install
    rm -rf docs/examples/.deps
    find docs \( -name Makefile\* -o -name \*.1 -o -name \*.3 -o -name CMakeLists.txt \) -delete
    cp -v -R docs -T "/usr/share/doc/curl-${VER[curl]}"
    ldconfig
    # the CA store now exists: HTTPS must work from here on
    curl -fsS -o /dev/null https://www.example.com/ || warn "curl HTTPS self-test failed (network/DNS?)"
}

b_libarchive() {
    ./configure --prefix=/usr --disable-static
    make
    make install
    ln -sfv bsdunzip /usr/bin/unzip
    ldconfig
}

b_libuv() {
    unset ACLOCAL
    sh autogen.sh
    ./configure --prefix=/usr --disable-static
    make
    make install
    ldconfig
}

b_cmake() {
    sed -i '/"lib64"/s/64//' Modules/GNUInstallDirs.cmake
    ./bootstrap --prefix=/usr        \
                --system-libs        \
                --mandir=/share/man  \
                --no-system-jsoncpp  \
                --no-system-cppdap   \
                --no-system-librhash \
                --docdir=/share/doc/cmake-${VER[cmake]} \
                --parallel="$JOBS"
    make
    make install
}

b_libssh2() {
    patch -Np1 -i "$SRC/$LIBSSH2_PATCH"          # required: fixes three security vulnerabilities
    ./configure --prefix=/usr --disable-docker-tests --disable-static
    make
    make install
    ldconfig
}

b_rustc() {
    local v=${VER[rustc]} rj
    rj=$(rust_jobs)
    mkdir -pv "/opt/rustc-$v"
    ln -svfn "rustc-$v" /opt/rustc

    # bootstrap.toml as in BLFS, but WITHOUT the system LLVM (not installed here): the shipped
    # LLVM is built instead, so "link-shared" and the llvm-config targets are left out.
    cat > bootstrap.toml << EOF
# generated by install_git.sh from the BLFS bootstrap.toml (shipped LLVM variant)
change-id = 154587

[llvm]
targets = "X86"
download-ci-llvm = false

[build]
description = "for LFS (BLFS r13.1 recipe, shipped LLVM)"
docs = false
tools = ["cargo", "clippy", "rustdoc", "rustfmt", "src"]

[install]
prefix = "/opt/rustc-$v"
docdir = "share/doc/rustc-$v"

[rust]
channel = "stable"
lto = "thin"
codegen-units = 1
llvm-bitcode-linker = false
EOF

    export LIBSSH2_SYS_USE_PKG_CONFIG=1
    export LIBSQLITE3_SYS_USE_PKG_CONFIG=1
    export CARGO_BUILD_JOBS=$rj
    info "building rustc $v with $rj jobs (needs network for the stage0 download)"
    ./x.py build --jobs "$rj"
    ./x.py install --jobs "$rj"

    rm -fv "/opt/rustc-$v/share/doc/rustc-$v/"*.old
    install -vm644 README.md "/opt/rustc-$v/share/doc/rustc-$v"
    install -vdm755 /usr/share/zsh/site-functions
    ln -sfv /opt/rustc/share/zsh/site-functions/_cargo /usr/share/zsh/site-functions
    install -vdm755 /usr/share/bash-completion/completions
    if [[ -e /etc/bash_completion.d/cargo ]]; then
        mv -v /etc/bash_completion.d/cargo /usr/share/bash-completion/completions
    fi

    # PATH and library path (BLFS profile.d/rustc.sh uses its pathprepend helper, which a plain
    # LFS system does not have: plain shell here)
    install -vdm755 /etc/profile.d
    cat > /etc/profile.d/rustc.sh << "EOF"
# Begin /etc/profile.d/rustc.sh
case ":$PATH:" in *:/opt/rustc/bin:*) ;; *) export PATH=/opt/rustc/bin:$PATH ;; esac
# End /etc/profile.d/rustc.sh
EOF
    if ! grep -q '/etc/profile.d' /etc/profile 2>/dev/null; then
        cat >> /etc/profile << "EOF"

# load /etc/profile.d/*.sh (added by install_git.sh)
for _f in /etc/profile.d/*.sh; do [ -r "$_f" ] && . "$_f"; done
unset _f
EOF
    fi
    mkdir -p /etc/ld.so.conf.d
    echo /opt/rustc/lib > /etc/ld.so.conf.d/rustc.conf
    ldconfig
    /opt/rustc/bin/rustc --version
    /opt/rustc/bin/cargo --version
}

b_git() {
    local mm extra=()
    mm=$(perl -e 'printf "%d.%d", $^V->{version}[0], $^V->{version}[1]')
    [[ -d /usr/lib/perl5/$mm/site_perl ]] || mkdir -pv "/usr/lib/perl5/$mm/site_perl"
    if [[ $WITH_RUST == 1 && -x /opt/rustc/bin/cargo ]]; then
        export PATH=/opt/rustc/bin:$PATH
    else
        extra=(NO_RUST=1)
        info "rustc not used: building git with NO_RUST=1"
    fi
    ./configure --prefix=/usr                   \
                --with-gitconfig=/etc/gitconfig \
                --with-python=python3           \
                --with-libpcre2
    make "${extra[@]}"
    make "${extra[@]}" perllibdir="/usr/lib/perl5/$mm/site_perl" install
    if [[ $GIT_MANPAGES == 1 && -f $SRC/$GIT_MAN ]]; then
        tar -xf "$SRC/$GIT_MAN" -C /usr/share/man --no-same-owner --no-overwrite-dir
    fi
    ldconfig
}

# ----------------------------------------------------------------------------- driver
run_pkg() {
    local p=$1 file tb first dir source_tree fn log rc
    selected "$p" || { info "skip $p (disabled)"; return 0; }
    if [[ ${FORCE:-} == "$p" ]]; then
        sed -i -e "/^$p\$/d" -e "/^$p@/d" "$STATE"
    elif is_done "$p"; then
        info "skip $p-${VER[$p]} (done)"
        return 0
    fi
    file=$(file_for "$p"); tb=$SRC/$file
    [[ -f $tb ]] || die "$tb missing: run '$0 fetch' first"
    md5_ok "$tb" "${MD5[$p]:-}" || die "$file is corrupt (MD5 mismatch): delete it and run '$0 fetch'"
    [[ $p == libssh2 && ! -f $SRC/$LIBSSH2_PATCH ]] && die "required patch $LIBSSH2_PATCH missing: run '$0 fetch'"

    log "$p-${VER[$p]}"
    first=$(tar -tf "$tb" | head -n1 || true); dir=${first%%/*}
    [[ ( $first == "$dir" || $first == "$dir/"* ) &&
       $dir =~ ^[A-Za-z0-9._+-]+$ && $dir != "." && $dir != ".." ]] \
        || die "unexpected top-level path in $tb: ${first:-<empty>}"
    source_tree=$BUILD_DIR/$dir
    if [[ -d $source_tree && ! -L $source_tree && ${FORCE:-} != "$p" ]]; then
        if [[ $p == rustc && ! -x $source_tree/x.py ]]; then
            warn "Rust source tree is incomplete (missing executable x.py); re-extracting cached archive"
            rm -rf "${BUILD_DIR:?}/$dir"
            tar -xf "$tb" -C "$BUILD_DIR"
        else
            info "reusing existing source tree $source_tree"
        fi
    else
        rm -rf "${BUILD_DIR:?}/$dir"
        tar -xf "$tb" -C "$BUILD_DIR"
    fi
    [[ $p != rustc || -x $source_tree/x.py ]] \
        || die "Rust source archive did not extract executable x.py into $source_tree"
    fn=b_$p; log=$LOGDIR/$p.log
    info "log: $log"
    # NOT "if ! ( ... )": inside a tested command bash ignores set -e and failures would go unnoticed
    set +e
    ( set -Eeuo pipefail; cd "$BUILD_DIR/$dir"; "$fn" ) > >(tee "$log") 2>&1
    rc=$?
    set -e
    if [[ $rc -ne 0 ]]; then
        sleep 1
        printf '%s---- last 25 lines of %s ----%s\n' "$c_r" "$log" "$c_0" >&2
        tail -n 25 "$log" >&2
        die "$p failed. Source tree kept in $BUILD_DIR/$dir. Fix the cause, then re-run: $0 build"
    fi
    sleep 1
    mark_done "$p"
    [[ $KEEP_BUILD == 1 ]] || rm -rf "${BUILD_DIR:?}/$dir"
}

do_build() {
    local p started=0
    validate_selection
    preflight
    fix_resolv
    for p in "${ORDER[@]}"; do
        [[ -n ${ONLY:-} && $p != "$ONLY" ]] && continue
        if [[ -n ${FROM:-} && $started == 0 ]]; then [[ $p == "$FROM" ]] && started=1 || continue; fi
        run_pkg "$p"
    done
    summary
}

summary() {
    log "installed versions"
    local t
    for t in curl git; do command -v "$t" >/dev/null 2>&1 && "$t" --version | head -n1 || warn "$t not installed"; done
    [[ -x /opt/rustc/bin/rustc ]] && { /opt/rustc/bin/rustc --version; /opt/rustc/bin/cargo --version; }
    cmake --version 2>/dev/null | head -n1 || true
    if command -v git >/dev/null 2>&1 && [[ $(downloader) != none ]]; then
        git ls-remote https://github.com/lfs-book/make-ca HEAD >/dev/null 2>&1 \
            && info "git over HTTPS works" || warn "git HTTPS test failed (network/DNS/certificates)"
    fi
}

do_list() {
    local p s
    mkdir -p "$STATE_DIR"; touch "$STATE"
    printf '%-14s %-10s %-8s %s\n' package version state source
    for p in "${ORDER[@]}"; do
        s=pending; is_done "$p" && s="done"
        selected "$p" || s=disabled
        printf '%-14s %-10s %-8s %s\n' "$p" "${VER[$p]}" "$s" \
            "$([[ -f $SRC/$(file_for "$p") ]] && echo present || echo missing)"
    done
}

do_reset() {
    local t=${1:-}
    [[ -n $t ]] || die "usage: $0 reset <pkg|all>"
    [[ $t == all ]] || valid_package "$t" || die "unknown package: $t"
    mkdir -p "$STATE_DIR"; touch "$STATE"
    if [[ $t == all ]]; then : > "$STATE"; else sed -i "/^$t\$/d" "$STATE"; fi
    info "reset $t"
}

# allow sourcing for tests
[[ ${BASH_SOURCE[0]} == "$0" ]] || return 0

case ${1:-help} in
    fetch) do_fetch ;;
    build) do_build ;;
    all)
        if [[ $(downloader) != none ]]; then
            do_fetch
        else
            warn "no downloader: assuming sources already in $SRC"
        fi
        do_build
        ;;
    list)  do_list ;;
    reset) do_reset "${2:-}" ;;
    *)     sed -n '2,36p' "$0" ;;
esac
