//go:build windows

package main

import (
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"fmt"
	"path/filepath"
	"runtime"
	"sync"
	"sync/atomic"
	"syscall"
	"unsafe"

	"dev.raah/windows-runtime/internal/wfp"
	"golang.org/x/sys/windows"
)

// Every object has a stable, application-owned key. Recovery never enumerates
// or removes rules belonging to Windows, other VPNs, or another provider.
func ownedGUID(label string) windows.GUID {
	sum := sha256.Sum256([]byte("dev.raah.vpn.persistent-protection.v1/" + label))
	return windows.GUID{Data1: binary.LittleEndian.Uint32(sum[:4]), Data2: binary.LittleEndian.Uint16(sum[4:6]), Data3: binary.LittleEndian.Uint16(sum[6:8]), Data4: [8]byte(sum[8:16])}
}

var providerID = ownedGUID("provider")
var sublayerID = ownedGUID("sublayer")

var dhcpV6Link = wfp.FWP_BYTE_ARRAY16{ByteArray16: [16]byte{0xff, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 2}}
var dhcpV6Site = wfp.FWP_BYTE_ARRAY16{ByteArray16: [16]byte{0xff, 0x05, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 3}}
var linkLocalV6 = wfp.IPv6Mask{Address: [16]byte{0xfe, 0x80}, Prefix: 10}
var multicastLocalV6 = wfp.IPv6Mask{Address: [16]byte{0xff, 0x02}, Prefix: 16}
var unspecifiedV6 = wfp.FWP_BYTE_ARRAY16{}
var allRoutersV6 = wfp.FWP_BYTE_ARRAY16{ByteArray16: [16]byte{0xff, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2}}

type Protection struct {
	mu        sync.Mutex
	corePath  string
	enabled   atomic.Bool
	lastError string
}

func NewProtection(corePath string) *Protection {
	p := &Protection{corePath: corePath}
	_, _ = p.Status()
	return p
}
func (p *Protection) Enabled() bool { _, _ = p.Status(); return p.enabled.Load() }

func (p *Protection) Failure() string { p.mu.Lock(); defer p.mu.Unlock(); return p.lastError }

func (p *Protection) Status() (map[string]any, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	h, err := wfp.Open()
	if err != nil {
		return map[string]any{"supported": false, "statusAvailable": false, "enabled": p.enabled.Load(), "mode": "wfp", "message": "Could not access Windows Filtering Platform. Run the app as administrator."}, nil
	}
	defer wfp.Close(h)
	count, readErr := ownedBlockCount(h)
	if readErr != nil {
		return nil, errors.New("Could not read Windows Filtering Platform protection status.")
	}
	enabled, anyInstalled := count == 4, count > 0
	// Keep the engine guard conservative for an incomplete installed policy.
	p.enabled.Store(anyInstalled)
	message := "Persistent network protection is off."
	if enabled {
		message = "Persistent network protection stays on after the app closes. It requires full tunneling and blocks incoming connections on physical networks."
	}
	if anyInstalled && !enabled {
		message = "The protection rules are incomplete. Turn protection off and back on."
	}
	if p.lastError != "" {
		message = p.lastError
	}
	return map[string]any{"supported": true, "statusAvailable": true, "enabled": enabled, "mode": "wfp", "message": message}, nil
}

func (p *Protection) Set(enabled bool) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if err := p.install(enabled, false, false); err != nil {
		return errors.New("Could not update network protection. Previous rules were kept.")
	}
	p.enabled.Store(enabled)
	p.lastError = ""
	return nil
}

func (p *Protection) TunnelChanged(connected bool) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if err := optionalProtectionRefresh(p.enabled.Load(), func() error {
		return p.install(true, true, connected)
	}); err != nil {
		p.lastError = "Could not update tunnel protection. Previous rules were kept."
		return errors.New(p.lastError)
	}
	p.lastError = ""
	return nil
}

func ownedBlockCount(h uintptr) (int, error) {
	count := 0
	for _, label := range []string{"block-out-v4", "block-out-v6", "block-in-v4", "block-in-v6"} {
		id := ownedGUID(label)
		exists, err := wfp.HasFilter(h, &id)
		if err != nil {
			return 0, err
		}
		if exists {
			count++
		}
	}
	return count, nil
}

func tunnelLUID(name string) (uint64, error) {
	alias, err := windows.UTF16PtrFromString(name)
	if err != nil {
		return 0, err
	}
	var luid uint64
	result, _, _ := windows.NewLazySystemDLL("iphlpapi.dll").NewProc("ConvertInterfaceAliasToLuid").Call(uintptr(unsafe.Pointer(alias)), uintptr(unsafe.Pointer(&luid)))
	if result != 0 {
		return 0, syscall.Errno(result)
	}
	return luid, nil
}

