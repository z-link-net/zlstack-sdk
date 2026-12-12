package zlstack

/*
#cgo CFLAGS: -I${SRCDIR}/../../include -I${SRCDIR}/../../../zlstack-abi/include
#cgo LDFLAGS: -L${SRCDIR}/../../zig-out/lib -lzlstack_sdk -Wl,-rpath,${SRCDIR}/../../zig-out/lib

#include <stddef.h>
#include <zlstack.h>
#include <stdlib.h>
#include <string.h>

// OnShutdown CGo trampoline：将 C 层回调转发回 Go 闭包（见 callback.go 的导出函数）。
extern void goShutdownTrampoline(void* user_data);
static inline zlstack_error_t zlRegisterShutdownCb(void) {
    return zstack_on_shutdown(goShutdownTrampoline, NULL);
}
*/
import "C"
import (
	"errors"
	"fmt"
	"runtime"
	"sync"
	"sync/atomic"
	"unsafe"
)

// ABI constants live in contract.go, generated from
// zlstack-abi/contract/zlstack-contract.json.

var (
	ErrWouldBlock = errors.New("zlstack: would block")
	ErrClosed     = errors.New("zlstack: connection closed")
)

func IsWouldBlock(err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, ErrWouldBlock) {
		return true
	}
	var zlErr *ZlError
	if errors.As(err, &zlErr) {
		return zlErr.Code == ErrorWouldBlock
	}
	return false
}

type ZlError struct {
	Op   string
	Code int
}

func (e *ZlError) Error() string {
	return fmt.Sprintf("%s failed (code %d)", e.Op, e.Code)
}

func errFromCode(op string, code C.zlstack_error_t) error {
	if code == C.ZLSTACK_SUCCESS {
		return nil
	}
	return &ZlError{Op: op, Code: int(code)}
}

// Config represents runtime configuration for zlstack-sdk
type Config struct {
	Workers        uint16
	Port           uint16
	MaxConnections uint32
	BufferSize     uint32
	RxBatchSize    uint32
	TxBatchSize    uint32
	CloseTimeoutMs uint32
}

func DefaultConfig() Config {
	return Config{
		Workers:        1,
		Port:           0,
		MaxConnections: 65536,
		BufferSize:     2048,
		RxBatchSize:    64,
		TxBatchSize:    64,
		CloseTimeoutMs: 10000,
	}
}

// ClientInit initializes the zlstack client runtime and connects to zlstackd
func ClientInit(config *Config) error {
	var ccfg C.zlstack_config_t
	if config != nil {
		ccfg.workers = C.uint16_t(config.Workers)
		ccfg.port = C.uint16_t(config.Port)
		ccfg.max_connections = C.uint32_t(config.MaxConnections)
		ccfg.buffer_size = C.uint32_t(config.BufferSize)
		ccfg.rx_batch_size = C.uint32_t(config.RxBatchSize)
		ccfg.tx_batch_size = C.uint32_t(config.TxBatchSize)
		ccfg.close_timeout_ms = C.uint32_t(config.CloseTimeoutMs)
	} else {
		def := DefaultConfig()
		ccfg.workers = C.uint16_t(def.Workers)
		ccfg.port = C.uint16_t(def.Port)
		ccfg.max_connections = C.uint32_t(def.MaxConnections)
		ccfg.buffer_size = C.uint32_t(def.BufferSize)
		ccfg.rx_batch_size = C.uint32_t(def.RxBatchSize)
		ccfg.tx_batch_size = C.uint32_t(def.TxBatchSize)
		ccfg.close_timeout_ms = C.uint32_t(def.CloseTimeoutMs)
	}
	leaseCalls.Lock()
	defer leaseCalls.Unlock()
	rc := errFromCode("zstack_engine_create", C.zstack_engine_create(&ccfg))
	if rc == nil {
		atomic.StoreInt32(&engineDestroyed, 0)
	}
	return rc
}

