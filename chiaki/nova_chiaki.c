#include "nova_chiaki.h"

#include <chiaki/common.h>
#include <chiaki/log.h>
#include <chiaki/regist.h>
#include <chiaki/discovery.h>
#include <chiaki/session.h>
#include <chiaki/controller.h>
#include <chiaki/audioreceiver.h>
#include <chiaki/audiosender.h>
#include <chiaki/remote/holepunch.h>

#include <curl/curl.h>
#include <opus/opus.h>
#include <mbedtls/ssl.h>
#include <mbedtls/x509_crt.h>
#ifdef __APPLE__
#include <Security/Security.h>
#endif

#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <strings.h>
#include <stdlib.h>
#include <string.h>

// ───────────── shared ─────────────

int nova_lib_init(void)
{
    curl_global_init(CURL_GLOBAL_DEFAULT);
    return (int)chiaki_lib_init();
}

static char g_ca_file[1024];

void nova_set_ca_file(const char *path)
{
    if(!path) { g_ca_file[0] = '\0'; return; }
    strncpy(g_ca_file, path, sizeof(g_ca_file) - 1);
}

// ───────────── TLS: servers that send an incomplete certificate chain ─────────────
// Some of Sony's push-notification servers send only their own certificate, without the
// intermediate CA. mbedtls only knows the roots in cacert.pem, so it cannot build the chain
// (chiaki-ng repairs this through AIA, but only with OpenSSL). When that happens we ask iOS:
// its trust evaluation completes missing intermediates itself and checks against the system
// roots. Only the "not trusted" verdict is replaced; the hostname, expiry and every other
// check stay with mbedtls, and the connection is still refused if iOS does not trust it.

typedef int (*NovaVerifyFn)(void *, mbedtls_x509_crt *, int, uint32_t *);
static NovaVerifyFn g_curl_verify = NULL;
static __thread bool t_chain_untrusted = false;
static atomic_int g_system_trust_used;

static bool nova_system_trusts(const mbedtls_x509_crt *leaf)
{
#ifdef __APPLE__
    CFMutableArrayRef certs = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    if(!certs)
        return false;
    for(const mbedtls_x509_crt *c = leaf; c && c->raw.p && c->raw.len; c = c->next)
    {
        CFDataRef der = CFDataCreate(NULL, c->raw.p, (CFIndex)c->raw.len);
        if(!der)
            continue;
        SecCertificateRef cert = SecCertificateCreateWithData(NULL, der);
        CFRelease(der);
        if(cert)
        {
            CFArrayAppendValue(certs, cert);
            CFRelease(cert);
        }
    }
    bool ok = false;
    if(CFArrayGetCount(certs) > 0)
    {
        SecPolicyRef policy = SecPolicyCreateSSL(true, NULL);   // server auth; mbedtls checks the name
        SecTrustRef trust = NULL;
        if(policy && SecTrustCreateWithCertificates(certs, policy, &trust) == errSecSuccess && trust)
        {
            SecTrustSetNetworkFetchAllowed(trust, true);       // fetch the missing intermediate
            CFErrorRef err = NULL;
            ok = SecTrustEvaluateWithError(trust, &err);
            if(err)
                CFRelease(err);
        }
        if(trust)
            CFRelease(trust);
        if(policy)
            CFRelease(policy);
    }
    CFRelease(certs);
    return ok;
#else
    (void)leaf;
    return false;
#endif
}

// mbedtls calls this for every certificate of the chain it built, top first, the server's own
// certificate (depth 0) last.
static int nova_verify_cb(void *p, mbedtls_x509_crt *crt, int depth, uint32_t *flags)
{
    if(*flags & MBEDTLS_X509_BADCERT_NOT_TRUSTED)
    {
        t_chain_untrusted = true;
        *flags &= ~(uint32_t)MBEDTLS_X509_BADCERT_NOT_TRUSTED;
    }
    if(depth == 0)
    {
        if(t_chain_untrusted)
        {
            if(nova_system_trusts(crt))
                atomic_fetch_add(&g_system_trust_used, 1);
            else
                *flags |= MBEDTLS_X509_BADCERT_NOT_TRUSTED;
        }
        t_chain_untrusted = false;
    }
    // curl's own callback: honours VERIFYPEER/VERIFYHOST and reports errors
    return g_curl_verify ? g_curl_verify(p, crt, depth, flags) : 0;
}

