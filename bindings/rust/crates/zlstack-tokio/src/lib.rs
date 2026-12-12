//! Tokio Asynchronous Runtime Bridge for zlstack-sdk
//!
//! Exposes standard `TcpListener` and `TcpStream` implementing `tokio::io::AsyncRead`
//! and `tokio::io::AsyncWrite`, powered by the zero-copy HugePage SHM poller.

use std::collections::{HashMap, VecDeque};
use std::future::Future;
use std::io;
use std::net::SocketAddr;
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, Sender};
use std::sync::{Arc, Mutex, OnceLock};
use std::task::{Context, Poll, Waker};
use std::thread;

use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
pub use zlstack::{zlstack_config_t, RxBuffer, ZlBuffer, ZlstackEngine};

// ----------------------------------------------------------------------------
// Shared State & Wakers
// ----------------------------------------------------------------------------

#[derive(Default)]
struct ListenerState {
    accept_waker: Mutex<Option<Waker>>,
    pending_conns: Mutex<VecDeque<(u64, Arc<ConnState>)>>,
}

#[derive(Default)]
struct ConnState {
    read_waker: Mutex<Option<Waker>>,
    write_waker: Mutex<Option<Waker>>,
    closed: AtomicBool,
}

#[derive(Default, Debug)]
pub struct UdpState {
    pub recv_waker: Mutex<Option<Waker>>,
    pub rx_queue: Mutex<VecDeque<(Vec<u8>, SocketAddr)>>,
}

enum ReactorCommand {
    RegisterListener(u64, Arc<ListenerState>),
    RegisterConn(u64, Arc<ConnState>),
    UnregisterConn(u64),
    UnregisterListener(u64),
    RegisterUdp(u64, Arc<UdpState>),
    UnregisterUdp(u64),
}

// ----------------------------------------------------------------------------
// Background Event Reactor
// ----------------------------------------------------------------------------

struct Reactor {
    cmd_tx: Sender<ReactorCommand>,
}

static REACTOR: OnceLock<Reactor> = OnceLock::new();

/// 进程级共享引擎：OnceLock 常驻不被 Drop（ZlstackEngine 的 Drop 会调
/// zstack_engine_destroy 自毁运行时），bind 与 reactor 初始化共用此实例。
static ENGINE: OnceLock<ZlstackEngine> = OnceLock::new();

fn engine() -> &'static ZlstackEngine {
    ENGINE.get_or_init(|| {
        let cfg = zlstack_config_t::default();
        ZlstackEngine::init(&cfg).expect("Failed to initialize zlstack engine")
    })
}

/// 地址占位符环变量化：避免硬编码联调机 IP（缺省 0.0.0.0）
fn env_ip(key: &str) -> String {
    std::env::var(key).unwrap_or_else(|_| "0.0.0.0".to_string())
}

