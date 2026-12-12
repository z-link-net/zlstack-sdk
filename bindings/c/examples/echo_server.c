/*
 * zlstack-sdk/bindings/c/examples/echo_server.c
 *
 * 阶段二原生零拷贝 C 语言官方示范应用：
 * 1. 使用 C-ABI (zlstack.h) 初始化与配置 zlstack 引擎；
 * 2. 使用 zstack_recv_zerocopy 借用底层数据切片（0 拷贝）；
 * 3. 使用 zstack_alloc_tx_buf 直接在硬件 UMEM 借出切片就地回填；
 * 4. 使用 zstack_send_commit 极速提交发送；
 * 5. 使用 zstack_buf_release_slice 归还租约，槽位零泄漏。
 */

#define _GNU_SOURCE /* memmem 在 glibc 需要显式特性宏（_DEFAULT_SOURCE 除外场景保证可见） */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <zlstack.h>

static volatile int g_running = 1;

static void handle_sigint(int sig) {
    (void)sig;
    g_running = 0;
}

static void load_config(uint16_t* port, uint16_t* workers, int argc, char* argv[]) {
    const char* custom_path = NULL;
    for (int i = 1; i < argc; i++) {
        if ((strcmp(argv[i], "-c") == 0 || strcmp(argv[i], "--config") == 0) && i + 1 < argc) {
            custom_path = argv[++i];
        } else if (strstr(argv[i], ".json")) {
            custom_path = argv[i];
        } else if (atoi(argv[i]) > 0) {
            *port = (uint16_t)atoi(argv[i]);
        }
    }

    const char* candidates[8];
    int count = 0;
    if (custom_path) candidates[count++] = custom_path;
    if (getenv("CONFIG_FILE")) candidates[count++] = getenv("CONFIG_FILE");
    candidates[count++] = "config.json";
    candidates[count++] = "../config.json";
    candidates[count++] = "../../config.json";
    candidates[count++] = "../../../config.json";

    for (int idx = 0; idx < count; idx++) {
        FILE* f = fopen(candidates[idx], "r");
        if (f) {
            char buf[1024];
            size_t n = fread(buf, 1, sizeof(buf) - 1, f);
            buf[n] = '\0';
            fclose(f);

            char* p_pos = strstr(buf, "\"port\"");
            if (p_pos) {
                char* colon = strchr(p_pos, ':');
                if (colon) {
                    int p = atoi(colon + 1);
                    if (p > 0) *port = (uint16_t)p;
                }
            }
            char* w_pos = strstr(buf, "\"workers\"");
            if (w_pos) {
                char* colon = strchr(w_pos, ':');
                if (colon) {
                    int w = atoi(colon + 1);
                    if (w > 0) *workers = (uint16_t)w;
                }
            }
            printf("[CONFIG] Loaded settings from: %s\n", candidates[idx]);
            break;
        }
    }

    if (getenv("PORT")) {
        int p = atoi(getenv("PORT"));
        if (p > 0) *port = (uint16_t)p;
    }
}

static void process_conn_recv(zlstack_poller_t poller, zlstack_conn_t conn, uint64_t* total_echo_packets, uint64_t* total_echo_bytes) {
    zlstack_buf_t rx_buf;
    int rc;
    while ((rc = zstack_recv_zerocopy(conn, &rx_buf)) == ZLSTACK_SUCCESS) {
        if (rx_buf.len > 0 && rx_buf.ptr != NULL) {
            zlstack_buf_t tx_buf;
            // 判断是否为 HTTP 请求：如是，返回标准 HTTP/1.1 200 OK
            if (rx_buf.len >= 4 && memcmp(rx_buf.ptr, "GET ", 4) == 0) {
                // 注意：SHM 切片无 NUL 终止，必须用限长 memmem 扫描，禁止 strstr（越界读）
                int is_close = (memmem(rx_buf.ptr, rx_buf.len, "Connection: close", 17) != NULL ||
                                memmem(rx_buf.ptr, rx_buf.len, "connection: close", 17) != NULL);
                const char* http_resp = is_close ?
                    "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 24\r\nConnection: close\r\n\r\nHello from zlstack-sdk!\n" :
                    "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 24\r\nConnection: keep-alive\r\n\r\nHello from zlstack-sdk!\n";
                uint32_t resp_len = (uint32_t)strlen(http_resp);
                int arc = zstack_alloc_tx_buf(conn, resp_len, &tx_buf);
                if (arc == ZLSTACK_SUCCESS) {
                    memcpy(tx_buf.ptr, http_resp, resp_len);
                    tx_buf.len = resp_len;
                    if (zstack_send_commit(conn, &tx_buf) == ZLSTACK_SUCCESS) {
                        (*total_echo_packets)++;
                        (*total_echo_bytes) += resp_len;
                    } else {
                        zstack_buf_release_slice(&tx_buf);
                    }
                }
                zstack_buf_release_slice(&rx_buf);
                if (is_close) {
                    zstack_conn_close(conn);
                }
                break;
            } else {
                if (zstack_alloc_tx_buf(conn, rx_buf.len, &tx_buf) == ZLSTACK_SUCCESS) {
                    memcpy(tx_buf.ptr, rx_buf.ptr, rx_buf.len);
                    tx_buf.len = rx_buf.len;
                    if (zstack_send_commit(conn, &tx_buf) == ZLSTACK_SUCCESS) {
                        (*total_echo_packets)++;
                        (*total_echo_bytes) += rx_buf.len;
                    } else {
                        zstack_buf_release_slice(&tx_buf);
                    }
                }
            }
        } else {
            // EOF
            zstack_buf_release_slice(&rx_buf);
            zstack_conn_close(conn);
            break;
        }

        // 显式归还接收租约
        zstack_buf_release_slice(&rx_buf);
    }
    if (rc != ZLSTACK_SUCCESS && rc != ZLSTACK_ERROR_WOULD_BLOCK) {
        fprintf(stderr, "[WARN] Receive failed for conn=%llu: rc=%d\n", (unsigned long long)conn, rc);
        zstack_poller_del(poller, conn);
        zstack_conn_close(conn);
    }
}

