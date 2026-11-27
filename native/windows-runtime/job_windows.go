//go:build windows

package main

import (
	"errors"
	"fmt"
	"sync"
	"syscall"
	"unsafe"
)

var jobKernel = syscall.NewLazyDLL("kernel32.dll")
var createJobProc = jobKernel.NewProc("CreateJobObjectW")
var setJobProc = jobKernel.NewProc("SetInformationJobObject")
var assignJobProc = jobKernel.NewProc("AssignProcessToJobObject")

type processJob struct {
	mu     sync.Mutex
	handle syscall.Handle
}

func newProcessJob(pid int) (*processJob, error) {
	handle, _, callErr := createJobProc.Call(0, 0)
	if handle == 0 {
		return nil, jobCallError("cannot create process owner", callErr)
	}
	j := &processJob{handle: syscall.Handle(handle)}
	var limits [18]uint64 // JOBOBJECT_EXTENDED_LIMIT_INFORMATION, x64, 144 bytes.
	*(*uint32)(unsafe.Pointer(uintptr(unsafe.Pointer(&limits[0])) + 16)) = 0x2000
	ok, _, callErr := setJobProc.Call(handle, 9, uintptr(unsafe.Pointer(&limits[0])), 144)
	if ok == 0 {
		j.Close()
		return nil, jobCallError("cannot set process ownership", callErr)
	}
	process, err := syscall.OpenProcess(0x0100|0x0001, false, uint32(pid))
	if err != nil {
		j.Close()
		return nil, fmt.Errorf("cannot open child process: %w", err)
	}
	defer syscall.CloseHandle(process)
	ok, _, callErr = assignJobProc.Call(handle, uintptr(process))
	if ok == 0 {
		j.Close()
		return nil, jobCallError("cannot own child process", callErr)
	}
	return j, nil
}
func (j *processJob) Close() {
	if j == nil {
		return
	}
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.handle != 0 {
		syscall.CloseHandle(j.handle)
		j.handle = 0
	}
}

func jobCallError(operation string, err error) error {
	if err == nil || err == syscall.Errno(0) {
		return errors.New(operation)
	}
	return fmt.Errorf("%s: %w", operation, err)
}