fn get_reactor() -> &'static Reactor {
    REACTOR.get_or_init(|| {
        // Ensure zlstack client engine is initialized（共享静态实例，生命周期=进程）
        engine();

        let (tx, rx) = channel::<ReactorCommand>();

        thread::Builder::new()
            .name("zlstack-reactor".to_string())
            .spawn(move || {
                let poller = zlstack::Poller::new().expect("Failed to create zlstack poller in reactor thread");
                let mut listeners: HashMap<u64, Arc<ListenerState>> = HashMap::new();
                let mut conns: HashMap<u64, Arc<ConnState>> = HashMap::new();
                let mut udp_sockets: HashMap<u64, Arc<UdpState>> = HashMap::new();
                let mut events = vec![
                    zlstack::zlstack_event_t {
                        event_type: 0,
                        listener_id_lo32: 0,
                        conn_id: 0,
                        data_len: 0,
                        data: std::ptr::null(),
                        reserved: [0; 8],
                    };
                    512
                ];

                // UDP 接收 scratch：reactor 为单线程，每个事件排干时逐包 to_vec 拷贝，
                // 故跨事件复用一块缓冲安全，避免每 UDP 事件 64KB 堆分配。
                let mut udp_buf = vec![0u8; 65536];

                loop {
                    // 1. Process pending commands
                    while let Ok(cmd) = rx.try_recv() {
                        match cmd {
                            ReactorCommand::RegisterListener(lid, state) => {
                                let _ = poller.add(lid, zlstack::ZLSTACK_EVENT_ACCEPT_READY);
                                listeners.insert(lid, state);
                            }
                            ReactorCommand::RegisterConn(cid, state) => {
                                let _ = poller.add(cid, zlstack::ZLSTACK_EVENT_RECV_READY | zlstack::ZLSTACK_EVENT_SEND_READY);
                                conns.insert(cid, state);
                            }
                            ReactorCommand::UnregisterConn(cid) => {
                                conns.remove(&cid);
                                let _ = poller.del(cid);
                            }
                            ReactorCommand::UnregisterListener(lid) => {
                                listeners.remove(&lid);
                                let _ = poller.del(lid);
                            }
                            ReactorCommand::RegisterUdp(handle, state) => {
                                let _ = poller.add(handle, zlstack::ZLSTACK_EVENT_UDP_RECV_READY);
                                udp_sockets.insert(handle, state);
                            }
                            ReactorCommand::UnregisterUdp(handle) => {
                                udp_sockets.remove(&handle);
                                let _ = poller.del(handle);
                            }
                        }
                    }

                    // 2. Poll events (timeout 500 us for ultra-low latency & responsive commands)
                    if let Ok(n) = poller.poll(&mut events, 500) {
                        for i in 0..n {
                            let ev = &events[i];
                            let handle = ev.conn_id;

                            match ev.event_type {
                                zlstack::ZLSTACK_EVENT_ACCEPT_READY => {
                                    // 若 handle 已是注册的 listener，则为 listener 自身的事件通知，跳过以防作为连接交付
                                    if listeners.contains_key(&handle) {
                                        continue;
                                    }
                                    let new_conn = handle;
                                    let cstate = Arc::new(ConnState::default());
                                    let _ = poller.add(new_conn, zlstack::ZLSTACK_EVENT_RECV_READY | zlstack::ZLSTACK_EVENT_SEND_READY);
                                    conns.insert(new_conn, cstate.clone());
                                    // 按事件携带的 listener_id 路由；仅当未携带 lo32 且存在
                                    // 唯一 listener 时才无歧义归属，否则不猜首个（避免误投）。
                                    let route_lo32 = ev.listener_id_lo32;
                                    let target = listeners
                                        .iter()
                                        .find(|(lid, _)| (**lid as u32) == route_lo32)
                                        .or_else(|| {
                                            if route_lo32 == 0 && listeners.len() == 1 {
                                                listeners.iter().next()
                                            } else {
                                                None
                                            }
                                        })
                                        .map(|(_, s)| s.clone());
                                    if let Some(lstate) = target {
                                        lstate.pending_conns.lock().unwrap().push_back((new_conn, cstate));
                                        if let Some(waker) = lstate.accept_waker.lock().unwrap().take() {
                                            waker.wake();
                                        }
                                    } else {
                                        // 无法归属任何 listener：关闭并移除，避免连接泄漏
                                        conns.remove(&new_conn);
                                        let _ = poller.del(new_conn);
                                        ZlstackEngine::close(new_conn);
                                    }
                                }
                                zlstack::ZLSTACK_EVENT_RECV_READY => {
                                    if let Some(cstate) = conns.get(&handle) {
                                        if let Some(waker) = cstate.read_waker.lock().unwrap().take() {
                                            waker.wake();
                                        }
                                    }
                                }
                                zlstack::ZLSTACK_EVENT_SEND_READY => {
                                    if let Some(cstate) = conns.get(&handle) {
                                        if let Some(waker) = cstate.write_waker.lock().unwrap().take() {
                                            waker.wake();
                                        }
                                    }
                                }
                                zlstack::ZLSTACK_EVENT_CLOSED | zlstack::ZLSTACK_EVENT_ERROR | zlstack::ZLSTACK_EVENT_RESET => {
                                    if let Some(cstate) = conns.get(&handle) {
                                        cstate.closed.store(true, Ordering::Release);
                                        if let Some(waker) = cstate.read_waker.lock().unwrap().take() {
                                            waker.wake();
                                        }
                                        if let Some(waker) = cstate.write_waker.lock().unwrap().take() {
                                            waker.wake();
                                        }
                                    }
                                }
                                zlstack::ZLSTACK_EVENT_UDP_RECV_READY => {
                                    if let Some(ustate) = udp_sockets.get(&handle) {
                                        let mut count = 0;
                                        while let Ok((n, sip6, sport)) = ZlstackEngine::udp_recvfrom6(handle, &mut udp_buf) {
                                            if n == 0 {
                                                break;
                                            }
                                            let addr = if sip6[0..12] == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff] {
                                                SocketAddr::V4(std::net::SocketAddrV4::new(
                                                    std::net::Ipv4Addr::new(sip6[12], sip6[13], sip6[14], sip6[15]),
                                                    sport,
                                                ))
                                            } else {
                                                SocketAddr::V6(std::net::SocketAddrV6::new(
                                                    std::net::Ipv6Addr::from(sip6),
                                                    sport,
                                                    0,
                                                    0,
                                                ))
                                            };
                                            ustate.rx_queue.lock().unwrap().push_back((udp_buf[..n].to_vec(), addr));
                                            count += 1;
                                        }
                                        if count > 0 {
                                            if let Some(waker) = ustate.recv_waker.lock().unwrap().take() {
                                                waker.wake();
                                            }
                                        }
                                    }
                                }
                                _ => {}
                            }
                        }
                    }
                }
            })
            .expect("Failed to spawn zlstack reactor thread");

        Reactor { cmd_tx: tx }
    })
}