// engineDestroyed 护栏（R5）：finalizer 可能在 ClientDestroy 之后才触发，
// 引擎拆除后不再向 C 层发起租约归还（SHM 槽位由 daemon 会话拆除时统一回收）。
var engineDestroyed int32
var leaseCalls sync.RWMutex

func stopLeaseCalls() {
	leaseCalls.Lock()
	atomic.StoreInt32(&engineDestroyed, 1)
	leaseCalls.Unlock()
}

// ClientDestroy terminates the client runtime
func ClientDestroy() {
	stopLeaseCalls()
	C.zstack_engine_destroy()
}

// IsInitialized returns true if the client is connected and ready
func IsInitialized() bool {
	return C.zstack_is_initialized() != 0
}

// IsRunning returns true if the client is running
func IsRunning() bool {
	return C.zstack_is_running() != 0
}

// SocketStats is the append-only runtime observation snapshot.
type SocketStats struct {
	StructSize            uint32
	Version               uint32
	TxPartialWrites       uint64
	AcceptFromControlRing uint64
	AcceptFromShmRing     uint64
	AcceptFromUds         uint64
}

// GetSocketStats returns accept-layer and partial-write counters.
func GetSocketStats() (SocketStats, error) {
	var stats C.zstack_socket_stats_t
	rc := C.zstack_get_socket_stats(&stats)
	if rc != C.ZLSTACK_SUCCESS {
		return SocketStats{}, errFromCode("zstack_get_socket_stats", rc)
	}
	return SocketStats{
		StructSize:            uint32(stats.struct_size),
		Version:               uint32(stats.version),
		TxPartialWrites:       uint64(stats.tx_partial_writes),
		AcceptFromControlRing: uint64(stats.accept_from_control_ring),
		AcceptFromShmRing:     uint64(stats.accept_from_shm_ring),
		AcceptFromUds:         uint64(stats.accept_from_uds),
	}, nil
}

// GetState returns the engine lifecycle state (0=uninitialized, 2=ready, 4=shutting_down)
func GetState() uint32 {
	return uint32(C.zstack_get_state())
}

// GetApiVersion returns the API major version contract of the SDK
func GetApiVersion() uint32 {
	return uint32(C.zstack_get_api_version())
}

// GetSdkVersion returns the packed SDK implementation version (major*10000 + minor*100 + patch)
func GetSdkVersion() uint32 {
	return uint32(C.zstack_get_sdk_version())
}

// WaitForShutdown blocks until shutdown signal or timeout. Returns 0=received, 1=timeout
func WaitForShutdown(timeoutMs int32) int32 {
	return int32(C.zstack_wait_for_shutdown(C.int32_t(timeoutMs)))
}

// OnShutdown registers a shutdown callback.
// 真实实现：首次注册时向 C 层安装一个 CGo trampoline（goShutdownTrampoline），
// daemon 触发关闭时回调会经 trampoline 转发给所有已注册的 Go 闭包。
func OnShutdown(cb func(interface{})) error {
	if cb == nil {
		return errors.New("zlstack: nil shutdown callback")
	}
	shutdownMu.Lock()
	first := len(shutdownCbs) == 0
	shutdownCbs = append(shutdownCbs, cb)
	shutdownMu.Unlock()
	if first {
		rc := C.zlRegisterShutdownCb()
		if rc != C.ZLSTACK_SUCCESS {
			return errFromCode("zstack_on_shutdown", rc)
		}
	}
	return nil
}

// SetLogLevel sets the log level (0=err, 1=warn, 2=info, 3=debug)
func SetLogLevel(level uint32) error {
	rc := C.zstack_set_log_level(C.uint32_t(level))
	return errFromCode("zstack_set_log_level", rc)
}

// SetMaxConnections is daemon-owned. v1 returns ConfigNotSupported (0xFFFFFFFF).
func SetMaxConnections(maxConns uint32) uint32 {
	return uint32(C.zstack_set_max_connections(C.uint32_t(maxConns)))
}

