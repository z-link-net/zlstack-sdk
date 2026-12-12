package main

import (
	"bufio"
	"bytes"
	"fmt"
	"gin_demo/sharedruntime"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/gin-gonic/gin"
)

type connState struct {
	buf bytes.Buffer
}

func resolveListenPort() uint16 {
	const defaultPort uint16 = 18080

	candidates := []string{}
	if len(os.Args) > 1 {
		candidates = append(candidates, os.Args[1])
	}
	candidates = append(candidates,
		os.Getenv("GIN_DEMO_PORT"),
		os.Getenv("ZLWEBSERVER_PORT"),
	)

	for _, raw := range candidates {
		if raw == "" {
			continue
		}
		port, err := strconv.ParseUint(raw, 10, 16)
		if err == nil && port > 0 {
			return uint16(port)
		}
	}

	return defaultPort
}

func buildRouter() *gin.Engine {
	gin.SetMode(gin.DebugMode)
	r := gin.New()
	r.Use(gin.Logger(), gin.Recovery())

	respondHealth := func(c *gin.Context) {
		hostname, _ := os.Hostname()
		c.JSON(200, gin.H{
			"status":   "ok",
			"backend":  "zlstack-cabi",
			"host":     hostname,
			"remote":   c.Request.RemoteAddr,
			"path":     c.FullPath(),
			"server_t": time.Now().UnixNano(),
		})
	}

	r.GET("/", respondHealth)
	r.GET("/ping", respondHealth)
	return r
}

func logListenerState(client *sharedruntime.Client, prefix string, listener uint64) {
	state, err := client.ListenerState(listener)
	if err != nil {
		fmt.Printf("[WARN] %s debug listener failed: %v\n", prefix, err)
		return
	}
	fmt.Printf("[LISTENER] %s listener=%d worker=%d port=%d active=%t zlink_bound=%t backend_bound=%t xskmap_registered=%t ingress_ready=%t ready=%t last_error=%d\n",
		prefix,
		state.Listener.ListenerID,
		state.Listener.Worker,
		state.Listener.Port,
		state.Listener.Active,
		state.Listener.ZlinkBound,
		state.Listener.BackendQueueBound,
		state.Listener.XskmapRegistered,
		state.Listener.IngressReady,
		state.Ready,
		state.Listener.LastError,
	)
	af := state.AfXdp
	fmt.Printf("[AF_XDP] %s has_info=%t has_open_xsk=%t bind_attempted=%t bind_ok=%t map_registered=%t rx_ring_ready=%t tx_ring_ready=%t ifindex=%d queue=%d rx_entries=%d tx_entries=%d wakeups=%d umem=%d poll_calls=%d poll_errno=%d fill=%d comp=%d rx_seen=%d rx_drop=%d tx_invalid=%d\n",
		prefix,
		af.HasInfo,
		af.HasOpenXsk,
		af.BindAttempted,
		af.BindOK,
		af.MapRegistered,
		af.RxRingReady,
		af.TxRingReady,
		af.Ifindex,
		af.QueueID,
		af.RxEntries,
		af.TxEntries,
		af.WakeupCount,
		af.UmemBytes,
		af.PollFDCalls,
		af.PollFDLastErrno,
		af.FillLevel,
		af.CompLevel,
		af.RxSeenPackets,
		af.RxDropped,
		af.TxInvalid,
	)
}

func readConnData(client *sharedruntime.Client, connID uint64, state *connState) error {
	for {
		data, err := client.Recv(connID, 4096)
		if err == nil {
			if len(data) == 0 {
				return nil
			}
			_, _ = state.buf.Write(data)
			continue
		}
		if strings.Contains(err.Error(), "-1") {
			return nil
		}
		return err
	}
}

func tryReadRequest(state *connState) (*http.Request, []byte, error) {
	reader := bufio.NewReader(bytes.NewReader(state.buf.Bytes()))
	req, err := http.ReadRequest(reader)
	if err != nil {
		if err == io.EOF || err == io.ErrUnexpectedEOF || strings.Contains(err.Error(), "malformed HTTP request") {
			return nil, nil, nil
		}
		return nil, nil, err
	}

	body, err := io.ReadAll(req.Body)
	if err != nil {
		return nil, nil, err
	}
	_ = req.Body.Close()
	req.Body = io.NopCloser(bytes.NewReader(body))
	req.ContentLength = int64(len(body))
	consumed := state.buf.Len() - reader.Buffered()
	remaining := append([]byte(nil), state.buf.Bytes()[consumed:]...)
	return req, remaining, nil
}

