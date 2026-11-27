package main

import (
	"fmt"
	"strings"
	"sync"
	"syscall"
	"testing"
)

func TestEngineFailureReportsSafeCause(t *testing.T) {
	for _, tc := range []struct {
		output string
		code   int
		want   string
	}{
		{"FATAL initialize inbound/tun: create adapter: Access is denied. private-password", 1, "Access denied"},
		{"FATAL initialize inbound/tun: configure tun interface: failed", 1, "Windows tunnel adapter"},
		{"FATAL listen tcp: bind: Only one usage of each socket address", 1, "local control port"},
		{"FATAL lookup private.example: i/o timeout", 1, "DNS lookup"},
		{"FATAL no available network interface", 1, "network interface"},
		{"private-password vless://secret@private.example", 1, "exit code 1"},
		{"", -1073741515, "DLL"},
		{"", -1073741701, "architecture"},
		{"", -1073741502, "initialize"},
		{"", -1073741819, "memory access"},
	} {
		got := engineFailure(tc.output, tc.code)
		if !strings.Contains(got, tc.want) {
			t.Errorf("expected %q in %q", tc.want, got)
		}
		for _, secret := range []string{"private-password", "private.example", "vless://"} {
			if strings.Contains(got, secret) {
				t.Fatal("private output leaked")
			}
		}
	}
}
func TestEngineOutputBoundedAndConcurrent(t *testing.T) {
	var b engineOutput
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for j := 0; j < 100; j++ {
				p := []byte(strings.Repeat("x", 1024))
				n, e := b.Write(p)
				if e != nil || n != len(p) {
					t.Error("invalid write")
				}
				_ = b.String()
			}
		}()
	}
	wg.Wait()
	if len(b.String()) > engineOutputLimit {
		t.Fatal("unbounded output")
	}
	b.Write([]byte("FATAL create adapter: Access is denied."))
	if !strings.HasSuffix(b.String(), "Access is denied.") {
		t.Fatal("lost latest failure")
	}
}

func TestWindowsStartupErrorsKeepCodesWithoutPrivatePaths(t *testing.T) {
	for _, tc := range []struct {
		code syscall.Errno
		want string
	}{{5, "Administrator"}, {740, "Administrator"}, {2, "missing"}, {126, "DLL"}, {193, "architecture"}, {225, "security software"}, {577, "signature"}, {1450, "resources"}, {87, "Windows rejected"}} {
		got := engineOperationFailure("Could not start the VPN engine", fmt.Errorf("private-user-path: %w", tc.code))
		if !strings.Contains(got, tc.want) || !strings.Contains(got, fmt.Sprintf("Windows error %d", tc.code)) || strings.Contains(got, "private-user-path") {
			t.Fatalf("unsafe or unhelpful error: %s", got)
		}
	}
}
