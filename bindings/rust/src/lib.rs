//! Native Zero-Copy Rust Bindings for zlstack-sdk
//!
//! Provides idiomatic Rust abstractions, compile-time lease safety, and RAII
//! lifetime guarantees over the libzlstack_sdk C-ABI.

use std::fmt;
use std::ops::Deref;
use std::os::raw::{c_int, c_void};

pub mod contract;

pub mod sys {
    use super::*;

    pub use crate::contract::*;

    pub const ZLSTACK_BUF_FLAG_FIN: u32 = 1 << 0;
    pub const ZLSTACK_BUF_FLAG_RST: u32 = 1 << 1;
    pub const ZLSTACK_BUF_FLAG_LENT_UMEM: u32 = 1 << 2;
    pub const ZLSTACK_BUF_FLAG_PUSH_NOW: u32 = 1 << 3;

    /// 零拷贝缓冲区切片描述符 (严格 32 字节对齐，8 字节对齐)
    #[repr(C)]
    #[derive(Debug, Copy, Clone)]
    pub struct zlstack_buf_t {
        pub ptr: *mut c_void,
        pub len: u32,
        pub capacity: u32,
        pub lease_id: u64,
        pub flags: u32,
        pub reserved: u32,
    }

    unsafe impl Send for zlstack_buf_t {}
    unsafe impl Sync for zlstack_buf_t {}

    const _: () = assert!(std::mem::size_of::<zlstack_buf_t>() == 32);

    /// 事件结构体 (严格 64 字节对齐)
    #[repr(C)]
    #[derive(Debug, Copy, Clone)]
    pub struct zlstack_event_t {
        pub event_type: u32,
        /// listener 路由：交付新连接的 ACCEPT_READY 事件携带 listener_id 低 32 位
        /// （多 listener 路由）；空 accept 通知与其余事件为 0。
        pub listener_id_lo32: u32,
        pub conn_id: u64,
        pub data_len: u64,
        pub data: *const u8,
        pub reserved: [u32; 8],
    }

    unsafe impl Send for zlstack_event_t {}
    unsafe impl Sync for zlstack_event_t {}

    const _: () = assert!(std::mem::size_of::<zlstack_event_t>() == 64);

    /// Runtime socket/accept observation snapshot (40 bytes, append-only).
    #[repr(C)]
    #[derive(Debug, Copy, Clone, Default)]
    pub struct zstack_socket_stats_t {
        pub struct_size: u32,
        pub version: u32,
        pub tx_partial_writes: u64,
        pub accept_from_control_ring: u64,
        pub accept_from_shm_ring: u64,
        pub accept_from_uds: u64,
    }

    const _: () = assert!(std::mem::size_of::<zstack_socket_stats_t>() == 40);

    /// 运行时配置结构体 (56 字节)
    #[repr(C)]
    #[derive(Debug, Copy, Clone)]
    pub struct zlstack_config_t {
        pub workers: u16,
        pub port: u16,
        pub max_connections: u32,
        pub buffer_size: u32,
        pub rx_batch_size: u32,
        pub tx_batch_size: u32,
        pub close_timeout_ms: u32,
        pub reserved: [u64; 4],
    }

    const _: () = assert!(std::mem::size_of::<zlstack_config_t>() == 56);

    impl Default for zlstack_config_t {
        fn default() -> Self {
            Self {
                workers: 1,
                port: 0,
                max_connections: 65536,
                buffer_size: 2048,
                rx_batch_size: 64,
                tx_batch_size: 64,
                close_timeout_ms: 10000,
                reserved: [0; 4],
            }
        }
    }

