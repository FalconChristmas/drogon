#!/bin/bash
#############################################################################
# packaging/build-debs.sh -- build drogon and its trantor as .debs for FPP.
#
# FalconChristmas/drogon is a fork of drogonframework/drogon that exists to
# give FPP a newer drogon than Debian ships (13 has 1.9.0; FPP 11's web front
# door needs the async stream responses of 1.9.2+).  The packages keep
# Debian's names -- libtrantor1, libtrantor-dev, libdrogon1t64,
# libdrogon-dev -- with versions above Debian's, so on a player whose apt
# sources list FPP's own component for its version (fpp-apt pool/fpp11/) they
# replace Debian's in place and everything (fppd, the front door, plugins)
# builds against one drogon.  They must never go into pool/main: an earlier
# FPP version's player would upgrade to them under an fppd built against the
# old library.
#
# Runs inside the target system (a Debian trixie container for amd64/arm64;
# a Raspberry Pi OS trixie armhf root for armhf, whose ARMv6 code also runs
# on the ARMv7 BeagleBones), as root:
#
#   packaging/build-debs.sh [--out DIR] [--jobs N] [--revision 1+fpp11]
#
# Built as FPP uses it: no database back ends, no Redis, no YAML config, no
# drogon_ctl or examples.  The ORM core stays (its headers are included by
# drogon.h), with nothing for it to talk to.
#############################################################################
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$HERE/out"
JOBS="$(nproc)"
REVISION="1+fpp11"
while [ $# -gt 0 ]; do
    case "$1" in
    --out) OUT="$2"; shift 2 ;;
    --jobs) JOBS="$2"; shift 2 ;;
    --revision) REVISION="$2"; shift 2 ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    *) echo "build-debs: unknown option: $1" >&2; exit 2 ;;
    esac
done

export DEBIAN_FRONTEND=noninteractive
BUILD_DEPS="build-essential cmake dpkg-dev pkgconf libjsoncpp-dev uuid-dev zlib1g-dev libbrotli-dev libssl-dev libc-ares-dev"
if ! dpkg -s $BUILD_DEPS > /dev/null 2>&1; then
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends $BUILD_DEPS > /dev/null
fi

ARCH="$(dpkg --print-architecture)"
MA="$(dpkg-architecture -qDEB_HOST_MULTIARCH)"
DROGON_VERSION="$(sed -n 's/.*set(DROGON_MAJOR_VERSION \([0-9]*\)).*/\1/p' "$HERE/CMakeLists.txt").$(sed -n 's/.*set(DROGON_MINOR_VERSION \([0-9]*\)).*/\1/p' "$HERE/CMakeLists.txt").$(sed -n 's/.*set(DROGON_PATCH_VERSION \([0-9]*\)).*/\1/p' "$HERE/CMakeLists.txt")"
TRANTOR_VERSION="$(sed -n 's/.*set(TRANTOR_MAJOR_VERSION \([0-9]*\)).*/\1/p' "$HERE/trantor/CMakeLists.txt").$(sed -n 's/.*set(TRANTOR_MINOR_VERSION \([0-9]*\)).*/\1/p' "$HERE/trantor/CMakeLists.txt").$(sed -n 's/.*set(TRANTOR_PATCH_VERSION \([0-9]*\)).*/\1/p' "$HERE/trantor/CMakeLists.txt")"
DV="$DROGON_VERSION-$REVISION"
TV="$TRANTOR_VERSION-$REVISION"
echo "==> drogon $DV, trantor $TV, $ARCH ($MA)"

# Debian's own build flags: hardening, and on armhf the 64-bit time_t and
# file offsets of Debian's t64 libraries, so these match the ABI the rest of
# the system was built with.
export CFLAGS="$(dpkg-buildflags --get CFLAGS)"
export CXXFLAGS="$(dpkg-buildflags --get CXXFLAGS) $(dpkg-buildflags --get CPPFLAGS)"
export LDFLAGS="$(dpkg-buildflags --get LDFLAGS)"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
TSTAGE="$WORK/trantor-stage"
DSTAGE="$WORK/drogon-stage"

cmake -S "$HERE/trantor" -B "$WORK/trantor-build" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=ON \
    -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_INSTALL_LIBDIR="lib/$MA" -DBUILD_TESTING=OFF -DBUILD_C-ARES=ON \
    -DTRANTOR_USE_TLS=openssl > "$WORK/trantor-cmake.log"
cmake --build "$WORK/trantor-build" -j "$JOBS" > "$WORK/trantor-build.log" || { tail -40 "$WORK/trantor-build.log"; exit 1; }
DESTDIR="$TSTAGE" cmake --install "$WORK/trantor-build" > /dev/null

