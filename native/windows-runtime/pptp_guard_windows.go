//go:build windows

package main

import (
	"encoding/binary"
	"errors"
	"fmt"
	"net/netip"
	"runtime"
	"unsafe"

	"dev.raah/windows-runtime/internal/wfp"
	"golang.org/x/sys/windows"
)

var (
	pptpPacketInV4     = windows.GUID{Data1: 0xc86fd1bf, Data2: 0x21cd, Data3: 0x497e, Data4: [8]byte{0xa0, 0xbb, 0x17, 0x42, 0x5c, 0x88, 0x5c, 0x58}}
	pptpPacketInV6     = windows.GUID{Data1: 0xf52032cb, Data2: 0x991c, Data3: 0x46e7, Data4: [8]byte{0x97, 0x1d, 0x26, 0x01, 0x45, 0x9a, 0x91, 0xca}}
	pptpPacketOutV4    = windows.GUID{Data1: 0x1e5c9fae, Data2: 0x8a84, Data3: 0x4135, Data4: [8]byte{0xa3, 0x31, 0x95, 0x0b, 0x54, 0x22, 0x9e, 0xcd}}
	pptpPacketOutV6    = windows.GUID{Data1: 0xa3b3ab6b, Data2: 0x3564, Data3: 0x488c, Data4: [8]byte{0x91, 0x17, 0xf3, 0x4e, 0x82, 0x14, 0x27, 0x63}}
	pptpTransportInV4  = windows.GUID{Data1: 0x5926dfc8, Data2: 0xe3cf, Data3: 0x4426, Data4: [8]byte{0xa2, 0x83, 0xdc, 0x39, 0x3f, 0x5d, 0x0f, 0x9d}}
	pptpTransportOutV4 = windows.GUID{Data1: 0x09e61aea, Data2: 0xd214, Data3: 0x46e2, Data4: [8]byte{0x9b, 0x21, 0xb2, 0x6b, 0x0b, 0x2f, 0x28, 0xc8}}
	pptpInterfaceIndex = windows.GUID{Data1: 0x667fd755, Data2: 0xd695, Data3: 0x434a, Data4: [8]byte{0x8a, 0xf5, 0xd3, 0x83, 0x5a, 0x12, 0x59, 0xbc}}
	pptpSublayer       = ownedGUID("pptp-session")
)

type pptpGuard struct {
	handle uintptr
}

func openPPTPGuard() (*pptpGuard, error) {
	session := wfp.FWPM_SESSION0{
		DisplayData:          display("Raah PPTP", "Temporary full-tunnel packet filters"),
		Flags:                1, // FWPM_SESSION_FLAG_DYNAMIC.
		TxnWaitTimeoutInMSec: 3000,
	}
	var handle uintptr
	err := wfp.Call("FwpmEngineOpen0", 0, 10, 0, uintptr(unsafe.Pointer(&session)), uintptr(unsafe.Pointer(&handle)))
	if err != nil {
		return nil, err
	}
	return &pptpGuard{handle: handle}, nil
}

func (guard *pptpGuard) close() {
	wfp.Close(guard.handle)
}

