//go:build windows

package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"syscall"
	"time"
)

const engineVersion = "1.14.4"

type Engine struct {
	mu            sync.Mutex
	eventMu       sync.Mutex
	stopMu        sync.Mutex
	core          string
	protection    func() bool
	current       Status
	generation    uint64
	process       *exec.Cmd
	job           *processJob
	cancel        context.CancelFunc
	directory     string
	done          chan struct{}
	startDone     chan struct{}
	sessionGuard  *sessionProtection
	appsMode      string
	directBypass  bool
	closed        bool
	stopping      bool
	latency       *latencySession
	pptp          *pptpSession
	pptpProbe     sync.Once
	pptpSupported bool
	OnStatus      func(Status)
}

func NewEngine(corePath string, protection func() bool) *Engine {
	return &Engine{core: corePath, protection: protection, current: Status{State: "disconnected"}, appsMode: "all"}
}
func (e *Engine) Status() Status { e.mu.Lock(); defer e.mu.Unlock(); return e.current }
func (e *Engine) ProtectionCompatible() bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	return (e.pptp == nil && e.appsMode == "all" && !e.directBypass) || e.current.State == "disconnected" || e.current.State == "error"
}
func (e *Engine) Capabilities() map[string]any {
	capabilities := e.coreCapabilities()
	e.pptpProbe.Do(func() { e.pptpSupported = checkPPTPSupport() })
	capabilities["supportsPptp"] = e.pptpSupported
	return capabilities
}

func (e *Engine) coreCapabilities() map[string]any {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, e.core, "version")
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	output, err := cmd.Output()
	if err != nil {
		message := engineOperationFailure("Could not inspect the VPN engine", err)
		var exited *exec.ExitError
		if errors.As(err, &exited) {
			message = engineFailure(string(exited.Stderr), exited.ExitCode())
		}
		return map[string]any{"available": false, "windowsNative": true, "message": message}
	}
	if !regexp.MustCompile(`(?m)^sing-box version 1\.14\.4\s*$`).Match(output) {
		return map[string]any{"available": false, "windowsNative": true, "message": "Compatible sing-box 1.14.4 engine not found in the core folder."}
	}
	return map[string]any{"available": true, "version": engineVersion, "windowsNative": true, "supportsKillSwitch": true}
}
func (e *Engine) publish(generation uint64, status Status) bool {
	// Keep callback/WFP updates ordered with status commits.
	e.eventMu.Lock()
	defer e.eventMu.Unlock()
	e.mu.Lock()
	owned := e.process != nil || (e.pptp != nil && e.pptp.ctx.Err() == nil)
	if e.generation != generation || (e.closed && status.State != "disconnecting" && status.State != "disconnected") ||
		(status.State == "connected" && !connectionReady(e.current.State, owned, e.done)) {
		e.mu.Unlock()
		return false
	}
	if e.sessionGuard != nil && (status.State == "error" || status.State == "disconnected") {
		status.TrafficBlocked = true
		// A failed core must not leave an allowance for its former interface.
		_ = e.sessionGuard.setTunnel(0)
	}
	e.current = status
	callback := e.OnStatus
	e.mu.Unlock()
	if callback != nil {
		callback(status)
	}
	return true
}
func (e *Engine) fail(g uint64, message string) error {
	e.publish(g, Status{State: "error", Message: message})
	return errors.New(message)
}
func (e *Engine) Connect(ctx context.Context, args ConnectArgs) (Status, error) {
	return e.connect(ctx, args, false)
}

func (e *Engine) Replace(ctx context.Context, args ConnectArgs) (Status, error) {
	return e.connect(ctx, args, true)
}

