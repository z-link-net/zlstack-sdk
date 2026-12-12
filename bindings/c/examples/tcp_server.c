#include <stdio.h>
#include <zlstack.h>

/*
 * 最小用户态 ABI smoke：只验证 v1 生命周期与 poll 入口可调用，
 * 不依赖 TCP 监听/收发业务面。
 */
int main(void) {
    zlstack_config_t config = ZLSTACK_CONFIG_DEFAULT;
    config.workers = 1;
    config.port = 0;
    config.max_connections = 1;

    printf("Creating zlstack engine...\n");
    if (zstack_engine_create(&config) != ZLSTACK_SUCCESS) {
        fprintf(stderr, "Failed to create zlstack engine\n");
        return 1;
    }

    printf("initialized=%u running=%u state=%u\n",
        (unsigned)zstack_is_initialized(),
        (unsigned)zstack_is_running(),
        (unsigned)zstack_get_state());

    printf("poll_one=%zu drive_once=%zu\n",
        zstack_poll_one(0),
        zstack_drive_once());

    zstack_signal_shutdown();
    zstack_engine_destroy();

    printf("zlstack ABI smoke finished\n");
    return 0;
}
