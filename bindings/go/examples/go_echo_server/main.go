package main

import (
	"bytes"
	"fmt"
	"os"
	"os/signal"
	"strconv"
	"syscall"
	"zlstack"
)

const (
	DefaultPort = 8084
	MaxEvents   = 512
)

var (
	httpResponse = []byte("HTTP/1.1 200 OK\r\n" +
		"Content-Type: text/plain\r\n" +
		"Content-Length: 24\r\n" +
		"Connection: keep-alive\r\n" +
		"\r\n" +
		"Hello from zlstack-sdk!\n")

	httpResponseClose = []byte("HTTP/1.1 200 OK\r\n" +
		"Content-Type: text/plain\r\n" +
		"Content-Length: 24\r\n" +
		"Connection: close\r\n" +
		"\r\n" +
		"Hello from zlstack-sdk!\n")
)

func main() {
	port := uint16(DefaultPort)
	if pStr := os.Getenv("PORT"); pStr != "" {
		if p, err := strconv.Atoi(pStr); err == nil && p > 0 {
			port = uint16(p)
		}
	}

	fmt.Println("[zlstack-go] Initializing zlstack client runtime...")
	if err := zlstack.ClientInit(nil); err != nil {
		fmt.Fprintf(os.Stderr, "ClientInit failed: %v\n", err)
		os.Exit(1)
	}
	defer zlstack.ClientDestroy()

	listener, err := zlstack.TcpListen(port)
	if err != nil {
		fmt.Fprintf(os.Stderr, "TcpListen failed: %v\n", err)
		os.Exit(1)
	}
	fmt.Printf("[zlstack-go] Listening on port %d (handle: %d)\n", port, listener)

	poller, err := zlstack.NewPoller(MaxEvents)
	if err != nil {
		fmt.Fprintf(os.Stderr, "NewPoller failed: %v\n", err)
		os.Exit(1)
	}
	defer poller.Destroy()

	if err := poller.Add(listener, zlstack.EventAcceptReady); err != nil {
		fmt.Fprintf(os.Stderr, "Poller.Add(listener) failed: %v\n", err)
		os.Exit(1)
	}

	sigChan := make(chan os.Signal, 1)
	signal.Notify(sigChan, syscall.SIGINT, syscall.SIGTERM)

	events := make([]zlstack.Event, MaxEvents)
	fmt.Println("[zlstack-go] Event loop starting, waiting for network connections...")

	var totalRequests uint64

	handleRecv := func(conn uint64) {
		for {
			rxBuf, err := zlstack.RecvZeroCopy(conn)
			if err != nil {
				if err == zlstack.ErrWouldBlock {
					break
				}
				_ = poller.Del(conn)
				_ = zlstack.ConnClose(conn)
				break
			}

			data := rxBuf.Bytes()
			keepAlive := !bytes.Contains(data, []byte("Connection: close")) && !bytes.Contains(data, []byte("connection: close"))

			if keepAlive {
				_ = zlstack.Send(conn, httpResponse)
			} else {
				_ = zlstack.Send(conn, httpResponseClose)
				rxBuf.Release()
				_ = poller.Del(conn)
				_ = zlstack.ConnClose(conn)
				break
			}
			rxBuf.Release()

			totalRequests++
			if totalRequests%10000 == 0 {
				fmt.Printf("[zlstack-go] Processed %d requests\n", totalRequests)
			}
		}
	}

	running := true
	for running {
		select {
		case <-sigChan:
			fmt.Println("\n[zlstack-go] Received shutdown signal, exiting...")
			running = false
			break
		default:
		}

		n, err := poller.PollEvents(events, 1000)
		if err != nil || n == 0 {
			continue
		}

		for i := 0; i < n; i++ {
			ev := events[i]
			switch ev.Type {
			case zlstack.EventAcceptReady:
				conn := ev.ConnID
				if conn != 0 {
					_ = poller.Add(conn, zlstack.EventRecvReady)
					handleRecv(conn)
				}

			case zlstack.EventRecvReady:
				handleRecv(ev.ConnID)

			case zlstack.EventClosed, zlstack.EventError, zlstack.EventReset:
				conn := ev.ConnID
				_ = poller.Del(conn)
				_ = zlstack.ConnClose(conn)
			}
		}
	}

	fmt.Println("[zlstack-go] Cleanup complete.")
}
