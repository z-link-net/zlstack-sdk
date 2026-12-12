#include "zlstack.h"
#include <stdio.h>

int main(void) {
    void *dns_query = (void *)1;
    size_t dns_count = 0;
    uint32_t dns_status = 0;
    if (zstack_dns_resolve_start((const uint8_t *)"example.com", 11, 1000, &dns_query) != ZLSTACK_ERROR_BACKEND_UNAVAILABLE || dns_query != NULL) return 40;
    if (zstack_dns_resolve_start(NULL, 0, 1000, &dns_query) != ZLSTACK_ERROR_INVALID) return 41;
    if (zstack_dns_resolve_poll(NULL, NULL, 0, &dns_count, &dns_status) != ZLSTACK_ERROR_BAD_FD) return 42;
    if (zstack_dns_resolve_cancel(NULL) != ZLSTACK_ERROR_BAD_FD) return 43;
    if (zstack_dns_resolve_close(NULL) != ZLSTACK_ERROR_BAD_FD) return 44;
    _Static_assert(sizeof(zlstack_buf_t) == 32, "SDK buffer ABI");
    _Static_assert(sizeof(zlstack_event_t) == 64, "SDK event ABI");
    if (zstack_is_initialized() != 0 || zstack_is_initialized() != 0) return 1;
    if (zstack_get_state() != 0 || zstack_get_state() != 0) return 2;
    if (zstack_tcp_listen(12345, NULL) != ZLSTACK_ERROR_INVALID) return 3;
    if (zstack_tcp_listen(12345, NULL) != ZLSTACK_ERROR_INVALID) return 31;
    if (zstack_recv_zerocopy(0, NULL) != ZLSTACK_ERROR_INVALID) return 4;
    if (zstack_buf_release_slice(NULL) != ZLSTACK_ERROR_INVALID) return 5;
    if (zstack_poll_events(NULL, NULL, 0, 0) != ZLSTACK_ERROR_INVALID) return 6;
    if (zstack_tcp_accept(0, NULL) != ZLSTACK_ERROR_INVALID) return 8;
    if (zstack_tcp_accept(0, NULL) != ZLSTACK_ERROR_INVALID) return 32;
    if (zstack_tcp_connect("127.0.0.1", 80, NULL) != ZLSTACK_ERROR_INVALID) return 33;
    if (zstack_tcp_connect("127.0.0.1", 80, NULL) != ZLSTACK_ERROR_INVALID) return 34;
    if (zstack_conn_close(0) != ZLSTACK_ERROR_BAD_FD) return 9;
    if (zstack_is_initialized() != 0) return 10;
    zstack_engine_destroy();
    zstack_engine_destroy();
    if (zstack_is_initialized() != 0) return 7;
    // P4-17: API version negotiation
    if (zstack_get_api_version() != 1) return 8;
    if (zstack_get_sdk_version() != 200) return 9;
    puts("SDK_C_PROVIDER_PASS provider=libzlstack_sdk scope=uninitialized_and_null_contracts");
    return 0;
}
