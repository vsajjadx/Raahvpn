//go:build windows

package main

import (
	"unsafe"

	"dev.raah/windows-runtime/internal/wfp"
)

// Session rules are owned by the runtime, independently of the core's lifetime
// and the user's persistent WFP setting.
type sessionProtection struct {
	handle uintptr
	rules  protectionRules
	luid   uint64
}

func openSessionProtection() (*sessionProtection, error) {
	session := wfp.FWPM_SESSION0{
		DisplayData:          display("Raah tunnel", "Temporary full-tunnel protection"),
		Flags:                1, // FWPM_SESSION_FLAG_DYNAMIC.
		TxnWaitTimeoutInMSec: 3000,
	}
	var handle uintptr
	if err := wfp.Call("FwpmEngineOpen0", 0, 10, 0, uintptr(unsafe.Pointer(&session)), uintptr(unsafe.Pointer(&handle))); err != nil {
		return nil, err
	}
	return &sessionProtection{handle: handle, rules: protectionRules{sublayer: ownedGUID("tunnel-session")}}, nil
}

func (p *sessionProtection) install(corePath string, luid uint64) error {
	if err := wfp.AddSublayer(p.handle, &wfp.FWPM_SUBLAYER0{
		SubLayerKey: p.rules.sublayer,
		DisplayData: display("Raah tunnel", "Temporary full-tunnel protection"),
		Weight:      0xfffe,
	}); err != nil {
		return err
	}
	return p.rules.install(p.handle, corePath, luid)
}

func (p *sessionProtection) setTunnel(luid uint64) error {
	if p.luid == luid {
		return nil
	}
	if err := wfp.Begin(p.handle); err != nil {
		return err
	}
	defer wfp.Abort(p.handle)
	for _, layer := range aleProtectionLayers {
		if p.luid != 0 {
			id := p.rules.key("tunnel" + layer.suffix)
			if err := ignoreMissing(wfp.DeleteFilter(p.handle, &id)); err != nil {
				return err
			}
		}
		if luid != 0 {
			if err := p.rules.addTunnel(p.handle, layer.suffix, layer.key, &luid); err != nil {
				return err
			}
		}
	}
	if err := wfp.Commit(p.handle); err != nil {
		return err
	}
	p.luid = luid
	return nil
}

func (p *sessionProtection) close() error {
	return wfp.Call("FwpmEngineClose0", p.handle)
}

func startSessionProtection(corePath string) (*sessionProtection, error) {
	p, err := openSessionProtection()
	if err != nil {
		return nil, err
	}
	if err = wfp.Begin(p.handle); err == nil {
		err = p.install(corePath, 0)
		if err == nil {
			err = wfp.Commit(p.handle)
		}
	}
	if err != nil {
		_ = p.close()
		return nil, err
	}
	return p, nil
}