// SetCloseTimeout is daemon-owned. v1 returns ConfigNotSupported (0xFFFFFFFF).
func SetCloseTimeout(timeoutMs uint32) uint32 {
	return uint32(C.zstack_set_close_timeout(C.uint32_t(timeoutMs)))
}

// SetPollTimeout sets the SDK-local default poll timeout (returns old value).
func SetPollTimeout(timeoutMs int32) uint32 {
	return uint32(C.zstack_set_poll_timeout(C.int32_t(timeoutMs)))
}

// SignalShutdown signals the client runtime to shutdown
func SignalShutdown() {
	stopLeaseCalls()
	C.zstack_signal_shutdown()
}

// TcpListen registers a listening port with zlstackd across all worker shards
func TcpListen(port uint16) (uint64, error) {
	var listener C.zlstack_listener_t
	rc := C.zstack_tcp_listen(C.uint16_t(port), &listener)
	if rc != 0 {
		return 0, fmt.Errorf("zstack_tcp_listen(%d) failed: %d", port, rc)
	}
	return uint64(listener), nil
}

// TcpAccept accepts an incoming connection from the listener
func TcpAccept(listener uint64) (uint64, error) {
	var conn C.zlstack_conn_t
	rc := C.zstack_tcp_accept(C.zlstack_listener_t(listener), &conn)
	if rc != 0 {
		return 0, fmt.Errorf("zstack_tcp_accept failed: %d", rc)
	}
	return uint64(conn), nil
}

// TcpConnect connects to a remote TCP server and returns the connection ID
func TcpConnect(host string, port uint16) (uint64, error) {
	cHost := C.CString(host)
	defer C.free(unsafe.Pointer(cHost))

	var conn C.zlstack_conn_t
	rc := C.zstack_tcp_connect(cHost, C.uint16_t(port), &conn)
	if rc != 0 {
		return 0, fmt.Errorf("zstack_tcp_connect(%s:%d) failed: %d", host, port, rc)
	}
	return uint64(conn), nil
}

// ConnClose closes a connection handle
func ConnClose(conn uint64) error {
	rc := C.zstack_conn_close(C.zlstack_conn_t(conn))
	if rc != 0 {
		return fmt.Errorf("zstack_conn_close failed: %d", rc)
	}
	return nil
}

// RxBuffer wraps a lent HugePage SHM buffer slice. It must not be copied.
type RxBuffer struct {
	mu  sync.Mutex
	raw C.zlstack_buf_t
}

// Bytes returns a borrowed view. Keep the buffer alive through the last use
// with runtime.KeepAlive(b). Do not overlap use with Release or shutdown.
// WithBytes is preferable when the view is only needed within one call.
func (b *RxBuffer) Bytes() []byte {
	if b.raw.ptr == nil || b.raw.len == 0 {
		return nil
	}
	return unsafe.Slice((*byte)(unsafe.Pointer(b.raw.ptr)), int(b.raw.len))
}

// WithBytes holds the buffer live until use returns. The callback may not
// retain the view or call methods that reuse or invalidate it. The caller
// must finish using the buffer before engine shutdown.
func (b *RxBuffer) WithBytes(use func([]byte)) {
	b.mu.Lock()
	defer b.mu.Unlock()
	defer runtime.KeepAlive(b)
	use(b.Bytes())
}

// Len returns the length of data in the buffer.
func (b *RxBuffer) Len() int {
	return int(b.raw.len)
}

// Release returns the lease slice back to zlstack-sdk.
// Idempotent: double release is rejected by the SDK lease tracker, never
// causes a double free of the SHM slot. No-op after ClientDestroy.
func (b *RxBuffer) Release() {
	b.mu.Lock()
	defer b.mu.Unlock()
	leaseCalls.RLock()
	defer leaseCalls.RUnlock()
	if b.raw.lease_id == 0 {
		return
	}
	if atomic.LoadInt32(&engineDestroyed) == 0 {
		C.zstack_buf_release_slice(&b.raw)
	}
	b.raw.lease_id = 0
	b.raw.ptr = nil
	b.raw.len = 0
}