static CURLcode nova_ssl_ctx_cb(CURL *curl, void *ssl_ctx, void *user)
{
    (void)curl; (void)user;
    mbedtls_ssl_config *conf = ssl_ctx;
    if(conf && conf->f_vrfy && conf->f_vrfy != nova_verify_cb)
    {
        g_curl_verify = conf->f_vrfy;
        mbedtls_ssl_conf_verify(conf, nova_verify_cb, conf->p_vrfy);
    }
    return CURLE_OK;
}

int nova_tls_system_trust_count(void)
{
    return atomic_load(&g_system_trust_used);
}

// ───────────── diagnostics: why a PSN server refused a request ─────────────
// With CURLOPT_FAILONERROR chiaki only logs "HTTP code 403". curl still passes every response
// header to the header callback before giving up, so we keep the status line and a few
// harmless headers (server, content type, CDN/firewall markers) of the last refused request.
// Cookies, tokens and anything else are never stored.

static __thread long t_hdr_code = 0;
static __thread CURL *t_hdr_handle = NULL;
static pthread_mutex_t g_http_err_lock = PTHREAD_MUTEX_INITIALIZER;
static char g_http_err[900];
static long g_http_err_code = 0;

static bool nova_header_wanted(const char *line, size_t n)
{
    static const char *names[] = {
        "server:", "content-type:", "content-length:", "www-authenticate:", "retry-after:",
        "via:", "x-cache:", "x-amz", "x-psn", "x-np-", "x-request-id:", "x-envoy", "cf-ray:",
        "x-akamai", "akamai-", "x-error", "x-reason", "x-sie", "x-sce",
    };
    for(size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++)
    {
        size_t l = strlen(names[i]);
        if(n >= l && strncasecmp(line, names[i], l) == 0)
            return true;
    }
    return false;
}

static void nova_http_err_append(const char *s, size_t n)
{
    while(n && (s[n - 1] == '\r' || s[n - 1] == '\n' || s[n - 1] == ' '))
        n--;
    if(n > 160)
        n = 160;
    size_t used = strlen(g_http_err);
    if(used + n + 4 >= sizeof(g_http_err))
        return;
    if(used)
    {
        memcpy(g_http_err + used, " | ", 3);
        used += 3;
    }
    for(size_t i = 0; i < n; i++)
        g_http_err[used + i] = (s[i] >= 0x20 && s[i] < 0x7f) ? s[i] : '?';
    g_http_err[used + n] = '\0';
}

static size_t nova_header_cb(char *data, size_t size, size_t nitems, void *user)
{
    size_t n = size * nitems;
    if(n >= 5 && strncmp(data, "HTTP/", 5) == 0)
    {
        const char *sp = memchr(data, ' ', n);
        t_hdr_code = sp ? strtol(sp + 1, NULL, 10) : 0;
        t_hdr_handle = user;
        if(t_hdr_code >= 400)
        {
            const char *url = NULL;
            char host[128] = "?";
            if(curl_easy_getinfo((CURL *)user, CURLINFO_EFFECTIVE_URL, &url) == CURLE_OK && url)
            {
                const char *h = strstr(url, "://");
                h = h ? h + 3 : url;
                size_t hl = strcspn(h, "/?#");
                if(hl >= sizeof(host))
                    hl = sizeof(host) - 1;
                memcpy(host, h, hl);
                host[hl] = '\0';
            }
            pthread_mutex_lock(&g_http_err_lock);
            g_http_err_code = t_hdr_code;
            snprintf(g_http_err, sizeof(g_http_err), "%s ->", host);
            size_t used = strlen(g_http_err);
            g_http_err[used] = ' ';
            g_http_err[used + 1] = '\0';
            size_t m = n;
            while(m && (data[m - 1] == '\r' || data[m - 1] == '\n'))
                m--;
            if(m > 120)
                m = 120;
            strncat(g_http_err, data, m);
            pthread_mutex_unlock(&g_http_err_lock);
        }
        return n;
    }
    if(t_hdr_code >= 400 && t_hdr_handle == user && nova_header_wanted(data, n))
    {
        pthread_mutex_lock(&g_http_err_lock);
        nova_http_err_append(data, n);
        pthread_mutex_unlock(&g_http_err_lock);
    }
    return n;
}