// ----------------------------------------------------------------------------
// Async TcpListener
// ----------------------------------------------------------------------------

pub struct TcpListener {
    listener_id: u64,
    port: u16,
    state: Arc<ListenerState>,
}

impl TcpListener {
    pub async fn bind(addr: &str) -> io::Result<Self> {
        let port = parse_port(addr)?;

        // 1. Ensure engine is initialized and kept alive for the lifetime of the process
        engine();

        // 2. Bind port synchronously
        let listener_id = ZlstackEngine::listen(port)
            .map_err(|rc| io::Error::new(io::ErrorKind::Other, format!("zlstack listen failed: {}", rc)))?;

        // 3. Connect to reactor
        let reactor = get_reactor();
        let state = Arc::new(ListenerState::default());
        let _ = reactor.cmd_tx.send(ReactorCommand::RegisterListener(listener_id, state.clone()));

        Ok(Self {
            listener_id,
            port,
            state,
        })
    }

    pub fn local_addr(&self) -> io::Result<SocketAddr> {
        format!("{}:{}", env_ip("ZLSTACK_LOCAL_IP"), self.port)
            .parse()
            .map_err(|e| io::Error::new(io::ErrorKind::Other, e))
    }

    pub async fn accept(&self) -> io::Result<(TcpStream, SocketAddr)> {
        AcceptFuture {
            _listener_id: self.listener_id,
            state: &self.state,
            port: self.port,
        }
        .await
    }
}

impl Drop for TcpListener {
    fn drop(&mut self) {
        if let Some(reactor) = REACTOR.get() {
            let _ = reactor.cmd_tx.send(ReactorCommand::UnregisterListener(self.listener_id));
        }
    }
}

struct AcceptFuture<'a> {
    _listener_id: u64,
    state: &'a Arc<ListenerState>,
    port: u16,
}

impl<'a> Future for AcceptFuture<'a> {
    type Output = io::Result<(TcpStream, SocketAddr)>;