// RecvZeroCopy borrows a zero-copy packet buffer and returns the lease object.
// The RxBuffer is allocated inside the binding, so the returned pointer is
// always a valid finalizer target (callers can never hand us an embedded
// struct field). The lease is auto-returned via runtime.Finalizer if the
// caller forgets Release(); explicit Release() is still recommended for
// prompt slot reuse.
func RecvZeroCopy(conn uint64) (*RxBuffer, error) {
	leaseCalls.RLock()
	defer leaseCalls.RUnlock()
	if atomic.LoadInt32(&engineDestroyed) != 0 {
		return nil, ErrClosed
	}
	out := &RxBuffer{}
	rc := C.zstack_recv_zerocopy(C.zlstack_conn_t(conn), &out.raw)
	if int(rc) == ErrorWouldBlock {
		return nil, ErrWouldBlock
	}
	if rc != C.ZLSTACK_SUCCESS {
		return nil, errFromCode("zstack_recv_zerocopy", rc)
	}
	if out.raw.ptr == nil && out.raw.len == 0 {
		out.Release() // 若 EOF 路径仍携带租约则就地归还（幂等）
		return nil, ErrClosed
	}
	runtime.SetFinalizer(out, (*RxBuffer).Release)
	return out, nil
}

// Send transmits data on a connection. Use SendWithProgress when the caller
// needs to resume an interrupted write.
func Send(conn uint64, data []byte) error {
	_, err := SendWithProgress(conn, data)
	return err
}

// SendWithProgress returns bytes enqueued before completion or failure.
func SendWithProgress(conn uint64, data []byte) (int, error) {
	return sendWithProgress(data, func(remaining []byte) (int, error) {
		return SendPartial(conn, remaining)
	})
}

func sendWithProgress(data []byte, send func([]byte) (int, error)) (int, error) {
	total := 0
	for total < len(data) {
		n, err := send(data[total:])
		total += n
		if err != nil {
			return total, err
		}
	}
	return total, nil
}

// SendPartial writes up to len(data) bytes to the connection and returns the
// actual number of bytes enqueued. Returns ErrWouldBlock if 0 bytes could be
// enqueued due to ring backpressure without discarding partially sent data.
func SendPartial(conn uint64, data []byte) (int, error) {
	if len(data) == 0 {
		return 0, nil
	}
	rc := C.zstack_send(
		C.zlstack_conn_t(conn),
		unsafe.Pointer(&data[0]),
		C.size_t(len(data)),
	)
	if rc < 0 {
		if int(rc) == ErrorWouldBlock {
			return 0, ErrWouldBlock
		}
		return 0, &ZlError{Op: "zstack_send", Code: int(rc)}
	}
	if rc == 0 {
		return 0, ErrClosed
	}
	return int(rc), nil
}

// TxBuffer wraps a lent SHM buffer for zero-copy transmission. It must not be copied.
type TxBuffer struct {
	mu   sync.Mutex
	raw  C.zlstack_buf_t
	conn uint64
}

// AllocTxBuf allocates a zero-copy transmission buffer from the HugePage SHM pool.
func AllocTxBuf(conn uint64, maxLen uint32) (*TxBuffer, error) {
	leaseCalls.RLock()
	defer leaseCalls.RUnlock()
	if atomic.LoadInt32(&engineDestroyed) != 0 {
		return nil, ErrClosed
	}
	out := &TxBuffer{conn: conn}
	rc := C.zstack_alloc_tx_buf(C.zlstack_conn_t(conn), C.uint32_t(maxLen), &out.raw)
	if rc != C.ZLSTACK_SUCCESS {
		return nil, errFromCode("zstack_alloc_tx_buf", rc)
	}
	runtime.SetFinalizer(out, (*TxBuffer).Release)
	return out, nil
}