int nova_last_http_error(char *buf, int len)
{
    pthread_mutex_lock(&g_http_err_lock);
    long code = g_http_err_code;
    if(buf && len > 0)
    {
        strncpy(buf, g_http_err, (size_t)len - 1);
        buf[len - 1] = '\0';
    }
    pthread_mutex_unlock(&g_http_err_lock);
    return (int)code;
}

void nova_clear_last_http_error(void)
{
    pthread_mutex_lock(&g_http_err_lock);
    g_http_err[0] = '\0';
    g_http_err_code = 0;
    pthread_mutex_unlock(&g_http_err_lock);
}

// Every curl handle in chiaki's PSN code is created through this (see nova_curl_hooks.h)
CURL *nova_curl_easy_init(void)
{
    CURL *c = curl_easy_init();
    if(c && g_ca_file[0])
        curl_easy_setopt(c, CURLOPT_CAINFO, g_ca_file);
    if(c)
    {
        curl_easy_setopt(c, CURLOPT_SSL_CTX_FUNCTION, nova_ssl_ctx_cb);
        curl_easy_setopt(c, CURLOPT_HEADERFUNCTION, nova_header_cb);
        curl_easy_setopt(c, CURLOPT_HEADERDATA, (void *)c);
    }
    return c;
}

const char *nova_error_string(int err)
{
    return chiaki_error_string((ChiakiErrorCode)err);
}

const char *nova_quit_reason_string(int reason)
{
    return chiaki_quit_reason_string((ChiakiQuitReason)reason);
}

typedef struct {
    NovaLogCb cb;
    void *user;
} LogTarget;

static void log_forward(ChiakiLogLevel level, const char *msg, void *user)
{
    LogTarget *t = user;
    if(t && t->cb)
        t->cb((int)level, msg, t->user);
}

static uint32_t log_mask(void)
{
    return CHIAKI_LOG_ERROR | CHIAKI_LOG_WARNING | CHIAKI_LOG_INFO;
}

// ───────────── registration ─────────────

struct NovaRegist {
    ChiakiRegist regist;
    ChiakiLog log;
    LogTarget log_target;
    NovaRegistCb cb;
    void *user;
    char host[256];
};

static void regist_cb(ChiakiRegistEvent *event, void *user)
{
    NovaRegist *r = user;
    NovaRegisteredHost out;
    memset(&out, 0, sizeof(out));
    int result = NOVA_REGIST_FAILED;
    switch(event->type)
    {
        case CHIAKI_REGIST_EVENT_TYPE_FINISHED_SUCCESS:
        {
            result = NOVA_REGIST_OK;
            ChiakiRegisteredHost *h = event->registered_host;
            memcpy(out.nickname, h->server_nickname, sizeof(h->server_nickname) < 32 ? sizeof(h->server_nickname) : 32);
            memcpy(out.regist_key, h->rp_regist_key, 16);
            memcpy(out.rp_key, h->rp_key, 16);
            memcpy(out.server_mac, h->server_mac, 6);
            out.rp_key_type = h->rp_key_type;
            out.target = (int)h->target;
            break;
        }
        case CHIAKI_REGIST_EVENT_TYPE_FINISHED_CANCELED:
            result = NOVA_REGIST_CANCELED;
            break;
        default:
            result = NOVA_REGIST_FAILED;
            break;
    }
    if(r->cb)
        r->cb(result, result == NOVA_REGIST_OK ? &out : NULL, r->user);
}

