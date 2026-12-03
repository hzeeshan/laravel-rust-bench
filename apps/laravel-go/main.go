// Chirper on Laravel Go: a port of the official benchmark's laravel-rust app
// (laravel/laravel-framework-benchmarking-2026 at c506879). Same two routes,
// same two models, same queries, same seed data.
package main

import (
	"fmt"
	"os"
	"runtime"

	laravel "go.laravel.com"

	"app/bootstrap"
)

func main() {
	// One line for the benchmark record, not part of the port. The Go runtime
	// sizes GOMAXPROCS from the process's CPU affinity, and bench/switch.sh
	// reads this line to check it matches the vCPUs the app is pinned to.
	// The binary serves when run with no arguments (or with "serve").
	if len(os.Args) == 1 || os.Args[1] == "serve" {
		fmt.Fprintf(os.Stderr, "bench: GOMAXPROCS=%d NumCPU=%d go=%s\n",
			runtime.GOMAXPROCS(0), runtime.NumCPU(), runtime.Version())
	}

	laravel.Run(bootstrap.Options())
}
