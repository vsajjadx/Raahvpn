//go:build windows

package main

import (
	"errors"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"unicode/utf16"
	"unsafe"

	"golang.org/x/sys/windows"
)

var (
	user32   = windows.NewLazySystemDLL("user32.dll")
	kernel32 = windows.NewLazySystemDLL("kernel32.dll")
	comdlg32 = windows.NewLazySystemDLL("comdlg32.dll")
	ole32    = windows.NewLazySystemDLL("ole32.dll")
	pickerMu sync.Mutex
)

func acquireSingleInstance() (func(), error) {
	name, _ := windows.UTF16PtrFromString(`Local\RaahVPN`)
	handle, _, callErr := kernel32.NewProc("CreateMutexW").Call(0, 0, uintptr(unsafe.Pointer(name)))
	if handle == 0 {
		return nil, errors.New("instance mutex unavailable")
	}
	closeMutex := func() { _, _, _ = kernel32.NewProc("CloseHandle").Call(handle) }
	if callErr == windows.ERROR_ALREADY_EXISTS {
		closeMutex()
		return nil, errors.New("instance already exists")
	}
	return closeMutex, nil
}

func message(text string, question bool) bool {
	title, _ := windows.UTF16PtrFromString("Raah VPN")
	body, _ := windows.UTF16PtrFromString(text)
	flags := uintptr(0) // Native left-to-right layout for English messages.
	if question {
		flags |= 0x4 | 0x20 | 0x100
	} else {
		flags |= 0x40
	}
	result, _, _ := user32.NewProc("MessageBoxW").Call(0, uintptr(unsafe.Pointer(body)), uintptr(unsafe.Pointer(title)), flags)
	return result == 6 // explicit Yes only
}

func openWebViewInstallerPage() {
	operation, _ := windows.UTF16PtrFromString("open")
	address, _ := windows.UTF16PtrFromString("https://developer.microsoft.com/microsoft-edge/webview2/")
	_, _, _ = windows.NewLazySystemDLL("shell32.dll").NewProc("ShellExecuteW").Call(0, uintptr(unsafe.Pointer(operation)), uintptr(unsafe.Pointer(address)), 0, 0, 1)
}

func openIpMapAttribution() error {
	verb := windows.StringToUTF16Ptr("open")
	page := windows.StringToUTF16Ptr("https://db-ip.com/")
	return windows.ShellExecute(0, verb, page, nil, nil, windows.SW_SHOWNORMAL)
}

func openTimeZoneSettings() error {
	verb := windows.StringToUTF16Ptr("open")
	page := windows.StringToUTF16Ptr("ms-settings:dateandtime")
	return windows.ShellExecute(0, verb, page, nil, nil, windows.SW_SHOWNORMAL)
}

type openFileName struct {
	Size             uint32
	Owner            uintptr
	Instance         uintptr
	Filter           *uint16
	CustomFilter     *uint16
	MaxCustomFilter  uint32
	FilterIndex      uint32
	File             *uint16
	MaxFile          uint32
	FileTitle        *uint16
	MaxFileTitle     uint32
	InitialDir       *uint16
	Title            *uint16
	Flags            uint32
	FileOffset       uint16
	FileExtension    uint16
	DefaultExtension *uint16
	CustomData       uintptr
	Hook             uintptr
	TemplateName     *uint16
	Reserved         uintptr
	ReservedCount    uint32
	FlagsEx          uint32
}

func pickExecutable(owner uintptr) (*string, error) {
	file, err := pickFile(owner, "Select an application (.exe)", "Windows applications (*.exe)\x00*.exe\x00\x00")
	if err == nil && file != nil && !strings.EqualFold(filepath.Ext(*file), ".exe") {
		return nil, errors.New("invalid executable")
	}
	return file, err
}

func pickQRImage(owner uintptr) (*string, error) {
	return pickFile(owner, "Choose QR image", "Image files\x00*.png;*.jpg;*.jpeg;*.webp;*.bmp;*.gif;*.avif;*.ico\x00All files (*.*)\x00*.*\x00\x00")
}

func pickFile(owner uintptr, titleText, filterText string) (*string, error) {
	return fileDialog(owner, titleText, filterText, "")
}

func pickProfileFile(owner uintptr, backupOnly bool) (*string, error) {
	if backupOnly {
		return pickFile(owner, "Import Raah backup", "ZIP files (*.zip)\x00*.zip\x00\x00")
	}
	return pickFile(owner, "Import backup or configuration", "Profiles and backups\x00*.zip;*.json;*.conf;*.ovpn;*.wg;*.txt;*.uri;*.vpn\x00All files (*.*)\x00*.*\x00\x00")
}