    // ------------------------------------------------------------------------
    // Raw C-ABI Declarations
    // ------------------------------------------------------------------------
    extern "C" {
        pub fn zstack_engine_create(config: *const zlstack_config_t) -> i32;
        pub fn zstack_engine_destroy();
        pub fn zstack_is_initialized() -> u8;
        pub fn zstack_is_running() -> u8;
        pub fn zstack_get_state() -> u32;
        pub fn zstack_get_socket_stats(out: *mut zstack_socket_stats_t) -> i32;
        pub fn zstack_get_api_version() -> u32;
        pub fn zstack_get_sdk_version() -> u32;
        pub fn zstack_signal_shutdown();
        pub fn zstack_wait_for_shutdown(timeout_ms: i32) -> i32;
        pub fn zstack_on_shutdown(
            cb: Option<unsafe extern "C" fn(user_data: *mut c_void)>,
            user_data: *mut c_void,
        ) -> i32;

        pub fn zstack_buf_release(handle: *mut c_void) -> i32;
        pub fn zstack_buf_release_batch(handles: *mut *mut c_void, count: usize) -> i32;
        pub fn zstack_buf_pool_size() -> u64;
        pub fn zstack_buf_pool_available() -> u64;
        pub fn zstack_buf_capacity() -> u32;

        pub fn zstack_set_log_level(level: u32) -> i32;
        pub fn zstack_set_cpu_affinity(cpu_id: u32) -> i32;
        pub fn zstack_set_numa_node(node_id: u32) -> i32;
        pub fn zstack_set_max_connections(max_conns: u32) -> u32;
        pub fn zstack_set_close_timeout(timeout_ms: u32) -> u32;
        pub fn zstack_set_poll_timeout(timeout_ms: i32) -> u32;

        pub fn zstack_tcp_listen(port: u16, out_listener: *mut u64) -> i32;
        pub fn zstack_tcp_accept(listener: u64, out_conn: *mut u64) -> i32;
        pub fn zstack_tcp_connect(
            host: *const std::os::raw::c_char,
            port: u16,
            out_conn: *mut u64,
        ) -> i32;
        pub fn zstack_conn_close(conn: u64) -> i32;

        pub fn zstack_udp_bind(port: u16, out_handle: *mut u64) -> i32;
        pub fn zstack_udp_close(handle: u64) -> i32;
        pub fn zstack_udp_sendto(
            handle: u64,
            dst_ip: u32,
            dst_port: u16,
            data: *const u8,
            len: usize,
        ) -> i32;
        pub fn zstack_udp_recvfrom(
            handle: u64,
            buf: *mut u8,
            max_len: usize,
            out_len: *mut usize,
            out_src_ip: *mut u32,
            out_src_port: *mut u16,
        ) -> i32;
        pub fn zstack_udp_sendto6(
            handle: u64,
            dst_ip6: *const u8,
            dst_port: u16,
            data: *const u8,
            len: usize,
        ) -> i32;
        pub fn zstack_udp_recvfrom6(
            handle: u64,
            buf: *mut u8,
            max_len: usize,
            out_len: *mut usize,
            out_src_ip6: *mut u8,
            out_src_port: *mut u16,
        ) -> i32;

        pub fn zstack_dns_resolve_start(
            name: *const u8,
            name_len: usize,
            timeout_ms: u32,
            out_query: *mut *mut c_void,
        ) -> i32;
        pub fn zstack_dns_resolve_poll(
            query: *mut c_void,
            addresses: *mut [u8; 4],
            capacity: usize,
            out_count: *mut usize,
            out_status: *mut u32,
        ) -> i32;
        pub fn zstack_dns_resolve_aaaa_start(
            name: *const u8,
            name_len: usize,
            timeout_ms: u32,
            out_query: *mut *mut c_void,
        ) -> i32;
        pub fn zstack_dns_resolve_aaaa_poll(
            query: *mut c_void,
            addresses: *mut [u8; 16],
            capacity: usize,
            out_count: *mut usize,
            out_status: *mut u32,
        ) -> i32;
        pub fn zstack_dns_resolve_cancel(query: *mut c_void) -> i32;
        pub fn zstack_dns_resolve_close(query: *mut c_void) -> i32;

        pub fn zstack_recv_zerocopy(conn: u64, out_buf: *mut zlstack_buf_t) -> i32;
        pub fn zstack_buf_release_slice(buf: *mut zlstack_buf_t) -> i32;
        pub fn zstack_buf_release_slice_batch(bufs: *mut zlstack_buf_t, count: usize) -> i32;
        pub fn zstack_alloc_tx_buf(conn: u64, max_len: u32, out_buf: *mut zlstack_buf_t) -> i32;
        pub fn zstack_send_commit(conn: u64, buf: *const zlstack_buf_t) -> i32;
        pub fn zstack_send(conn: u64, data: *const u8, len: usize) -> i32;
        pub fn zstack_recv(conn: u64, buf: *mut u8, max_len: usize) -> i32;

        pub fn zstack_poller_create() -> *mut c_void;
        pub fn zstack_poller_add(
            poller: *mut c_void,
            handle: u64,
            events: u32,
            user_data: *mut c_void,
        ) -> i32;
        pub fn zstack_poller_mod(
            poller: *mut c_void,
            handle: u64,
            events: u32,
            user_data: *mut c_void,
        ) -> i32;
        pub fn zstack_poller_del(poller: *mut c_void, handle: u64) -> i32;
        pub fn zstack_poll_events(
            poller: *mut c_void,
            events: *mut zlstack_event_t,
            max_events: c_int,
            timeout_us: i32,
        ) -> c_int;
        pub fn zstack_poller_destroy(poller: *mut c_void);

    }
}

