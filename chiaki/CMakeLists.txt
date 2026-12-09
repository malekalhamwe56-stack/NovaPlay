cmake_minimum_required(VERSION 3.20)
project(novachiaki C)

# Builds a static library with:
#  - chiaki-ng's Remote Play library, including the PSN internet module (holepunch + RUDP)
#  - nanopb, jerasure + gf-complete for FEC
#  - nova_chiaki.c: a small C API that the Swift app calls
# The other dependencies (mbedtls, curl, json-c, miniupnpc, libevent, opus) are built by deps.sh
# into NOVA_DEPS_PREFIX. build-ios.sh runs everything and merges it into one libnovachiaki.a.

set(CMAKE_C_STANDARD 11)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

set(V   ${CMAKE_CURRENT_SOURCE_DIR}/vendor)
set(CK  ${V}/chiaki-ng)
set(TP  ${CK}/third-party)
set(GEN ${CMAKE_CURRENT_SOURCE_DIR}/gen)

set(CHIAKI_NAMES
    common sock session thread base64 http log ctrl rpcrypt takion senkusha
    streamconnection ecdh launchspec random gkcrypt audio audioreceiver audiosender
    videoreceiver frameprocessor packetstats discovery congestioncontrol stoppipe
    reorderqueue discoveryservice feedback feedbacksender controller takionsendbuffer
    time fec regist orientation bitstream aia
    remote/holepunch remote/rudp remote/rudpsendbuffer)
set(CHIAKI_SRC "")
foreach(n ${CHIAKI_NAMES})
    list(APPEND CHIAKI_SRC ${CK}/lib/src/${n}.c)
endforeach()

set(GF_SRC
    ${TP}/gf-complete/src/gf.c        ${TP}/gf-complete/src/gf_wgen.c
    ${TP}/gf-complete/src/gf_w4.c     ${TP}/gf-complete/src/gf_w8.c
    ${TP}/gf-complete/src/gf_w16.c    ${TP}/gf-complete/src/gf_w32.c
    ${TP}/gf-complete/src/gf_w64.c    ${TP}/gf-complete/src/gf_w128.c
    ${TP}/gf-complete/src/gf_rand.c   ${TP}/gf-complete/src/gf_general.c
    ${TP}/gf-complete/src/gf_cpu.c)
set(JER_SRC
    ${TP}/jerasure/src/galois.c    ${TP}/jerasure/src/jerasure.c
    ${TP}/jerasure/src/reed_sol.c  ${TP}/jerasure/src/cauchy.c
    ${TP}/jerasure/src/liberation.c)
set(PB_SRC
    ${TP}/nanopb/pb_common.c ${TP}/nanopb/pb_encode.c ${TP}/nanopb/pb_decode.c
    ${GEN}/takion.pb.c)
set(NOVA_DEPS_PREFIX "" CACHE PATH "Prefix with the libraries built by deps.sh")
if(NOT NOVA_DEPS_PREFIX)
    message(FATAL_ERROR "Set NOVA_DEPS_PREFIX (run deps.sh first)")
endif()

set(VENDOR_SRC ${CHIAKI_SRC} ${GF_SRC} ${JER_SRC} ${PB_SRC})
set_source_files_properties(${VENDOR_SRC} PROPERTIES COMPILE_OPTIONS "-w")
# Every curl handle the PSN code creates gets our CA bundle (see nova_curl_easy_init)
set_source_files_properties(${CK}/lib/src/remote/holepunch.c ${CK}/lib/src/aia.c PROPERTIES
    COMPILE_OPTIONS "-w;-include;${CMAKE_CURRENT_SOURCE_DIR}/nova_curl_hooks.h")

add_library(novachiaki STATIC ${VENDOR_SRC} nova_chiaki.c)

target_include_directories(novachiaki PRIVATE
    ${GEN}
    ${CK}/lib/include
    ${CK}/lib/src
    ${TP}/nanopb
    ${TP}/jerasure/include
    ${TP}/gf-complete/include
    ${NOVA_DEPS_PREFIX}/include)
target_include_directories(novachiaki PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include)
target_compile_definitions(novachiaki PRIVATE CHIAKI_LIB_ENABLE_MBEDTLS PB_C99_STATIC_ASSERT
    CURL_STATICLIB MINIUPNP_STATICLIB)

find_package(Threads REQUIRED)
target_link_libraries(novachiaki PUBLIC Threads::Threads)

option(NOVA_BUILD_HOST_TEST "Build a host test program" OFF)
if(NOVA_BUILD_HOST_TEST)
    add_executable(nova_host_test test/host_test.c)
    set(L ${NOVA_DEPS_PREFIX}/lib)
    target_link_libraries(nova_host_test novachiaki ${L}/libcurl.a ${L}/libmbedtls.a ${L}/libmbedx509.a
        ${L}/libmbedcrypto.a ${L}/libjson-c.a ${L}/libminiupnpc.a ${L}/libevent_core.a ${L}/libopus.a m)
endif()
