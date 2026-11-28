package main

import (
	"context"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func testSession(server *httptest.Server, ctx context.Context) *latencySession {
	return &latencySession{ctx: ctx, port: server.Listener.Addr().(*net.TCPAddr).Port, secret: "private-test-key", target: "proxy / selected"}
}

func TestHTTPSUsesAuthenticatedOutbound(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer private-test-key" || r.URL.Path != "/proxies/proxy / selected/delay" || r.URL.Query().Get("url") != "https://www.gstatic.com/generate_204" || r.URL.Query().Get("timeout") != "5000" {
			t.Errorf("unexpected local API request")
		}
		w.Write([]byte(`{"delay":42}`))
	}))
	defer server.Close()
	got := testSession(server, context.Background()).probe(context.Background())
	if got.State != "ok" || got.Kind != "https" || got.Milliseconds == nil || *got.Milliseconds != 42 {
		t.Fatalf("%+v", got)
	}
}

func TestHTTPSFailuresAreSafe(t *testing.T) {
	for _, body := range []string{`{"delay":-1}`, `{}`, `{"delay":"42"}`, `{"delay":5001}`, `private-test-key`, strings.Repeat("x", 8193)} {
		t.Run(body[:min(len(body), 20)], func(t *testing.T) {
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.Write([]byte(body)) }))
			defer server.Close()
			got := testSession(server, context.Background()).probe(context.Background())
			if got.State != "failed" || got.Milliseconds != nil || strings.Contains(got.Message, "private-test-key") {
				t.Fatalf("%+v", got)
			}
		})
	}
}

func TestHTTPSDoesNotFollowRedirect(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "https://www.gstatic.com/generate_204", http.StatusFound)
	}))
	defer server.Close()
	if got := testSession(server, context.Background()).probe(context.Background()); got.State != "failed" {
		t.Fatalf("%+v", got)
	}
}

func TestHTTPSDisconnectInvalidatesInFlight(t *testing.T) {
	entered, release := make(chan struct{}), make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(entered)
		<-release
		w.Write([]byte(`{"delay":1}`))
	}))
	defer server.Close()
	ctx, cancel := context.WithCancel(context.Background())
	session := testSession(server, ctx)
	result := make(chan LatencyResult, 1)
	go func() { result <- session.probe(context.Background()) }()
	<-entered
	cancel()
	close(release)
	if got := <-result; got.State != "unavailable" || got.Milliseconds != nil {
		t.Fatalf("%+v", got)
	}
	if got := session.probe(context.Background()); got.State != "unavailable" {
		t.Fatalf("%+v", got)
	}
}

func TestLatencyTargetRequiresExplicitProxy(t *testing.T) {
	for _, typ := range []string{"direct", "block", "vless"} {
		config := map[string]any{"route": map[string]any{"final": "selected"}, "outbounds": []any{map[string]any{"tag": "selected", "type": typ}}}
		got := latencyTarget(config)
		if (got == "selected") != (typ == "vless") {
			t.Fatalf("type %s: %s", typ, got)
		}
	}
	if latencyTarget(map[string]any{}) != "" {
		t.Fatal("missing target must be unavailable")
	}
}

func TestCandidateConfigCannotStartTunnelOrServices(t *testing.T) {
	config := map[string]any{"inbounds": []any{"tun"}, "endpoints": []any{"wireguard"}, "services": []any{"listener"}, "experimental": map[string]any{"cache_file": true}, "log": map[string]any{"output": "private.log"}, "outbounds": []any{"proxy"}, "dns": map[string]any{"final": "resolver"}, "route": map[string]any{"final": "proxy", "rules": []any{"split"}, "rule_set": []any{"remote"}, "auto_detect_interface": true}}
	result := candidateLatencyConfig(config)
	for _, key := range []string{"inbounds", "endpoints", "services", "experimental"} {
		if _, ok := result[key]; ok {
			t.Fatalf("retained %s", key)
		}
	}
	route := result["route"].(map[string]any)
	if route["rules"] != nil || route["rule_set"] != nil || route["final"] != "proxy" || route["auto_detect_interface"] != true {
		t.Fatal("incorrect isolated routing")
	}
	if result["dns"] == nil || result["outbounds"] == nil || result["log"].(map[string]any)["disabled"] != true {
		t.Fatal("lost resolver or unsafe logging")
	}
	if config["route"].(map[string]any)["rules"] == nil {
		t.Fatal("mutated input")
	}
}

func TestLatencyTargetRejectsDirectSelector(t *testing.T) {
	config := map[string]any{"route": map[string]any{"final": "select"}, "outbounds": []any{map[string]any{"tag": "select", "type": "selector", "outbounds": []any{"direct"}}, map[string]any{"tag": "direct", "type": "direct"}}}
	if latencyTarget(config) != "" {
		t.Fatal("selector may bypass VPN")
	}
}

