# Third-party software

| Component | License | Use |
|---|---|---|
| [chiaki-ng](https://github.com/streetpea/chiaki-ng) (commit 43728af) | AGPL-3.0-only with OpenSSL exception | PS5/PS4 Remote Play protocol (LAN + PSN internet) |
| [Mbed TLS](https://github.com/Mbed-TLS/mbedtls) 2.28.0 | Apache-2.0 | Crypto for chiaki-ng |
| [nanopb](https://github.com/nanopb/nanopb) | zlib | Protobuf for chiaki-ng |
| [curl](https://github.com/curl/curl) 8.11.1-DEV (commit 75a2079) | curl (MIT-style) | HTTPS + WebSockets to PSN servers |
| [json-c](https://github.com/json-c/json-c) 0.17 | MIT | PSN server messages |
| [miniupnpc](https://github.com/miniupnp/miniupnp) 2.2.8 | BSD-3-Clause | Router port mapping for PSN connections |
| [libevent](https://github.com/libevent/libevent) 2.1.12 | BSD-3-Clause | Socket polling during PSN hole punching |
| [Opus](https://github.com/xiph/opus) 1.5.2 | BSD-3-Clause | Microphone encoding for voice chat |
| [Mozilla CA certificates](https://curl.se/docs/caextract.html) (cacert.pem) | MPL-2.0 | TLS trust for PSN servers |
| [Jerasure](https://github.com/streetpea/jerasure) / [GF-Complete](https://github.com/streetpea/gf-complete) | BSD-3-Clause | Forward error correction for chiaki-ng |

These are downloaded and built by `chiaki/fetch.sh` / `chiaki/build-ios.sh`; they are not stored in this repository.
Because the app links chiaki-ng, the app as a whole is subject to the AGPL-3.0: if you distribute it, you must offer its complete source code.
