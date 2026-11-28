//go:build windows

package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"time"
)

var candidateProbeSlots = make(chan struct{}, 2)

func (e *Engine) probeCandidateLatency(ctx context.Context, raw string) LatencyResult {
	failed := LatencyResult{Kind: "https", State: "failed", Message: "The server HTTPS latency check failed."}
	if len(raw) == 0 || len(raw) > 2*1024*1024 {
		return failed
	}
	var config map[string]any
	if json.Unmarshal([]byte(raw), &config) != nil || config == nil || unsafeEngineConfig(config) {
		return failed
	}
	if _, pptp, _ := parsePPTPConfig(config, "all", nil, false); pptp {
		return pptpUnavailable(false)
	}
	if candidateNeedsActiveConnection(config) {
		return LatencyResult{Kind: "https", State: "unavailable", Message: "Real delay for this protocol requires an active connection."}
	}
	target := latencyTarget(config)
	if target == "" {
		return failed
	}
	ctx, cancel := context.WithTimeout(ctx, 22*time.Second)
	defer cancel()
	select {
	case candidateProbeSlots <- struct{}{}:
		defer func() { <-candidateProbeSlots }()
	case <-ctx.Done():
		return failed
	}
	// A probe has no listener or TUN and cannot alter the active engine's routes.
	config = candidateLatencyConfig(config)
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return failed
	}
	port := listener.Addr().(*net.TCPAddr).Port
	listener.Close()
	key := make([]byte, 32)
	if _, err = rand.Read(key); err != nil {
		return failed
	}
	secret := hex.EncodeToString(key)
	config["experimental"] = map[string]any{"clash_api": map[string]any{"external_controller": fmt.Sprintf("127.0.0.1:%d", port), "secret": secret}}
	base, err := os.UserCacheDir()
	if err != nil {
		return failed
	}
	base = filepath.Join(base, "Raah", "runtime")
	if privateDirectory(base) != nil {
		return failed
	}
	directory, err := os.MkdirTemp(base, "latency-")
	if err != nil {
		return failed
	}
	defer os.RemoveAll(directory)
	if privateDirectory(directory) != nil {
		return failed
	}
	data, err := json.Marshal(config)
	if err != nil {
		return failed
	}
	file := filepath.Join(directory, "config.json")
	if os.WriteFile(file, data, 0600) != nil {
		return failed
	}
	// The same bundled pinned core is used; configuration cannot choose a process.
	if e.coreCapabilities()["available"] != true {
		return failed
	}
	cmd := exec.CommandContext(ctx, e.core, "run", "-c", file)
	cmd.Dir = directory
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	var output engineOutput
	cmd.Stdout, cmd.Stderr = &output, &output
	if cmd.Start() != nil {
		return failed
	}
	owner, err := newProcessJob(cmd.Process.Pid)
	if err != nil {
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
		return failed
	}
	done := make(chan struct{})
	go func() { _ = cmd.Wait(); close(done) }()
	defer func() { cancel(); owner.Close(); _ = cmd.Process.Kill(); <-done }()
	transport := &http.Transport{Proxy: nil}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, Timeout: time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	ticker := time.NewTicker(100 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return failed
		case <-done:
			return failed
		case <-ticker.C:
			req, _ := http.NewRequestWithContext(ctx, http.MethodGet, fmt.Sprintf("http://127.0.0.1:%d/version", port), nil)
			req.Header.Set("Authorization", "Bearer "+secret)
			response, err := client.Do(req)
			if err != nil {
				continue
			}
			response.Body.Close()
			if response.StatusCode != http.StatusOK {
				continue
			}
			_ = os.Remove(file)
			session := &latencySession{ctx: ctx, port: port, secret: secret, target: target}
			result := session.probe(ctx)
			if result.State == "unavailable" {
				return failed
			}
			return result
		}
	}
}
