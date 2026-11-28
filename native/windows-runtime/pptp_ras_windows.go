//go:build windows

package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"net/netip"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

const (
	rasConnected    = 0x2000
	rasDisconnected = 0x2001
	rasSmallBuffer  = 603

	pptpDisableDialUI = 0x40 | 0x80 | 0x100
)

var (
	rasDLL               = windows.NewLazySystemDLL("rasapi32.dll")
	rasEnumDevices       = rasDLL.NewProc("RasEnumDevicesW")
	rasSetEntry          = rasDLL.NewProc("RasSetEntryPropertiesW")
	rasGetEntry          = rasDLL.NewProc("RasGetEntryPropertiesW")
	rasValidateName      = rasDLL.NewProc("RasValidateEntryNameW")
	rasDeleteEntry       = rasDLL.NewProc("RasDeleteEntryW")
	rasDial              = rasDLL.NewProc("RasDialW")
	rasGetConnectStatus  = rasDLL.NewProc("RasGetConnectStatusW")
	rasGetProjectionInfo = rasDLL.NewProc("RasGetProjectionInfoEx")
	rasHangUp            = rasDLL.NewProc("RasHangUpW")
	rasDialNotifier      = windows.NewCallback(func(h uintptr, message, state, code, extendedCode uint32) uintptr { return 0 })
)

// ras.h uses four-byte packing, including for pointer-sized fields. Fields
// unused by Raah are represented by reserved space with the SDK layout.
type rasDialParams struct {
	size               uint32
	entry              [257]uint16
	phone, callback    [129]uint16
	username, password [257]uint16
	domain             [16]uint16
	subentry           uint32
	callbackID         [2]uint32
	ifIndex            uint32
	encPassword        [2]uint32
}

type rasDialExtensions struct {
	size, options uint32
	reserved      [52]byte
}

type rasDevice struct {
	size       uint32
	deviceType [17]uint16
	deviceName [129]uint16
}

type rasConnectStatus struct {
	size, state, code       uint32
	deviceType              [17]uint16
	deviceName, phoneNumber [129]uint16
	local, remote           rasTunnelEndpoint
	substate                uint32
}

type rasTunnelEndpoint struct {
	addressType uint32
	address     [16]byte
}

type rasProjection struct {
	version, projectionType, ipv4Error                                       uint32
	ipv4Address, ipv4ServerAddress                                           [4]byte
	ipv4Options, ipv4ServerOptions, ipv6Error                                uint32
	ipv6Interface, ipv6ServerInterface                                       [8]byte
	bundled, multilink, clientAuthProtocol, clientAuthData                   uint32
	serverAuthProtocol, serverAuthData, clientEapType, serverEapType         uint32
	lcpOptions, lcpServerOptions                                             uint32
	ccpError, ccpAlgorithm, ccpServerAlgorithm, ccpOptions, ccpServerOptions uint32
}

var (
	_ [2120 - unsafe.Sizeof(rasDialParams{})]byte
	_ [unsafe.Sizeof(rasDialParams{}) - 2120]byte
	_ [608 - unsafe.Sizeof(rasConnectStatus{})]byte
	_ [unsafe.Sizeof(rasConnectStatus{}) - 608]byte
	_ [108 - unsafe.Sizeof(rasProjection{})]byte
	_ [unsafe.Sizeof(rasProjection{}) - 108]byte
	_ [60 - unsafe.Sizeof(rasDialExtensions{})]byte
	_ [unsafe.Sizeof(rasDialExtensions{}) - 60]byte
)

//go:uintptrescapes
func callRAS(proc *windows.LazyProc, args ...uintptr) error {
	result, _, _ := proc.Call(args...)
	if result != 0 {
		return syscall.Errno(result)
	}
	return nil
}

func findPPTPDevice() (*rasDevice, error) {
	for _, proc := range []*windows.LazyProc{rasEnumDevices, rasGetEntry, rasValidateName, rasDeleteEntry, rasDial, rasGetConnectStatus, rasGetProjectionInfo, rasHangUp} {
		if err := proc.Find(); err != nil {
			return nil, err
		}
	}
	unavailable := errors.New("The Windows PPTP miniport is unavailable.")
	var size, count uint32
	if err := callRAS(rasEnumDevices, 0, uintptr(unsafe.Pointer(&size)), uintptr(unsafe.Pointer(&count))); err != syscall.Errno(rasSmallBuffer) {
		return nil, unavailable
	}
	deviceSize := uint32(unsafe.Sizeof(rasDevice{}))
	if size == 0 || size%deviceSize != 0 || size > 1<<20 {
		return nil, unavailable
	}
	devices := make([]rasDevice, size/deviceSize)
	devices[0].size = deviceSize
	if err := callRAS(rasEnumDevices, uintptr(unsafe.Pointer(&devices[0])), uintptr(unsafe.Pointer(&size)), uintptr(unsafe.Pointer(&count))); err != nil {
		return nil, err
	}
	if count > uint32(len(devices)) {
		return nil, unavailable
	}
	for _, device := range devices[:count] {
		if strings.EqualFold(windows.UTF16ToString(device.deviceType[:]), "vpn") &&
			strings.HasSuffix(strings.ToUpper(windows.UTF16ToString(device.deviceName[:])), "(PPTP)") {
			return &device, nil
		}
	}
	return nil, unavailable
}