cmake -S "$HERE" -B "$WORK/drogon-build" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=ON \
    -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_INSTALL_LIBDIR="lib/$MA" -DUSE_SUBMODULE=OFF \
    -DCMAKE_PREFIX_PATH="$TSTAGE/usr" -DTrantor_DIR="$TSTAGE/usr/lib/$MA/cmake/Trantor" \
    -DBUILD_CTL=OFF -DBUILD_EXAMPLES=OFF -DBUILD_TESTING=OFF -DBUILD_ORM=ON -DBUILD_REDIS=OFF \
    -DUSE_POSTGRESQL=OFF -DUSE_MYSQL=OFF -DUSE_SQLITE3=OFF -DBUILD_YAML_CONFIG=OFF -DBUILD_BROTLI=ON \
    > "$WORK/drogon-cmake.log"
cmake --build "$WORK/drogon-build" -j "$JOBS" > "$WORK/drogon-build.log" || { tail -40 "$WORK/drogon-build.log"; exit 1; }
DESTDIR="$DSTAGE" cmake --install "$WORK/drogon-build" > /dev/null

# Split each stage into the runtime library and its -dev package.
split() { # stage lib runtime-dir dev-dir
    local stage="$1" lib="$2" rt="$3" dev="$4"
    mkdir -p "$rt/usr/lib/$MA" "$dev/usr/lib/$MA"
    cp -a "$stage/usr/lib/$MA/$lib.so."* "$rt/usr/lib/$MA/"
    cp -a "$stage/usr/lib/$MA/$lib.so" "$dev/usr/lib/$MA/"
    [ -d "$stage/usr/lib/$MA/cmake" ] && cp -a "$stage/usr/lib/$MA/cmake" "$dev/usr/lib/$MA/"
    [ -d "$stage/usr/lib/$MA/pkgconfig" ] && cp -a "$stage/usr/lib/$MA/pkgconfig" "$dev/usr/lib/$MA/"
    cp -a "$stage/usr/include" "$dev/usr/"
    strip --strip-unneeded "$rt/usr/lib/$MA/$lib.so."*.*
}
P="$WORK/pkg"
split "$TSTAGE" libtrantor "$P/libtrantor1" "$P/libtrantor-dev"
split "$DSTAGE" libdrogon "$P/libdrogon1t64" "$P/libdrogon-dev"

# Run-time dependencies as Debian works them out.
deps() { # package-dir lib
    mkdir -p "$1/debian"
    : > "$1/debian/control"
    # The trantor just built is not installed: say which package it is.
    echo "libtrantor 1 libtrantor1 (>= $TV)" > "$1/debian/shlibs.local"
    (cd "$1" && dpkg-shlibdeps -O -l"$TSTAGE/usr/lib/$MA" "usr/lib/$MA/$2.so."*.*) |
        sed -n 's/^shlibs:Depends=//p'
}
TRANTOR_DEPS="$(deps "$P/libtrantor1" libtrantor)"
DROGON_DEPS="$(deps "$P/libdrogon1t64" libdrogon)"
[ -n "$TRANTOR_DEPS" ] && [ -n "$DROGON_DEPS" ] || { echo "build-debs: dpkg-shlibdeps found no dependencies" >&2; exit 1; }
rm -rf "$P"/*/debian

control() { # dir package version depends description [extra]
    mkdir -p "$1/DEBIAN"
    {
        echo "Package: $2"
        echo "Version: $3"
        echo "Architecture: $ARCH"
        echo "Maintainer: FPP developers <fpp@falconchristmas.com>"
        echo "Section: libs"
        echo "Priority: optional"
        [ -n "$4" ] && echo "Depends: $4"
        echo "Installed-Size: $(du -sk "$1" --exclude=DEBIAN | cut -f1)"
        echo "Homepage: https://github.com/FalconChristmas/drogon"
        echo "Description: $5"
        echo " Built for the Falcon Player (FPP) from FalconChristmas/drogon, in place"
        echo " of Debian's package of the same name: HTTP only, no database back ends."
    } > "$1/DEBIAN/control"
    if [ "$2" = libtrantor1 ] || [ "$2" = libdrogon1t64 ]; then
        printf 'activate-noawait ldconfig\n' > "$1/DEBIAN/triggers"
    fi
}
control "$P/libtrantor1" libtrantor1 "$TV" "$TRANTOR_DEPS" "Non-blocking I/O cross-platform TCP network library"
# The -dev packages depend on what Debian's do, no more.
control "$P/libtrantor-dev" libtrantor-dev "$TV" "libtrantor1 (= $TV)" \
    "Non-blocking I/O cross-platform TCP network library (development files)"
control "$P/libdrogon1t64" libdrogon1t64 "$DV" "$DROGON_DEPS" "C++14/17/20 based HTTP application framework"
control "$P/libdrogon-dev" libdrogon-dev "$DV" \
    "libdrogon1t64 (= $DV), libtrantor-dev (= $TV)" \
    "C++14/17/20 based HTTP application framework (development files)"

mkdir -p "$OUT"
for p in libtrantor1:$TV libtrantor-dev:$TV libdrogon1t64:$DV libdrogon-dev:$DV; do
    name="${p%%:*}"
    ver="${p#*:}"
    dpkg-deb --root-owner-group -Zxz -b "$P/$name" "$OUT/${name}_${ver}_${ARCH}.deb" > /dev/null
done
ls -l "$OUT"/*"_$ARCH.deb"
