package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

// This backend exists only in the Go test binary. It never starts a VPN,
// changes firewall rules, or writes real profiles to the operating system.
type browserHarnessBackend struct {
	mu     sync.Mutex
	values map[string]*string
	calls  []map[string]any
}

func (b *browserHarnessBackend) Close() error { return nil }
func (b *browserHarnessBackend) Call(_ context.Context, method string, args json.RawMessage) (json.RawMessage, *rpcError) {
	b.mu.Lock()
	defer b.mu.Unlock()
	var input struct {
		Key   string  `json:"key"`
		Value *string `json:"value"`
	}
	_ = json.Unmarshal(args, &input)
	record := map[string]any{"method": method}
	if input.Key != "" {
		record["key"] = input.Key
	}
	if input.Value != nil {
		record["valueBytes"] = len(*input.Value)
	}
	b.calls = append(b.calls, record)
	report, _ := json.MarshalIndent(map[string]any{"testOnly": true, "vpnActivated": false, "calls": b.calls}, "", "  ")
	_ = os.WriteFile("browser-harness-calls.json", report, 0600)
	encode := func(value any) (json.RawMessage, *rpcError) { data, _ := json.Marshal(value); return data, nil }
	switch method {
	case "capabilities":
		return encode(map[string]any{"available": true, "version": "1.14.4", "windowsNative": true, "supportsKillSwitch": true})
	case "status", "disconnect":
		return encode(map[string]any{"state": "disconnected"})
	case "connect":
		return nil, &rpcError{"TEST_HARNESS", "English"}
	case "listApps":
		return encode([]any{})
	case "secureRead", "secureWrite":
		allowed := map[string]bool{"raah.vault.v2": true, "raah.profiles.v1": true, "raah.setting.raah.settings.v1": true, "raah.setting.raah.selected.v1": true}
		if !allowed[input.Key] {
			return nil, &rpcError{"INVALID_KEY", "English"}
		}
		if method == "secureWrite" {
			b.values[input.Key] = input.Value
			return encode(nil)
		}
		return encode(b.values[input.Key])
	case "protectionStatus":
		return encode(map[string]any{"supported": true, "statusAvailable": true, "enabled": false, "mode": "wfp", "message": "English"})
	case "setProtection":
		return nil, &rpcError{"TEST_HARNESS", "English"}
	}
	return nil, &rpcError{"UNKNOWN_METHOD", "English"}
}

func TestHostBrowserHarness(t *testing.T) {
	if os.Getenv("RAAH_BROWSER_HARNESS") != "1" {
		t.Skip("manual browser integration harness")
	}
	listener, err := loopbackListener()
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	backend := &browserHarnessBackend{values: make(map[string]*string)}
	host, err := newDesktopHost(backend, os.DirFS("web"), listener.Addr().String(), func() (*string, error) { value := `C:\Program Files\Raah Test\Browser.exe`; return &value, nil })
	if err != nil {
		t.Fatal(err)
	}
	var pickerMu sync.Mutex
	qrImages := filepath.SplitList(os.Getenv("RAAH_BROWSER_QR_IMAGES"))
	host.pickQR = func() (*string, error) {
		pickerMu.Lock()
		defer pickerMu.Unlock()
		if len(qrImages) == 0 {
			return nil, nil
		}
		image := qrImages[0]
		qrImages = qrImages[1:]
		return &image, nil
	}
	server := &http.Server{Handler: host, ReadHeaderTimeout: 5 * time.Second}
	defer server.Close()
	go func() { _ = server.Serve(listener) }()
	fmt.Println("RAAH_BROWSER_HARNESS_URL=" + host.URL())
	<-time.After(3 * time.Minute)
}
