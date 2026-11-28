//go:build windows

package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"

	"golang.org/x/sys/windows"
)

type rpcRequest struct {
	ID     json.RawMessage `json:"id"`
	Method string          `json:"method"`
	Args   json.RawMessage `json:"args"`
}
type rpcError struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}
type rpcResponse struct {
	ID     json.RawMessage `json:"id"`
	Result any             `json:"result"`
	Error  *rpcError       `json:"error,omitempty"`
}

func main() {
	executable, err := os.Executable()
	if err != nil {
		fmt.Fprintln(os.Stderr, "Cannot locate runtime executable")
		os.Exit(1)
	}
	core := filepath.Join(filepath.Dir(executable), "core", "sing-box.exe")
	protection := NewProtection(core)
	if len(os.Args) == 3 && os.Args[1] == "protection" && os.Args[2] == "off" {
		if err := protection.Set(false); err != nil {
			fmt.Fprintln(os.Stderr, "Could not remove Raah protection; run as Administrator.")
			os.Exit(1)
		}
		fmt.Println("Raah protection disabled. Other firewall policies were not changed.")
		return
	}
	if len(os.Args) != 2 || os.Args[1] != "serve" {
		fmt.Fprintln(os.Stderr, "Usage: raah-runtime.exe serve | raah-runtime.exe protection off")
		os.Exit(2)
	}
	// The WFP provider is machine-wide. Keep one runtime owner across Flutter,
	// WebView hosts and Windows sessions. The recovery CLI above bypasses this.
	mutexName, _ := windows.UTF16PtrFromString(`Global\RaahVPN.NativeRuntime`)
	instance, mutexErr := windows.CreateMutex(nil, false, mutexName)
	if mutexErr != nil || instance == 0 {
		if instance != 0 {
			_ = windows.CloseHandle(instance)
		}
		fmt.Fprintln(os.Stderr, "Raah native runtime is already running or unavailable.")
		os.Exit(1)
	}
	defer windows.CloseHandle(instance)
	engine := NewEngine(core, protection.Enabled)
	defer engine.Close()
	var writerMu sync.Mutex
	writer := json.NewEncoder(os.Stdout)
	emit := func(value any) { writerMu.Lock(); defer writerMu.Unlock(); _ = writer.Encode(value) }
	engine.OnStatus = func(status Status) {
		if status.State == "connected" || status.State == "disconnected" || status.State == "error" {
			if err := protection.TunnelChanged(status.State == "connected"); err != nil {
				status.State = "error"
				status.Message = "Could not update tunnel protection. The connection is stopping."
			}
		}
		emit(map[string]any{"event": "status", "data": status})
	}
	var transitionMu sync.Mutex
	dispatch := func(req rpcRequest) (any, error) {
		args := req.Args
		if len(args) == 0 || string(args) == "null" {
			args = json.RawMessage(`{}`)
		}
		switch req.Method {
		case "capabilities":
			value := engine.Capabilities()
			value["windowsNative"] = true
			return value, nil
		case "status":
			status := engine.Status()
			if status.State == "connected" && protection.Failure() != "" {
				return Status{State: "error", Message: protection.Failure()}, nil
			}
			return status, nil
		case "connect", "replaceActive":
			var value ConnectArgs
			if json.Unmarshal(args, &value) != nil {
				return nil, errors.New("Invalid connection parameters.")
			}
			if len(value.Config) == 0 || len(value.Config) > 2*1024*1024 {
				return nil, errors.New("Invalid configuration size.")
			}
			transitionMu.Lock()
			defer transitionMu.Unlock()
			state := engine.Status().State
			if protection.Enabled() && state != "connected" && state != "connecting" && state != "disconnecting" {
				if err := protection.TunnelChanged(false); err != nil {
					return nil, errors.New("Could not prepare network protection. Check its status in Settings.")
				}
			}
			start := engine.Connect
			if req.Method == "replaceActive" {
				start = engine.Replace
			}
			status, err := start(context.Background(), value)
			if status.State == "connected" && protection.Failure() != "" {
				stopped, _, _ := engine.stop(true)
				stopped.State = "error"
				stopped.Message = "Could not confirm tunnel protection. The connection stopped."
				return stopped, nil
			}
			if err != nil && (status.TrafficBlocked || req.Method == "replaceActive") {
				status.State = "error"
				status.Message = err.Error()
				return status, nil
			}
			return status, err
		case "probeLatency":
			var value LatencyArgs
			if json.Unmarshal(args, &value) != nil {
				return nil, errors.New("Invalid latency parameters.")
			}
			return engine.ProbeLatency(context.Background(), value), nil
		case "disconnect":
			status, err := engine.Disconnect()
			if status.TrafficBlocked {
				return status, nil
			}
			return status, err
		case "listApps":
			return []any{}, nil
		case "secureRead":
			var value struct {
				Key string `json:"key"`
			}
			if json.Unmarshal(args, &value) != nil {
				return nil, errors.New("Invalid storage key.")
			}
			return secureRead(value.Key)
		case "secureWrite":
			var value struct {
				Key   string  `json:"key"`
				Value *string `json:"value"`
			}
			if json.Unmarshal(args, &value) != nil {
				return nil, errors.New("Invalid storage data.")
			}
			return nil, secureWrite(value.Key, value.Value)
		case "protectionStatus":
			return protection.Status()
		case "setProtection":
			var value struct {
				Enabled *bool `json:"enabled"`
			}
			if json.Unmarshal(args, &value) != nil || value.Enabled == nil {
				return nil, errors.New("Invalid network protection state.")
			}
			if *value.Enabled {
				transitionMu.Lock()
				defer transitionMu.Unlock()
				state := engine.Status().State
				if state != "disconnected" && state != "error" {
					return nil, errors.New("Disconnect before turning on persistent network protection.")
				}
			}
			if err := protection.Set(*value.Enabled); err != nil {
				return nil, err
			}
			return protection.Status()
		default:
			return nil, errors.New("Unsupported command.")
		}
	}
	var workers sync.WaitGroup
	semaphore := make(chan struct{}, 32)
	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 65536), 32*1024*1024)
	for scanner.Scan() {
		var req rpcRequest
		if json.Unmarshal(scanner.Bytes(), &req) != nil || len(req.ID) == 0 || req.Method == "" {
			emit(rpcResponse{ID: json.RawMessage(`null`), Error: &rpcError{Code: "INVALID_REQUEST", Message: "Invalid request."}})
			continue
		}
		semaphore <- struct{}{}
		workers.Add(1)
		go func(req rpcRequest) {
			defer workers.Done()
			defer func() { <-semaphore }()
			defer func() {
				if recover() != nil {
					emit(rpcResponse{ID: req.ID, Error: &rpcError{Code: "RUNTIME_ERROR", Message: "The command could not be completed."}})
				}
			}()
			result, err := dispatch(req)
			response := rpcResponse{ID: req.ID, Result: result}
			if err != nil {
				response.Error = &rpcError{Code: "RUNTIME_ERROR", Message: err.Error()}
			}
			emit(response)
		}(req)
	}
	engine.Close()
	workers.Wait()
}
