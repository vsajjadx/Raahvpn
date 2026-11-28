package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"time"
)

type LatencyArgs struct {
	Config    string `json:"config"`
	Connected bool   `json:"connected"`
	Locate    bool   `json:"locate"`
	Quick     bool   `json:"quick"`
}

type LatencyResult struct {
	Kind         string `json:"kind"`
	State        string `json:"state"`
	Milliseconds *int64 `json:"milliseconds,omitempty"`
	Message      string `json:"message,omitempty"`
	CountryCode  string `json:"countryCode,omitempty"`
	IPAddress    string `json:"ipAddress,omitempty"`
}

func latencyUnavailable() LatencyResult {
	return LatencyResult{Kind: "https", State: "unavailable", Message: "Connect to a server to measure HTTPS latency."}
}

func locationUnavailable() LatencyResult {
	return LatencyResult{Kind: "location", State: "unavailable", Message: "Connect to a server to determine its location."}
}

func (args LatencyArgs) unavailable() LatencyResult {
	if args.Locate {
		return locationUnavailable()
	}
	return latencyUnavailable()
}

type latencySession struct {
	ctx    context.Context
	port   int
	secret string
	target string
}

// The core performs this lookup through the selected outbound. The host only
// contacts the existing authenticated loopback controller; it never queries a
// public location service itself or starts a candidate connection.
func (s *latencySession) locate(ctx context.Context) LatencyResult {
	if s == nil || s.ctx == nil || s.ctx.Err() != nil || s.port < 1 || s.port > 65535 || s.secret == "" || s.target == "" {
		return locationUnavailable()
	}
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	stop := context.AfterFunc(s.ctx, cancel)
	defer stop()
	result := LatencyResult{Kind: "location", State: "failed", Message: "The connected server location is unavailable."}
	endpoint := "http://127.0.0.1:" + strconv.Itoa(s.port) + "/proxies/" + url.PathEscape(s.target) + "/raah-location"
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return result
	}
	req.Header.Set("Authorization", "Bearer "+s.secret)
	transport := &http.Transport{Proxy: nil}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	response, err := client.Do(req)
	if err == nil {
		defer response.Body.Close()
		if response.StatusCode == http.StatusOK {
			var payload struct {
				CountryCode string `json:"countryCode"`
				IPAddress   string `json:"ipAddress"`
			}
			body, readErr := io.ReadAll(io.LimitReader(response.Body, 4097))
			if readErr == nil && len(body) <= 4096 && json.Unmarshal(body, &payload) == nil && validCountryCode(payload.CountryCode) {
				result = LatencyResult{Kind: "location", State: "ok", CountryCode: payload.CountryCode}
				if address, err := netip.ParseAddr(payload.IPAddress); err == nil &&
					address.Zone() == "" && address.IsGlobalUnicast() && !address.IsPrivate() {
					result.IPAddress = address.String()
				}
			}
		}
	}
	if s.ctx.Err() != nil {
		return locationUnavailable()
	}
	return result
}

func validCountryCode(country string) bool {
	return len(country) == 2 && country[0] >= 'A' && country[0] <= 'Z' && country[1] >= 'A' && country[1] <= 'Z'
}

func (s *latencySession) probe(ctx context.Context) LatencyResult {
	if s == nil || s.ctx.Err() != nil || s.port < 1 || s.secret == "" || s.target == "" {
		return latencyUnavailable()
	}
	ctx, cancel := context.WithTimeout(ctx, 12500*time.Millisecond)
	defer cancel()
	stop := context.AfterFunc(s.ctx, cancel)
	defer stop()
	result, code := s.attempt(ctx, "https://www.gstatic.com/generate_204")
	// A new connection can recover an interrupted TCP header exchange. Keep
	// the selected outbound and verify an actual HTTPS response on the retry.
	retry := code == "RD-OUTBOUND-HEADER" || (strings.HasPrefix(code, "RD-HTTPS-") && code != "RD-HTTPS-CERTIFICATE")
	if result.State == "failed" && retry && ctx.Err() == nil {
		result, _ = s.attempt(ctx, "https://www.cloudflare.com/cdn-cgi/trace")
	}
	if s.ctx.Err() != nil {
		return latencyUnavailable()
	}
	return result
}

func safeLatencyCode(code string) bool {
	if code == "RD-DELAY-ZERO" {
		return true
	}
	parts := strings.Split(code, "-")
	if len(parts) != 3 || parts[0] != "RD" {
		return false
	}
	switch parts[1] {
	case "REQUEST", "OUTBOUND", "HTTPS", "TEST":
	default:
		return false
	}
	switch parts[2] {
	case "DNS", "CERTIFICATE", "REFUSED", "NETWORK", "RESET", "PERMISSION", "TIMEOUT", "CLOSED", "REALITY", "TLS", "PIN", "HEADER", "ERROR":
		return true
	}
	return false
}