NovaRegist *nova_regist_start(const char *host, bool ps5, const uint8_t account_id[8], uint32_t pin,
                              NovaRegistCb cb, NovaLogCb log_cb, void *user, int *err_out)
{
    NovaRegist *r = calloc(1, sizeof(NovaRegist));
    if(!r)
    {
        if(err_out) *err_out = CHIAKI_ERR_MEMORY;
        return NULL;
    }
    r->cb = cb;
    r->user = user;
    r->log_target.cb = log_cb;
    r->log_target.user = user;
    chiaki_log_init(&r->log, log_mask(), log_forward, &r->log_target);
    strncpy(r->host, host, sizeof(r->host) - 1);

    ChiakiRegistInfo info;
    memset(&info, 0, sizeof(info));
    info.target = ps5 ? CHIAKI_TARGET_PS5_1 : CHIAKI_TARGET_PS4_10;
    info.host = r->host;
    info.broadcast = false;
    info.psn_online_id = NULL;
    memcpy(info.psn_account_id, account_id, CHIAKI_PSN_ACCOUNT_ID_SIZE);
    info.pin = pin;
    info.console_pin = 0;
    info.holepunch_info = NULL;
    info.rudp = NULL;

    ChiakiErrorCode err = chiaki_regist_start(&r->regist, &r->log, &info, regist_cb, r);
    if(err_out) *err_out = (int)err;
    if(err != CHIAKI_ERR_SUCCESS)
    {
        free(r);
        return NULL;
    }
    return r;
}

void nova_regist_free(NovaRegist *r)
{
    if(!r)
        return;
    chiaki_regist_stop(&r->regist);
    chiaki_regist_fini(&r->regist);
    free(r);
}

// ───────────── wakeup ─────────────

int nova_wakeup(const char *host, const char regist_key[16], bool ps5)
{
    char hex[17];
    memcpy(hex, regist_key, 16);
    hex[16] = '\0';
    uint64_t credential = (uint64_t)strtoull(hex, NULL, 16);
    ChiakiLog log;
    chiaki_log_init(&log, CHIAKI_LOG_ERROR, NULL, NULL);
    return (int)chiaki_discovery_wakeup(&log, NULL, host, credential, ps5);
}

// ───────────── session ─────────────

struct NovaSession {
    ChiakiSession session;
    ChiakiLog log;
    LogTarget log_target;
    NovaSessionCallbacks cb;
    ChiakiControllerState controller;
    char host[256];
    bool started;
    // PSN
    ChiakiHolepunchSession holepunch;
    uint8_t duid[32];
    bool psn;
    atomic_bool canceled;
    // microphone
    ChiakiMutex mic_mutex;
    ChiakiAudioSender *mic_sender;
    OpusEncoder *mic_encoder;
    bool mic_connected;
    int16_t mic_buf[480 * 2];
    size_t mic_fill;
};

#define NOVA_MIC_RATE 48000
#define NOVA_MIC_FRAME 480      // 10 ms
#define NOVA_MIC_PACKET 40      // the console expects fixed 40-byte Opus frames

