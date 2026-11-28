//go:build windows

package main

import (
	"context"
	"errors"
	"net/netip"
	"os"
	"os/exec"
	"syscall"
	"testing"
	"unsafe"
)

func TestPPTPWindowsAPI(t *testing.T) {
	if os.Getenv("RAAH_PPTP_WINDOWS_SMOKE") != "1" {
		t.Skip("set RAAH_PPTP_WINDOWS_SMOKE=1 on an elevated Windows test runner")
	}
	peer := netip.MustParseAddr("192.0.2.1")
	t.Run("entry", func(t *testing.T) {
		_, err := findPPTPDevice()
		if err != nil {
			t.Fatal(err)
		}
		book, err := createPPTPEntry(context.Background(), peer)
		if err != nil {
			var exit *exec.ExitError
			if errors.As(err, &exit) {
				t.Logf("VpnClient diagnostics: %s", exit.Stderr)
			}
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = book.close() })
		if err := book.close(); err != nil {
			t.Fatal(err)
		}
		var size uint32
		if err := callRAS(rasGetEntry, 0, uintptr(unsafe.Pointer(&book.name[0])), 0, uintptr(unsafe.Pointer(&size)), 0, 0); err != syscall.Errno(623) {
			t.Fatalf("expected removal of the owned phonebook entry, got %v", err)
		}
	})
	t.Run("guard", func(t *testing.T) {
		guard, err := openPPTPGuard()
		if err != nil {
			t.Fatal(err)
		}
		defer guard.close()
		// Exercise the actual BFE layer and condition validation without applying
		// the deny policy to a runner linked to the Internet.
		if err := guard.install(peer, false); err != nil {
			t.Fatal(err)
		}
	})
}