func (e *Engine) connect(ctx context.Context, args ConnectArgs, replacing bool) (Status, error) {
	if args.AppsMode == "" {
		args.AppsMode = "all"
	}
	if args.AppsMode != "all" && args.AppsMode != "include" && args.AppsMode != "exclude" {
		return e.Status(), errors.New("Invalid routing mode.")
	}
	if len(args.Config) > 2*1024*1024 {
		return e.Status(), errors.New("The configuration is too large.")
	}
	var config map[string]any
	if json.Unmarshal([]byte(args.Config), &config) != nil || config == nil {
		return e.Status(), errors.New("Invalid JSON configuration.")
	}
	protected := e.protection != nil && e.protection()
	settings, pptp, err := parsePPTPConfig(config, args.AppsMode, args.Packages, protected)
	var hasDirectRoutes, useSessionGuard bool
	if pptp {
		if err != nil {
			return e.Status(), err
		}
	} else {
		if protected && args.AppsMode != "all" {
			return e.Status(), errors.New("Select All apps to use persistent network protection.")
		}
		inbound := managedTunInbound(config)
		if inbound == nil {
			return e.Status(), errors.New("Invalid Raah-managed tunnel configuration.")
		}
		if unsafeEngineConfig(config) {
			return e.Status(), errors.New("Configurations cannot run external executables.")
		}
		hasDirectRoutes = directRouting(config)
		if protected && hasDirectRoutes {
			return e.Status(), errors.New("Use a full tunnel without direct routes for persistent network protection.")
		}
		useSessionGuard = inbound["strict_route"] == true && args.AppsMode == "all" && !hasDirectRoutes
	}
	var replacementGeneration *uint64
	e.mu.Lock()
	status := e.current
	pptpTransition := (replacing && (e.pptp != nil || (pptp && status.State == "connected"))) ||
		(pptp && e.sessionGuard != nil)
	e.mu.Unlock()
	if pptpTransition {
		return status, errors.New("Disconnect before switching to or from Windows PPTP.")
	}
	if replacing {
		status, generation, err := e.stop(true)
		if err != nil {
			return status, err
		}
		replacementGeneration = &generation
	}
	if pptp {
		return e.connectPPTP(ctx, settings, replacementGeneration)
	}
	e.mu.Lock()
	if replacementGeneration != nil && e.generation != *replacementGeneration {
		e.mu.Unlock()
		return e.Status(), context.Canceled
	}
	if e.closed || e.stopping || e.pptp != nil || e.process != nil || e.current.State == "connecting" || e.current.State == "connected" || e.current.State == "disconnecting" {
		e.mu.Unlock()
		return e.Status(), errors.New("The engine is busy with another operation.")
	}
	if useSessionGuard {
		if e.sessionGuard == nil {
			e.sessionGuard, err = startSessionProtection(e.core)
		} else {
			err = e.sessionGuard.setTunnel(0)
		}
		if err != nil {
			status := Status{
				State:          "error",
				Message:        "Could not apply Windows traffic protection. Check Windows Filtering Platform and run Raah as administrator.",
				TrafficBlocked: e.sessionGuard != nil,
			}
			e.mu.Unlock()
			return status, errors.New(status.Message)
		}
	} else if err := e.releaseSessionGuard(); err != nil {
		status := e.current
		e.mu.Unlock()
		return status, err
	}
	e.generation++
	g := e.generation
	lifecycle, cancel := context.WithCancel(context.Background())
	e.cancel = cancel
	startDone := make(chan struct{})
	e.startDone = startDone
	e.appsMode = args.AppsMode
	e.directBypass = hasDirectRoutes
	e.mu.Unlock()
	defer close(startDone)
	stopContext := context.AfterFunc(ctx, cancel)
	defer stopContext()
	if !e.publish(g, Status{State: "connecting", Message: "Starting the tunnel…"}) {
		return e.Status(), context.Canceled
	}
	succeeded := false
	var directory string
	var cmd *exec.Cmd
	var owner *processJob
	var processDone chan struct{}
	defer func() {
		if !succeeded {
			cancel()
			owner.Close()
			if cmd != nil && cmd.Process != nil {
				_ = cmd.Process.Kill()
			}
			if processDone != nil {
				<-processDone
			}
			if directory != "" {
				_ = os.RemoveAll(directory)
			}
		}
	}()
	fail := func(message string) (Status, error) { err := e.fail(g, message); return e.Status(), err }
	if caps := e.coreCapabilities(); caps["available"] != true {
		message, _ := caps["message"].(string)
		if message == "" {
			message = "A compatible VPN engine is unavailable."
		}
		return fail(message)
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return fail("The local control port is unavailable.")
	}
	port := listener.Addr().(*net.TCPAddr).Port
	listener.Close()
	secretBytes := make([]byte, 32)
	if _, err = rand.Read(secretBytes); err != nil {
		return fail("Could not generate the local control key.")
	}
	secret := hex.EncodeToString(secretBytes)
	experimental, ok := config["experimental"].(map[string]any)
	if !ok {
		experimental = map[string]any{}
	}
	experimental["clash_api"] = map[string]any{"external_controller": fmt.Sprintf("127.0.0.1:%d", port), "secret": secret}
	config["experimental"] = experimental
	base, err := os.UserCacheDir()
	if err != nil {
		return fail("The private app folder is unavailable.")
	}
	base = filepath.Join(base, "Raah", "runtime")
	if err = privateDirectory(base); err != nil {
		return fail("Could not secure the engine working folder.")
	}
	directory, err = os.MkdirTemp(base, "tunnel-")
	if err != nil {
		return fail("Could not create the engine working folder.")
	}
	if err = privateDirectory(directory); err != nil {
		return fail("Could not secure the engine working folder.")
	}
	data, err := json.Marshal(config)
	if err != nil {
		return fail("Could not generate the engine configuration.")
	}
	configFile := filepath.Join(directory, "config.json")
	if err = os.WriteFile(configFile, data, 0600); err != nil {
		return fail("Could not write the private configuration.")
	}
	checkCtx, checkCancel := context.WithTimeout(lifecycle, 20*time.Second)
	check := exec.CommandContext(checkCtx, e.core, "check", "-c", configFile)
	check.Dir = directory
	check.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	var checkOutput engineOutput
	check.Stdout = &checkOutput
	check.Stderr = &checkOutput
	err = check.Run()
	checkCancel()
	if err != nil {
		if lifecycle.Err() != nil {
			return fail("The connection was canceled.")
		}
		if check.ProcessState == nil {
			return fail(engineOperationFailure("Could not run the configuration check", err))
		}
		code := -1
		if check.ProcessState != nil {
			code = check.ProcessState.ExitCode()
		}
		return fail("Configuration check failed. " + engineFailure(checkOutput.String(), code))
	}
	if lifecycle.Err() != nil {
		return fail("The connection was canceled.")
	}
	cmd = exec.CommandContext(lifecycle, e.core, "run", "-c", configFile)
	cmd.Dir = directory
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	var output engineOutput
	cmd.Stdout = &output
	cmd.Stderr = &output
	if err = cmd.Start(); err != nil {
		return fail(engineOperationFailure("Could not start the VPN engine", err))
	}
	owner, err = newProcessJob(cmd.Process.Pid)
	if err != nil {
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
		return fail(engineOperationFailure("Could not securely manage the VPN engine process", err))
	}
	done := make(chan struct{})
	e.mu.Lock()
	if e.generation != g || e.closed || lifecycle.Err() != nil {
		e.mu.Unlock()
		owner.Close()
		_ = cmd.Wait()
		return e.Status(), context.Canceled
	}
	e.process = cmd
	e.job = owner
	e.directory = directory
	e.done = done
	processDone = done
	e.latency = &latencySession{ctx: lifecycle, port: port, secret: secret, target: latencyTarget(config)}
	e.mu.Unlock()
	go func() {
		_ = cmd.Wait()
		close(done)
		cancel()
		owner.Close()
		_ = os.RemoveAll(directory)
		e.mu.Lock()
		active := e.generation == g && !e.closed
		if active {
			e.process = nil
			e.job = nil
			e.directory = ""
			e.cancel = nil
			e.done = nil
			e.latency = nil
		}
		e.mu.Unlock()
		if active {
			e.publish(g, Status{State: "error", Message: engineFailure(output.String(), cmd.ProcessState.ExitCode())})
		}
	}()
	transport := &http.Transport{Proxy: nil}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, Timeout: 1500 * time.Millisecond}
	startupDeadline := time.NewTimer(30 * time.Second)
	defer startupDeadline.Stop()
	ticker := time.NewTicker(150 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case <-lifecycle.Done():
			select {
			case <-done:
				return fail(engineFailure(output.String(), cmd.ProcessState.ExitCode()))
			default:
				return fail("The connection was canceled.")
			}
		case <-done:
			return fail(engineFailure(output.String(), cmd.ProcessState.ExitCode()))
		case <-startupDeadline.C:
			return fail("The tunnel took too long to start.")
		case <-ticker.C:
			request, _ := http.NewRequestWithContext(lifecycle, http.MethodGet, fmt.Sprintf("http://127.0.0.1:%d/version", port), nil)
			request.Header.Set("Authorization", "Bearer "+secret)
			response, requestErr := client.Do(request)
			if requestErr != nil {
				continue
			}
			body, readErr := io.ReadAll(io.LimitReader(response.Body, 8192))
			response.Body.Close()
			var version map[string]any
			if readErr != nil || response.StatusCode != 200 || json.Unmarshal(body, &version) != nil {
				continue
			}
			if v, _ := version["version"].(string); !strings.Contains(v, engineVersion) {
				continue
			}
			if useSessionGuard {
				luid, err := tunnelLUID("Raah")
				if err != nil || luid == 0 {
					return fail("The managed Windows tunnel adapter is unavailable.")
				}
				e.mu.Lock()
				if e.generation != g || e.closed {
					e.mu.Unlock()
					return e.Status(), context.Canceled
				}
				err = e.sessionGuard.setTunnel(luid)
				e.mu.Unlock()
				if err != nil {
					return fail("Could not authorize the protected Windows tunnel adapter.")
				}
			}
			_ = os.Remove(configFile)
			status := Status{State: "connected", StartedAt: time.Now().UnixMilli()}
			if !e.publish(g, status) {
				select {
				case <-done:
					return fail(engineFailure(output.String(), cmd.ProcessState.ExitCode()))
				default:
				}
				return e.Status(), context.Canceled
			}
			succeeded = true
			return status, nil
		}
	}
}