    fn poll(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Self::Output> {
        // 先登记 waker 再取数据：若 reactor 在本行之后 push，take+wake 必然
        // 唤醒本任务；若 push 在登记前完成，下面的 pop 直接命中。反序则存在
        // “pop 落空→reactor 无人唤醒地 push→登记后永挂”的丢窗口。
        *self.state.accept_waker.lock().unwrap() = Some(cx.waker().clone());
        let mut guard = self.state.pending_conns.lock().unwrap();
        if let Some((conn_id, state)) = guard.pop_front() {
            let stream = TcpStream::with_state(conn_id, self.port, state);
            let peer: SocketAddr = format!("{}:0", env_ip("ZLSTACK_PEER_IP"))
                .parse()
                .unwrap_or_else(|_| SocketAddr::from(([0, 0, 0, 0], 0)));
            return Poll::Ready(Ok((stream, peer)));
        }

        Poll::Pending
    }
}

// ----------------------------------------------------------------------------
// Async TcpStream & Split Halves
// ----------------------------------------------------------------------------

struct StreamCore {
    conn_id: u64,
    port: u16,
    state: Arc<ConnState>,
}

impl Drop for StreamCore {
    fn drop(&mut self) {
        if let Some(reactor) = REACTOR.get() {
            let _ = reactor.cmd_tx.send(ReactorCommand::UnregisterConn(self.conn_id));
        }
        ZlstackEngine::close(self.conn_id);
    }
}

pub struct TcpStream {
    core: Arc<StreamCore>,
    leftover: Option<(RxBuffer, usize)>,
}

impl TcpStream {
    pub fn new(conn_id: u64, port: u16) -> Self {
        let state = Arc::new(ConnState::default());
        if let Some(reactor) = REACTOR.get() {
            let _ = reactor.cmd_tx.send(ReactorCommand::RegisterConn(conn_id, state.clone()));
        }
        Self::with_state(conn_id, port, state)
    }

    pub(crate) fn with_state(conn_id: u64, port: u16, state: Arc<ConnState>) -> Self {
        Self {
            core: Arc::new(StreamCore {
                conn_id,
                port,
                state,
            }),
            leftover: None,
        }
    }

    #[inline]
    pub fn conn_id(&self) -> u64 {
        self.core.conn_id
    }

    #[inline]
    pub fn port(&self) -> u16 {
        self.core.port
    }

    /// Native zero-copy async read directly yielding borrowed RxBuffer
    pub async fn read_zerocopy(&mut self) -> io::Result<Option<RxBuffer>> {
        ZeroCopyReadFuture {
            conn_id: self.core.conn_id,
            state: &self.core.state,
        }
        .await
    }

    /// Split into owned halves for concurrent read & write tasks
    pub fn into_split(self) -> (OwnedReadHalf, OwnedWriteHalf) {
        let read_half = OwnedReadHalf {
            core: self.core.clone(),
            leftover: self.leftover,
        };
        let write_half = OwnedWriteHalf {
            core: self.core,
        };
        (read_half, write_half)
    }

    /// Borrowed split into read and write halves
    pub fn split(&mut self) -> (ReadHalf<'_>, WriteHalf<'_>) {
        (
            ReadHalf {
                core: &self.core,
                leftover: &mut self.leftover,
            },
            WriteHalf {
                core: &self.core,
            },
        )
    }
}

// ----------------------------------------------------------------------------
// Owned Read & Write Halves
// ----------------------------------------------------------------------------

pub struct OwnedReadHalf {
    core: Arc<StreamCore>,
    leftover: Option<(RxBuffer, usize)>,
}

impl OwnedReadHalf {
    #[inline]
    pub fn conn_id(&self) -> u64 {
        self.core.conn_id
    }

    pub async fn read_zerocopy(&mut self) -> io::Result<Option<RxBuffer>> {
        ZeroCopyReadFuture {
            conn_id: self.core.conn_id,
            state: &self.core.state,
        }
        .await
    }
}

impl AsyncRead for OwnedReadHalf {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        let conn_id = self.core.conn_id;
        let state = self.core.state.clone();
        poll_read_internal(
            conn_id,
            &state,
            &mut self.leftover,
            cx,
            buf,
        )
    }
}

pub struct OwnedWriteHalf {
    core: Arc<StreamCore>,
}

impl OwnedWriteHalf {
    #[inline]
    pub fn conn_id(&self) -> u64 {
        self.core.conn_id
    }
}