func renderResponse(router *gin.Engine, req *http.Request) ([]byte, error) {
	recorder := httptest.NewRecorder()
	router.ServeHTTP(recorder, req)
	res := recorder.Result()
	defer res.Body.Close()

	body, err := io.ReadAll(res.Body)
	if err != nil {
		return nil, err
	}

	res.Header.Set("Connection", "close")
	res.Header.Set("Content-Length", strconv.Itoa(len(body)))

	var out bytes.Buffer
	_, _ = fmt.Fprintf(&out, "HTTP/1.1 %d %s\r\n", res.StatusCode, http.StatusText(res.StatusCode))
	for k, values := range res.Header {
		for _, v := range values {
			_, _ = fmt.Fprintf(&out, "%s: %s\r\n", k, v)
		}
	}
	_, _ = out.WriteString("\r\n")
	_, _ = out.Write(body)
	return out.Bytes(), nil
}

func writeAll(client *sharedruntime.Client, connID uint64, payload []byte) error {
	for len(payload) > 0 {
		n, err := client.Send(connID, payload)
		if err == nil {
			payload = payload[n:]
			continue
		}
		if strings.Contains(err.Error(), "-1") {
			time.Sleep(10 * time.Millisecond)
			continue
		}
		return err
	}
	return nil
}

func handleConnEvent(client *sharedruntime.Client, router *gin.Engine, connID uint64, states map[uint64]*connState) error {
	state := states[connID]
	if state == nil {
		state = &connState{}
		states[connID] = state
	}

	if err := readConnData(client, connID, state); err != nil {
		return err
	}

	req, remaining, err := tryReadRequest(state)
	if err != nil {
		return err
	}
	if req == nil {
		return nil
	}

	state.buf.Reset()
	_, _ = state.buf.Write(remaining)
	resp, err := renderResponse(router, req)
	if err != nil {
		return err
	}
	if err := writeAll(client, connID, resp); err != nil {
		return err
	}
	delete(states, connID)
	return client.CloseConn(connID)
}

func main() {
	port := resolveListenPort()
	router := buildRouter()
	sock := os.Getenv("ZLSTACK_RUNTIME_SOCK")
	if sock == "" {
		sock = "/tmp/zlstack-runtime.sock"
	}

	client, err := sharedruntime.Dial(sock)
	if err != nil {
		fmt.Printf("Failed to connect shared runtime: %v\n", err)
		return
	}
	defer client.Close()

	listener, err := client.RegisterListener(port, "gin-demo")
	if err != nil {
		fmt.Printf("[ERROR] Failed to register listener on port %d: %v\n", port, err)
		return
	}
	fmt.Printf("[INFO] Shared-runtime listener created, handle: %d, port: %d\n", listener, port)
	logListenerState(client, "post-listen", listener)

	var running atomic.Bool
	running.Store(true)
	sigChan := make(chan os.Signal, 1)
	signal.Notify(sigChan, syscall.SIGINT, syscall.SIGTERM)
	go func() {
		<-sigChan
		running.Store(false)
	}()

	go func() {
		for running.Load() {
			time.Sleep(1 * time.Second)
			logListenerState(client, "tick", listener)
		}
	}()

	states := make(map[uint64]*connState)
	fmt.Printf("[INFO] Starting Gin engine on shared runtime loop (Listener: %d)...\n", listener)

	for running.Load() {
		events, err := client.PollEvents(128, 100*time.Millisecond)
		if err != nil {
			logListenerState(client, "poll-failed", listener)
			fmt.Printf("[ERROR] shared runtime poll failed: %v\n", err)
			break
		}
		for _, ev := range events {
			if ev.Type == 1 || ev.Type == 2 || ev.Type == 4 || ev.Type == 5 {
				fmt.Printf("[CLIENT] poll ev_type=%d conn_or_listener=%d\n", ev.Type, ev.ConnID)
			}
			switch ev.Type {
			case 1:
				connID, err := client.Accept(ev.ConnID)
				if err != nil {
					if !strings.Contains(err.Error(), "-1") {
						fmt.Printf("[WARN] zlstack.TcpAccept failed listener=%d err=%v\n", ev.ConnID, err)
					}
					continue
				}
				states[connID] = &connState{}
			case 2:
				if err := handleConnEvent(client, router, ev.ConnID, states); err != nil {
					fmt.Printf("[WARN] connection handling failed conn=%d err=%v\n", ev.ConnID, err)
					_ = client.CloseConn(ev.ConnID)
					delete(states, ev.ConnID)
				}
			case 4, 5:
				delete(states, ev.ConnID)
			}
		}
	}

	for connID := range states {
		_ = client.CloseConn(connID)
	}
	fmt.Println("[INFO] Shared runtime client stopped. Exit.")
}