int main(int argc, char* argv[]) {
    uint16_t listen_port = 8081;
    uint16_t workers = 1;

    setvbuf(stdout, NULL, _IONBF, 0);
    setvbuf(stderr, NULL, _IONBF, 0);
    signal(SIGHUP, SIG_IGN);
    signal(SIGINT, handle_sigint);
    signal(SIGTERM, handle_sigint);

    load_config(&listen_port, &workers, argc, argv);

    printf("=====================================================\n");
    printf("  zlstack-sdk Native Zero-Copy Echo Server Demo\n");
    printf("  Port: %u | Workers: %u | ABI Version: %d.%d.%d\n",
           listen_port,
           workers,
           ZLSTACK_ABI_VERSION_MAJOR,
           ZLSTACK_ABI_VERSION_MINOR,
           ZLSTACK_ABI_VERSION_PATCH);
    printf("=====================================================\n");

    // 1. 初始化引擎运行时配置
    zlstack_config_t config = ZLSTACK_CONFIG_DEFAULT;
    config.workers = workers;
    config.port = listen_port;
    config.max_connections = 65536;
    config.buffer_size = 2048;

    if (zstack_engine_create(&config) != ZLSTACK_SUCCESS) {
        fprintf(stderr, "[ERROR] Failed to initialize zlstack engine\n");
        return 1;
    }

    // 2. 创建高性能自适应混合轮询器
    zlstack_poller_t poller = zstack_poller_create();
    if (!poller) {
        fprintf(stderr, "[ERROR] Failed to create poller\n");
        zstack_engine_destroy();
        return 1;
    }

    printf("[INFO] Poller created successfully. Entering event loop...\n");

    #define MAX_EVENTS 512
    zlstack_event_t events[MAX_EVENTS];
    uint64_t total_echo_packets = 0;
    uint64_t total_echo_bytes = 0;

    // 3. 事件循环驱动
    while (g_running) {
        // 自适应轮询：超时 1000us
        int n = zstack_poll_events(poller, events, MAX_EVENTS, 1000);
        if (n < 0) {
            break;
        }

        for (int i = 0; i < n; ++i) {
            zlstack_event_t* ev = &events[i];
            zlstack_conn_t conn = ev->conn_id;

            if (ev->event_type == ZLSTACK_EVENT_ACCEPT_READY) {
                if (ev->listener_id_lo32 != 0) {
                    zstack_poller_add(poller, conn, ZLSTACK_EVENT_RECV_READY | ZLSTACK_EVENT_CLOSED | ZLSTACK_EVENT_ERROR, NULL);
                    process_conn_recv(poller, conn, &total_echo_packets, &total_echo_bytes);
                }
            } else if (ev->event_type == ZLSTACK_EVENT_RECV_READY) {
                process_conn_recv(poller, conn, &total_echo_packets, &total_echo_bytes);
            } else if (ev->event_type == ZLSTACK_EVENT_CLOSED || ev->event_type == ZLSTACK_EVENT_ERROR || ev->event_type == ZLSTACK_EVENT_RESET) {
                zstack_conn_close(conn);
            }
        }
    }

    printf("\n[INFO] Shutting down Echo Server... Echoed: %lu pkts, %lu bytes\n",
           (unsigned long)total_echo_packets,
           (unsigned long)total_echo_bytes);

    zstack_poller_destroy(poller);
    zstack_signal_shutdown();
    zstack_engine_destroy();

    printf("[INFO] Clean exit completed.\n");
    return 0;
}
