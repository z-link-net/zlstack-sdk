#include "zlstack.h"
#include <stdio.h>

int main(void) {
    uint32_t major = UINT32_MAX, minor = UINT32_MAX, patch = UINT32_MAX;
    zl_abi_version(&major, &minor, &patch);
    if (major != ZLSTACK_ABI_VERSION_MAJOR || minor != ZLSTACK_ABI_VERSION_MINOR ||
        patch != ZLSTACK_ABI_VERSION_PATCH) return 3;
    if (zl_capabilities() != ZL_ABI_CAP_ZERO_COPY) return 4;
    if (zstack_buf_capacity() == 0) return 1;
    if (zstack_engine_create(NULL) != ZLSTACK_SUCCESS) return 2;
    if ((zl_capabilities() & ZL_ABI_CAP_BATCH_SEND) == 0) return 5;
    (void)zstack_poll_one(0);
    zstack_engine_destroy();
    if (zl_capabilities() != ZL_ABI_CAP_ZERO_COPY) return 6;
    puts("ABI_EMBEDDED_PROVIDER_PASS");
    return 0;
}
