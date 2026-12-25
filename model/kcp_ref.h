#ifndef KCP_REF_H
#define KCP_REF_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct kcp_ref_session kcp_ref_session;

typedef int (*kcp_ref_output_fn)(const uint8_t *data, int length, void *user);

typedef struct kcp_ref_state {
    uint32_t state;
    uint32_t snd_una;
    uint32_t snd_nxt;
    uint32_t rcv_nxt;
    uint32_t rmt_wnd;
    uint32_t cwnd;
    uint32_t ssthresh;
    int32_t rx_srtt;
    int32_t rx_rttval;
    int32_t rx_rto;
    uint32_t nsnd_buf;
    uint32_t nsnd_que;
    uint32_t nrcv_buf;
    uint32_t nrcv_que;
    uint32_t ackcount;
    uint32_t current;
} kcp_ref_state;

kcp_ref_session *kcp_ref_create(uint32_t conv, kcp_ref_output_fn output, void *user);
void kcp_ref_destroy(kcp_ref_session *session);
int kcp_ref_send(kcp_ref_session *session, const uint8_t *data, int length);
int kcp_ref_recv(kcp_ref_session *session, uint8_t *data, int length);
int kcp_ref_peeksize(kcp_ref_session *session);
int kcp_ref_input(kcp_ref_session *session, const uint8_t *data, int length);
void kcp_ref_update(kcp_ref_session *session, uint32_t current_ms);
void kcp_ref_flush(kcp_ref_session *session);
int kcp_ref_waitsnd(kcp_ref_session *session);
int kcp_ref_set_mtu(kcp_ref_session *session, int mtu);
int kcp_ref_set_stream(kcp_ref_session *session, int stream);
int kcp_ref_configure(kcp_ref_session *session, int nodelay, int interval,
                      int fast_resend, int no_cwnd, int snd_wnd, int rcv_wnd);
void kcp_ref_get_state(kcp_ref_session *session, kcp_ref_state *state);

#ifdef __cplusplus
}
#endif

#endif
