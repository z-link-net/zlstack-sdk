// zlstack-sdk/tests/c_abi_smoke.c
// C 端 smoke test：验证 zstack_abi.h 中所有 v1 ABI 类型的大小/偏移/常量值
// 与 Zig 端 zabi.* 完全一致（编译期 static_assert）。

#include <assert.h>
#include <stddef.h>
#include <stdint.h>

// 唯一真相源：v1 ABI 头
#include <zstack_abi.h>

// 错误码
static_assert(ZLSTACK_SUCCESS == 0, "SUCCESS mismatch");
static_assert(ZLSTACK_ERROR_WOULD_BLOCK == -1, "WOULD_BLOCK mismatch");
static_assert(ZLSTACK_ERROR_BAD_FD == -2, "BAD_FD mismatch");
static_assert(ZLSTACK_ERROR_NO_MEMORY == -3, "NO_MEMORY mismatch");
static_assert(ZLSTACK_ERROR_INVALID == -4, "INVALID mismatch");
static_assert(ZLSTACK_ERROR_NOT_SUPPORTED == -5, "NOT_SUPPORTED mismatch");
static_assert(ZLSTACK_ERROR_BACKEND_UNAVAILABLE == -6, "BACKEND_UNAVAILABLE mismatch");
static_assert(ZLSTACK_ERROR_CONN_RESET == -7, "CONN_RESET mismatch");
static_assert(ZLSTACK_ERROR_TIMED_OUT == -8, "TIMED_OUT mismatch");
static_assert(ZLSTACK_ERROR_CONN_REFUSED == -9, "CONN_REFUSED mismatch");
static_assert(ZLSTACK_ERROR_ADDR_IN_USE == -10, "ADDR_IN_USE mismatch");
static_assert(ZLSTACK_ERROR_CLOSED == -11, "CLOSED mismatch");
static_assert(ZLSTACK_ERROR_BUFFER_TOO_SMALL == -12, "BUFFER_TOO_SMALL mismatch");
static_assert(ZLSTACK_ERROR_UNKNOWN == -99, "UNKNOWN mismatch");

// 句柄类型宽度
static_assert(sizeof(zlstack_handle_t) == 8, "handle must be 8 bytes");
static_assert(sizeof(zlstack_listener_t) == 8, "listener handle must be 8 bytes");
static_assert(sizeof(zlstack_conn_t) == 8, "conn handle must be 8 bytes");

// 事件结构体大小（64 bytes ABI 契约）
static_assert(sizeof(zlstack_event_t) == 64, "event must be 64 bytes (ABI contract)");

// 配置结构体大小（56 bytes ABI 契约）
static_assert(sizeof(zlstack_config_t) == 56, "config must be 56 bytes (ABI contract)");

// 零拷贝缓冲区描述符（32 bytes ABI 契约）
static_assert(sizeof(zlstack_buf_t) == 32, "buf must be 32 bytes (ABI contract)");

// 事件类型枚举值（与 Zig 端 zabi.EventType 保持一致）
static_assert(ZLSTACK_EVENT_ACCEPT_READY == 1, "ACCEPT_READY value");
static_assert(ZLSTACK_EVENT_RECV_READY == 2, "RECV_READY value");
static_assert(ZLSTACK_EVENT_SEND_READY == 3, "SEND_READY value");
static_assert(ZLSTACK_EVENT_CLOSED == 4, "CLOSED value");
static_assert(ZLSTACK_EVENT_ERROR == 5, "ERROR value");
static_assert(ZLSTACK_EVENT_CONNECTED == 6, "CONNECTED value");
static_assert(ZLSTACK_EVENT_UDP_RECV_READY == 7, "UDP_RECV_READY value");
static_assert(ZLSTACK_EVENT_RESET == 8, "RESET value");

int main(void) {
    return 0;
}
