package zlstacknet

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"runtime"
	"sync"
	"sync/atomic"
	"time"

	"zlstack"
)

// Global reactor state
var (
	reactorOnce    sync.Once
	globalPoller   *zlstack.Poller
	globalReactor  *reactor
	engineInitOnce sync.Once
)

type reactorCommandType int

const (
	cmdRegisterListener reactorCommandType = iota
	cmdUnregisterListener
	cmdCloseConn
	cmdRegisterUdp
	cmdUnregisterUdp
)

type reactorCommand struct {
	cmdType  reactorCommandType
	handle   uint64
	listener *Listener
	udpConn  *PacketConn
	reply    chan error
}

type reactor struct {
	cmdChan   chan reactorCommand
	listeners map[uint64]*Listener
	conns     map[uint64]*Conn
	udpConns  map[uint64]*PacketConn
	mu        sync.RWMutex
}

// A shard may report a different listener handle from the one returned by
// Listen. With one registered listener the route is unambiguous; with several,
// require an exact tag so connections cannot be delivered to the wrong port.
func listenerForAccept(listeners map[uint64]*Listener, tag uint32) *Listener {
	if tag == 0 {
		return nil // empty accept notification, not a new connection
	}
	for id, listener := range listeners {
		if uint32(id) == tag {
			return listener
		}
	}
	if len(listeners) == 1 {
		for _, listener := range listeners {
			return listener
		}
	}
	return nil
}

func drainConn(conn *Conn) {
	conn.recvMu.Lock()
	defer conn.recvMu.Unlock()
	totalRecv := 0
	for {
		rx, err := zlstack.RecvZeroCopy(conn.connID)
		if err != nil {
			break
		}
		rx.WithBytes(func(data []byte) {
			if len(data) > 0 {
				conn.recvBuf.Write(data)
				totalRecv += len(data)
			}
		})
		rx.Release()
	}
	if totalRecv > 0 {
		conn.recvCond.Signal()
	}
}

func ensureEngine() error {
	var initErr error
	engineInitOnce.Do(func() {
		cfg := zlstack.DefaultConfig()
		cfg.Workers = 1
		initErr = zlstack.ClientInit(&cfg)
	})
	return initErr
}

func getReactor() *reactor {
	reactorOnce.Do(func() {
		poller, err := zlstack.NewPoller(1024)
		if err != nil {
			panic(fmt.Sprintf("failed to create zlstack poller: %v", err))
		}
		globalPoller = poller
		globalReactor = &reactor{
			cmdChan:   make(chan reactorCommand, 256),
			listeners: make(map[uint64]*Listener),
			conns:     make(map[uint64]*Conn),
			udpConns:  make(map[uint64]*PacketConn),
		}
		go globalReactor.runLoop()
	})
	return globalReactor
}

