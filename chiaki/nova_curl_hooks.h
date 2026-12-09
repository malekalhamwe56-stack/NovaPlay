// Force-included into chiaki's PSN sources: routes curl_easy_init through nova_curl_easy_init,
// which applies the CA bundle (mbedtls cannot read the iOS trust store).
#ifndef NOVA_CURL_HOOKS_H
#define NOVA_CURL_HOOKS_H
#include <curl/curl.h>
CURL *nova_curl_easy_init(void);
#define curl_easy_init nova_curl_easy_init
#endif
