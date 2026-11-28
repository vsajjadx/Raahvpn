//go:build windows

package main

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

type pptpSession struct {
	ctx    context.Context
	cancel context.CancelFunc
	done   chan struct{}
}

func installedPPTPDevice() (*rasDevice, error) {
	if !windows.GetCurrentProcessToken().IsElevated() {
		return nil, errors.New("Run Raah as administrator to use Windows PPTP.")
	}
	device, err := findPPTPDevice()
	if err != nil {
		return nil, errors.New("The Windows PPTP miniport is unavailable.")
	}
	return device, nil
}

func checkPPTPSupport() bool {
	if _, err := installedPPTPDevice(); err != nil {
		return false
	}
	peer := netip.AddrFrom4([4]byte{192, 0, 2, 1})
	guard, err := openPPTPGuard()
	if err != nil {
		return false
	}
	defer guard.close()
	if err := guard.install(peer, false); err != nil {
		return false
	}
	entry, err := createPPTPEntry(context.Background(), peer)
	return err == nil && entry.close() == nil
}

func (e *Engine) connectPPTP(ctx context.Context, settings pptpSettings, replacementGeneration *uint64) (Status, error) {
	e.mu.Lock()
	if replacementGeneration != nil && e.generation != *replacementGeneration {
		e.mu.Unlock()
		return e.Status(), context.Canceled
	}
	if e.closed || e.stopping || e.pptp != nil || e.process != nil || e.current.State == "connecting" || e.current.State == "connected" || e.current.State == "disconnecting" {
		e.mu.Unlock()
		return e.Status(), errors.New("The engine is busy with another operation.")
	}
	if err := e.releaseSessionGuard(); err != nil {
		status := e.current
		e.mu.Unlock()
		return status, err
	}
	e.generation++
	generation := e.generation
	lifecycle, cancel := context.WithCancel(context.Background())
	session := &pptpSession{ctx: lifecycle, cancel: cancel, done: make(chan struct{})}
	e.pptp = session
	e.done = session.done
	e.appsMode = "all"
	e.directBypass = false
	e.mu.Unlock()

	started := make(chan error, 1)
	stopRequest := context.AfterFunc(ctx, cancel)
	defer stopRequest()
	go func() {
		e.publish(generation, Status{State: "connecting", Message: "Starting the Windows PPTP tunnel…"})
		var connected bool
		err := runPPTP(lifecycle, settings, func() error {
			if lifecycle.Err() != nil || !e.publish(generation, Status{State: "connected", StartedAt: time.Now().UnixMilli()}) {
				return context.Canceled
			}
			connected = true
			started <- nil
			return nil
		}, func() {
			e.publish(generation, Status{State: "disconnecting", Message: "Stopping the Windows PPTP tunnel…"})
		})
		cancelled := lifecycle.Err() != nil
		cancel()
		final := Status{State: "disconnected"}
		if !cancelled && err != nil {
			final = Status{State: "error", Message: err.Error()}
		}
		e.publish(generation, final)
		e.mu.Lock()
		e.pptp = nil
		e.done = nil
		close(session.done)
		e.mu.Unlock()
		if !connected {
			started <- err
		}
	}()
	err := <-started
	return e.Status(), err
}

func runPPTP(lifecycle context.Context, settings pptpSettings, ready func() error, stopping func()) error {
	_, err := installedPPTPDevice()
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(lifecycle, 40*time.Second)
	defer cancel()

	peer, err := resolvePPTPPeer(ctx, settings.server)
	if err != nil {
		return err
	}
	book, err := createPPTPEntry(ctx, peer)
	if err != nil {
		return err
	}
	defer book.close()
	guard, err := openPPTPGuard()
	if err != nil {
		return errors.New("Could not open Windows PPTP traffic protection.")
	}
	defer guard.close()
	// Never dial alongside Raah's persistent policy. This check runs while
	// the RPC transition lock prevents another command from enabling it.
	count, err := ownedBlockCount(guard.handle)
	if err != nil || count != 0 {
		return errors.New("Turn off persistent network protection before connecting to PPTP.")
	}
	if err := guard.install(peer, true); err != nil {
		return fmt.Errorf("Could not apply Windows PPTP traffic protection (%v).", err)
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	handle, err := book.dial(settings)
	settings = pptpSettings{}
	if handle != 0 {
		defer func() {
			stopping()
			hangUpPPTP(handle)
		}()
	}
	if err != nil {
		return fmt.Errorf("Windows could not dial the PPTP server (%d).", err)
	}
	if handle == 0 {
		return errors.New("Windows did not return a PPTP connection.")
	}

	local, err := waitForPPTP(ctx, handle, peer)
	if err != nil {
		return err
	}
	alias := windows.UTF16ToString(book.name)
	iface, err := waitForPPTPRoute(ctx, local, peer, alias)
	if err != nil {
		return err
	}
	if err := guard.permitTunnel(iface.index, iface.luid); err != nil {
		return fmt.Errorf("Could not protect the Windows PPTP route (%v).", err)
	}
	if err = ready(); err != nil {
		return err
	}
	cancel()

	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-lifecycle.Done():
			return lifecycle.Err()
		case <-ticker.C:
			status, err := pptpRASStatus(handle)
			if err != nil || status.state != rasConnected || status.code != 0 {
				return errors.New("The Windows PPTP connection closed.")
			}
			current, err := findPPTPInterface(local, alias)
			if err != nil || current != iface || !pptpDefaultRoute(iface.index, peer) {
				return errors.New("The Windows PPTP route changed, so the tunnel stopped.")
			}
		}
	}
}