func (r *reactor) runLoop() {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()

	events := make([]zlstack.Event, 256)
	// UDP 接收 scratch：本 runLoop 为单 goroutine（已 LockOSThread），每个事件
	// 排干时逐包 copy 到独立 dataCopy，故跨事件复用一块缓冲安全，避免每事件 64KB 堆分配。
	udpScratch := make([]byte, 65536)

	for {
		// 1. Process commands
		for {
			select {
			case cmd := <-r.cmdChan:
				switch cmd.cmdType {
				case cmdRegisterListener:
					_ = globalPoller.Add(cmd.handle, zlstack.EventAcceptReady)
					r.mu.Lock()
					r.listeners[cmd.handle] = cmd.listener
					r.mu.Unlock()
					if cmd.reply != nil {
						cmd.reply <- nil
					}
				case cmdUnregisterListener:
					_ = globalPoller.Del(cmd.handle)
					r.mu.Lock()
					delete(r.listeners, cmd.handle)
					r.mu.Unlock()
					if cmd.reply != nil {
						cmd.reply <- nil
					}
				case cmdCloseConn:
					_ = globalPoller.Del(cmd.handle)
					r.mu.Lock()
					delete(r.conns, cmd.handle)
					r.mu.Unlock()
					_ = zlstack.ConnClose(cmd.handle)
					if cmd.reply != nil {
						cmd.reply <- nil
					}
				case cmdRegisterUdp:
					_ = globalPoller.Add(cmd.handle, zlstack.EventUdpRecvReady)
					r.mu.Lock()
					r.udpConns[cmd.handle] = cmd.udpConn
					r.mu.Unlock()
					if cmd.reply != nil {
						cmd.reply <- nil
					}
				case cmdUnregisterUdp:
					_ = globalPoller.Del(cmd.handle)
					r.mu.Lock()
					delete(r.udpConns, cmd.handle)
					r.mu.Unlock()
					if cmd.reply != nil {
						cmd.reply <- nil
					}
				}
			default:
				goto Poll
			}
		}

	Poll:
		// 2. Poll events (timeout 200us for ultra-low latency & responsive commands)
		n, err := globalPoller.PollEvents(events, 200)
		if err != nil || n == 0 {
			runtime.Gosched()
			continue
		}

		for i := 0; i < n; i++ {
			ev := events[i]
			switch ev.Type {
			case zlstack.EventAcceptReady:
				// The SDK uses ListenerID=0 for empty accept notifications
				// from every shard, including handles other than the one
				// returned by Listen.
				if ev.ListenerID == 0 {
					continue
				}

				newConnID := ev.ConnID
				r.mu.RLock()
				targetListener := listenerForAccept(r.listeners, ev.ListenerID)
				r.mu.RUnlock()

				if targetListener == nil {
					_ = zlstack.ConnClose(newConnID)
					continue
				}

				conn := newConn(newConnID, targetListener.localAddr)
				_ = globalPoller.Add(newConnID, zlstack.EventRecvReady|zlstack.EventClosed|zlstack.EventReset)

				r.mu.Lock()
				r.conns[newConnID] = conn
				r.mu.Unlock()
				// The first payload can arrive before Add installs the poller
				// watch. Drain the already queued bytes after registration.
				drainConn(conn)

				select {
				case targetListener.acceptChan <- conn:
				default:
					// Accept backlog full, close
					conn.Close()
				}

			case zlstack.EventRecvReady:
				r.mu.RLock()
				conn := r.conns[ev.ConnID]
				r.mu.RUnlock()

				if conn != nil {
					drainConn(conn)
				}

			case zlstack.EventClosed, zlstack.EventReset:
				r.mu.RLock()
				conn := r.conns[ev.ConnID]
				r.mu.RUnlock()

				if conn != nil {
					conn.recvMu.Lock()
					conn.closed.Store(true)
					conn.closeErr = io.EOF
					conn.recvCond.Broadcast()
					conn.recvMu.Unlock()

					_ = globalPoller.Del(ev.ConnID)
					r.mu.Lock()
					delete(r.conns, ev.ConnID)
					r.mu.Unlock()
				}

			case zlstack.EventUdpRecvReady:
				r.mu.RLock()
				pc := r.udpConns[ev.ConnID]
				r.mu.RUnlock()

				if pc != nil {
					buf := udpScratch
					pc.rxMu.Lock()
					pkts := 0
					for {
						n, srcIP, srcPort, err := zlstack.UdpRecvFrom(pc.handle, buf)
						if err != nil || n == 0 {
							break
						}
						dataCopy := make([]byte, n)
						copy(dataCopy, buf[:n])
						ipBytes := make([]byte, 4)
						binary.BigEndian.PutUint32(ipBytes, srcIP)
						addr := &net.UDPAddr{
							IP:   net.IP(ipBytes),
							Port: int(srcPort),
						}
						pc.rxQueue = append(pc.rxQueue, datagramPacket{
							data: dataCopy,
							addr: addr,
						})
						pkts++
					}
					if pkts > 0 {
						pc.rxCond.Broadcast()
					}
					pc.rxMu.Unlock()
				}
			}
		}
	}
}

// ----------------------------------------------------------------------------
// Listener (implements net.Listener)
// ----------------------------------------------------------------------------

type Listener struct {
	port       uint16
	listenerID uint64
	localAddr  net.Addr
	acceptChan chan net.Conn
	closed     atomic.Bool
	closeOnce  sync.Once
}

// Listen creates a standard net.Listener powered by zlstack zero-copy SHM
func Listen(port uint16) (*Listener, error) {
	if err := ensureEngine(); err != nil {
		return nil, fmt.Errorf("zlstack ensureEngine failed: %w", err)
	}

	listenerID, err := zlstack.TcpListen(port)
	if err != nil {
		return nil, fmt.Errorf("zlstack.TcpListen(%d) failed: %w", port, err)
	}

	l := &Listener{
		port:       port,
		listenerID: listenerID,
		localAddr:  &net.TCPAddr{IP: net.ParseIP("0.0.0.0"), Port: int(port)},
		acceptChan: make(chan net.Conn, 1024),
	}

	r := getReactor()
	reply := make(chan error, 1)
	r.cmdChan <- reactorCommand{
		cmdType:  cmdRegisterListener,
		handle:   listenerID,
		listener: l,
		reply:    reply,
	}
	<-reply

	return l, nil
}

func (l *Listener) Accept() (net.Conn, error) {
	if l.closed.Load() {
		return nil, net.ErrClosed
	}
	conn, ok := <-l.acceptChan
	if !ok || conn == nil {
		return nil, net.ErrClosed
	}
	return conn, nil
}

