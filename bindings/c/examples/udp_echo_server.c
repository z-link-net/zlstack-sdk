/*
 * zlstack-sdk/bindings/c/examples/udp_echo_server.c
 *
 * C 语言原生用户态 UDP 示范应用：
 * 1. 使用 C-ABI (zlstack.h) 初始化 zlstack 引擎；
 * 2. 使用 zstack_udp_bind 绑定用户态 UDP 端口（直通 HugePage SHM UDP 环）；
 * 3. 使用 zstack_poller 监听 ZLSTACK_EVENT_UDP_RECV_READY 事件；
 * 4. 使用 zstack_udp_recvfrom 接收数据报及源 IP / Port；
 * 5. 使用 zstack_udp_sendto 原路回显数据。
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <arpa/inet.h>
#include <zlstack.h>

static volatile int g_running = 1;

static void handle_sigint(int sig) {
    (void)sig;
    g_running = 0;
}

int main(int argc, char* argv[]) {
    uint16_t listen_port = 9000;
    if (argc > 1) {
        listen_port = (uint16_t)atoi(argv[1]);
    }

    setvbuf(stdout, NULL, _IONBF, 0);
    setvbuf(stderr, NULL, _IONBF, 0);
    signal(SIGHUP, SIG_IGN);
    signal(SIGINT, handle_sigint);
    signal(SIGTERM, handle_sigint);

    printf("=====================================================\n");
    printf("  zlstack-sdk Native C UDP Echo Server Demo\n");
    printf("  Port: %u | ABI: v1 (HugePage SHM UDP Ring)\n", listen_port);
    printf("=====================================================\n");

    // 1. 初始化引擎运行时配置
    zlstack_config_t config = ZLSTACK_CONFIG_DEFAULT;
    config.workers = 1;
    config.port = 0; // UDP 端口通过 zstack_udp_bind 独立绑定

    if (zstack_engine_create(&config) != ZLSTACK_SUCCESS) {
        fprintf(stderr, "[ERROR] Failed to initialize zlstack engine\n");
        return 1;
    }

    // 2. 绑定 UDP 端口
    zlstack_udp_t udp_handle = 0;
    if (zstack_udp_bind(listen_port, &udp_handle) != ZLSTACK_SUCCESS) {
        fprintf(stderr, "[ERROR] Failed to bind UDP port %u\n", listen_port);
        zstack_engine_destroy();
        return 1;
    }
    printf("[INFO] Successfully bound UDP port %u (handle: 0x%lx)\n", listen_port, (unsigned long)udp_handle);

    // 3. 创建 Poller 监听 UDP 可读事件
    zlstack_poller_t poller = zstack_poller_create();
    if (!poller) {
        fprintf(stderr, "[ERROR] Failed to create poller\n");
        zstack_udp_close(udp_handle);
        zstack_engine_destroy();
        return 1;
    }

    if (zstack_poller_add(poller, udp_handle, ZLSTACK_EVENT_UDP_RECV_READY, NULL) != ZLSTACK_SUCCESS) {
        fprintf(stderr, "[ERROR] Failed to register UDP handle in poller\n");
        zstack_poller_destroy(poller);
        zstack_udp_close(udp_handle);
        zstack_engine_destroy();
        return 1;
    }

    printf("[INFO] Poller created and registered. Entering event loop...\n");

    #define MAX_EVENTS 64
    zlstack_event_t events[MAX_EVENTS];
    uint8_t rx_buf[2048];
    uint64_t total_udp_pkts = 0;
    uint64_t total_udp_bytes = 0;

    // 4. 事件循环
    while (g_running) {
        int n = zstack_poll_events(poller, events, MAX_EVENTS, 1000);
        if (n < 0) {
            break;
        }

        for (int i = 0; i < n; ++i) {
            zlstack_event_t* ev = &events[i];
            if (ev->event_type == ZLSTACK_EVENT_UDP_RECV_READY) {
                size_t out_len = 0;
                uint32_t src_ip = 0;
                uint16_t src_port = 0;

                while (zstack_udp_recvfrom(udp_handle, rx_buf, sizeof(rx_buf), &out_len, &src_ip, &src_port) == ZLSTACK_SUCCESS) {
                    if (out_len > 0) {
                        // 回显至对端
                        zstack_udp_sendto(udp_handle, src_ip, src_port, rx_buf, out_len);
                        total_udp_pkts++;
                        total_udp_bytes += out_len;

                        if (total_udp_pkts % 10000 == 0) {
                            struct in_addr addr;
                            addr.s_addr = htonl(src_ip);
                            printf("[STATS] Processed %lu UDP packets (last from %s:%u)\n",
                                   (unsigned long)total_udp_pkts, inet_ntoa(addr), src_port);
                        }
                    }
                }
            }
        }
    }

    printf("\n[INFO] Shutting down UDP Echo Server... Total: %lu pkts, %lu bytes\n",
           (unsigned long)total_udp_pkts, (unsigned long)total_udp_bytes);

    zstack_poller_del(poller, udp_handle);
    zstack_poller_destroy(poller);
    zstack_udp_close(udp_handle);
    zstack_signal_shutdown();
    zstack_engine_destroy();

    printf("[INFO] Clean exit completed.\n");
    return 0;
}
