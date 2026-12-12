package main

import (
	"crypto/tls"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/quic-go/quic-go/http3"
	"zlstack/zlstacknet"
)

type TLSConfig struct {
	Enabled  bool   `json:"enabled"`
	CertFile string `json:"cert_file"`
	KeyFile  string `json:"key_file"`
}

type ServerConfig struct {
	Port    uint16    `json:"port"`
	UdpPort uint16    `json:"udp_port"`
	Workers uint16    `json:"workers"`
	TLS     TLSConfig `json:"tls"`
}

func loadConfig() *ServerConfig {
	cfg := &ServerConfig{
		Port:    8444,
		UdpPort: 9444,
		Workers: 1,
		TLS: TLSConfig{
			Enabled:  true,
			CertFile: "certs/server.crt",
			KeyFile:  "certs/server.key",
		},
	}

	for i := 1; i < len(os.Args); i++ {
		arg := os.Args[i]
		if (arg == "-c" || arg == "--config") && i+1 < len(os.Args) {
			customPath := os.Args[i+1]
			if data, err := os.ReadFile(customPath); err == nil {
				_ = json.Unmarshal(data, cfg)
			}
			i++
		} else if strings.HasSuffix(arg, ".json") {
			if data, err := os.ReadFile(arg); err == nil {
				_ = json.Unmarshal(data, cfg)
			}
		} else if p, err := strconv.ParseUint(arg, 10, 16); err == nil && p > 0 {
			cfg.UdpPort = uint16(p)
		}
	}

	if envPort := os.Getenv("UDP_PORT"); envPort != "" {
		if p, err := strconv.ParseUint(envPort, 10, 16); err == nil && p > 0 {
			cfg.UdpPort = uint16(p)
		}
	}
	if envCert := os.Getenv("CERT_FILE"); envCert != "" {
		cfg.TLS.CertFile = envCert
	}
	if envKey := os.Getenv("KEY_FILE"); envKey != "" {
		cfg.TLS.KeyFile = envKey
	}

	return cfg
}

func main() {
	cfg := loadConfig()

	fmt.Println("=====================================================")
	fmt.Println("  zlstack Go quic-go HTTP/3 Userspace Server Demo")
	fmt.Printf("  UDP / QUIC Port: %d | SHM UDP Zero-Copy Ring\n", cfg.UdpPort)
	fmt.Printf("  Cert: %s\n", cfg.TLS.CertFile)
	fmt.Printf("  Key:  %s\n", cfg.TLS.KeyFile)
	fmt.Println("=====================================================")

	cert, err := tls.LoadX509KeyPair(cfg.TLS.CertFile, cfg.TLS.KeyFile)
	if err != nil {
		fmt.Fprintf(os.Stderr, "[ERROR] Failed to load TLS cert/key: %v\n", err)
		os.Exit(1)
	}

	tlsConf := &tls.Config{
		Certificates: []tls.Certificate{cert},
		NextProtos:   []string{"h3"},
	}

	packetConn, err := zlstacknet.ListenPacket(cfg.UdpPort)
	if err != nil {
		fmt.Fprintf(os.Stderr, "[ERROR] Failed to bind userspace UDP port %d: %v\n", cfg.UdpPort, err)
		os.Exit(1)
	}
	defer packetConn.Close()

	var reqCount atomic.Uint64
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		reqCount.Add(1)
		w.Header().Set("Content-Type", "text/plain")
		w.Header().Set("Server", "zlstack-quic-go/1.0")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("Hello from zlstack quic-go HTTP/3!\n"))
	})

	server := &http3.Server{
		Handler:   handler,
		TLSConfig: tlsConf,
	}

	stopChan := make(chan os.Signal, 1)
	signal.Notify(stopChan, os.Interrupt, syscall.SIGTERM)

	go func() {
		ticker := time.NewTicker(5 * time.Second)
		defer ticker.Stop()
		for range ticker.C {
			count := reqCount.Load()
			if count > 0 {
				fmt.Printf("[STATS] Processed %d HTTP/3 requests on UDP port %d\n", count, cfg.UdpPort)
			}
		}
	}()

	go func() {
		<-stopChan
		fmt.Println("\n[INFO] Shutting down quic-go HTTP/3 server...")
		_ = server.Close()
		_ = packetConn.Close()
		os.Exit(0)
	}()

	fmt.Printf("[INFO] quic-go HTTP/3 Server listening on userspace UDP port %d. Ready for traffic.\n", cfg.UdpPort)
	if err := server.Serve(packetConn); err != nil {
		fmt.Fprintf(os.Stderr, "[INFO] Server stopped: %v\n", err)
	}
}