// Call with e.mu held.
func (e *Engine) releaseSessionGuard() error {
	if e.sessionGuard != nil {
		if err := e.sessionGuard.close(); err != nil {
			return errors.New("Could not release Windows traffic protection. Close Raah to restore network access.")
		}
		e.sessionGuard = nil
	}
	return nil
}

func (e *Engine) Disconnect() (Status, error) {
	status, _, err := e.stop(false)
	return status, err
}

func (e *Engine) stop(keepGuard bool) (Status, uint64, error) {
	e.stopMu.Lock()
	defer e.stopMu.Unlock()
	e.mu.Lock()
	e.stopping = true
	defer func() {
		e.mu.Lock()
		e.stopping = false
		e.mu.Unlock()
	}()
	if session := e.pptp; session != nil {
		g := e.generation
		e.mu.Unlock()
		session.cancel()
		select {
		case <-session.done:
			return e.Status(), g, nil
		case <-time.After(10 * time.Second):
			return e.Status(), g, errors.New("Windows is still disconnecting PPTP. Traffic remains protected while it stops.")
		}
	}
	e.generation++
	g := e.generation
	cancel, cmd, job, directory, done, startDone := e.cancel, e.process, e.job, e.directory, e.done, e.startDone
	if e.sessionGuard != nil {
		// Revoke the tunnel exception before starting teardown. A transaction
		// failure leaves the same LUID scoped to the still-owned adapter.
		_ = e.sessionGuard.setTunnel(0)
	}
	e.mu.Unlock()
	e.publish(g, Status{State: "disconnecting", Message: "Stopping the tunnel…"})
	if cancel != nil {
		cancel()
	}
	job.Close()
	if cmd != nil && cmd.Process != nil {
		_ = cmd.Process.Kill()
	}
	timeout := time.NewTimer(5 * time.Second)
	defer timeout.Stop()
	for _, pending := range []chan struct{}{startDone, done} {
		if pending != nil {
			select {
			case <-pending:
			case <-timeout.C:
				err := e.fail(g, "Could not confirm the engine stopped. Check network protection.")
				return e.Status(), g, err
			}
		}
	}
	if directory != "" {
		_ = os.RemoveAll(directory)
	}
	e.mu.Lock()
	e.cancel = nil
	e.process = nil
	e.job = nil
	e.directory = ""
	e.done = nil
	e.startDone = nil
	e.latency = nil
	var releaseErr error
	if !keepGuard {
		releaseErr = e.releaseSessionGuard()
	}
	e.mu.Unlock()
	if releaseErr != nil {
		e.fail(g, releaseErr.Error())
		return e.Status(), g, releaseErr
	}
	e.publish(g, Status{State: "disconnected"})
	return e.Status(), g, nil
}