// Re-export common symbols at crate root for ergonomic use
pub use sys::{
    zlstack_buf_t, zlstack_config_t, zlstack_event_t, ZLSTACK_BUF_FLAG_FIN,
    ZLSTACK_BUF_FLAG_LENT_UMEM, ZLSTACK_BUF_FLAG_PUSH_NOW, ZLSTACK_BUF_FLAG_RST,
    ZLSTACK_ERROR_ADDR_IN_USE, ZLSTACK_ERROR_BACKEND_UNAVAILABLE, ZLSTACK_ERROR_BAD_FD,
    ZLSTACK_ERROR_BUFFER_TOO_SMALL, ZLSTACK_ERROR_CLOSED, ZLSTACK_ERROR_CONN_REFUSED,
    ZLSTACK_ERROR_CONN_RESET, ZLSTACK_ERROR_INVALID, ZLSTACK_ERROR_NOT_SUPPORTED,
    ZLSTACK_ERROR_NO_MEMORY, ZLSTACK_ERROR_TIMED_OUT, ZLSTACK_ERROR_UNKNOWN,
    ZLSTACK_ERROR_WOULD_BLOCK, ZLSTACK_EVENT_ACCEPT_READY, ZLSTACK_EVENT_CLOSED,
    ZLSTACK_EVENT_CONNECTED, ZLSTACK_EVENT_ERROR, ZLSTACK_EVENT_RECV_READY, ZLSTACK_EVENT_RESET,
    ZLSTACK_EVENT_SEND_READY, ZLSTACK_EVENT_UDP_RECV_READY, ZLSTACK_SUCCESS,
};

// ----------------------------------------------------------------------------
// Safe Rust RAII Zero-Copy Abstractions
// ----------------------------------------------------------------------------

/// Safe RAII Wrapper for lent zero-copy buffer slices.
/// Automatically releases lease ID back to HugePage SHM pool on Drop.
pub struct ZlBuffer {
    raw: sys::zlstack_buf_t,
}

/// Backward compatibility alias
pub type RxBuffer = ZlBuffer;

impl ZlBuffer {
    /// Takes ownership of a raw receive buffer.
    ///
    /// # Safety
    /// The pointer must cover `len` initialized bytes for this buffer's
    /// lifetime. A nonzero lease must be live, exclusively owned and belong
    /// to the current SDK session. Release the buffer before shutting it down.
    pub unsafe fn from_raw(raw: sys::zlstack_buf_t) -> Self {
        Self { raw }
    }

    /// Extract the inner raw C struct without running destructor
    pub fn into_raw(mut self) -> sys::zlstack_buf_t {
        let raw = self.raw;
        self.raw.lease_id = 0; // prevent drop from releasing
        raw
    }

    #[inline]
    pub fn len(&self) -> usize {
        self.raw.len as usize
    }

    #[inline]
    pub fn is_empty(&self) -> bool {
        self.raw.len == 0
    }

    #[inline]
    pub fn capacity(&self) -> usize {
        self.raw.capacity as usize
    }

    #[inline]
    pub fn lease_id(&self) -> u64 {
        self.raw.lease_id
    }

    #[inline]
    pub fn flags(&self) -> u32 {
        self.raw.flags
    }

    #[inline]
    pub fn has_flag(&self, flag: u32) -> bool {
        (self.raw.flags & flag) != 0
    }

    #[inline]
    pub fn is_fin(&self) -> bool {
        self.has_flag(sys::ZLSTACK_BUF_FLAG_FIN)
    }

    #[inline]
    pub fn as_slice(&self) -> &[u8] {
        if self.raw.ptr.is_null() || self.raw.len == 0 {
            &[]
        } else {
            unsafe { std::slice::from_raw_parts(self.raw.ptr as *const u8, self.raw.len as usize) }
        }
    }
}

unsafe impl Send for ZlBuffer {}
unsafe impl Sync for ZlBuffer {}

impl Deref for ZlBuffer {
    type Target = [u8];
    #[inline]
    fn deref(&self) -> &Self::Target {
        self.as_slice()
    }
}

impl AsRef<[u8]> for ZlBuffer {
    #[inline]
    fn as_ref(&self) -> &[u8] {
        self.as_slice()
    }
}

impl fmt::Debug for ZlBuffer {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ZlBuffer")
            .field("len", &self.len())
            .field("capacity", &self.capacity())
            .field("lease_id", &self.lease_id())
            .field("flags", &self.flags())
            .finish()
    }
}

impl Drop for ZlBuffer {
    fn drop(&mut self) {
        if self.raw.lease_id != 0 {
            unsafe {
                sys::zstack_buf_release_slice(&mut self.raw);
            }
            self.raw.lease_id = 0;
        }
    }
}

/// Safe RAII Wrapper for zero-copy transmit buffers allocated from HugePage SHM.
/// Automatically releases lease ID back to HugePage SHM pool on Drop if not committed.
pub struct TxBuffer {
    raw: sys::zlstack_buf_t,
    conn: u64,
}

