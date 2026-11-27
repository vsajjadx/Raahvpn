package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os/exec"
	"sync"
	"sync/atomic"
	"time"
)

type backendReply struct {
	ID     uint64          `json:"id"`
	Result json.RawMessage `json:"result"`
	Error  *rpcError       `json:"error,omitempty"`
}

type processBackend struct {
	command   *exec.Cmd
	input     io.WriteCloser
	writeMu   sync.Mutex
	mu        sync.Mutex
	pending   map[uint64]chan backendReply
	next      atomic.Uint64
	done      chan struct{}
	closeOnce sync.Once
	jobClose  func()
}

func startProcessBackend(command *exec.Cmd, attach func(int) (func(), error)) (*processBackend, error) {
	input, err := command.StdinPipe()
	if err != nil {
		return nil, err
	}
	output, err := command.StdoutPipe()
	if err != nil {
		_ = input.Close()
		return nil, err
	}
	// The helper must never write protocol output through stderr; suppress raw
	// engine messages so credentials and URLs do not become host logs.
	command.Stderr = io.Discard
	if err = command.Start(); err != nil {
		_ = input.Close()
		_ = output.Close()
		return nil, err
	}
	b := &processBackend{command: command, input: input, pending: make(map[uint64]chan backendReply), done: make(chan struct{})}
	if attach != nil {
		b.jobClose, err = attach(command.Process.Pid)
		if err != nil {
			_ = command.Process.Kill()
			_ = command.Wait()
			_ = input.Close()
			return nil, err
		}
	}
	go func() {
		scanner := bufio.NewScanner(output)
		scanner.Buffer(make([]byte, 64*1024), 32<<20)
		for scanner.Scan() {
			var reply backendReply
			if json.Unmarshal(scanner.Bytes(), &reply) != nil {
				continue
			}
			b.mu.Lock()
			target := b.pending[reply.ID]
			b.mu.Unlock()
			if target != nil {
				select {
				case target <- reply:
				default:
				}
			}
		}
		_ = command.Wait()
		b.closeOnce.Do(func() { close(b.done) })
	}()
	return b, nil
}

func (b *processBackend) Call(ctx context.Context, method string, args json.RawMessage) (json.RawMessage, *rpcError) {
	id := b.next.Add(1)
	target := make(chan backendReply, 1)
	b.mu.Lock()
	b.pending[id] = target
	b.mu.Unlock()
	defer func() { b.mu.Lock(); delete(b.pending, id); b.mu.Unlock() }()
	request := struct {
		ID     uint64          `json:"id"`
		Method string          `json:"method"`
		Args   json.RawMessage `json:"args"`
	}{id, method, args}
	data, err := json.Marshal(request)
	if err != nil {
		return nil, &rpcError{"INVALID_INPUT", "The request could not be encoded."}
	}
	b.writeMu.Lock()
	_, err = b.input.Write(append(data, '\n'))
	b.writeMu.Unlock()
	if err != nil {
		return nil, &rpcError{"RUNTIME_UNAVAILABLE", "The native VPN runtime is unavailable."}
	}
	select {
	case reply := <-target:
		return reply.Result, reply.Error
	case <-b.done:
		return nil, &rpcError{"RUNTIME_UNAVAILABLE", "The native VPN runtime has stopped."}
	case <-ctx.Done():
		return nil, &rpcError{"TIMEOUT", "The native VPN runtime did not respond in time."}
	}
}

func (b *processBackend) Close() error {
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	_, _ = b.Call(ctx, "disconnect", json.RawMessage(`{}`))
	_ = b.input.Close()
	if b.jobClose != nil {
		b.jobClose()
	}
	if b.command.Process != nil {
		_ = b.command.Process.Kill()
	}
	select {
	case <-b.done:
		return nil
	case <-time.After(3 * time.Second):
		return errors.New("runtime did not terminate")
	}
}