impl AsyncWrite for OwnedWriteHalf {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        poll_write_internal(self.core.conn_id, &self.core.state, cx, buf)
    }

    fn poll_flush(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Poll::Ready(Ok(()))
    }

    fn poll_shutdown(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        ZlstackEngine::close(self.core.conn_id);
        Poll::Ready(Ok(()))
    }
}

// ----------------------------------------------------------------------------
// Borrowed Read & Write Halves
// ----------------------------------------------------------------------------

pub struct ReadHalf<'a> {
    core: &'a StreamCore,
    leftover: &'a mut Option<(RxBuffer, usize)>,
}

impl<'a> AsyncRead for ReadHalf<'a> {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        let conn_id = self.core.conn_id;
        let state = self.core.state.clone();
        poll_read_internal(conn_id, &state, &mut self.leftover, cx, buf)
    }
}

pub struct WriteHalf<'a> {
    core: &'a StreamCore,
}

impl<'a> AsyncWrite for WriteHalf<'a> {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        poll_write_internal(self.core.conn_id, &self.core.state, cx, buf)
    }

    fn poll_flush(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Poll::Ready(Ok(()))
    }

    fn poll_shutdown(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        ZlstackEngine::close(self.core.conn_id);
        Poll::Ready(Ok(()))
    }
}

// ----------------------------------------------------------------------------
// AsyncRead & AsyncWrite Implementation Helpers
// ----------------------------------------------------------------------------

fn poll_read_internal(
    conn_id: u64,
    state: &Arc<ConnState>,
    leftover: &mut Option<(RxBuffer, usize)>,
    cx: &mut Context<'_>,
    buf: &mut ReadBuf<'_>,
) -> Poll<io::Result<()>> {
    if buf.remaining() == 0 {
        return Poll::Ready(Ok(()));
    }

    // 1. Drain leftover if any
    if let Some((rx_buf, offset)) = leftover.take() {
        let available = &rx_buf[offset..];
        let to_copy = std::cmp::min(available.len(), buf.remaining());
        buf.put_slice(&available[..to_copy]);
        if offset + to_copy < rx_buf.len() {
            *leftover = Some((rx_buf, offset + to_copy));
        }
        return Poll::Ready(Ok(()));
    }

    if state.closed.load(Ordering::Acquire) {
        return Poll::Ready(Ok(()));
    }

    // 2. Try zero-copy receive
    match ZlstackEngine::recv_zerocopy(conn_id) {
        Ok(Some(rx_buf)) => {
            let to_copy = std::cmp::min(rx_buf.len(), buf.remaining());
            buf.put_slice(&rx_buf[..to_copy]);
            if to_copy < rx_buf.len() {
                *leftover = Some((rx_buf, to_copy));
            }
            Poll::Ready(Ok(()))
        }
        Ok(None) => {
            // EOF
            Poll::Ready(Ok(()))
        }
        Err(rc) => {
            if rc == -1 {
                // WouldBlock: 先登记 waker 再复检一次，关掉“recv 落空后、
                // 登记前数据到达而 reactor 无人可唤”的丢唤醒窗口。
                *state.read_waker.lock().unwrap() = Some(cx.waker().clone());
                if state.closed.load(Ordering::Acquire) {
                    return Poll::Ready(Ok(()));
                }
                match ZlstackEngine::recv_zerocopy(conn_id) {
                    Ok(Some(rx_buf)) => {
                        let to_copy = std::cmp::min(rx_buf.len(), buf.remaining());
                        buf.put_slice(&rx_buf[..to_copy]);
                        if to_copy < rx_buf.len() {
                            *leftover = Some((rx_buf, to_copy));
                        }
                        return Poll::Ready(Ok(()));
                    }
                    Ok(None) => return Poll::Ready(Ok(())),
                    Err(_) => {}
                }
                Poll::Pending
            } else if rc == -2 || rc == -11 {
                // BAD_FD / CLOSED: Peer has closed the connection, clean EOF
                state.closed.store(true, Ordering::Release);
                Poll::Ready(Ok(()))
            } else if rc == -7 {
                // CONN_RESET
                state.closed.store(true, Ordering::Release);
                Poll::Ready(Err(io::Error::new(io::ErrorKind::ConnectionReset, "connection reset by peer")))
            } else {
                Poll::Ready(Err(io::Error::new(io::ErrorKind::Other, format!("zlstack recv error {}", rc))))
            }
        }
    }
}