type pptpEntry struct {
	name []uint16
}

func createPPTPEntry(ctx context.Context, peer netip.Addr) (*pptpEntry, error) {
	var randomID [16]byte
	if _, err := rand.Read(randomID[:]); err != nil {
		return nil, errors.New("Could not generate a owned PPTP entry name.")
	}
	name := "Raah-PPTP-" + hex.EncodeToString(randomID[:])
	owner := &pptpEntry{name: pptpUTF16(name)}
	if err := callRAS(rasValidateName, 0, uintptr(unsafe.Pointer(&owner.name[0]))); err != nil {
		return nil, fmt.Errorf("Windows could not validate the owned PPTP entry name (%d).", err)
	}
	cleanup := true
	defer func() {
		if cleanup {
			_ = owner.close()
		}
	}()

	if !validPPTPAddress(peer) {
		return nil, errors.New("The Windows PPTP peer must be an IPv4 address.")
	}
	system, err := windows.GetSystemDirectory()
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	powershell := filepath.Join(system, "WindowsPowerShell", "v1.0", "powershell.exe")
	// Only a generated hex label and a validated numeric IPv4 are inserted.
	// Credentials and the original hostname never enter a command line.
	script := fmt.Sprintf(`$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSHOME 'Modules\VpnClient\VpnClient.psd1')
VpnClient\Add-VpnConnection -Name '%[1]s' -ServerAddress '%[2]s' -TunnelType Pptp -EncryptionLevel Maximum -AuthenticationMethod MSChapv2 -Force
$profile = VpnClient\Get-VpnConnection -Name '%[1]s'
if ($profile.ServerAddress -ne '%[2]s' -or $profile.TunnelType -ne 'Pptp' -or $profile.EncryptionLevel -ne 'Maximum' -or ($profile.AuthenticationMethod -join ',') -ne 'MSChapv2' -or $profile.SplitTunneling -or $profile.RememberCredential -or $profile.UseWinlogonCredential -or $profile.AllUserConnection) { throw 'Windows PPTP profile settings did not match' }`, name, peer.String())
	cmd := exec.CommandContext(ctx, powershell, "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", script)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: windows.CREATE_NO_WINDOW}
	if _, err := cmd.Output(); err != nil {
		return nil, fmt.Errorf("Could not create and verify the Windows PPTP profile: %w", err)
	}

	cleanup = false
	return owner, nil
}

func (entry *pptpEntry) close() error {
	return callRAS(rasDeleteEntry, 0, uintptr(unsafe.Pointer(&entry.name[0])))
}

func (entry *pptpEntry) dial(settings pptpSettings) (uintptr, error) {
	var handle uintptr
	params := rasDialParams{size: uint32(unsafe.Sizeof(rasDialParams{}))}
	domain, username := pptpAccount(settings.username)
	copy(params.entry[:], entry.name)
	copy(params.domain[:], pptpUTF16(domain))
	copy(params.username[:], pptpUTF16(username))
	password := pptpUTF16(settings.password)
	copy(params.password[:], password)
	clear(password)
	defer clear(params.password[:])
	extensions := rasDialExtensions{
		size:    uint32(unsafe.Sizeof(rasDialExtensions{})),
		options: pptpDisableDialUI,
	}
	err := callRAS(rasDial, uintptr(unsafe.Pointer(&extensions)), 0, uintptr(unsafe.Pointer(&params)), 1, rasDialNotifier, uintptr(unsafe.Pointer(&handle)))
	return handle, err
}

func pptpUTF16(value string) []uint16 {
	encoded, _ := windows.UTF16FromString(value)
	return encoded
}

func pptpRASStatus(handle uintptr) (rasConnectStatus, error) {
	status := rasConnectStatus{size: uint32(unsafe.Sizeof(rasConnectStatus{}))}
	err := callRAS(rasGetConnectStatus, handle, uintptr(unsafe.Pointer(&status)))
	return status, err
}

func pptpProjectedAddress(handle uintptr, peer netip.Addr, status rasConnectStatus) (netip.Addr, error) {
	if status.remote.addressType != 1 || [4]byte(status.remote.address[:4]) != peer.As4() {
		return netip.Addr{}, errors.New("Windows connected to an unexpected PPTP endpoint.")
	}
	projection := rasProjection{version: 4}
	size := uint32(unsafe.Sizeof(projection))
	err := callRAS(rasGetProjectionInfo, handle, uintptr(unsafe.Pointer(&projection)), uintptr(unsafe.Pointer(&size)))
	if err != nil || projection.projectionType != 1 || projection.ipv4Error != 0 {
		return netip.Addr{}, errors.New("Windows could not verify the PPTP IPv4 connection.")
	}
	const chap, msCHAPv2, mppe128 = 0xc223, 0x81, 0x40
	if projection.clientAuthProtocol != chap || projection.clientAuthData != msCHAPv2 ||
		projection.ccpError != 0 || projection.ccpOptions&mppe128 == 0 || projection.ccpServerOptions&mppe128 == 0 {
		return netip.Addr{}, errors.New("The PPTP server did not negotiate MS-CHAPv2 and 128-bit MPPE.")
	}
	ip := netip.AddrFrom4(projection.ipv4Address)
	if !validPPTPAddress(ip) || ip == peer {
		return netip.Addr{}, errors.New("Windows did not assign a usable PPTP address.")
	}
	return ip, nil
}