func TestEndpointDelayNeedsActiveConnection(t *testing.T) {
	for _, protocol := range []string{"wireguard", "openvpn"} {
		config := map[string]any{"route": map[string]any{"final": "vpn"}, "endpoints": []any{map[string]any{"tag": "vpn", "type": protocol}}}
		if latencyTarget(config) != "vpn" || !candidateNeedsActiveConnection(config) {
			t.Fatal("endpoint must work only when active")
		}
	}
	if candidateNeedsActiveConnection(map[string]any{}) {
		t.Fatal("ordinary proxy marked unsupported")
	}
}

func TestCandidatePreservesCertificateTrust(t *testing.T) {
	cert := map[string]any{"store": "none", "certificate": []any{"PEM"}, "certificate_path": []any{"trust.pem"}}
	config := candidateLatencyConfig(map[string]any{"certificate": cert})
	if config["certificate"].(map[string]any)["store"] != "none" {
		t.Fatal("lost trust configuration")
	}
}

func TestHTTPSAlternativeUsesSameAuthenticatedOutbound(t *testing.T) {
	for _, code := range []string{"RD-HTTPS-TIMEOUT", "RD-OUTBOUND-HEADER", "RD-OUTBOUND-RESET", "RD-OUTBOUND-CLOSED"} {
		t.Run(code, func(t *testing.T) {
			count := 0
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				count++
				if r.Header.Get("Authorization") != "Bearer private-test-key" || r.URL.Path != "/proxies/proxy / selected/delay" {
					t.Error("changed proxy identity")
				}
				if count == 1 {
					w.WriteHeader(503)
					w.Write([]byte(`{"code":"` + code + `","message":"private-secret"}`))
					return
				}
				if r.URL.Query().Get("url") != "https://www.cloudflare.com/cdn-cgi/trace" {
					t.Error("wrong alternate destination")
				}
				w.Write([]byte(`{"delay":25}`))
			}))
			defer server.Close()
			got := testSession(server, context.Background()).probe(context.Background())
			if got.State != "ok" || count != 2 {
				t.Fatalf("%+v attempts=%d", got, count)
			}
		})
	}
}

func TestHTTPSDoesNotRetryOutboundOrCertificateFailure(t *testing.T) {
	for _, code := range []string{"RD-OUTBOUND-REALITY", "RD-OUTBOUND-PIN", "RD-OUTBOUND-TIMEOUT", "RD-HTTPS-CERTIFICATE", "RD-HTTPS-private-secret"} {
		count := 0
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			count++
			w.WriteHeader(503)
			w.Write([]byte(`{"code":"` + code + `","message":"private-secret"}`))
		}))
		got := testSession(server, context.Background()).probe(context.Background())
		server.Close()
		if got.State != "failed" || count != 1 || strings.Contains(got.Message, "private-secret") {
			t.Fatalf("%+v attempts=%d", got, count)
		}
	}
}

func TestShortLatencyProbeRecoversFromSlowHeaderExchange(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer private-test-key" || r.URL.Path != "/proxies/proxy / selected/delay" {
			t.Error("changed proxy identity")
		}
		if r.URL.Query().Get("url") == "https://www.gstatic.com/generate_204" {
			select {
			case <-r.Context().Done():
			case <-time.After(700 * time.Millisecond):
				w.WriteHeader(http.StatusServiceUnavailable)
				w.Write([]byte(`{"code":"RD-OUTBOUND-HEADER"}`))
			}
			return
		}
		if r.URL.Query().Get("url") != "https://www.cloudflare.com/cdn-cgi/trace" {
			t.Error("unexpected alternative HTTPS destination")
		}
		w.Write([]byte(`{"delay":29}`))
	}))
	defer server.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 600*time.Millisecond)
	defer cancel()
	got := testSession(server, context.Background()).probe(ctx)
	if got.State != "ok" || got.Milliseconds == nil || *got.Milliseconds != 29 {
		t.Fatalf("slow primary prevented alternate HTTPS measurement: %+v", got)
	}
}

func TestShortLatencyProbeKeepsSlowWorkingPrimary(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("url") != "https://www.gstatic.com/generate_204" {
			w.WriteHeader(http.StatusServiceUnavailable)
			w.Write([]byte(`{"code":"RD-OUTBOUND-HEADER"}`))
			return
		}
		select {
		case <-r.Context().Done():
		case <-time.After(450 * time.Millisecond):
			w.Write([]byte(`{"delay":450}`))
		}
	}))
	defer server.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 800*time.Millisecond)
	defer cancel()
	got := testSession(server, context.Background()).probe(ctx)
	if got.State != "ok" || got.Milliseconds == nil || *got.Milliseconds != 450 {
		t.Fatalf("alternative failure interrupted working primary: %+v", got)
	}
}