static void session_event_cb(ChiakiEvent *event, void *user)
{
    NovaSession *s = user;
    switch(event->type)
    {
        case CHIAKI_EVENT_CONNECTED:
            if(s->cb.on_connected) s->cb.on_connected(s->cb.user);
            break;
        case CHIAKI_EVENT_QUIT:
            if(s->cb.on_quit) s->cb.on_quit((int)event->quit.reason, event->quit.reason_str, s->cb.user);
            break;
        case CHIAKI_EVENT_LOGIN_PIN_REQUEST:
            if(s->cb.on_login_pin_request) s->cb.on_login_pin_request(event->login_pin_request.pin_incorrect, s->cb.user);
            break;
        case CHIAKI_EVENT_RUMBLE:
            if(s->cb.on_rumble) s->cb.on_rumble(event->rumble.left, event->rumble.right, s->cb.user);
            break;
        case CHIAKI_EVENT_TRIGGER_EFFECTS:
            if(s->cb.on_trigger_effects)
                s->cb.on_trigger_effects(event->trigger_effects.type_left, event->trigger_effects.left,
                                         event->trigger_effects.type_right, event->trigger_effects.right, s->cb.user);
            break;
        case CHIAKI_EVENT_KEYBOARD_OPEN:
        case CHIAKI_EVENT_KEYBOARD_TEXT_CHANGE:
        case CHIAKI_EVENT_KEYBOARD_REMOTE_CLOSE:
            if(s->cb.on_keyboard)
            {
                int kind = event->type == CHIAKI_EVENT_KEYBOARD_OPEN ? 0 : event->type == CHIAKI_EVENT_KEYBOARD_TEXT_CHANGE ? 1 : 2;
                s->cb.on_keyboard(kind, kind == 2 ? NULL : event->keyboard.text_str, s->cb.user);
            }
            break;
        case CHIAKI_EVENT_HOLEPUNCH:
            if(s->cb.on_status)
                s->cb.on_status(event->data_holepunch.finished ? "psn:data-ready" : "psn:data", s->cb.user);
            break;
        default:
            break;
    }
}

static bool session_video_cb(uint8_t *buf, size_t buf_size, int32_t frames_lost, bool frame_recovered, void *user)
{
    NovaSession *s = user;
    if(!s->cb.on_video)
        return true;
    return s->cb.on_video(buf, buf_size, frames_lost, frame_recovered, s->cb.user);
}

static void session_audio_header_cb(ChiakiAudioHeader *header, void *user)
{
    NovaSession *s = user;
    if(s->cb.on_audio_header)
        s->cb.on_audio_header(header->channels, header->rate, header->frame_size, s->cb.user);
}

static void session_audio_frame_cb(uint8_t *buf, size_t buf_size, void *user)
{
    NovaSession *s = user;
    if(s->cb.on_audio_frame)
        s->cb.on_audio_frame(buf, buf_size, s->cb.user);
}

static void session_haptics_frame_cb(uint8_t *buf, size_t buf_size, void *user)
{
    NovaSession *s = user;
    const size_t frame_bytes = 2 * sizeof(int16_t);
    if(!s->cb.on_haptics || buf_size == 0 || (buf_size % frame_bytes) != 0)
        return;
    int16_t tmp[512];
    size_t frames = buf_size / frame_bytes;
    if(frames * 2 > sizeof(tmp) / sizeof(tmp[0]))
        frames = sizeof(tmp) / sizeof(tmp[0]) / 2;
    memcpy(tmp, buf, frames * frame_bytes); // buffer may be unaligned
    s->cb.on_haptics(tmp, frames, s->cb.user);
}

