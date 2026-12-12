package main

import (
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
		Port:    8080,
		UdpPort: 9000,
		Workers: 1,
		TLS: TLSConfig{
			Enabled:  false,
			CertFile: "certs/server.crt",
			KeyFile:  "certs/server.key",
		},
	}

	// 1. Check command line arguments for config file path or port
	var customConfigPath string
	for i := 1; i < len(os.Args); i++ {
		arg := os.Args[i]
		if arg == "-c" || arg == "--config" {
			if i+1 < len(os.Args) {
				customConfigPath = os.Args[i+1]
				i++
			}
		} else if strings.HasSuffix(arg, ".json") {
			customConfigPath = arg
		} else if p, err := strconv.ParseUint(arg, 10, 16); err == nil && p > 0 {
			cfg.Port = uint16(p)
		}
	}

	// 2. Candidate configuration paths
	candidatePaths := []string{
		customConfigPath,
		os.Getenv("CONFIG_FILE"),
		"config.json",
		"../config.json",
		"../../config.json",
		"../../../config.json",
	}

	var loadedFrom string
	for _, p := range candidatePaths {
		if p == "" {
			continue
		}
		data, err := os.ReadFile(p)
		if err == nil {
			if err := json.Unmarshal(data, cfg); err == nil {
				loadedFrom = p
				break
			}
		}
	}

	// 3. Environment variables take highest precedence
	if envPort := os.Getenv("PORT"); envPort != "" {
		if p, err := strconv.ParseUint(envPort, 10, 16); err == nil && p > 0 {
			cfg.Port = uint16(p)
		}
	}
	if envTLS := os.Getenv("TLS_ENABLED"); envTLS != "" {
		cfg.TLS.Enabled = (envTLS == "true" || envTLS == "1")
	}
	if envCert := os.Getenv("CERT_FILE"); envCert != "" {
		cfg.TLS.CertFile = envCert
	}
	if envKey := os.Getenv("KEY_FILE"); envKey != "" {
		cfg.TLS.KeyFile = envKey
	}

	if loadedFrom != "" {
		fmt.Printf("[CONFIG] Loaded settings from: %s\n", loadedFrom)
	} else {
		fmt.Println("[CONFIG] Using default configuration")
	}

	return cfg
}

var reqCount uint64

func main() {
	cfg := loadConfig()

	fmt.Println("=====================================================")
	fmt.Println("  zlstack Go HTTP / HTTPS / HTTP/2 Server")
	fmt.Printf("  Port: %d | TLS Enabled: %v\n", cfg.Port, cfg.TLS.Enabled)
	if cfg.TLS.Enabled {
		fmt.Printf("  ALPN: [h2, http/1.1]\n")
		fmt.Printf("  Cert: %s\n", cfg.TLS.CertFile)
		fmt.Printf("  Key:  %s\n", cfg.TLS.KeyFile)
	}
	fmt.Println("=====================================================")

	rawListener, err := zlstacknet.Listen(cfg.Port)
	if err != nil {
		fmt.Fprintf(os.Stderr, "zlstacknet.Listen(%d) failed: %v\n", cfg.Port, err)
		os.Exit(1)
	}
	defer rawListener.Close()

	mux := http.NewServeMux()
	responseBody := []byte("Hello from zlstack Go Server!\n")

	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		w.Header().Set("Server", "zlstack-go")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(responseBody)

		n := atomic.AddUint64(&reqCount, 1)
		if n%10000 == 0 {
			fmt.Printf("[STATS] Processed %d requests (proto: %s)\n", n, r.Proto)
		}
	})

	server := &http.Server{
		Handler:      mux,
		ReadTimeout:  10 * time.Second,
		WriteTimeout: 10 * time.Second,
		IdleTimeout:  60 * time.Second,
	}

	// Graceful shutdown channel
	stopChan := make(chan os.Signal, 1)
	signal.Notify(stopChan, os.Interrupt, syscall.SIGTERM)

	go func() {
		<-stopChan
		fmt.Println("\n[INFO] Shutting down Go server...")
		_ = server.Close()
	}()

	if cfg.TLS.Enabled {
		fmt.Printf("[INFO] Serving HTTPS & HTTP/2 on port %d via zlstack HugePage SHM...\n", cfg.Port)
		if err := server.ServeTLS(rawListener, cfg.TLS.CertFile, cfg.TLS.KeyFile); err != nil && err != http.ErrServerClosed {
			fmt.Fprintf(os.Stderr, "server.ServeTLS error: %v\n", err)
		}
	} else {
		fmt.Printf("[INFO] Serving HTTP/1.1 on port %d via zlstack HugePage SHM...\n", cfg.Port)
		if err := server.Serve(rawListener); err != nil && err != http.ErrServerClosed {
			fmt.Fprintf(os.Stderr, "server.Serve error: %v\n", err)
		}
	}
}
