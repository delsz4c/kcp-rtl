#include "kcp_ref.h"

#include <stdlib.h>

#include "ikcp.h"

struct kcp_ref_session {
    ikcpcb *kcp;
    kcp_ref_output_fn output;
    void *user;
};

static int kcp_ref_emit(const char *data, int length, ikcpcb *kcp, void *user)
{
    kcp_ref_session *session = (kcp_ref_session *)user;
    (void)kcp;
    if (session->output == NULL) {
        return 0;
    }
    return session->output((const uint8_t *)data, length, session->user);
}

kcp_ref_session *kcp_ref_create(uint32_t conv, kcp_ref_output_fn output, void *user)
{
    kcp_ref_session *session = (kcp_ref_session *)calloc(1, sizeof(*session));
    if (session == NULL) {
        return NULL;
    }
    session->output = output;
    session->user = user;
    session->kcp = ikcp_create(conv, session);
    if (session->kcp == NULL) {
        free(session);
        return NULL;
    }
    ikcp_setoutput(session->kcp, kcp_ref_emit);
    return session;
}

void kcp_ref_destroy(kcp_ref_session *session)
{
    if (session != NULL) {
        ikcp_release(session->kcp);
        free(session);
    }
}

int kcp_ref_send(kcp_ref_session *session, const uint8_t *data, int length)
{
    return ikcp_send(session->kcp, (const char *)data, length);
}

int kcp_ref_recv(kcp_ref_session *session, uint8_t *data, int length)
{
    return ikcp_recv(session->kcp, (char *)data, length);
}

int kcp_ref_peeksize(kcp_ref_session *session)
{
    return ikcp_peeksize(session->kcp);
}

int kcp_ref_input(kcp_ref_session *session, const uint8_t *data, int length)
{
    return ikcp_input(session->kcp, (const char *)data, length);
}

void kcp_ref_update(kcp_ref_session *session, uint32_t current_ms)
{
    ikcp_update(session->kcp, current_ms);
}

void kcp_ref_flush(kcp_ref_session *session)
{
    ikcp_flush(session->kcp);
}

int kcp_ref_waitsnd(kcp_ref_session *session)
{
    return ikcp_waitsnd(session->kcp);
}

int kcp_ref_set_mtu(kcp_ref_session *session, int mtu)
{
    return ikcp_setmtu(session->kcp, mtu);
}

int kcp_ref_set_stream(kcp_ref_session *session, int stream)
{
    session->kcp->stream = stream != 0;
    return 0;
}

int kcp_ref_configure(kcp_ref_session *session, int nodelay, int interval,
                      int fast_resend, int no_cwnd, int snd_wnd, int rcv_wnd)
{
    int result = ikcp_nodelay(session->kcp, nodelay, interval, fast_resend, no_cwnd);
    if (result != 0) {
        return result;
    }
    return ikcp_wndsize(session->kcp, snd_wnd, rcv_wnd);
}

void kcp_ref_get_state(kcp_ref_session *session, kcp_ref_state *state)
{
    ikcpcb *kcp = session->kcp;
    state->state = kcp->state;
    state->snd_una = kcp->snd_una;
    state->snd_nxt = kcp->snd_nxt;
    state->rcv_nxt = kcp->rcv_nxt;
    state->rmt_wnd = kcp->rmt_wnd;
    state->cwnd = kcp->cwnd;
    state->ssthresh = kcp->ssthresh;
    state->rx_srtt = kcp->rx_srtt;
    state->rx_rttval = kcp->rx_rttval;
    state->rx_rto = kcp->rx_rto;
    state->nsnd_buf = kcp->nsnd_buf;
    state->nsnd_que = kcp->nsnd_que;
    state->nrcv_buf = kcp->nrcv_buf;
    state->nrcv_que = kcp->nrcv_que;
    state->ackcount = kcp->ackcount;
    state->current = kcp->current;
}