func display(name, description string) wfp.FWPM_DISPLAY_DATA0 {
	n, _ := windows.UTF16PtrFromString(name)
	d, _ := windows.UTF16PtrFromString(description)
	return wfp.FWPM_DISPLAY_DATA0{Name: n, Description: d}
}

func ignoreMissing(err error) error {
	if err == nil {
		return nil
	}
	for _, code := range []uintptr{0x80320003, 0x80320005, 0x80320007, 0x80320008} {
		if err == syscall.Errno(code) {
			return nil
		}
	}
	return err
}
func ignoreExists(err error) error {
	if err == syscall.Errno(0x80320009) {
		return nil
	}
	return err
}

func ownedRuleLabels() []string {
	labels := []string{"dhcp-v4", "dhcp-v6", "dhcp-v6-link", "dhcp-v6-site", "ndp-133", "ndp-135", "ndp-136"}
	// Remove our earlier development-key schema as well, never a foreign key.
	for _, family := range []string{"v4", "v6"} {
		for _, name := range []string{"loopback", "engine", "tunnel", "block"} {
			labels = append(labels, name+"-"+family)
		}
	}
	for _, rule := range fullTunnelPolicy(true) {
		labels = append(labels, rule.Name)
	}
	return labels
}

// Apply every direction/family together. A failed install aborts the entire
// transaction so it cannot leave a half-installed policy or a permit-only gap.
func (p *Protection) install(enabled bool, refreshOnly bool, connected bool) error {
	var luid uint64
	h, err := wfp.Open()
	if err != nil {
		return err
	}
	defer wfp.Close(h)
	if err = wfp.Begin(h); err != nil {
		return err
	}
	committed := false
	defer func() {
		if !committed {
			wfp.Abort(h)
		}
	}()
	// Begin acquired BFE's write transaction before this query. Recovery in
	// another process is therefore ordered either before or after this refresh.
	if refreshOnly {
		count, readErr := ownedBlockCount(h)
		if readErr != nil {
			return readErr
		}
		active, replace, decisionErr := implicitProtectionRefresh(count)
		p.enabled.Store(active)
		if decisionErr != nil {
			return decisionErr
		}
		if !replace {
			if err = wfp.Commit(h); err != nil {
				return err
			}
			committed = true
			return nil
		}
	}
	if enabled && connected {
		var lookupErr error
		luid, lookupErr = tunnelLUID("Raah")
		if lookupErr != nil || luid == 0 {
			return errors.New("managed tunnel identifier is unavailable")
		}
	}
	for _, label := range ownedRuleLabels() {
		id := ownedGUID(label)
		if err = ignoreMissing(wfp.DeleteFilter(h, &id)); err != nil {
			return err
		}
	}
	if !enabled {
		if err = ignoreMissing(wfp.DeleteSublayer(h, &sublayerID)); err != nil {
			return err
		}
		if err = ignoreMissing(wfp.DeleteProvider(h, &providerID)); err != nil {
			return err
		}
	} else {
		if err = ignoreExists(wfp.AddProvider(h, &wfp.Provider{Key: providerID, DisplayData: display("Raah VPN protection", "Persistent full-tunnel ALE protection; raah-runtime.exe protection off restores access"), Flags: 1})); err != nil {
			return err
		}
		if err = ignoreExists(wfp.AddSublayer(h, &wfp.FWPM_SUBLAYER0{SubLayerKey: sublayerID, DisplayData: display("Raah VPN protection", "Application-owned inbound and outbound ALE rules"), Flags: 1, ProviderKey: &providerID, Weight: 0xfffe})); err != nil {
			return err
		}
		rules := protectionRules{sublayer: sublayerID, provider: &providerID}
		if err = rules.install(h, p.corePath, luid); err != nil {
			return err
		}
	}
	if err = wfp.Commit(h); err != nil {
		return err
	}
	committed = true
	return nil
}

var aleProtectionLayers = []struct {
	suffix string
	key    windows.GUID
}{
	{"-out-v4", wfp.FWPM_LAYER_ALE_AUTH_CONNECT_V4},
	{"-out-v6", wfp.FWPM_LAYER_ALE_AUTH_CONNECT_V6},
	{"-in-v4", wfp.LayerReceiveV4},
	{"-in-v6", wfp.LayerReceiveV6},
}

type protectionRules struct {
	sublayer windows.GUID
	provider *windows.GUID
}