impl TxBuffer {
    pub fn new(conn: u64, max_len: u32) -> Result<Self, i32> {
        let mut raw = sys::zlstack_buf_t {
            ptr: std::ptr::null_mut(),
            len: 0,
            capacity: 0,
            lease_id: 0,
            flags: 0,
            reserved: 0,
        };
        let rc = unsafe { sys::zstack_alloc_tx_buf(conn, max_len, &mut raw) };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok(Self { raw, conn })
        } else {
            Err(rc)
        }
    }

    /// Takes ownership of a raw transmit buffer.
    ///
    /// # Safety
    /// The pointer must refer to `capacity` writable, initialized bytes
    /// with no other live aliases. A nonzero lease must be a live TX lease
    /// owned by the caller and associated with `conn` in the current session.
    pub unsafe fn from_raw(raw: sys::zlstack_buf_t, conn: u64) -> Self {
        Self { raw, conn }
    }

    #[inline]
    pub fn capacity(&self) -> usize {
        self.raw.capacity as usize
    }

    #[inline]
    pub fn len(&self) -> usize {
        self.raw.len as usize
    }

    #[inline]
    pub fn is_empty(&self) -> bool {
        self.raw.len == 0
    }

    #[inline]
    pub fn lease_id(&self) -> u64 {
        self.raw.lease_id
    }

    #[inline]
    pub fn flags(&self) -> u32 {
        self.raw.flags
    }

    #[inline]
    pub fn set_flags(&mut self, flags: u32) {
        self.raw.flags = flags;
    }

    #[inline]
    pub fn set_len(&mut self, len: usize) -> Result<(), i32> {
        if len > self.capacity() {
            Err(sys::ZLSTACK_ERROR_BUFFER_TOO_SMALL)
        } else {
            self.raw.len = len as u32;
            Ok(())
        }
    }

    #[inline]
    pub fn as_slice(&self) -> &[u8] {
        if self.raw.ptr.is_null() || self.raw.len == 0 {
            &[]
        } else {
            unsafe { std::slice::from_raw_parts(self.raw.ptr as *const u8, self.raw.len as usize) }
        }
    }

    #[inline]
    pub fn as_mut_slice(&mut self) -> &mut [u8] {
        if self.raw.ptr.is_null() || self.raw.capacity == 0 {
            &mut []
        } else {
            unsafe {
                std::slice::from_raw_parts_mut(self.raw.ptr as *mut u8, self.raw.capacity as usize)
            }
        }
    }

    /// Enqueues the lease. On failure the buffer can be retried or dropped.
    pub fn try_commit(&mut self) -> Result<(), i32> {
        if self.raw.lease_id == 0 {
            return Err(sys::ZLSTACK_ERROR_INVALID);
        }
        let rc = unsafe { sys::zstack_send_commit(self.conn, &self.raw) };
        if rc != sys::ZLSTACK_SUCCESS {
            return Err(rc);
        }
        self.raw.lease_id = 0;
        self.raw.ptr = std::ptr::null_mut();
        self.raw.len = 0;
        self.raw.capacity = 0;
        Ok(())
    }

    /// Enqueues the lease, releasing it on failure.
    pub fn commit(mut self) -> Result<(), i32> {
        self.try_commit()
    }
}

unsafe impl Send for TxBuffer {}
unsafe impl Sync for TxBuffer {}

impl Drop for TxBuffer {
    fn drop(&mut self) {
        if self.raw.lease_id != 0 {
            unsafe {
                sys::zstack_buf_release_slice(&mut self.raw);
            }
            self.raw.lease_id = 0;
        }
    }
}

/// Safe Rust Poller
pub struct Poller {
    pub(crate) handle: *mut c_void,
}

impl Poller {
    pub fn new() -> Option<Self> {
        let handle = unsafe { sys::zstack_poller_create() };
        if handle.is_null() {
            None
        } else {
            Some(Self { handle })
        }
    }

    pub fn raw_handle(&self) -> *mut c_void {
        self.handle
    }

    pub fn add(&self, handle: u64, events: u32) -> Result<(), i32> {
        let rc =
            unsafe { sys::zstack_poller_add(self.handle, handle, events, std::ptr::null_mut()) };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok(())
        } else {
            Err(rc)
        }
    }

    pub fn modify(&self, handle: u64, events: u32) -> Result<(), i32> {
        let rc =
            unsafe { sys::zstack_poller_mod(self.handle, handle, events, std::ptr::null_mut()) };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok(())
        } else {
            Err(rc)
        }
    }

    pub fn del(&self, handle: u64) -> Result<(), i32> {
        let rc = unsafe { sys::zstack_poller_del(self.handle, handle) };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok(())
        } else {
            Err(rc)
        }
    }

    pub fn poll(&self, events: &mut [sys::zlstack_event_t], timeout_us: i32) -> Result<usize, i32> {
        let n = unsafe {
            sys::zstack_poll_events(
                self.handle,
                events.as_mut_ptr(),
                events.len() as c_int,
                timeout_us,
            )
        };
        if n < 0 {
            Err(n)
        } else {
            Ok(n as usize)
        }
    }
}

impl Drop for Poller {
    fn drop(&mut self) {
        if !self.handle.is_null() {
            unsafe {
                sys::zstack_poller_destroy(self.handle);
            }
        }
    }
}

/// Safe Connected TCP Stream
pub struct ZlStream {
    conn_id: u64,
}

impl ZlStream {
    pub fn from_conn_id(conn_id: u64) -> Self {
        Self { conn_id }
    }

    pub fn connect(host: &str, port: u16) -> Result<Self, i32> {
        let cid = ZlstackEngine::connect(host, port)?;
        Ok(Self::from_conn_id(cid))
    }

    #[inline]
    pub fn id(&self) -> u64 {
        self.conn_id
    }