func (guard *pptpGuard) install(peer netip.Addr, commit bool) error {
	if err := wfp.Begin(guard.handle); err != nil {
		return err
	}
	defer wfp.Abort(guard.handle)
	if err := wfp.AddSublayer(guard.handle, &wfp.FWPM_SUBLAYER0{
		SubLayerKey: pptpSublayer,
		DisplayData: display("Raah PPTP", "Temporary full-tunnel packet filters"),
		Weight:      0xffff,
	}); err != nil {
		return err
	}
	addressBytes := peer.As4()
	remote := numberCondition(wfp.FWPM_CONDITION_IP_REMOTE_ADDRESS, wfp.FWP_UINT32, uintptr(binary.BigEndian.Uint32(addressBytes[:])))
	loopback := wfp.FWPM_FILTER_CONDITION0{
		FieldKey:       wfp.ConditionFlags,
		MatchType:      wfp.FWP_MATCH_FLAGS_ALL_SET,
		ConditionValue: wfp.FWP_CONDITION_VALUE0{Type: wfp.FWP_UINT32, Value: 1},
	}
	for _, layer := range []windows.GUID{pptpPacketInV4, pptpPacketOutV4, pptpPacketInV6, pptpPacketOutV6, pptpTransportInV4, pptpTransportOutV4} {
		if err := guard.add(layer, 0, false, nil); err != nil {
			return err
		}
		if err := guard.add(layer, 15, true, []wfp.FWPM_FILTER_CONDITION0{loopback}); err != nil {
			return err
		}
	}
	for _, layer := range []windows.GUID{pptpPacketInV4, pptpPacketOutV4} {
		if err := guard.add(layer, 13, true, []wfp.FWPM_FILTER_CONDITION0{remote}); err != nil {
			return err
		}
	}
	tcp := numberCondition(wfp.FWPM_CONDITION_IP_PROTOCOL, wfp.FWP_UINT8, 6)
	gre := numberCondition(wfp.FWPM_CONDITION_IP_PROTOCOL, wfp.FWP_UINT8, 47)
	port := numberCondition(wfp.FWPM_CONDITION_IP_REMOTE_PORT, wfp.FWP_UINT16, 1723)
	for _, layer := range []windows.GUID{pptpTransportInV4, pptpTransportOutV4} {
		if err := guard.add(layer, 13, true, []wfp.FWPM_FILTER_CONDITION0{remote, gre}); err != nil {
			return err
		}
		if err := guard.add(layer, 13, true, []wfp.FWPM_FILTER_CONDITION0{remote, tcp, port}); err != nil {
			return err
		}
	}
	if commit {
		return wfp.Commit(guard.handle)
	}
	// Validate the projected rule shape in the same aborted transaction.
	return guard.addTunnel(1, 1)
}

func (guard *pptpGuard) permitTunnel(index uint32, luid uint64) error {
	if index == 0 || luid == 0 {
		return errors.New("The Windows PPTP interface is unavailable.")
	}
	if err := wfp.Begin(guard.handle); err != nil {
		return err
	}
	defer wfp.Abort(guard.handle)
	if err := guard.addTunnel(index, luid); err != nil {
		return err
	}
	return wfp.Commit(guard.handle)
}

func (guard *pptpGuard) addTunnel(index uint32, luid uint64) error {
	var pin runtime.Pinner
	pin.Pin(&luid)
	defer pin.Unpin()
	packetCondition := numberCondition(pptpInterfaceIndex, wfp.FWP_UINT32, uintptr(index))
	luidCondition := func() wfp.FWPM_FILTER_CONDITION0 {
		return numberCondition(wfp.ConditionLocalInterface, wfp.FWP_UINT64, uintptr(unsafe.Pointer(&luid)))
	}
	for _, layer := range []windows.GUID{pptpPacketInV4, pptpPacketOutV4, pptpTransportInV4, pptpTransportOutV4} {
		if err := guard.add(layer, 14, true, []wfp.FWPM_FILTER_CONDITION0{packetCondition, luidCondition()}); err != nil {
			return err
		}
	}
	return nil
}

func (guard *pptpGuard) add(layer windows.GUID, weight uint8, permit bool, conditions []wfp.FWPM_FILTER_CONDITION0) error {
	filter := wfp.FWPM_FILTER0{
		DisplayData: display("Raah PPTP", "Temporary full-tunnel packet filter"),
		LayerKey:    layer,
		SubLayerKey: pptpSublayer,
		Weight:      wfp.FWP_VALUE0{Type: wfp.FWP_UINT8, Value: uintptr(weight)},
		Action:      wfp.FWPM_ACTION0{Type: wfp.FWP_ACTION_BLOCK},
	}
	if permit {
		filter.Action.Type = wfp.FWP_ACTION_PERMIT
	} else {
		filter.Flags = 0x8 // FWPM_FILTER_FLAG_CLEAR_ACTION_RIGHT.
	}
	if len(conditions) != 0 {
		filter.NumFilterConditions = uint32(len(conditions))
		filter.FilterCondition = &conditions[0]
	}
	if err := wfp.AddFilter(guard.handle, &filter); err != nil {
		return fmt.Errorf("PPTP filter layer %s, weight %d: %w", layer.String(), weight, err)
	}
	return nil
}