func (l *Listener) Close() error {
	l.closeOnce.Do(func() {
		l.closed.Store(true)
		r := getReactor()
		reply := make(chan error, 1)
		r.cmdChan <- reactorCommand{
			cmdType: cmdUnregisterListener,
			handle:  l.listenerID,
			reply:   reply,
		}
		<-reply
		close(l.acceptChan)
	})
	return nil
}

func (l *Listener) Addr() net.Addr {
	return l.localAddr
}

// ----------------------------------------------------------------------------
// Conn (implements net.Conn)
// ----------------------------------------------------------------------------

type Conn struct {
	connID     uint64
	localAddr  net.Addr
	remoteAddr net.Addr

	recvBuf   bytes.Buffer
	recvMu    sync.Mutex
	recvCond  *sync.Cond
	closed    atomic.Bool
	closeErr  error
	closeOnce sync.Once

	writeMu sync.Mutex

	readDeadline time.Time
	readTimer    *time.Timer
	deadlineMu   sync.Mutex
}

func newConn(connID uint64, localAddr net.Addr) *Conn {
	c := &Conn{
		connID:     connID,
		localAddr:  localAddr,
		remoteAddr: &net.TCPAddr{IP: net.ParseIP("0.0.0.0"), Port: 0},
	}
	c.recvCond = sync.NewCond(&c.recvMu)
	return c
}

func (c *Conn) Read(b []byte) (n int, err error) {
	if len(b) == 0 {
		return 0, nil
	}

	c.recvMu.Lock()
	defer c.recvMu.Unlock()

	for {
		if c.recvBuf.Len() > 0 {
			n = copy(b, c.recvBuf.Next(len(b)))
			return n, nil
		}

		if c.closed.Load() {
			if c.closeErr != nil {
				return 0, c.closeErr
			}
			return 0, io.EOF
		}

		c.deadlineMu.Lock()
		dl := c.readDeadline
		c.deadlineMu.Unlock()

		if !dl.IsZero() && time.Now().After(dl) {
			return 0, os.ErrDeadlineExceeded
		}

		c.recvCond.Wait()
	}
}

func (c *Conn) Write(b []byte) (n int, err error) {
	if len(b) == 0 {
		return 0, nil
	}
	if c.closed.Load() {
		return 0, net.ErrClosed
	}

	c.writeMu.Lock()
	defer c.writeMu.Unlock()

	totalWritten := 0

	for len(b) > 0 {
		written, sendErr := zlstack.SendPartial(c.connID, b)
		if written > 0 {
			totalWritten += written
			b = b[written:]
			continue
		}
		if sendErr != nil {
			if errors.Is(sendErr, zlstack.ErrWouldBlock) {
				runtime.Gosched()
				time.Sleep(10 * time.Microsecond)
				continue
			}
			return totalWritten, sendErr
		}
	}

	return totalWritten, nil
}

func (c *Conn) Close() error {
	c.closeOnce.Do(func() {
		c.closed.Store(true)

		c.recvMu.Lock()
		c.closeErr = io.EOF
		c.recvCond.Broadcast()
		c.recvMu.Unlock()

		c.deadlineMu.Lock()
		if c.readTimer != nil {
			c.readTimer.Stop()
		}
		c.deadlineMu.Unlock()

		r := getReactor()
		r.cmdChan <- reactorCommand{
			cmdType: cmdCloseConn,
			handle:  c.connID,
		}
	})
	return nil
}

func (c *Conn) LocalAddr() net.Addr {
	return c.localAddr
}

func (c *Conn) RemoteAddr() net.Addr {
	return c.remoteAddr
}

func (c *Conn) SetDeadline(t time.Time) error {
	_ = c.SetReadDeadline(t)
	_ = c.SetWriteDeadline(t)
	return nil
}

func (c *Conn) SetReadDeadline(t time.Time) error {
	c.deadlineMu.Lock()
	c.readDeadline = t
	if c.readTimer != nil {
		c.readTimer.Stop()
		c.readTimer = nil
	}

	expired := false
	if !t.IsZero() {
		dur := time.Until(t)
		expired = dur <= 0
		if !expired {
			c.readTimer = time.AfterFunc(dur, func() {
				c.recvMu.Lock()
				c.recvCond.Broadcast()
				c.recvMu.Unlock()
			})
		}
	}
	c.deadlineMu.Unlock()

	// Read holds recvMu while it checks deadlineMu. Never acquire recvMu
	// while still holding deadlineMu, including for an expired deadline.
	if expired {
		c.recvMu.Lock()
		c.recvCond.Broadcast()
		c.recvMu.Unlock()
	}
	return nil
}

func (c *Conn) SetWriteDeadline(t time.Time) error {
	return nil
}
