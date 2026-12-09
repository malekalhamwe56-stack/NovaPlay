#include <stdlib.h>
// Host-side smoke test: proves the library links completely and the core
// paths run (init, session create/free, wakeup packet to loopback).
#include "nova_chiaki.h"
#include <stdio.h>
#include <string.h>

static void on_log(int level, const char *msg, void *user) { (void)user; printf("[log %d] %s\n", level, msg); }

int main(void)
{
    int err = nova_lib_init();
    printf("lib_init: %d (%s)\n", err, nova_error_string(err));
    if(err) return 1;

    NovaSessionCallbacks cb;
    memset(&cb, 0, sizeof(cb));
    cb.on_log = on_log;

    NovaConnectConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.host = "127.0.0.1";
    cfg.ps5 = true;
    memcpy(cfg.regist_key, "0123456789abcdef", 16);
    cfg.resolution = 1080;
    cfg.fps = 60;
    cfg.hevc = true;

    NovaSession *s = nova_session_create(&cfg, &cb, &err);
    printf("session_create: %s (%d)\n", s ? "ok" : "failed", err);
    nova_session_free(s);

    err = nova_wakeup("127.0.0.1", "0123456789abcdef", true);
    printf("wakeup to loopback: %d (%s)\n", err, nova_error_string(err));

    // PSN path with a PSN-mode session object (no network until start)
    NovaConnectConfig pcfg = cfg;
    pcfg.psn_token = "invalid-token";
    NovaSession *ps = nova_session_create(&pcfg, &cb, &err);
    printf("psn session_create: %s (%d)\n", ps ? "ok" : "failed", err);
    nova_session_cancel(ps);
    nova_session_free(ps);

    // Real request to Sony with a bogus token: proves curl + TLS + JSON work (expect an auth error)
    const char *ca = getenv("NOVA_CA_FILE");
    if(ca)
    {
        nova_set_ca_file(ca);
        NovaPsnDevice devs[8];
        int count = -1;
        err = nova_psn_list_devices("invalid-token", true, devs, 8, &count);
        printf("psn list devices (bogus token): %d (%s), count %d\n", err, nova_error_string(err), count);
    }
    return 0;
}