func resolvePPTPPeer(ctx context.Context, server string) (netip.Addr, error) {
	addresses, err := net.DefaultResolver.LookupNetIP(ctx, "ip4", server)
	if err == nil {
		for _, address := range addresses {
			addr := address.Unmap()
			if validPPTPAddress(addr) {
				return addr, nil
			}
		}
	}
	return netip.Addr{}, errors.New("Could not resolve an IPv4 address for the PPTP server.")
}

func waitForPPTP(ctx context.Context, handle uintptr, peer netip.Addr) (netip.Addr, error) {
	ticker := time.NewTicker(125 * time.Millisecond)
	defer ticker.Stop()
	for {
		status, err := pptpRASStatus(handle)
		switch {
		case err != nil:
			return netip.Addr{}, fmt.Errorf("Windows could not read the PPTP connection (%d).", err)
		case status.code != 0:
			return netip.Addr{}, fmt.Errorf("Windows PPTP connection failed (%d).", status.code)
		case status.state == rasDisconnected:
			return netip.Addr{}, errors.New("The PPTP server disconnected before connecting.")
		case status.state == rasConnected:
			return pptpProjectedAddress(handle, peer, status)
		}
		select {
		case <-ctx.Done():
			if ctx.Err() == context.DeadlineExceeded {
				return netip.Addr{}, errors.New("Windows PPTP connection timed out.")
			}
			return netip.Addr{}, ctx.Err()
		case <-ticker.C:
		}
	}
}

func hangUpPPTP(handle uintptr) {
	// RasHangUp is asynchronous. Retain the closed-to-physical-routes policy
	// until the OS releases the handle, including when connection setup fails.
	requested := false
	for {
		if !requested {
			err := callRAS(rasHangUp, handle)
			if err == windows.ERROR_INVALID_HANDLE {
				return
			}
			requested = err == nil
		}
		for range 8 {
			time.Sleep(125 * time.Millisecond)
			_, err := pptpRASStatus(handle)
			if err == windows.ERROR_INVALID_HANDLE {
				return
			}
		}
	}
}

type pptpInterface struct {
	index uint32
	luid  uint64
}

func findPPTPInterface(local netip.Addr, alias string) (pptpInterface, error) {
	luid, err := tunnelLUID(alias)
	if err != nil || luid == 0 {
		return pptpInterface{}, errors.New("The Windows PPTP interface is unavailable.")
	}
	var size uint32 = 15 * 1024
	flags := uint32(windows.GAA_FLAG_SKIP_ANYCAST | windows.GAA_FLAG_SKIP_MULTICAST | windows.GAA_FLAG_SKIP_DNS_SERVER)
	for range 3 {
		if size == 0 || size > 1<<20 {
			break
		}
		data := make([]byte, size)
		adapters := (*windows.IpAdapterAddresses)(unsafe.Pointer(&data[0]))
		err := windows.GetAdaptersAddresses(windows.AF_INET, flags, 0, adapters, &size)
		if err == windows.ERROR_BUFFER_OVERFLOW {
			continue
		}
		if err != nil {
			return pptpInterface{}, err
		}
		var found pptpInterface
		for adapter := adapters; adapter != nil; adapter = adapter.Next {
			if adapter.IfType != windows.IF_TYPE_PPP || adapter.OperStatus != windows.IfOperStatusUp || adapter.IfIndex == 0 || adapter.Luid != luid {
				continue
			}
			for address := adapter.FirstUnicastAddress; address != nil; address = address.Next {
				if ip, ok := netip.AddrFromSlice(address.Address.IP()); ok && ip.Unmap() == local {
					candidate := pptpInterface{index: adapter.IfIndex, luid: adapter.Luid}
					if found.index != 0 && found != candidate {
						return pptpInterface{}, errors.New("Windows returned multiple interfaces for the PPTP address.")
					}
					found = candidate
				}
			}
		}
		if found.index != 0 {
			return found, nil
		}
		break
	}
	return pptpInterface{}, errors.New("The Windows PPTP interface is unavailable.")
}

func waitForPPTPRoute(ctx context.Context, local, peer netip.Addr, alias string) (pptpInterface, error) {
	ticker := time.NewTicker(150 * time.Millisecond)
	defer ticker.Stop()
	for {
		if iface, err := findPPTPInterface(local, alias); err == nil && pptpDefaultRoute(iface.index, peer) {
			return iface, nil
		}
		select {
		case <-ctx.Done():
			if ctx.Err() == context.DeadlineExceeded {
				return pptpInterface{}, errors.New("Windows did not install the full PPTP route.")
			}
			return pptpInterface{}, ctx.Err()
		case <-ticker.C:
		}
	}
}

func pptpDefaultRoute(index uint32, peer netip.Addr) bool {
	// Verify broad coverage and that the outer control connection stays on
	// its original underlay. Packet filters remain authoritative for CIDRs
	// with an existing more-specific direct route and future route changes.
	for _, remote := range [][4]byte{{1, 1, 1, 1}, {8, 8, 8, 8}, {208, 67, 222, 222}, peer.As4()} {
		var best uint32
		useTunnel := remote != peer.As4()
		if windows.GetBestInterfaceEx(&windows.SockaddrInet4{Addr: remote}, &best) != nil ||
			(best == index) != useTunnel {
			return false
		}
	}
	return true
}

func pptpUnavailable(locate bool) LatencyResult {
	if locate {
		return LatencyResult{Kind: "location", State: "unavailable", Message: "Server location is unavailable for Windows PPTP."}
	}
	return LatencyResult{Kind: "https", State: "unavailable", Message: "HTTPS latency is unavailable for Windows PPTP."}
}
