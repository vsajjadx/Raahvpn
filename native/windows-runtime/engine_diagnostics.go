package main

import (
	"errors"
	"fmt"
	"strings"
	"sync"
	"syscall"
)

const engineOutputLimit = 32 * 1024

// Keep a bounded in-memory tail. Never expose raw output: it can contain keys,
// server addresses and user paths. Only fixed diagnostic messages leave here.
type engineOutput struct {
	mu   sync.Mutex
	tail []byte
}

func (b *engineOutput) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	n := len(p)
	if len(p) >= engineOutputLimit {
		b.tail = append(b.tail[:0], p[len(p)-engineOutputLimit:]...)
	} else {
		if excess := len(b.tail) + len(p) - engineOutputLimit; excess > 0 {
			copy(b.tail, b.tail[excess:])
			b.tail = b.tail[:len(b.tail)-excess]
		}
		b.tail = append(b.tail, p...)
	}
	return n, nil
}
func (b *engineOutput) String() string { b.mu.Lock(); defer b.mu.Unlock(); return string(b.tail) }
func engineFailure(output string, code int) string {
	s := strings.ToLower(output)
	// Prefer the fatal entry over unrelated earlier warnings.
	if i := strings.LastIndex(s, "fatal"); i >= 0 {
		s = s[i:]
	}
	detail := "The VPN engine stopped."
	switch {
	case uint32(code) == 0xc000007b:
		detail = "An engine DLL has the wrong architecture or is damaged. Extract a fresh complete Windows x64 package."
	case uint32(code) == 0xc0000142:
		detail = "Windows could not initialize an engine DLL. Restart Windows and extract a fresh complete package."
	case uint32(code) == 0xc0000005:
		detail = "The VPN engine crashed with a Windows memory access error."
	case uint32(code) == 0xc0000135:
		detail = "A required engine DLL could not be loaded. Extract the entire ZIP, including the core folder."
	case strings.Contains(s, "access is denied") || strings.Contains(s, "access denied") || strings.Contains(s, "permission denied"):
		detail = "Access denied while starting the tunnel. Run Raah as Administrator."
	case strings.Contains(s, "only one usage of each socket") || strings.Contains(s, "address already in use"):
		detail = "The local control port is already in use. Retry the connection."
	case strings.Contains(s, "lookup ") || strings.Contains(s, "resolve domain") || strings.Contains(s, "resolve server"):
		detail = "DNS lookup failed while starting the tunnel. Check DNS reachability and the server hostname."
	case strings.Contains(s, "no available network interface") || strings.Contains(s, "default interface not found"):
		detail = "No usable network interface was found. Check your network and disconnect other VPNs before retrying."
	case strings.Contains(s, "inbound/tun") || strings.Contains(s, "wintun") || strings.Contains(s, "create adapter") || strings.Contains(s, "tun interface"):
		detail = "The Windows tunnel adapter could not start. Disconnect other VPNs and retry; restart Windows if it persists."
	}
	return fmt.Sprintf("%s (Engine exit code %d.)", detail, code)
}

func engineOperationFailure(operation string, err error) string {
	var code syscall.Errno
	if !errors.As(err, &code) {
		return operation + "."
	}
	detail := "Windows rejected the operation."
	switch uint32(code) {
	case 2, 3:
		detail = "The engine or a required file is missing. Extract the complete ZIP."
	case 5, 740, 1314:
		detail = "Administrator permission is required. Run Raah as Administrator."
	case 32:
		detail = "An engine file is in use. Close other Raah instances and retry."
	case 126:
		detail = "A required engine DLL is missing. Extract the complete ZIP including the core folder."
	case 193, 216:
		detail = "The engine does not match this Windows architecture. Use the Windows x64 package."
	case 225, 226:
		detail = "Windows security software blocked or removed an engine file. Check Windows Security protection history."
	case 577:
		detail = "Windows could not verify an engine file signature. Check Windows Security protection history."
	case 8, 14, 1450:
		detail = "Windows has insufficient resources to start the engine. Close other applications and retry."
	}
	return fmt.Sprintf("%s. %s (Windows error %d.)", operation, detail, uint32(code))
}
