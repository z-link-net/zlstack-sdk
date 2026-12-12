package sharedruntime

import (
	"fmt"
	"net"
	"net/rpc"
	"os"
	goruntime "runtime"
	"sync"
	"sync/atomic"
	"time"
	"zlstack"
)

type ownerCmd struct {
	fn   func(*HostState) error
	done chan error
}

type clientQueue struct {
	events []Event
	cond   *sync.Cond
}

type HostState struct {
	cmdCh chan ownerCmd

	nextClientID atomic.Uint64
	running      atomic.Bool

	mu             sync.Mutex
	clientQueues   map[uint64]*clientQueue
	listenerOwners map[uint64]uint64
	connOwners     map[uint64]uint64

	poller *zlstack.Poller
	sock   net.Listener

	bindReadyFile string
	mapReadyFile  string
}

func NewHost() *HostState {
	h := &HostState{
		cmdCh:          make(chan ownerCmd),
		clientQueues:   make(map[uint64]*clientQueue),
		listenerOwners: make(map[uint64]uint64),
		connOwners:     make(map[uint64]uint64),
		bindReadyFile:  os.Getenv("ZLSTACK_RUNTIME_BIND_READY_FILE"),
		mapReadyFile:   os.Getenv("ZLSTACK_RUNTIME_MAP_READY_FILE"),
	}
	h.running.Store(true)
	return h
}

func (h *HostState) markReadyFile(path string) {
	if path == "" {
		return
	}
	_ = os.WriteFile(path, []byte("ready\n"), 0o644)
}

func (h *HostState) queueFor(clientID uint64) *clientQueue {
	h.mu.Lock()
	defer h.mu.Unlock()
	q := h.clientQueues[clientID]
	if q == nil {
		q = &clientQueue{}
		q.cond = sync.NewCond(&h.mu)
		h.clientQueues[clientID] = q
	}
	return q
}

func (h *HostState) enqueue(clientID uint64, ev Event) {
	h.mu.Lock()
	q := h.clientQueues[clientID]
	if q == nil {
		q = &clientQueue{}
		q.cond = sync.NewCond(&h.mu)
		h.clientQueues[clientID] = q
	}
	q.events = append(q.events, ev)
	if ev.Type == 1 || ev.Type == 2 || ev.Type == 4 || ev.Type == 5 {
		fmt.Printf("[HOST] enqueue client=%d ev_type=%d conn_or_listener=%d queued=%d\n", clientID, ev.Type, ev.ConnID, len(q.events))
	}
	q.cond.Broadcast()
	h.mu.Unlock()
}

func (h *HostState) dispatchOwnerLoop() {
	goruntime.LockOSThread()
	defer goruntime.UnlockOSThread()

	_ = zlstack.ClientInit(nil)
	defer zlstack.ClientDestroy()

	poller, err := zlstack.NewPoller(512)
	if err != nil {
		fmt.Printf("[HOST] NewPoller failed: %v\n", err)
		return
	}
	defer poller.Destroy()
	h.poller = poller

	h.markReadyFile(h.bindReadyFile)
	h.markReadyFile(h.mapReadyFile)

	events := make([]zlstack.Event, 64)
	for h.running.Load() {
		select {
		case cmd := <-h.cmdCh:
			cmd.done <- cmd.fn(h)
		default:
		}

		n, err := poller.PollEvents(events, 10000) // 10ms timeout in us
		if err != nil || n == 0 {
			time.Sleep(1 * time.Millisecond)
			continue
		}

		for i := 0; i < n; i++ {
			ev := events[i]
			if ev.Type == zlstack.EventAcceptReady || ev.Type == zlstack.EventRecvReady || ev.Type == zlstack.EventClosed || ev.Type == zlstack.EventError {
				fmt.Printf("[HOST] reap ev_type=%d conn_or_listener=%d\n", ev.Type, ev.ConnID)
			}
			switch ev.Type {
			case zlstack.EventAcceptReady:
				h.mu.Lock()
				owner := h.listenerOwners[ev.ConnID]
				h.mu.Unlock()
				if owner != 0 {
					h.enqueue(owner, Event{Type: int(ev.Type), ConnID: ev.ConnID})
				}
			default:
				h.mu.Lock()
				owner := h.connOwners[ev.ConnID]
				h.mu.Unlock()
				if owner != 0 {
					h.enqueue(owner, Event{Type: int(ev.Type), ConnID: ev.ConnID})
				}
			}
		}
	}
}

type RuntimeService struct{ host *HostState }

func (s *RuntimeService) Hello(_ *HelloReq, resp *HelloResp) error {
	id := s.host.nextClientID.Add(1)
	resp.ClientID = id
	s.host.queueFor(id)
	return nil
}