// Bytes returns a borrowed writable view. Keep b alive through its last use
// with runtime.KeepAlive(b), and serialize use with Commit, Release and shutdown.
func (b *TxBuffer) Bytes() []byte {
	if b.raw.ptr == nil || b.raw.capacity == 0 {
		return nil
	}
	return unsafe.Slice((*byte)(unsafe.Pointer(b.raw.ptr)), int(b.raw.capacity))
}

// WithBytes holds the buffer live during use. The callback may not retain
// the view, commit or release the buffer.
func (b *TxBuffer) WithBytes(use func([]byte)) {
	b.mu.Lock()
	defer b.mu.Unlock()
	defer runtime.KeepAlive(b)
	use(b.Bytes())
}

// Capacity returns the maximum writable capacity of the buffer.
func (b *TxBuffer) Capacity() int {
	return int(b.raw.capacity)
}

// Len returns the current length of payload in the buffer.
func (b *TxBuffer) Len() int {
	return int(b.raw.len)
}

// SetLen sets the payload length to be committed. Returns ErrorBufferTooSmall if n > capacity.
func (b *TxBuffer) SetLen(n int) error {
	b.mu.Lock()
	defer b.mu.Unlock()
	if n < 0 || n > int(b.raw.capacity) {
		return &ZlError{Op: "TxBuffer.SetLen", Code: ErrorBufferTooSmall}
	}
	b.raw.len = C.uint32_t(n)
	return nil
}

// Release returns the buffer lease back to the HugePage SHM pool without committing.
// Idempotent and called automatically by runtime finalizer.
func (b *TxBuffer) Release() {
	b.mu.Lock()
	defer b.mu.Unlock()
	leaseCalls.RLock()
	defer leaseCalls.RUnlock()
	if b.raw.lease_id == 0 {
		return
	}
	if atomic.LoadInt32(&engineDestroyed) == 0 {
		C.zstack_buf_release_slice(&b.raw)
	}
	b.raw.lease_id = 0
	b.raw.ptr = nil
	b.raw.len = 0
	b.raw.capacity = 0
}

// Commit enqueues the zero-copy buffer to the datapath TX ring.
// Once committed, ownership is transferred and Release() becomes a no-op.
func (b *TxBuffer) Commit() error {
	b.mu.Lock()
	defer b.mu.Unlock()
	leaseCalls.RLock()
	defer leaseCalls.RUnlock()
	if atomic.LoadInt32(&engineDestroyed) != 0 {
		return ErrClosed
	}
	if b.raw.lease_id == 0 {
		return errors.New("zlstack: committing empty or already consumed TxBuffer")
	}
	rc := C.zstack_send_commit(C.zlstack_conn_t(b.conn), &b.raw)
	if rc != C.ZLSTACK_SUCCESS {
		return errFromCode("zstack_send_commit", rc)
	}
	b.raw.lease_id = 0
	b.raw.ptr = nil
	b.raw.len = 0
	b.raw.capacity = 0
	return nil
}

// Event represents an I/O event harvested from the poller
type Event struct {
	Type    uint32
	ConnID  uint64
	DataLen uint64
	// ListenerID 是交付新连接的 ACCEPT_READY 事件的 listener_id 低 32 位
	// （ABI 正式命名字段 listener_id_lo32）；空 accept 通知与其余事件为 0。
	ListenerID uint32
}

// Poller wraps the adaptive event poller
type Poller struct {
	handle  C.zlstack_poller_t
	cEvents []C.zlstack_event_t
}

// NewPoller creates an adaptive hybrid poller with pre-allocated buffer
func NewPoller(maxEvents int) (*Poller, error) {
	h := C.zstack_poller_create()
	if h == nil {
		return nil, errors.New("failed to create zlstack poller")
	}
	if maxEvents <= 0 {
		maxEvents = 512
	}
	p := &Poller{
		handle:  h,
		cEvents: make([]C.zlstack_event_t, maxEvents),
	}
	runtime.SetFinalizer(p, (*Poller).Destroy)
	return p, nil
}