NovaSession *nova_session_create(const NovaConnectConfig *config, const NovaSessionCallbacks *callbacks, int *err_out)
{
    NovaSession *s = calloc(1, sizeof(NovaSession));
    if(!s)
    {
        if(err_out) *err_out = CHIAKI_ERR_MEMORY;
        return NULL;
    }
    s->cb = *callbacks;
    s->log_target.cb = callbacks->on_log;
    s->log_target.user = callbacks->user;
    chiaki_log_init(&s->log, log_mask(), log_forward, &s->log_target);
    strncpy(s->host, config->host, sizeof(s->host) - 1);

    ChiakiConnectInfo info;
    memset(&info, 0, sizeof(info));
    info.ps5 = config->ps5;
    info.host = s->host;
    memcpy(info.regist_key, config->regist_key, CHIAKI_SESSION_AUTH_SIZE);
    memcpy(info.morning, config->rp_key, sizeof(info.morning));
    memcpy(info.psn_account_id, config->account_id, CHIAKI_PSN_ACCOUNT_ID_SIZE);

    ChiakiVideoResolutionPreset res = config->resolution >= 1080 ? CHIAKI_VIDEO_RESOLUTION_PRESET_1080p
                                                                  : CHIAKI_VIDEO_RESOLUTION_PRESET_720p;
    ChiakiVideoFPSPreset fps = config->fps >= 60 ? CHIAKI_VIDEO_FPS_PRESET_60 : CHIAKI_VIDEO_FPS_PRESET_30;
    chiaki_connect_video_profile_preset(&info.video_profile, res, fps);
    if(config->bitrate_kbps > 0)
        info.video_profile.bitrate = (unsigned int)config->bitrate_kbps;
    info.video_profile.codec = (config->ps5 && config->hevc) ? CHIAKI_CODEC_H265 : CHIAKI_CODEC_H264;
    info.video_profile_auto_downgrade = true;
    info.enable_keyboard = true;
    info.enable_dualsense = true;
    info.audio_video_disabled = CHIAKI_NONE_DISABLED;
    info.auto_regist = false;
    info.holepunch_session = NULL;
    if(config->psn_token && config->psn_token[0])
    {
        s->psn = true;
        memcpy(s->duid, config->duid, sizeof(s->duid));
        memcpy(info.psn_account_id, config->account_id, CHIAKI_PSN_ACCOUNT_ID_SIZE);
        s->holepunch = chiaki_holepunch_session_init(config->psn_token, &s->log);
        if(!s->holepunch)
        {
            if(err_out) *err_out = CHIAKI_ERR_MEMORY;
            free(s);
            return NULL;
        }
        info.holepunch_session = s->holepunch;
        strncpy(s->host, "psn", sizeof(s->host) - 1);
    }
    info.rudp_sock = NULL;
    info.packet_loss_max = 0.05;
    info.enable_idr_on_fec_failure = true;

    ChiakiErrorCode err = chiaki_session_init(&s->session, &info, &s->log);
    if(err_out) *err_out = (int)err;
    if(err != CHIAKI_ERR_SUCCESS)
    {
        if(s->holepunch)
            chiaki_holepunch_session_fini(s->holepunch);
        free(s);
        return NULL;
    }
    // From here the session owns the holepunch session (chiaki_session_fini frees it)
    chiaki_mutex_init(&s->mic_mutex, false);

    chiaki_session_set_event_cb(&s->session, session_event_cb, s);
    chiaki_session_set_video_sample_cb(&s->session, session_video_cb, s);
    ChiakiAudioSink sink;
    memset(&sink, 0, sizeof(sink));
    sink.user = s;
    sink.header_cb = session_audio_header_cb;
    sink.frame_cb = session_audio_frame_cb;
    chiaki_session_set_audio_sink(&s->session, &sink);
    ChiakiAudioSink haptics;
    memset(&haptics, 0, sizeof(haptics));
    haptics.user = s;
    haptics.frame_cb = session_haptics_frame_cb;
    chiaki_session_set_haptics_sink(&s->session, &haptics);
    chiaki_controller_state_set_idle(&s->controller);
    return s;
}

static void status(NovaSession *s, const char *text)
{
    if(s->cb.on_status)
        s->cb.on_status(text, s->cb.user);
}

// The steps chiaki-ng's GUI runs before starting a PSN session: find a path to the console
// through Sony's servers (STUN, UPnP if the router allows it, hole punching) for the control channel.
static ChiakiErrorCode psn_connect(NovaSession *s)
{
    ChiakiHolepunchSession h = s->holepunch;
    ChiakiHolepunchConsoleType type = s->session.connect_info.ps5 ? CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5 : CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS4;
    status(s, "psn:upnp");
    ChiakiErrorCode err = chiaki_holepunch_upnp_discover(h);
    if(err != CHIAKI_ERR_SUCCESS) return err;
    if(atomic_load(&s->canceled)) return CHIAKI_ERR_CANCELED;
    status(s, "psn:session");
    err = chiaki_holepunch_session_create(h);
    if(err != CHIAKI_ERR_SUCCESS) return err;
    err = holepunch_session_create_offer(h);
    if(err != CHIAKI_ERR_SUCCESS) return err;
    if(atomic_load(&s->canceled)) return CHIAKI_ERR_CANCELED;
    status(s, "psn:start");
    err = chiaki_holepunch_session_start(h, s->duid, type);
    if(err != CHIAKI_ERR_SUCCESS) return err;
    if(atomic_load(&s->canceled)) return CHIAKI_ERR_CANCELED;
    status(s, "psn:punch");
    err = chiaki_holepunch_session_punch_hole(h, CHIAKI_HOLEPUNCH_PORT_TYPE_CTRL);
    if(err != CHIAKI_ERR_SUCCESS) return err;
    status(s, "psn:ready");
    return CHIAKI_ERR_SUCCESS;
}