func pickShareDestination(owner uintptr, fileName string) (*string, error) {
	if fileName == backupFileName {
		return fileDialog(owner, "Export Raah backup", "ZIP files (*.zip)\x00*.zip\x00\x00", fileName)
	}
	return fileDialog(owner, "Save Raah share file", "JSON files (*.json)\x00*.json\x00\x00", fileName)
}

func fileDialog(owner uintptr, titleText, filterText, fileName string) (*string, error) {
	if !pickerMu.TryLock() {
		return nil, errors.New("picker already open")
	}
	defer pickerMu.Unlock()
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	initialized, _, _ := ole32.NewProc("CoInitializeEx").Call(0, 2)
	if int32(initialized) >= 0 {
		defer ole32.NewProc("CoUninitialize").Call()
	}
	file := make([]uint16, 32768)
	filter := utf16.Encode([]rune(filterText))
	title, _ := windows.UTF16PtrFromString(titleText)
	options := openFileName{
		Owner: owner, Filter: &filter[0], FilterIndex: 1, File: &file[0], MaxFile: uint32(len(file)), Title: title,
		Flags: 0x00080000 | 0x00001000 | 0x00000800 | 0x00000008, // Explorer, file/path exist, don't change CWD
	}
	function := "GetOpenFileNameW"
	if fileName != "" {
		copy(file, utf16.Encode([]rune(fileName)))
		function = "GetSaveFileNameW"
		options.Flags = 0x00080000 | 0x00000800 | 0x00000008 | 0x00000002 // Explorer, path exists, don't change CWD, confirm overwrite
		options.DefaultExtension, _ = windows.UTF16PtrFromString(strings.TrimPrefix(filepath.Ext(fileName), "."))
	}
	options.Size = uint32(unsafe.Sizeof(options))
	result, _, _ := comdlg32.NewProc(function).Call(uintptr(unsafe.Pointer(&options)))
	if result == 0 {
		code, _, _ := comdlg32.NewProc("CommDlgExtendedError").Call()
		if code != 0 {
			return nil, errors.New("file dialog failed")
		}
		return nil, nil
	}
	value := windows.UTF16ToString(file)
	if !filepath.IsAbs(value) {
		return nil, errors.New("invalid file path")
	}
	return &value, nil
}

type basicLimitInformation struct {
	PerProcessUserTimeLimit int64
	PerJobUserTimeLimit     int64
	LimitFlags              uint32
	MinimumWorkingSetSize   uintptr
	MaximumWorkingSetSize   uintptr
	ActiveProcessLimit      uint32
	Affinity                uintptr
	PriorityClass           uint32
	SchedulingClass         uint32
}

type ioCounters struct{ ReadOperationCount, WriteOperationCount, OtherOperationCount, ReadTransferCount, WriteTransferCount, OtherTransferCount uint64 }

type extendedLimitInformation struct {
	Basic                 basicLimitInformation
	IO                    ioCounters
	ProcessMemoryLimit    uintptr
	JobMemoryLimit        uintptr
	PeakProcessMemoryUsed uintptr
	PeakJobMemoryUsed     uintptr
}

func attachChildJob(pid int) (func(), error) {
	job, _, _ := kernel32.NewProc("CreateJobObjectW").Call(0, 0)
	if job == 0 {
		return nil, errors.New("process job unavailable")
	}
	closeHandle := kernel32.NewProc("CloseHandle")
	var once sync.Once
	closeJob := func() { once.Do(func() { _, _, _ = closeHandle.Call(job) }) }
	limits := extendedLimitInformation{}
	limits.Basic.LimitFlags = 0x2000 // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
	ok, _, _ := kernel32.NewProc("SetInformationJobObject").Call(job, 9, uintptr(unsafe.Pointer(&limits)), unsafe.Sizeof(limits))
	if ok == 0 {
		closeJob()
		return nil, errors.New("process job setup failed")
	}
	process, _, _ := kernel32.NewProc("OpenProcess").Call(0x100|0x1, 0, uintptr(pid))
	if process == 0 {
		closeJob()
		return nil, errors.New("process handle unavailable")
	}
	defer closeHandle.Call(process)
	ok, _, _ = kernel32.NewProc("AssignProcessToJobObject").Call(job, process)
	if ok == 0 {
		closeJob()
		return nil, errors.New("process job attach failed")
	}
	return closeJob, nil
}
