#!/usr/bin/env bash
# Builds the static dependencies (mbedtls, curl+WebSockets, json-c, miniupnpc, libevent, opus)
# into a prefix. Usage: deps.sh <build-dir> <prefix> [extra cmake args, e.g. the iOS toolchain flags]
set -euo pipefail
cd "$(dirname "$0")"
B=$(mkdir -p "$1" && cd "$1" && pwd)
P=$(mkdir -p "$2" && cd "$2" && pwd)
shift 2
JOBS=$(sysctl -n hw.ncpu 2>/dev/null || nproc)
COMMON=(-G "Unix Makefiles" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$P" -DCMAKE_PREFIX_PATH="$P"
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DCMAKE_C_FLAGS="-w" "$@")

build() { # name srcdir [cmake args...]
  local name=$1 src=$2; shift 2
  if [ -f "$B/$name/.done" ]; then return; fi
  cmake -S "$src" -B "$B/$name" "${COMMON[@]}" "$@" > "$B/$name.log" 2>&1 || { cat "$B/$name.log"; exit 1; }
  cmake --build "$B/$name" -j "$JOBS" >> "$B/$name.log" 2>&1 || { tail -50 "$B/$name.log"; exit 1; }
  cmake --install "$B/$name" >> "$B/$name.log" 2>&1
  touch "$B/$name/.done"
  echo "  built $name"
}

build mbedtls vendor/mbedtls -DENABLE_PROGRAMS=OFF -DENABLE_TESTING=OFF -DMBEDTLS_FATAL_WARNINGS=OFF \
  -DUSE_SHARED_MBEDTLS_LIBRARY=OFF -DUSE_STATIC_MBEDTLS_LIBRARY=ON

build curl vendor/curl -DBUILD_CURL_EXE=OFF -DBUILD_STATIC_LIBS=ON -DBUILD_LIBCURL_DOCS=OFF -DBUILD_MISC_DOCS=OFF \
  -DENABLE_CURL_MANUAL=OFF -DHTTP_ONLY=ON -DENABLE_WEBSOCKETS=ON -DCURL_DISABLE_INSTALL=OFF \
  -DCURL_USE_MBEDTLS=ON -DCURL_USE_OPENSSL=OFF -DCURL_USE_SECTRANSP=OFF -DCURL_USE_LIBPSL=OFF -DCURL_USE_LIBSSH2=OFF \
  -DUSE_LIBIDN2=OFF -DUSE_NGHTTP2=OFF -DCURL_ZLIB=OFF -DCURL_BROTLI=OFF -DCURL_ZSTD=OFF -DCURL_DISABLE_LDAP=ON \
  -DUSE_APPLE_IDN=OFF -DCURL_CA_BUNDLE=none -DCURL_CA_PATH=none -DCURL_CA_FALLBACK=OFF \
  -DMBEDTLS_INCLUDE_DIRS="$P/include" -DMBEDTLS_LIBRARY="$P/lib/libmbedtls.a" \
  -DMBEDX509_LIBRARY="$P/lib/libmbedx509.a" -DMBEDCRYPTO_LIBRARY="$P/lib/libmbedcrypto.a"

build json-c vendor/json-c -DBUILD_STATIC_LIBS=ON -DDISABLE_WERROR=ON -DBUILD_APPS=OFF -DDISABLE_EXTRA_LIBS=ON

build miniupnpc vendor/miniupnp/miniupnpc -DUPNPC_BUILD_STATIC=ON -DUPNPC_BUILD_SHARED=OFF \
  -DUPNPC_BUILD_TESTS=OFF -DUPNPC_BUILD_SAMPLE=OFF

build libevent vendor/libevent -DEVENT__LIBRARY_TYPE=STATIC -DEVENT__DISABLE_OPENSSL=ON -DEVENT__DISABLE_MBEDTLS=ON \
  -DEVENT__DISABLE_TESTS=ON -DEVENT__DISABLE_SAMPLES=ON -DEVENT__DISABLE_BENCHMARK=ON -DEVENT__DISABLE_REGRESS=ON \
  -DEVENT__DISABLE_DEBUG_MODE=ON

build opus vendor/opus -DOPUS_BUILD_PROGRAMS=OFF -DOPUS_BUILD_TESTING=OFF -DOPUS_INSTALL_PKG_CONFIG_MODULE=OFF \
  -DOPUS_INSTALL_CMAKE_CONFIG_MODULE=OFF -DOPUS_DRED=OFF -DOPUS_OSCE=OFF

echo "dependencies ready in $P"