    pub fn recv_zerocopy(&mut self) -> Result<Option<ZlBuffer>, i32> {
        ZlstackEngine::recv_zerocopy(self.conn_id)
    }

    pub fn alloc_tx_buf(&mut self, max_len: u32) -> Result<TxBuffer, i32> {
        ZlstackEngine::alloc_tx_buf(self.conn_id, max_len)
    }

    pub fn send(&mut self, data: &[u8]) -> Result<(), i32> {
        ZlstackEngine::send(self.conn_id, data)
    }

    pub fn send_partial(&mut self, data: &[u8]) -> Result<usize, i32> {
        ZlstackEngine::send_partial(self.conn_id, data)
    }

    pub fn recv(&mut self, buf: &mut [u8]) -> Result<usize, i32> {
        ZlstackEngine::recv(self.conn_id, buf)
    }

    pub fn close(&mut self) {
        if self.conn_id != 0 {
            ZlstackEngine::close(self.conn_id);
            self.conn_id = 0;
        }
    }
}

impl Drop for ZlStream {
    fn drop(&mut self) {
        self.close();
    }
}

/// Safe TCP Listener
pub struct ZlListener {
    listener_id: u64,
    port: u16,
}

impl ZlListener {
    pub fn bind(port: u16) -> Result<Self, i32> {
        let listener_id = ZlstackEngine::listen(port)?;
        Ok(Self { listener_id, port })
    }

    #[inline]
    pub fn id(&self) -> u64 {
        self.listener_id
    }

    #[inline]
    pub fn port(&self) -> u16 {
        self.port
    }

    pub fn accept(&self) -> Result<ZlStream, i32> {
        let mut conn_id: u64 = 0;
        let rc = unsafe { sys::zstack_tcp_accept(self.listener_id, &mut conn_id) };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok(ZlStream::from_conn_id(conn_id))
        } else {
            Err(rc)
        }
    }
}

/// High-level Safe Engine API
pub struct ZlstackEngine;

/// A write failure and the prefix already enqueued.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SendError {
    pub code: i32,
    pub bytes_written: usize,
}

fn send_with_progress(
    data: &[u8],
    mut send: impl FnMut(&[u8]) -> Result<usize, i32>,
) -> Result<usize, SendError> {
    let mut total = 0;
    while total < data.len() {
        match send(&data[total..]) {
            Ok(0) => {
                return Err(SendError {
                    code: sys::ZLSTACK_ERROR_CONN_RESET,
                    bytes_written: total,
                })
            }
            Ok(n) => total += n,
            Err(code) => {
                return Err(SendError {
                    code,
                    bytes_written: total,
                })
            }
        }
    }
    Ok(total)
}

