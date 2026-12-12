package main

import (
	"fmt"
	"os"
	"zlstack"
)

func main() {
	config := zlstack.DefaultConfig()
	config.Workers = 1

	fmt.Println("[zlstack-go] Initializing zlstack client runtime...")
	if err := zlstack.ClientInit(&config); err != nil {
		fmt.Fprintf(os.Stderr, "ClientInit failed: %v\n", err)
		return
	}
	defer zlstack.ClientDestroy()

	port := uint16(8080)
	fmt.Printf("[zlstack-go] Listening on port %d...\n", port)
	listener, err := zlstack.TcpListen(port)
	if err != nil {
		fmt.Printf("Failed to listen: %v\n", err)
		return
	}

	fmt.Printf("[zlstack-go] Listener handle: %d\n", listener)
}