void nova_session_cancel(NovaSession *s)
{
    if(!s) return;
    atomic_store(&s->canceled, true);
    if(s->psn && s->holepunch && !s->started)
        chiaki_holepunch_main_thread_cancel(s->holepunch, true);
}

int nova_session_start(NovaSession *s)
{
    if(s->psn)
    {
        ChiakiErrorCode perr = psn_connect(s);
        if(perr != CHIAKI_ERR_SUCCESS)
            return (int)perr;
        if(atomic_load(&s->canceled))
            return CHIAKI_ERR_CANCELED;
    }
    ChiakiErrorCode err = chiaki_session_start(&s->session);
    if(err == CHIAKI_ERR_SUCCESS)
        s->started = true;
    return (int)err;
}

void nova_session_free(NovaSession *s)
{
    if(!s)
        return;
    if(s->started)
    {
        chiaki_session_stop(&s->session);
        chiaki_session_join(&s->session);
    }
    chiaki_session_fini(&s->session);
    chiaki_mutex_lock(&s->mic_mutex);
    if(s->mic_sender) chiaki_audio_sender_free(s->mic_sender);
    if(s->mic_encoder) opus_encoder_destroy(s->mic_encoder);
    s->mic_sender = NULL; s->mic_encoder = NULL;
    chiaki_mutex_unlock(&s->mic_mutex);
    chiaki_mutex_fini(&s->mic_mutex);
    free(s);
}

int nova_session_set_controller(NovaSession *s, uint32_t buttons, uint8_t l2, uint8_t r2,
                                int16_t left_x, int16_t left_y, int16_t right_x, int16_t right_y)
{
    s->controller.buttons = buttons;
    s->controller.l2_state = l2;
    s->controller.r2_state = r2;
    s->controller.left_x = left_x;
    s->controller.left_y = left_y;
    s->controller.right_x = right_x;
    s->controller.right_y = right_y;
    return (int)chiaki_session_set_controller_state(&s->session, &s->controller);
}

int nova_session_set_login_pin(NovaSession *s, const char *pin)
{
    return (int)chiaki_session_set_login_pin(&s->session, (const uint8_t *)pin, strlen(pin));
}

int nova_session_request_idr(NovaSession *s)
{
    return (int)chiaki_session_request_idr(&s->session);
}

int nova_session_go_home(NovaSession *s)
{
    return (int)chiaki_session_go_home(&s->session);
}

int nova_session_goto_bed(NovaSession *s)
{
    return (int)chiaki_session_goto_bed(&s->session);
}

// ───────────── keyboard ─────────────

int nova_session_keyboard_set_text(NovaSession *s, const char *text)
{
    return (int)chiaki_session_keyboard_set_text(&s->session, text ? text : "");
}

int nova_session_keyboard_accept(NovaSession *s)
{
    return (int)chiaki_session_keyboard_accept(&s->session);
}

int nova_session_keyboard_reject(NovaSession *s)
{
    return (int)chiaki_session_keyboard_reject(&s->session);
}

// ───────────── microphone ─────────────

