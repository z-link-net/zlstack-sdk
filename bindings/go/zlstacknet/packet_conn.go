package zlstacknet

import (
	"encoding/binary"
	"errors"
	"fmt"
	"net"
	"os"
	"sync"
	"sync/atomic"
	"time"

	"zlstack"
)

type datagramPacket struct {
	data []byte
	addr *net.UDPAddr
}

// PacketConn implements standard net.PacketConn over zlstack userspace UDP SHM ring
type PacketConn struct {
	handle uint64
	port   uint16
	closed atomic.Bool

	rxMu    sync.Mutex
	rxCond  *sync.Cond
	rxQueue []datagramPacket

	readDeadline  atomic.Value // time.Time
	writeDeadline atomic.Value // time.Time
}

// ListenPacket binds a userspace UDP port and returns a net.PacketConn for quic-go / HTTP3
func ListenPacket(port uint16) (*PacketConn, error) {
	if err := ensureEngine(); err != nil {
		return nil, fmt.Errorf("failed to init zlstack engine: %w", err)
	}

	handle, err := zlstack.UdpBind(port)
	if err != nil {
		return nil, fmt.Errorf("failed to bind UDP port %d: %w", port, err)
	}

	pc := &PacketConn{
		handle: handle,
		port:   port,
	}
	pc.rxCond = sync.NewCond(&pc.rxMu)

	r := getReactor()
	reply := make(chan error, 1)
	r.cmdChan <- reactorCommand{
		cmdType: cmdRegisterUdp,
		handle:  handle,
		udpConn: pc,
		reply:   reply,
	}
	if err := <-reply; err != nil {
		_ = zlstack.UdpClose(handle)
		return nil, err
	}

	return pc, nil
}

func (pc *PacketConn) ReadFrom(p []byte) (n int, addr net.Addr, err error) {
	pc.rxMu.Lock()
	defer pc.rxMu.Unlock()

	for len(pc.rxQueue) == 0 {
		if pc.closed.Load() {
			return 0, nil, net.ErrClosed
		}
		if dl, ok := pc.readDeadline.Load().(time.Time); ok && !dl.IsZero() {
			now := time.Now()
			if now.After(dl) {
				return 0, nil, os.ErrDeadlineExceeded
			}
		}
		pc.rxCond.Wait()
	}

	pkt := pc.rxQueue[0]
	pc.rxQueue = pc.rxQueue[1:]
	n = copy(p, pkt.data)
	return n, pkt.addr, nil
}

func (pc *PacketConn) WriteTo(p []byte, addr net.Addr) (n int, err error) {
	if pc.closed.Load() {
		return 0, net.ErrClosed
	}

	var udpAddr *net.UDPAddr
	switch a := addr.(type) {
	case *net.UDPAddr:
		udpAddr = a
	default:
		var resolveErr error
		udpAddr, resolveErr = net.ResolveUDPAddr("udp", addr.String())
		if resolveErr != nil {
			return 0, resolveErr
		}
	}

	var dstIP uint32
	if ip4 := udpAddr.IP.To4(); ip4 != nil {
		dstIP = binary.BigEndian.Uint32(ip4)
	} else {
		return 0, errors.New("zlstack UDP currently only supports IPv4")
	}

	err = zlstack.UdpSendTo(pc.handle, dstIP, uint16(udpAddr.Port), p)
	if err != nil {
		return 0, err
	}
	return len(p), nil
}

func (pc *PacketConn) Close() error {
	if !pc.closed.CompareAndSwap(false, true) {
		return nil
	}
	pc.rxMu.Lock()
	pc.rxCond.Broadcast()
	pc.rxMu.Unlock()

	r := getReactor()
	reply := make(chan error, 1)
	r.cmdChan <- reactorCommand{
		cmdType: cmdUnregisterUdp,
		handle:  pc.handle,
		reply:   reply,
	}
	<-reply
	return zlstack.UdpClose(pc.handle)
}

func (pc *PacketConn) LocalAddr() net.Addr {
	return &net.UDPAddr{
		IP:   net.IPv4zero,
		Port: int(pc.port),
	}
}

func (pc *PacketConn) SetDeadline(t time.Time) error {
	_ = pc.SetReadDeadline(t)
	_ = pc.SetWriteDeadline(t)
	return nil
}

func (pc *PacketConn) SetReadDeadline(t time.Time) error {
	pc.readDeadline.Store(t)
	pc.rxMu.Lock()
	pc.rxCond.Broadcast()
	pc.rxMu.Unlock()
	return nil
}

func (pc *PacketConn) SetWriteDeadline(t time.Time) error {
	pc.writeDeadline.Store(t)
	return nil
}
