package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"sync"
	"testing"
	"time"
)

func TestRPCFixture(t *testing.T) {
	if os.Getenv("RAAH_RPC_FIXTURE") != "1" {
		return
	}
	var output sync.Mutex
	scanner := bufio.NewScanner(os.Stdin)
	for scanner.Scan() {
		var request struct {
			ID     uint64 `json:"id"`
			Method string `json:"method"`
		}
		if json.Unmarshal(scanner.Bytes(), &request) != nil {
			os.Exit(2)
		}
		if request.Method == "crash" {
			os.Exit(9)
		}
		go func(id uint64, method string) {
			if method == "slow" {
				time.Sleep(150 * time.Millisecond)
			}
			output.Lock()
			defer output.Unlock()
			fmt.Fprintln(os.Stdout, `{"event":"status","data":{"state":"disconnected"}}`)
			_ = json.NewEncoder(os.Stdout).Encode(map[string]any{"id": id, "result": map[string]any{"method": method}})
		}(request.ID, request.Method)
	}
	os.Exit(0)
}

func fixtureBackend(t *testing.T) *processBackend {
	t.Helper()
	command := exec.Command(os.Args[0], "-test.run=^TestRPCFixture$")
	command.Env = append(os.Environ(), "RAAH_RPC_FIXTURE=1")
	backend, err := startProcessBackend(command, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = backend.Close() })
	return backend
}

func TestBackendMultiplexesOutOfOrderReplies(t *testing.T) {
	backend := fixtureBackend(t)
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	slow := make(chan string, 1)
	go func() {
		data, err := backend.Call(ctx, "slow", json.RawMessage(`{}`))
		if err != nil {
			slow <- "error"
		} else {
			slow <- string(data)
		}
	}()
	data, err := backend.Call(ctx, "disconnect", json.RawMessage(`{}`))
	if err != nil || string(data) != `{"method":"disconnect"}` {
		t.Fatalf("wrong fast reply: %s %v", data, err)
	}
	if value := <-slow; value != `{"method":"slow"}` {
		t.Fatalf("wrong slow reply: %s", value)
	}
}

func TestBackendReportsUnexpectedHelperExit(t *testing.T) {
	backend := fixtureBackend(t)
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	_, err := backend.Call(ctx, "crash", json.RawMessage(`{}`))
	if err == nil || err.Code != "RUNTIME_UNAVAILABLE" {
		t.Fatalf("helper exit reported as success: %v", err)
	}
}
