#!/usr/bin/env bash
# Builds librime (BSD-3-Clause) with its grammar plugin as one static library for iPhone
# and the iPhone simulator, into Vendor/Rime/librime.xcframework.
#
#   build-librime.sh <librime source at tag 1.18.0, deps submodules checked out>
#                    <librime-octagram source> <boost directory holding boost/>
#
# Built without logging, where 1.18.0 forgets to define RIME_DLL: the script defines it.
# https://github.com/rime/librime · https://github.com/lotem/librime-octagram
set -euo pipefail
SRC="$(cd "$1" && pwd)"; OCTAGRAM="$(cd "$2" && pwd)"; BOOST="$(cd "$3" && pwd)"
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$HERE/../Vendor/Rime"
WORK="${RIME_BUILD_DIR:-$HERE/../.build/librime}"
mkdir -p "$WORK"
rm -rf "$SRC/plugins/octagram"; cp -R "$OCTAGRAM" "$SRC/plugins/octagram"; rm -rf "$SRC/plugins/octagram/.git"

build() {  # <name> <sdk> <sysroot name>
  local name="$1" sdk="$2" root="$WORK/$1" prefix="$WORK/$1/prefix"
  local common=(-G "Unix Makefiles" -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdk"
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0
    -DCMAKE_BUILD_TYPE=MinSizeRel -DBUILD_SHARED_LIBS=OFF -DCMAKE_INSTALL_PREFIX="$prefix"
    -DCMAKE_PREFIX_PATH="$prefix" -DCMAKE_FIND_ROOT_PATH="$prefix"
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED=NO)
  dep() { local d="$1"; shift
    cmake -S "$SRC/deps/$d" -B "$root/$d" "${common[@]}" "$@" >/dev/null
    cmake --build "$root/$d" --target install -j 8 >/dev/null; }
  dep leveldb -DLEVELDB_BUILD_BENCHMARKS=OFF -DLEVELDB_BUILD_TESTS=OFF -DHAVE_STD_REGEX=ON
  dep marisa-trie -DBUILD_TESTING=OFF -DENABLE_TOOLS=OFF
  dep yaml-cpp -DYAML_CPP_BUILD_CONTRIB=OFF -DYAML_CPP_BUILD_TESTS=OFF -DYAML_CPP_BUILD_TOOLS=OFF
  # OpenCC's own install also builds its command-line tools, which an iPhone can't run:
  # only the library, put in place by hand.
  cmake -S "$SRC/deps/opencc" -B "$root/opencc" "${common[@]}" -DCMAKE_MACOSX_BUNDLE=OFF \
    -DUSE_SYSTEM_MARISA=ON -DBUILD_OPENCC_JIEBA_PLUGIN=OFF -DCMAKE_CXX_FLAGS="-I$prefix/include" >/dev/null
  cmake --build "$root/opencc" --target libopencc -j 8 >/dev/null
  mkdir -p "$prefix/include/opencc"
  cp "$SRC"/deps/opencc/src/*.h "$SRC"/deps/opencc/src/*.hpp "$prefix/include/opencc/"
  find "$root/opencc" -name 'opencc_config.h' -exec cp {} "$prefix/include/opencc/" \;
  find "$root/opencc" -name 'libopencc.a' -exec cp {} "$prefix/lib/" \;
  cmake -S "$SRC" -B "$root/rime" "${common[@]}" -DBUILD_STATIC=ON -DBUILD_TEST=OFF \
    -DENABLE_LOGGING=OFF -DBUILD_TOOLS=OFF -DBoost_INCLUDE_DIR="$BOOST" -DBOOST_ROOT="$BOOST" \
    -DBoost_NO_SYSTEM_PATHS=ON -DCMAKE_CXX_FLAGS="-DRIME_DLL=" >/dev/null
  cmake --build "$root/rime" --target rime-static -j 8 >/dev/null
  libtool -static -o "$root/librime.a" "$root/rime/lib/librime.a" "$prefix"/lib/libleveldb.a \
    "$root/marisa-trie/libmarisa.a" "$prefix"/lib/libyaml-cpp.a "$prefix"/lib/libopencc.a
}
build device iphoneos
build simulator iphonesimulator

rm -rf "$OUT/librime.xcframework" "$OUT/include"; mkdir -p "$OUT/include"
cp "$SRC"/src/rime_api.h "$SRC"/src/rime_api_stdbool.h "$SRC"/src/rime_api_deprecated.h "$OUT/include/"
printf 'module Rime {\n  header "rime_api.h"\n  link "c++"\n  export *\n}\n' > "$OUT/include/module.modulemap"
xcodebuild -create-xcframework \
  -library "$WORK/device/librime.a" -headers "$OUT/include" \
  -library "$WORK/simulator/librime.a" -headers "$OUT/include" \
  -output "$OUT/librime.xcframework" >/dev/null
rm -rf "$OUT/include"
du -sh "$OUT/librime.xcframework"/*
