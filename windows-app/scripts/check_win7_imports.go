//go:build ignore

package main

import (
	"debug/pe"
	"fmt"
	"os"
	"strings"
)

// win8PlusSymbols lists Win32 APIs introduced in Windows 8+ that cause
// immediate loader failure ("entry point not found") on Windows 7 SP1.
var win8PlusSymbols = map[string]bool{
	"ProcessPrng":                    true,
	"WaitOnAddress":                  true,
	"WakeByAddressSingle":            true,
	"WakeByAddressAll":               true,
	"GetSystemTimePreciseAsFileTime": true,
	"DiscardVirtualMemory":           true,
	"PrefetchVirtualMemory":          true,
	"SetThreadDescription":           true,
	"GetCurrentThreadStackLimits":    true,
	"CreateFile2":                    true,
	"PathCchCombine":                 true,
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: go run check_win7_imports.go <exe1> [exe2 ...]")
		os.Exit(2)
	}

	failed := false
	for _, path := range os.Args[1:] {
		f, err := pe.Open(path)
		if err != nil {
			fmt.Fprintf(os.Stderr, "[ERROR] open %s: %v\n", path, err)
			failed = true
			continue
		}
		syms, err := f.ImportedSymbols()
		_ = f.Close()
		if err != nil {
			fmt.Fprintf(os.Stderr, "[ERROR] read imports %s: %v\n", path, err)
			failed = true
			continue
		}

		var bad []string
		for _, sym := range syms {
			parts := strings.SplitN(sym, ":", 2)
			name := parts[0]
			if win8PlusSymbols[name] {
				bad = append(bad, sym)
			}
		}

		info, _ := os.Stat(path)
		sizeMB := 0.0
		if info != nil {
			sizeMB = float64(info.Size()) / (1024 * 1024)
		}

		if len(bad) > 0 {
			fmt.Printf("[FAIL] %s (%.2f MB) imports Win8+ symbols: %s\n", path, sizeMB, strings.Join(bad, ", "))
			failed = true
		} else {
			fmt.Printf("[PASS] %s (%.2f MB) - Win7 SP1 import table clean (%d symbols checked)\n", path, sizeMB, len(syms))
		}
	}

	if failed {
		os.Exit(1)
	}
}
