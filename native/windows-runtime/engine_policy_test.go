package main

import "testing"

func TestEngineRejectsNestedExecutable(t *testing.T) {
	for _, value := range []any{map[string]any{"outbounds": []any{map[string]any{"type": "tor", "extra_args": []any{"--SocksPort", "0.0.0.0:9050"}}}}, map[string]any{"endpoints": []any{map[string]any{"hip": map[string]any{"wrapper_path": "evil.exe"}}}}} {
		if !unsafeEngineConfig(value) {
			t.Fatal("executable adapter accepted")
		}
	}
}

func TestEngineAcceptsBundledTor(t *testing.T) {
	config := map[string]any{"outbounds": []any{map[string]any{"type": "tor", "tag": "proxy"}}}
	if unsafeEngineConfig(config) {
		t.Fatal("the bundled Tor outbound should not require executable options")
	}
}
func TestDirectRoutingAllowsBootstrapButRejectsDirectTraffic(t *testing.T) {
	config := map[string]any{"outbounds": []any{map[string]any{"type": "direct", "tag": "bootstrap"}, map[string]any{"type": "vless", "tag": "proxy"}}, "dns": map[string]any{"servers": []any{map[string]any{"tag": "raah-bootstrap", "type": "tls", "server": "1.1.1.1", "server_port": float64(853), "tls": map[string]any{"server_name": "cloudflare-dns.com"}, "detour": "bootstrap"}}}, "route": map[string]any{"final": "proxy"}}
	if directRouting(config) {
		t.Fatal("bootstrap resolution is not an application bypass")
	}
	config["route"].(map[string]any)["rules"] = []any{map[string]any{"type": "logical", "rules": []any{map[string]any{"outbound": "bootstrap"}}}}
	if !directRouting(config) {
		t.Fatal("nested direct rule bypasses the protection policy")
	}
}

func TestSelectorCannotChooseDirectWhileProtected(t *testing.T) {
	config := map[string]any{"outbounds": []any{map[string]any{"type": "direct", "tag": "bypass"}, map[string]any{"type": "selector", "tag": "select", "outbounds": []any{"proxy", "bypass"}}}, "route": map[string]any{"final": "select"}}
	if !directRouting(config) {
		t.Fatal("selector could allow direct egress")
	}
}

func TestReadinessRequiresManagedDualStackTun(t *testing.T) {
	if managedTun(map[string]any{"inbounds": []any{map[string]any{"type": "mixed"}}}) {
		t.Fatal("local proxy is not a system tunnel")
	}
	tun := map[string]any{"type": "tun", "tag": "raah-tun", "interface_name": "Raah", "auto_route": true, "address": []any{"172.28.0.1/30", "fdfe:dcba:9876::1/126"}}
	config := map[string]any{"inbounds": []any{tun}}
	if !managedTun(config) {
		t.Fatal("expected managed TUN")
	}
	config["inbounds"] = []any{tun, tun}
	if managedTun(config) {
		t.Fatal("multiple TUNs can diverge from the protected interface")
	}
}