impl ZlstackEngine {
    pub fn init(config: &sys::zlstack_config_t) -> Result<Self, i32> {
        let rc = unsafe { sys::zstack_engine_create(config) };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok(Self)
        } else {
            Err(rc)
        }
    }

    pub fn get_socket_stats() -> Result<sys::zstack_socket_stats_t, i32> {
        let mut stats = sys::zstack_socket_stats_t::default();
        let rc = unsafe { sys::zstack_get_socket_stats(&mut stats) };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok(stats)
        } else {
            Err(rc)
        }
    }

    pub fn get_api_version() -> u32 {
        unsafe { sys::zstack_get_api_version() }
    }

    pub fn get_sdk_version() -> u32 {
        unsafe { sys::zstack_get_sdk_version() }
    }

    pub fn listen(port: u16) -> Result<u64, i32> {
        let mut listener: u64 = 0;
        let rc = unsafe { sys::zstack_tcp_listen(port, &mut listener) };
        if rc == 0 {
            Ok(listener)
        } else {
            Err(rc)
        }
    }

    pub fn connect(host: &str, port: u16) -> Result<u64, i32> {
        let c_host = std::ffi::CString::new(host).map_err(|_| sys::ZLSTACK_ERROR_INVALID)?;
        let mut conn_id: u64 = 0;
        let rc = unsafe { sys::zstack_tcp_connect(c_host.as_ptr(), port, &mut conn_id) };
        if rc == 0 {
            Ok(conn_id)
        } else {
            Err(rc)
        }
    }

    pub fn recv_zerocopy(conn: u64) -> Result<Option<ZlBuffer>, i32> {
        let mut raw = sys::zlstack_buf_t {
            ptr: std::ptr::null_mut(),
            len: 0,
            capacity: 0,
            lease_id: 0,
            flags: 0,
            reserved: 0,
        };
        let rc = unsafe { sys::zstack_recv_zerocopy(conn, &mut raw) };
        if rc == sys::ZLSTACK_SUCCESS {
            if raw.len == 0 && raw.ptr.is_null() {
                Ok(None) // EOF / closed
            } else {
                // A successful SDK receive transfers exactly one live lease.
                Ok(Some(unsafe { ZlBuffer::from_raw(raw) }))
            }
        } else {
            Err(rc)
        }
    }

    pub fn alloc_tx_buf(conn: u64, max_len: u32) -> Result<TxBuffer, i32> {
        TxBuffer::new(conn, max_len)
    }

    pub fn send_partial(conn: u64, data: &[u8]) -> Result<usize, i32> {
        if data.is_empty() {
            return Ok(0);
        }
        let rc = unsafe { sys::zstack_send(conn, data.as_ptr(), data.len()) };
        if rc < 0 {
            Err(rc)
        } else {
            Ok(rc as usize)
        }
    }

    pub fn send(conn: u64, data: &[u8]) -> Result<(), i32> {
        Self::send_with_progress(conn, data)
            .map(|_| ())
            .map_err(|err| err.code)
    }

    /// Returns the accepted prefix length when a write fails after progress.
    pub fn send_with_progress(conn: u64, data: &[u8]) -> Result<usize, SendError> {
        send_with_progress(data, |remaining| Self::send_partial(conn, remaining))
    }

    /// POSIX 拷贝接收：从连接读取至多 buf.len() 字节，返回实际读取量。
    pub fn recv(conn: u64, buf: &mut [u8]) -> Result<usize, i32> {
        if buf.is_empty() {
            return Ok(0);
        }
        let rc = unsafe { sys::zstack_recv(conn, buf.as_mut_ptr(), buf.len()) };
        if rc < 0 {
            Err(rc)
        } else {
            Ok(rc as usize)
        }
    }

    pub fn close(conn: u64) {
        unsafe {
            sys::zstack_conn_close(conn);
        }
    }

    pub fn udp_bind(port: u16) -> Result<u64, i32> {
        let mut handle = 0u64;
        let rc = unsafe { sys::zstack_udp_bind(port, &mut handle) };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok(handle)
        } else {
            Err(rc)
        }
    }

    pub fn udp_close(handle: u64) -> Result<(), i32> {
        let rc = unsafe { sys::zstack_udp_close(handle) };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok(())
        } else {
            Err(rc)
        }
    }

    pub fn udp_sendto(handle: u64, dst_ip: u32, dst_port: u16, data: &[u8]) -> Result<(), i32> {
        let rc =
            unsafe { sys::zstack_udp_sendto(handle, dst_ip, dst_port, data.as_ptr(), data.len()) };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok(())
        } else {
            Err(rc)
        }
    }

    pub fn udp_recvfrom(handle: u64, buf: &mut [u8]) -> Result<(usize, u32, u16), i32> {
        let mut out_len = 0usize;
        let mut src_ip = 0u32;
        let mut src_port = 0u16;
        let rc = unsafe {
            sys::zstack_udp_recvfrom(
                handle,
                buf.as_mut_ptr(),
                buf.len(),
                &mut out_len,
                &mut src_ip,
                &mut src_port,
            )
        };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok((out_len, src_ip, src_port))
        } else {
            Err(rc)
        }
    }

    pub fn udp_sendto6(
        handle: u64,
        dst_ip6: &[u8; 16],
        dst_port: u16,
        data: &[u8],
    ) -> Result<(), i32> {
        let rc = unsafe {
            sys::zstack_udp_sendto6(
                handle,
                dst_ip6.as_ptr(),
                dst_port,
                data.as_ptr(),
                data.len(),
            )
        };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok(())
        } else {
            Err(rc)
        }
    }

    pub fn udp_recvfrom6(handle: u64, buf: &mut [u8]) -> Result<(usize, [u8; 16], u16), i32> {
        let mut out_len = 0usize;
        let mut src_ip6 = [0u8; 16];
        let mut src_port = 0u16;
        let rc = unsafe {
            sys::zstack_udp_recvfrom6(
                handle,
                buf.as_mut_ptr(),
                buf.len(),
                &mut out_len,
                src_ip6.as_mut_ptr(),
                &mut src_port,
            )
        };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok((out_len, src_ip6, src_port))
        } else {
            Err(rc)
        }
    }

    /// P1-5: Wait for shutdown signal. Returns Ok(()) on received, Err(1) on timeout.
    pub fn wait_for_shutdown(timeout_ms: i32) -> Result<(), i32> {
        let rc = unsafe { sys::zstack_wait_for_shutdown(timeout_ms) };
        if rc == 0 {
            Ok(())
        } else {
            Err(rc)
        }
    }

    /// P1-5: Set log level (0=err, 1=warn, 2=info, 3=debug)
    pub fn set_log_level(level: u32) -> Result<(), i32> {
        let rc = unsafe { sys::zstack_set_log_level(level) };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok(())
        } else {
            Err(rc)
        }
    }

    /// Daemon-owned. v1 returns ZLSTACK_CONFIG_NOT_SUPPORTED (0xFFFFFFFF).
    pub fn set_max_connections(max_conns: u32) -> u32 {
        unsafe { sys::zstack_set_max_connections(max_conns) }
    }

    /// Daemon-owned. v1 returns ZLSTACK_CONFIG_NOT_SUPPORTED (0xFFFFFFFF).
    pub fn set_close_timeout(timeout_ms: u32) -> u32 {
        unsafe { sys::zstack_set_close_timeout(timeout_ms) }
    }

    /// SDK-local default poll timeout (returns old value).
    pub fn set_poll_timeout(timeout_ms: i32) -> u32 {
        unsafe { sys::zstack_set_poll_timeout(timeout_ms) }
    }

    /// P1-5: Set CPU affinity
    pub fn set_cpu_affinity(cpu_id: u32) -> Result<(), i32> {
        let rc = unsafe { sys::zstack_set_cpu_affinity(cpu_id) };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok(())
        } else {
            Err(rc)
        }
    }

    /// v1 returns NOT_SUPPORTED.
    pub fn set_numa_node(node_id: u32) -> Result<(), i32> {
        let rc = unsafe { sys::zstack_set_numa_node(node_id) };
        if rc == sys::ZLSTACK_SUCCESS {
            Ok(())
        } else {
            Err(rc)
        }
    }
}