fn poll_write_internal(
    conn_id: u64,
    state: &Arc<ConnState>,
    cx: &mut Context<'_>,
    buf: &[u8],
) -> Poll<io::Result<usize>> {
    if buf.is_empty() {
        return Poll::Ready(Ok(0));
    }

    if state.closed.load(Ordering::Acquire) {
        return Poll::Ready(Err(io::Error::new(io::ErrorKind::BrokenPipe, "broken pipe")));
    }

    let res = ZlstackEngine::send_partial(conn_id, buf);

    match res {
        Ok(n) => Poll::Ready(Ok(n)),
        Err(rc) => {
            if rc == -1 {
                // WouldBlock: 先登记 waker 再重试一次，避免 SEND_READY 在
                // 登记前被 reactor 消费导致写任务永挂（丢唤醒）。
                *state.write_waker.lock().unwrap() = Some(cx.waker().clone());
                if state.closed.load(Ordering::Acquire) {
                    return Poll::Ready(Err(io::Error::new(io::ErrorKind::BrokenPipe, "broken pipe")));
                }
                match ZlstackEngine::send_partial(conn_id, buf) {
                    Ok(n) => Poll::Ready(Ok(n)),
                    Err(retry_rc) => {
                        if retry_rc == -1 {
                            Poll::Pending
                        } else if retry_rc == -2 || retry_rc == -11 {
                            state.closed.store(true, Ordering::Release);
                            Poll::Ready(Err(io::Error::new(io::ErrorKind::BrokenPipe, "broken pipe")))
                        } else if retry_rc == -7 {
                            state.closed.store(true, Ordering::Release);
                            Poll::Ready(Err(io::Error::new(io::ErrorKind::ConnectionReset, "connection reset by peer")))
                        } else {
                            Poll::Ready(Err(io::Error::new(io::ErrorKind::Other, format!("zlstack send error {}", retry_rc))))
                        }
                    }
                }
            } else if rc == -2 || rc == -11 {
                state.closed.store(true, Ordering::Release);
                Poll::Ready(Err(io::Error::new(io::ErrorKind::BrokenPipe, "broken pipe")))
            } else if rc == -7 {
                state.closed.store(true, Ordering::Release);
                Poll::Ready(Err(io::Error::new(io::ErrorKind::ConnectionReset, "connection reset by peer")))
            } else {
                Poll::Ready(Err(io::Error::new(io::ErrorKind::Other, format!("zlstack send error {}", rc))))
            }
        }
    }
}

impl AsyncRead for TcpStream {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        let conn_id = self.core.conn_id;
        let state = self.core.state.clone();
        poll_read_internal(conn_id, &state, &mut self.leftover, cx, buf)
    }
}

impl AsyncWrite for TcpStream {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        poll_write_internal(self.core.conn_id, &self.core.state, cx, buf)
    }

    fn poll_flush(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Poll::Ready(Ok(()))
    }

    fn poll_shutdown(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        ZlstackEngine::close(self.core.conn_id);
        Poll::Ready(Ok(()))
    }
}

// ----------------------------------------------------------------------------
// ZeroCopyRead Future
// ----------------------------------------------------------------------------

struct ZeroCopyReadFuture<'a> {
    conn_id: u64,
    state: &'a Arc<ConnState>,
}

impl<'a> Future for ZeroCopyReadFuture<'a> {
    type Output = io::Result<Option<RxBuffer>>;

