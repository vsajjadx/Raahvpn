package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestLocationUsesAuthenticatedActiveOutbound(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet || r.Header.Get("Authorization") != "Bearer private-test-key" || r.URL.EscapedPath() != "/proxies/proxy%20%2F%20selected/raah-location" || r.URL.RawQuery != "" {
			t.Error("location did not use the selected authenticated local API endpoint")
		}
		w.Write([]byte(`{"countryCode":"NL","ipAddress":"2001:db8::77","ip":"private-address","message":"private-secret"}`))
	}))
	defer server.Close()
	got := testSession(server, context.Background()).locate(context.Background())
	if got.Kind != "location" || got.State != "ok" || got.CountryCode != "NL" || got.IPAddress != "2001:db8::77" || got.Milliseconds != nil || got.Message != "" {
		t.Fatalf("unexpected location result: %+v", got)
	}
	encoded, _ := json.Marshal(got)
	if strings.Contains(string(encoded), "private-") || strings.Contains(string(encoded), "milliseconds") {
		t.Fatal("location response exposed unneeded data")
	}
}

func TestLocationRejectsInvalidAndOversizedResponses(t *testing.T) {
	for _, body := range []string{
		`{}`, `{"countryCode":"nl"}`, `{"countryCode":"N"}`, `{"countryCode":"NLD"}`,
		`{"countryCode":"12"}`, `{"countryCode":"ÅB"}`, `{"countryCode":true}`,
		`{"countryCode":"NL"} {"countryCode":"US"}`, `private-secret`,
		`{"countryCode":"NL","extra":"` + strings.Repeat("x", 4096) + `"}`,
	} {
		t.Run(body[:min(len(body), 24)], func(t *testing.T) {
			var requests atomic.Int32
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				requests.Add(1)
				w.Write([]byte(body))
			}))
			defer server.Close()
			got := testSession(server, context.Background()).locate(context.Background())
			if got.Kind != "location" || got.State != "failed" || got.CountryCode != "" || got.Milliseconds != nil || strings.Contains(got.Message, "private-") || requests.Load() != 1 {
				t.Fatalf("unexpected location failure: %+v (requests: %d)", got, requests.Load())
			}
		})
	}
}

func TestLocationDoesNotFollowRedirectOrRetry(t *testing.T) {
	var followed atomic.Int32
	destination := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		followed.Add(1)
		w.Write([]byte(`{"countryCode":"NL"}`))
	}))
	defer destination.Close()
	for _, status := range []int{http.StatusFound, http.StatusUnauthorized, http.StatusServiceUnavailable} {
		var requests atomic.Int32
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			requests.Add(1)
			w.Header().Set("Location", destination.URL)
			w.WriteHeader(status)
			w.Write([]byte(`{"countryCode":"NL","message":"private-secret"}`))
		}))
		got := testSession(server, context.Background()).locate(context.Background())
		server.Close()
		if got.State != "failed" || got.CountryCode != "" || requests.Load() != 1 || followed.Load() != 0 {
			t.Fatalf("unexpected retry, redirect or accepted status %d: %+v", status, got)
		}
	}
}

func TestLocationDisconnectInvalidatesInFlight(t *testing.T) {
	entered, release := make(chan struct{}), make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(entered)
		<-release
		w.Write([]byte(`{"countryCode":"NL"}`))
	}))
	defer server.Close()
	ctx, cancel := context.WithCancel(context.Background())
	session := testSession(server, ctx)
	result := make(chan LatencyResult, 1)
	go func() { result <- session.locate(context.Background()) }()
	<-entered
	cancel()
	close(release)
	if got := <-result; got.Kind != "location" || got.State != "unavailable" || got.CountryCode != "" {
		t.Fatalf("stale country survived disconnect: %+v", got)
	}
	if got := session.locate(context.Background()); got.State != "unavailable" || got.CountryCode != "" {
		t.Fatalf("stale session allowed a new lookup: %+v", got)
	}
}

func TestLocationNeedsValidActiveSession(t *testing.T) {
	for _, session := range []*latencySession{
		nil, {ctx: context.Background(), port: 0, secret: "key", target: "proxy"},
		{ctx: context.Background(), port: 1, target: "proxy"},
		{ctx: context.Background(), port: 1, secret: "key"},
	} {
		if got := session.locate(context.Background()); got.Kind != "location" || got.State != "unavailable" || got.CountryCode != "" {
			t.Fatalf("invalid session result: %+v", got)
		}
	}
}

func TestLocationHonorsCallerDeadline(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		<-r.Context().Done()
	}))
	defer server.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Millisecond)
	defer cancel()
	got := testSession(server, context.Background()).locate(ctx)
	if got.State != "failed" || got.CountryCode != "" {
		t.Fatalf("deadline result: %+v", got)
	}
}
