//go:build windows

package wfp

import (
	"golang.org/x/sys/windows"
	"runtime"
	"syscall"
	"unsafe"
)

var library = windows.NewLazySystemDLL("fwpuclnt.dll")

//go:uintptrescapes
func Call(name string, args ...uintptr) error {
	result, _, _ := library.NewProc(name).Call(args...)
	if result != 0 {
		return syscall.Errno(result)
	}
	return nil
}

func Open() (uintptr, error) {
	var handle uintptr
	err := Call("FwpmEngineOpen0", 0, 10, 0, 0, uintptr(unsafe.Pointer(&handle)))
	return handle, err
}
func Close(handle uintptr)        { _ = Call("FwpmEngineClose0", handle) }
func Begin(handle uintptr) error  { return Call("FwpmTransactionBegin0", handle, 0) }
func Commit(handle uintptr) error { return Call("FwpmTransactionCommit0", handle) }
func Abort(handle uintptr)        { _ = Call("FwpmTransactionAbort0", handle) }
func Free(value unsafe.Pointer)   { library.NewProc("FwpmFreeMemory0").Call(uintptr(value)) }

type Provider struct {
	Key          windows.GUID
	DisplayData  FWPM_DISPLAY_DATA0
	Flags        uint32
	ProviderData FWP_BYTE_BLOB
	ServiceName  *uint16
}

func AddProvider(handle uintptr, p *Provider) error {
	err := Call("FwpmProviderAdd0", handle, uintptr(unsafe.Pointer(p)), 0)
	runtime.KeepAlive(p)
	return err
}
func AddSublayer(handle uintptr, p *FWPM_SUBLAYER0) error {
	err := Call("FwpmSubLayerAdd0", handle, uintptr(unsafe.Pointer(p)), 0)
	runtime.KeepAlive(p)
	return err
}
func AddFilter(handle uintptr, p *FWPM_FILTER0) error {
	var id uint64
	err := Call("FwpmFilterAdd0", handle, uintptr(unsafe.Pointer(p)), 0, uintptr(unsafe.Pointer(&id)))
	runtime.KeepAlive(p)
	return err
}
func DeleteFilter(handle uintptr, id *windows.GUID) error {
	return Call("FwpmFilterDeleteByKey0", handle, uintptr(unsafe.Pointer(id)))
}
func DeleteSublayer(handle uintptr, id *windows.GUID) error {
	return Call("FwpmSubLayerDeleteByKey0", handle, uintptr(unsafe.Pointer(id)))
}
func DeleteProvider(handle uintptr, id *windows.GUID) error {
	return Call("FwpmProviderDeleteByKey0", handle, uintptr(unsafe.Pointer(id)))
}
func HasFilter(handle uintptr, id *windows.GUID) (bool, error) {
	var filter *FWPM_FILTER0
	err := Call("FwpmFilterGetByKey0", handle, uintptr(unsafe.Pointer(id)), uintptr(unsafe.Pointer(&filter)))
	if filter != nil {
		defer Free(unsafe.Pointer(&filter))
	}
	if err == syscall.Errno(0x80320003) {
		return false, nil
	}
	return err == nil, err
}
func AppID(path string) (*FWP_BYTE_BLOB, error) {
	str, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return nil, err
	}
	var value *FWP_BYTE_BLOB
	err = Call("FwpmGetAppIdFromFileName0", uintptr(unsafe.Pointer(str)), uintptr(unsafe.Pointer(&value)))
	runtime.KeepAlive(str)
	return value, err
}

var ConditionFlags = windows.GUID{Data1: 0x632ce23b, Data2: 0x5167, Data3: 0x435c, Data4: [8]byte{0x86, 0xd7, 0xe9, 0x03, 0x68, 0x4a, 0xa8, 0x0c}}
var ConditionLocalInterface = windows.GUID{Data1: 0x4cd62a49, Data2: 0x59c3, Data3: 0x4969, Data4: [8]byte{0xb7, 0xf3, 0xbd, 0xa5, 0xd3, 0x28, 0x90, 0xa4}}

var LayerReceiveV4 = windows.GUID{Data1: 0xe1cd9fe7, Data2: 0xf4b5, Data3: 0x4273, Data4: [8]byte{0x96, 0xc0, 0x59, 0x2e, 0x48, 0x7b, 0x86, 0x50}}
var LayerReceiveV6 = windows.GUID{Data1: 0xa3b42c97, Data2: 0x9f04, Data3: 0x4672, Data4: [8]byte{0xb8, 0x7e, 0xce, 0xe9, 0xc4, 0x83, 0x25, 0x7f}}

type IPv6Mask struct {
	Address [16]byte
	Prefix  uint8
}

// The helper targets Windows x64. These fail compilation if Go's representation
// deviates from the Windows SDK ABI used by Fwpm*0.
var _ [200 - unsafe.Sizeof(FWPM_FILTER0{})]byte
var _ [unsafe.Sizeof(FWPM_FILTER0{}) - 200]byte
var _ [72 - unsafe.Sizeof(FWPM_SUBLAYER0{})]byte
var _ [unsafe.Sizeof(FWPM_SUBLAYER0{}) - 72]byte
var _ [64 - unsafe.Sizeof(Provider{})]byte
var _ [unsafe.Sizeof(Provider{}) - 64]byte
var _ [40 - unsafe.Sizeof(FWPM_FILTER_CONDITION0{})]byte
var _ [unsafe.Sizeof(FWPM_FILTER_CONDITION0{}) - 40]byte