impl Drop for ZlstackEngine {
    fn drop(&mut self) {
        unsafe {
            sys::zstack_engine_destroy();
        }
    }
}

// ----------------------------------------------------------------------------
// Unit Tests
// ----------------------------------------------------------------------------
#[cfg(test)]
mod tests {
    #[test]
    fn socket_stats_snapshot_shape() {
        let stats = super::ZlstackEngine::get_socket_stats().expect("stats snapshot");
        assert_eq!(stats.struct_size, 40);
        assert_eq!(stats.version, 1);
    }

    #[test]
    fn send_progress_preserves_the_prefix_on_backpressure() {
        let payload = b"abcdef";
        let mut received = Vec::new();
        let result = super::send_with_progress(payload, |data| {
            if received.is_empty() {
                received.extend_from_slice(&data[..3]);
                Ok(3)
            } else {
                assert_eq!(data, b"def");
                Err(super::sys::ZLSTACK_ERROR_WOULD_BLOCK)
            }
        });
        let failure = result.unwrap_err();
        assert_eq!(failure.bytes_written, 3);
        assert_eq!(failure.code, super::sys::ZLSTACK_ERROR_WOULD_BLOCK);
        assert_eq!(
            super::send_with_progress(&payload[failure.bytes_written..], |data| {
                received.extend_from_slice(data);
                Ok(data.len())
            }),
            Ok(3)
        );
        assert_eq!(received, payload);
    }

    use super::*;

    #[test]
    fn test_abi_struct_sizes() {
        assert_eq!(std::mem::size_of::<sys::zlstack_buf_t>(), 32);
        assert_eq!(std::mem::align_of::<sys::zlstack_buf_t>(), 8);

        assert_eq!(std::mem::size_of::<sys::zlstack_event_t>(), 64);
        assert_eq!(std::mem::align_of::<sys::zlstack_event_t>(), 8);

        assert_eq!(std::mem::size_of::<sys::zlstack_config_t>(), 56);
        assert_eq!(std::mem::align_of::<sys::zlstack_config_t>(), 8);
    }

    #[test]
    fn test_zlstack_buf_field_offsets() {
        use std::mem::offset_of;
        assert_eq!(offset_of!(sys::zlstack_buf_t, ptr), 0);
        assert_eq!(offset_of!(sys::zlstack_buf_t, len), 8);
        assert_eq!(offset_of!(sys::zlstack_buf_t, capacity), 12);
        assert_eq!(offset_of!(sys::zlstack_buf_t, lease_id), 16);
        assert_eq!(offset_of!(sys::zlstack_buf_t, flags), 24);
        assert_eq!(offset_of!(sys::zlstack_buf_t, reserved), 28);
    }

    #[test]
    fn test_zlstack_event_field_offsets() {
        use std::mem::offset_of;
        assert_eq!(offset_of!(sys::zlstack_event_t, event_type), 0);
        assert_eq!(offset_of!(sys::zlstack_event_t, listener_id_lo32), 4);
        assert_eq!(offset_of!(sys::zlstack_event_t, conn_id), 8);
        assert_eq!(offset_of!(sys::zlstack_event_t, data_len), 16);
        assert_eq!(offset_of!(sys::zlstack_event_t, data), 24);
        assert_eq!(offset_of!(sys::zlstack_event_t, reserved), 32);
        // listener 路由子字段契约：offset 4 的命名字段直读直写
        let ev = sys::zlstack_event_t {
            event_type: sys::ZLSTACK_EVENT_ACCEPT_READY,
            listener_id_lo32: 0xABCD_1234,
            conn_id: 0,
            data_len: 0,
            data: std::ptr::null(),
            reserved: [0; 8],
        };
        assert_eq!(ev.listener_id_lo32, 0xABCD_1234);
    }

    #[test]
    fn test_zstack_config_defaults() {
        let cfg = sys::zlstack_config_t::default();
        assert_eq!(cfg.workers, 1);
        assert_eq!(cfg.port, 0);
        assert_eq!(cfg.max_connections, 65536);
        assert_eq!(cfg.buffer_size, 2048);
        assert_eq!(cfg.rx_batch_size, 64);
        assert_eq!(cfg.tx_batch_size, 64);
        assert_eq!(cfg.close_timeout_ms, 10000);
    }

