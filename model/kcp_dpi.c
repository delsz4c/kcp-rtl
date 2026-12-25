#include "kcp_ref.h"
#include "svdpi.h"

#include <stdint.h>
#include <string.h>

#define KCP_DPI_MAX_DATAGRAM 9000
#define KCP_DPI_QUEUE_DEPTH 128

typedef struct {
    kcp_ref_session *session;
    uint8_t data[KCP_DPI_QUEUE_DEPTH][KCP_DPI_MAX_DATAGRAM];
    int length[KCP_DPI_QUEUE_DEPTH];
    int read_ptr;
    int write_ptr;
    int count;
    int overflow;
} kcp_dpi_endpoint;

static kcp_dpi_endpoint endpoints[2];

static int kcp_dpi_emit(const uint8_t *data, int length, void *user)
{
    kcp_dpi_endpoint *endpoint = (kcp_dpi_endpoint *)user;
    if (length < 0 || length > KCP_DPI_MAX_DATAGRAM ||
        endpoint->count == KCP_DPI_QUEUE_DEPTH) {
        endpoint->overflow = 1;
        return -1;
    }
    memcpy(endpoint->data[endpoint->write_ptr], data, (size_t)length);
    endpoint->length[endpoint->write_ptr] = length;
    endpoint->write_ptr = (endpoint->write_ptr + 1) % KCP_DPI_QUEUE_DEPTH;
    endpoint->count++;
    return 0;
}

static int endpoint_create(int index, uint32_t conv, int no_cwnd)
{
    kcp_dpi_endpoint *endpoint = &endpoints[index];
    memset(endpoint, 0, sizeof(*endpoint));
    endpoint->session = kcp_ref_create(conv, kcp_dpi_emit, endpoint);
    if (endpoint->session == 0) {
        return -1;
    }
    return kcp_ref_configure(endpoint->session, 1, 10, 2, no_cwnd, 128, 128);
}

static int endpoint_create_full(int index, uint32_t conv, int no_cwnd, int stream)
{
    kcp_dpi_endpoint *endpoint = &endpoints[index];
    int result = endpoint_create(index, conv, no_cwnd);
    if (result != 0) {
        return result;
    }
    return kcp_ref_set_stream(endpoint->session, stream);
}

static int endpoint_send(kcp_dpi_endpoint *endpoint, const svOpenArrayHandle data,
                         int length)
{
    const uint8_t *bytes;
    if (endpoint->session == 0 || length < 0 || length > svSize(data, 1)) {
        return -100;
    }
    bytes = (const uint8_t *)svGetArrayPtr(data);
    if (bytes == 0 && length != 0) {
        return -101;
    }
    return kcp_ref_send(endpoint->session, bytes, length);
}

static int endpoint_output_read(kcp_dpi_endpoint *endpoint, svOpenArrayHandle data)
{
    uint8_t *bytes;
    int length;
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
    endpoint->read_ptr = (endpoint->read_ptr + 1) % KCP_DPI_QUEUE_DEPTH;
    endpoint->count--;
    return length;
}

int kcp_dpi_create(uint32_t conv)
{
    return endpoint_create(0, conv, 1);
}

int kcp_dpi_create_mode(uint32_t conv, int no_cwnd)
{
    return endpoint_create(0, conv, no_cwnd);
}

int kcp_dpi_create_full(uint32_t conv, int no_cwnd, int stream)
{
    return endpoint_create_full(0, conv, no_cwnd, stream);
}

void kcp_dpi_destroy(void)
{
    kcp_ref_destroy(endpoints[0].session);
    endpoints[0].session = 0;
}

int kcp_dpi_set_mtu(int mtu)
{
    if (endpoints[0].session == 0) {
        return -100;
    }
    return kcp_ref_set_mtu(endpoints[0].session, mtu);
}

int kcp_dpi_send(const svOpenArrayHandle data, int length)
{
    return endpoint_send(&endpoints[0], data, length);
}

int kcp_dpi_recv(svOpenArrayHandle data)
{
    uint8_t *bytes;
    int length;
    int result;
    if (endpoints[0].session == 0) {
        return -100;
    }
    length = kcp_ref_peeksize(endpoints[0].session);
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
    result = kcp_ref_recv(endpoints[0].session, bytes, length);
    return result == length ? length : -103;
}

int kcp_dpi_input(const svOpenArrayHandle data, int length)
{
    const uint8_t *bytes;
    if (endpoints[0].session == 0 || length < 0 || length > svSize(data, 1) ||
        length > KCP_DPI_MAX_DATAGRAM) {
        return -100;
    }
    bytes = (const uint8_t *)svGetArrayPtr(data);
    if (bytes == 0 && length != 0) {
        return -101;
    }
    return kcp_ref_input(endpoints[0].session, bytes, length);
}

void kcp_dpi_update(uint32_t current_ms)
{
    kcp_ref_update(endpoints[0].session, current_ms);
}

void kcp_dpi_flush(void)
{
    kcp_ref_flush(endpoints[0].session);
}

int kcp_dpi_output_read(svOpenArrayHandle data)
{
    return endpoint_output_read(&endpoints[0], data);
}

int kcp_dpi_waitsnd(void)
{
    return kcp_ref_waitsnd(endpoints[0].session);
}

int kcp_dpi_output_overflow(void)
{
    return endpoints[0].overflow || endpoints[1].overflow;
}

int kcp_dpi_gold_create(uint32_t conv)
{
    return endpoint_create(1, conv, 1);
}

int kcp_dpi_gold_create_mode(uint32_t conv, int no_cwnd)
{
    return endpoint_create(1, conv, no_cwnd);
}

int kcp_dpi_gold_create_full(uint32_t conv, int no_cwnd, int stream)
{
    return endpoint_create_full(1, conv, no_cwnd, stream);
}

void kcp_dpi_gold_destroy(void)
{
    kcp_ref_destroy(endpoints[1].session);
    endpoints[1].session = 0;
}

int kcp_dpi_gold_set_mtu(int mtu)
{
    if (endpoints[1].session == 0) {
        return -100;
    }
    return kcp_ref_set_mtu(endpoints[1].session, mtu);
}

int kcp_dpi_gold_send(const svOpenArrayHandle data, int length)
{
    return endpoint_send(&endpoints[1], data, length);
}

void kcp_dpi_gold_update(uint32_t current_ms)
{
    kcp_ref_update(endpoints[1].session, current_ms);
}

int kcp_dpi_gold_output_read(svOpenArrayHandle data)
{
    return endpoint_output_read(&endpoints[1], data);
}