    fn poll(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Self::Output> {
        let conn_id = self.conn_id;
        match ZlstackEngine::recv_zerocopy(conn_id) {
            Ok(Some(buf)) => Poll::Ready(Ok(Some(buf))),
            Ok(None) => Poll::Ready(Ok(None)),
            Err(rc) => {
                if rc == -1 {
                    // 登记 waker 后复检一次，同 poll_read_internal 防丢唤醒
                    *self.state.read_waker.lock().unwrap() = Some(cx.waker().clone());
                    match ZlstackEngine::recv_zerocopy(conn_id) {
                        Ok(Some(buf2)) => return Poll::Ready(Ok(Some(buf2))),
                        Ok(None) => return Poll::Ready(Ok(None)),
                        Err(_) => {}
                    }
                    Poll::Pending
                } else {
                    Poll::Ready(Err(io::Error::from_raw_os_error(rc)))
                }
            }
        }
    }
}

fn parse_port(addr: &str) -> io::Result<u16> {
    if let Ok(saddr) = addr.parse::<SocketAddr>() {
        Ok(saddr.port())
    } else if let Some(idx) = addr.rfind(':') {
        addr[idx + 1..]
            .parse::<u16>()
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidInput, e))
    } else {
        addr.parse::<u16>()
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidInput, e))
    }
}

// ----------------------------------------------------------------------------
// ZlstackUdpSocket & Quinn AsyncUdpSocket Implementation
// ----------------------------------------------------------------------------

#[derive(Debug)]
pub struct ZlstackUdpSocket {
    handle: u64,
    port: u16,
    state: Arc<UdpState>,
}

impl ZlstackUdpSocket {
    pub fn bind(port: u16) -> io::Result<Arc<Self>> {
        // Ensure zlstack client engine is initialized
        engine();

        let handle = ZlstackEngine::udp_bind(port)
            .map_err(|e| io::Error::new(io::ErrorKind::Other, format!("udp_bind({port}) failed: code {e}")))?;
        let state = Arc::new(UdpState::default());
        let reactor = get_reactor();
        reactor
            .cmd_tx
            .send(ReactorCommand::RegisterUdp(handle, state.clone()))
            .map_err(|e| io::Error::new(io::ErrorKind::Other, format!("failed to register UDP with reactor: {e}")))?;
        Ok(Arc::new(Self {
            handle,
            port,
            state,
        }))
    }

    pub fn handle(&self) -> u64 {
        self.handle
    }

    pub fn port(&self) -> u16 {
        self.port
    }
}

impl Drop for ZlstackUdpSocket {
    fn drop(&mut self) {
        let reactor = get_reactor();
        let _ = reactor.cmd_tx.send(ReactorCommand::UnregisterUdp(self.handle));
        let _ = ZlstackEngine::udp_close(self.handle);
    }
}

#[derive(Debug)]
struct ReadyPoller;
impl quinn::UdpPoller for ReadyPoller {
    fn poll_writable(self: Pin<&mut Self>, _cx: &mut Context) -> Poll<io::Result<()>> {
        Poll::Ready(Ok(()))
    }
}

impl quinn::AsyncUdpSocket for ZlstackUdpSocket {
    fn create_io_poller(self: Arc<Self>) -> Pin<Box<dyn quinn::UdpPoller>> {
        Box::pin(ReadyPoller)
    }

    fn try_send(&self, transmit: &quinn::udp::Transmit) -> io::Result<()> {
        let dst_port = transmit.destination.port();
        match transmit.destination.ip() {
            std::net::IpAddr::V4(ipv4) => {
                let dst_ip = u32::from_be_bytes(ipv4.octets());
                ZlstackEngine::udp_sendto(self.handle, dst_ip, dst_port, &transmit.contents)
                    .map_err(|e| io::Error::new(io::ErrorKind::Other, format!("udp_sendto failed: code {e}")))?;
            }
            std::net::IpAddr::V6(ipv6) => {
                let octets = ipv6.octets();
                ZlstackEngine::udp_sendto6(self.handle, &octets, dst_port, &transmit.contents)
                    .map_err(|e| io::Error::new(io::ErrorKind::Other, format!("udp_sendto6 failed: code {e}")))?;
            }
        }
        Ok(())
    }