// Destroy destroys the poller
func (p *Poller) Destroy() {
	if p.handle != nil {
		C.zstack_poller_destroy(p.handle)
		p.handle = nil
	}
}

// Add registers a handle with the poller
func (p *Poller) Add(handle uint64, events uint32) error {
	rc := C.zstack_poller_add(p.handle, C.uint64_t(handle), C.uint32_t(events), nil)
	return errFromCode("zstack_poller_add", rc)
}

// Del removes a handle from the poller
func (p *Poller) Del(handle uint64) error {
	rc := C.zstack_poller_del(p.handle, C.uint64_t(handle))
	return errFromCode("zstack_poller_del", rc)
}

// Mod updates the registered event mask for an existing handle
func (p *Poller) Mod(handle uint64, events uint32) error {
	rc := C.zstack_poller_mod(p.handle, C.uint64_t(handle), C.uint32_t(events), nil)
	return errFromCode("zstack_poller_mod", rc)
}

// PollEvents harvests up to len(events) events with timeout in microseconds
func (p *Poller) PollEvents(events []Event, timeoutUs int32) (int, error) {
	maxToPoll := len(events)
	if maxToPoll > len(p.cEvents) {
		maxToPoll = len(p.cEvents)
	}
	if maxToPoll == 0 {
		return 0, nil
	}

	n := C.zstack_poll_events(
		p.handle,
		&p.cEvents[0],
		C.int32_t(maxToPoll),
		C.int32_t(timeoutUs),
	)
	if n < 0 {
		return 0, fmt.Errorf("zstack_poll_events failed: %d", n)
	}
	for i := 0; i < int(n); i++ {
		events[i] = Event{
			Type:       uint32(p.cEvents[i].event_type),
			ConnID:     uint64(p.cEvents[i].conn_id),
			DataLen:    uint64(p.cEvents[i].data_len),
			ListenerID: uint32(p.cEvents[i].listener_id_lo32),
		}
	}
	return int(n), nil
}

// UdpBind binds a UDP port and returns a UDP handle
func UdpBind(port uint16) (uint64, error) {
	var handle C.uint64_t
	rc := C.zstack_udp_bind(C.uint16_t(port), &handle)
	if rc != 0 {
		return 0, errFromCode("zstack_udp_bind", rc)
	}
	return uint64(handle), nil
}

// UdpClose closes a UDP handle
func UdpClose(handle uint64) error {
	rc := C.zstack_udp_close(C.uint64_t(handle))
	if rc != 0 {
		return errFromCode("zstack_udp_close", rc)
	}
	return nil
}

// UdpSendTo sends a UDP datagram to dstIP and dstPort
func UdpSendTo(handle uint64, dstIP uint32, dstPort uint16, data []byte) error {
	if len(data) == 0 {
		return nil
	}
	rc := C.zstack_udp_sendto(
		C.uint64_t(handle),
		C.uint32_t(dstIP),
		C.uint16_t(dstPort),
		unsafe.Pointer(&data[0]),
		C.size_t(len(data)),
	)
	if rc != 0 {
		return errFromCode("zstack_udp_sendto", rc)
	}
	return nil
}

// UdpRecvFrom receives a UDP datagram into buf
func UdpRecvFrom(handle uint64, buf []byte) (n int, srcIP uint32, srcPort uint16, err error) {
	if len(buf) == 0 {
		return 0, 0, 0, nil
	}
	var outLen C.size_t
	var cSrcIP C.uint32_t
	var cSrcPort C.uint16_t
	rc := C.zstack_udp_recvfrom(
		C.uint64_t(handle),
		unsafe.Pointer(&buf[0]),
		C.size_t(len(buf)),
		&outLen,
		&cSrcIP,
		&cSrcPort,
	)
	if rc != 0 {
		return 0, 0, 0, errFromCode("zstack_udp_recvfrom", rc)
	}
	return int(outLen), uint32(cSrcIP), uint16(cSrcPort), nil
}
