#!/usr/bin/env bash
# Fetches chiaki-ng (pinned), its needed submodules and mbedtls, then generates
# the nanopb protobuf sources and config.h. Safe to re-run.
set -euo pipefail
cd "$(dirname "$0")"

CHIAKI_COMMIT=43728af2e639fecb8a7af1cd68c29820a40de973   # chiaki-ng, Nov 2026
MBEDTLS_TAG=v2.28.0                                        # the version chiaki-ng's mbedtls code targets
CURL_COMMIT=75a2079d5c28debb2eaa848ca9430f1fe0d7844c       # curl 8.11.1-DEV, the one chiaki-ng pins (WebSockets)
JSONC_TAG=json-c-0.17-20230812
MINIUPNPC_TAG=miniupnpc_2_2_8
LIBEVENT_TAG=release-2.1.12-stable
OPUS_TAG=v1.5.2
CACERT_URL=https://curl.se/ca/cacert.pem

fetch_git() { # url tag dir
  if [ ! -f "vendor/$3/.fetched" ]; then
    rm -rf "vendor/$3"
    git clone -q --depth 1 --branch "$2" "$1" "vendor/$3"
    touch "vendor/$3/.fetched"
  fi
}

mkdir -p vendor gen/chiaki

if [ ! -f vendor/chiaki-ng/lib/include/chiaki/session.h ]; then
  rm -rf vendor/chiaki-ng
  git init -q vendor/chiaki-ng
  git -C vendor/chiaki-ng remote add origin https://github.com/streetpea/chiaki-ng
  git -C vendor/chiaki-ng fetch -q --depth 1 origin "$CHIAKI_COMMIT"
  git -C vendor/chiaki-ng checkout -q FETCH_HEAD
  git -C vendor/chiaki-ng submodule update -q --init --depth 1 \
      third-party/nanopb third-party/jerasure third-party/gf-complete
fi

if [ ! -f vendor/mbedtls/include/mbedtls/ecdh.h ]; then
  rm -rf vendor/mbedtls
  git clone -q --depth 1 --branch "$MBEDTLS_TAG" https://github.com/Mbed-TLS/mbedtls vendor/mbedtls
fi

# PSN (internet without router setup): curl with WebSockets, json-c, miniupnpc, libevent; mic: opus
if [ ! -f vendor/curl/include/curl/curl.h ]; then
  rm -rf vendor/curl
  git init -q vendor/curl
  git -C vendor/curl remote add origin https://github.com/curl/curl
  git -C vendor/curl fetch -q --depth 1 origin "$CURL_COMMIT"
  git -C vendor/curl checkout -q FETCH_HEAD
fi
fetch_git https://github.com/json-c/json-c "$JSONC_TAG" json-c
fetch_git https://github.com/miniupnp/miniupnp "$MINIUPNPC_TAG" miniupnp
fetch_git https://github.com/libevent/libevent "$LIBEVENT_TAG" libevent
fetch_git https://github.com/xiph/opus "$OPUS_TAG" opus
# Mozilla CA list for TLS to Sony's servers (mbedtls has no access to the iOS trust store)
mkdir -p ../NovaPlay/Resources
if [ ! -s ../NovaPlay/Resources/cacert.pem ]; then
  curl -fsSL "$CACERT_URL" -o ../NovaPlay/Resources/cacert.pem.tmp && mv ../NovaPlay/Resources/cacert.pem.tmp ../NovaPlay/Resources/cacert.pem \
    || { rm -f ../NovaPlay/Resources/cacert.pem.tmp; echo "warning: could not download cacert.pem (PSN connection needs it)"; }
fi

if [ ! -f gen/takion.pb.c ]; then
  if [ ! -x .venv/bin/python ]; then
    python3 -m venv .venv
    .venv/bin/pip -q install --disable-pip-version-check protobuf grpcio-tools
  fi
  .venv/bin/python -m grpc_tools.protoc -Ivendor/chiaki-ng/lib/protobuf \
      -ogen/takion.pb vendor/chiaki-ng/lib/protobuf/takion.proto
  .venv/bin/python vendor/chiaki-ng/third-party/nanopb/generator/nanopb_generator.py \
      -q -D gen gen/takion.pb
fi

cat > gen/chiaki/config.h <<'H'
#ifndef CHIAKI_CONFIG_H
#define CHIAKI_CONFIG_H
#define CHIAKI_LIB_ENABLE_OPUS 0   /* we drive libopus ourselves in nova_chiaki.c */
#define CHIAKI_LIB_ENABLE_PI_DECODER 0
#define CHIAKI_LIB_ENABLE_FFMPEG_DECODER 0
#endif
H
echo "chiaki sources ready"
