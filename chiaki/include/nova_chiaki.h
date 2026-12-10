// A small C API over chiaki-ng, shaped for calling from Swift.
// No chiaki types leak through this header.
#ifndef NOVA_CHIAKI_H
#define NOVA_CHIAKI_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Call once before anything else. Returns 0 on success.
int nova_lib_init(void);

/// Path to a PEM CA bundle, used for TLS to Sony's PSN servers. Call before any PSN function.
void nova_set_ca_file(const char *path);

/// Human-readable text for an error code returned by these functions.
const char *nova_error_string(int err);

/// Human-readable text for a session quit reason (from on_quit).
const char *nova_quit_reason_string(int reason);

// ───────────── Registration (pairing with the console, done once) ─────────────

typedef struct {
    char nickname[33];
    char regist_key[17];      // 16 chars + NUL
    uint8_t rp_key[16];
    uint8_t server_mac[6];
    uint32_t rp_key_type;
    int target;               // chiaki target value (PS5 >= 1000000)
} NovaRegisteredHost;

typedef enum { NOVA_REGIST_OK = 0, NOVA_REGIST_FAILED = 1, NOVA_REGIST_CANCELED = 2 } NovaRegistResult;

typedef void (*NovaLogCb)(int level, const char *msg, void *user);
typedef void (*NovaRegistCb)(int result, const NovaRegisteredHost *host, void *user);

typedef struct NovaRegist NovaRegist;

/// Starts pairing. `pin` is the 8-digit code shown on the console under
/// Settings › System › Remote Play › Link Device. `account_id` is the 8-byte PSN account ID.
/// The callback runs on a background thread. After it fires, call nova_regist_free
/// from a different thread (never from inside the callback).
NovaRegist *nova_regist_start(const char *host, bool ps5, const uint8_t account_id[8], uint32_t pin,
                              NovaRegistCb cb, NovaLogCb log_cb, void *user, int *err_out);
void nova_regist_free(NovaRegist *regist);

/// Wakes a console from rest mode. Returns 0 on success.
int nova_wakeup(const char *host, const char regist_key[16], bool ps5);

// ───────────── Streaming session ─────────────

typedef struct {
    void *user;
    NovaLogCb on_log;
    void (*on_connected)(void *user);
    void (*on_quit)(int reason, const char *reason_text, void *user);
    void (*on_login_pin_request)(bool pin_incorrect, void *user);
    void (*on_rumble)(uint8_t left, uint8_t right, void *user);
    /// DualSense adaptive trigger effect (raw 10-byte effect blocks; type is the effect mode).
    void (*on_trigger_effects)(uint8_t type_left, const uint8_t *left10, uint8_t type_right, const uint8_t *right10, void *user);
    /// DualSense haptics as PCM: interleaved int16 stereo (left/right actuator), 3000 Hz.
    void (*on_haptics)(const int16_t *samples, size_t frames, void *user);
    /// The console opened (kind 0), changed (1) or closed (2) its on-screen keyboard. text may be NULL.
    void (*on_keyboard)(int kind, const char *text, void *user);
    /// Progress text while connecting over PSN (internet without router setup).
    void (*on_status)(const char *text, void *user);
    /// Encoded video: Annex-B H.264 or H.265 access unit. Return false if it could not be decoded
    /// (the console will then send a new keyframe).
    bool (*on_video)(const uint8_t *buf, size_t size, int32_t frames_lost, bool frame_recovered, void *user);
    void (*on_audio_header)(uint8_t channels, uint32_t rate, uint32_t frame_size, void *user);
    /// One Opus packet.
    void (*on_audio_frame)(const uint8_t *buf, size_t size, void *user);
} NovaSessionCallbacks;

typedef struct {
    const char *host;
    bool ps5;
    char regist_key[16];
    uint8_t rp_key[16];
    uint8_t account_id[8];
    int resolution;           // 720 or 1080
    int fps;                  // 30 or 60
    int bitrate_kbps;         // 0 = default for the resolution
    bool hevc;                // H.265 (better quality per bit); PS5 only
    // PSN connection (internet, no router setup): set psn_token + duid; host, regist_key and rp_key unused
    const char *psn_token;    // PSN OAuth access token, NULL for a direct (LAN / port forwarded) connection
    uint8_t duid[32];         // console id from nova_psn_list_devices
} NovaConnectConfig;

typedef struct NovaSession NovaSession;

NovaSession *nova_session_create(const NovaConnectConfig *config, const NovaSessionCallbacks *callbacks, int *err_out);
int nova_session_start(NovaSession *session);
/// Stops, waits for the session threads and frees everything. Do not call from a callback.
void nova_session_free(NovaSession *session);

int nova_session_set_controller(NovaSession *session, uint32_t buttons, uint8_t l2, uint8_t r2,
                                int16_t left_x, int16_t left_y, int16_t right_x, int16_t right_y);
int nova_session_set_login_pin(NovaSession *session, const char *pin);
int nova_session_request_idr(NovaSession *session);
int nova_session_go_home(NovaSession *session);
int nova_session_goto_bed(NovaSession *session);
/// How many TLS chains mbedtls could not complete and iOS verified instead (diagnostics).
int nova_tls_system_trust_count(void);

/// The last PSN request a server refused (HTTP >= 400): returns the status code (0 if none) and
/// writes "host -> status line | a few harmless headers" into buf (diagnostics).
int nova_last_http_error(char *buf, int len);
void nova_clear_last_http_error(void);

/// Cancels a PSN connection attempt that is still running inside nova_session_start.
void nova_session_cancel(NovaSession *session);

// Console keyboard
int nova_session_keyboard_set_text(NovaSession *session, const char *text);
int nova_session_keyboard_accept(NovaSession *session);
int nova_session_keyboard_reject(NovaSession *session);

// Microphone (voice chat): enable once streaming, then push 48 kHz interleaved stereo int16.
int nova_session_set_mic(NovaSession *session, bool enabled);
void nova_session_mic_push(NovaSession *session, const int16_t *samples, size_t frames);

// ───────────── PSN account consoles ─────────────

typedef struct {
    char name[33];
    uint8_t duid[32];
    bool ps5;
    bool remoteplay_enabled;
} NovaPsnDevice;

/// Lists the consoles registered on the PSN account. Blocking (network). Returns 0 on success.
int nova_psn_list_devices(const char *psn_token, bool ps5, NovaPsnDevice *out, int max, int *count);

// Button bits (same values chiaki uses)
enum {
    NOVA_BTN_CROSS = 1 << 0, NOVA_BTN_CIRCLE = 1 << 1, NOVA_BTN_SQUARE = 1 << 2, NOVA_BTN_TRIANGLE = 1 << 3,
    NOVA_BTN_DPAD_LEFT = 1 << 4, NOVA_BTN_DPAD_RIGHT = 1 << 5, NOVA_BTN_DPAD_UP = 1 << 6, NOVA_BTN_DPAD_DOWN = 1 << 7,
    NOVA_BTN_L1 = 1 << 8, NOVA_BTN_R1 = 1 << 9, NOVA_BTN_L3 = 1 << 10, NOVA_BTN_R3 = 1 << 11,
    NOVA_BTN_OPTIONS = 1 << 12, NOVA_BTN_SHARE = 1 << 13, NOVA_BTN_TOUCHPAD = 1 << 14, NOVA_BTN_PS = 1 << 15
};

#ifdef __cplusplus
}
#endif

#endif