func (rules protectionRules) key(label string) windows.GUID {
	if rules.provider == nil {
		return ownedGUID("session-" + label)
	}
	return ownedGUID(label)
}

func (rules protectionRules) install(h uintptr, corePath string, luid uint64) error {
	appID, appErr := wfp.AppID(corePath)
	if appErr != nil {
		return appErr
	}
	defer wfp.Free(unsafe.Pointer(&appID))
	system, systemErr := windows.GetSystemDirectory()
	if systemErr != nil {
		return systemErr
	}
	dhcpID, dhcpErr := wfp.AppID(filepath.Join(system, "svchost.exe"))
	if dhcpErr != nil {
		return dhcpErr
	}
	defer wfp.Free(unsafe.Pointer(&dhcpID))
	var err error
	for _, ruleLayer := range aleProtectionLayers {
		suffix, layer := ruleLayer.suffix, ruleLayer.key
		if err = rules.add(h, "loopback"+suffix, layer, 15, true, []wfp.FWPM_FILTER_CONDITION0{{FieldKey: wfp.ConditionFlags, MatchType: wfp.FWP_MATCH_FLAGS_ALL_SET, ConditionValue: wfp.FWP_CONDITION_VALUE0{Type: wfp.FWP_UINT32, Value: 1}}}); err != nil {
			return err
		}
		if err = rules.add(h, "engine"+suffix, layer, 14, true, []wfp.FWPM_FILTER_CONDITION0{applicationCondition(appID)}); err != nil {
			return err
		}
		if luid != 0 {
			if err = rules.addTunnel(h, suffix, layer, &luid); err != nil {
				return err
			}
		}
		if err = rules.add(h, "block"+suffix, layer, 0, false, nil); err != nil {
			return err
		}
	}
	ports := func(local, remote uintptr) []wfp.FWPM_FILTER_CONDITION0 {
		return []wfp.FWPM_FILTER_CONDITION0{numberCondition(wfp.FWPM_CONDITION_IP_PROTOCOL, wfp.FWP_UINT8, 17), numberCondition(wfp.FWPM_CONDITION_IP_LOCAL_PORT, wfp.FWP_UINT16, local), numberCondition(wfp.FWPM_CONDITION_IP_REMOTE_PORT, wfp.FWP_UINT16, remote), applicationCondition(dhcpID)}
	}
	dhcp4out := append(ports(68, 67), numberCondition(wfp.FWPM_CONDITION_IP_REMOTE_ADDRESS, wfp.FWP_UINT32, 0xffffffff))
	if err = rules.add(h, "dhcp-out-v4", wfp.FWPM_LAYER_ALE_AUTH_CONNECT_V4, 12, true, dhcp4out); err != nil {
		return err
	}
	if err = rules.add(h, "dhcp-in-v4", wfp.LayerReceiveV4, 12, true, ports(68, 67)); err != nil {
		return err
	}
	for _, multicast := range []struct {
		name    string
		address *wfp.FWP_BYTE_ARRAY16
	}{{"link", &dhcpV6Link}, {"site", &dhcpV6Site}} {
		conditions := append(ports(546, 547), numberCondition(wfp.FWPM_CONDITION_IP_REMOTE_ADDRESS, wfp.FWP_BYTE_ARRAY16_TYPE, uintptr(unsafe.Pointer(multicast.address))))
		if err = rules.add(h, "dhcp-out-v6-"+multicast.name, wfp.FWPM_LAYER_ALE_AUTH_CONNECT_V6, 12, true, conditions); err != nil {
			return err
		}
	}
	if err = rules.add(h, "dhcp-in-v6-link", wfp.LayerReceiveV6, 12, true, append(ports(546, 547), ipv6PrefixCondition(&linkLocalV6))); err != nil {
		return err
	}
	icmp := func(message uintptr) []wfp.FWPM_FILTER_CONDITION0 {
		return []wfp.FWPM_FILTER_CONDITION0{numberCondition(wfp.FWPM_CONDITION_IP_PROTOCOL, wfp.FWP_UINT8, 58), numberCondition(wfp.FWPM_CONDITION_ICMP_TYPE, wfp.FWP_UINT16, message), numberCondition(wfp.FWPM_CONDITION_ICMP_CODE, wfp.FWP_UINT16, 0)}
	}
	if err = rules.add(h, "ndp-out-133-router", wfp.FWPM_LAYER_ALE_AUTH_CONNECT_V6, 12, true, append(icmp(133), numberCondition(wfp.FWPM_CONDITION_IP_REMOTE_ADDRESS, wfp.FWP_BYTE_ARRAY16_TYPE, uintptr(unsafe.Pointer(&allRoutersV6))))); err != nil {
		return err
	}
	for _, message := range []uintptr{134, 135, 136} {
		for _, scope := range []struct {
			name string
			mask *wfp.IPv6Mask
		}{{"link", &linkLocalV6}, {"multicast", &multicastLocalV6}} {
			if err = rules.add(h, fmt.Sprintf("ndp-out-%d-%s", message, scope.name), wfp.FWPM_LAYER_ALE_AUTH_CONNECT_V6, 12, true, append(icmp(message), ipv6PrefixCondition(scope.mask))); err != nil {
				return err
			}
		}
	}
	for _, message := range []uintptr{133, 134, 135, 136} {
		if err = rules.add(h, fmt.Sprintf("ndp-in-%d-link", message), wfp.LayerReceiveV6, 12, true, append(icmp(message), ipv6PrefixCondition(&linkLocalV6))); err != nil {
			return err
		}
	}
	for _, message := range []uintptr{133, 135} {
		if err = rules.add(h, fmt.Sprintf("ndp-in-%d-unspecified", message), wfp.LayerReceiveV6, 12, true, append(icmp(message), numberCondition(wfp.FWPM_CONDITION_IP_REMOTE_ADDRESS, wfp.FWP_BYTE_ARRAY16_TYPE, uintptr(unsafe.Pointer(&unspecifiedV6))))); err != nil {
			return err
		}
	}
	runtime.KeepAlive(appID)
	runtime.KeepAlive(dhcpID)
	runtime.KeepAlive(luid)
	return nil
}

