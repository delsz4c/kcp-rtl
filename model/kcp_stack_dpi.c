#include "kcp_ref.h"
#include "svdpi.h"

#include <stdint.h>
#include <string.h>

#define KCP_STACK_DPI_SESSIONS 4
#define KCP_STACK_DPI_MAX_DATAGRAM 9000
#define KCP_STACK_DPI_QUEUE_DEPTH 128

typedef struct {
    kcp_ref_session *session;
    uint8_t data[KCP_STACK_DPI_QUEUE_DEPTH][KCP_STACK_DPI_MAX_DATAGRAM];
    int length[KCP_STACK_DPI_QUEUE_DEPTH];
    int read_ptr;
    int write_ptr;
    int count;
    int overflow;
} kcp_stack_dpi_endpoint;

static kcp_stack_dpi_endpoint endpoints[KCP_STACK_DPI_SESSIONS];

static kcp_stack_dpi_endpoint *endpoint_get(int index)
{
    if (index < 0 || index >= KCP_STACK_DPI_SESSIONS) {
        return 0;
    }
    return &endpoints[index];
}

static void endpoint_reset(kcp_stack_dpi_endpoint *endpoint)
{
    if (endpoint == 0) {
        return;
    }
    kcp_ref_destroy(endpoint->session);
    memset(endpoint, 0, sizeof(*endpoint));
}

static int endpoint_emit(const uint8_t *data, int length, void *user)
{
    kcp_stack_dpi_endpoint *endpoint = (kcp_stack_dpi_endpoint *)user;
    if (length < 0 || length > KCP_STACK_DPI_MAX_DATAGRAM ||
        endpoint->count == KCP_STACK_DPI_QUEUE_DEPTH) {
        endpoint->overflow = 1;
        return -1;
    }
    memcpy(endpoint->data[endpoint->write_ptr], data, (size_t)length);
    endpoint->length[endpoint->write_ptr] = length;
    endpoint->write_ptr = (endpoint->write_ptr + 1) % KCP_STACK_DPI_QUEUE_DEPTH;
    endpoint->count++;
    return 0;
}

int kcp_stack_dpi_create(int index, uint32_t conv, int no_cwnd, int stream,
                         int mtu, int snd_wnd, int rcv_wnd)
{
    kcp_stack_dpi_endpoint *endpoint = endpoint_get(index);
    int result;
    if (endpoint == 0) {
        return -100;
    }
    endpoint_reset(endpoint);
    endpoint->session = kcp_ref_create(conv, endpoint_emit, endpoint);
    if (endpoint->session == 0) {
        return -101;
    }
    result = kcp_ref_configure(endpoint->session, 1, 10, 2, no_cwnd,
                               snd_wnd, rcv_wnd);
    if (result == 0) {
        result = kcp_ref_set_mtu(endpoint->session, mtu);
    }
    if (result == 0) {
        result = kcp_ref_set_stream(endpoint->session, stream);
    }
    if (result != 0) {
        endpoint_reset(endpoint);
        return result;
    }
    return 0;
}

void kcp_stack_dpi_destroy(int index)
{
    endpoint_reset(endpoint_get(index));
}

int kcp_stack_dpi_send(int index, const svOpenArrayHandle data, int length)
{
    kcp_stack_dpi_endpoint *endpoint = endpoint_get(index);
    const uint8_t *bytes;
    if (endpoint == 0 || endpoint->session == 0 ||
        length < 0 || length > svSize(data, 1)) {
        return -100;
    }
    bytes = (const uint8_t *)svGetArrayPtr(data);
    if (bytes == 0 && length != 0) {
        return -101;
    }
    return kcp_ref_send(endpoint->session, bytes, length);
}

int kcp_stack_dpi_recv(int index, svOpenArrayHandle data)
{
    kcp_stack_dpi_endpoint *endpoint = endpoint_get(index);
    uint8_t *bytes;
    int length;
    int result;
    if (endpoint == 0 || endpoint->session == 0) {
        return -100;
    }
    length = kcp_ref_peeksize(endpoint->session);
    if (length < 0) {
        return length;
    }
    if (length > svSize(data, 1)) {
        return -101;
    }
    bytes = (uint8_t *)svGetArrayPtr(data);
    if (bytes == 0 && length != 0) {
        return -102;
    }
    result = kcp_ref_recv(endpoint->session, bytes, length);
    return result == length ? length : -103;
}

int kcp_stack_dpi_input(int index, const svOpenArrayHandle data, int length)
{
    kcp_stack_dpi_endpoint *endpoint = endpoint_get(index);
    const uint8_t *bytes;
    if (endpoint == 0 || endpoint->session == 0 ||
        length < 0 || length > svSize(data, 1) ||
        length > KCP_STACK_DPI_MAX_DATAGRAM) {
        return -100;
    }
    bytes = (const uint8_t *)svGetArrayPtr(data);
    if (bytes == 0 && length != 0) {
        return -101;
    }
    return kcp_ref_input(endpoint->session, bytes, length);
}

void kcp_stack_dpi_update(int index, uint32_t current_ms)
{
    kcp_stack_dpi_endpoint *endpoint = endpoint_get(index);
    if (endpoint != 0 && endpoint->session != 0) {
        kcp_ref_update(endpoint->session, current_ms);
    }
}

void kcp_stack_dpi_flush(int index)
{
    kcp_stack_dpi_endpoint *endpoint = endpoint_get(index);
    if (endpoint != 0 && endpoint->session != 0) {
        kcp_ref_flush(endpoint->session);
    }
}

int kcp_stack_dpi_output_read(int index, svOpenArrayHandle data)
{
    kcp_stack_dpi_endpoint *endpoint = endpoint_get(index);
    uint8_t *bytes;
    int length;
    if (endpoint == 0 || endpoint->session == 0) {
        return -100;
    }
    if (endpoint->count == 0) {
        return -1;
    }
    length = endpoint->length[endpoint->read_ptr];
    if (length > svSize(data, 1)) {
        return -100;
    }
    bytes = (uint8_t *)svGetArrayPtr(data);
    if (bytes == 0 && length != 0) {
        return -101;
    }
    memcpy(bytes, endpoint->data[endpoint->read_ptr], (size_t)length);
    endpoint->read_ptr = (endpoint->read_ptr + 1) % KCP_STACK_DPI_QUEUE_DEPTH;
    endpoint->count--;
    return length;
}

int kcp_stack_dpi_waitsnd(int index)
{
    kcp_stack_dpi_endpoint *endpoint = endpoint_get(index);
    if (endpoint == 0 || endpoint->session == 0) {
        return -100;
    }
    return kcp_ref_waitsnd(endpoint->session);
}

int kcp_stack_dpi_output_overflow(int index)
{
    kcp_stack_dpi_endpoint *endpoint = endpoint_get(index);
    if (endpoint == 0) {
        return -100;
    }
    return endpoint->overflow;
}