func latencyFailure(code string) LatencyResult {
	if !safeLatencyCode(code) {
		code = "RD-TEST-ERROR"
	}
	detail := "The real delay check failed."
	switch {
	case code == "RD-OUTBOUND-PIN":
		detail = "The VPN server certificate does not match the subscription pin. Refresh the subscription and retry."
	case code == "RD-OUTBOUND-HEADER":
		detail = "The VPN server TCP header exchange did not complete."
	case strings.HasSuffix(code, "-CERTIFICATE"):
		detail = "HTTPS certificate verification failed. Check device time and certificate trust."
	case strings.HasSuffix(code, "-REALITY"):
		detail = "Reality verification failed. Check the server name, public key and short ID."
	case strings.HasSuffix(code, "-DNS"):
		detail = "DNS resolution failed during the VPN connection."
	case strings.HasSuffix(code, "-REFUSED"):
		detail = "The selected server refused the connection."
	case strings.HasSuffix(code, "-TIMEOUT"):
		detail = "The real delay check timed out."
	case strings.HasSuffix(code, "-TLS"):
		detail = "The TLS handshake failed through the selected server."
	case strings.HasSuffix(code, "-NETWORK"):
		detail = "The network is unreachable."
	case strings.HasSuffix(code, "-RESET"), strings.HasSuffix(code, "-CLOSED"):
		detail = "The connection closed before the real delay check completed."
	case strings.HasSuffix(code, "-PERMISSION"):
		detail = "Windows denied network access. Check firewall permissions."
	}
	return LatencyResult{Kind: "https", State: "failed", Message: detail + " (" + code + ")"}
}

func (s *latencySession) attempt(ctx context.Context, destination string) (LatencyResult, string) {
	ctx, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	code := "RD-TEST-ERROR"
	endpoint := "http://127.0.0.1:" + strconv.Itoa(s.port) + "/proxies/" + url.PathEscape(s.target) + "/delay?" + url.Values{"url": {destination}, "timeout": {"5000"}}.Encode()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return latencyFailure(code), code
	}
	req.Header.Set("Authorization", "Bearer "+s.secret)
	transport := &http.Transport{Proxy: nil}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	response, err := client.Do(req)
	if err == nil {
		defer response.Body.Close()
		var payload struct {
			Delay *int64 `json:"delay"`
			Code  string `json:"code"`
		}
		body, readErr := io.ReadAll(io.LimitReader(response.Body, 8193))
		if readErr == nil && len(body) <= 8192 && json.Unmarshal(body, &payload) == nil {
			if response.StatusCode == http.StatusOK && payload.Delay != nil && *payload.Delay >= 0 && *payload.Delay <= 5000 {
				return LatencyResult{Kind: "https", State: "ok", Milliseconds: payload.Delay}, ""
			}
			if safeLatencyCode(payload.Code) {
				code = payload.Code
			}
		}
	}
	if ctx.Err() == context.DeadlineExceeded {
		code = "RD-TEST-TIMEOUT"
	}
	return latencyFailure(code), code
}

func latencyTarget(config map[string]any) string {
	route, _ := config["route"].(map[string]any)
	target, _ := route["final"].(string)
	outbounds, _ := config["outbounds"].([]any)
	endpoints, _ := config["endpoints"].([]any)
	nodes := append(append([]any{}, outbounds...), endpoints...)
	if directRouting(map[string]any{"outbounds": nodes, "route": map[string]any{"final": target}}) {
		return ""
	}
	for _, item := range nodes {
		outbound, _ := item.(map[string]any)
		if outbound["tag"] == target && outbound["type"] != "direct" && outbound["type"] != "block" {
			return target
		}
	}
	return ""
}

// Keep only outbound and resolver settings. Inbounds, endpoint adapters,
// services, caches and external logging cannot affect an active VPN.
func candidateLatencyConfig(config map[string]any) map[string]any {
	result := map[string]any{"outbounds": config["outbounds"], "dns": config["dns"], "certificate": config["certificate"], "log": map[string]any{"disabled": true}}
	if original, ok := config["route"].(map[string]any); ok {
		route := make(map[string]any)
		for key, value := range original {
			if key != "rules" && key != "rule_set" {
				route[key] = value
			}
		}
		result["route"] = route
	}
	return result
}

func candidateNeedsActiveConnection(config map[string]any) bool {
	// Endpoint adapters and their potential group/detour dependencies must only
	// run in the active tunnel, never inside a supposedly isolated list probe.
	endpoints, _ := config["endpoints"].([]any)
	return len(endpoints) != 0
}