func (rules protectionRules) addTunnel(h uintptr, suffix string, layer windows.GUID, luid *uint64) error {
	// WFP embeds a pointer to its UINT64 condition value.
	var pin runtime.Pinner
	pin.Pin(luid)
	defer pin.Unpin()
	return rules.add(h, "tunnel"+suffix, layer, 13, true, []wfp.FWPM_FILTER_CONDITION0{
		numberCondition(wfp.ConditionLocalInterface, wfp.FWP_UINT64, uintptr(unsafe.Pointer(luid))),
	})
}

func numberCondition(field windows.GUID, kind uint32, value uintptr) wfp.FWPM_FILTER_CONDITION0 {
	return wfp.FWPM_FILTER_CONDITION0{FieldKey: field, MatchType: wfp.FWP_MATCH_EQUAL, ConditionValue: wfp.FWP_CONDITION_VALUE0{Type: kind, Value: value}}
}
func applicationCondition(value *wfp.FWP_BYTE_BLOB) wfp.FWPM_FILTER_CONDITION0 {
	return numberCondition(wfp.FWPM_CONDITION_ALE_APP_ID, wfp.FWP_BYTE_BLOB_TYPE, uintptr(unsafe.Pointer(value)))
}
func ipv6PrefixCondition(value *wfp.IPv6Mask) wfp.FWPM_FILTER_CONDITION0 {
	return numberCondition(wfp.FWPM_CONDITION_IP_REMOTE_ADDRESS, wfp.FWP_V6_ADDR_MASK, uintptr(unsafe.Pointer(value)))
}

func (rules protectionRules) add(h uintptr, label string, layer windows.GUID, weight uint8, permit bool, conditions []wfp.FWPM_FILTER_CONDITION0) error {
	if err := validateInstalledRule(label, weight, permit, len(conditions)); err != nil {
		return err
	}
	filter := wfp.FWPM_FILTER0{FilterKey: rules.key(label), DisplayData: display("Raah "+label, "Inbound and outbound ALE full-tunnel protection"), ProviderKey: rules.provider, LayerKey: layer, SubLayerKey: rules.sublayer, Weight: wfp.FWP_VALUE0{Type: wfp.FWP_UINT8, Value: uintptr(weight)}, NumFilterConditions: uint32(len(conditions)), Action: wfp.FWPM_ACTION0{Type: wfp.FWP_ACTION_BLOCK}}
	if rules.provider != nil {
		filter.Flags = 1 // FWPM_FILTER_FLAG_PERSISTENT.
	}
	if len(conditions) > 0 {
		filter.FilterCondition = &conditions[0]
	}
	if permit {
		filter.Action.Type = wfp.FWP_ACTION_PERMIT
	}
	// Never clear action rights: our permits cannot veto unrelated firewall blocks.
	err := wfp.AddFilter(h, &filter)
	runtime.KeepAlive(conditions)
	runtime.KeepAlive(filter)
	return err
}
