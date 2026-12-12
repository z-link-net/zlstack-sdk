package main

import (
	"fmt"
	"gin_demo/sharedruntime"
	"os"
)

func main() {
	sock := os.Getenv("ZLSTACK_RUNTIME_SOCK")
	if sock == "" {
		sock = "/tmp/zlstack-runtime.sock"
	}
	fmt.Printf("[HOST] starting shared runtime host on %s\n", sock)
	if err := sharedruntime.Serve(sock); err != nil {
		fmt.Printf("[HOST] runtime host failed: %v\n", err)
		os.Exit(1)
	}
}
