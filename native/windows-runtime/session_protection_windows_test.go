//go:build windows

package main

import (
	"os"
	"testing"

	"dev.raah/windows-runtime/internal/wfp"
)

func TestSessionProtectionWindowsAPI(t *testing.T) {
	if os.Getenv("RAAH_WFP_WINDOWS_SMOKE") != "1" {
		t.Skip("set RAAH_WFP_WINDOWS_SMOKE=1 on an elevated Windows test runner")
	}
	core, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	for _, test := range []struct {
		name string
		luid uint64
	}{{"starting", 0}, {"connected", 1}} {
		t.Run(test.name, func(t *testing.T) {
			guard, err := openSessionProtection()
			if err != nil {
				t.Fatal(err)
			}
			defer guard.close()
			if err := wfp.Begin(guard.handle); err != nil {
				t.Fatal(err)
			}
			defer wfp.Abort(guard.handle)
			// Validate both policies with BFE inside an uncommitted transaction.
			if err := guard.install(core, test.luid); err != nil {
				t.Fatal(err)
			}
		})
	}
}