int nova_session_set_mic(NovaSession *s, bool enabled)
{
    chiaki_mutex_lock(&s->mic_mutex);
    ChiakiErrorCode err = CHIAKI_ERR_SUCCESS;
    if(enabled && !s->mic_encoder)
    {
        int oerr = 0;
        s->mic_encoder = opus_encoder_create(NOVA_MIC_RATE, 2, OPUS_APPLICATION_RESTRICTED_LOWDELAY, &oerr);
        if(oerr != OPUS_OK || !s->mic_encoder)
        {
            s->mic_encoder = NULL;
            chiaki_mutex_unlock(&s->mic_mutex);
            return CHIAKI_ERR_UNKNOWN;
        }
        // 40 bytes every 10 ms = constant 32 kbit/s (same settings as chiaki-ng)
        opus_encoder_ctl(s->mic_encoder, OPUS_SET_BITRATE(NOVA_MIC_PACKET * 8 * 100));
        opus_encoder_ctl(s->mic_encoder, OPUS_SET_VBR(0));
        opus_encoder_ctl(s->mic_encoder, OPUS_SET_SIGNAL(OPUS_SIGNAL_VOICE));
        opus_encoder_ctl(s->mic_encoder, OPUS_SET_PHASE_INVERSION_DISABLED(1));
        s->mic_sender = chiaki_audio_sender_new(&s->log, &s->session);
        s->mic_fill = 0;
    }
    if(enabled && !s->mic_connected)
    {
        err = chiaki_session_connect_microphone(&s->session);
        if(err == CHIAKI_ERR_SUCCESS)
            s->mic_connected = true;
    }
    if(s->mic_connected)
        err = chiaki_session_toggle_microphone(&s->session, !enabled);
    chiaki_mutex_unlock(&s->mic_mutex);
    return (int)err;
}

void nova_session_mic_push(NovaSession *s, const int16_t *samples, size_t frames)
{
    if(!s || !samples)
        return;
    chiaki_mutex_lock(&s->mic_mutex);
    if(!s->mic_encoder || !s->mic_sender)
    {
        chiaki_mutex_unlock(&s->mic_mutex);
        return;
    }
    uint8_t packet[NOVA_MIC_PACKET];
    while(frames > 0)
    {
        size_t take = NOVA_MIC_FRAME - s->mic_fill;
        if(take > frames) take = frames;
        memcpy(s->mic_buf + s->mic_fill * 2, samples, take * 2 * sizeof(int16_t));
        s->mic_fill += take;
        samples += take * 2;
        frames -= take;
        if(s->mic_fill == NOVA_MIC_FRAME)
        {
            int r = opus_encode(s->mic_encoder, s->mic_buf, NOVA_MIC_FRAME, packet, sizeof(packet));
            if(r == NOVA_MIC_PACKET)
                chiaki_audio_sender_opus_data(s->mic_sender, packet, (size_t)r);
            s->mic_fill = 0;
        }
    }
    chiaki_mutex_unlock(&s->mic_mutex);
}

// ───────────── PSN account consoles ─────────────

int nova_psn_list_devices(const char *psn_token, bool ps5, NovaPsnDevice *out, int max, int *count)
{
    if(count) *count = 0;
    ChiakiLog log;
    chiaki_log_init(&log, CHIAKI_LOG_ERROR | CHIAKI_LOG_WARNING, NULL, NULL);
    ChiakiHolepunchDeviceInfo *devices = NULL;
    size_t n = 0;
    ChiakiErrorCode err = chiaki_holepunch_list_devices(psn_token,
        ps5 ? CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5 : CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS4, &devices, &n, &log);
    if(err != CHIAKI_ERR_SUCCESS)
        return (int)err;
    int c = 0;
    for(size_t i = 0; i < n && c < max; i++)
    {
        memset(&out[c], 0, sizeof(out[c]));
        memcpy(out[c].name, devices[i].device_name, sizeof(devices[i].device_name));
        out[c].name[sizeof(out[c].name) - 1] = '\0';
        memcpy(out[c].duid, devices[i].device_uid, sizeof(out[c].duid));
        out[c].ps5 = devices[i].type == CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5;
        out[c].remoteplay_enabled = devices[i].remoteplay_enabled;
        c++;
    }
    chiaki_holepunch_free_device_list(&devices);
    if(count) *count = c;
    return 0;
}