    #[test]
    fn test_event_type_constants() {
        assert_eq!(sys::ZLSTACK_EVENT_ACCEPT_READY, 1);
        assert_eq!(sys::ZLSTACK_EVENT_RECV_READY, 2);
        assert_eq!(sys::ZLSTACK_EVENT_SEND_READY, 3);
        assert_eq!(sys::ZLSTACK_EVENT_CLOSED, 4);
        assert_eq!(sys::ZLSTACK_EVENT_ERROR, 5);
        assert_eq!(sys::ZLSTACK_EVENT_CONNECTED, 6);
        assert_eq!(sys::ZLSTACK_EVENT_UDP_RECV_READY, 7);
        assert_eq!(sys::ZLSTACK_EVENT_RESET, 8);
    }

    #[test]
    fn test_zl_buffer_empty_and_deref() {
        let raw = sys::zlstack_buf_t {
            ptr: std::ptr::null_mut(),
            len: 0,
            capacity: 0,
            lease_id: 0,
            flags: 0,
            reserved: 0,
        };
        let buf = unsafe { ZlBuffer::from_raw(raw) };
        assert_eq!(buf.len(), 0);
        assert!(buf.is_empty());
        assert_eq!(buf.as_slice(), b"");
        assert_eq!(&*buf, b"");
    }

    #[test]
    fn test_zl_buffer_slice_view() {
        let data = b"Hello, zlstack zero-copy Rust!";
        let raw = sys::zlstack_buf_t {
            ptr: data.as_ptr() as *mut c_void,
            len: data.len() as u32,
            capacity: 2048,
            lease_id: 0, // 0 so Drop won't call C ABI in unit test
            flags: sys::ZLSTACK_BUF_FLAG_FIN,
            reserved: 0,
        };
        let buf = unsafe { ZlBuffer::from_raw(raw) };
        assert_eq!(buf.len(), data.len());
        assert!(!buf.is_empty());
        assert!(buf.is_fin());
        assert_eq!(&*buf, data);
        assert_eq!(buf.as_ref(), data);
    }

    #[test]
    fn test_v1_error_codes() {
        assert_eq!(sys::ZLSTACK_SUCCESS, 0);
        assert_eq!(sys::ZLSTACK_ERROR_WOULD_BLOCK, -1);
        assert_eq!(sys::ZLSTACK_ERROR_BAD_FD, -2);
        assert_eq!(sys::ZLSTACK_ERROR_NO_MEMORY, -3);
        assert_eq!(sys::ZLSTACK_ERROR_INVALID, -4);
        assert_eq!(sys::ZLSTACK_ERROR_NOT_SUPPORTED, -5);
        assert_eq!(sys::ZLSTACK_ERROR_BACKEND_UNAVAILABLE, -6);
        assert_eq!(sys::ZLSTACK_ERROR_CONN_RESET, -7);
        assert_eq!(sys::ZLSTACK_ERROR_TIMED_OUT, -8);
        assert_eq!(sys::ZLSTACK_ERROR_CONN_REFUSED, -9);
        assert_eq!(sys::ZLSTACK_ERROR_ADDR_IN_USE, -10);
        assert_eq!(sys::ZLSTACK_ERROR_CLOSED, -11);
        assert_eq!(sys::ZLSTACK_ERROR_BUFFER_TOO_SMALL, -12);
        assert_eq!(sys::ZLSTACK_ERROR_UNKNOWN, -99);
    }

    #[test]
    fn test_tx_buffer_slice_and_mut() {
        let mut backing = [0u8; 128];
        let raw = sys::zlstack_buf_t {
            ptr: backing.as_mut_ptr() as *mut c_void,
            len: 0,
            capacity: 128,
            lease_id: 0, // 0 so Drop won't call C ABI in unit test
            flags: 0,
            reserved: 0,
        };
        let mut tx_buf = unsafe { TxBuffer::from_raw(raw, 42) };
        assert_eq!(tx_buf.capacity(), 128);
        assert_eq!(tx_buf.len(), 0);
        assert!(tx_buf.is_empty());

        let payload = b"Zero-copy TX test";
        tx_buf.as_mut_slice()[..payload.len()].copy_from_slice(payload);
        assert_eq!(tx_buf.set_len(payload.len()), Ok(()));
        assert_eq!(tx_buf.len(), payload.len());
        assert_eq!(tx_buf.as_slice(), payload);

        // Over-capacity length rejected
        assert_eq!(
            tx_buf.set_len(200),
            Err(sys::ZLSTACK_ERROR_BUFFER_TOO_SMALL)
        );
    }

    #[test]
    fn test_version_queries() {
        // Both version getters must return valid positive numbers from C provider
        let api_ver = ZlstackEngine::get_api_version();
        assert_eq!(api_ver, 1);
        let sdk_ver = ZlstackEngine::get_sdk_version();
        assert!(sdk_ver >= 200);
    }
}
