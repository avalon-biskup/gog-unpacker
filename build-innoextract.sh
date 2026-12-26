#!/bin/bash
# Copyright (C) 2026 avalon-biskup
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds vendor/innoextract from the official sources: Intel (macOS 10.7+) and Apple silicon (macOS 11+),
# everything static except the system's own libraries. Needs Xcode, cmake and an internet connection.
# Usage: build-innoextract.sh [work folder]
set -euo pipefail
cd "$(dirname "$0")"; ROOT=$PWD
WORK="${1:-$(mktemp -d)}"; mkdir -p "$WORK"; WORK=$(cd "$WORK"; pwd -P); JOBS=$(sysctl -n hw.ncpu)

fetch() { # url sha256
  local f="$WORK/${1##*/}"
  [ -f "$f" ] || { curl -fL --proto '=https' --retry 3 -sS -o "$f.part" "$1"; mv "$f.part" "$f"; }
  echo "$2  $f" | shasum -a 256 -c - || { echo "wrong checksum: $f" >&2; exit 1; }
}
fetch https://constexpr.org/innoextract/files/innoextract-1.9.tar.gz 6344a69fc1ed847d4ed3e272e0da5998948c6b828cb7af39c6321aba6cf88126
fetch https://github.com/tukaani-project/xz/releases/download/v5.8.5/xz-5.8.5.tar.gz 7393bd41ebac79c9817547f27b599a55db5574978f5902453f5a9e6665fec789
fetch https://archives.boost.io/release/1.84.0/source/boost_1_84_0.tar.bz2 cc4b893acf645c9d4b698e9a0f08ca8846aa5d6c68275c14c3e7949c24109454
[ "${FETCH_ONLY:-}" ] && exit
for t in innoextract-1.9.tar.gz xz-5.8.5.tar.gz boost_1_84_0.tar.bz2; do
  [ -d "$WORK/${t%.tar.*}" ] || tar -xf "$WORK/$t" -C "$WORK"
done

B="$WORK/boost_1_84_0"
[ -x "$B/b2" ] || (cd "$B" && ./bootstrap.sh --with-toolset=clang > "$WORK/bootstrap.log" 2>&1)
export CMAKE_POLICY_VERSION_MINIMUM=3.5 # innoextract predates CMake 4
SDK=$(xcrun --show-sdk-path)
for target in x86_64:10.7 arm64:11.0; do
  arch=${target%%:*}; min=${target##*:}; P="$WORK/$arch"
  # Refuse anything newer than the oldest macOS we support, also when cmake probes for functions.
  F="-arch $arch -mmacosx-version-min=$min -isysroot $SDK -Os -fvisibility=hidden -ffunction-sections -Werror=unguarded-availability -Werror=unguarded-availability-new"
  common=(-DCMAKE_OSX_ARCHITECTURES=$arch -DCMAKE_OSX_DEPLOYMENT_TARGET=$min -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_SKIP_RPATH=ON
          -DCMAKE_POLICY_VERSION_MINIMUM=3.5 "-DCMAKE_C_FLAGS=$F" "-DCMAKE_CXX_FLAGS=$F" -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local")
  cmake -S "$WORK/xz-5.8.5" -B "$P/xz" "${common[@]}" -DBUILD_SHARED_LIBS=OFF -DXZ_THREADS=no -DXZ_NLS=OFF -DCMAKE_INSTALL_PREFIX="$P/root" > "$P.xz.log" 2>&1
  cmake --build "$P/xz" --target liblzma -j$JOBS >> "$P.xz.log" 2>&1
  mkdir -p "$P/root/lib" "$P/root/include"; cp "$P/xz/liblzma.a" "$P/root/lib/"; cp -R "$WORK/xz-5.8.5/src/liblzma/api/lzma.h" "$WORK/xz-5.8.5/src/liblzma/api/lzma" "$P/root/include/"
  case $arch in x86_64) ba=x86;; *) ba=arm;; esac
  (cd "$B" && ./b2 -j$JOBS --build-dir="$P/boost" --stagedir="$P/stage" --ignore-site-config toolset=clang architecture=$ba address-model=64 \
     link=static variant=release threading=multi cxxstd=11 cflags="$F" cxxflags="$F" linkflags="$F" -sNO_LZMA=1 -sNO_ZSTD=1 \
     --with-iostreams --with-filesystem --with-date_time --with-system --with-program_options stage) > "$P.boost.log" 2>&1
  cmake -S "$WORK/innoextract-1.9" -B "$P/inno" "${common[@]}" -DCXX_STD_VERSION=2011 -DINNOEXTRACT_HAVE_UTIMENSAT=0 -DUSE_STATIC_LIBS=OFF -DBoost_USE_STATIC_LIBS=ON -DBoost_NO_BOOST_CMAKE=ON -DBoost_NO_SYSTEM_PATHS=ON \
     -DBOOST_INCLUDEDIR="$B" -DBOOST_LIBRARYDIR="$P/stage/lib" -DLZMA_INCLUDE_DIR="$P/root/include" -DLZMA_LIBRARY="$P/root/lib/liblzma.a" -DLZMA_DEFINITIONS=-DLZMA_API_STATIC > "$P.inno.log" 2>&1
  cmake --build "$P/inno" -j$JOBS >> "$P.inno.log" 2>&1
done

OUT="$ROOT/vendor/innoextract"
rm -rf "$OUT"; mkdir -p "$OUT/bin" "$OUT/licenses"
lipo -create "$WORK/x86_64/inno/innoextract" "$WORK/arm64/inno/innoextract" -output "$OUT/bin/innoextract"
strip -x "$OUT/bin/innoextract"; codesign -f -s - "$OUT/bin/innoextract"
cp "$WORK/innoextract-1.9/LICENSE" "$OUT/licenses/innoextract.LICENSE.txt"
cp "$B/LICENSE_1_0.txt" "$OUT/licenses/Boost.LICENSE_1_0.txt"
cp "$WORK/xz-5.8.5/COPYING.0BSD" "$OUT/licenses/liblzma.COPYING.0BSD.txt"
echo "Built $OUT/bin/innoextract"
