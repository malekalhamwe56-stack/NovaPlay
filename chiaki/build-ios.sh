#!/usr/bin/env bash
# Builds the PS5 Remote Play library for iPhone (arm64) into chiaki/out/ios/libnovachiaki.a:
#   1. fetch.sh   — downloads chiaki-ng + dependencies, generates protobuf sources
#   2. deps.sh    — builds mbedtls, curl, json-c, miniupnpc, libevent, opus for iOS
#   3. CMake      — builds chiaki-ng + nova_chiaki.c for iOS
#   4. libtool    — merges everything into one static library the app links (-lnovachiaki)
# Needs macOS with Xcode, cmake and python3. Safe to re-run (finished steps are skipped).
set -euo pipefail
cd "$(dirname "$0")"

IOS_MIN=${IOS_MIN:-26.0}
B=build-ios
OUT=out/ios
DEPS=$B/prefix

if [ "$(uname)" != "Darwin" ]; then
  echo "error: build-ios.sh needs macOS with Xcode (use the GitHub workflow if you have no Mac)" >&2
  exit 1
fi

echo "==> Fetching sources"
./fetch.sh

IOS_ARGS=(
  -DCMAKE_SYSTEM_NAME=iOS
  -DCMAKE_OSX_SYSROOT=iphoneos
  -DCMAKE_OSX_ARCHITECTURES=arm64
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$IOS_MIN"
  -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH
  -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH
  -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH
)

echo "==> Building dependencies for iOS (arm64, iOS $IOS_MIN)"
./deps.sh "$B/deps" "$DEPS" "${IOS_ARGS[@]}"
DEPS_ABS=$(cd "$DEPS" && pwd)

echo "==> Building chiaki-ng + nova_chiaki for iOS"
JOBS=$(sysctl -n hw.ncpu)
cmake -S . -B "$B/novachiaki" -G "Unix Makefiles" -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DNOVA_DEPS_PREFIX="$DEPS_ABS" "${IOS_ARGS[@]}" > "$B/novachiaki.log" 2>&1 \
  || { cat "$B/novachiaki.log"; exit 1; }
cmake --build "$B/novachiaki" -j "$JOBS" >> "$B/novachiaki.log" 2>&1 || { tail -80 "$B/novachiaki.log"; exit 1; }

echo "==> Merging into one static library"
L=$DEPS_ABS/lib
LIBS=("$B/novachiaki/libnovachiaki.a" "$L/libcurl.a" "$L/libmbedtls.a" "$L/libmbedx509.a" "$L/libmbedcrypto.a"
      "$L/libjson-c.a" "$L/libminiupnpc.a" "$L/libevent_core.a" "$L/libopus.a")
for f in "${LIBS[@]}"; do
  [ -f "$f" ] || { echo "error: missing $f" >&2; ls -la "$L" >&2; exit 1; }
done
mkdir -p "$OUT"
rm -f "$OUT/libnovachiaki.a"
xcrun libtool -static -no_warning_for_no_symbols -o "$OUT/libnovachiaki.a" "${LIBS[@]}" 2> "$B/libtool.log" \
  || { cat "$B/libtool.log"; exit 1; }

echo "==> Checking the library"
lipo -info "$OUT/libnovachiaki.a"
nm -g "$OUT/libnovachiaki.a" > "$B/symbols.txt" 2>/dev/null || true
for sym in _nova_lib_init _chiaki_session_init _curl_easy_init _mbedtls_ssl_setup _json_tokener_parse \
           _upnpDiscover _event_base_new _opus_encoder_create; do
  grep -q " T $sym\$" "$B/symbols.txt" || { echo "error: $sym missing from library" >&2; exit 1; }
done
if [ ! -s ../NovaPlay/Resources/cacert.pem ]; then
  echo "warning: NovaPlay/Resources/cacert.pem is missing — internet play via PSN servers will not work" >&2
fi
echo "PS5 library ready: chiaki/$OUT/libnovachiaki.a ($(du -h "$OUT/libnovachiaki.a" | cut -f1))"