func (e *Engine) Close() {
	e.mu.Lock()
	e.closed = true
	session := e.pptp
	e.mu.Unlock()
	if session != nil {
		session.cancel()
		// Keep the dynamic guard alive on normal process shutdown until the
		// RAS handle is gone. The RPC Disconnect has its own timeout.
		<-session.done
		return
	}
	_, _ = e.Disconnect()
}

func (e *Engine) ProbeLatency(ctx context.Context, args LatencyArgs) LatencyResult {
	if !args.Connected {
		if args.Locate {
			return locationUnavailable()
		}
		return e.probeCandidateLatency(ctx, args.Config)
	}
	e.mu.Lock()
	session, generation, pptp := e.latency, e.generation, e.pptp
	active := !e.closed && e.current.State == "connected"
	e.mu.Unlock()
	if !active {
		return args.unavailable()
	}
	if pptp != nil {
		return pptpUnavailable(args.Locate)
	}
	var result LatencyResult
	if args.Locate {
		result = session.locate(ctx)
	} else {
		if args.Quick {
			var cancel context.CancelFunc
			ctx, cancel = context.WithTimeout(ctx, 4*time.Second)
			defer cancel()
		}
		result = session.probe(ctx)
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed || e.generation != generation || e.current.State != "connected" || e.latency != session {
		return args.unavailable()
	}
	return result
}