    fn poll_recv(
        &self,
        cx: &mut Context,
        bufs: &mut [std::io::IoSliceMut<'_>],
        meta: &mut [quinn::udp::RecvMeta],
    ) -> Poll<io::Result<usize>> {
        if bufs.is_empty() || meta.is_empty() {
            return Poll::Ready(Ok(0));
        }

        let max_pkts = bufs.len().min(meta.len());
        let mut count = 0;
        {
            let mut queue = self.state.rx_queue.lock().unwrap();
            while count < max_pkts {
                if let Some((data, addr)) = queue.pop_front() {
                    let copy_len = data.len().min(bufs[count].len());
                    bufs[count][..copy_len].copy_from_slice(&data[..copy_len]);
                    meta[count] = quinn::udp::RecvMeta {
                        addr,
                        len: copy_len,
                        stride: copy_len,
                        ecn: None,
                        dst_ip: None,
                    };
                    count += 1;
                } else {
                    break;
                }
            }
        }

        if count > 0 {
            return Poll::Ready(Ok(count));
        }

        // Store waker and re-check to avoid lost-wakeup race
        *self.state.recv_waker.lock().unwrap() = Some(cx.waker().clone());
        {
            let mut queue = self.state.rx_queue.lock().unwrap();
            if let Some((data, addr)) = queue.pop_front() {
                let copy_len = data.len().min(bufs[0].len());
                bufs[0][..copy_len].copy_from_slice(&data[..copy_len]);
                meta[0] = quinn::udp::RecvMeta {
                    addr,
                    len: copy_len,
                    stride: copy_len,
                    ecn: None,
                    dst_ip: None,
                };
                return Poll::Ready(Ok(1));
            }
        }

        Poll::Pending
    }

    fn local_addr(&self) -> io::Result<SocketAddr> {
        Ok(SocketAddr::V4(std::net::SocketAddrV4::new(
            std::net::Ipv4Addr::new(0, 0, 0, 0),
            self.port,
        )))
    }

    fn may_fragment(&self) -> bool {
        false
    }

    fn max_transmit_segments(&self) -> usize {
        1
    }
}

// ----------------------------------------------------------------------------
// Unit Tests
// ----------------------------------------------------------------------------
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_parse_port() {
        assert_eq!(parse_port("127.0.0.1:8080").unwrap(), 8080);
        assert_eq!(parse_port("0.0.0.0:9090").unwrap(), 9090);
        assert_eq!(parse_port(":7070").unwrap(), 7070);
        assert_eq!(parse_port("80").unwrap(), 80);
        assert!(parse_port("invalid").is_err());
    }

    #[test]
    fn test_stream_split_api() {
        let stream = TcpStream::new(1001, 8080);
        assert_eq!(stream.conn_id(), 1001);
        assert_eq!(stream.port(), 8080);

        let (read_half, write_half) = stream.into_split();
        assert_eq!(read_half.conn_id(), 1001);
        assert_eq!(write_half.conn_id(), 1001);
    }

    #[test]
    fn test_udp_ipv6_addr_decoding() {
        let sip6_mapped = [0u8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 192, 168, 1, 10];
        let addr_v4 = if sip6_mapped[0..12] == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff] {
            SocketAddr::V4(std::net::SocketAddrV4::new(
                std::net::Ipv4Addr::new(sip6_mapped[12], sip6_mapped[13], sip6_mapped[14], sip6_mapped[15]),
                5353,
            ))
        } else {
            SocketAddr::V6(std::net::SocketAddrV6::new(
                std::net::Ipv6Addr::from(sip6_mapped),
                5353,
                0,
                0,
            ))
        };
        assert_eq!(addr_v4, "192.168.1.10:5353".parse::<SocketAddr>().unwrap());

        let sip6_native = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1];
        let addr_v6 = if sip6_native[0..12] == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff] {
            SocketAddr::V4(std::net::SocketAddrV4::new(
                std::net::Ipv4Addr::new(sip6_native[12], sip6_native[13], sip6_native[14], sip6_native[15]),
                5353,
            ))
        } else {
            SocketAddr::V6(std::net::SocketAddrV6::new(
                std::net::Ipv6Addr::from(sip6_native),
                5353,
                0,
                0,
            ))
        };
        assert_eq!(addr_v6, "[2001:db8::1]:5353".parse::<SocketAddr>().unwrap());
    }
}