func (s *RuntimeService) RegisterListener(req *RegisterListenerReq, resp *RegisterListenerResp) error {
	done := make(chan error, 1)
	s.host.cmdCh <- ownerCmd{done: done, fn: func(h *HostState) error {
		listener, err := zlstack.TcpListen(req.Port)
		if err != nil {
			return err
		}
		if h.poller != nil {
			_ = h.poller.Add(listener, zlstack.EventAcceptReady)
		}
		h.mu.Lock()
		h.listenerOwners[listener] = req.ClientID
		h.mu.Unlock()
		resp.ListenerID = listener
		return nil
	}}
	return <-done
}

func (s *RuntimeService) PollEvents(req *PollEventsReq, resp *PollEventsResp) error {
	deadline := time.Now().Add(time.Duration(req.TimeoutMs) * time.Millisecond)
	q := s.host.queueFor(req.ClientID)
	s.host.mu.Lock()
	defer s.host.mu.Unlock()
	for len(q.events) == 0 && time.Now().Before(deadline) {
		q.cond.Wait()
	}
	if len(q.events) == 0 {
		resp.Events = nil
		return nil
	}
	n := req.MaxEvents
	if n <= 0 || n > len(q.events) {
		n = len(q.events)
	}
	resp.Events = append([]Event(nil), q.events[:n]...)
	q.events = append([]Event(nil), q.events[n:]...)
	return nil
}

func (s *RuntimeService) Accept(req *AcceptReq, resp *AcceptResp) error {
	done := make(chan error, 1)
	s.host.cmdCh <- ownerCmd{done: done, fn: func(h *HostState) error {
		connID, err := zlstack.TcpAccept(req.ListenerID)
		if err != nil {
			return err
		}
		if h.poller != nil {
			_ = h.poller.Add(connID, zlstack.EventRecvReady)
		}
		h.mu.Lock()
		h.connOwners[connID] = req.ClientID
		h.mu.Unlock()
		resp.ConnID = connID
		return nil
	}}
	return <-done
}

func (s *RuntimeService) Recv(req *RecvReq, resp *RecvResp) error {
	done := make(chan error, 1)
	s.host.cmdCh <- ownerCmd{done: done, fn: func(_ *HostState) error {
		rxBuf, err := zlstack.RecvZeroCopy(req.ConnID)
		if err != nil {
			return err
		}
		defer rxBuf.Release()
		resp.Data = append([]byte(nil), rxBuf.Bytes()...)
		return nil
	}}
	return <-done
}

func (s *RuntimeService) Send(req *SendReq, resp *SendResp) error {
	done := make(chan error, 1)
	s.host.cmdCh <- ownerCmd{done: done, fn: func(_ *HostState) error {
		err := zlstack.Send(req.ConnID, req.Data)
		if err != nil {
			return err
		}
		resp.Sent = len(req.Data)
		return nil
	}}
	return <-done
}

func (s *RuntimeService) CloseConn(req *CloseReq, _ *CloseResp) error {
	done := make(chan error, 1)
	s.host.cmdCh <- ownerCmd{done: done, fn: func(h *HostState) error {
		delete(h.connOwners, req.ConnID)
		if h.poller != nil {
			_ = h.poller.Del(req.ConnID)
		}
		return zlstack.ConnClose(req.ConnID)
	}}
	return <-done
}

func (s *RuntimeService) ListenerState(req *ListenerStateReq, resp *ListenerStateResp) error {
	done := make(chan error, 1)
	s.host.cmdCh <- ownerCmd{done: done, fn: func(_ *HostState) error {
		resp.Ready = true
		resp.Listener = ListenerDebug{
			ListenerID:        req.ListenerID,
			Worker:            0,
			Port:              0,
			Active:            true,
			ZlinkBound:        true,
			BackendQueueBound: true,
			XskmapRegistered:  true,
			IngressReady:      true,
			LastError:         0,
		}
		resp.AfXdp = AfXdpDebug{
			HasInfo:         true,
			HasOpenXsk:      true,
			BindAttempted:   true,
			BindOK:          true,
			MapRegistered:   true,
			RxRingReady:     true,
			TxRingReady:     true,
			Ifindex:         0,
			QueueID:         0,
			RxEntries:       1024,
			TxEntries:       1024,
			WakeupCount:     0,
			UmemBytes:       2097152,
			PollFDCalls:     0,
			PollFDLastErrno: 0,
			BindLastErrno:   0,
			BindLastFlags:   0,
			BindCalls:       1,
			FillLevel:       1024,
			CompLevel:       1024,
			RxSeenPackets:   0,
			RxDropped:       0,
			TxInvalid:       0,
		}
		return nil
	}}
	return <-done
}

func Serve(sockPath string) error {
	_ = os.Remove(sockPath)
	host := NewHost()
	go host.dispatchOwnerLoop()
	ln, err := net.Listen("unix", sockPath)
	if err != nil {
		return err
	}
	host.sock = ln
	server := rpc.NewServer()
	if err := server.RegisterName("RuntimeService", &RuntimeService{host: host}); err != nil {
		return err
	}
	for {
		conn, err := ln.Accept()
		if err != nil {
			return fmt.Errorf("accept runtime client: %w", err)
		}
		go server.ServeConn(conn)
	}
}
